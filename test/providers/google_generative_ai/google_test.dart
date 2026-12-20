import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/provider_error.dart';
import 'package:phase/core/native/phase_net_client.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/reasoning_effort.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/providers/google_generative_ai/google_decoder.dart';
import 'package:phase/providers/google_generative_ai/google_generative_ai_provider.dart';

void main() {
  ChatRequest request({
    ReasoningEffort effort = ReasoningEffort.off,
    String systemPrompt = '系统提示',
    List<ToolDefinition> tools = const [],
    List<ResolvedMessage>? messages,
  }) {
    return ChatRequest(
      modelId: 'gemini-2.5-pro',
      systemPrompt: systemPrompt,
      messages:
          messages ??
          const [
            ResolvedMessage(role: ChatRole.user, parts: [ResolvedText('你好')]),
            ResolvedMessage(
              role: ChatRole.assistant,
              parts: [ResolvedText('之前的回答')],
            ),
          ],
      tools: tools,
      reasoningEffort: effort,
    );
  }

  Stream<ChatChunk> decode(String sseText) {
    return GoogleSseDecoder.decode(Stream.value(utf8.encode(sseText)));
  }

  group('buildGooglePayload', () {
    test('assistant 映射 model 角色；systemPrompt 提取为 systemInstruction', () async {
      final payload = await buildGooglePayload(request());
      final contents = payload['contents'] as List;
      expect(contents, hasLength(2));
      expect(contents[0]['role'], 'user');
      expect(contents[1]['role'], 'model');
      expect(
        (payload['systemInstruction']['parts'] as List).first['text'],
        '系统提示',
      );
    });

    test('消息流中的 system 通知留在 contents 原位以守住顶层 systemInstruction 缓存', () async {
      final payload = await buildGooglePayload(
        request(
          systemPrompt: '主提示',
          messages: const [
            ResolvedMessage(
              role: ChatRole.system,
              parts: [ResolvedText('补充规则')],
            ),
            ResolvedMessage(role: ChatRole.user, parts: [ResolvedText('你好')]),
          ],
        ),
      );
      expect(
        (payload['systemInstruction']['parts'] as List).single['text'],
        '主提示',
      );
      final contents = payload['contents'] as List;
      expect(contents, hasLength(1));
      expect(contents.single['role'], 'user');
      expect(
        (contents.single['parts'] as List).map((p) => p['text']).toList(),
        ['补充规则', '你好'],
      );
    });

    test('推理等级映射 thinkingBudget（off → 0）', () async {
      for (final (effort, budget) in [
        (ReasoningEffort.off, 0),
        (ReasoningEffort.low, 1024),
        (ReasoningEffort.medium, 8192),
        (ReasoningEffort.high, 24576),
        (ReasoningEffort.xhigh, 49152),
        (ReasoningEffort.max, 98304),
      ]) {
        final payload = await buildGooglePayload(request(effort: effort));
        expect(
          payload['generationConfig']['thinkingConfig']['thinkingBudget'],
          budget,
          reason: '$effort',
        );
      }
    });

    test('模型不支持推理时不下发 thinkingConfig', () async {
      final payload = await buildGooglePayload(
        request(effort: ReasoningEffort.high),
        supportsReasoning: false,
      );
      expect(
        (payload['generationConfig'] as Map).containsKey('thinkingConfig'),
        isFalse,
      );
    });

    test('未开放工具时不下发工具定义', () async {
      final payload = await buildGooglePayload(request());
      expect(payload.containsKey('tools'), isFalse);
    });

    test('工具定义使用 functionDeclarations', () async {
      final payload = await buildGooglePayload(
        request(tools: const [_weatherTool]),
      );
      expect(payload['tools'], [
        {
          'functionDeclarations': [
            {
              'name': 'get_weather',
              'description': '查天气',
              'parameters': {'type': 'object'},
            },
          ],
        },
      ]);
    });
  });

  group('buildGooglePayload 多轮回填', () {
    test('多工具结果成组回填，重复的响应内 ID 不串到后一轮函数名', () async {
      final payload = await buildGooglePayload(
        request(
          messages: const [
            ResolvedMessage(
              role: ChatRole.assistant,
              parts: [
                ResolvedToolCall(
                  callId: 'tool_0',
                  toolName: 'read_file',
                  arguments: {},
                ),
                ResolvedToolCall(
                  callId: 'tool_1',
                  toolName: 'list_files',
                  arguments: {},
                ),
              ],
            ),
            ResolvedMessage(
              role: ChatRole.tool,
              parts: [ResolvedToolResult(callId: 'tool_0', content: 'read')],
            ),
            ResolvedMessage(
              role: ChatRole.tool,
              parts: [ResolvedToolResult(callId: 'tool_1', content: 'list')],
            ),
            ResolvedMessage(
              role: ChatRole.assistant,
              parts: [
                ResolvedToolCall(
                  callId: 'tool_0',
                  toolName: 'write_file',
                  arguments: {},
                ),
              ],
            ),
            ResolvedMessage(
              role: ChatRole.tool,
              parts: [ResolvedToolResult(callId: 'tool_0', content: 'write')],
            ),
          ],
        ),
      );
      final contents = payload['contents'] as List;
      expect(contents, hasLength(4));
      expect(
        (contents[1]['parts'] as List).map(
          (part) => part['functionResponse']['name'],
        ),
        ['read_file', 'list_files'],
      );
      expect(contents[3]['parts'][0]['functionResponse']['name'], 'write_file');
    });

    test('跨模型不回传工具思考签名', () async {
      final payload = await buildGooglePayload(
        request(
          messages: const [
            ResolvedMessage(
              role: ChatRole.assistant,
              sameModel: false,
              parts: [
                ResolvedToolCall(
                  callId: 'tool_0',
                  toolName: 'read_file',
                  arguments: {},
                  providerData: {'thoughtSignature': 'old-signature'},
                ),
              ],
            ),
          ],
        ),
      );
      expect(jsonEncode(payload), isNot(contains('thoughtSignature')));
    });

    test('functionCall 回填参数与 thoughtSignature；结果按函数名配对', () async {
      final payload = await buildGooglePayload(
        request(
          messages: const [
            ResolvedMessage(role: ChatRole.user, parts: [ResolvedText('查天气')]),
            ResolvedMessage(
              role: ChatRole.assistant,
              parts: [
                ResolvedToolCall(
                  callId: 'tool_0',
                  toolName: 'get_weather',
                  arguments: {'city': '北京'},
                  providerData: {'thoughtSignature': 'sig-1'},
                ),
              ],
            ),
            ResolvedMessage(
              role: ChatRole.tool,
              parts: [ResolvedToolResult(callId: 'tool_0', content: '晴')],
            ),
          ],
        ),
      );
      final contents = (payload['contents'] as List)
          .cast<Map<String, dynamic>>();
      expect(contents[1]['parts'], [
        {
          'functionCall': {
            'name': 'get_weather',
            'args': {'city': '北京'},
          },
          'thoughtSignature': 'sig-1',
        },
      ]);
      // 未提供调用 ID 的 Gemini 2.x 使用函数名回填。
      expect(contents[2]['parts'], [
        {
          'functionResponse': {
            'name': 'get_weather',
            'response': {'result': '晴'},
          },
        },
      ]);
    });

    test('失败结果用 error 字段表达，不改写正文', () async {
      final payload = await buildGooglePayload(
        request(
          messages: const [
            ResolvedMessage(
              role: ChatRole.assistant,
              parts: [
                ResolvedToolCall(
                  callId: 'tool_0',
                  toolName: 'get_weather',
                  arguments: {},
                ),
              ],
            ),
            ResolvedMessage(
              role: ChatRole.tool,
              parts: [
                ResolvedToolResult(
                  callId: 'tool_0',
                  content: '超时',
                  isError: true,
                ),
              ],
            ),
          ],
        ),
      );
      final contents = (payload['contents'] as List)
          .cast<Map<String, dynamic>>();
      expect(contents[1]['parts'], [
        {
          'functionResponse': {
            'name': 'get_weather',
            'response': {'error': '超时'},
          },
        },
      ]);
    });

    test('连续两条非工具 user 消息合并为单轮 user，不破坏 functionResponse 轮边界', () async {
      final payload = await buildGooglePayload(
        request(
          messages: const [
            ResolvedMessage(role: ChatRole.user, parts: [ResolvedText('第一条')]),
            ResolvedMessage(role: ChatRole.user, parts: [ResolvedText('补充引导')]),
          ],
        ),
      );
      final contents = (payload['contents'] as List)
          .cast<Map<String, dynamic>>();
      expect(contents, hasLength(1));
      expect(contents.single['role'], 'user');
      expect(contents.single['parts'], [
        {'text': '第一条'},
        {'text': '补充引导'},
      ]);
    });
  });

  group('GoogleSseDecoder', () {
    test('普通 part → 正文', () async {
      final chunks = await decode(
        'data: {"candidates":[{"content":{"role":"model","parts":'
        '[{"text":"你好"}]}}]}\n\n',
      ).toList();
      expect(chunks.whereType<TextDelta>().single.text, '你好');
      expect(chunks.whereType<PartStart>().single.partId, 'text_0');
    });

    test('thought:true 的 part → 思考，与正文同帧分离', () async {
      final chunks = await decode(
        'data: {"candidates":[{"content":{"role":"model","parts":'
        '[{"text":"在想","thought":true},{"text":"答案"}]}}]}\n\n',
      ).toList();
      expect(chunks.whereType<ReasoningDelta>().single.text, '在想');
      expect(chunks.whereType<TextDelta>().single.text, '答案');
      expect(chunks.whereType<PartStart>().map((start) => start.kind), [
        PartKind.reasoning,
        PartKind.text,
      ]);
    });

    test('functionCall 一次给全参数，thoughtSignature 挂在调用上', () async {
      final chunks = await decode(
        'data: {"candidates":[{"content":{"role":"model","parts":'
        '[{"functionCall":{"name":"get_weather","args":{"city":"北京"}},'
        '"thoughtSignature":"sig-1"}]}}]}\n\n'
        'data: {"candidates":[{"content":{"role":"model","parts":[]},'
        '"finishReason":"STOP"}]}\n\n',
      ).toList();
      final delta = chunks.whereType<ToolCallDelta>().single;
      expect(delta.partId, 'tool_0');
      // 响应未提供调用 ID 时，用 partId 作为块标识。
      expect(delta.callId, isNull);
      expect(delta.toolName, 'get_weather');
      expect(delta.argumentsFragment, '{"city":"北京"}');
      // 协议状态随这次调用一起交付，不再另开内容块。
      expect(delta.providerData, {'thoughtSignature': 'sig-1'});
      final toolPart = chunks
          .whereType<PartEnd>()
          .map((end) => end.part)
          .whereType<ToolCallPart>()
          .single;
      expect(toolPart.toolCallId, 'tool_0');
      expect(toolPart.providerData, {'thoughtSignature': 'sig-1'});
      // signature 只作为协议状态，不能显示为思考。
      expect(chunks.whereType<ReasoningDelta>(), isEmpty);
    });

    test('Gemini 3 返回的调用 ID 与签名一起保留，不替换成响应内序号', () async {
      final chunks = await decode(
        'data: {"candidates":[{"content":{"role":"model","parts":['
        '{"functionCall":{"id":"capture-123","name":"capture_screen","args":{}},'
        '"thoughtSignature":"sig-1"}]},"finishReason":"STOP"}]}\n\n',
      ).toList();
      final delta = chunks.whereType<ToolCallDelta>().single;
      expect(delta.partId, 'tool_0');
      expect(delta.callId, 'capture-123');
      expect(delta.providerData, {'thoughtSignature': 'sig-1'});
      final part = chunks.whereType<PartEnd>().single.part as ToolCallPart;
      expect(part.toolCallId, 'capture-123');
      expect(part.providerData, {'thoughtSignature': 'sig-1'});
    });

    test('finishReason 终态 + usageMetadata', () async {
      final chunks = await decode(
        'data: {"candidates":[{"content":{"role":"model","parts":[]},'
        '"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":5,'
        '"candidatesTokenCount":7,"totalTokenCount":15,'
        '"thoughtsTokenCount":3,"cachedContentTokenCount":2}}\n\n',
      ).toList();
      final usage = chunks.whereType<UsageChunk>().single.usage;
      expect(usage.promptTokens, 5);
      expect(usage.outputTokens, 10);
      expect(usage.totalTokens, 15);
      expect(usage.reasoningTokens, 3);
      expect(usage.cacheReadTokens, 2);
      expect(chunks.last, isA<ResponseEnd>());
      expect((chunks.last as ResponseEnd).hasVisibleContent, isFalse);
    });

    test('error 块按协议错误字段分类', () async {
      final chunks = await decode(
        'data: {"error":{"code":503,"message":"过载","status":"UNAVAILABLE"}}\n\n',
      ).toList();
      final error = chunks.whereType<ResponseError>().single.error;
      expect(error.category, ProviderErrorCategory.providerError);
      expect(error.message, '过载');
      expect(chunks.whereType<ResponseEnd>(), isEmpty);
    });

    test('上下文超限按 INVALID_ARGUMENT 之外的状态字段区分', () async {
      final chunks = await decode(
        'data: {"error":{"code":400,"message":"太长","status":"INVALID_ARGUMENT"}}\n\n',
      ).toList();
      expect(
        chunks.whereType<ResponseError>().single.error.category,
        ProviderErrorCategory.invalidRequest,
      );
    });

    test(
      '开启推理时下发 includeThoughts=true，关闭时省略；Dart/Rust MAX_TOKENS 标记 truncated',
      () async {
        final onPayload = await buildGooglePayload(
          request(effort: ReasoningEffort.low),
          supportsReasoning: true,
        );
        expect(onPayload['generationConfig']['thinkingConfig'], {
          'thinkingBudget': 1024,
          'includeThoughts': true,
        });
        final offPayload = await buildGooglePayload(
          request(effort: ReasoningEffort.off),
          supportsReasoning: true,
        );
        expect(offPayload['generationConfig']['thinkingConfig'], {
          'thinkingBudget': 0,
        });

        final raw = utf8.encode(
          'data: {"candidates":[{"content":{"parts":[{"text":"半截"}]},"finishReason":"MAX_TOKENS"}]}\n\n',
        );
        for (final chunks in [
          await GoogleSseDecoder.decode(Stream.value(raw)).toList(),
          PhaseNetClient.decodeSseBytes(ApiProtocol.googleGenerativeAi, raw),
        ]) {
          final end = chunks.whereType<ResponseEnd>().single;
          expect(end.complete, isFalse);
          expect(end.truncated, isTrue);
        }
      },
    );

    test(
      'OpenCode Google 协议 listModels 遇 404 时回退到同级 /openai/v1/models',
      () async {
        final seenUris = <Uri>[];
        final dio = Dio();
        dio.interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              seenUris.add(options.uri);
              if (options.uri.path.endsWith('/google/v1beta/models')) {
                handler.reject(
                  DioException(
                    requestOptions: options,
                    type: DioExceptionType.badResponse,
                    response: Response<dynamic>(
                      requestOptions: options,
                      statusCode: 404,
                      data: {
                        'error': {'message': 'Not Found'},
                      },
                    ),
                  ),
                );
                return;
              }
              expect(options.headers['Authorization'], 'Bearer test-key');
              handler.resolve(
                Response<Map<String, dynamic>>(
                  requestOptions: options,
                  statusCode: 200,
                  data: {
                    'data': [
                      {'id': 'deepseek-v4.1-flash'},
                    ],
                  },
                ),
              );
            },
          ),
        );
        final provider = GoogleGenerativeAiProvider(
          profile: ProviderProfile(
            id: 'oc-g',
            name: 'OpenCode Go',
            protocol: ApiProtocol.googleGenerativeAi,
            baseUrl: 'https://opencode.ai/inference/go/google',
            createdAt: DateTime(2026),
          ),
          apiKey: 'test-key',
          dio: dio,
        );
        final models = await provider.listModels();
        expect(models.map((m) => m.id), ['deepseek-v4.1-flash']);
        expect(seenUris.map((u) => u.path), [
          '/inference/go/google/v1beta/models',
          '/inference/go/openai/v1/models',
        ]);
      },
    );
  });
}

class _WeatherTool implements ToolDefinition {
  const _WeatherTool();

  @override
  String get name => 'get_weather';

  @override
  String get description => '查天气';

  @override
  Map<String, dynamic> get inputSchema => {'type': 'object'};

  @override
  Set<String> get requiredCapabilities => const {};

  @override
  ToolPolicy get defaultPolicy => ToolPolicy.allow;

  @override
  String describeAction(Map<String, dynamic> arguments) => '查天气 $arguments';
}

const _weatherTool = _WeatherTool();
