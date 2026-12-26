import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/provider_error.dart';
import 'package:phase/core/native/api/net_api.dart' as frb_net;
import 'package:phase/core/native/phase_net_client.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/provider_gateway.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/providers/anthropic_messages/anthropic_decoder.dart';
import 'package:phase/providers/anthropic_messages/anthropic_messages_provider.dart';
import 'package:phase/providers/google_generative_ai/google_decoder.dart';
import 'package:phase/providers/google_generative_ai/google_generative_ai_provider.dart';
import 'package:phase/providers/openai_completions/openai_completions_provider.dart';
import 'package:phase/providers/openai_completions/sse_decoder.dart';
import 'package:phase/providers/openai_responses/openai_responses_provider.dart';
import 'package:phase/providers/openai_responses/responses_decoder.dart';

ProviderProfile _profile(ApiProtocol protocol, String baseUrl) =>
    ProviderProfile(
      id: 'p-${protocol.name}',
      name: protocol.name,
      protocol: protocol,
      baseUrl: baseUrl,
      requiresKey: true,
      createdAt: DateTime(2026),
    );

Object? _canonicalize(Object? value) {
  if (value is Map) {
    final keys = value.keys.map((k) => k.toString()).toList()..sort();
    return {for (final k in keys) k: _canonicalize(value[k])};
  }
  if (value is List) {
    return [for (final item in value) _canonicalize(item)];
  }
  return value;
}

String _canonicalJson(Object? value) => jsonEncode(_canonicalize(value));

List<String> _summarizeChunks(List<ChatChunk> chunks) {
  final out = <String>[];
  for (final c in chunks) {
    switch (c) {
      case PartStart(:final partId, :final kind):
        out.add('start:$partId:${kind.name}');
      case PartEnd(:final partId, :final part):
        switch (part) {
          case TextPart(:final text):
            out.add('end:$partId:text:$text');
          case ReasoningPart(:final publicText, :final providerData):
            out.add(
              'end:$partId:reasoning:$publicText:${_canonicalJson(providerData)}',
            );
          case ToolCallPart(:final toolCallId, :final providerData):
            out.add(
              'end:$partId:tool:$toolCallId:${_canonicalJson(providerData)}',
            );
          case ProviderPart(:final protocol, :final data):
            out.add('end:$partId:provider:$protocol:${_canonicalJson(data)}');
          default:
            break;
        }
      case UsageChunk(:final usage):
        out.add(
          'usage:p=${usage.promptTokens},u=${usage.uncachedInputTokens},'
          'r=${usage.cacheReadTokens},w=${usage.cacheWriteTokens},'
          'o=${usage.outputTokens},q=${usage.reasoningTokens},t=${usage.totalTokens}',
        );
      case ResponseEnd(:final complete, :final hasVisibleContent):
        out.add('done:complete=$complete,visible=$hasVisibleContent');
      case ResponseError(:final error):
        out.add('err:${error.category.name}:${error.message}');
      case ResponseModel(:final modelId):
        out.add('model:$modelId');
      case TextDelta() ||
          ReasoningDelta() ||
          ToolCallDelta() ||
          ProviderDelta():
        // Deltas are coalesced by frame; final content verified via PartEnd.
        break;
    }
  }
  return out;
}

