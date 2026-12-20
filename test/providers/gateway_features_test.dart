import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/provider_error.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/openai_compat.dart';
import 'package:phase/data/models/provider_gateway.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/reasoning_effort.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/repositories/provider_credential_resolver.dart';
import 'package:phase/providers/anthropic_messages/anthropic_decoder.dart';
import 'package:phase/providers/anthropic_messages/anthropic_messages_provider.dart';
import 'package:phase/providers/embedding_provider.dart';
import 'package:phase/providers/google_generative_ai/google_decoder.dart';
import 'package:phase/providers/google_generative_ai/google_generative_ai_provider.dart';
import 'package:phase/providers/openai_completions/openai_completions_provider.dart';
import 'package:phase/providers/openai_responses/openai_responses_provider.dart';
import 'package:phase/providers/openai_responses/responses_decoder.dart';
import 'package:phase/providers/provider_headers.dart';
import 'package:phase/providers/request_plan.dart';

import '../support/fake_secure_storage.dart';

class _DummyTool implements ToolDefinition {
  const _DummyTool();

  @override
  String get name => 'ping';

  @override
  String get description => 'ping tool';

  @override
  Map<String, dynamic> get inputSchema => const {'type': 'object'};

  @override
  Set<String> get requiredCapabilities => const {};

  @override
  ToolPolicy get defaultPolicy => ToolPolicy.allow;

  @override
  String describeAction(Map<String, dynamic> arguments) => 'ping';
}

