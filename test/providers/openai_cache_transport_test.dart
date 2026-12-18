import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/provider_gateway.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/providers/ai_provider.dart';
import 'package:phase/providers/anthropic_messages/anthropic_messages_provider.dart';
import 'package:phase/providers/google_generative_ai/google_generative_ai_provider.dart';
import 'package:phase/providers/openai_completions/openai_completions_provider.dart';
import 'package:phase/providers/openai_responses/openai_responses_provider.dart';
import 'package:phase/providers/request_plan.dart';

void main() {
  setUpAll(() => FlutterSecureStorage.setMockInitialValues({}));
  for (final rust in [false, true]) {
    for (final responses in [false, true]) {
      final protocol = responses
          ? ApiProtocol.openaiResponses
          : ApiProtocol.openaiCompletions;
      test(
        '${rust ? "Rust" : "Dio"} ${protocol.name} 直接构造与预构造的路由一致，仅发送给聊天端点',
        () async {
          final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          addTearDown(() => server.close(force: true));
          final bodies = <Map<String, dynamic>>[];
          final sessions = <String?>[];
          server.listen((req) async {
            sessions.add(req.headers.value('x-session-id'));
            final bytes = await utf8.decoder.bind(req).join();
            if (req.uri.path.endsWith('/models')) {
              req.response.headers.contentType = ContentType.json;
              req.response.write('{"data":[]}');
            } else {
              bodies.add(jsonDecode(bytes) as Map<String, dynamic>);
              req.response.headers.set('Content-Type', 'text/event-stream');
              req.response.write(
                responses
                    ? 'data: {"type":"response.completed","response":{"output":[]}}\n\n'
                    : 'data: [DONE]\n\n',
              );
            }
            await req.response.close();
          });

          final profile = ProviderProfile(
            id: 'p',
            name: 'test',
            baseUrl: 'http://127.0.0.1:${server.port}/v1',
            protocol: protocol,
            gatewayConfig: ProviderGatewayConfig(
              promptCacheRouting: responses
                  ? PromptCacheRouting.bodyKey
                  : PromptCacheRouting.sessionHeader,
            ),
            createdAt: DateTime(2026),
          );
          final dio = rust ? null : Dio();
          addTearDown(() => dio?.close(force: true));
          final AiProvider provider = responses
              ? OpenAiResponsesProvider(profile: profile, apiKey: '', dio: dio)
              : OpenAiCompletionsProvider(
                  profile: profile,
                  apiKey: '',
                  dio: dio,
                );
          addTearDown(() => closeAiProvider(provider));

          const request = ChatRequest(
            modelId: 'model',
            messages: [],
            cacheScope: 'chat:local-only',
          );
          final plan = await planRequest(profile, request);
          await provider.streamChat(request).drain<void>();
          await provider.streamChat(plan.prepared).drain<void>();
          await provider.listModels();
          expect(bodies, hasLength(2));
          expect(sessions, hasLength(3));
          expect(sessions.last, isNull);
          expect(bodies.first, bodies.last);
          expect(sessions.first, sessions[1]);
          expect(jsonEncode(bodies), isNot(contains('local-only')));
          final key = responses
              ? bodies.first['prompt_cache_key']
              : sessions.first;
          expect(key, matches(RegExp(r'^pc_[a-f0-9]{48}$')));
          if (responses) {
            expect(sessions.first, isNull);
          } else {
            expect(bodies.first, isNot(contains('prompt_cache_key')));
          }
          expect(plan.payload, isNot(contains('prompt_cache_key')));
        },
      );
    }
  }

  for (final protocol in const [
    ApiProtocol.anthropicMessages,
    ApiProtocol.googleGenerativeAi,
  ]) {
    test(
      '${protocol.name} 在 opencodeSessionHeader 下仅对聊天请求发送 x-opencode-session',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final sessions = <String?>[];
        final paths = <String>[];
        server.listen((req) async {
          sessions.add(req.headers.value('x-opencode-session'));
          paths.add(req.uri.path);
          await utf8.decoder.bind(req).join();
          if (req.uri.path.endsWith('/models')) {
            req.response.headers.contentType = ContentType.json;
            req.response.write(
              protocol == ApiProtocol.googleGenerativeAi
                  ? '{"models":[]}'
                  : '{"data":[]}',
            );
          } else {
            req.response.headers.set('Content-Type', 'text/event-stream');
            req.response.write(
              protocol == ApiProtocol.anthropicMessages
                  ? 'data: {"type":"message_stop"}\n\n'
                  : 'data: {"candidates":[{"content":{"parts":[{"text":"ok"}]}}]}\n\n',
            );
          }
          await req.response.close();
        });

        final profile = ProviderProfile(
          id: 'p-oc',
          name: 'opencode',
          baseUrl: 'http://127.0.0.1:${server.port}',
          protocol: protocol,
          gatewayConfig: const ProviderGatewayConfig(
            promptCacheRouting: PromptCacheRouting.opencodeSessionHeader,
          ),
          createdAt: DateTime(2026),
        );
        final dio = Dio();
        addTearDown(() => dio.close(force: true));
        final AiProvider provider = protocol == ApiProtocol.anthropicMessages
            ? AnthropicMessagesProvider(profile: profile, apiKey: 'k', dio: dio)
            : GoogleGenerativeAiProvider(
                profile: profile,
                apiKey: 'k',
                dio: dio,
              );
        addTearDown(() => closeAiProvider(provider));

        const request = ChatRequest(
          modelId: 'claude-haiku-5-5',
          messages: [],
          cacheScope: 'chat:opencode-session',
        );
        await provider.streamChat(request).drain<void>();
        await provider.streamChat(request).drain<void>();
        await provider.listModels();
        expect(paths, hasLength(3));
        expect(sessions, hasLength(3));
        expect(sessions[0], matches(RegExp(r'^ses_[a-f0-9]{48}$')));
        expect(sessions[1], sessions[0]);
        expect(sessions[2], isNull);
      },
    );
  }
}
