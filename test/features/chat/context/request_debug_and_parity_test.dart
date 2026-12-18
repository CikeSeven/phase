import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/memory_consolidation.dart';
import 'package:phase/data/models/model_request_record.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/token_usage.dart';
import 'package:phase/data/repositories/memory_consolidation_repository.dart';
import 'package:phase/data/repositories/model_request_repository.dart';
import 'package:phase/features/chat/context/context_budget_governance.dart';
import 'package:phase/features/chat/context/context_debug_sheet.dart';
import 'package:phase/features/chat/context/context_preview.dart';
import 'package:phase/features/chat/context/request_debug_snapshot.dart';
import 'package:phase/features/chat/context/request_debug_store.dart';
import 'package:phase/providers/anthropic_messages/anthropic_messages_provider.dart';
import 'package:phase/providers/google_generative_ai/google_generative_ai_provider.dart';
import 'package:phase/providers/openai_completions/openai_completions_provider.dart';
import 'package:phase/providers/openai_responses/openai_responses_provider.dart';
import 'package:phase/providers/request_dispatch_observer.dart';
import 'package:phase/providers/request_plan.dart';

/// 捕获底层 Dio 真正写出的原始请求体字节，用于与 `RequestDispatchObserver` 逐字节对比。
class _WireCaptureAdapter implements HttpClientAdapter {
  Object? lastWireData;
  Map<String, dynamic>? lastWireHeaders;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    lastWireData = options.data;
    lastWireHeaders = options.headers;
    return ResponseBody.fromString(
      'data: [DONE]\n\n',
      200,
      headers: {
        Headers.contentTypeHeader: ['text/event-stream'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  group('RequestDebugStore 生命周期、双上限与 5 类强制清理钩子', () {
    DispatchedRequestEvent makeEvent(String bodyText) => DispatchedRequestEvent(
      protocol: ApiProtocol.openaiCompletions,
      uri: Uri.parse(
        'https://api.example.com/v1/chat/completions?api_key=sk-querysecret123456',
      ),
      headers: const {
        'Authorization': 'Bearer sk-headersecret987654321',
        'X-Custom': 'keep-me',
      },
      payload: {
        'model': 'gpt-5',
        'messages': [
          {'role': 'user', 'content': bodyText},
        ],
      },
      dispatchedAt: DateTime(2026, 5, 1),
    );

    test('默认关闭时零正文驻内存；开启后仅保留后续请求，受 5 条与 2 MiB 双重硬上限约束', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final store = container.read(requestDebugStoreProvider.notifier);

      expect(
        container.read(requestDebugStoreProvider).bodyCaptureEnabled,
        isFalse,
      );

      // 默认关闭：仅记元数据，不存正文
      store.recordDispatched(
        requestId: 'r0',
        conversationId: 'c1',
        modelId: 'gpt-5',
        isTemporarySession: false,
        event: makeEvent('before-enable'),
        breakdown: const ContextTokenBreakdown(historyAndSummaryTokens: 10),
      );
      expect(
        container.read(requestDebugStoreProvider).metadataFor('c1'),
        hasLength(1),
      );
      expect(
        container.read(requestDebugStoreProvider).payloadsFor('c1'),
        isEmpty,
      );

      // 开启后记录 7 条 -> 单会话仅保留最新 5 条
      store.setBodyCaptureEnabled(true);
      for (var i = 1; i <= 7; i++) {
        store.recordDispatched(
          requestId: 'r$i',
          conversationId: 'c1',
          modelId: 'gpt-5',
          isTemporarySession: false,
          event: makeEvent('msg-$i'),
          breakdown: const ContextTokenBreakdown(historyAndSummaryTokens: 10),
        );
      }
      final payloads = container
          .read(requestDebugStoreProvider)
          .payloadsFor('c1');
      expect(payloads, hasLength(5));
      expect(payloads.first.requestId, 'r7');
      expect(payloads.last.requestId, 'r3');

      // 写入跨会话多条大载荷（含空格的自然语言正文，避免被当作 base64 折叠），验证全局总字节严格 <= 2 MiB
      final bigChunk = 'hello world ' * (60 * 1024); // ~720 KiB
      for (var j = 1; j <= 4; j++) {
        store.recordDispatched(
          requestId: 'big-$j',
          conversationId: 'c-big-$j',
          modelId: 'gpt-5',
          isTemporarySession: false,
          event: makeEvent(bigChunk),
          breakdown: const ContextTokenBreakdown(historyAndSummaryTokens: 500),
        );
      }
      final afterBig = container.read(requestDebugStoreProvider);
      expect(
        afterBig.globalPayloadBytes,
        lessThanOrEqualTo(RequestDebugStore.maxGlobalPayloadBytes),
      );
      // 4 * 720 KiB > 2 MiB，确认旧会话条目已被 LRU 淘汰且总字节 > 0
      expect(afterBig.globalPayloadBytes, greaterThan(500 * 1024));
      expect(afterBig.payloadsFor('c1'), isEmpty);
    });

    test('5 类清理钩子（关开关/切会话/删数据/撤权/退后台）均立即清零内存正文', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final store = container.read(requestDebugStoreProvider.notifier);
      store.setBodyCaptureEnabled(true);

      void seed() {
        store.recordDispatched(
          requestId: 'r-${DateTime.now().microsecondsSinceEpoch}',
          conversationId: 'c1',
          modelId: 'gpt-5',
          isTemporarySession: false,
          event: makeEvent('secret payload'),
          breakdown: const ContextTokenBreakdown(),
        );
        expect(
          container.read(requestDebugStoreProvider).payloadsFor('c1'),
          isNotEmpty,
        );
      }

      // 1. 切换会话
      seed();
      store.onConversationSwitched('c2');
      expect(
        container.read(requestDebugStoreProvider).payloadsFor('c1'),
        isEmpty,
      );

      // 2. 删除数据
      seed();
      store.onDataDeleted('c1');
      expect(
        container.read(requestDebugStoreProvider).payloadsFor('c1'),
        isEmpty,
      );
      expect(
        container.read(requestDebugStoreProvider).metadataFor('c1'),
        isEmpty,
      );

      // 3. 撤权/临时会话隐私变更
      seed();
      store.onPermissionOrPrivacyRevoked();
      expect(
        container.read(requestDebugStoreProvider).payloadsFor('c1'),
        isEmpty,
      );

      // 4. 应用退后台（paused / hidden / detached）清零缓存并暂停后台采集，恢复前台后允许继续采集
      for (final lifecycle in [
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.detached,
      ]) {
        seed();
        store.onAppLifecycleChanged(lifecycle);
        expect(
          container.read(requestDebugStoreProvider).payloadsFor('c1'),
          isEmpty,
        );
        store.onAppLifecycleChanged(AppLifecycleState.resumed);
      }

      // 5. 关闭正文调试开关
      seed();
      store.setBodyCaptureEnabled(false);
      expect(
        container.read(requestDebugStoreProvider).payloadsFor('c1'),
        isEmpty,
      );
      expect(
        container.read(requestDebugStoreProvider).bodyCaptureEnabled,
        isFalse,
      );
    });

    test('相邻请求前缀首个变化模块定位 + 缺失缓存返回 null（未知）', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final store = container.read(requestDebugStoreProvider.notifier);

      final m1 = store.recordDispatched(
        requestId: 'req-1',
        conversationId: 'c1',
        modelId: 'gpt-5',
        isTemporarySession: false,
        event: DispatchedRequestEvent(
          protocol: ApiProtocol.anthropicMessages,
          uri: Uri.parse('https://api.anthropic.com/v1/messages'),
          headers: const {},
          payload: {
            'system': 'stable system',
            'messages': [
              {'role': 'user', 'content': 'hi'},
            ],
          },
          dispatchedAt: DateTime(2026, 5, 1, 10, 0),
        ),
        breakdown: const ContextTokenBreakdown(behaviorPromptTokens: 20),
      );
      expect(m1.cacheHitRate, isNull);

      final m2 = store.recordDispatched(
        requestId: 'req-2',
        conversationId: 'c1',
        modelId: 'gpt-5',
        isTemporarySession: false,
        event: DispatchedRequestEvent(
          protocol: ApiProtocol.anthropicMessages,
          uri: Uri.parse('https://api.anthropic.com/v1/messages'),
          headers: const {},
          payload: {
            'system': 'changed system!',
            'messages': [
              {'role': 'user', 'content': 'hi'},
            ],
          },
          dispatchedAt: DateTime(2026, 5, 1, 10, 1),
        ),
        breakdown: const ContextTokenBreakdown(behaviorPromptTokens: 25),
      );
      expect(m2.prefixDiff?.firstChangedIndex, 0);
      expect(m2.prefixDiff?.firstChangedModuleName, 'system');

      store.attachServerUsage(
        conversationId: 'c1',
        requestId: 'req-2',
        usage: const TokenUsage(
          promptTokens: 1000,
          outputTokens: 200,
          cacheReadTokens: 750,
        ),
      );
      final updated = container
          .read(requestDebugStoreProvider)
          .metadataFor('c1')
          .first;
      expect(updated.cacheHitRate, closeTo(0.75, 0.0001));
    });
  });

