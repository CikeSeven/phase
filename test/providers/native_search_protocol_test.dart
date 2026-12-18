import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/openai_compat.dart';
import 'package:phase/data/models/provider_gateway.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/providers/anthropic_messages/anthropic_decoder.dart';
import 'package:phase/providers/google_generative_ai/google_decoder.dart';
import 'package:phase/providers/openai_completions/openai_completions_provider.dart';
import 'package:phase/providers/openai_responses/responses_decoder.dart';

class _StubTool implements ToolDefinition {
  const _StubTool(this.name);

  @override
  final String name;
  @override
  String get description => 'stub tool';
  @override
  Map<String, dynamic> get inputSchema => const {'type': 'object'};
  @override
  Set<String> get requiredCapabilities => const {};
  @override
  ToolPolicy get defaultPolicy => ToolPolicy.allow;
  @override
  String describeAction(Map<String, dynamic> arguments) => name;
}

ChatRequest _baseRequest({
  ResolvedNativeSearch? nativeSearch,
  List<ToolDefinition> tools = const [],
  List<ResolvedMessage>? messages,
}) => ChatRequest(
  modelId: 'test-model',
  systemPrompt: 'system',
  messages:
      messages ??
      const [
        ResolvedMessage(role: ChatRole.user, parts: [ResolvedText('hello')]),
      ],
  tools: tools,
  nativeSearch: nativeSearch,
);

