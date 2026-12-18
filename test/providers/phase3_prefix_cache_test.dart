import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/openai_compat.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/tool_source.dart';
import 'package:phase/providers/anthropic_messages/anthropic_decoder.dart';
import 'package:phase/providers/google_generative_ai/google_decoder.dart';
import 'package:phase/providers/openai_completions/openai_completions_provider.dart';

class _SequenceHttpAdapter implements HttpClientAdapter {
  _SequenceHttpAdapter(this.handlers);

  final List<ResponseBody Function(RequestOptions)> handlers;
  final List<Map<String, dynamic>> sentPayloads = [];
  int _call = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.data is Map<String, dynamic>) {
      sentPayloads.add(Map<String, dynamic>.from(options.data as Map));
    } else if (options.data is String) {
      sentPayloads.add(
        Map<String, dynamic>.from(jsonDecode(options.data as String) as Map),
      );
    }
    return handlers[_call++](options);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  group('Phase 3 四协议前缀缓存与规范化', () {
    test(
      'Anthropic 与 Google 遇到中途 system 重试通知不修改顶层 system / systemInstruction',
      () async {
        final base = ChatRequest(
          modelId: 'claude-sonnet-4-5',
          systemPrompt: '稳定顶层提示词',
          messages: const [
            ResolvedMessage(role: ChatRole.user, parts: [ResolvedText('第一问')]),
            ResolvedMessage(
              role: ChatRole.assistant,
              parts: [ResolvedText('第一答')],
            ),
          ],
        );
        final withNotice = ChatRequest(
          modelId: 'claude-sonnet-4-5',
          systemPrompt: '稳定顶层提示词',
          messages: const [
            ResolvedMessage(role: ChatRole.user, parts: [ResolvedText('第一问')]),
            ResolvedMessage(
              role: ChatRole.assistant,
              parts: [ResolvedText('第一答')],
            ),
            ResolvedMessage(
              role: ChatRole.system,
              parts: [ResolvedText('上一次尝试超时，请继续')],
            ),
          ],
        );

        final a1 = await buildAnthropicPayload(base);
        final a2 = await buildAnthropicPayload(withNotice);
        expect(a2['system'], equals(a1['system']));
        expect((a2['messages'] as List).last['role'], 'user');

        final g1 = await buildGooglePayload(base);
        final g2 = await buildGooglePayload(withNotice);
        expect(g2['systemInstruction'], equals(g1['systemInstruction']));
        expect((g2['contents'] as List).last['role'], 'user');
      },
    );

    test(
      'OpenAI Completions 保留原始工具参数 JSON 字节并默认启用 stream_options.include_usage',
      () async {
        const originalArgs = '{\n  "a": 1,\n  "b": 2\n}';
        final request = ChatRequest(
          modelId: 'gpt-4.1',
          messages: const [
            ResolvedMessage(role: ChatRole.user, parts: [ResolvedText('调用工具')]),
            ResolvedMessage(
              role: ChatRole.assistant,
              parts: [
                ResolvedToolCall(
                  callId: 'call_1',
                  toolName: 'read_file',
                  arguments: {'a': 1, 'b': 2},
                  originalArgumentsJson: originalArgs,
                ),
              ],
            ),
          ],
        );

        final payload = await buildCompletionsPayload(
          request,
          compat: const OpenAiCompat(),
        );
        expect(payload['stream_options'], const {'include_usage': true});
        final assistantMsg =
            (payload['messages'] as List)[1] as Map<String, dynamic>;
        final toolCall =
            (assistantMsg['tool_calls'] as List).single as Map<String, dynamic>;
        expect((toolCall['function'] as Map)['arguments'], originalArgs);

        final disabledPayload = await buildCompletionsPayload(
          request,
          compat: const OpenAiCompat(supportsStreamIncludeUsage: false),
        );
        expect(disabledPayload.containsKey('stream_options'), isFalse);
      },
    );

    test(
      'OpenAI Completions 遇端点 400 拒绝 stream_options 时自动降级重发并记住关闭状态',
      () async {
        final adapter = _SequenceHttpAdapter([
          (_) => ResponseBody.fromString(
            jsonEncode({
              'error': {'message': 'Unknown parameter: stream_options'},
            }),
            400,
            headers: {
              Headers.contentTypeHeader: ['application/json'],
            },
          ),
          (_) => ResponseBody.fromString(
            'data: ${jsonEncode({
              'choices': [
                {
                  'delta': {'content': '降级成功'},
                  'finish_reason': 'stop',
                },
              ],
            })}\n\n'
            'data: [DONE]\n\n',
            200,
            headers: {
              Headers.contentTypeHeader: ['text/event-stream'],
            },
          ),
          (_) => ResponseBody.fromString(
            'data: ${jsonEncode({
              'choices': [
                {
                  'delta': {'content': '第二次直发'},
                  'finish_reason': 'stop',
                },
              ],
            })}\n\n'
            'data: [DONE]\n\n',
            200,
            headers: {
              Headers.contentTypeHeader: ['text/event-stream'],
            },
          ),
        ]);
        final dio = Dio(BaseOptions(baseUrl: 'https://compat.example.com/v1'))
          ..httpClientAdapter = adapter;
        final provider = OpenAiCompletionsProvider(
          profile: ProviderProfile(
            id: 'p1',
            name: 'Compat',
            protocol: ApiProtocol.openaiCompletions,
            baseUrl: 'https://compat.example.com/v1',
            createdAt: DateTime(2026, 12, 18),
          ),
          apiKey: 'sk-test',
          dio: dio,
        );

        final req = const ChatRequest(
          modelId: 'custom-model',
          messages: [
            ResolvedMessage(role: ChatRole.user, parts: [ResolvedText('hi')]),
          ],
        );
        final chunks1 = await provider.streamChat(req).toList();
        final text1 = chunks1.whereType<TextDelta>().map((e) => e.text).join();
        expect(text1, '降级成功');
        expect(adapter.sentPayloads, hasLength(2));
        expect(adapter.sentPayloads[0].containsKey('stream_options'), isTrue);
        expect(adapter.sentPayloads[1].containsKey('stream_options'), isFalse);

        // 第二次请求直接不带 stream_options
        final chunks2 = await provider.streamChat(req).toList();
        final text2 = chunks2.whereType<TextDelta>().map((e) => e.text).join();
        expect(text2, '第二次直发');
        expect(adapter.sentPayloads, hasLength(3));
        expect(adapter.sentPayloads[2].containsKey('stream_options'), isFalse);
      },
    );

    test('ToolSnapshot.inputSchema 递归按字典序规范化，跨次序列化字节完全一致', () {
      final s1 = ToolSnapshot(
        name: 'demo',
        description: 'desc',
        inputSchema: {
          'type': 'object',
          'required': ['b', 'a'],
          'properties': {
            'z': {'type': 'string', 'description': 'last'},
            'a': {'description': 'first', 'type': 'integer'},
          },
        },
        source: const ToolSource(
          kind: ToolSourceKind.builtIn,
          id: 'builtIn',
          originalName: 'demo',
          definitionRevision: 'r1',
        ),
      );
      final s2 = ToolSnapshot(
        name: 'demo',
        description: 'desc',
        inputSchema: {
          'properties': {
            'a': {'type': 'integer', 'description': 'first'},
            'z': {'description': 'last', 'type': 'string'},
          },
          'type': 'object',
          'required': ['b', 'a'],
        },
        source: const ToolSource(
          kind: ToolSourceKind.builtIn,
          id: 'builtIn',
          originalName: 'demo',
          definitionRevision: 'r1',
        ),
      );
      expect(jsonEncode(s1.inputSchema), jsonEncode(s2.inputSchema));
    });
  });
}
