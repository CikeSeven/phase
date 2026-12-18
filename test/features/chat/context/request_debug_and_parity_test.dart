import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/conversation.dart';
import 'package:phase/data/models/memory_consolidation.dart';
import 'package:phase/data/models/model_request_record.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/token_usage.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/memory_consolidation_repository.dart';
import 'package:phase/data/repositories/model_request_repository.dart';
import 'package:phase/features/chat/context/awareness/context_awareness_models.dart';
import 'package:phase/features/chat/context/awareness/context_orchestrator.dart';
import 'package:phase/features/chat/context/chat_context_coordinator.dart';
import 'package:phase/features/chat/context/context_budget_governance.dart';
import 'package:phase/features/chat/context/context_debug_sheet.dart';
import 'package:phase/features/chat/context/context_debug_tabs.dart';
import 'package:phase/features/chat/context/context_preview.dart';
import 'package:phase/features/chat/context/request_debug_snapshot.dart';
import 'package:phase/features/chat/context/request_debug_store.dart';
import 'package:phase/features/chat/conversation_action_menu.dart';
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

class _FakeConversationRepository implements ConversationRepository {
  final List<({String id, bool isTemporary})> temporaryCalls = [];

  @override
  Future<void> setTemporary(
    String conversationId, {
    required bool isTemporary,
  }) async {
    temporaryCalls.add((id: conversationId, isTemporary: isTemporary));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('RequestRedactor 按用途区分用量统计、不透明游标与敏感凭据', () {
    test('数值用量统计保留原值，游标仅报存在性不泄露原文，鉴权凭据严格脱敏', () {
      final rawPayload = <String, dynamic>{
        'prompt_tokens': 1200,
        'completion_tokens': 340,
        'total_tokens': 1540,
        'input_tokens': 1200,
        'output_tokens': 340,
        'max_tokens': 4096,
        'max_completion_tokens': 2048,
        'max_output_tokens': 8192,
        'maxOutputTokens': 8192,
        'cached_tokens': 600,
        'cache_read_input_tokens': 512,
        'cache_creation_input_tokens': 128,
        'reasoning_tokens': 256,
        'thoughts_token_count': 180,
        'candidates_token_count': 300,
        'prompt_token_count': 900,
        'total_token_count': 1380,
        'token_count': 42,
        // 不透明分页/续传游标：不泄露原文，仅标 [PRESENT] / ''
        'next_page_token': 'opaque-cursor-secret-999',
        'page_token': 'page-cursor-secret-111',
        'continuation_token': 'cont-cursor-secret-222',
        'sync_token': 'sync-cursor-secret-333',
        'resume_token': 'resume-cursor-secret-444',
        'cursor_token': '',
        'nextPageToken': 'camel-cursor-secret-555',
        // 真正敏感凭据/鉴权令牌
        'authorization': 'Bearer top-secret-jwt',
        'api_key': 'raw-key-abc',
        'access_token': 'acc-secret-1',
        'refresh_token': 'ref-secret-2',
        'id_token': 'id-secret-3',
        'session_token': 'sess-secret-4',
        'bearer_token': 'bear-secret-5',
        'csrf_token': 'csrf-secret-6',
        'token': 'plain-secret-7',
        'secret': 'my-secret',
        'password': 'my-password',
        'cookie': 'sid=12345',
      };

      final redacted = RequestRedactor.redactPayload(rawPayload);

      // 键序严格一致
      expect(redacted.keys.toList(), rawPayload.keys.toList());

      // 数值用量/预算统计原样保留
      expect(redacted['prompt_tokens'], 1200);
      expect(redacted['completion_tokens'], 340);
      expect(redacted['total_tokens'], 1540);
      expect(redacted['input_tokens'], 1200);
      expect(redacted['output_tokens'], 340);
      expect(redacted['max_tokens'], 4096);
      expect(redacted['max_completion_tokens'], 2048);
      expect(redacted['max_output_tokens'], 8192);
      expect(redacted['maxOutputTokens'], 8192);
      expect(redacted['cached_tokens'], 600);
      expect(redacted['cache_read_input_tokens'], 512);
      expect(redacted['cache_creation_input_tokens'], 128);
      expect(redacted['reasoning_tokens'], 256);
      expect(redacted['thoughts_token_count'], 180);
      expect(redacted['candidates_token_count'], 300);
      expect(redacted['prompt_token_count'], 900);
      expect(redacted['total_token_count'], 1380);
      expect(redacted['token_count'], 42);

      // 不透明游标仅报告存在性，绝不泄露原文
      expect(redacted['next_page_token'], '[PRESENT]');
      expect(redacted['page_token'], '[PRESENT]');
      expect(redacted['continuation_token'], '[PRESENT]');
      expect(redacted['sync_token'], '[PRESENT]');
      expect(redacted['resume_token'], '[PRESENT]');
      expect(redacted['nextPageToken'], '[PRESENT]');
      expect(redacted['cursor_token'], '');

      // 真实凭据严格脱敏
      for (final sensitiveKey in const [
        'authorization',
        'api_key',
        'access_token',
        'refresh_token',
        'id_token',
        'session_token',
        'bearer_token',
        'csrf_token',
        'token',
        'secret',
        'password',
        'cookie',
      ]) {
        expect(
          redacted[sensitiveKey],
          '[REDACTED]',
          reason: '$sensitiveKey must be redacted',
        );
      }

      final serialized = jsonEncode(redacted);
      expect(serialized, isNot(contains('opaque-cursor-secret-999')));
      expect(serialized, isNot(contains('cont-cursor-secret-222')));
      expect(serialized, isNot(contains('camel-cursor-secret-555')));
      expect(serialized, isNot(contains('acc-secret-1')));
      expect(serialized, isNot(contains('top-secret-jwt')));

      // URI 中的不透明游标也仅显示 [PRESENT]，敏感参数显示 [REDACTED]
      final uri = RequestRedactor.redactUri(
        Uri.parse(
          'https://api.example.com/items?next_page_token=secret-cursor-xyz&access_token=tok-999&limit=20',
        ),
      );
      expect(uri.queryParameters['next_page_token'], '[PRESENT]');
      expect(uri.queryParameters['access_token'], '[REDACTED]');
      expect(uri.queryParameters['limit'], '20');
      expect(uri.toString(), isNot(contains('secret-cursor-xyz')));
      expect(uri.toString(), isNot(contains('tok-999')));
    });
  });

  group('RequestDebugStore 生命周期、双上限、按请求诊断与 5 类强制清理钩子', () {
    DispatchedRequestEvent makeEvent(String bodyText, {DateTime? at}) =>
        DispatchedRequestEvent(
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
          dispatchedAt: at ?? DateTime(2026, 5, 1),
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

    test('按请求分别记录重试/Steer 重检的个性化诊断，且 mergeDispatchedHistory 正确回填与留空历史记录', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final store = container.read(requestDebugStoreProvider.notifier);

      final first = store.recordDispatched(
        requestId: 'req-a1',
        conversationId: 'c1',
        modelId: 'gpt-5',
        isTemporarySession: false,
        event: makeEvent('first', at: DateTime(2026, 6, 1, 10, 0)),
        breakdown: const ContextTokenBreakdown(
          dynamicMemoryAndRecallTokens: 100,
        ),
        personalization: const {'snapshotVersion': 'snap-v1', 'cacheHits': 1},
        attemptNumber: 1,
      );
      final retry = store.recordDispatched(
        requestId: 'req-a2',
        conversationId: 'c1',
        modelId: 'gpt-5',
        isTemporarySession: false,
        event: makeEvent('retry', at: DateTime(2026, 6, 1, 10, 1)),
        breakdown: const ContextTokenBreakdown(
          dynamicMemoryAndRecallTokens: 100,
        ),
        personalization: const {
          'snapshotVersion': 'snap-v1',
          'snapshotReused': true,
        },
        attemptNumber: 2,
      );
      final steer = store.recordDispatched(
        requestId: 'req-steer',
        conversationId: 'c1',
        modelId: 'gpt-5',
        isTemporarySession: false,
        event: makeEvent('steer', at: DateTime(2026, 6, 1, 10, 2)),
        breakdown: const ContextTokenBreakdown(
          dynamicMemoryAndRecallTokens: 160,
        ),
        personalization: const {'snapshotVersion': 'snap-steer-v2'},
        attemptNumber: 1,
        isSteerRebuilt: true,
      );

      expect(first.effectiveSnapshotVersion, 'snap-v1');
      expect(retry.attemptNumber, 2);
      expect(steer.isSteerRebuilt, isTrue);
      expect(steer.effectiveSnapshotVersion, 'snap-steer-v2');

      // 构造持久化历史记录：一条有 contextSnapshot['personalization']，一条旧记录缺少该字段
      final persistedWithDiag = ModelRequestRecord(
        id: 'req-old-with-diag',
        conversationId: 'c1',
        profileId: 'p1',
        protocol: 'openaiCompletions',
        requestedModelId: 'gpt-5',
        attemptIndex: 1,
        createdAt: DateTime(2026, 6, 1, 9, 50),
        contextSnapshot: {
          'dispatchedDebug': {
            'requestId': 'req-old-with-diag',
            'protocol': 'openaiCompletions',
            'modelId': 'gpt-5',
            'dispatchedAt': DateTime(2026, 6, 1, 9, 50).toIso8601String(),
            'modules': const <Map<String, dynamic>>[],
            'breakdown': const ContextTokenBreakdown().toJson(),
          },
          'personalization': const {
            'snapshotVersion': 'persisted-v0',
            'isTemporarySession': false,
          },
        },
      );
      final persistedLegacyNoDiag = ModelRequestRecord(
        id: 'req-legacy-none',
        conversationId: 'c1',
        profileId: 'p1',
        protocol: 'openaiCompletions',
        requestedModelId: 'gpt-5',
        attemptIndex: 1,
        createdAt: DateTime(2026, 6, 1, 9, 40),
        contextSnapshot: {
          'dispatchedDebug': {
            'requestId': 'req-legacy-none',
            'protocol': 'openaiCompletions',
            'modelId': 'gpt-5',
            'dispatchedAt': DateTime(2026, 6, 1, 9, 40).toIso8601String(),
            'modules': const <Map<String, dynamic>>[],
            'breakdown': const ContextTokenBreakdown().toJson(),
          },
        },
      );

      final merged = mergeDispatchedHistory(
        conversationId: 'c1',
        inMemory: container.read(requestDebugStoreProvider).metadataFor('c1'),
        persistedRecords: [persistedWithDiag, persistedLegacyNoDiag],
      );
      expect(merged.map((m) => m.requestId).toList(), [
        'req-steer',
        'req-a2',
        'req-a1',
        'req-old-with-diag',
        'req-legacy-none',
      ]);
      expect(merged[3].effectiveSnapshotVersion, 'persisted-v0');
      expect(merged[3].personalization, isNotNull);
      expect(merged[4].personalization, isNull);
    });

    test('extractRecallToolReadbacks 仅提取脱敏工具名、来源引用与分项 Token，不泄露正文', () {
      const messages = [
        ResolvedMessage(
          role: ChatRole.assistant,
          parts: [
            ResolvedToolCall(
              callId: 'call-1',
              toolName: 'read_conversation',
              arguments: {'conversationId': 'conv-99', 'query': '秘密关键词'},
            ),
            ResolvedToolCall(
              callId: 'call-2',
              toolName: 'read_memory',
              arguments: {'query': '银行卡号'},
            ),
          ],
        ),
        ResolvedMessage(
          role: ChatRole.tool,
          parts: [
            ResolvedToolResult(
              callId: 'call-1',
              content: '高度敏感的原始历史正文内容不应该进入调试摘要',
            ),
            ResolvedToolResult(
              callId: 'call-2',
              content: '错误：未找到',
              isError: true,
            ),
          ],
        ),
      ];
      final readbacks = extractRecallToolReadbacks(messages);
      expect(readbacks, hasLength(2));
      expect(readbacks[0]['toolName'], 'read_conversation');
      expect(readbacks[0]['sourceRef'], 'conversation:conv-99');
      expect(readbacks[0]['estimatedTokens'], greaterThan(0));
      expect(readbacks[1]['toolName'], 'read_memory');
      expect(readbacks[1]['isError'], isTrue);
      final encoded = jsonEncode(readbacks);
      expect(encoded, isNot(contains('高度敏感')));
      expect(encoded, isNot(contains('秘密关键词')));
      expect(encoded, isNot(contains('银行卡号')));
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

  group('ContextDebugPanel 四标签页升级与浅深色窄屏渲染（320dp 2x 无溢出）', () {
    const emptyStats = MemoryConsolidationStats(
      completedJobs: 2,
      failedJobs: 0,
      pendingCandidateOps: 1,
      todayPromptTokens: 1200,
      todayOutputTokens: 300,
      todayEstimatedCostUsd: 0.01,
      totalEstimatedCostUsd: 0.05,
    );

    ContextAssemblyDiagnostics makePreviewDiag() => ContextAssemblyDiagnostics(
      assembledAt: DateTime(2026, 6, 2, 12, 0),
      snapshotVersion: 'preview-snap-v2',
      authorizationFingerprint: 'fp-preview',
      isTemporarySession: false,
      personalizationEnabled: true,
      isOrdinaryQa: true,
      isSelfInfoQuery: true,
      isPureChitChat: false,
      explicitRecallCue: true,
      executionIntent: 'preview',
      isLocalEstimate: true,
      retrievalPath: 'ftsAndLexical',
      vectorFallbackReason: 'previewLocalOnly',
      cacheHits: 3,
      budget: const ContextBudgetAllocation(
        effectiveInputWindow: 64000,
        availableRemainingTokens: 30000,
        totalBudgetTokens: 6000,
        usedTokens: 420,
        bucketBudgets: {
          ContextBudgetBucket.profileAndSummary: 1500,
          ContextBudgetBucket.longTermMemory: 2400,
          ContextBudgetBucket.recentConversations: 1200,
          ContextBudgetBucket.projectAndEnvironment: 900,
        },
        bucketUsed: {
          ContextBudgetBucket.profileAndSummary: 120,
          ContextBudgetBucket.longTermMemory: 200,
          ContextBudgetBucket.recentConversations: 100,
          ContextBudgetBucket.projectAndEnvironment: 0,
        },
        borrowedTokens: 0,
      ),
      traces: const [
        ContextTraceItem(
          candidateId: 'memory:m-preview',
          sourceKind: ContextSourceKind.longTermMemory,
          bucket: ContextBudgetBucket.longTermMemory,
          title: '预览命中记忆',
          version: 'm:m-preview:v3',
          estimatedTokens: 200,
          relevance: 0.88,
          selected: true,
          status: ContextTraceStatus.selected,
          reason: '本地词元命中',
        ),
      ],
      sourceErrors: const {},
      durationMs: 9,
    );

    ContextAssemblyDiagnostics makeStaleLiveDiag() =>
        ContextAssemblyDiagnostics(
          assembledAt: DateTime(2026, 6, 1, 9, 0),
          snapshotVersion: 'stale-live-snap-v99',
          authorizationFingerprint: 'fp-stale-live',
          isTemporarySession: false,
          personalizationEnabled: true,
          isOrdinaryQa: false,
          isSelfInfoQuery: false,
          isPureChitChat: true,
          explicitRecallCue: false,
          budget: const ContextBudgetAllocation(
            effectiveInputWindow: 64000,
            availableRemainingTokens: 12000,
            totalBudgetTokens: 4000,
            usedTokens: 999,
            bucketBudgets: {},
            bucketUsed: {},
            borrowedTokens: 0,
          ),
          traces: const [
            ContextTraceItem(
              candidateId: 'memory:m-stale',
              sourceKind: ContextSourceKind.longTermMemory,
              bucket: ContextBudgetBucket.longTermMemory,
              title: '上一轮残留记忆',
              version: 'm:m-stale:v1',
              estimatedTokens: 999,
              relevance: 0.99,
              selected: true,
              reason: '上一轮旧结果不应串台',
            ),
          ],
          sourceErrors: const {},
          durationMs: 77,
        );

    Map<String, dynamic> makeFullTab2Personalization() {
      final diag = ContextAssemblyDiagnostics(
        assembledAt: DateTime(2026, 6, 2, 13, 0),
        snapshotVersion: 'sent-snap-all10',
        authorizationFingerprint: 'fp-sent-1',
        isTemporarySession: false,
        personalizationEnabled: true,
        isOrdinaryQa: false,
        isSelfInfoQuery: true,
        isPureChitChat: false,
        explicitRecallCue: true,
        retrievalPath: 'hybridVectorFts',
        vectorFallbackReason: 'timeout',
        cacheHits: 2,
        budget: const ContextBudgetAllocation(
          effectiveInputWindow: 64000,
          availableRemainingTokens: 28000,
          totalBudgetTokens: 5000,
          usedTokens: 610,
          bucketBudgets: {},
          bucketUsed: {
            ContextBudgetBucket.longTermMemory: 240,
            ContextBudgetBucket.recentConversations: 370,
          },
          borrowedTokens: 30,
        ),
        traces: const [
          ContextTraceItem(
            candidateId: 'memory:m-selected',
            sourceKind: ContextSourceKind.longTermMemory,
            bucket: ContextBudgetBucket.longTermMemory,
            title: '全局记忆',
            version: 'm:m-selected:v4',
            estimatedTokens: 140,
            relevance: 0.95,
            selected: true,
            status: ContextTraceStatus.selected,
            reason: '向量与全文混合检索命中',
            metadata: {'sourceRef': 'memory:m-selected@v4'},
          ),
          ContextTraceItem(
            candidateId: 'memory:m-reused',
            sourceKind: ContextSourceKind.longTermMemory,
            bucket: ContextBudgetBucket.longTermMemory,
            title: '复用记忆',
            version: 'm:m-reused:v2',
            estimatedTokens: 100,
            relevance: 0.90,
            selected: true,
            status: ContextTraceStatus.snapshotReused,
            reason: '同轮复用冻结快照',
          ),
          ContextTraceItem(
            candidateId: 'source:generativeUiState',
            sourceKind: ContextSourceKind.generativeUiState,
            bucket: ContextBudgetBucket.projectAndEnvironment,
            title: '界面状态',
            version: 'disabled',
            estimatedTokens: 0,
            relevance: 0.0,
            selected: false,
            status: ContextTraceStatus.disabled,
            reason: '界面状态感知已关闭',
          ),
          ContextTraceItem(
            candidateId: 'source:hostEnvironment',
            sourceKind: ContextSourceKind.hostEnvironment,
            bucket: ContextBudgetBucket.projectAndEnvironment,
            title: '宿主环境',
            version: 'skipped',
            estimatedTokens: 0,
            relevance: 0.0,
            selected: false,
            status: ContextTraceStatus.notSearched,
            reason: '本轮提问未涉及时间或宿主环境',
          ),
          ContextTraceItem(
            candidateId: 'memory:m-low',
            sourceKind: ContextSourceKind.longTermMemory,
            bucket: ContextBudgetBucket.longTermMemory,
            title: '低分记忆',
            version: 'filtered',
            estimatedTokens: 0,
            relevance: 0.08,
            selected: false,
            status: ContextTraceStatus.belowThreshold,
            reason: '相关度低于阈值',
          ),
          ContextTraceItem(
            candidateId: 'policy:memory:unauthorized',
            sourceKind: ContextSourceKind.longTermMemory,
            bucket: ContextBudgetBucket.longTermMemory,
            title: '未授权作用域记忆',
            version: 'policy',
            estimatedTokens: 0,
            relevance: 0.0,
            selected: false,
            status: ContextTraceStatus.scopeMismatch,
            reason: '存在当前授权范围之外的记忆，已按作用域策略过滤',
          ),
          ContextTraceItem(
            candidateId: 'memory:m-conflict',
            sourceKind: ContextSourceKind.longTermMemory,
            bucket: ContextBudgetBucket.longTermMemory,
            title: '冲突记忆',
            version: 'm:m-conflict:v1',
            estimatedTokens: 60,
            relevance: 0.80,
            selected: false,
            status: ContextTraceStatus.conflict,
            winnerId: 'memory:m-selected',
            reason: '单值维度冲突，由高优先级条目胜出',
          ),
          ContextTraceItem(
            candidateId: 'memory:m-dup',
            sourceKind: ContextSourceKind.longTermMemory,
            bucket: ContextBudgetBucket.longTermMemory,
            title: '重复记忆',
            version: 'm:m-dup:v1',
            estimatedTokens: 50,
            relevance: 0.78,
            selected: false,
            status: ContextTraceStatus.deduplicated,
            winnerId: 'memory:m-selected',
            reason: '与已选条目内容等价去重',
          ),
          ContextTraceItem(
            candidateId: 'source:projectContext:timeout',
            sourceKind: ContextSourceKind.projectContext,
            bucket: ContextBudgetBucket.projectAndEnvironment,
            title: '项目资料',
            version: 'timeout',
            estimatedTokens: 0,
            relevance: 0.0,
            selected: false,
            status: ContextTraceStatus.timeout,
            reason: '来源采集超时（>600ms），已跳过',
          ),
          ContextTraceItem(
            candidateId: 'memory:m-trim',
            sourceKind: ContextSourceKind.longTermMemory,
            bucket: ContextBudgetBucket.longTermMemory,
            title: '超预算记忆',
            version: 'm:m-trim:v1',
            estimatedTokens: 400,
            relevance: 0.55,
            selected: false,
            status: ContextTraceStatus.budgetTrimmed,
            reason: '超出本轮个性化上下文预算',
          ),
          // 近期会话 3 种分段：overview / verbatim / mixed
          ContextTraceItem(
            candidateId: 'recent_conv:c-ov',
            sourceKind: ContextSourceKind.recentConversations,
            bucket: ContextBudgetBucket.recentConversations,
            title: '近期概览',
            version: 'c:c-ov:v1',
            estimatedTokens: 110,
            relevance: 0.84,
            selected: true,
            status: ContextTraceStatus.selected,
            reason: '近期授权会话概览',
            metadata: {
              'digestSegment': 'overview',
              'coverageLabel': '覆盖至 10:30 摘要',
              'sourceRef': 'conversation:c-ov#msg-1',
              'usedCache': true,
            },
          ),
          ContextTraceItem(
            candidateId: 'recent_conv:c-vb',
            sourceKind: ContextSourceKind.recentConversations,
            bucket: ContextBudgetBucket.recentConversations,
            title: '近期原话',
            version: 'c:c-vb:v2',
            estimatedTokens: 120,
            relevance: 0.82,
            selected: true,
            status: ContextTraceStatus.selected,
            reason: '近期授权会话原话补充',
            metadata: {
              'digestSegment': 'verbatim',
              'sourceRef': 'conversation:c-vb#msg-9',
            },
          ),
          ContextTraceItem(
            candidateId: 'recent_conv:c-mx',
            sourceKind: ContextSourceKind.recentConversations,
            bucket: ContextBudgetBucket.recentConversations,
            title: '概览加补充',
            version: 'c:c-mx:v3',
            estimatedTokens: 140,
            relevance: 0.86,
            selected: true,
            status: ContextTraceStatus.selected,
            reason: '近期会话摘要与后续原话补全',
            metadata: {
              'digestSegment': 'mixed',
              'coverageLabel': '摘要截至昨日 + 2 条最新结论',
              'sourceRef': 'conversation:c-mx#msg-12',
            },
          ),
        ],
        sourceErrors: const {ContextSourceKind.projectContext: '检索超时已跳过'},
        durationMs: 28,
      );
      return {
        ...diag.toSafeMetadataJson(),
        'toolReadbacks': const [
          {
            'toolName': 'read_conversation',
            'estimatedTokens': 190,
            'isError': false,
            'sourceRef': 'conversation:c-ov#msg-1',
          },
          {'toolName': 'read_memory', 'estimatedTokens': 85, 'isError': false},
        ],
      };
    }

    testWidgets('Tab 1 严格只读 preview.personalizationDiagnostics，绝不串台上一轮 live', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final container = ProviderContainer(
        overrides: [
          conversationRequestsProvider('c1')
              .overrideWith((_) => Stream.value(const <ModelRequestRecord>[])),
          memoryConsolidationStatsProvider.overrideWith(
            (_) async => emptyStats,
          ),
          nextTurnContextPreviewProvider('c1').overrideWith(
            (_) async => NextTurnContextPreview(
              conversationId: 'c1',
              assembledPrompt: null,
              moduleOrder: const [
                '基础行为',
                'personalization_snapshot',
                'history (2)',
              ],
              breakdown: const ContextTokenBreakdown(
                behaviorPromptTokens: 120,
                dynamicMemoryAndRecallTokens: 420,
              ),
              personalizationDiagnostics: makePreviewDiag(),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      // 注入截然不同的上一轮 live 诊断，验证 Tab 1 绝不会串台展示它
      container
          .read(contextDiagnosticsStoreProvider.notifier)
          .record('c1', makeStaleLiveDiag());

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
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

      expect(find.text('本地估算（零远端请求）'), findsOneWidget);
      expect(find.text('3 项'), findsOneWidget);
      expect(find.text('普通问答：是'), findsOneWidget);
      expect(find.text('自指信息：是'), findsOneWidget);
      expect(find.text('纯闲聊：否'), findsOneWidget);
      expect(find.text('显式回忆：是'), findsOneWidget);
      expect(find.textContaining('preview-snap-v2'), findsOneWidget);
      expect(find.textContaining('预览命中记忆'), findsOneWidget);

      // 上一轮 live 诊断内容严禁串台出现在 Tab 1
      expect(find.textContaining('stale-live-snap-v99'), findsNothing);
      expect(find.textContaining('上一轮残留记忆'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Tab 1 在 preview 缺失时提示「暂无下一轮预览诊断」，绝不回退借用 live', (tester) async {
      tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final container = ProviderContainer(
        overrides: [
          conversationRequestsProvider('c1')
              .overrideWith((_) => Stream.value(const <ModelRequestRecord>[])),
          memoryConsolidationStatsProvider.overrideWith(
            (_) async => emptyStats,
          ),
          nextTurnContextPreviewProvider('c1').overrideWith((_) async => null),
        ],
      );
      addTearDown(container.dispose);

      container
          .read(contextDiagnosticsStoreProvider.notifier)
          .record('c1', makeStaleLiveDiag());

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.dark(),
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

      expect(find.text('暂无下一轮预览诊断'), findsOneWidget);
      expect(find.textContaining('stale-live-snap-v99'), findsNothing);
      expect(find.textContaining('上一轮残留记忆'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    for (final brightness in [Brightness.light, Brightness.dark]) {
      testWidgets(
        '${brightness.name} 主题 320dp 2x：Tab 2 全部 10 类状态、概览/原话/工具回读、检索降级、记忆 ID 排查与历史无记录切换',
        (tester) async {
          tester.view.physicalSize = const Size(320, 800);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          final container = ProviderContainer(
            overrides: [
              conversationRequestsProvider('c1').overrideWith(
                (_) => Stream.value([
                  ModelRequestRecord(
                    id: 'req-legacy-unrecorded',
                    conversationId: 'c1',
                    profileId: 'p1',
                    protocol: 'openaiCompletions',
                    requestedModelId: 'gpt-5',
                    attemptIndex: 1,
                    createdAt: DateTime(2026, 6, 2, 11, 0),
                    contextSnapshot: {
                      'dispatchedDebug': {
                        'requestId': 'req-legacy-unrecorded',
                        'protocol': 'openaiCompletions',
                        'modelId': 'gpt-5',
                        'dispatchedAt': DateTime(
                          2026,
                          6,
                          2,
                          11,
                          0,
                        ).toIso8601String(),
                        'modules': const [
                          {
                            'name': 'messages[0] (user)',
                            'role': 'user',
                            'sha256': 'abcdef1234567890',
                            'estimatedTokens': 18,
                          },
                        ],
                        'breakdown': const ContextTokenBreakdown(
                          historyAndSummaryTokens: 18,
                        ).toJson(),
                      },
                    },
                  ),
                ]),
              ),
              memoryConsolidationStatsProvider.overrideWith(
                (_) async => emptyStats,
              ),
              nextTurnContextPreviewProvider('c1')
                  .overrideWith((_) async => null),
            ],
          );
          addTearDown(container.dispose);

          container
              .read(requestDebugStoreProvider.notifier)
              .recordDispatched(
                requestId: 'req-sent-latest',
                conversationId: 'c1',
                modelId: 'gpt-5',
                isTemporarySession: false,
                event: DispatchedRequestEvent(
                  protocol: ApiProtocol.openaiResponses,
                  uri: Uri.parse('https://api.example.com/v1/responses'),
                  headers: const {},
                  payload: {
                    'model': 'gpt-5',
                    'input': [
                      {'role': 'user', 'content': '继续上次的讨论'},
                    ],
                  },
                  dispatchedAt: DateTime(2026, 6, 2, 13, 0),
                ),
                breakdown: const ContextTokenBreakdown(
                  dynamicMemoryAndRecallTokens: 610,
                ),
                personalization: makeFullTab2Personalization(),
                attemptNumber: 2,
                isSteerRebuilt: true,
              );

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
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

          // 切到 Tab 2「本轮实际发送」
          await tester.tap(find.text('本轮实际发送'));
          await tester.pumpAndSettle();

          // 校验重试、插话重检、快照版本、检索路径与向量降级原因
          expect(find.text('第 2 次（重试）'), findsOneWidget);
          expect(find.text('Steer 话题切换后重检'), findsOneWidget);
          expect(find.text('sent-snap-all10'), findsOneWidget);
          expect(find.textContaining('hybridVectorFts'), findsOneWidget);
          expect(find.textContaining('timeout'), findsWidgets);

          // 校验全部 10 种状态中文标签均展示
          for (final label in const [
            '最终发送',
            '快照复用',
            '未启用',
            '未检索',
            '低于阈值',
            '作用域不符',
            '冲突',
            '去重',
            '超时',
            '预算裁剪',
          ]) {
            expect(
              find.textContaining(label),
              findsWidgets,
              reason: 'Tab 2 should render trace status "$label"',
            );
          }

          // 校验冲突胜出者追溯
          expect(find.text('胜出：memory:m-selected'), findsWidgets);

          // 校验近期会话 3 种分段 + 工具回读 + 覆盖范围与脱敏来源
          expect(find.text('近期会话概览'), findsWidgets);
          expect(find.text('补充原话'), findsWidgets);
          expect(find.text('概览+补充'), findsWidgets);
          expect(find.text('工具回读'), findsOneWidget);
          expect(find.textContaining('覆盖至 10:30 摘要'), findsOneWidget);
          expect(find.textContaining('摘要截至昨日 + 2 条最新结论'), findsOneWidget);
          expect(find.textContaining('conversation:c-ov#msg-1'), findsWidgets);
          expect(find.textContaining('read_conversation'), findsOneWidget);
          expect(find.textContaining('read_memory'), findsOneWidget);

          // 授权记忆 ID 排查：命中已入选与冲突淘汰条目
          final lookupField = find.byKey(
            const ValueKey('debug-memory-id-lookup'),
          );
          expect(lookupField, findsOneWidget);
          await tester.ensureVisible(lookupField);
          await tester.enterText(lookupField, '#m-selected');
          await tester.pumpAndSettle();
          expect(find.textContaining('向量与全文混合检索命中'), findsWidgets);

          await tester.enterText(lookupField, 'm-conflict');
          await tester.pumpAndSettle();
          expect(find.textContaining('单值维度冲突，由高优先级条目胜出'), findsWidgets);

          // 授权记忆 ID 排查：未授权/不存在条目只显示策略原因，零正文/向量/密钥泄漏
          await tester.enterText(lookupField, 'm-unauth-999');
          await tester.pumpAndSettle();
          expect(find.textContaining('未在已授权候选轨迹中出现'), findsOneWidget);
          expect(find.textContaining('作用域或个人资料策略限制'), findsOneWidget);

          // 切换到旧历史请求（无 personalization 记录）
          final legacyPill = find.byKey(
            const ValueKey('dispatched-req-req-legacy-unrecorded'),
          );
          await tester.ensureVisible(legacyPill);
          await tester.pumpAndSettle();
          await tester.tap(legacyPill);
          await tester.pumpAndSettle();
          expect(find.text('该历史请求未记录个性化诊断'), findsOneWidget);

          // 切换 Tab 3 & Tab 4 确认无溢出
          final budgetTab = find.text('预算与缓存');
          await tester.ensureVisible(budgetTab);
          await tester.tap(budgetTab);
          await tester.pumpAndSettle();
          final bodyTab = find.text('单次正文调试');
          await tester.ensureVisible(bodyTab);
          await tester.tap(bodyTab);
          await tester.pumpAndSettle();
          expect(find.text('开启单次正文调试'), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  });

  group('ConversationActionMenu 临时会话撤权清理联动', () {
    testWidgets(
      '切换为临时会话时立即触发 requestDebugStoreProvider.onPermissionOrPrivacyRevoked',
      (tester) async {
        final fakeRepo = _FakeConversationRepository();
        final conversation = Conversation(
          id: 'conv-privacy-1',
          title: '常规对话',
          createdAt: DateTime(2026, 6, 1),
          updatedAt: DateTime(2026, 6, 1),
          isTemporary: false,
        );

        final container = ProviderContainer(
          overrides: [
            conversationRepositoryProvider.overrideWith((_) async => fakeRepo),
          ],
        );
        addTearDown(container.dispose);

        // 预先写入目标会话与另一会话的调试元数据及正文缓存
        final debugStore = container.read(requestDebugStoreProvider.notifier);
        debugStore.setBodyCaptureEnabled(true);
        for (final cid in const ['conv-privacy-1', 'conv-other']) {
          debugStore.recordDispatched(
            requestId: 'req-$cid',
            conversationId: cid,
            modelId: 'gpt-5',
            isTemporarySession: false,
            event: DispatchedRequestEvent(
              protocol: ApiProtocol.openaiCompletions,
              uri: Uri.parse('https://api.example.com/v1/chat/completions'),
              headers: const {},
              payload: {
                'model': 'gpt-5',
                'messages': [
                  {'role': 'user', 'content': 'cached body for $cid'},
                ],
              },
              dispatchedAt: DateTime(2026, 6, 1),
            ),
            breakdown: const ContextTokenBreakdown(historyAndSummaryTokens: 20),
          );
        }
        expect(
          container
              .read(requestDebugStoreProvider)
              .payloadsFor('conv-privacy-1'),
          isNotEmpty,
        );
        expect(
          container
              .read(requestDebugStoreProvider)
              .metadataFor('conv-privacy-1'),
          isNotEmpty,
        );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topRight,
                  child: ConversationActionMenu(conversation: conversation),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 打开菜单并点击「设为临时会话」
        await tester.tap(
          find.byKey(const ValueKey('conversation-menu-conv-privacy-1')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('toggle-temporary-conv-privacy-1')),
        );
        await tester.pumpAndSettle();

        expect(fakeRepo.temporaryCalls, [
          (id: 'conv-privacy-1', isTemporary: true),
        ]);
        final after = container.read(requestDebugStoreProvider);
        expect(after.payloadsFor('conv-privacy-1'), isEmpty);
        expect(after.metadataFor('conv-privacy-1'), isEmpty);
        expect(after.globalPayloadBytes, 0);
        // 其他会话元数据未误删
        expect(after.metadataFor('conv-other'), isNotEmpty);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