void main() {
  group('NativeSearchConfig 推断与序列化', () {
    test('JSON 往返保留非默认参数并正确夹紧 maxUses', () {
      const cfg = ProviderNativeSearchConfig(
        enabled: true,
        strategy: NativeSearchStrategy.openaiResponses,
        accessMode: NativeSearchAccessMode.indexed,
        contextSize: NativeSearchContextSize.high,
        maxUses: 12,
        includeXSearch: true,
        qwenStrategy: QwenSearchStrategy.agent,
      );
      final decoded = ProviderNativeSearchConfig.fromJson(cfg.toJson());
      expect(decoded.enabled, isTrue);
      expect(decoded.strategy, NativeSearchStrategy.openaiResponses);
      expect(decoded.accessMode, NativeSearchAccessMode.indexed);
      expect(decoded.contextSize, NativeSearchContextSize.high);
      expect(decoded.maxUses, 12);
      expect(decoded.includeXSearch, isTrue);
      expect(decoded.qwenStrategy, QwenSearchStrategy.agent);

      final clamped = ProviderNativeSearchConfig.fromJson(const {
        'enabled': true,
        'maxUses': 999,
      });
      expect(clamped.maxUses, 20);
    });

    test('按协议与已知服务商自动推断，未知自定义 OpenAI 网关返回 null', () {
      expect(
        inferNativeSearchStrategy(
          protocol: ApiProtocol.openaiResponses,
          presetId: 'custom',
          baseUrl: 'https://relay.example.com/v1',
        ),
        NativeSearchStrategy.openaiResponses,
      );
      expect(
        inferNativeSearchStrategy(
          protocol: ApiProtocol.openaiCompletions,
          presetId: 'deepseek',
          baseUrl: 'https://api.deepseek.com/v1',
        ),
        NativeSearchStrategy.deepseekSearchApi,
      );
      expect(
        inferNativeSearchStrategy(
          protocol: ApiProtocol.openaiCompletions,
          presetId: 'custom',
          baseUrl: 'https://api.perplexity.ai',
        ),
        NativeSearchStrategy.providerBuiltin,
      );
      expect(
        inferNativeSearchStrategy(
          protocol: ApiProtocol.openaiCompletions,
          presetId: 'custom',
          baseUrl: 'https://unknown-relay.example.com/v1',
        ),
        isNull,
      );
      // 跨协议非法组合被 resolveNativeSearch 过滤。
      expect(
        resolveNativeSearch(
          protocol: ApiProtocol.googleGenerativeAi,
          presetId: 'google',
          baseUrl: 'https://generativelanguage.googleapis.com',
          config: const ProviderNativeSearchConfig(
            enabled: true,
            strategy: NativeSearchStrategy.qwenEnableSearch,
          ),
        ),
        isNull,
      );
    });
  });

  group('四协议原生搜索请求体注入', () {
    test(
      'OpenAI Responses / Codex 支持 live、cached、indexed、minimal 与 xAI x_search',
      () async {
        final live = await buildResponsesPayload(
          _baseRequest(
            nativeSearch: const ResolvedNativeSearch(
              strategy: NativeSearchStrategy.openaiResponses,
              accessMode: NativeSearchAccessMode.live,
              contextSize: NativeSearchContextSize.medium,
            ),
          ),
          supportsReasoning: false,
        );
        expect(live['tools'], [
          {
            'type': 'web_search',
            'external_web_access': true,
            'search_context_size': 'medium',
          },
        ]);

        final cached = await buildResponsesPayload(
          _baseRequest(
            nativeSearch: const ResolvedNativeSearch(
              strategy: NativeSearchStrategy.openaiResponses,
              accessMode: NativeSearchAccessMode.cached,
            ),
          ),
          supportsReasoning: false,
        );
        expect(cached['tools'], [
          {'type': 'web_search', 'external_web_access': false},
        ]);

        final indexed = await buildResponsesPayload(
          _baseRequest(
            nativeSearch: const ResolvedNativeSearch(
              strategy: NativeSearchStrategy.openaiResponses,
              accessMode: NativeSearchAccessMode.indexed,
            ),
          ),
          supportsReasoning: false,
        );
        expect(indexed['tools'], [
          {
            'type': 'web_search',
            'external_web_access': true,
            'indexed_web_access': true,
          },
        ]);

        final minimal = await buildResponsesPayload(
          _baseRequest(
            nativeSearch: const ResolvedNativeSearch(
              strategy: NativeSearchStrategy.openaiResponses,
              accessMode: NativeSearchAccessMode.minimal,
            ),
          ),
          supportsReasoning: false,
        );
        expect(minimal['tools'], [
          {'type': 'web_search'},
        ]);

        final xai = await buildResponsesPayload(
          _baseRequest(
            nativeSearch: const ResolvedNativeSearch(
              strategy: NativeSearchStrategy.xaiLiveSearch,
              includeXSearch: true,
            ),
          ),
          supportsReasoning: false,
        );
        expect(xai['tools'], [
          {'type': 'web_search'},
          {'type': 'x_search'},
        ]);
      },
    );

    test(
      'Anthropic / DeepSeek 注入 web_search_20250305 且缓存断点留在最后一个自定义工具',
      () async {
        final payload = await buildAnthropicPayload(
          _baseRequest(
            tools: const [_StubTool('read_file')],
            nativeSearch: const ResolvedNativeSearch(
              strategy: NativeSearchStrategy.anthropicWebSearch,
              maxUses: 7,
            ),
          ),
          supportsReasoning: false,
          cacheRetention: AnthropicCacheRetention.short,
        );
        final tools = payload['tools'] as List;
        expect(tools, hasLength(2));
        expect((tools[0] as Map)['name'], 'read_file');
        expect((tools[0] as Map)['cache_control'], {'type': 'ephemeral'});
        expect(tools[1], {
          'type': 'web_search_20250305',
          'name': 'web_search',
          'max_uses': 7,
        });
      },
    );

    test('Google Gemini 注入 google_search 并与 functionDeclarations 共存', () async {
      final payload = await buildGooglePayload(
        _baseRequest(
          tools: const [_StubTool('web_fetch')],
          nativeSearch: const ResolvedNativeSearch(
            strategy: NativeSearchStrategy.googleSearch,
          ),
        ),
        supportsReasoning: false,
      );
      final tools = payload['tools'] as List;
      expect(tools, hasLength(2));
      expect((tools[0] as Map).containsKey('functionDeclarations'), isTrue);
      expect(tools[1], {'google_search': <String, dynamic>{}});
    });

    test('OpenAI Completions 覆盖 OpenRouter、Qwen、智谱、Moonshot、OpenAI Chat、xAI、火山方舟与服务端自带', () async {
      final openRouter = await buildCompletionsPayload(
        _baseRequest(
          nativeSearch: const ResolvedNativeSearch(
            strategy: NativeSearchStrategy.openRouterWeb,
            maxUses: 6,
          ),
        ),
        compat: const OpenAiCompat(),
        supportsReasoning: false,
      );
      expect(openRouter['plugins'], [
        {'id': 'web', 'max_results': 6},
      ]);

      final qwen = await buildCompletionsPayload(
        _baseRequest(
          nativeSearch: const ResolvedNativeSearch(
            strategy: NativeSearchStrategy.qwenEnableSearch,
            qwenStrategy: QwenSearchStrategy.max,
          ),
        ),
        compat: const OpenAiCompat(),
        supportsReasoning: false,
      );
      expect(qwen['enable_search'], isTrue);
      expect(qwen['search_options'], {
        'enable_source': true,
        'search_strategy': 'max',
      });

      final zhipu = await buildCompletionsPayload(
        _baseRequest(
          nativeSearch: const ResolvedNativeSearch(
            strategy: NativeSearchStrategy.zhipuWebSearch,
          ),
        ),
        compat: const OpenAiCompat(),
        supportsReasoning: false,
      );
      expect(zhipu['tools'], [
        {
          'type': 'web_search',
          'web_search': {'enable': true, 'search_result': true},
        },
      ]);

      final moonshot = await buildCompletionsPayload(
        _baseRequest(
          tools: const [_StubTool(r'$web_search')],
          nativeSearch: const ResolvedNativeSearch(
            strategy: NativeSearchStrategy.moonshotBuiltinSearch,
          ),
          messages: const [
            ResolvedMessage(role: ChatRole.user, parts: [ResolvedText('搜一下')]),
            ResolvedMessage(
              role: ChatRole.assistant,
              parts: [
                ResolvedToolCall(
                  callId: 'call_ws',
                  toolName: r'$web_search',
                  arguments: {'query': 'kimi'},
                ),
              ],
            ),
            ResolvedMessage(
              role: ChatRole.tool,
              parts: [
                ResolvedToolResult(
                  callId: 'call_ws',
                  content: '{"query":"kimi"}',
                  isError: false,
                ),
              ],
            ),
          ],
        ),
        compat: const OpenAiCompat(),
        supportsReasoning: false,
      );
      expect(moonshot['tools'], [
        {
          'type': 'builtin_function',
          'function': {'name': r'$web_search'},
        },
      ]);
      final toolMsg = (moonshot['messages'] as List).last as Map;
      expect(toolMsg['role'], 'tool');
      expect(toolMsg['name'], r'$web_search');

      final openaiChat = await buildCompletionsPayload(
        _baseRequest(
          nativeSearch: const ResolvedNativeSearch(
            strategy: NativeSearchStrategy.openaiChatWebSearch,
            contextSize: NativeSearchContextSize.high,
          ),
        ),
        compat: const OpenAiCompat(),
        supportsReasoning: false,
      );
      expect(openaiChat['web_search_options'], {'search_context_size': 'high'});

      final xai = await buildCompletionsPayload(
        _baseRequest(
          nativeSearch: const ResolvedNativeSearch(
            strategy: NativeSearchStrategy.xaiLiveSearch,
          ),
        ),
        compat: const OpenAiCompat(),
        supportsReasoning: false,
      );
      expect(xai['search_parameters'], {
        'mode': 'auto',
        'return_citations': true,
      });

      final volc = await buildCompletionsPayload(
        _baseRequest(
          nativeSearch: const ResolvedNativeSearch(
            strategy: NativeSearchStrategy.volcengineWebSearch,
          ),
        ),
        compat: const OpenAiCompat(),
        supportsReasoning: false,
      );
      expect(volc['web_search_options'], {'enable': true});

      final builtin = await buildCompletionsPayload(
        _baseRequest(
          nativeSearch: const ResolvedNativeSearch(
            strategy: NativeSearchStrategy.providerBuiltin,
          ),
        ),
        compat: const OpenAiCompat(),
        supportsReasoning: false,
      );
      expect(builtin.containsKey('tools'), isFalse);
      expect(builtin.containsKey('plugins'), isFalse);
      expect(builtin.containsKey('enable_search'), isFalse);
    });
  });
}