  group('四协议三层验证：原始发包逐字节一致 + 脱敏结构一致 + 敏感字段零泄漏', () {
    final secretKey = 'sk-supersecretkey-1234567890';
    final baseReq = ChatRequest(
      modelId: 'test-model',
      systemPrompt: '系统提示词',
      messages: const [
        ResolvedMessage(
          role: ChatRole.user,
          parts: [
            ResolvedText(
              '请检查 Bearer sk-inlineSecretToken999 与 https://x.test/a?api_key=leakme123',
            ),
          ],
        ),
      ],
    );

    for (final protocol in ApiProtocol.values) {
      test('${protocol.name} 原始载荷与底层发包逐字节一致，且脱敏零泄漏', () async {
        final adapter = _WireCaptureAdapter();
        final dio = Dio()..httpClientAdapter = adapter;
        final profile = ProviderProfile(
          id: 'p-${protocol.name}',
          name: protocol.name,
          protocol: protocol,
          baseUrl: 'https://mock.invalid',
          createdAt: DateTime(2026, 5, 1),
        );

        final provider = switch (protocol) {
          ApiProtocol.openaiCompletions => OpenAiCompletionsProvider(
            profile: profile,
            apiKey: secretKey,
            dio: dio,
          ),
          ApiProtocol.openaiResponses => OpenAiResponsesProvider(
            profile: profile,
            apiKey: secretKey,
            dio: dio,
          ),
          ApiProtocol.anthropicMessages => AnthropicMessagesProvider(
            profile: profile,
            apiKey: secretKey,
            dio: dio,
          ),
          ApiProtocol.googleGenerativeAi => GoogleGenerativeAiProvider(
            profile: profile,
            apiKey: secretKey,
            dio: dio,
          ),
        };

        DispatchedRequestEvent? observed;
        final req = baseReq.copyWith(onDispatch: (e) => observed = e);
        await provider.streamChat(req).drain<void>();

        // 1. 原始发包逐字节一致
        expect(observed, isNotNull);
        expect(adapter.lastWireData, isA<Map>());
        expect(jsonEncode(observed!.payload), jsonEncode(adapter.lastWireData));
        expect(
          contextHash(observed!.payload),
          contextHash(adapter.lastWireData),
        );

        // 2. 脱敏结构键序一致
        final redactedPayload = RequestRedactor.redactPayload(
          observed!.payload,
        );
        final redactedHeaders = RequestRedactor.redactHeaders(
          observed!.headers,
        );
        expect(redactedPayload.keys.toList(), observed!.payload.keys.toList());

        // 3. 敏感字段零泄漏（请求头、正文内联密钥、URL 参数均清除）
        final serialized = jsonEncode({
          'uri': RequestRedactor.redactUri(observed!.uri).toString(),
          'headers': redactedHeaders,
          'payload': redactedPayload,
        });
        expect(serialized, isNot(contains(secretKey)));
        expect(serialized, isNot(contains('sk-inlineSecretToken999')));
        expect(serialized, isNot(contains('leakme123')));
        expect(serialized, contains('[REDACTED]'));
      });
    }
  });