void main() {
  group('Cross-Language Golden Fixture Parity (Rust phase-net vs Dart decoders)', () {
    test(
      'astra_first_turn_reasoning.sse matches Dart ResponsesSseDecoder 100%',
      () async {
        final bytes = await File(
          'test/fixtures/providers/astra_first_turn_reasoning.sse',
        ).readAsBytes();
        final dartChunks = await ResponsesSseDecoder.decode(
          Stream<List<int>>.value(bytes),
        ).toList();
        final rustChunks = PhaseNetClient.decodeSseBytes(
          ApiProtocol.openaiResponses,
          bytes,
        );
        expect(_summarizeChunks(rustChunks), _summarizeChunks(dartChunks));
      },
    );

    test(
      'astra_no_reasoning.sse matches Dart ResponsesSseDecoder 100%',
      () async {
        final bytes = await File(
          'test/fixtures/providers/astra_no_reasoning.sse',
        ).readAsBytes();
        final dartChunks = await ResponsesSseDecoder.decode(
          Stream<List<int>>.value(bytes),
        ).toList();
        final rustChunks = PhaseNetClient.decodeSseBytes(
          ApiProtocol.openaiResponses,
          bytes,
        );
        expect(_summarizeChunks(rustChunks), _summarizeChunks(dartChunks));
      },
    );

    test('all 4 protocols produce identical parts, providerData, and usage', () async {
      const openaiRaw =
          'data: {"model":"gpt-4o","choices":[{"delta":{"content":"<think>思考中</think>正式回答"}}]}\n\n'
          'data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","function":{"name":"bash","arguments":"{\\"cmd\\":\\"ls\\"}"}}]},"finish_reason":"tool_calls"}]}\n\n'
          'data: {"usage":{"prompt_tokens":120,"completion_tokens":30,"total_tokens":150,"prompt_tokens_details":{"cached_tokens":20}}}\n\n'
          'data: [DONE]\n\n';
      final openaiBytes = utf8.encode(openaiRaw);
      expect(
        _summarizeChunks(
          PhaseNetClient.decodeSseBytes(
            ApiProtocol.openaiCompletions,
            openaiBytes,
          ),
        ),
        _summarizeChunks(
          await OpenAiSseDecoder.decode(Stream.value(openaiBytes)).toList(),
        ),
      );

      const anthropicRaw =
          'data: {"type":"message_start","message":{"model":"claude-3-7","usage":{"input_tokens":80,"cache_read_input_tokens":10,"cache_creation_input_tokens":10}}}\n\n'
          'data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}\n\n'
          'data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"分析"}}\n\n'
          'data: {"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"sig1"}}\n\n'
          'data: {"type":"content_block_stop","index":0}\n\n'
          'data: {"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}\n\n'
          'data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"结果"}}\n\n'
          'data: {"type":"content_block_stop","index":1}\n\n'
          'data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":25}}\n\n'
          'data: {"type":"message_stop"}\n\n';
      final anthropicBytes = utf8.encode(anthropicRaw);
      expect(
        _summarizeChunks(
          PhaseNetClient.decodeSseBytes(
            ApiProtocol.anthropicMessages,
            anthropicBytes,
          ),
        ),
        _summarizeChunks(
          await AnthropicSseDecoder.decode(Stream.value(anthropicBytes))
              .toList(),
        ),
      );

      const googleRaw =
          'data: {"modelVersion":"gemini-2.5","candidates":[{"content":{"parts":[{"text":"推演","thought":true},{"text":"输出"}]}}]}\n\n'
          'data: {"candidates":[{"content":{"parts":[{"functionCall":{"id":"f1","name":"grep","args":{"q":"hi"}},"thoughtSignature":"sig_g"}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":90,"candidatesTokenCount":20,"thoughtsTokenCount":5,"totalTokenCount":115}}\n\n';
      final googleBytes = utf8.encode(googleRaw);
      expect(
        _summarizeChunks(
          PhaseNetClient.decodeSseBytes(
            ApiProtocol.googleGenerativeAi,
            googleBytes,
          ),
        ),
        _summarizeChunks(
          await GoogleSseDecoder.decode(Stream.value(googleBytes)).toList(),
        ),
      );
    });

    test('all 4 protocols native web search SSE streams match Dart 100%', () async {
      const responsesSearchRaw =
          'data: {"type":"response.output_item.added","output_index":0,"item":{"id":"ws_1","type":"web_search_call","status":"in_progress"}}\n\n'
          'data: {"type":"response.web_search_call.searching","output_index":0,"item_id":"ws_1"}\n\n'
          'data: {"type":"response.output_item.done","output_index":0,"item":{"id":"ws_1","type":"web_search_call","status":"completed","action":{"type":"search","query":"flutter 3.32","sources":[{"url":"https://docs.flutter.dev","title":"Flutter Docs"}]}}}\n\n'
          'data: {"type":"response.output_text.delta","output_index":1,"item_id":"msg_1","content_index":0,"delta":"最新信息"}\n\n'
          'data: {"type":"response.output_text.annotation.added","output_index":1,"item_id":"msg_1","content_index":0,"annotation":{"type":"url_citation","url":"https://dart.dev","title":"Dart"}}\n\n'
          'data: {"type":"response.completed","response":{"id":"resp_1","output":[{"id":"ws_1","type":"web_search_call","status":"completed","action":{"type":"search","query":"flutter 3.32","sources":[{"url":"https://docs.flutter.dev","title":"Flutter Docs"}]}},{"id":"msg_1","type":"message","content":[{"type":"output_text","text":"最新信息","annotations":[{"type":"url_citation","url":"https://dart.dev","title":"Dart"}]}]}]}}\n\n';
      final responsesBytes = utf8.encode(responsesSearchRaw);
      final dartResp = await ResponsesSseDecoder.decode(
        Stream.value(responsesBytes),
      ).toList();
      final rustResp = PhaseNetClient.decodeSseBytes(
        ApiProtocol.openaiResponses,
        responsesBytes,
      );
      expect(_summarizeChunks(rustResp), _summarizeChunks(dartResp));
      expect(
        rustResp
            .whereType<PartEnd>()
            .map((e) => e.part)
            .whereType<ProviderPart>(),
        hasLength(1),
      );

      const anthropicSearchRaw =
          'data: {"type":"message_start","message":{"model":"claude-sonnet-4","usage":{"input_tokens":50}}}\n\n'
          'data: {"type":"content_block_start","index":0,"content_block":{"type":"server_tool_use","id":"srvtoolu_1","name":"web_search","input":{}}}\n\n'
          'data: {"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\\"query\\":\\"deepseek search\\"}"}}\n\n'
          'data: {"type":"content_block_stop","index":0}\n\n'
          'data: {"type":"content_block_start","index":1,"content_block":{"type":"web_search_tool_result","tool_use_id":"srvtoolu_1","content":[{"type":"web_search_result","url":"https://api-docs.deepseek.com","title":"DeepSeek Docs","snippet":"Search API","page_age":"2026-12-01"}]}}\n\n'
          'data: {"type":"content_block_stop","index":1}\n\n'
          'data: {"type":"content_block_start","index":2,"content_block":{"type":"text","text":""}}\n\n'
          'data: {"type":"content_block_delta","index":2,"delta":{"type":"text_delta","text":"已检索"}}\n\n'
          'data: {"type":"content_block_delta","index":2,"delta":{"type":"citations_delta","citation":{"type":"web_search_result_location","url":"https://api-docs.deepseek.com","title":"DeepSeek Docs","cited_text":"quoted"}}}\n\n'
          'data: {"type":"content_block_stop","index":2}\n\n'
          'data: {"type":"message_delta","delta":{"stop_reason":"pause_turn"},"usage":{"output_tokens":12}}\n\n'
          'data: {"type":"message_stop"}\n\n';
      final anthropicBytes = utf8.encode(anthropicSearchRaw);
      final dartAnth = await AnthropicSseDecoder.decode(
        Stream.value(anthropicBytes),
      ).toList();
      final rustAnth = PhaseNetClient.decodeSseBytes(
        ApiProtocol.anthropicMessages,
        anthropicBytes,
      );
      expect(_summarizeChunks(rustAnth), _summarizeChunks(dartAnth));
      expect(rustAnth.whereType<ResponseEnd>().single.complete, isTrue);

      const googleGroundingRaw =
          'data: {"modelVersion":"gemini-2.5-pro","candidates":[{"content":{"parts":[{"text":"根据搜索结果"}]},"groundingMetadata":{"webSearchQueries":["gemini grounding"],"groundingChunks":[{"web":{"uri":"https://ai.google.dev","title":"Google AI"}}]},"finishReason":"STOP"}]}\n\n';
      final googleBytes = utf8.encode(googleGroundingRaw);
      final dartGoogle = await GoogleSseDecoder.decode(
        Stream.value(googleBytes),
      ).toList();
      final rustGoogle = PhaseNetClient.decodeSseBytes(
        ApiProtocol.googleGenerativeAi,
        googleBytes,
      );
      expect(_summarizeChunks(rustGoogle), _summarizeChunks(dartGoogle));

      const completionsSearchRaw =
          'data: {"model":"qwen-plus","search_info":{"search_results":[{"url":"https://qwen.example","title":"Qwen","site_name":"Aliyun"}]},"choices":[{"delta":{"content":"答案","annotations":[{"type":"url_citation","url_citation":{"url":"https://openrouter.example","title":"OpenRouter","content":"摘录"}}]}}]}\n\n'
          'data: {"web_search":[{"link":"https://zhipu.example","title":"GLM","content":"智谱摘录","publish_date":"2026-12-10"}],"search_results":[{"url":"https://pplx.example","title":"Perplexity","snippet":"摘要","date":"2026-12-11"}],"citations":["https://pplx.example","https://xai.example"],"choices":[{"delta":{},"finish_reason":"stop"}]}\n\n'
          'data: [DONE]\n\n';
      final compBytes = utf8.encode(completionsSearchRaw);
      final dartComp = await OpenAiSseDecoder.decode(Stream.value(compBytes))
          .toList();
      final rustComp = PhaseNetClient.decodeSseBytes(
        ApiProtocol.openaiCompletions,
        compBytes,
      );
      expect(_summarizeChunks(rustComp), _summarizeChunks(dartComp));
    });
  });

  group('Real Loopback End-to-End 4-Protocol Streaming & Resilience', () {
    late HttpServer server;

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        final path = req.uri.path;
        await req.drain<void>();
        if (path.endsWith('/models') && !path.contains('v1beta')) {
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode({
              'data': [
                {'id': 'model-a', 'display_name': 'Model A'},
              ],
            }),
          );
          await req.response.close();
          return;
        }
        if (path.endsWith('/v1beta/models')) {
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode({
              'models': [
                {'name': 'models/gemini-2.5-pro', 'displayName': 'Gemini 2.5'},
              ],
            }),
          );
          await req.response.close();
          return;
        }
        if (path.endsWith('/error-429')) {
          req.response.statusCode = 429;
          req.response.headers.set('retry-after', '3');
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode({
              'error': {
                'type': 'rate_limit_error',
                'message': 'rate limited with Bearer secret-token-xyz',
              },
            }),
          );
          await req.response.close();
          return;
        }

        req.response.headers.set(
          'content-type',
          'text/event-stream; charset=utf-8',
        );
        if (path.endsWith('/chat/completions')) {
          req.response.add(
            utf8.encode(
              'data: {"choices":[{"delta":{"content":"你好 OpenAI"},"finish_reason":"stop"}]}\n\ndata: [DONE]\n\n',
            ),
          );
        } else if (path.endsWith('/responses')) {
          req.response.add(
            utf8.encode(
              'data: {"type":"response.output_text.delta","item_id":"m1","output_index":0,"content_index":0,"delta":"你好 Responses"}\n\n'
              'data: {"type":"response.completed","response":{"output":[]}}\n\n',
            ),
          );
        } else if (path.endsWith('/v1/messages')) {
          req.response.add(
            utf8.encode(
              'data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"你好 Anthropic"}}\n\n'
              'data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":5}}\n\n'
              'data: {"type":"message_stop"}\n\n',
            ),
          );
        } else if (path.contains(':streamGenerateContent')) {
          req.response.add(
            utf8.encode(
              'data: {"candidates":[{"content":{"parts":[{"text":"你好 Google"}]},"finishReason":"STOP"}]}\n\n',
            ),
          );
        }
        await req.response.close();
      });
    });

    tearDown(() async {
      await server.close(force: true);
    });

    test(
      'all 4 providers stream chat & listModels via Rust direct path',
      () async {
        final base = 'http://127.0.0.1:${server.port}';
        const req = ChatRequest(modelId: 'model-a', messages: []);

        final providers = [
          (
            OpenAiCompletionsProvider(
              profile: _profile(ApiProtocol.openaiCompletions, base),
              apiKey: 'sk-test',
              proxy: const ResolvedProxyConfig(mode: ProxyMode.direct),
            ),
            '你好 OpenAI',
          ),
          (
            OpenAiResponsesProvider(
              profile: _profile(ApiProtocol.openaiResponses, base),
              apiKey: 'sk-test',
              proxy: const ResolvedProxyConfig(mode: ProxyMode.direct),
            ),
            '你好 Responses',
          ),
          (
            AnthropicMessagesProvider(
              profile: _profile(ApiProtocol.anthropicMessages, base),
              apiKey: 'sk-test',
              proxy: const ResolvedProxyConfig(mode: ProxyMode.direct),
            ),
            '你好 Anthropic',
          ),
          (
            GoogleGenerativeAiProvider(
              profile: _profile(ApiProtocol.googleGenerativeAi, base),
              apiKey: 'sk-test',
              proxy: const ResolvedProxyConfig(mode: ProxyMode.direct),
            ),
            '你好 Google',
          ),
        ];

        for (final (provider, expectedText) in providers) {
          final models = await provider.listModels();
          expect(models, isNotEmpty);

          final chunks = await provider.streamChat(req).toList();
          final textParts = chunks
              .whereType<PartEnd>()
              .map((e) => e.part)
              .whereType<TextPart>()
              .map((e) => e.text)
              .join();
          expect(textParts, expectedText);
          expect(chunks.whereType<ResponseEnd>().single.complete, isTrue);
          provider.close();
        }
      },
    );

    test(
      'HTTP 429 preserves Retry-After and redacts inline Bearer secrets',
      () async {
        final uri = Uri.parse('http://127.0.0.1:${server.port}/error-429');
        Object? caught;
        try {
          await PhaseNetClient.streamChat(
            protocol: ApiProtocol.openaiCompletions,
            uri: uri,
            payload: const {},
            headers: const {},
            proxy: const ResolvedProxyConfig(mode: ProxyMode.direct),
          ).drain<void>();
        } catch (e) {
          caught = e;
        }
        expect(caught, isA<ProviderError>());
        final err = caught! as ProviderError;
        expect(err.category, ProviderErrorCategory.rateLimit);
        expect(err.retryAfter, const Duration(seconds: 3));
        expect(err.message, isNot(contains('secret-token-xyz')));
        expect(err.message, contains('[redacted]'));
      },
    );

    test(
      'network switch evicts global pool immediately and bumps generation',
      () async {
        final before = PhaseNetClient.poolStats();
        final uri = Uri.parse('http://127.0.0.1:${server.port}/models');
        final res = await PhaseNetClient.sendRequest(
          method: 'GET',
          uri: uri,
          proxy: const ResolvedProxyConfig(mode: ProxyMode.direct),
        );
        expect(res.statusCode, 200);
        expect(
          PhaseNetClient.poolStats().cachedPools.toInt(),
          greaterThanOrEqualTo(1),
        );

        PhaseNetClient.onNetworkChanged();
        final after = PhaseNetClient.poolStats();
        expect(
          after.poolGeneration.toInt(),
          greaterThan(before.poolGeneration.toInt()),
        );
        expect(after.cachedPools.toInt(), 0);
      },
    );
  });

  test('mid-stream cancel aborts Rust stream immediately (<500ms)', () async {
    final rawServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(rawServer.close);
    rawServer.listen((sock) async {
      sock.listen((_) {});
      sock.add(
        utf8.encode(
          'HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n',
        ),
      );
      const chunk = 'data: {"choices":[{"delta":{"content":"hello"}}]}\n\n';
      sock.add(utf8.encode('${chunk.length.toRadixString(16)}\r\n$chunk\r\n'));
      await sock.flush();
      // Keep open indefinitely to simulate stalled upstream.
    });

    final stream = PhaseNetClient.streamChat(
      protocol: ApiProtocol.openaiCompletions,
      uri: Uri.parse('http://127.0.0.1:${rawServer.port}/chat/completions'),
      payload: const {},
      headers: const {},
      proxy: const ResolvedProxyConfig(mode: ProxyMode.direct),
      coalesceWindow: const Duration(milliseconds: 1),
    );

    final gotFirst = Completer<void>();
    late final StreamSubscription<ChatChunk> sub;
    sub = stream.listen((chunk) {
      if (chunk is TextDelta &&
          chunk.text == 'hello' &&
          !gotFirst.isCompleted) {
        gotFirst.complete();
      }
    });
    await gotFirst.future.timeout(const Duration(seconds: 3));
    final sw = Stopwatch()..start();
    await sub.cancel();
    sw.stop();
    expect(sw.elapsedMilliseconds, lessThan(500));
  });

  test('provider custom firstByteTimeout propagates over Rust FFI and fires on stalled upstream', () async {
    final stalledServer = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(stalledServer.close);
    final acceptedSockets = <Socket>[];
    stalledServer.listen((sock) {
      acceptedSockets.add(sock);
      sock.listen((_) {});
      // Never write response headers so Rust first_byte timeout fires.
    });
    addTearDown(() {
      for (final s in acceptedSockets) {
        s.destroy();
      }
    });

    final profile = ProviderProfile(
      id: 'p-timeout-ffi',
      name: 'Timeout FFI',
      protocol: ApiProtocol.openaiCompletions,
      baseUrl: 'http://127.0.0.1:${stalledServer.port}/v1',
      gatewayConfig: const ProviderGatewayConfig(
        timeouts: ProviderTimeoutConfig(firstByteTimeoutSeconds: 1),
      ),
      createdAt: DateTime(2026),
    );
    final provider = OpenAiCompletionsProvider(
      profile: profile,
      apiKey: 'test-key',
      proxy: const ResolvedProxyConfig(mode: ProxyMode.direct),
    );
    addTearDown(provider.close);

    final sw = Stopwatch()..start();
    Object? caught;
    try {
      await provider
          .streamChat(
            const ChatRequest(
              modelId: 'gpt-4o-mini',
              systemPrompt: 'sys',
              messages: [
                ResolvedMessage(
                  role: ChatRole.user,
                  parts: [ResolvedText('hello')],
                ),
              ],
            ),
          )
          .drain<void>();
    } catch (e) {
      caught = e;
    }
    sw.stop();

    expect(caught, isA<ProviderError>());
    final err = caught! as ProviderError;
    expect(err.category, ProviderErrorCategory.timeout);
    expect(err.message, contains('1s'));
    expect(sw.elapsedMilliseconds, lessThan(4000));
  });

  group('PhaseNetClient.formatErrorLogSummary', () {
    test(
      'includes local TLS and certificate diagnostics for network errors',
      () {
        const certErr = frb_net.FfiNetError(
          category: frb_net.FfiNetErrorCategory.network,
          message: '证书验证失败: invalid peer certificate: Revoked',
          retryable: false,
          zeroByteConnect: false,
        );
        expect(
          PhaseNetClient.formatErrorLogSummary(certErr),
          'network (证书验证失败: invalid peer certificate: Revoked)',
        );

        const tlsErr = frb_net.FfiNetError(
          category: frb_net.FfiNetErrorCategory.network,
          message: 'TLS 握手失败: unexpected eof',
          retryable: true,
          zeroByteConnect: true,
        );
        expect(
          PhaseNetClient.formatErrorLogSummary(tlsErr),
          'network (TLS 握手失败: unexpected eof)',
        );

        const handshakeDropErr = frb_net.FfiNetError(
          category: frb_net.FfiNetErrorCategory.network,
          message: '安全连接在握手阶段中断（网络波动或代理超时）: tls handshake eof',
          retryable: true,
          zeroByteConnect: true,
        );
        expect(
          PhaseNetClient.formatErrorLogSummary(handshakeDropErr),
          'network (安全连接在握手阶段中断（网络波动或代理超时）: tls handshake eof)',
        );
      },
    );

    test('omits upstream response messages for non-TLS error categories', () {
      const authErr = frb_net.FfiNetError(
        category: frb_net.FfiNetErrorCategory.auth,
        message: 'Invalid API key sk-sensitive',
        retryable: false,
        zeroByteConnect: false,
      );
      expect(PhaseNetClient.formatErrorLogSummary(authErr), 'auth');

      const genericNetErr = frb_net.FfiNetError(
        category: frb_net.FfiNetErrorCategory.network,
        message: '网络连接失败: connection refused',
        retryable: true,
        zeroByteConnect: true,
      );
      expect(PhaseNetClient.formatErrorLogSummary(genericNetErr), 'network');
    });
  });
}
