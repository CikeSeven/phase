import 'package:phase/features/execution/task_activity.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/features/execution/channel_driver.dart';
import 'package:phase/features/execution/execution_api.g.dart';
import 'package:phase/features/execution/execution_controller.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/tools/tool_executor.dart';

import '../../support/fake_channel_driver.dart';

void main() {
  late FakeChannelDriver driver;
  late ProviderContainer container;
  late ExecutionController controller;
  late RunCancellation cancellation;
  late int stopped;
  ToolConfirmationRequest request({
    String id = 'call',
    String runId = 'run',
    Duration remaining = const Duration(seconds: 60),
    bool applicationOperationsForRun = false,
  }) => ToolConfirmationRequest(
    record: ToolCallRecord(
      id: id,
      runId: runId,
      assistantMessageId: 'message',
      toolName: 'click_node',
      arguments: {'nodeId': 'node'},
      channel: ExecutionChannel.accessibility,
      defaultPolicy: ToolPolicy.ask,
      status: ToolCallStatus.awaitingConfirmation,
      createdAt: DateTime.now(),
    ),
    summary: '点击预置条目',
    policy: ToolPolicy.ask,
    expiresAt: DateTime.now().add(remaining),
    applicationOperationsForRun: applicationOperationsForRun,
  );

  setUp(() {
    stopped = 0;
    cancellation = RunCancellation();
    driver = FakeChannelDriver();
    container = ProviderContainer(
      overrides: [channelDriverProvider.overrideWith((_) => driver)],
    );
    controller = container.read(executionControllerProvider.notifier);
    controller.beginRun(
      'run',
      stop: () {
        stopped++;
        cancellation.cancel();
      },
    );
    addTearDown(() async {
      cancellation.cancel();
      await controller.endRun('run').catchError((Object _) {});
      container.dispose();
      await driver.dispose();
    });
  });

  test('用户等待无自动超时；前后台切换、旧继续与重复继续不串调用', () async {
    await controller.ensureDeviceHost('run');
    driver.latestSnapshot = {'snapshotId': 'old'};
    final first = controller.waitForUser(
      const UserActionRequest(runId: 'run', toolCallId: 'first', prompt: '请登录'),
      cancellation,
    );
    expect(driver.latestSnapshot, isNull);
    controller.setForeground(false);
    controller.setForeground(true);
    expect(
      container.read(executionControllerProvider).userAction!.prompt,
      '请登录',
    );
    expect(controller.continueRun('old', 'first'), isFalse);
    expect(controller.continueRun('run', 'first'), isTrue);
    expect(controller.continueRun('run', 'first'), isFalse);
    await first;
    final second = controller.waitForUser(
      const UserActionRequest(
        runId: 'run',
        toolCallId: 'second',
        prompt: '请确认选择',
      ),
      cancellation,
    );
    expect(controller.continueRun('run', 'first'), isFalse);
    controller.stopRun('run');
    await expectLater(second, throwsA(isA<ToolCancelled>()));
    expect(container.read(executionControllerProvider).userAction, isNull);
  });

  test('面板快照有界并合并高频更新，旧运行更新被忽略', () async {
    await controller.ensureDeviceHost('run');
    await Future<void>.delayed(Duration.zero);
    final before = driver.panels.length;
    for (var index = 0; index < 100; index++) {
      controller.updateActivity(
        'run',
        const TaskActivity().copyWith(
          phase: TaskPanelPhase.thinking,
          status: '正在思考',
          messages: [
            TaskMessage(
              id: 'r',
              kind: TaskPanelMessageKind.reasoning,
              label: '思考',
              text: '${'月' * 1000}$index',
            ),
            TaskMessage(
              id: 't',
              kind: TaskPanelMessageKind.text,
              label: '相月',
              text: '正文',
            ),
          ],
        ),
      );
    }
    controller.updateActivity('old', const TaskActivity(status: '旧运行'));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(driver.panels.length, before + 1);
    expect(
      driver.panels.last.messages.first.text.length,
      lessThanOrEqualTo(481),
    );
    expect(driver.panels.last.messages.first.text, endsWith('99'));
    expect(driver.panels.last.messages.last.text, '正文');
    expect(driver.panels.last.status, '正在思考');
    expect(panelExcerpt('前😀后', limit: 2), '…后');
  });

  test('点击继续与停止同时发生，以取消收口', () async {
    await controller.ensureDeviceHost('run');
    final waiting = controller.waitForUser(
      const UserActionRequest(runId: 'run', toolCallId: 'call', prompt: '请操作'),
      cancellation,
    );
    expect(controller.continueRun('run', 'call'), isTrue);
    controller.stopRun('run');
    await expectLater(waiting, throwsA(isA<ToolCancelled>()));
    expect(container.read(executionControllerProvider).userAction, isNull);
  });

  test('面板失联结束等待并停止任务', () async {
    await controller.ensureDeviceHost('run');
    await Future<void>.delayed(Duration.zero);
    driver.panelFailure = const ExecutionFailure(
      ExecutionFailureCode.unavailable,
    );
    final waiting = controller.waitForUser(
      const UserActionRequest(runId: 'run', toolCallId: 'call', prompt: '请操作'),
      cancellation,
    );
    await expectLater(waiting, throwsA(isA<ToolCancelled>()));
    expect(stopped, 1);
    expect(
      container.read(executionControllerProvider).failure,
      isA<ExecutionFailure>(),
    );
    expect(controller.continueRun('run', 'call'), isFalse);
  });

  test('普通任务不启动服务；设备宿主只启动一次并随任务结束释放', () async {
    expect(driver.starts, isEmpty);
    await controller.ensureDeviceHost('run');
    await controller.ensureDeviceHost('run');
    expect(driver.starts, ['run']);
    await controller.endRun('run');
    expect(driver.ends, ['run']);
    expect(container.read(executionControllerProvider).runId, isNull);
  });

  test('并行运行保留各自活动与状态，确认按顺序交接', () async {
    controller.beginRun('second', stop: () {});
    controller.updateActivity('run', const TaskActivity(status: '第一个任务'));
    controller.updateActivity('second', const TaskActivity(status: '第二个任务'));

    final first = controller.confirm(request(), cancellation);
    final second = controller.confirm(
      request(id: 'call-2', runId: 'second'),
      cancellation,
    );
    expect(
      container.read(executionControllerProvider).activeRunIds,
      containsAll(['run', 'second']),
    );
    expect(controller.activityFor('run').status, '第一个任务');
    expect(controller.activityFor('second').status, '第二个任务');
    expect(
      container.read(executionControllerProvider).confirmation!.record.id,
      'call',
    );

    expect(controller.decide('run', 'call', ToolDecision.approved), isTrue);
    expect(await first, ToolDecision.approved);
    expect(
      container.read(executionControllerProvider).confirmation!.record.id,
      'call-2',
    );
    expect(
      controller.decide('second', 'call-2', ToolDecision.rejected),
      isTrue,
    );
    expect(await second, ToolDecision.rejected);

    await controller.endRun('second');
    expect(container.read(executionControllerProvider).activeRunIds, {'run'});
    expect(controller.activityFor('run').status, '第一个任务');
  });

  test('后台宿主可与设备运行并行，但第二个设备运行被串行限制', () async {
    await controller.ensureDeviceHost('run');
    controller.beginRun('second', stop: () {});
    await controller.ensureDeviceHost('second', deviceTask: false);

    expect(driver.starts, ['run', 'second']);
    expect(driver.deviceTasks, [true, false]);
    await expectLater(
      controller.ensureDeviceHost('second'),
      throwsA(isA<OperationFailure>()),
    );
    expect(driver.starts, ['run', 'second']);
    await controller.endRun('second');
  });

  test('确认前后台移交保持调用和原期限；旧决定、重复决定不能批准新调用', () async {
    await controller.ensureDeviceHost('run');
    final pending = request();
    final decision = controller.confirm(pending, cancellation);
    controller.setForeground(false);
    await Future<void>.delayed(Duration.zero);
    expect(
      driver.confirmations.last!.expiresAtMs,
      pending.expiresAt!.millisecondsSinceEpoch,
    );
    driver.eventsController.add(
      NativeDecision('other', 'call', ConfirmationDecision.approve),
    );
    expect(
      container.read(executionControllerProvider).confirmation,
      same(pending),
    );
    controller.setForeground(true);
    driver.eventsController.add(
      NativeDecision('run', 'call', ConfirmationDecision.approve),
    );
    expect(controller.decide('run', 'call', ToolDecision.rejected), isTrue);
    expect(controller.decide('run', 'call', ToolDecision.approved), isFalse);
    expect(await decision, ToolDecision.rejected);
    final next = controller.confirm(request(id: 'next'), cancellation);
    expect(controller.decide('run', 'call', ToolDecision.approved), isFalse);
    controller.setForeground(false);
    driver.eventsController.add(
      NativeDecision('run', 'next', ConfirmationDecision.approve),
    );
    expect(await next, ToolDecision.approved);
  });

  test('没有页面也按原期限过期，过期批准无效', () async {
    final pending = request(remaining: const Duration(milliseconds: 20));
    final result = controller.confirm(pending, cancellation);
    expect(await result, ToolDecision.expired);
    expect(controller.decide('run', 'call', ToolDecision.approved), isFalse);
    expect(container.read(executionControllerProvider).confirmation, isNull);
  });

  test('原生后台批准区分单次批准与本轮均允许，且不可本轮授权时回退为单次', () async {
    await controller.ensureDeviceHost('run');
    controller.setForeground(false);

    // 1. 支持本轮授权时，approve 落为仅本次（approved）
    final onceResult = controller.confirm(
      request(id: 'call-once', applicationOperationsForRun: true),
      cancellation,
    );
    await Future<void>.delayed(Duration.zero);
    expect(driver.confirmations.last!.applicationOperationsForRun, isTrue);
    driver.eventsController.add(
      NativeDecision('run', 'call-once', ConfirmationDecision.approve),
    );
    expect(await onceResult, ToolDecision.approved);

    // 2. 支持本轮授权时，approveForRun 落为本轮均允许（approvedForRun）
    final runResult = controller.confirm(
      request(id: 'call-run', applicationOperationsForRun: true),
      cancellation,
    );
    await Future<void>.delayed(Duration.zero);
    driver.eventsController.add(
      NativeDecision('run', 'call-run', ConfirmationDecision.approveForRun),
    );
    expect(await runResult, ToolDecision.approvedForRun);

    // 3. 不支持本轮授权时，即使收到 approveForRun 也收敛为单次 approved
    final fallbackResult = controller.confirm(
      request(id: 'call-fallback', applicationOperationsForRun: false),
      cancellation,
    );
    await Future<void>.delayed(Duration.zero);
    expect(driver.confirmations.last!.applicationOperationsForRun, isFalse);
    driver.eventsController.add(
      NativeDecision(
        'run',
        'call-fallback',
        ConfirmationDecision.approveForRun,
      ),
    );
    expect(await fallbackResult, ToolDecision.approved);
  });

  test('原生确认同步自动提取目标应用、控件名与屏幕坐标，endRun 同步终态快照', () async {
    driver.latestSnapshot = {
      'id': 'snap-1',
      'packageName': 'com.example.mall',
      'nodes': [
        {
          'id': 'node',
          'className': 'android.widget.Button',
          'text': '加入购物车',
          'bounds': [700, 2180, 924, 2252],
        },
      ],
    };
    await controller.ensureDeviceHost('run');
    controller.setForeground(false);
    final pending = controller.confirm(
      request(id: 'call-target', applicationOperationsForRun: true),
      cancellation,
    );
    await Future<void>.delayed(Duration.zero);
    final sent = driver.confirmations.last!;
    expect(sent.targetPackageName, 'com.example.mall');
    expect(sent.targetNodeLabel, '按钮「加入购物车」');
    expect(sent.targetBounds, [700, 2180, 924, 2252]);
    expect(sent.targetPoint, [812, 2216]);
    driver.eventsController.add(
      NativeDecision('run', 'call-target', ConfirmationDecision.reject),
    );
    expect(await pending, ToolDecision.rejected);

    await controller.endRun(
      'run',
      terminalState: TaskPanelTerminalState.failed,
      failureTitle: '前台切到了「电话」',
      failureDetail: '来电打断了操作',
    );
    expect(driver.panels.last.terminalState, TaskPanelTerminalState.failed);
    expect(driver.panels.last.failureTitle, '前台切到了「电话」');
    expect(driver.panels.last.failureDetail, '来电打断了操作');
  });

  test('原生停止先取消任务；迟到批准与旧任务停止不影响新任务', () async {
    await controller.ensureDeviceHost('run');
    final result = controller.confirm(request(), cancellation);
    driver.eventsController.add(NativeStop('old'));
    expect(stopped, 0);
    driver.eventsController.add(NativeStop('run'));
    driver.eventsController.add(NativeStop('run'));
    expect(await result, ToolDecision.expired);
    expect(stopped, 1);
    expect(controller.decide('run', 'call', ToolDecision.approved), isFalse);
    await controller.endRun('run');
    controller.beginRun('new', stop: () => stopped++);
    driver.eventsController.add(NativeStop('run'));
    expect(stopped, 1);
    await controller.endRun('new');
  });

  test('服务启动和释放失败不吞掉，也不阻塞下一根任务', () async {
    driver.startFailure = const ExecutionFailure(
      ExecutionFailureCode.permissionRequired,
    );
    await expectLater(
      controller.ensureDeviceHost('run'),
      throwsA(isA<ExecutionFailure>()),
    );
    expect(stopped, 0);
    await controller.endRun('run');
    driver.startFailure = null;
    controller.beginRun('next', stop: () {});
    await controller.ensureDeviceHost('next');
    driver.endFailure = const ExecutionFailure(
      ExecutionFailureCode.unavailable,
    );
    await expectLater(
      controller.endRun('next'),
      throwsA(isA<ExecutionFailure>()),
    );
    expect(container.read(executionControllerProvider).runId, isNull);
    expect(
      container.read(executionControllerProvider).failure,
      isA<ExecutionFailure>(),
    );
  });

  test('原生确认展示失败停止任务，不等到超时后继续调度', () async {
    await controller.ensureDeviceHost('run');
    driver.confirmationFailure = const ExecutionFailure(
      ExecutionFailureCode.unavailable,
    );
    controller.setForeground(false);
    final result = controller.confirm(request(), cancellation);
    expect(await result, ToolDecision.expired);
    expect(stopped, 1);
  });

  test('进行中单行预览首段立即更新并节流，子代理运行不覆盖父通知', () async {
    controller.beginRun('chat-run', stop: () {}, conversationId: 'conv-1');
    await controller.ensureDeviceHost('chat-run', deviceTask: false);
    expect(driver.conversationIds.last, 'conv-1');

    // 仅空白或纯标记不覆盖「消息生成中」。
    controller.updateNotificationPreview('chat-run', '   \n**');
    await Future<void>.delayed(Duration.zero);
    expect(driver.notificationPreviews, isEmpty);

    // 首段正文立即刷新并清洗 Markdown。
    controller.updateNotificationPreview('chat-run', '### **你好**，世界');
    await Future<void>.delayed(Duration.zero);
    expect(driver.notificationPreviews, [('chat-run', '你好，世界')]);

    // 节流窗口内多次流式更新合并，并在窗口结束后只推送最终内容。
    controller.updateNotificationPreview('chat-run', '### **你好**，世界，第一句');
    controller.updateNotificationPreview('chat-run', '### **你好**，世界，第一句更完整');
    await Future<void>.delayed(Duration.zero);
    expect(driver.notificationPreviews.length, 1);

    // 子代理运行不得覆盖父运行通知，也不得推送后台完成弹窗。
    controller.beginRun('child-run', parentRunId: 'chat-run', stop: () {});
    controller.updateNotificationPreview('child-run', '子代理正文');
    await controller.notifyMessageEvent(
      runId: 'child-run',
      conversationId: 'conv-1',
      title: '不应发送',
      body: '子代理内容',
      kind: MessageNotificationKind.completed,
    );
    expect(driver.messageNotifications, isEmpty);

    // 根运行终态通知在 endRun 之前有序下发。
    await controller.notifyMessageEvent(
      runId: 'chat-run',
      conversationId: 'conv-1',
      title: '消息通知重构',
      body: '第一行\n第二行',
      kind: MessageNotificationKind.completed,
    );
    expect(driver.messageNotifications.single.title, '消息通知重构');
    expect(driver.messageNotifications.single.body, '第一行\n第二行');

    controller.clearConversationNotification('conv-1');
    await Future<void>.delayed(Duration.zero);
    expect(driver.clearedConversations, ['conv-1']);

    await controller.endRun('child-run');
    await controller.endRun('chat-run');
  });

  test('Chat 与 Agent 会话均向灵动岛同步变化快照，子代理不上岛且支持接管中断', () async {
    // 非会话任务与子代理均不向灵动岛推送快照。
    controller.beginRun('non-conv', stop: () {});
    await controller.ensureDeviceHost('non-conv', deviceTask: false);
    await Future<void>.delayed(Duration.zero);
    expect(driver.liveIslandRuns, isEmpty);

    // Chat 模式与 Agent 模式会话均会同步灵动岛，重复相同快照被去重。
    controller.beginRun(
      'chat-run-mode',
      stop: () {},
      conversationId: 'conv-chat',
      isAgentMode: false,
      conversationTitle: '问答会话',
    );
    await controller.ensureDeviceHost('chat-run-mode', deviceTask: false);
    await Future<void>.delayed(Duration.zero);
    expect(driver.liveIslandRuns.length, 1);
    expect(driver.liveIslandRuns.last.runId, 'chat-run-mode');

    var agentStopped = 0;
    controller.beginRun(
      'agent-run',
      stop: () => agentStopped++,
      conversationId: 'conv-agent',
      isAgentMode: true,
      conversationTitle: '重构登录模块',
      startedAtMs: 1000,
    );
    await controller.ensureDeviceHost('agent-run', deviceTask: false);
    await Future<void>.delayed(Duration.zero);
    expect(driver.agentModes.last, isTrue);
    expect(driver.liveIslandRuns.length, 2);

    // 子代理不会创建独立灵动岛快照。
    controller.beginRun(
      'child-subagent',
      stop: () {},
      parentRunId: 'agent-run',
      conversationId: 'conv-agent',
      isAgentMode: true,
    );
    controller.updateThinkingHeading('child-subagent', '子任务思考');
    await Future<void>.delayed(Duration.zero);
    expect(driver.liveIslandRuns.length, 2);

    controller.updateThinkingHeading('agent-run', '拆分登录页的状态归属');
    controller.updateThinkingHeading('agent-run', '拆分登录页的状态归属');
    await Future<void>.delayed(Duration.zero);
    expect(driver.liveIslandRuns.length, 3);
    expect(driver.liveIslandRuns.last.primaryText, '拆分登录页的状态归属');

    await controller.completeLiveIslandRun(
      'agent-run',
      title: '重构登录模块',
      summaryBody: '已拆成三个组件',
    );
    expect(driver.liveIslandRuns.last.phase, LiveIslandPhase.completed);
    expect(driver.liveIslandRuns.last.primaryText, '已拆成三个组件');

    // 接管事件停止当前设备任务。
    driver.eventsController.add(NativeTakeover('agent-run'));
    expect(agentStopped, 1);

    await controller.endRun('child-subagent');
    await controller.endRun('non-conv');
    await controller.endRun('chat-run-mode');
    await controller.endRun('agent-run');
  });
}
