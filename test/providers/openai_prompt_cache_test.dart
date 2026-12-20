import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/native/phase_net_client.dart';
import 'package:phase/data/datasources/local/prompt_cache_key.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/model_catalog.dart';
import 'package:phase/data/models/model_cost.dart';
import 'package:phase/data/models/model_request_record.dart';
import 'package:phase/data/models/provider_gateway.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/token_usage.dart';
import 'package:phase/data/models/tool_arguments_json.dart';
import 'package:phase/providers/openai_cache_routing.dart';
import 'package:phase/providers/openai_responses/cache_diagnostics.dart';
import 'package:phase/providers/openai_responses/responses_decoder.dart';
import 'package:phase/providers/request_plan.dart';
import 'package:phase/providers/usage_decoder.dart';

import '../support/fake_secure_storage.dart';

const _request = ChatRequest(
  modelId: 'gpt-6.3-astra',
  messages: [],
  cacheScope: 'chat:private',
);
final _profile = ProviderProfile(
  id: 'p',
  name: 'Test',
  baseUrl: 'https://api.openai.com/v1',
  protocol: ApiProtocol.openaiResponses,
  createdAt: DateTime(2026),
);
String _event(Object event) => 'data: ${jsonEncode(event)}\n\n';

const _catalog = ModelCatalog(
  providers: {
    'openai': {
      'gpt-6.3-astra': ModelCatalogEntry(
        contextWindow: 100000,
        maxOutputTokens: 10000,
        cost: ModelCostSpec(input: 8, output: 40, cacheRead: 0.4),
      ),
    },
  },
);

List<ResolvedPart> _resolveParts(List<ChatChunk> events) {
  final parts = decodeMessageParts(
    jsonDecode(
      encodeMessageParts(
        events.whereType<PartEnd>().map((e) => e.part).toList(),
      ),
    ),
  );
  return [
    for (final part in parts)
      switch (part) {
        TextPart() => ResolvedText(part.text, providerData: part.providerData),
        ReasoningPart() => ResolvedReasoning(
          part.publicText,
          providerData: part.providerData,
        ),
        ToolCallPart() => ResolvedToolCall(
          callId: part.toolCallId,
          toolName: 'read',
          arguments: const {},
          providerData: part.providerData,
        ),
        _ => throw StateError('unexpected part'),
      },
  ];
}

