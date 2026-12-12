import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/core/error/provider_error.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/conversation.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/features/chat/chat_controller.dart';
import 'package:phase/features/chat/chat_page.dart';
import 'package:phase/features/chat/chat_retry_message.dart';
import 'package:phase/features/chat/chat_retry_message_bubble.dart';
import 'package:phase/features/chat/chat_transcript.dart';
import 'package:phase/features/chat/model_retry.dart';
import 'package:phase/features/chat/model_selection.dart';
import 'package:phase/features/chat/system_message_bubble.dart';
import 'package:phase/features/tools/tool.dart';

import '../../support/async_test_helpers.dart';
import '../tools/tool_loop_harness.dart';

void main() {
  final baseTime = DateTime(2026, 5, 1, 10);

  ChatMessage makeMsg(
    String id, {
    String? parentId,
    String? runId,
    required ChatRole role,
    MessageStatus status = MessageStatus.completed,
    List<MessagePart> parts = const [],
    int seconds = 0,
  }) => ChatMessage(
    id: id,
    conversationId: 'c1',
    parentId: parentId,
    runId: runId,
    role: role,
    status: status,
    parts: parts,
    createdAt: baseTime.add(Duration(seconds: seconds)),
  );

  group('resolveRetryAnchorMessage 失败重试锚点推导', () {
    test('首轮连续多次自动重试失败后回退到原始用户消息', () {
      final branch = [
        makeMsg(
          'u1',
          role: ChatRole.user,
          parts: const [TextPart(text: '你好')],
          seconds: 0,
        ),
        makeMsg(
          's-ctx',
          parentId: 'u1',
          runId: 'r1',
          role: ChatRole.system,
          parts: const [RuntimeContextPart(section: 'env', text: '<env/>')],
          seconds: 1,
        ),
        makeMsg(
          'a1',
          parentId: 's-ctx',
          runId: 'r1',
          role: ChatRole.assistant,
          status: MessageStatus.failed,
          seconds: 2,
        ),
        makeMsg(
          's1',
          parentId: 'a1',
          runId: 'r1',
          role: ChatRole.system,
          status: MessageStatus.failed,
          parts: const [TextPart(text: '503')],
          seconds: 3,
        ),
        makeMsg(
          'a2',
          parentId: 's1',
          runId: 'r1',
          role: ChatRole.assistant,
          status: MessageStatus.failed,
          parts: const [TextPart(text: '半截正文')],
          seconds: 4,
        ),
        makeMsg(
          's2',
          parentId: 'a2',
          runId: 'r1',
          role: ChatRole.system,
          status: MessageStatus.failed,
          parts: const [TextPart(text: '连接中断')],
          seconds: 5,
        ),
      ];

      expect(resolveRetryAnchorMessage(branch)?.id, 'u1');
    });

    test('多轮工具循环中途 API 失败时停在最后一条工具结果，保留已完成步骤', () {
      final branch = [
        makeMsg(
          'u1',
          role: ChatRole.user,
          parts: const [TextPart(text: '读文件并总结')],
          seconds: 0,
        ),
        makeMsg(
          'a1',
          parentId: 'u1',
          runId: 'r1',
          role: ChatRole.assistant,
          parts: const [ToolCallPart(toolCallId: 'tc1')],
          seconds: 1,
        ),
        makeMsg(
          't1',
          parentId: 'a1',
          runId: 'r1',
          role: ChatRole.tool,
          parts: const [
            ToolResultPart(toolCallId: 'tc1'),
            TextPart(text: '文件内容'),
          ],
          seconds: 2,
        ),
        makeMsg(
          's-rt',
          parentId: 't1',
          runId: 'r1',
          role: ChatRole.system,
          parts: const [
            RuntimeContextPart(section: 'permissions', text: '<perm/>'),
          ],
          seconds: 3,
        ),
        makeMsg(
          'a2',
          parentId: 's-rt',
          runId: 'r1',
          role: ChatRole.assistant,
          status: MessageStatus.failed,
          seconds: 4,
        ),
        makeMsg(
          's2',
          parentId: 'a2',
          runId: 'r1',
          role: ChatRole.system,
          status: MessageStatus.failed,
          parts: const [TextPart(text: '429')],
          seconds: 5,
        ),
      ];

      expect(resolveRetryAnchorMessage(branch)?.id, 't1');
    });

    test('后台任务完成续答失败时保留 task_completion 通知作为重试锚点', () {
      final branch = [
        makeMsg(
          'u1',
          role: ChatRole.user,
          parts: const [TextPart(text: '跑构建')],
          seconds: 0,
        ),
        makeMsg(
          'a1',
          parentId: 'u1',
          runId: 'r1',
          role: ChatRole.assistant,
          parts: const [TextPart(text: '已启动后台构建')],
          seconds: 1,
        ),
        makeMsg(
          's-task',
          parentId: 'a1',
          runId: 'r2',
          role: ChatRole.system,
          parts: const [
            RuntimeContextPart(
              section: 'task_completion',
              text: '<phase_runtime_context section="task_completion">\n{"tasks":[]}\n</phase_runtime_context>',
            ),
          ],
          seconds: 2,
        ),
        makeMsg(
          's-ctx',
          parentId: 's-task',
          runId: 'r2',
          role: ChatRole.system,
          parts: const [RuntimeContextPart(section: 'env', text: '<env/>')],
          seconds: 3,
        ),
        makeMsg(
          'a2',
          parentId: 's-ctx',
          runId: 'r2',
          role: ChatRole.assistant,
          status: MessageStatus.failed,
          seconds: 4,
        ),
        makeMsg(
          's2',
          parentId: 'a2',
          runId: 'r2',
          role: ChatRole.system,
          status: MessageStatus.failed,
          parts: const [TextPart(text: '服务商暂时不可用')],
          seconds: 5,
        ),
      ];

      expect(resolveRetryAnchorMessage(branch)?.id, 's-task');
    });
  });

  group('computeBranchProjection 失败空分支过滤', () {
    test('零输出 API 失败后重试成功时不计入同级分支，有部分正文时仍保留切换', () {
      final zeroOutputMessages = [
        makeMsg(
          'u1',
          role: ChatRole.user,
          parts: const [TextPart(text: '你好')],
          seconds: 0,
        ),
        makeMsg(
          'a1',
          parentId: 'u1',
          runId: 'r1',
          role: ChatRole.assistant,
          status: MessageStatus.failed,
          seconds: 1,
        ),
        makeMsg(
          's1',
          parentId: 'a1',
          runId: 'r1',
          role: ChatRole.system,
          status: MessageStatus.failed,
          parts: const [TextPart(text: 'API Key 无效')],
          seconds: 2,
        ),
        makeMsg(
          'a2',
          parentId: 'u1',
          runId: 'r2',
          role: ChatRole.assistant,
          parts: const [TextPart(text: '重试后的回答')],
          seconds: 3,
        ),
      ];

      final thread = ConversationThread(
        conversation: Conversation(
          id: 'c1',
          title: '测试',
          createdAt: baseTime,
          updatedAt: baseTime,
          currentMessageId: 'a2',
        ),
        messages: zeroOutputMessages,
        branch: [zeroOutputMessages[0], zeroOutputMessages[3]],
        currentMessageId: 'a2',
      );
      final visible = visibleMessages(thread, const ChatState());
      final proj = computeBranchProjection(
        thread: thread,
        visibleMessages: visible,
        isGeneratingThisConversation: false,
      );
      expect(proj.byVisibleId['a2']!.hasSiblings, isFalse);

      final partialMessages = [
        zeroOutputMessages[0],
        zeroOutputMessages[1].copyWith(parts: const [TextPart(text: '部分输出')]),
        zeroOutputMessages[2],
        zeroOutputMessages[3],
      ];
      final partialThread = ConversationThread(
        conversation: thread.conversation,
        messages: partialMessages,
        branch: [partialMessages[0], partialMessages[3]],
        currentMessageId: 'a2',
      );
      final partialProj = computeBranchProjection(
        thread: partialThread,
        visibleMessages: visibleMessages(partialThread, const ChatState()),
        isGeneratingThisConversation: false,
      );
      expect(partialProj.byVisibleId['a2']!.hasSiblings, isTrue);
      expect(partialProj.byVisibleId['a2']!.totalCount, 2);
    });
  });

  group('ChatController 失败重试与立即重试', () {
    test('工具循环第二轮 API 失败后调用 retryFailedTurn 保留工具结果且不重放工具', () async {
      final tool = RecordingTool(name: 'write_file', policy: ToolPolicy.allow);
      final h = await ToolLoopHarness.create(registry: ToolRegistry([tool]));
      h.provider.turns.addAll([
        toolTurn(callId: 'write_1', toolName: 'write_file', arguments: '{}'),
        Stream.error(
          const ProviderError(ProviderErrorCategory.auth, 'API Key 无效'),
        ),
        textTurn('续跑完成的最终回答'),
      ]);

      await h.controller().send('修改文件');
      expect((await h.latestRun()).status, RunStatus.failed);
      expect(tool.executions, hasLength(1));

      await h.controller().retryFailedTurn();

      expect(tool.executions, hasLength(1));
      final results = h.provider.requests.last.messages
          .expand((m) => m.parts)
          .whereType<ResolvedToolResult>()
          .toList();
      expect(results, hasLength(1));
      expect((await h.branch()).last.text, '续跑完成的最终回答');
      expect((await h.latestRun()).status, RunStatus.completed);
    });

    test('自动重试长退避期间调用 retryNow 立即跳过等待并完成请求', () async {
      final h = await ToolLoopHarness.create(
        retryPolicy: const ModelRetryPolicy(
          maxRetries: 2,
          baseDelay: Duration(seconds: 60),
        ),
      );
      h.provider.turns.addAll([
        Stream.error(
          const ProviderError(ProviderErrorCategory.providerError, '服务商暂时不可用'),
        ),
        textTurn('立即重试成功'),
      ]);

      final sending = h.controller().send('测试立即重试');
      await h.waitUntil(
        () => h.state().retry?.phase == ModelRetryPhase.waiting,
      );
      h.controller().retryNow(h.conversationId()!);
      await sending.timeout(const Duration(seconds: 5));

      expect(h.provider.requests, hasLength(2));
      expect((await h.branch()).last.text, '立即重试成功');
      expect((await h.latestRun()).status, RunStatus.completed);
    });

    test('未配置模型时调用 retryFailedTurn 抛出 Failure 且不卡在生成态', () async {
      final h = await ToolLoopHarness.create();
      h.provider.turns.add(
        Stream.error(
          const ProviderError(ProviderErrorCategory.auth, 'API Key 无效'),
        ),
      );
      await h.controller().send('测试无模型');
      await (h.database.delete(h.database.providerProfiles)).go();
      await h.waitUntil(() async {
        h.container.invalidate(modelSelectionProvider);
        return await h.container.read(modelSelectionProvider.future) == null;
      });

      await expectLater(
        h.controller().retryFailedTurn(),
        throwsA(isA<UnknownFailure>()),
      );
      expect(h.state().isGenerating, isFalse);
      expect((await h.branch()).last.status, MessageStatus.failed);
    });
  });

  group('失败卡片与自动重试卡片 UI', () {
    for (final dark in [false, true]) {
      testWidgets('SystemMessageBubble 失败重试卡（dark=$dark）：320dp/2x 无溢出且防重复点击', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        var retryCount = 0;
        final gate = Completer<void>();
        await tester.pumpWidget(
          MaterialApp(
            theme: dark ? AppTheme.dark() : AppTheme.light(),
            home: MediaQuery(
              data: const MediaQueryData(
                size: Size(320, 640),
                textScaler: TextScaler.linear(2),
                disableAnimations: true,
              ),
              child: Scaffold(
                body: SingleChildScrollView(
                  child: SystemMessageBubble(
                    message: makeMsg(
                      's1',
                      role: ChatRole.system,
                      status: MessageStatus.failed,
                      parts: const [TextPart(text: '模型请求失败：API Key 无效或已过期')],
                    ),
                    hasPrecedingAssistant: false,
                    showSwitchModel: true,
                    onRetry: () {
                      retryCount++;
                      return gate.future;
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('回复未完成'), findsOneWidget);
        expect(find.text('API Key 无效或已过期'), findsOneWidget);
        final retryButton = find.byKey(const ValueKey('retry-failed-message'));
        final switchButton = find.byKey(
          const ValueKey('switch-model-failed-message'),
        );
        expect(retryButton, findsOneWidget);
        expect(switchButton, findsOneWidget);

        // 连续点击仅触发一次重试回调，结束后恢复可点态。
        await tester.tap(retryButton);
        await tester.pump();
        await tester.tap(retryButton);
        await tester.pump();
        expect(retryCount, 1);

        gate.complete();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('ChatRetryMessageBubble 等待态展示立即重试，请求中隐藏该按钮', (tester) async {
      var retryNowCalls = 0;
      late StateSetter update;
      var retry = ModelRetryState(
        attempt: 1,
        maxRetries: 5,
        delay: const Duration(seconds: 30),
        retryAt: DateTime.now().add(const Duration(seconds: 30)),
        message: '服务商暂时不可用，请稍后再试',
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                update = setState;
                return ChatRetryMessageBubble(
                  message: ChatRetryMessage(
                    conversationId: 'c1',
                    createdAt: baseTime,
                    retry: retry,
                  ),
                  hasPrecedingAssistant: false,
                  onRetryNow: () => retryNowCalls++,
                );
              },
            ),
          ),
        ),
      );

      final retryNowButton = find.byKey(const ValueKey('retry-now-button'));
      expect(retryNowButton, findsOneWidget);
      await tester.tap(retryNowButton);
      await tester.pump();
      expect(retryNowCalls, 1);

      update(() {
        retry = const ModelRetryState(
          attempt: 1,
          maxRetries: 5,
          delay: Duration(seconds: 30),
          phase: ModelRetryPhase.requesting,
          message: '服务商暂时不可用，请稍后再试',
        );
      });
      await tester.pump();
      expect(retryNowButton, findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('历史失败系统消息与轮次上限提示不展示重试按钮', (tester) async {
      var retried = 0;
      Future<void> onRetry() async => retried++;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: Scaffold(
            body: ChatTranscript(
              conversationId: 'c1',
              onRetryFailure: onRetry,
              messages: [
                makeMsg(
                  'u1',
                  role: ChatRole.user,
                  parts: const [TextPart(text: '第一问')],
                ),
                makeMsg(
                  's1',
                  role: ChatRole.system,
                  status: MessageStatus.failed,
                  parts: const [TextPart(text: '历史网络错误')],
                ),
                makeMsg(
                  'u2',
                  role: ChatRole.user,
                  parts: const [TextPart(text: '第二问')],
                ),
                makeMsg(
                  's-limit',
                  role: ChatRole.system,
                  status: MessageStatus.failed,
                  parts: const [
                    TextPart(
                      text: '应用已达到本次运行的 10 轮上限，任务已停止。已执行的工具结果已保留，可发送“继续”接着处理。',
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('retry-failed-message')), findsNothing);
      expect(
        find.byKey(const ValueKey('switch-model-failed-message')),
        findsNothing,
      );
      expect(retried, 0);
      expect(tester.takeException(), isNull);
    });
  });

  group('ChatPage 端到端 API 失败重试流程', () {
    Future<void> pumpChatPage(
      WidgetTester tester,
      ToolLoopHarness harness,
    ) async {
      tester.view.physicalSize = const Size(400, 860);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final router = GoRouter(
        routes: [
          GoRoute(path: '/', builder: (context, state) => const ChatPage()),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: harness.container,
          child: MaterialApp.router(
            theme: AppTheme.light(),
            routerConfig: router,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!,
            ),
          ),
        ),
      );
      await _settle(tester);
    }

    testWidgets('零输出 API 失败展示重试与换个模型按钮，点击重试后成功回复且无多余分支切换器', (tester) async {
      final harness = await ToolLoopHarness.create(
        models: const [
          ProfileModel(id: 'model-a', enabled: true, supportsTools: true),
        ],
      );
      await pumpChatPage(tester, harness);

      harness.provider.turns.addAll([
        Stream.error(
          const ProviderError(ProviderErrorCategory.auth, 'API Key 无效或已过期'),
        ),
        textTurn('重试后成功拿到回复'),
      ]);

      await tester.enterText(
        find.byKey(const ValueKey('chat-message-input')),
        '你好相月',
      );
      await tester.pump();
      await tester.tap(find.byTooltip('发送'));
      await tester.pump();
      await pumpUntil(
        tester,
        () =>
            harness.provider.requests.length == 1 &&
            !harness.state().isGenerating,
        reason: '首次失败请求未结束',
      );
      await _settle(tester);

      expect(find.text('回复未完成'), findsOneWidget);
      expect(find.text('API Key 无效或已过期'), findsOneWidget);
      final retryButton = find.byKey(const ValueKey('retry-failed-message'));
      expect(retryButton, findsOneWidget);
      expect(
        find.byKey(const ValueKey('switch-model-failed-message')),
        findsOneWidget,
      );

      await tester.tap(retryButton);
      await tester.pump();
      await pumpUntil(
        tester,
        () =>
            harness.provider.requests.length == 2 &&
            !harness.state().isGenerating,
        reason: '点击重试后的请求未完成',
      );
      await _settle(tester);

      expect(find.byKey(const ValueKey('retry-failed-message')), findsNothing);
      expect(find.text('重试后成功拿到回复', findRichText: true), findsOneWidget);
      expect(find.text('2 / 2'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('流式中途 API 失败保留部分正文并仅展示一张带重试按钮的失败卡片', (tester) async {
      final harness = await ToolLoopHarness.create(
        retryPolicy: const ModelRetryPolicy(maxRetries: 0),
        models: const [
          ProfileModel(id: 'model-a', enabled: true, supportsTools: true),
        ],
      );
      await pumpChatPage(tester, harness);

      harness.provider.turns.addAll([
        Stream.fromIterable([
          const PartStart(partId: 't0', kind: PartKind.text),
          const TextDelta(partId: 't0', text: '流到一半的正文'),
          const ResponseError(
            error: ProviderError(
              ProviderErrorCategory.providerError,
              '上游连接异常断开',
            ),
          ),
        ]),
        textTurn('重新生成的完整回答'),
      ]);

      await tester.enterText(
        find.byKey(const ValueKey('chat-message-input')),
        '讲个故事',
      );
      await tester.pump();
      await tester.tap(find.byTooltip('发送'));
      await tester.pump();
      await pumpUntil(
        tester,
        () =>
            harness.provider.requests.length == 1 &&
            !harness.state().isGenerating,
        reason: '中途失败请求未结束',
      );
      await _settle(tester);

      expect(find.text('流到一半的正文', findRichText: true), findsOneWidget);
      expect(find.text('已中断'), findsOneWidget);
      expect(find.text('回复未完成'), findsOneWidget);
      expect(find.text('上游连接异常断开'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('retry-failed-message')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('retry-failed-message')));
      await tester.pump();
      await pumpUntil(
        tester,
        () =>
            harness.provider.requests.length == 2 &&
            !harness.state().isGenerating,
        reason: '重试请求未完成',
      );
      await _settle(tester);

      expect(find.byKey(const ValueKey('retry-failed-message')), findsNothing);
      expect(find.text('重新生成的完整回答', findRichText: true), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('自动重试长退避期间在聊天页点击立即重试立刻发起下一次请求并成功', (tester) async {
      final harness = await ToolLoopHarness.create(
        retryPolicy: const ModelRetryPolicy(
          maxRetries: 3,
          baseDelay: Duration(seconds: 60),
        ),
        models: const [
          ProfileModel(id: 'model-a', enabled: true, supportsTools: true),
        ],
      );
      await pumpChatPage(tester, harness);

      harness.provider.turns.addAll([
        Stream.error(
          const ProviderError(ProviderErrorCategory.providerError, '服务商暂时不可用'),
        ),
        textTurn('提前唤醒重试成功'),
      ]);

      await tester.enterText(
        find.byKey(const ValueKey('chat-message-input')),
        '测试跳过倒计时',
      );
      await tester.pump();
      await tester.tap(find.byTooltip('发送'));
      await tester.pump();
      await pumpUntil(
        tester,
        () => harness.state().retry?.phase == ModelRetryPhase.waiting,
        reason: '未进入自动重试等待态',
      );
      await _settle(tester);

      final retryNowButton = find.byKey(const ValueKey('retry-now-button'));
      expect(retryNowButton, findsOneWidget);
      await tester.tap(retryNowButton);
      await tester.pump();
      await pumpUntil(
        tester,
        () =>
            harness.provider.requests.length == 2 &&
            !harness.state().isGenerating,
        reason: '立即重试未完成',
      );
      await _settle(tester);

      expect(find.text('提前唤醒重试成功', findRichText: true), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(milliseconds: 60));
  }
}
