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
          maxTurns: 12,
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
        expect(find.text('第 2/12 轮'), findsOneWidget);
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
}
