import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/features/chat/chat_page.dart';
import 'package:phase/features/chat/chat_run_banner.dart';
import 'package:phase/features/chat/qiaoyue_thread_rail.dart';
import 'package:phase/features/chat/streaming_tool_argument_scanner.dart';
import 'package:phase/features/chat/tool_call_card.dart';
import 'package:phase/features/chat/tool_confirmation_host.dart';
import 'package:phase/features/chat/tool_confirmation_sheet.dart';
import 'package:phase/features/execution/execution_controller.dart';
import 'package:phase/features/tools/ask_question_models.dart';
import 'package:phase/features/tools/ask_question_tool.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/tools/tool_card.dart';
import 'package:phase/features/tools/tool_executor.dart';
import 'package:phase/features/tools/tool_question_panel.dart';

import '../../support/async_test_helpers.dart';
import '../tools/tool_loop_harness.dart';

void main() {
  ToolCallRecord makeQuestionRecord({
    String id = 'ask-call-1',
    String runId = 'run-1',
    ToolCallStatus status = ToolCallStatus.executing,
    String? result,
    Map<String, dynamic>? arguments,
  }) => ToolCallRecord(
    id: id,
    runId: runId,
    assistantMessageId: 'msg-1',
    toolName: AskQuestionTool.toolName,
    arguments:
        arguments ??
        const {
          'questions': [
            {
              'id': 'mode',
              'header': '实现方式',
              'question': '希望采用哪种布局？',
              'options': [
                {'label': '内联卡片', 'description': '直接嵌在消息列表'},
                {'label': '底部面板', 'description': '从底部弹出'},
              ],
            },
            {
              'id': 'extras',
              'header': '附加项',
              'question': '需要附带哪些能力？',
              'multiSelect': true,
              'options': [
                {'label': '草稿保存'},
                {'label': '单题跳过'},
              ],
            },
          ],
        },
    channel: ExecutionChannel.app,
    defaultPolicy: ToolPolicy.allow,
    status: status,
    result: result,
    createdAt: DateTime(2026, 12, 9, 16),
    startedAt: DateTime(2026, 12, 9, 16),
    finishedAt: status == ToolCallStatus.succeeded
        ? DateTime(2026, 12, 9, 16, 0, 2)
        : null,
  );

  group('审批卡片点击允许后退场不闪灰白回归', () {
    testWidgets('开启动画时点击允许一次，确认栏收起全程零异常且不出现 ErrorWidget', (tester) async {
      final navKey = GlobalKey<NavigatorState>();
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final recordNotifier = ValueNotifier<ToolCallRecord>(
        ToolCallRecord(
          id: 'confirm-call-1',
          runId: 'run-confirm',
          assistantMessageId: 'msg-1',
          toolName: 'write_file',
          arguments: const {'path': 'notes.md', 'content': 'hello'},
          channel: ExecutionChannel.app,
          defaultPolicy: ToolPolicy.ask,
          status: ToolCallStatus.awaitingConfirmation,
          createdAt: DateTime(2026, 12, 9, 16),
        ),
      );
      addTearDown(recordNotifier.dispose);

      final exec = container.read(executionControllerProvider.notifier);
      exec.beginRun('run-confirm', stop: () {});
      final decisionFuture = exec.confirm(
        ToolConfirmationRequest(
          record: recordNotifier.value,
          summary: '写入文件',
          policy: ToolPolicy.ask,
        ),
        RunCancellation(),
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            navigatorKey: navKey,
            theme: AppTheme.light(),
            home: ToolConfirmationHost(
              navigatorKey: navKey,
              child: ToolConfirmationInlineScope(
                child: Scaffold(
                  body: SingleChildScrollView(
                    child: ValueListenableBuilder<ToolCallRecord>(
                      valueListenable: recordNotifier,
                      builder: (_, record, _) => ToolCard(record: record),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(
        find.byKey(const ValueKey('tool-inline-allow-confirm-call-1')),
        findsOneWidget,
      );

      // 点击「允许一次」，同时记录切到 executing（触发 QiaoyueCollapsible 收起动画）。
      await tester.tap(
        find.byKey(const ValueKey('tool-inline-allow-confirm-call-1')),
      );
      expect(await decisionFuture, ToolDecision.approved);
      recordNotifier.value = recordNotifier.value.copyWith(
        status: ToolCallStatus.executing,
      );

      // 逐帧推进完整 280ms+ 收起动画，断言任意一帧都没有空断言异常或 ErrorWidget。
      for (var i = 0; i < 16; i++) {
        await tester.pump(const Duration(milliseconds: 30));
        expect(tester.takeException(), isNull);
        expect(find.byType(ErrorWidget), findsNothing);
      }

      // 收起落地后，原确认按钮不再可见。
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(ErrorWidget), findsNothing);
      expect(
        find.byKey(const ValueKey('tool-inline-allow-confirm-call-1')),
        findsNothing,
      );

      await exec.endRun('run-confirm');
    });
  });

  group('消息列表 Question 卡片四态与主题/窄屏验收', () {
    for (final brightness in Brightness.values) {
      final themeName = brightness == Brightness.light ? '素绢浅色' : '墨纸深色';
      testWidgets('$themeName 320dp 窄屏：活跃作答（单选互斥自填、多选组合与提交）无溢出', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(320, 860);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final navKey = GlobalKey<NavigatorState>();
        final container = ProviderContainer();
        addTearDown(container.dispose);

        final record = makeQuestionRecord();
        final questions = normalizeAskQuestions(record.arguments);
        final exec = container.read(executionControllerProvider.notifier);
        exec.beginRun(record.runId, stop: () {});
        final answerFuture = exec.askQuestion(
          AskQuestionRequest(
            runId: record.runId,
            toolCallId: record.id,
            questions: questions,
          ),
          RunCancellation(),
        );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              navigatorKey: navKey,
              theme: brightness == Brightness.light
                  ? AppTheme.light()
                  : AppTheme.dark(),
              home: ToolConfirmationHost(
                navigatorKey: navKey,
                child: ToolConfirmationInlineScope(
                  child: Scaffold(
                    body: SingleChildScrollView(
                      padding: const EdgeInsets.all(12),
                      child: ToolCallCard(
                        toolCallId: record.id,
                        initialRecord: record,
                        showThreadRail: true,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // 标题行展示「等你回答」胶囊，且丝线节点与审批卡片一致使用 toolConfirming。
        expect(find.text('等你回答'), findsOneWidget);
        final row = tester.widget<QiaoyueThreadRow>(
          find.byType(QiaoyueThreadRow),
        );
        expect(row.knot, QiaoyueKnotKind.toolConfirming);
        expect(row.bottomLine, QiaoyueLineTone.none);

        // 未完成全部题目时「提交回答」禁用。
        final submitFinder = find.byKey(
          ValueKey('ask-question-submit-${record.id}'),
        );
        expect(tester.widget<FilledButton>(submitFinder).onPressed, isNull);

        // 第 1 题先展开自定义输入并输入内容，再点预设选项验证互斥收起。
        await tester.tap(
          find.byKey(ValueKey('ask-question-custom-toggle-${record.id}-0')),
        );
        await tester.pump(const Duration(milliseconds: 280));
        await tester.enterText(
          find.byKey(ValueKey('ask-question-input-${record.id}-0')),
          '自定义测试',
        );
        await tester.pump();
        await tester.tap(
          find.byKey(ValueKey('ask-question-option-${record.id}-0-0')),
        );
        await tester.pump(const Duration(milliseconds: 300));

        // 第 2 题多选勾选第一项并附加自定义文本。
        await tester.tap(
          find.byKey(ValueKey('ask-question-option-${record.id}-1-0')),
        );
        await tester.tap(
          find.byKey(ValueKey('ask-question-custom-toggle-${record.id}-1')),
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.enterText(
          find.byKey(ValueKey('ask-question-input-${record.id}-1')),
          '支持复制',
        );
        await tester.pump();

        expect(tester.widget<FilledButton>(submitFinder).onPressed, isNotNull);
        await tester.ensureVisible(submitFinder);
        await tester.tap(submitFinder);
        await tester.pump();

        final response = await answerFuture;
        expect(response.isAnswered, isTrue);
        expect(response.answers, hasLength(2));
        expect(response.answers[0].selected, ['内联卡片']);
        expect(response.answers[0].custom, isNull);
        expect(response.answers[1].selected, ['草稿保存']);
        expect(response.answers[1].custom, '支持复制');
        expect(tester.takeException(), isNull);

        await exec.endRun(record.runId);
      });
    }

    testWidgets('收起单行、展开已完成回看、待确认预览与失败态均无原始 JSON 键', (tester) async {
      final resultJson = const AskQuestionResponse.answered([
        AskQuestionAnswer(
          id: 'mode',
          question: '希望采用哪种布局？',
          selected: ['内联卡片'],
        ),
        AskQuestionAnswer(id: 'extras', question: '需要附带哪些能力？', skipped: true),
      ]).toResultJson();
      final doneRecord = makeQuestionRecord(
        id: 'ask-done',
        status: ToolCallStatus.succeeded,
        result: resultJson,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SingleChildScrollView(child: ToolCard(record: doneRecord)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 收起单行：标题 + 首题摘要 + 右侧精简计数。
      expect(find.text('询问 2 个问题'), findsOneWidget);
      expect(find.textContaining('希望采用哪种布局？'), findsOneWidget);
      expect(find.text('已答 1 / 2 题'), findsOneWidget);

      // 展开回看：展示结构化问答与「已跳过」胶囊，无原始 JSON 包装键。
      await tester.tap(find.byKey(const ValueKey('tool-toggle-ask-done')));
      await tester.pumpAndSettle();
      expect(find.text('内联卡片'), findsOneWidget);
      expect(find.text('已跳过'), findsOneWidget);
      expect(find.textContaining('"selected"'), findsNothing);
      expect(find.textContaining('"multiSelect"'), findsNothing);
      expect(find.textContaining('"status"'), findsNothing);

      // 失败态：巧月错误条展示原因，不倾倒 JSON。
      final failedRecord = makeQuestionRecord(
        id: 'ask-fail',
        status: ToolCallStatus.failed,
        result: '等待用户回答期间运行中断，未收到回答。',
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: SingleChildScrollView(child: ToolCard(record: failedRecord)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('tool-toggle-ask-fail')));
      await tester.pumpAndSettle();
      expect(find.text('等待用户回答期间运行中断，未收到回答。'), findsOneWidget);
      expect(find.textContaining('"questions"'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('待确认态在确认底板复用结构化问题预览，不落入 JSON 兜底', (tester) async {
      final record = makeQuestionRecord(
        id: 'ask-confirm',
        status: ToolCallStatus.awaitingConfirmation,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () {
                  unawaited(
                    showToolConfirmationSheet(
                      context,
                      ToolConfirmationRequest(
                        record: record,
                        summary: '向用户提问',
                        policy: ToolPolicy.ask,
                      ),
                    ),
                  );
                },
                child: const Text('打开底板'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开底板'));
      await tester.pumpAndSettle();

      expect(find.text('将向你提问'), findsOneWidget);
      expect(find.textContaining('希望采用哪种布局？'), findsOneWidget);
      expect(find.text('内联卡片'), findsOneWidget);
      expect(find.textContaining('"questions"'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('卡片滚出视口时顶部横幅提示「查看待回答问题」，点开底板可直接作答', (tester) async {
      final navKey = GlobalKey<NavigatorState>();
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final exec = container.read(executionControllerProvider.notifier);
      exec.beginRun('run-banner', stop: () {});
      final answerFuture = exec.askQuestion(
        const AskQuestionRequest(
          runId: 'run-banner',
          toolCallId: 'ask-banner',
          questions: [
            AskQuestionItem(
              id: 'q1',
              question: '确认继续吗？',
              options: [AskQuestionOption(label: '继续')],
            ),
          ],
        ),
        RunCancellation(),
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            navigatorKey: navKey,
            theme: AppTheme.light(),
            home: ToolConfirmationHost(
              navigatorKey: navKey,
              child: const ToolConfirmationInlineScope(
                child: Scaffold(body: ChatRunBanner()),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final bannerButton = find.byKey(const ValueKey('reopen-ask-question'));
      expect(bannerButton, findsOneWidget);

      await tester.tap(bannerButton);
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('ask-question-option-ask-banner-0-0')),
      );
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('ask-question-submit-ask-banner')),
      );
      await tester.pumpAndSettle();

      final response = await answerFuture;
      expect(response.isAnswered, isTrue);
      expect(response.answers.single.selected, ['继续']);
      expect(tester.takeException(), isNull);

      await exec.endRun('run-banner');
    });

    testWidgets('草稿随 PageStorage 保留，滚出视口重挂后选项与输入不丢失', (tester) async {
      final bucket = PageStorageBucket();
      final record = makeQuestionRecord(id: 'ask-draft');
      final request = AskQuestionRequest(
        runId: record.runId,
        toolCallId: record.id,
        questions: normalizeAskQuestions(record.arguments),
      );
      final visible = ValueNotifier<bool>(true);
      addTearDown(visible.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: PageStorage(
            bucket: bucket,
            child: Scaffold(
              body: ValueListenableBuilder<bool>(
                valueListenable: visible,
                builder: (_, show, _) => show
                    ? SingleChildScrollView(
                        child: ToolQuestionPanel(
                          record: record,
                          activeRequest: request,
                          reportVisibility: false,
                          onSubmit: (_) => true,
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      );

      await tester.tap(
        find.byKey(const ValueKey('ask-question-option-ask-draft-0-1')),
      );
      await tester.tap(
        find.byKey(const ValueKey('ask-question-custom-toggle-ask-draft-1')),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('ask-question-input-ask-draft-1')),
        '保留草稿',
      );
      await tester.pump();

      // 模拟滚出列表卸载再重新挂载。
      visible.value = false;
      await tester.pump();
      visible.value = true;
      await tester.pumpAndSettle();

      expect(find.text('保留草稿'), findsOneWidget);
      final submitButton = tester.widget<FilledButton>(
        find.byKey(const ValueKey('ask-question-submit-ask-draft')),
      );
      expect(submitButton.onPressed, isNotNull);
    });

    testWidgets('真实聊天页消息列表直接内联渲染 Question 卡片，不弹底板，作答后续跑完成回复', (tester) async {
      tester.view.physicalSize = const Size(400, 860);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final harness = await ToolLoopHarness.create(
        models: const [
          ProfileModel(id: 'model-a', enabled: true, supportsTools: true),
        ],
      );
      final router = GoRouter(
        routes: [GoRoute(path: '/', builder: (_, _) => const ChatPage())],
      );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: harness.container,
          child: MaterialApp.router(
            theme: AppTheme.light(),
            routerConfig: router,
            builder: (context, child) => ToolConfirmationHost(
              navigatorKey: router.routerDelegate.navigatorKey,
              child: child!,
            ),
          ),
        ),
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        router.dispose();
        harness.container.dispose();
        await closeDatabaseInWidgetTest(tester, harness.database);
      });
      for (var i = 0; i < 8; i++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump(const Duration(milliseconds: 50));
      }

      harness.provider.turns.addAll([
        toolTurn(
          callId: 'chat-ask-1',
          toolName: 'ask_question',
          arguments: jsonEncode({
            'questions': [
              {
                'id': 'format',
                'header': '格式',
                'question': '偏好哪种导出格式？',
                'options': [
                  {'label': 'Markdown', 'description': '便于二次编辑'},
                  {'label': 'PDF', 'description': '便于打印归档'},
                ],
              },
            ],
          }),
        ),
        textTurn('已收到，将导出为 Markdown。'),
      ]);

      await tester.enterText(
        find.byKey(const ValueKey('chat-message-input')),
        '帮我导出笔记',
      );
      await tester.pump();
      await tester.tap(find.byTooltip('发送'));
      await tester.pump();

      await pumpUntil(
        tester,
        () =>
            harness.container
                .read(executionControllerProvider)
                .activeQuestion !=
            null,
        reason: '未进入等待用户回答状态',
      );
      await pumpUntil(
        tester,
        () => find.text('等你回答').evaluate().isNotEmpty,
        reason: '消息列表未渲染问题卡片',
      );
      // 等待空状态切入消息列表与卡片展开过渡动画落地（有界推进，避免循环呼吸动画卡住 pumpAndSettle）。
      for (var i = 0; i < 12; i++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump(const Duration(milliseconds: 50));
      }

      // 消息列表直接渲染问题卡片与「等你回答」胶囊，不弹出底板。
      expect(find.byType(ToolQuestionSheet), findsNothing);
      expect(find.text('等你回答'), findsOneWidget);
      expect(find.text('偏好哪种导出格式？'), findsWidgets);

      final pending = harness.container
          .read(executionControllerProvider)
          .activeQuestion!;
      final optionFinder = find.byKey(
        ValueKey('ask-question-option-${pending.toolCallId}-0-0'),
      );
      await tester.ensureVisible(optionFinder);
      await tester.tap(optionFinder);
      await tester.pump();
      final submitFinder = find.byKey(
        ValueKey('ask-question-submit-${pending.toolCallId}'),
      );
      await tester.ensureVisible(submitFinder);
      await tester.tap(submitFinder);
      await tester.pump();

      await pumpUntil(
        tester,
        () => !harness.state().isGenerating,
        reason: '提交回答后运行未收尾',
      );
      for (var i = 0; i < 16; i++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump(const Duration(milliseconds: 40));
        expect(tester.takeException(), isNull);
        expect(find.byType(ErrorWidget), findsNothing);
      }

      expect(find.textContaining('已收到，将导出为 Markdown。'), findsOneWidget);
    });

    test('流式参数扫描器提取 ask_question 首题题干作为流式摘要目标', () {
      final scanner = StreamingToolArgumentScanner()
        ..addFragment('{"questions":[{"id":"q1","question":"选择哪种')
        ..addFragment('主题风格？","options":[]}]}');
      final preview = scanner.snapshot(
        toolName: AskQuestionTool.toolName,
        isMcp: false,
      );
      expect(preview.target, '选择哪种主题风格？');
    });
  });
}