void main() {
  for (final complete in [false, true]) {
    test(
      'Dart/Rust：混合索引在${complete ? "最终快照补齐后排序" : "缺少最终快照时保持首现顺序"}',
      () async {
        const reasoning = {'type': 'reasoning', 'id': 'rs_1', 'summary': []};
        const message = {
          'type': 'message',
          'id': 'msg_1',
          'role': 'assistant',
          'phase': 'commentary',
          'content': [
            {'type': 'output_text', 'text': '旁白', 'annotations': []},
          ],
        };
        const tool = {
          'type': 'function_call',
          'id': 'fc_1',
          'call_id': 'call_1',
          'name': 'read',
          'arguments': '{}',
        };
        const reordered = [reasoning, tool, message];
        final bytes = utf8.encode(
          [
            {
              'type': 'response.output_item.done',
              'output_index': 0,
              'item': reasoning,
            },
            {
              'type': 'response.output_item.done',
              'output_index': 3,
              'item': message,
            },
            {'type': 'response.output_item.done', 'item': tool},
            {
              'type': 'response.completed',
              'response': {if (complete) 'output': reordered},
            },
          ].map(_event).join(),
        );
        for (final events in [
          await ResponsesSseDecoder.decode(Stream.value(bytes)).toList(),
          PhaseNetClient.decodeSseBytes(ApiProtocol.openaiResponses, bytes),
        ]) {
          final parts = _resolveParts(events);
          final payload = await buildResponsesPayload(
            _request.copyWith(
              messages: [
                ResolvedMessage(
                  role: ChatRole.assistant,
                  parts: parts,
                  sameModel: true,
                ),
              ],
            ),
          );
          expect(
            payload['input'],
            complete ? reordered : [reasoning, message, tool],
          );
          final meta = parts.whereType<ResolvedToolCall>().single.providerData!;
          expect(meta['outputIndex'], complete ? 1 : null);
          expect(meta['itemOrder'], 2);
        }
      },
    );
  }

  test('新模型漏报写入时只保留读取，不推导普通输入或估价，零输入保留报告但不影响比例', () async {
    final raw = UsageDecoder(ApiProtocol.openaiResponses).add({
      'input_tokens': 100,
      'input_tokens_details': {'cached_tokens': 20},
      'output_tokens': 10,
    })!;
    Future<TokenUsage> normalized(String model) async =>
        (await normalizeOpenAiUsage(
                  Stream.value(UsageChunk(usage: raw)),
                  model,
                ).single
                as UsageChunk)
            .usage;
    final usage = await normalized(_request.modelId);
    expect(usage.uncachedInputTokens, isNull);
    expect(usage.cacheReadTokens, 20);
    expect((await normalized('gpt-4.1')).uncachedInputTokens, 80);
    ModelRequestRecord record(String id, TokenUsage usage) =>
        ModelRequestRecord(
          id: id,
          conversationId: 'c',
          profileId: 'p',
          protocol: ApiProtocol.openaiResponses.name,
          requestedModelId: _request.modelId,
          startedAt: DateTime(2026),
          createdAt: DateTime(2026),
          usage: usage,
        );
    expect(
      estimateRequestCost(record('old', raw), catalog: _catalog).status,
      CostEstimateStatus.missingUsage,
    );
    final totals = RequestUsageTotals([
      record('a', usage),
      record('b', const TokenUsage(promptTokens: 0, cacheReadTokens: 0)),
    ]);
    expect(totals.cacheRequests, hasLength(2));
    expect(RequestUsageTotals([totals.requests.last]).cacheHitRate, isNull);
    expect(totals.cacheHitRate, 0.2);
  });

  test('参数只保留等价 JSON 的排版，不回传重复键、过时参数或字符串中的空格变化', () {
    const formatted = r' { "x" : [1, 2], "y": "a b" } ';
    final arguments = jsonDecode(formatted) as Map<String, dynamic>;
    expect(encodeToolArguments(arguments, formatted), formatted);
    for (final invalid in [
      formatted.replaceFirst('1, 2', '1, 3'),
      formatted.replaceFirst('a b', 'a  b'),
      formatted.replaceFirst('"x"', '"x": false, "x"'),
      formatted.padRight(65537),
    ]) {
      expect(encodeToolArguments(arguments, invalid), jsonEncode(arguments));
    }
  });

  test('Dart/Rust：快照补全、交错输出与展示换行经 JSON 往返后保持原始前缀', () async {
    const output = [
      {
        'type': 'reasoning',
        'id': 'rs_1',
        'encrypted_content': 'hidden',
        'summary': [],
      },
      {
        'type': 'message',
        'id': 'msg_1',
        'status': 'completed',
        'role': 'assistant',
        'phase': 'commentary',
        'content': [
          {'type': 'output_text', 'text': '开始', 'annotations': []},
          {'type': 'output_text', 'text': '\n\n保留原换行', 'annotations': []},
        ],
      },
      {'type': 'reasoning', 'id': 'rs_2', 'summary': []},
      {
        'type': 'function_call',
        'id': 'fc_a',
        'call_id': 'call_a',
        'name': 'read',
        'arguments': '{}',
      },
      {
        'type': 'function_call',
        'id': 'fc_b',
        'call_id': 'call_b',
        'name': 'read',
        'arguments': '{}',
      },
    ];
    final stream = [
      {
        'type': 'response.output_item.added',
        'output_index': 1,
        'item': {'type': 'message', 'id': 'msg_1'},
      },
      {
        'type': 'response.output_text.delta',
        'item_id': 'msg_1',
        'content_index': 0,
        'delta': '开',
      },
      {
        'type': 'response.output_item.done',
        'output_index': 1,
        'item': output[1],
      },
      {
        'type': 'response.completed',
        'response': {
          'id': 'resp_1',
          'output': output,
          'input_transformations': [
            {
              'type': 'reasoning',
              'action': 'removed',
              'reason': 'prefix_mismatch',
            },
          ],
          'prompt_cache_diagnostics': {
            'type': 'cache_miss',
            'reason': 'tools_changed',
          },
          'usage': {
            'input_tokens': 12000,
            'output_tokens': 10,
            'input_tokens_details': {
              'cached_tokens': 4000,
              'cache_write_tokens': 7000,
              'cache_write_tokens_details': {
                'ttl_30m_tokens': 3000,
                'ttl_12h_tokens': 4000,
              },
            },
          },
        },
      },
    ].map(_event).join();
    final bytes = utf8.encode(stream);
    for (final events in [
      await ResponsesSseDecoder.decode(Stream.value(bytes)).toList(),
      PhaseNetClient.decodeSseBytes(ApiProtocol.openaiResponses, bytes),
    ]) {
      expect(events.whereType<ResponseEnd>().single.cacheComparison, {
        'id': 'resp_1',
        'type': 'cache_miss',
        'reason': 'tools_changed',
        'removed': 1,
      });
      final resolved = _resolveParts(events);
      Future<List> replay(bool same) async =>
          (await buildResponsesPayload(
                _request.copyWith(
                  messages: [
                    ResolvedMessage(
                      role: ChatRole.assistant,
                      parts: resolved,
                      sameModel: same,
                    ),
                    const ResolvedMessage(
                      role: ChatRole.tool,
                      parts: [
                        ResolvedToolResult(callId: 'call_b', content: 'ok'),
                      ],
                    ),
                  ],
                ),
              ))['input']
              as List;
      final input = await replay(true);
      expect(input.take(5), output);
      expect(input.last['call_id'], 'call_b');
      final fallback = jsonEncode(await replay(false));
      for (final field in ['msg_1', 'fc_a', 'commentary', 'hidden', 'rs_2']) {
        expect(fallback, isNot(contains(field)));
      }
      final usage = TokenUsage.fromJson(
        events.whereType<UsageChunk>().last.usage.toJson(),
      );
      expect(usage.uncachedInputTokens, 1000);
      expect(usage.cacheWriteTokens, 7000);
      expect(usage.cacheWrite30mTokens, 3000);
      expect(usage.cacheWrite12hTokens, 4000);
      expect(usage.totalTokens, 12010);
      final estimate = estimateRequestCost(
        ModelRequestRecord(
          id: 'id',
          conversationId: 'c',
          profileId: 'p',
          protocol: ApiProtocol.openaiResponses.name,
          requestedModelId: _request.modelId,
          createdAt: DateTime(2026),
          usage: usage,
        ),
        catalog: _catalog,
      );
      expect(estimate.totalUsd, closeTo(0.1196 + 0.0004, 1e-10));
    }
  });

  test('兼容旧库，匿名文本不跨工具边界合并，跨模型不回传私有数据', () async {
    final old = TextPart.fromJson({'text': 'a'});
    expect(old.providerData, isNull);
    final payload = await buildResponsesPayload(
      _request.copyWith(
        messages: const [
          ResolvedMessage(
            role: ChatRole.assistant,
            parts: [
              ResolvedText('a'),
              ResolvedToolCall(callId: 'call', toolName: 'read', arguments: {}),
              ResolvedText('b'),
            ],
          ),
        ],
      ),
    );
    expect((payload['input'] as List).map((e) => e['type'] ?? e['role']), [
      'assistant',
      'function_call',
      'assistant',
    ]);
  });

  test('路由按来源隔离，未知端点不注入，手动请求参数优先', () async {
    final plan = await planRequest(_profile, _request);
    final payload = plan.payload;
    const custom = 'https://api.openai.com.example/v1/responses';
    const official = 'https://api.openai.com/v1/responses';
    final profile = _profile.copyWith(
      gatewayConfig: const ProviderGatewayConfig(
        promptCacheRouting: PromptCacheRouting.bodyKey,
      ),
    );

    final storage = FakeSecureStorage();
    final cacheKey = PromptCacheKey(storage);
    Future<RoutedRequest> route(
      ProviderProfile provider,
      ChatRequest request,
      String endpoint, {
      Map<String, dynamic>? body,
      Map<String, String> headers = const {},
      PromptCacheKey? key,
    }) => routePromptCache(
      provider,
      request,
      Uri.parse(endpoint),
      body ?? payload,
      headers,
      cacheKey: key ?? cacheKey,
    );

    expect(
      (await route(_profile, plan.prepared, official)).payload,
      same(payload),
    );
    expect(
      (await route(_profile, plan.prepared, custom)).payload,
      same(payload),
    );
    expect(
      (await route(
        _profile.copyWith(
          gatewayConfig: const ProviderGatewayConfig(
            promptCacheRouting: PromptCacheRouting.omit,
          ),
        ),
        plan.prepared,
        'https://api.x.ai/v1/responses',
      )).payload,
      same(payload),
    );
    expect(storage.values, isEmpty);
    final concurrent = await Future.wait([
      route(profile, _request, custom),
      route(profile, plan.prepared, custom),
    ]);
    final key = concurrent.first.payload['prompt_cache_key'];
    expect(key, matches(RegExp(r'^pc_[a-f0-9]{48}$')));
    expect(concurrent.last.payload['prompt_cache_key'], key);
    expect(
      (await route(
        profile,
        const ChatRequest(
          modelId: 'gpt-6.3-astra',
          messages: [],
          cacheScope: 'sub:private',
        ),
        custom,
      )).payload['prompt_cache_key'],
      isNot(key),
    );
    expect(
      (await route(
        profile,
        _request,
        custom,
        key: PromptCacheKey(storage),
      )).payload['prompt_cache_key'],
      key,
    );
    expect(
      (await route(profile, _request, official)).payload['prompt_cache_key'],
      isNot(key),
    );
    expect(
      (await route(
        profile,
        _request,
        custom,
        key: PromptCacheKey(FakeSecureStorage()),
      )).payload['prompt_cache_key'],
      isNot(key),
    );
    final corrupted = FakeSecureStorage({
      storage.values.keys.single: 'invalid',
    });
    expect(
      (await route(
        profile,
        _request,
        custom,
        key: PromptCacheKey(corrupted),
      )).payload,
      same(payload),
    );
    expect(corrupted.values.values.single, 'invalid');
    expect(
      (await route(
        profile,
        _request,
        official,
        headers: {'X-Session-ID': 'manual'},
      )).payload,
      same(payload),
    );
    const router = 'https://openrouter.ai/api/v1/chat/completions';
    expect((await route(_profile, _request, router)).headers.keys, [
      'x-session-id',
    ]);
    expect(
      (await route(
        _profile,
        _request,
        router,
        body: {'session_id': 'manual'},
      )).headers,
      isEmpty,
    );
    expect(
      (await route(
        _profile,
        const ChatRequest(modelId: 'gpt-4.1', messages: [], cacheScope: 's'),
        official,
      )).payload,
      contains('prompt_cache_key'),
    );
    expect(
      (await route(
        profile,
        const ChatRequest(modelId: 'gpt-4.1', messages: []),
        official,
      )).payload,
      same(payload),
    );
    expect(payload, isNot(contains('prompt_cache_key')));

    // OpenCode 全四协议自动注入 x-opencode-session: ses_...，且不污染请求体。
    for (final endpoint in const [
      'https://opencode.ai/inference/openai/v1/chat/completions',
      'https://opencode.ai/inference/go/openai/v1/chat/completions',
      'https://opencode.ai/inference/go/openai/v1/responses',
      'https://opencode.ai/inference/go/anthropic/v1/messages',
      'https://opencode.ai/inference/go/google/v1beta/models/gemini-4-argon:streamGenerateContent?alt=sse',
      'https://opencode.ai/zen/v1/chat/completions',
      'https://opencode.ai/zen/go/v1/chat/completions',
    ]) {
      final routed = await route(_profile, _request, endpoint);
      expect(routed.payload, same(payload));
      expect(
        routed.headers['x-opencode-session'],
        matches(RegExp(r'^ses_[a-f0-9]{48}$')),
      );
      expect(routed.headers.containsKey('x-session-id'), isFalse);
    }
    // 非对话路径与伪造域名在 auto 下不自动注入；手动配置头与 omit 模式优先生效。
    for (final skipped in const [
      'https://opencode.ai/inference/go/openai/v1/models',
      'https://opencode.ai/inference/go/openai/v1/embeddings',
      'https://opencode.ai.example/inference/go/openai/v1/chat/completions',
      'http://opencode.ai/inference/go/openai/v1/chat/completions',
    ]) {
      final routed = await route(_profile, _request, skipped);
      expect(routed.headers, isEmpty);
      expect(routed.payload, same(payload));
    }
    final manualOpenCodeHeader = await route(
      _profile,
      _request,
      'https://opencode.ai/inference/go/openai/v1/chat/completions',
      headers: {'X-OpenCode-Session': 'ses_manual'},
    );
    expect(manualOpenCodeHeader.headers, {'X-OpenCode-Session': 'ses_manual'});
    // 安全存储损坏时，OpenCode 会话头降级为进程内临时密钥而不覆写存储，避免 400 MissingSessionID。
    final degradedOpenCode = await route(
      _profile,
      _request,
      'https://opencode.ai/inference/go/openai/v1/chat/completions',
      key: PromptCacheKey(corrupted),
    );
    expect(
      degradedOpenCode.headers['x-opencode-session'],
      matches(RegExp(r'^ses_[a-f0-9]{48}$')),
    );
    expect(corrupted.values.values.single, 'invalid');
    expect(
      (await route(
        _profile.copyWith(
          gatewayConfig: const ProviderGatewayConfig(
            promptCacheRouting: PromptCacheRouting.omit,
          ),
        ),
        _request,
        'https://opencode.ai/inference/go/openai/v1/chat/completions',
      )).headers,
      isEmpty,
    );
    // 显式选择 opencodeSessionHeader 可用于自定义代理；非 OpenAI 协议忽略 bodyKey。
    final customProxy = await route(
      _profile.copyWith(
        gatewayConfig: const ProviderGatewayConfig(
          promptCacheRouting: PromptCacheRouting.opencodeSessionHeader,
        ),
      ),
      _request,
      'https://proxy.example/inference/go/openai/v1/chat/completions',
    );
    expect(
      customProxy.headers['x-opencode-session'],
      matches(RegExp(r'^ses_[a-f0-9]{48}$')),
    );
    for (final nonOpenAi in const [
      ApiProtocol.anthropicMessages,
      ApiProtocol.googleGenerativeAi,
    ]) {
      final nonOpenAiBodyKey = await route(
        profile.copyWith(protocol: nonOpenAi),
        _request,
        custom,
      );
      expect(nonOpenAiBodyKey.payload, same(payload));
      expect(nonOpenAiBodyKey.headers, isEmpty);
    }
  });

  test('比较诊断仅在同一身份正常完成后注入，计量指纹不变且比较 ID 不落库', () async {
    final plan = await planRequest(_profile, _request);
    final trace = CacheDiagnostics();
    final prepared = plan.prepared;
    expect(trace.prepare(_profile, prepared, 'a'), same(prepared));
    trace.finish(const ResponseEnd(cacheComparison: {'id': 'resp_good'}));
    final next = trace.prepare(_profile, prepared, 'a');
    expect(next.preparedPayload!['prompt_cache_options'], {
      'comparison_response_id': 'resp_good',
    });
    final replayPlan = RequestPlan(next, next.preparedPayload!, _profile);
    expect(replayPlan.configurationFingerprint, plan.configurationFingerprint);
    expect(
      jsonEncode(replayPlan.configurationSnapshot),
      isNot(contains('resp_good')),
    );
    trace.finish(
      const ResponseEnd(
        complete: false,
        cacheComparison: {'id': 'resp_failed'},
      ),
    );
    expect(
      trace.prepare(_profile, prepared, 'a').preparedPayload,
      next.preparedPayload,
    );
    expect(trace.prepare(_profile, prepared, 'b'), same(prepared));
    expect(
      CacheDiagnostics.supportsComparison(
        'https://api.openai.com.example/v1',
        _request.modelId,
      ),
      isFalse,
    );
  });
}