  group('ContextDebugPanel 四标签页浅深色渲染（320dp 2x 无溢出）', () {
    for (final brightness in [Brightness.light, Brightness.dark]) {
      testWidgets('${brightness.name} 主题四标签切换与正文调试开关无溢出', (tester) async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              conversationRequestsProvider(
                'c1',
              ).overrideWith((_) => Stream.value(const <ModelRequestRecord>[])),
              memoryConsolidationStatsProvider.overrideWith(
                (_) async => const MemoryConsolidationStats(
                  completedJobs: 2,
                  failedJobs: 0,
                  pendingCandidateOps: 1,
                  todayPromptTokens: 1200,
                  todayOutputTokens: 300,
                  todayEstimatedCostUsd: 0.01,
                  totalEstimatedCostUsd: 0.05,
                ),
              ),
              nextTurnContextPreviewProvider('c1')
                  .overrideWith((_) async => null),
            ],
            child: MaterialApp(
              theme: brightness == Brightness.light
                  ? AppTheme.light()
                  : AppTheme.dark(),
              home: const MediaQuery(
                data: MediaQueryData(
                  size: Size(320, 800),
                  textScaler: TextScaler.linear(2.0),
                ),
                child: Scaffold(
                  body: SingleChildScrollView(
                    padding: EdgeInsets.all(12),
                    child: ContextDebugPanel(conversationId: 'c1'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('下一轮预览'), findsOneWidget);
        expect(find.text('本轮实际发送'), findsOneWidget);
        expect(find.text('预算与缓存'), findsOneWidget);
        expect(find.text('单次正文调试'), findsOneWidget);

        await tester.tap(find.text('本轮实际发送'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('预算与缓存'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('单次正文调试'));
        await tester.pumpAndSettle();
        expect(find.text('开启单次正文调试'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });
}