void main() {
  ChatRequest baseRequest({
    ReasoningEffort effort = ReasoningEffort.off,
    double? temperature,
    double? topP,
    Map<String, dynamic>? extraBody,
  }) => ChatRequest(
    modelId: 'claude-sonnet-4-6',
    systemPrompt: '系统指令',
    messages: const [
      ResolvedMessage(role: ChatRole.user, parts: [ResolvedText('你好')]),
    ],
    tools: const [_DummyTool()],
    reasoningEffort: effort,
    temperature: temperature,
    topP: topP,
    extraBody: extraBody,
  );

  group('Anthropic Prompt Caching 策略与 thinking 采样保护', () {
    test('short(5m) / long(1h) / none 三档正确生成或省略 cache_control', () async {
      final shortPayload = await buildAnthropicPayload(
        baseRequest(),
        cacheRetention: AnthropicCacheRetention.short,
      );
      expect(
        ((shortPayload['system'] as List).single as Map)['cache_control'],
        {'type': 'ephemeral'},
      );
      expect(((shortPayload['tools'] as List).last as Map)['cache_control'], {
        'type': 'ephemeral',
      });

      final longPayload = await buildAnthropicPayload(
        baseRequest(),
        cacheRetention: AnthropicCacheRetention.long,
      );
      expect(((longPayload['system'] as List).single as Map)['cache_control'], {
        'type': 'ephemeral',
        'ttl': '1h',
      });
      expect(((longPayload['tools'] as List).last as Map)['cache_control'], {
        'type': 'ephemeral',
        'ttl': '1h',
      });
      expect(
        (((longPayload['messages'] as List).last as Map)['content'] as List)
            .last['cache_control'],
        {'type': 'ephemeral', 'ttl': '1h'},
      );

      final nonePayload = await buildAnthropicPayload(
        baseRequest(),
        cacheRetention: AnthropicCacheRetention.none,
      );
      expect(jsonEncode(nonePayload).contains('cache_control'), isFalse);
    });

    test(
      'Anthropic 开启思考时省略 temperature 与 <0.95 的 top_p，保留 >=0.95 的 top_p',
      () async {
        final thinkingLowTopP = await buildAnthropicPayload(
          baseRequest(
            effort: ReasoningEffort.medium,
            temperature: 0.7,
            topP: 0.9,
          ),
          supportsReasoning: true,
        );
        expect(thinkingLowTopP.containsKey('temperature'), isFalse);
        expect(thinkingLowTopP.containsKey('top_p'), isFalse);

        final thinkingValidTopP = await buildAnthropicPayload(
          baseRequest(
            effort: ReasoningEffort.medium,
            temperature: 0.7,
            topP: 0.96,
          ),
          supportsReasoning: true,
        );
        expect(thinkingValidTopP.containsKey('temperature'), isFalse);
        expect(thinkingValidTopP['top_p'], 0.96);

        final offThinking = await buildAnthropicPayload(
          baseRequest(effort: ReasoningEffort.off, temperature: 0.5, topP: 0.8),
          supportsReasoning: true,
        );
        expect(offThinking['temperature'], 0.5);
        expect(offThinking['top_p'], 0.8);
      },
    );
  });

  group('四协议 top_p 与 extra_body 深度合并及核心字段保护', () {
    test(
      '四协议均透传 top_p 与 extra_body，并拒绝覆盖 stream/messages/tools 等核心字段',
      () async {
        final extra = {
          'seed': 42,
          'provider': {
            'order': ['Anthropic'],
          },
          'stream': false, // 受保护，必须忽略
          'messages': <Object>[], // 受保护，必须忽略
          'tools': <Object>[], // 受保护，必须忽略
        };
        final req = baseRequest(temperature: 0.6, topP: 0.85, extraBody: extra);

        final completions = await buildCompletionsPayload(
          req,
          compat: const OpenAiCompat(),
        );
        expect(completions['top_p'], 0.85);
        expect(completions['seed'], 42);
        expect(completions['provider'], {
          'order': ['Anthropic'],
        });
        expect(completions['stream'], isTrue);
        expect((completions['messages'] as List), isNotEmpty);
        expect((completions['tools'] as List), isNotEmpty);

        final responses = await buildResponsesPayload(req);
        expect(responses['top_p'], 0.85);
        expect(responses['seed'], 42);
        expect(responses['stream'], isTrue);
        expect((responses['input'] as List), isNotEmpty);

        final anthropic = await buildAnthropicPayload(req);
        expect(anthropic['top_p'], 0.85);
        expect(anthropic['seed'], 42);
        expect(anthropic['stream'], isTrue);

        final google = await buildGooglePayload(
          baseRequest(
            effort: ReasoningEffort.medium,
            temperature: 0.6,
            topP: 0.85,
            extraBody: {
              'generationConfig': {'topK': 40},
              'safetySettings': [
                {'category': 'HARM_CATEGORY_HATE_SPEECH', 'threshold': 'OFF'},
              ],
              'contents': <Object>[], // 受保护
            },
          ),
          supportsReasoning: true,
        );
        final gen = google['generationConfig'] as Map<String, dynamic>;
        expect(gen['topP'], 0.85);
        expect(gen['topK'], 40);
        expect(gen['temperature'], 0.6);
        expect(gen['thinkingConfig'], {
          'thinkingBudget': 8192,
          'includeThoughts': true,
        });
        expect(google['safetySettings'], isNotEmpty);
        expect((google['contents'] as List), isNotEmpty);
      },
    );

    test(
      'planRequest 感知 anthropicCacheRetention 并反映到 preparedPayload 与指纹',
      () async {
        final shortProfile = ProviderProfile(
          id: 'p1',
          name: 'Claude',
          protocol: ApiProtocol.anthropicMessages,
          baseUrl: 'https://api.anthropic.com',
          gatewayConfig: const ProviderGatewayConfig(
            anthropicCacheRetention: AnthropicCacheRetention.short,
          ),
          createdAt: DateTime(2026),
        );
        final noneProfile = shortProfile.copyWith(
          gatewayConfig: const ProviderGatewayConfig(
            anthropicCacheRetention: AnthropicCacheRetention.none,
          ),
        );
        final req = baseRequest(topP: 0.9, extraBody: const {'seed': 7});
        final planShort = await planRequest(shortProfile, req);
        final planNone = await planRequest(noneProfile, req);
        expect(planShort.payload['seed'], 7);
        expect(jsonEncode(planShort.payload).contains('cache_control'), isTrue);
        expect(jsonEncode(planNone.payload).contains('cache_control'), isFalse);
        expect(planShort.inputFingerprint, isNot(planNone.inputFingerprint));
      },
    );

    test('parseExtraBodyJson 与代理 URL 解析校验边界清晰', () {
      expect(parseExtraBodyJson('').value, isNull);
      expect(parseExtraBodyJson('').error, isNull);
      expect(parseExtraBodyJson('{invalid').error, isNotNull);
      expect(parseExtraBodyJson('[1,2]').error, isNotNull);
      expect(parseExtraBodyJson('{"stream": false}').error, contains('stream'));
      expect(parseExtraBodyJson('{"seed": 123}').value, {'seed': 123});

      final parsedSocks = ProviderProxyConfig.parseUrl(
        'socks5h://user%40a:p%3Ass@127.0.0.1:1080',
      );
      expect(parsedSocks, isNotNull);
      expect(parsedSocks!.mode, ProxyMode.socks5);
      expect(parsedSocks.host, '127.0.0.1');
      expect(parsedSocks.port, 1080);
      expect(parsedSocks.username, 'user@a');
      expect(parsedSocks.password, 'p:ss');
      expect(ProviderProxyConfig.parseUrl('ftp://127.0.0.1:21'), isNull);
    });
  });

  group('请求头合并、多 Key 轮询与脱敏', () {
    test('mergeProviderHeaders 大小写不敏感覆盖且无重复头', () {
      final merged = mergeProviderHeaders(
        const {'Authorization': 'Bearer default', 'X-Keep': '1'},
        const {'authorization': 'Bearer custom', 'X-Extra': '2'},
      );
      expect(merged.length, 3);
      expect(merged['authorization'], 'Bearer custom');
      expect(merged.containsKey('Authorization'), isFalse);
      expect(merged['X-Keep'], '1');
      expect(merged['X-Extra'], '2');
    });

    test('ProviderCredentialResolver 支持手动指定、顺序轮询、故障排除、加密头与代理凭据', () async {
      final store = FakeSecureStorage();
      final keys = SecureKeyStorage(store);
      final resolver = ProviderCredentialResolver(keys);

      await keys.writeProfileKeyEntry('p1', 'k1', 'sk-first-secret-key');
      await keys.writeProfileKeyEntry('p1', 'k2', 'sk-second-secret-key');
      await keys.writeProfileKeyEntry('p1', 'k3', 'sk-disabled-key');
      await keys.writeProviderHeader('href-1', 'secret-header-token-999');
      await keys.writeProxyCredentials(
        'pref-1',
        const ProxyCredentials(username: 'u', password: 'proxy-secret-pw'),
      );

      final manualProfile = ProviderProfile(
        id: 'p1',
        name: 'Gateway',
        protocol: ApiProtocol.openaiCompletions,
        baseUrl: 'https://gw.example/v1',
        gatewayConfig: const ProviderGatewayConfig(
          apiKeyRotationMode: ApiKeyRotationMode.manual,
          activeApiKeyId: 'k2',
          apiKeys: [
            ProviderApiKeyMeta(id: 'k1', label: '主'),
            ProviderApiKeyMeta(id: 'k2', label: '备'),
            ProviderApiKeyMeta(id: 'k3', label: '停用', enabled: false),
          ],
          customHeaders: [
            ProviderHeaderMeta(
              id: 'h1',
              name: 'X-Gateway-Token',
              secretRef: 'href-1',
            ),
          ],
          proxy: ProviderProxyConfig(
            mode: ProxyMode.socks5,
            host: '127.0.0.1',
            port: 1080,
            credentialsRef: 'pref-1',
          ),
        ),
        createdAt: DateTime(2026),
      );

      final first = await resolver.resolve(manualProfile);
      expect(first.apiKey, 'sk-second-secret-key');
      expect(first.apiKeyId, 'k2');
      expect(first.customHeaders, {
        'X-Gateway-Token': 'secret-header-token-999',
      });
      expect(first.proxy.mode, ProxyMode.socks5);
      expect(first.proxy.credentials?.password, 'proxy-secret-pw');

      // 排除失败的 k2 后，故障切换到 k1，且不会选中停用的 k3。
      expect(resolver.hasFallbackKey(manualProfile, {'k2'}), isTrue);
      final failover = await resolver.resolve(
        manualProfile,
        excludeApiKeyIds: {'k2'},
      );
      expect(failover.apiKey, 'sk-first-secret-key');
      expect(failover.apiKeyId, 'k1');
      expect(resolver.hasFallbackKey(manualProfile, {'k1', 'k2'}), isFalse);

      // 轮询模式每次自动按序轮转并跳过停用 Key。
      final rrProfile = manualProfile.copyWith(
        gatewayConfig: manualProfile.gatewayConfig.copyWith(
          apiKeyRotationMode: ApiKeyRotationMode.roundRobin,
        ),
      );
      final r1 = await resolver.resolve(rrProfile);
      final r2 = await resolver.resolve(rrProfile);
      final r3 = await resolver.resolve(rrProfile);
      expect([r1.apiKeyId, r2.apiKeyId, r3.apiKeyId], ['k1', 'k2', 'k1']);

      // ProviderError.displayMessage 完整脱敏 API Key、加密自定义头与代理密码。
      const err = ProviderError(
        ProviderErrorCategory.auth,
        'Rejected sk-second-secret-key with secret-header-token-999 and proxy-secret-pw',
      );
      final redacted = err.displayMessage(
        apiKey: first.apiKey,
        extraSecrets: first.redactionSecrets,
      );
      expect(redacted, isNot(contains('sk-second-secret-key')));
      expect(redacted, isNot(contains('secret-header-token-999')));
      expect(redacted, isNot(contains('proxy-secret-pw')));
    });
  });

  group('服务商自定义超时模型、校验与协议透传', () {
    test('默认首字超时为 600 秒，JSON 往返与非法值过滤正确', () {
      const defaults = ProviderTimeoutConfig();
      expect(defaults.isDefault, isTrue);
      expect(defaults.firstByteTimeout, const Duration(seconds: 600));
      expect(defaults.chunkIdleTimeout, const Duration(seconds: 120));
      expect(defaults.connectTimeout, const Duration(seconds: 12));
      expect(defaults.summaryLabel(), '默认 · 首字 600 秒');

      const defaultGateway = ProviderGatewayConfig();
      expect(defaultGateway.isDefault, isTrue);
      expect(defaultGateway.encodeOrNull(), isNull);

      const custom = ProviderTimeoutConfig(
        connectTimeoutSeconds: 25,
        firstByteTimeoutSeconds: 900,
        chunkIdleTimeoutSeconds: 300,
      );
      expect(custom.isDefault, isFalse);
      expect(custom.summaryLabel(), '首字 900 秒 · 空闲 300 秒 · 连接 25 秒');

      final encoded = const ProviderGatewayConfig(timeouts: custom)
          .encodeOrNull();
      expect(encoded, isNotNull);
      final decoded = ProviderGatewayConfig.decode(encoded);
      expect(decoded.timeouts, custom);

      // RunConnection 快照同步冻结自定义超时。
      final conn = RunConnection(
        profileId: 'p1',
        protocol: ApiProtocol.openaiCompletions.name,
        baseUrl: 'https://example.com/v1',
        requiresKey: true,
        gatewayConfig: const ProviderGatewayConfig(timeouts: custom),
      );
      final restoredConn = RunConnection.fromJson(conn.toJson());
      expect(restoredConn.gatewayConfig.timeouts, custom);

      // 越界与非法类型在反序列化时安全回退默认。
      final sanitized = ProviderTimeoutConfig.fromJson(const {
        'connectTimeoutSeconds': 999,
        'firstByteTimeoutSeconds': 0,
        'chunkIdleTimeoutSeconds': 'bad',
      });
      expect(sanitized.isDefault, isTrue);
      expect(sanitized.firstByteTimeout, const Duration(seconds: 600));

      // 输入解析校验边界。
      expect(parseProviderTimeoutSeconds('', label: '首字超时', maxSeconds: 3600), (
        value: null,
        error: null,
      ));
      expect(
        parseProviderTimeoutSeconds('0', label: '首字超时', maxSeconds: 3600).error,
        '首字超时须在 1–3600 秒之间',
      );
      expect(
        parseProviderTimeoutSeconds(
          '3601',
          label: '首字超时',
          maxSeconds: 3600,
        ).error,
        '首字超时须在 1–3600 秒之间',
      );
      expect(
        parseProviderTimeoutSeconds(
          'abc',
          label: '连接超时',
          maxSeconds: 300,
        ).error,
        '连接超时须在 1–300 秒之间',
      );
      expect(
        parseProviderTimeoutSeconds('180', label: '首字超时', maxSeconds: 3600),
        (value: 180, error: null),
      );
    });

    test('四协议与向量提供方均透传默认 600 秒与自定义超时至请求选项', () async {
      final captured = <RequestOptions>[];
      Dio makeDio({required String sseBody, String jsonBody = '{"data":[]}'}) {
        final dio = Dio(BaseOptions(baseUrl: 'https://timeout.test/v1'));
        dio.httpClientAdapter = _CapturingHttpAdapter((options) {
          captured.add(options);
          if (options.responseType == ResponseType.stream) {
            return ResponseBody.fromString(
              sseBody,
              200,
              headers: {
                Headers.contentTypeHeader: ['text/event-stream'],
              },
            );
          }
          return ResponseBody.fromString(
            jsonBody,
            200,
            headers: {
              Headers.contentTypeHeader: ['application/json'],
            },
          );
        });
        return dio;
      }

      ProviderProfile profileFor(
        ApiProtocol protocol, {
        ProviderTimeoutConfig timeouts = const ProviderTimeoutConfig(),
      }) => ProviderProfile(
        id: 'p-${protocol.name}',
        name: protocol.name,
        protocol: protocol,
        baseUrl: 'https://timeout.test/v1',
        gatewayConfig: ProviderGatewayConfig(timeouts: timeouts),
        createdAt: DateTime(2026),
      );

      const customTimeouts = ProviderTimeoutConfig(
        connectTimeoutSeconds: 20,
        firstByteTimeoutSeconds: 45,
        chunkIdleTimeoutSeconds: 90,
      );

      // 1. 默认 600s 校验（OpenAI Completions）
      final defaultProvider = OpenAiCompletionsProvider(
        profile: profileFor(ApiProtocol.openaiCompletions),
        apiKey: 'k',
        dio: makeDio(
          sseBody: 'data: {"choices":[{"delta":{"content":"ok"},"finish_reason":"stop"}]}\n\ndata: [DONE]\n\n',
        ),
      );
      await defaultProvider.streamChat(baseRequest()).drain<void>();
      expect(captured.last.receiveTimeout, const Duration(seconds: 600));

      // 2. 四协议自定义超时（streamChat + listModels）
      final completions = OpenAiCompletionsProvider(
        profile: profileFor(
          ApiProtocol.openaiCompletions,
          timeouts: customTimeouts,
        ),
        apiKey: 'k',
        dio: makeDio(
          sseBody: 'data: {"choices":[{"delta":{"content":"ok"},"finish_reason":"stop"}]}\n\ndata: [DONE]\n\n',
        ),
      );
      await completions.streamChat(baseRequest()).drain<void>();
      expect(captured.last.receiveTimeout, const Duration(seconds: 45));
      await completions.listModels();
      expect(captured.last.receiveTimeout, const Duration(seconds: 45));

      final responses = OpenAiResponsesProvider(
        profile: profileFor(
          ApiProtocol.openaiResponses,
          timeouts: customTimeouts,
        ),
        apiKey: 'k',
        dio: makeDio(
          sseBody: 'data: {"type":"response.completed","response":{"status":"completed"}}\n\n',
        ),
      );
      await responses.streamChat(baseRequest()).drain<void>();
      expect(captured.last.receiveTimeout, const Duration(seconds: 45));
      await responses.listModels();
      expect(captured.last.receiveTimeout, const Duration(seconds: 45));

      final anthropic = AnthropicMessagesProvider(
        profile: profileFor(
          ApiProtocol.anthropicMessages,
          timeouts: customTimeouts,
        ),
        apiKey: 'k',
        dio: makeDio(sseBody: 'data: {"type":"message_stop"}\n\n'),
      );
      await anthropic.streamChat(baseRequest()).drain<void>();
      expect(captured.last.receiveTimeout, const Duration(seconds: 45));
      await anthropic.listModels();
      expect(captured.last.receiveTimeout, const Duration(seconds: 45));

      final google = GoogleGenerativeAiProvider(
        profile: profileFor(
          ApiProtocol.googleGenerativeAi,
          timeouts: customTimeouts,
        ),
        apiKey: 'k',
        dio: makeDio(
          sseBody: 'data: {"candidates":[{"content":{"parts":[{"text":"hi"}]},"finishReason":"STOP"}]}\n\n',
          jsonBody: '{"models":[]}',
        ),
      );
      await google.streamChat(baseRequest()).drain<void>();
      expect(captured.last.receiveTimeout, const Duration(seconds: 45));
      await google.listModels();
      expect(captured.last.receiveTimeout, const Duration(seconds: 45));

      // 3. 向量提供方自定义超时
      final embedding = OpenAiEmbeddingProvider(
        profile: profileFor(
          ApiProtocol.openaiCompletions,
          timeouts: customTimeouts,
        ),
        apiKey: 'k',
        dio: makeDio(
          sseBody: '',
          jsonBody: '{"data":[{"index":0,"embedding":[0.5,0.5]}]}',
        ),
      );
      await embedding.embed(
        const EmbeddingRequest(
          modelId: 'text-embedding-3-small',
          inputs: ['a'],
        ),
      );
      expect(captured.last.receiveTimeout, const Duration(seconds: 45));
    });
  });
}

class _CapturingHttpAdapter implements HttpClientAdapter {
  _CapturingHttpAdapter(this._onFetch);

  final ResponseBody Function(RequestOptions options) _onFetch;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => _onFetch(options);

  @override
  void close({bool force = false}) {}
}
