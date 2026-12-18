import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/features/execution/execution_api.g.dart';
import 'package:phase/features/execution/live_island_mapper.dart';
import 'package:phase/features/execution/task_activity.dart';
import 'package:phase/features/tools/tool_executor.dart';

void main() {
  group('LiveIslandMapper', () {
    test('思考态只使用小节标题，不暴露推理原文', () {
      final activity = TaskActivity(
        phase: TaskPanelPhase.thinking,
        status: '正在思考',
        startedAtMs: 1000,
        steps: const [
          TaskStep(
            id: 'think/1',
            kind: TaskPanelStepKind.thinking,
            label: '思考中…',
            detail: '这是一段敏感推理原文',
          ),
        ],
      );

      final withHeading = LiveIslandMapper.buildActiveSnapshot(
        runId: 'run-1',
        conversationId: 'conv-1',
        conversationTitle: '重构登录模块',
        activity: activity,
        isDeviceRun: false,
        thinkingHeading: '拆分登录页的状态归属',
      );
      expect(withHeading.phase, LiveIslandPhase.thinking);
      expect(withHeading.primaryText, '拆分登录页的状态归属');
      expect(withHeading.segments, [LiveIslandSegmentKind.think]);

      final withoutHeading = LiveIslandMapper.buildActiveSnapshot(
        runId: 'run-1',
        conversationId: 'conv-1',
        conversationTitle: '重构登录模块',
        activity: activity,
        isDeviceRun: false,
      );
      expect(withoutHeading.primaryText, '正在思考');
      expect(withoutHeading.primaryText, isNot(contains('推理原文')));
    });

    test('工具步骤按针脚语义分段并统计读写命令汇总，同时支持设备操作态', () {
      final activity = TaskActivity(
        phase: TaskPanelPhase.executingTool,
        status: '正在执行命令',
        stepCount: 4,
        startedAtMs: 1000,
        steps: const [
          TaskStep(
            id: 'think/1',
            kind: TaskPanelStepKind.thinking,
            label: '已思考',
            status: TaskPanelStepStatus.succeeded,
          ),
          TaskStep(
            id: 'tool/1',
            kind: TaskPanelStepKind.tool,
            label: '读取文件',
            toolName: 'read_file',
            detail: 'lib/app.dart',
            status: TaskPanelStepStatus.succeeded,
          ),
          TaskStep(
            id: 'tool/2',
            kind: TaskPanelStepKind.tool,
            label: '编辑文件',
            toolName: 'edit_file',
            detail: 'lib/app.dart',
            status: TaskPanelStepStatus.succeeded,
          ),
          TaskStep(
            id: 'tool/3',
            kind: TaskPanelStepKind.tool,
            label: '执行命令',
            toolName: 'shell',
            detail: 'flutter test test/auth',
            status: TaskPanelStepStatus.running,
          ),
        ],
      );

      final snapshot = LiveIslandMapper.buildActiveSnapshot(
        runId: 'run-2',
        conversationId: 'conv-2',
        conversationTitle: '重构登录模块',
        activity: activity,
        isDeviceRun: false,
      );
      expect(snapshot.phase, LiveIslandPhase.executingTool);
      expect(snapshot.stepCount, 4);
      expect(snapshot.primaryText, '执行命令 · flutter test test/auth');
      expect(snapshot.secondaryText, '读 1 个文件 · 改 1 个文件 · 1 条命令');
      expect(snapshot.segments, [
        LiveIslandSegmentKind.think,
        LiveIslandSegmentKind.read,
        LiveIslandSegmentKind.edit,
        LiveIslandSegmentKind.act,
      ]);

      final deviceActivity = activity.copyWith(
        steps: const [
          TaskStep(
            id: 'tool/dev',
            kind: TaskPanelStepKind.tool,
            label: '点击节点',
            toolName: 'click_node',
            detail: '点按「新建相册」',
          ),
        ],
      );
      final deviceSnapshot = LiveIslandMapper.buildActiveSnapshot(
        runId: 'run-dev',
        conversationId: 'conv-dev',
        conversationTitle: '整理旅行照片',
        activity: deviceActivity,
        isDeviceRun: true,
      );
      expect(deviceSnapshot.phase, LiveIslandPhase.operatingDevice);
    });

    test('待确认快照对命令中的凭据与密钥执行脱敏', () {
      final now = DateTime.now();
      final record = ToolCallRecord(
        id: 'tc-secret',
        runId: 'run-s',
        assistantMessageId: 'msg-1',
        toolName: 'shell',
        arguments: const {
          'command': 'curl -H "Authorization: Bearer abcdef1234567890" https://api.example.com?api_key=sk-1234567890abcdef',
        },
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.ask,
        status: ToolCallStatus.awaitingConfirmation,
        createdAt: now,
      );
      final request = ToolConfirmationRequest(
        record: record,
        summary: '执行命令',
        policy: ToolPolicy.ask,
        expiresAt: now.add(const Duration(seconds: 60)),
      );

      final snapshot = LiveIslandMapper.buildActiveSnapshot(
        runId: 'run-s',
        conversationId: 'conv-s',
        conversationTitle: '排障',
        activity: const TaskActivity(startedAtMs: 1000),
        isDeviceRun: false,
        confirmation: request,
      );
      expect(snapshot.phase, LiveIslandPhase.awaitingConfirmation);
      expect(snapshot.confirmation, isNotNull);
      expect(snapshot.primaryText, isNot(contains('abcdef1234567890')));
      expect(snapshot.primaryText, isNot(contains('sk-1234567890abcdef')));
      expect(snapshot.primaryText, contains('[已脱敏]'));
    });

    test('完成态快照计算用时与去 Markdown 摘要，snapshotEquals 过滤重复刷新', () {
      final activity = const TaskActivity(
        startedAtMs: 10_000,
        stepCount: 3,
        steps: [
          TaskStep(
            id: 'tool/1',
            kind: TaskPanelStepKind.tool,
            label: '编辑文件',
            toolName: 'edit_file',
            status: TaskPanelStepStatus.succeeded,
          ),
        ],
      );

      final a = LiveIslandMapper.buildCompletedSnapshot(
        runId: 'run-c',
        conversationId: 'conv-c',
        conversationTitle: '重构登录模块',
        activity: activity,
        summaryBody: '**已拆成三个组件**，6 个测试全部通过',
        nowMs: 144_000,
      );
      final b = LiveIslandMapper.buildCompletedSnapshot(
        runId: 'run-c',
        conversationId: 'conv-c',
        conversationTitle: '重构登录模块',
        activity: activity,
        summaryBody: '**已拆成三个组件**，6 个测试全部通过',
        nowMs: 144_000,
      );
      expect(a.phase, LiveIslandPhase.completed);
      expect(a.durationMs, 134_000);
      expect(a.primaryText, '已拆成三个组件，6 个测试全部通过');
      expect(a.secondaryText, '改 1 个文件');
      expect(LiveIslandMapper.snapshotEquals(a, b), isTrue);
    });
  });
}
