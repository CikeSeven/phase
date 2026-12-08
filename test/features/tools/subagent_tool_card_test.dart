import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/features/chat/streaming_tool_argument_scanner.dart';
import 'package:phase/features/chat/tool_confirmation_host.dart';
import 'package:phase/features/chat/tool_confirmation_sheet.dart';
import 'package:phase/features/chat/turn_choreography.dart';
import 'package:phase/features/execution/channel_driver.dart';
import 'package:phase/features/execution/execution_controller.dart';
import 'package:phase/features/subagent/subagent_definition.dart';
import 'package:phase/features/subagent/subagent_live_tracker.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/tools/tool_card.dart';
import 'package:phase/features/tools/tool_executor.dart';
import 'package:phase/features/tools/tool_presentation.dart';

import '../../support/fake_channel_driver.dart';

void main() {
  ToolCallRecord makeDelegateRecord({
    String id = 'sub-call-1',
    required Map<String, dynamic> arguments,
    ToolCallStatus status = ToolCallStatus.succeeded,
    String? result,
    String? errorCode,
    List<String> artifacts = const [],
  }) => ToolCallRecord(
    id: id,
    runId: 'run-parent',
    assistantMessageId: 'msg-1',
    toolName: 'delegate_task',
    arguments: arguments,
    channel: ExecutionChannel.app,
    defaultPolicy: ToolPolicy.allow,
    status: status,
    result: result,
    errorCode: errorCode,
    artifacts: artifacts,
    createdAt: DateTime(2026, 12, 8, 12, 0),
  );

  Widget buildHarness({
    required Widget child,
    bool dark = false,
    double width = 320,
    ProviderContainer? container,
  }) {
    final app = MaterialApp(
      theme: dark ? AppTheme.dark() : AppTheme.light(),
      builder: (context, inner) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: true),
        child: inner!,
      ),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topCenter,
          child: SizedBox(
            width: width,
            child: ListView(
              padding: const EdgeInsets.all(12),
              children: [child],
            ),
          ),
        ),
      ),
    );
    if (container == null) return app;
    return UncontrolledProviderScope(container: container, child: app);
  }

  void expectNoProtocolLeak(WidgetTester tester) {
    for (final forbidden in const [
      'childRunId',
      'failedToolCount',
      'summaryArtifactId',
      'modelProfileId',
      'secret_token_999',
      'sk-1234567890abcdef',
    ]) {
      expect(find.textContaining(forbidden), findsNothing);
    }
    expect(tester.takeException(), isNull);
  }

  for (final dark in [false, true]) {
    final themeLabel = dark ? '深色（墨纸）' : '浅色（素绢）';

    group('delegate_task 工具卡片四态验收（$themeLabel · 320dp）', () {
      testWidgets('已完成态：收起单行、展开结构化步骤与脱敏总结，且无内部字段泄漏', (tester) async {
        final record = makeDelegateRecord(
          arguments: const {
            'description': '排查登录鉴权链路',
            'profile': 'explore',
            'task': '检查 https://u:pass@example.com/auth?token=secret_token_999 相关实现',
          },
          result: jsonEncode({
            'status': 'completed',
            'profile': 'explore',
            'description': '排查登录鉴权链路',
            'childRunId': 'child-run-99',
            'model': {
              'profileId': 'p-fast',
              'profileName': '轻量服务商',
              'modelId': 'fast-mini',
            },
            'turns': 3,
            'maxTurns': 12,
            'toolCount': 2,
            'failedToolCount': 0,
            'durationMs': 4200,
            'summary': '已完成认证模块检查。接口 https://example.com/auth?token=secret_token_999 与密钥 sk-1234567890abcdef 已核查完毕。',
            'summaryArtifactId': 'att-full-report',
            'usage': {
              'inputTokens': 1200,
              'outputTokens': 400,
              'totalTokens': 1600,
              'requestCount': 3,
            },
            'steps': [
              {
                'callId': 's1',
                'toolName': 'read_file',
                'label': '读取文件',
                'detail': 'lib/features/auth/login.dart',
                'status': 'succeeded',
              },
              {
                'callId': 's2',
                'toolName': 'grep',
                'label': '搜索文件内容',
                'detail': 'refreshToken',
                'status': 'succeeded',
              },
            ],
          }),
        );

        await tester.pumpWidget(
          buildHarness(
            dark: dark,
            child: ToolCard(record: record),
          ),
        );
        await tester.pump();

        // 1. 收起单行状态
        expect(find.text('排查登录鉴权链路'), findsOneWidget);
        expect(find.text('3 轮 · 2 步'), findsOneWidget);

        // 2. 展开结构化详情面板
        await tester.tap(find.byKey(ValueKey('tool-toggle-${record.id}')));
        await tester.pumpAndSettle();

        expect(find.text('只读调研'), findsOneWidget);
        expect(find.text('轻量服务商 · fast-mini'), findsOneWidget);
        expect(find.text('读取文件'), findsOneWidget);
        expect(find.text('lib/features/auth/login.dart'), findsOneWidget);
        expect(find.text('完整报告已保存为附件'), findsOneWidget);
        expect(find.textContaining('https://example.com/auth'), findsOneWidget);
        expect(find.textContaining('***'), findsOneWidget);
        expectNoProtocolLeak(tester);
      });

      testWidgets('待确认态：按入参渲染结构化预览（档案、轮次与脱敏目标），不出现原始 JSON', (tester) async {
        final record = makeDelegateRecord(
          id: 'sub-ask-1',
          status: ToolCallStatus.awaitingConfirmation,
          arguments: const {
            'description': '整理依赖升级清单',
            'profile': 'research',
            'maxTurns': 8,
            'task': '查阅文档 https://docs.example.com/release?api_key=secret_token_999',
            'context': '重点关注破坏性变更与迁移步骤',
          },
        );

        await tester.pumpWidget(
          buildHarness(
            dark: dark,
            child: ToolCard(record: record),
          ),
        );
        await tester.pump();

        expect(
          find.byKey(const ValueKey('subagent-preview-sub-ask-1')),
          findsOneWidget,
        );
        expect(find.text('联网调研'), findsOneWidget);
        expect(find.text('上限 8 轮'), findsOneWidget);
        expect(find.text('任务目标'), findsOneWidget);
        expect(find.text('补充背景'), findsOneWidget);
        expect(
          find.textContaining('https://docs.example.com/release'),
          findsOneWidget,
        );
        expect(find.textContaining('"profile"'), findsNothing);
        expectNoProtocolLeak(tester);
      });

      testWidgets('运行中实时轨迹与嵌入子工具行内确认条：可就地批准子工具调用', (tester) async {
        final container = ProviderContainer(
          overrides: [
            channelDriverProvider.overrideWithValue(FakeChannelDriver()),
          ],
        );
        addTearDown(container.dispose);

        final navKey = GlobalKey<NavigatorState>();
        final tracker = container.read(subAgentLiveTrackerProvider.notifier);
        final exec = container.read(executionControllerProvider.notifier);

        final delegateRecord = makeDelegateRecord(
          id: 'sub-live-1',
          status: ToolCallStatus.executing,
          arguments: const {
            'description': '修改测试配置',
            'profile': 'worker',
            'task': '更新构建脚本',
          },
        );

        tracker.start(
          parentToolCallId: 'sub-live-1',
          parentRunId: 'run-parent',
          childRunId: 'run-child-live',
          profile: SubAgentProfile.worker,
          description: '修改测试配置',
          modelLabel: 'fast-mini',
          profileName: '轻量服务商',
          maxTurns: 0,
        );
        tracker.updateStage(
          'sub-live-1',
          turn: 2,
          stage: '执行：执行命令',
          immediate: true,
        );
        tracker.upsertStep(
          'sub-live-1',
          const SubAgentLiveStep(
            callId: 'step-1',
            toolName: 'read_file',
            label: '读取文件',
            detail: 'pubspec.yaml',
            status: ToolCallStatus.succeeded,
          ),
        );

        exec.beginRun(
          'run-child-live',
          parentRunId: 'run-parent',
          stop: () {},
          taskTitle: '修改测试配置',
        );
        final childCmdRecord = ToolCallRecord(
          id: 'child-cmd-1',
          runId: 'run-child-live',
          assistantMessageId: 'subagent/run-child-live/turn/2',
          toolName: 'shell',
          arguments: const {'command': 'dart test', 'description': '运行测试'},
          channel: ExecutionChannel.app,
          defaultPolicy: ToolPolicy.ask,
          status: ToolCallStatus.awaitingConfirmation,
          createdAt: DateTime(2026, 12, 8, 12, 1),
        );
        final decisionFuture = exec.confirm(
          ToolConfirmationRequest(
            record: childCmdRecord,
            policy: ToolPolicy.ask,
            summary: '执行命令：dart test',
          ),
          RunCancellation(),
        );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: ToolConfirmationHost(
              navigatorKey: navKey,
              child: MaterialApp(
                navigatorKey: navKey,
                theme: dark ? AppTheme.dark() : AppTheme.light(),
                home: ToolConfirmationInlineScope(
                  child: Scaffold(
                    body: SizedBox(
                      width: 320,
                      child: ListView(
                        padding: const EdgeInsets.all(12),
                        children: [ToolCard(record: delegateRecord)],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(
          find.byKey(const ValueKey('subagent-live-sub-live-1')),
          findsOneWidget,
        );
        expect(find.text('通用执行'), findsOneWidget);
        expect(find.text('第 2 轮'), findsOneWidget);
        expect(find.text('子任务待确认 · 执行命令'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('subagent-confirm-allow-child-cmd-1')),
        );
        await tester.pump();
        expect(await decisionFuture, ToolDecision.approved);
        expectNoProtocolLeak(tester);
      });

      testWidgets('失败诊断态：展示结构化错误横幅并保留已执行步骤，不倾倒原始 JSON', (tester) async {
        final record = makeDelegateRecord(
          id: 'sub-fail-1',
          status: ToolCallStatus.failed,
          errorCode: 'subagent_failed',
          arguments: const {
            'description': '诊断构建问题',
            'profile': 'worker',
            'task': '排查编译错误',
          },
          result: jsonEncode({
            'status': 'failed',
            'profile': 'worker',
            'description': '诊断构建问题',
            'childRunId': 'child-fail-1',
            'model': {
              'profileId': 'p1',
              'profileName': '主服务商',
              'modelId': 'gpt-4.1',
            },
            'turns': 1,
            'maxTurns': 12,
            'toolCount': 1,
            'failedToolCount': 1,
            'durationMs': 1800,
            'error': '子代理指定模型不可用，请在设置中重新选择。',
            'summary': '子代理指定模型不可用，请在设置中重新选择。',
            'steps': [
              {
                'callId': 'f1',
                'toolName': 'shell',
                'label': '执行命令',
                'detail': 'flutter test',
                'status': 'failed',
              },
            ],
          }),
        );

        await tester.pumpWidget(
          buildHarness(
            dark: dark,
            child: ToolCard(record: record),
          ),
        );
        await tester.pump();

        expect(find.text('已失败'), findsOneWidget);
        await tester.tap(find.byKey(ValueKey('tool-toggle-${record.id}')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('subagent-error-sub-fail-1')),
          findsOneWidget,
        );
        expect(find.text('子代理指定模型不可用，请在设置中重新选择。'), findsOneWidget);
        expect(find.text('执行命令'), findsOneWidget);
        expectNoProtocolLeak(tester);
      });

      testWidgets('确认底板标注子任务归属，并复用 delegate_task 结构化预览', (tester) async {
        final childRecord = ToolCallRecord(
          id: 'sheet-child-1',
          runId: 'child-r1',
          assistantMessageId: 'subagent/child-r1/turn/1',
          toolName: 'shell',
          arguments: const {'command': 'git status'},
          channel: ExecutionChannel.app,
          defaultPolicy: ToolPolicy.ask,
          status: ToolCallStatus.awaitingConfirmation,
          createdAt: DateTime(2026, 12, 8, 12),
        );
        await tester.pumpWidget(
          buildHarness(
            dark: dark,
            width: 390,
            child: ToolConfirmationSheet(
              request: ToolConfirmationRequest(
                record: childRecord,
                policy: ToolPolicy.ask,
                summary: '执行命令',
              ),
              isChildRun: true,
              childTaskTitle: '扫描代码库',
            ),
          ),
        );
        await tester.pump();

        expect(
          find.byKey(const ValueKey('tool-confirmation-child-badge')),
          findsOneWidget,
        );
        expect(find.text('子任务请求确认 · 扫描代码库'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    });
  }

  group('流式参数扫描、编排映射与纯文本解包', () {
    test('StreamingToolArgumentScanner 将英文档案映射为中文短标牌，不闪烁 raw enum', () {
      final scanner = StreamingToolArgumentScanner();
      scanner.addFragment('{"profile":"explore","description":"扫描路由"}');
      final snap = scanner.snapshot(toolName: 'delegate_task', isMcp: false);
      expect(snap.description, '扫描路由');
      expect(snap.target, '只读');
    });

    test('stitchKindForTool 映射为 act，presentToolOutput 输出可读中文而非 JSON', () {
      expect(stitchKindForTool('delegate_task'), StitchKind.act);

      final record = makeDelegateRecord(
        arguments: const {
          'description': '核查路由',
          'profile': 'explore',
          'task': '读路由',
        },
        result: jsonEncode({
          'status': 'completed',
          'profile': 'explore',
          'description': '核查路由',
          'childRunId': 'c1',
          'model': {'profileId': 'p1', 'profileName': '服务商', 'modelId': 'm1'},
          'turns': 2,
          'maxTurns': 12,
          'toolCount': 1,
          'failedToolCount': 0,
          'durationMs': 1500,
          'summary': '已核查路由配置完毕。',
          'steps': [
            {
              'callId': 's1',
              'toolName': 'read_file',
              'label': '读取文件',
              'detail': 'app_router.dart',
              'status': 'succeeded',
            },
          ],
        }),
      );
      final output = ToolPresentation.outputText(record);
      expect(output, contains('只读调研'));
      expect(output, contains('已核查路由配置完毕。'));
      expect(output, contains('读取文件'));
      expect(output, isNot(contains('childRunId')));
      expect(output, isNot(contains('"status"')));
    });
  });

  group('滚动窗口完整呈现与外层消息列表滚动穿透', () {
    Widget buildScrollableFeed({
      required ScrollController controller,
      required Widget card,
      ProviderContainer? container,
      GlobalKey<NavigatorState>? navKey,
      bool wrapConfirmationHost = false,
    }) {
      Widget body = SizedBox(
        width: 360,
        child: ListView(
          controller: controller,
          padding: const EdgeInsets.all(12),
          children: [
            const SizedBox(
              height: 500,
              child: ColoredBox(color: Colors.transparent),
            ),
            card,
            const SizedBox(
              height: 500,
              child: ColoredBox(color: Colors.transparent),
            ),
          ],
        ),
      );
      if (wrapConfirmationHost) {
        body = ToolConfirmationInlineScope(child: Scaffold(body: body));
      } else {
        body = Scaffold(body: body);
      }
      Widget app = MaterialApp(
        navigatorKey: navKey,
        theme: AppTheme.light(),
        builder: (context, inner) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: inner!,
        ),
        home: body,
      );
      if (wrapConfirmationHost && navKey != null) {
        app = ToolConfirmationHost(navigatorKey: navKey, child: app);
      }
      if (container != null) {
        app = UncontrolledProviderScope(container: container, child: app);
      }
      return app;
    }

    testWidgets(
      '运行中 windowPreview 卡片不被 108dp 截断，完整展示最新步骤、尾流与子确认条，且拖动直接滚动外层消息列表',
      (tester) async {
        final container = ProviderContainer(
          overrides: [
            channelDriverProvider.overrideWithValue(FakeChannelDriver()),
          ],
        );
        addTearDown(container.dispose);

        final navKey = GlobalKey<NavigatorState>();
        final outerController = ScrollController(initialScrollOffset: 380);
        addTearDown(outerController.dispose);

        final tracker = container.read(subAgentLiveTrackerProvider.notifier);
        final exec = container.read(executionControllerProvider.notifier);

        final delegateRecord = makeDelegateRecord(
          id: 'sub-live-window',
          status: ToolCallStatus.executing,
          arguments: const {
            'description': '深度排查构建问题',
            'profile': 'worker',
            'task': '排查全部失败原因并定位',
          },
        );

        tracker.start(
          parentToolCallId: 'sub-live-window',
          parentRunId: 'run-parent',
          childRunId: 'run-child-window',
          profile: SubAgentProfile.worker,
          description: '深度排查构建问题',
          modelLabel: 'fast-mini',
          profileName: '轻量服务商',
          maxTurns: 0,
        );
        tracker.updateStage(
          'sub-live-window',
          turn: 4,
          stage: '执行：运行测试',
          liveTextTail: '正在核对最新构建日志与子模块依赖冲突，准备验证修复方案。',
          immediate: true,
        );
        for (var i = 1; i <= 8; i++) {
          tracker.upsertStep(
            'sub-live-window',
            SubAgentLiveStep(
              callId: 'step-$i',
              toolName: 'read_file',
              label: '读取文件',
              detail: 'lib/module_$i.dart',
              status: i == 8
                  ? ToolCallStatus.executing
                  : ToolCallStatus.succeeded,
            ),
          );
        }

        exec.beginRun(
          'run-child-window',
          parentRunId: 'run-parent',
          stop: () {},
          taskTitle: '深度排查构建问题',
        );
        final childCmd = ToolCallRecord(
          id: 'child-confirm-window',
          runId: 'run-child-window',
          assistantMessageId: 'subagent/run-child-window/turn/4',
          toolName: 'shell',
          arguments: const {'command': 'flutter test', 'description': '执行回归测试'},
          channel: ExecutionChannel.app,
          defaultPolicy: ToolPolicy.ask,
          status: ToolCallStatus.awaitingConfirmation,
          createdAt: DateTime(2026, 12, 8, 12, 5),
        );
        final decisionFuture = exec.confirm(
          ToolConfirmationRequest(
            record: childCmd,
            policy: ToolPolicy.ask,
            summary: '执行命令：flutter test',
          ),
          RunCancellation(),
        );

        await tester.pumpWidget(
          buildScrollableFeed(
            controller: outerController,
            container: container,
            navKey: navKey,
            wrapConfirmationHost: true,
            card: ToolCard(
              record: delegateRecord,
              displayMode: ToolCardDisplayMode.windowPreview,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final panelFinder = find.byKey(
          const ValueKey('subagent-live-sub-live-window'),
        );
        expect(panelFinder, findsOneWidget);
        // 不被外层 108dp 裁切，完整呈现顶栏 + 省略提示 + 最近 4 步 + 尾流 + 确认条。
        final panelRect = tester.getRect(panelFinder);
        expect(panelRect.height, greaterThan(180));
        expect(find.text('已省略较早 4 步'), findsOneWidget);
        expect(find.text('lib/module_8.dart'), findsOneWidget);
        expect(find.text('lib/module_1.dart'), findsNothing);
        expect(find.textContaining('正在核对最新构建日志'), findsOneWidget);

        final allowBtn = find.byKey(
          const ValueKey('subagent-confirm-allow-child-confirm-window'),
        );
        expect(allowBtn, findsOneWidget);
        expect(
          tester.getRect(allowBtn).bottom,
          lessThanOrEqualTo(panelRect.bottom),
        );

        // 1. 手指落在子代理卡片上上下滑动，直接驱动外层消息列表，不卡死。
        final offsetBefore = outerController.offset;
        await tester.drag(panelFinder, const Offset(0, 140));
        await tester.pumpAndSettle();
        expect(outerController.offset, lessThan(offsetBefore - 80));

        await tester.drag(panelFinder, const Offset(0, -140));
        await tester.pumpAndSettle();
        expect(outerController.offset, greaterThan(offsetBefore - 20));

        // 2. 底部子工具确认按钮依然完全可点击生效。
        await tester.tap(allowBtn);
        await tester.pump();
        expect(await decisionFuture, ToolDecision.approved);

        // 3. 点击「查看全部」展开全量 8 步，仍可查看早期步骤并向顶部越界透传给外层列表。
        await tester.tap(
          find.byKey(
            const ValueKey('subagent-live-steps-toggle-sub-live-window'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('全部 8 步'), findsOneWidget);
        expect(find.text('lib/module_1.dart'), findsOneWidget);

        final stepsScroll = find.byKey(
          const ValueKey('subagent-live-steps-sub-live-window'),
        );
        expect(stepsScroll, findsOneWidget);
        final beforeOverscroll = outerController.offset;
        // 连续向下大幅拖动（先滚回步骤顶部，再越界透传带动外层消息列表向上回滚）。
        await tester.drag(stepsScroll, const Offset(0, 420));
        await tester.pumpAndSettle();
        expect(outerController.offset, lessThan(beforeOverscroll - 40));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '已完成态在 windowPreview 下不截断底部统计区且不劫持滚动；在 windowPinned 展开态下长总结越界透传外层滚动',
      (tester) async {
        final outerController = ScrollController(initialScrollOffset: 380);
        addTearDown(outerController.dispose);

        final longSummary = List.generate(
          24,
          (i) => '第 ${i + 1} 条诊断结论：已核查并确认模块行为符合预期。',
        ).join('\n');
        final record = makeDelegateRecord(
          id: 'sub-done-scroll',
          arguments: const {
            'description': '生成完整巡检报告',
            'profile': 'explore',
            'task': '巡检关键路径',
          },
          result: jsonEncode({
            'status': 'completed',
            'profile': 'explore',
            'description': '生成完整巡检报告',
            'childRunId': 'child-scroll-1',
            'model': {
              'profileId': 'p1',
              'profileName': '轻量服务商',
              'modelId': 'fast-mini',
            },
            'turns': 5,
            'maxTurns': 0,
            'toolCount': 6,
            'failedToolCount': 0,
            'durationMs': 6300,
            'summary': longSummary,
            'summaryArtifactId': 'att-report-1',
            'usage': {
              'inputTokens': 2400,
              'outputTokens': 1100,
              'totalTokens': 3500,
              'requestCount': 5,
            },
            'steps': [
              for (var i = 1; i <= 6; i++)
                {
                  'callId': 'done-$i',
                  'toolName': 'read_file',
                  'label': '读取文件',
                  'detail': 'lib/file_$i.dart',
                  'status': 'succeeded',
                },
            ],
          }),
        );

        // 1. 滚动窗口预览态（windowPreview）：底部附件/token 行完整呈现，且从卡片滑动直接滚动外层。
        await tester.pumpWidget(
          buildScrollableFeed(
            controller: outerController,
            card: ToolCard(
              record: record,
              displayMode: ToolCardDisplayMode.windowPreview,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final resultPanel = find.byKey(
          const ValueKey('subagent-result-sub-done-scroll'),
        );
        expect(resultPanel, findsOneWidget);
        expect(tester.getRect(resultPanel).height, greaterThan(140));
        expect(find.text('完整报告已保存为附件'), findsOneWidget);
        expect(find.text('请求 5 次 · 3.5k tokens'), findsOneWidget);
        expect(find.text('lib/file_6.dart'), findsOneWidget);

        final previewStart = outerController.offset;
        await tester.drag(resultPanel, const Offset(0, 140));
        await tester.pumpAndSettle();
        expect(outerController.offset, lessThan(previewStart - 80));

        // 2. 切换为钉住展开态（windowPinned）：长总结内部可滚，顶部下拉与底部上拉越界均透传外层列表。
        outerController.jumpTo(420);
        await tester.pumpWidget(
          buildScrollableFeed(
            controller: outerController,
            card: ToolCard(
              record: record,
              displayMode: ToolCardDisplayMode.windowPinned,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final summaryScroll = find.byKey(
          const ValueKey('subagent-summary-scroll-sub-done-scroll'),
        );
        expect(summaryScroll, findsOneWidget);
        expect(find.text('lib/file_1.dart'), findsOneWidget);

        // 内层处于顶部（pixels == 0）时手指往下拉，立即透传给外层向上翻看历史消息。
        final pinnedStart = outerController.offset;
        await tester.drag(summaryScroll, const Offset(0, 150));
        await tester.pumpAndSettle();
        expect(outerController.offset, lessThan(pinnedStart - 60));

        // 重新将卡片置于视口中央，连续向上滑动滚完内层总结并越界，立即透传给外层继续向下滚动。
        outerController.jumpTo(520);
        await tester.pumpAndSettle();
        final beforeDownward = outerController.offset;
        await tester.drag(summaryScroll, const Offset(0, -400));
        await tester.pumpAndSettle();
        await tester.drag(summaryScroll, const Offset(0, -400));
        await tester.pumpAndSettle();
        await tester.drag(summaryScroll, const Offset(0, -250));
        await tester.pumpAndSettle();
        expect(outerController.offset, greaterThan(beforeDownward + 60));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('待确认态在 windowPreview 下不被 108dp 截断且手指落在卡片上可正常滚动外层消息列表', (
      tester,
    ) async {
      final outerController = ScrollController(initialScrollOffset: 380);
      addTearDown(outerController.dispose);

      final record = makeDelegateRecord(
        id: 'sub-ask-window',
        status: ToolCallStatus.awaitingConfirmation,
        arguments: const {
          'description': '重构网络层重试逻辑',
          'profile': 'worker',
          'maxTurns': 30,
          'task': '检查全部客户端超时、取消与重试逻辑，列出需要调整的文件清单，并在核对后补充边界测试覆盖超时退避与取消透传。',
          'context': '优先兼容既有代理与加密请求头配置，不要改变外部公开接口。',
        },
      );

      await tester.pumpWidget(
        buildScrollableFeed(
          controller: outerController,
          card: ToolCard(
            record: record,
            displayMode: ToolCardDisplayMode.windowPreview,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final previewPanel = find.byKey(
        const ValueKey('subagent-preview-sub-ask-window'),
      );
      expect(previewPanel, findsOneWidget);
      expect(tester.getRect(previewPanel).height, greaterThan(130));
      expect(find.text('补充背景'), findsOneWidget);
      expect(find.textContaining('优先兼容既有代理'), findsOneWidget);

      final startOffset = outerController.offset;
      await tester.drag(previewPanel, const Offset(0, 140));
      await tester.pumpAndSettle();
      expect(outerController.offset, lessThan(startOffset - 80));
      expect(tester.takeException(), isNull);
    });

    testWidgets('兼容旧版缺省 requestCount 的历史回执，回退展示实际轮次且绝不出现请求 0 次', (
      tester,
    ) async {
      final legacyRecord = makeDelegateRecord(
        id: 'sub-legacy-usage',
        arguments: const {
          'description': '核对历史回执用量',
          'profile': 'explore',
          'task': '读取历史数据',
        },
        result: jsonEncode({
          'status': 'completed',
          'profile': 'explore',
          'description': '核对历史回执用量',
          'childRunId': 'child-legacy-1',
          'model': {
            'profileId': 'p1',
            'profileName': '轻量服务商',
            'modelId': 'fast-mini',
          },
          'turns': 4,
          'maxTurns': 0,
          'toolCount': 3,
          'failedToolCount': 0,
          'durationMs': 5100,
          'summary': '已完成历史回执核对。',
          'usage': {
            'promptTokens': 900,
            'outputTokens': 300,
            'totalTokens': 1200,
          },
          'steps': const [],
        }),
      );

      await tester.pumpWidget(
        buildHarness(
          child: ToolCard(
            record: legacyRecord,
            displayMode: ToolCardDisplayMode.windowPreview,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('请求 4 次 · 1.2k tokens'), findsOneWidget);
      expect(find.textContaining('请求 0 次'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
