import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/app.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/attachment_storage.dart';
import 'package:phase/data/datasources/local/model_catalog_cache.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/command_task.dart';
import 'package:phase/data/models/generating_send_mode.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/model_catalog.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/workspace.dart';
import 'package:phase/data/repositories/provider_profile_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/chat/chat_controller.dart';
import 'package:phase/features/chat/chat_send_button.dart';
import 'package:phase/features/chat/model_selection.dart';
import 'package:phase/features/commands/command_channel_driver.dart';
import 'package:phase/features/execution/channel_driver.dart';
import 'package:phase/features/settings/generating_send_mode_controller.dart';
import 'package:phase/features/tasks/command_task_controller.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/providers/ai_provider.dart';
import 'package:phase/providers/provider_factory.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/async_test_helpers.dart';
import '../../support/fake_channel_driver.dart';
import '../../support/fake_command_channel_driver.dart';
import '../../support/fake_secure_storage.dart';
import '../tasks/controlled_process_driver.dart';
import '../tools/tool_loop_harness.dart';

class _ControlledProvider implements AiProvider {
  final List<ChatRequest> requests = [];
  final List<StreamController<ChatChunk>> controllers = [];
  final List<Completer<void>> _requestSignals = [];

  @override
  ApiProtocol get protocol => ApiProtocol.openaiCompletions;

  @override
  Future<List<ProfileModel>> listModels() async => const [];

  Future<StreamController<ChatChunk>> nextStream(int index) async {
    while (controllers.length <= index) {
      final signal = Completer<void>();
      _requestSignals.add(signal);
      await signal.future;
    }
    return controllers[index];
  }

  @override
  Stream<ChatChunk> streamChat(ChatRequest request) {
    requests.add(request);
    final controller = StreamController<ChatChunk>();
    controllers.add(controller);
    for (final signal in _requestSignals) {
      if (!signal.isCompleted) signal.complete();
    }
    _requestSignals.clear();
    return controller.stream;
  }
}

void _emitCompleteText(StreamController<ChatChunk> controller, String text) {
  controller
    ..add(const PartStart(partId: 'text_0', kind: PartKind.text))
    ..add(TextDelta(partId: 'text_0', text: text))
    ..add(
      PartEnd(
        partId: 'text_0',
        part: TextPart(text: text, partId: 'text_0'),
      ),
    )
    ..add(const ResponseEnd())
    ..close();
}

/// 生成中存在循环呼吸/扫光动效，用有限帧推进代替 pumpAndSettle 避免无限动画挂起。
Future<void> _pumpFrames(
  WidgetTester tester, {
  int count = 10,
  Duration step = const Duration(milliseconds: 40),
}) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(step);
  }
}

/// 在 FakeAsync widget 测试中等待第 [index] 次模型流启动，同时推进 Timer 与真实 I/O。
Future<StreamController<ChatChunk>> _waitForStream(
  WidgetTester tester,
  _ControlledProvider provider,
  int index,
) async {
  await pumpUntil(
    tester,
    () => provider.controllers.length > index,
    reason: '等待第 ${index + 1} 次模型流启动',
  );
  return provider.controllers[index];
}

void main() {
  group('Steer 与 Queue 运行时集成', () {
    test('生成中排队多条消息按逐条依次发送，手动停止后暂停且不丢失队列', () async {
      final provider = _ControlledProvider();
      final harness = await ToolLoopHarness.create(
        registry: ToolRegistry([]),
        factory: (_, _) => provider,
      );

      final notifier = harness.container.read(chatControllerProvider.notifier);
      final firstRun = notifier.send('第一条提问');
      final stream0 = await provider.nextStream(0);
      final cid = harness.conversationId()!;

      // 生成中依次排队 A、B 两条消息。
      await notifier.enqueueMessage(conversationId: cid, text: '排队A');
      await notifier.enqueueMessage(conversationId: cid, text: '排队B');
      expect(
        harness
            .state()
            .forConversation(cid)
            .messageQueue
            .queuedMessages
            .map((m) => m.text),
        ['排队A', '排队B'],
      );

      // 完成第一轮 → 仅自动出队「排队A」，「排队B」仍留在队列中。
      _emitCompleteText(stream0, '回复1');
      await firstRun;

      final stream1 = await provider.nextStream(1);
      expect(
        harness
            .state()
            .forConversation(cid)
            .messageQueue
            .queuedMessages
            .map((m) => m.text),
        ['排队B'],
      );
      expect(
        provider.requests[1].messages.last.parts
            .whereType<ResolvedText>()
            .single
            .text,
        '排队A',
      );

      // 第二轮生成中手动停止 → 「排队B」保留且进入暂停态，不会自动发送。
      notifier.stopConversation(cid);
      await waitUntilCondition(
        () => !harness.state().isConversationRunning(cid),
        reason: '等待第二轮停止',
      );
      final pausedQueue = harness.state().forConversation(cid).messageQueue;
      expect(pausedQueue.paused, isTrue);
      expect(pausedQueue.queuedMessages.map((m) => m.text), ['排队B']);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(provider.requests, hasLength(2));

      // 手动恢复队列 → 立刻发出「排队B」并完成回复。
      notifier.resumeMessageQueue(cid);
      final stream2 = await provider.nextStream(2);
      _emitCompleteText(stream2, '回复B');
      await waitUntilCondition(
        () => !harness.state().isConversationRunning(cid),
        reason: '等待第三轮完成',
      );
      expect(harness.state().forConversation(cid).messageQueue.isEmpty, isTrue);
      final branch = await harness.branch();
      expect(branch.where((m) => m.role == ChatRole.user).map((m) => m.text), [
        '第一条提问',
        '排队A',
        '排队B',
      ]);
      if (!stream1.isClosed) await stream1.close();
    });

    test('流式期软打断引导：已有正文保留为 cancelled，0 输出占位直接移除不留空壳', () async {
      final provider = _ControlledProvider();
      final harness = await ToolLoopHarness.create(
        registry: ToolRegistry([]),
        factory: (_, _) => provider,
      );

      final notifier = harness.container.read(chatControllerProvider.notifier);

      // 场景 1：已吐出前半段正文后触发 Steer → 保留半截回复并立即进入下一轮。
      final run1 = notifier.send('写一篇长文');
      final stream0 = await provider.nextStream(0);
      final cid = harness.conversationId()!;
      stream0
        ..add(const PartStart(partId: 'text_0', kind: PartKind.text))
        ..add(const TextDelta(partId: 'text_0', text: '这是前半段'));
      await Future<void>.delayed(const Duration(milliseconds: 30));

      await notifier.steerMessage(conversationId: cid, text: '改成简短要点');
      final stream1 = await provider.nextStream(1);
      expect(
        provider.requests[1].messages
            .where((m) => m.role == ChatRole.user)
            .map((m) => m.parts.whereType<ResolvedText>().single.text),
        ['写一篇长文', '改成简短要点'],
      );
      _emitCompleteText(stream1, '1. 要点一');
      await run1;
      if (!stream0.isClosed) await stream0.close();

      final branch1 = await harness.branch();
      final assistants1 = branch1
          .where((m) => m.role == ChatRole.assistant)
          .toList();
      expect(assistants1, hasLength(2));
      expect(assistants1[0].status, MessageStatus.cancelled);
      expect(assistants1[0].text, '这是前半段');
      expect(assistants1[1].status, MessageStatus.completed);
      expect(assistants1[1].text, '1. 要点一');

      // 场景 2：0 字节等待首包期间触发 Steer → 移除空助手占位，不留空壳。
      final run2 = notifier.send('再展开讲讲');
      final stream2 = await provider.nextStream(2);
      await notifier.steerMessage(conversationId: cid, text: '算了直接给结论');
      final stream3 = await provider.nextStream(3);
      _emitCompleteText(stream3, '最终结论');
      await run2;
      if (!stream2.isClosed) await stream2.close();

      final branch2 = await harness.branch();
      final afterFirstReply = branch2
          .skipWhile((m) => m.text != '再展开讲讲')
          .toList();
      expect(
        afterFirstReply
            .where((m) => m.role == ChatRole.assistant)
            .map((m) => m.text),
        ['最终结论'],
      );
    });

    test('多工具批次执行中途引导：首个工具完成后跳过剩余工具并补齐取消记录，随即响应引导', () async {
      final tool1Started = Completer<void>();
      final tool1Release = Completer<void>();
      final tool1 = RecordingTool(name: 'step_one')
        ..executeAsync = (_, _) async {
          if (!tool1Started.isCompleted) tool1Started.complete();
          await tool1Release.future;
          return const ToolOutcome.success('工具1完成');
        };
      final tool2 = RecordingTool(name: 'step_two');

      final harness = await ToolLoopHarness.create(
        registry: ToolRegistry([tool1, tool2]),
      );
      harness.provider.turns.addAll([
        multiToolTurn(const [
          (callId: 'call_1', toolName: 'step_one', arguments: '{}'),
          (callId: 'call_2', toolName: 'step_two', arguments: '{}'),
        ]),
        textTurn('收到引导，已跳过第二步'),
      ]);

      final notifier = harness.container.read(chatControllerProvider.notifier);
      final runFuture = notifier.send('依次执行两步');
      await tool1Started.future;

      final cid = harness.conversationId()!;
      await notifier.steerMessage(conversationId: cid, text: '第一步完事就停，别做第二步');
      expect(
        harness
            .state()
            .forConversation(cid)
            .messageQueue
            .pendingSteers
            .single
            .text,
        '第一步完事就停，别做第二步',
      );

      tool1Release.complete();
      await runFuture;

      expect(tool1.executions, hasLength(1));
      expect(tool2.executions, isEmpty);

      final records = await harness.recordsByCall();
      final secondRecord = records['call_2']!;
      expect(secondRecord.status, ToolCallStatus.cancelled);
      expect(secondRecord.resultMessageId, isNotNull);

      final branch = await harness.branch();
      expect(branch.where((m) => m.role == ChatRole.user).map((m) => m.text), [
        '依次执行两步',
        '第一步完事就停，别做第二步',
      ]);
      expect(branch.last.text, '收到引导，已跳过第二步');
    });

    test('等待后台任务期间顺延队列出队，直到后台续答彻底结束后再逐条发送，并支持手动立即发送', () async {
      final processes = ControlledProcessDriver();
      addTearDown(processes.dispose);
      final harness = await ToolLoopHarness.create(processes: processes);
      final workspaces = await harness.container.read(
        workspaceRepositoryProvider.future,
      );
      await workspaces.saveEnvironment(
        RuntimeEnvironment(
          phase: EnvironmentPhase.ready,
          rootPath: workspaces.filesystem.layout.rootfs,
          revision: 'fixture',
        ),
      );
      harness.onConfirmation = (_) async => ToolDecision.approved;

      final notifier = harness.controller();
      final conversations = await harness.conversations();
      final owner = await conversations.createConversation(title: 'BgQueue');
      await notifier.openConversation(owner.id);

      // 1. 第一轮启动后台任务（notifyOnCompletion: true）后自然收尾进入「等待后台任务」态。
      harness.provider.turns.addAll([
        toolTurn(
          callId: 'bg-tc-1',
          toolName: 'shell',
          arguments: jsonEncode({
            'command': 'sleep 60',
            'background': true,
            'title': 'build',
            'notifyOnCompletion': true,
          }),
        ),
        textTurn('后台构建已启动，完成后继续。'),
      ]);
      await notifier.send('请启动后台构建');
      final cid = harness.conversationId()!;

      expect(
        harness.state().conversationPhase(cid),
        ConversationActivityPhase.awaitingBackgroundTasks,
      );
      expect(harness.state().isConversationRunning(cid), isFalse);
      expect(harness.state().isConversationActive(cid), isTrue);

      // 切换到其他会话验证：等待后台任务期间不会过早标记未读已完成。
      final other = await conversations.createConversation(title: 'Other');
      await notifier.openConversation(other.id);
      expect(harness.state().isConversationCompleted(cid), isFalse);
      await notifier.openConversation(cid);

      // 2. 等待后台任务期间排队两条消息：不会立即发送出去。
      await notifier.enqueueMessage(conversationId: cid, text: '排队第一条');
      await notifier.enqueueMessage(conversationId: cid, text: '排队第二条');
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(harness.provider.requests, hasLength(2));
      expect(
        harness
            .state()
            .forConversation(cid)
            .messageQueue
            .queuedMessages
            .map((m) => m.text),
        ['排队第一条', '排队第二条'],
      );

      // 3. 后台任务结束 → 先自动续答 → 续答彻底完成后，再逐条自动出队两条排队消息。
      harness.provider.turns.addAll([
        textTurn('后台构建已完成，检查通过。'),
        textTurn('第一条排队消息已处理。'),
        textTurn('第二条排队消息已处理。'),
      ]);
      processes.processes.single.complete();

      final tasks = harness.container.read(
        commandTaskControllerProvider.notifier,
      );
      await waitUntilCondition(
        () =>
            tasks.tasks.single.completionDelivery ==
                TaskCompletionDelivery.delivered &&
            harness.state().conversationPhase(cid) ==
                ConversationActivityPhase.idle &&
            harness.state().forConversation(cid).messageQueue.isEmpty &&
            harness.provider.requests.length == 5,
        reason: '等待后台续答及两条排队消息全部依次执行完成',
      );

      final branch = await harness.branch();
      expect(branch.where((m) => m.role == ChatRole.user).map((m) => m.text), [
        '请启动后台构建',
        '排队第一条',
        '排队第二条',
      ]);
      final assistantTexts = branch
          .where((m) => m.role == ChatRole.assistant && m.text.isNotEmpty)
          .map((m) => m.text)
          .toList();
      expect(assistantTexts, [
        '后台构建已启动，完成后继续。',
        '后台构建已完成，检查通过。',
        '第一条排队消息已处理。',
        '第二条排队消息已处理。',
      ]);

      // 4. 再次进入等待后台任务态，验证队列项立即发送可立刻发出而不被常驻后台任务卡死。
      harness.provider.turns.addAll([
        toolTurn(
          callId: 'bg-tc-2',
          toolName: 'shell',
          arguments: jsonEncode({
            'command': 'npm run dev',
            'background': true,
            'title': 'dev-server',
            'notifyOnCompletion': true,
          }),
        ),
        textTurn('开发服务已在后台运行。'),
      ]);
      await notifier.send('启动开发服务');
      expect(
        harness.state().conversationPhase(cid),
        ConversationActivityPhase.awaitingBackgroundTasks,
      );

      final queued = (await notifier.enqueueMessage(
        conversationId: cid,
        text: '不等服务结束，立即回答',
      ))!;
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(
        harness.state().forConversation(cid).messageQueue.queuedMessages,
        hasLength(1),
      );

      harness.provider.turns.add(textTurn('已立即响应。'));
      await notifier.steerQueuedMessage(cid, queued.id);
      expect(harness.state().forConversation(cid).messageQueue.isEmpty, isTrue);
      // 新用户输入截断归属后，不再停留在等待旧后台任务的阶段。
      expect(
        harness.state().conversationPhase(cid),
        ConversationActivityPhase.idle,
      );
      expect((await harness.branch()).last.text, '已立即响应。');
    });
  });

  group('输入栏与队列面板端到端交互', () {
    testWidgets('单击排队、撤回覆盖草稿、删除撤销、从队列直接引导发送与长按引导', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);

      final tempDir = Directory.systemTemp.createTempSync('phase_steer_ui');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final db = openAppDatabase(
        path: p.join(tempDir.path, 'phase.sqlite'),
        hexKey: '0123456789abcdef' * 4,
        background: false,
      );
      final keys = SecureKeyStorage(FakeSecureStorage());
      final provider = _ControlledProvider();
      await tester.runAsync(() async {
        final profile = await ProviderProfileRepository(db, keys).createProfile(
          name: '队列测试',
          baseUrl: 'https://example.invalid/v1',
          protocol: ApiProtocol.openaiCompletions,
          defaultModel: 'test-model',
          models: const [ProfileModel(id: 'test-model', enabled: true)],
        );
        await keys.write(profile.id, 'test-only');
      });

      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final container = ProviderContainer(
        overrides: [
          conversationTitleGeneratorProvider.overrideWith((ref) async => null),
          channelDriverProvider.overrideWith((ref) {
            final driver = FakeChannelDriver();
            ref.onDispose(() => unawaited(driver.dispose()));
            return driver;
          }),
          commandChannelDriverProvider.overrideWith((ref) {
            final driver = FakeCommandChannelDriver();
            ref.onDispose(() => unawaited(driver.dispose()));
            return driver;
          }),
          modelCatalogProvider.overrideWith((ref) async => ModelCatalog.empty),
          sharedPreferencesProvider.overrideWith((ref) => preferences),
          appDatabaseProvider.overrideWith((ref) => db),
          secureKeyStorageProvider.overrideWith((ref) => keys),
          workspaceRepositoryProvider.overrideWith(
            (ref) => WorkspaceRepository(db, tempDir),
          ),
          attachmentStorageProvider.overrideWith(
            (ref) => AttachmentStorage(
              Directory(p.join(tempDir.path, 'attachments')),
            ),
          ),
          aiProviderFactoryProvider.overrideWith(
            (ref) =>
                (_, _) => provider,
          ),
        ],
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        container.dispose();
        await closeDatabaseInWidgetTest(tester, db);
      });

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const PhaseApp(),
        ),
      );
      await pumpUntil(
        tester,
        () => container.read(modelSelectionProvider).value != null,
        reason: '等待模型就绪',
      );
      await tester.pumpAndSettle();

      // 1. 发送第一条消息，保持模型处于生成中状态。
      final inputFinder = find.byKey(const ValueKey('chat-message-input'));
      await tester.enterText(inputFinder, '主任务');
      await tester.pump();
      await tester.tap(find.byType(ChatSendButton));
      await tester.pump();
      final stream0 = await _waitForStream(tester, provider, 0);
      stream0
        ..add(const PartStart(partId: 'text_0', kind: PartKind.text))
        ..add(const TextDelta(partId: 'text_0', text: '正在思考处理'));
      await pumpUntil(
        tester,
        () => find.byTooltip('停止生成').evaluate().isNotEmpty,
        reason: '等待进入生成态并显示停止按钮',
      );

      // 2. 生成中输入文字 → 单按钮切为排队图标；单击入队并清空输入框。
      await tester.enterText(inputFinder, '稍后补测');
      await _pumpFrames(tester);
      expect(find.byTooltip('加入队列（长按引导发送）'), findsOneWidget);
      await tester.tap(find.byType(ChatSendButton));
      await _pumpFrames(tester);
      expect(find.text('待发送队列 · 1'), findsOneWidget);
      expect(find.text('稍后补测'), findsOneWidget);
      expect(find.byTooltip('停止生成'), findsOneWidget);

      // 3. 输入临时草稿，再点撤回编辑 → 直接覆盖输入框内容，不弹询问窗。
      await tester.enterText(inputFinder, '将被覆盖的草稿');
      await _pumpFrames(tester);
      final cid = container.read(activeConversationProvider).conversationId!;
      final qItem = container
          .read(chatControllerProvider)
          .forConversation(cid)
          .messageQueue
          .queuedMessages
          .single;
      await tester.tap(find.byKey(ValueKey('queue-recall-${qItem.id}')));
      await _pumpFrames(tester);
      expect(find.text('待发送队列 · 1'), findsNothing);
      final fieldText = tester
          .widget<EditableText>(find.byType(EditableText))
          .controller
          .text;
      expect(fieldText, '稍后补测');

      // 4. 重新单击入队并再入队一条，测试删除 + 撤销。
      await tester.tap(find.byType(ChatSendButton));
      await _pumpFrames(tester);
      await tester.enterText(inputFinder, '第二条待发');
      await _pumpFrames(tester);
      await tester.tap(find.byType(ChatSendButton));
      await _pumpFrames(tester);
      expect(find.text('待发送队列 · 2'), findsOneWidget);

      final items = container
          .read(chatControllerProvider)
          .forConversation(cid)
          .messageQueue
          .queuedMessages;
      await tester.tap(find.byKey(ValueKey('queue-delete-${items[1].id}')));
      await _pumpFrames(tester);
      expect(find.text('待发送队列 · 1'), findsOneWidget);
      expect(find.text('已取消排队消息'), findsOneWidget);

      await tester.tap(find.text('撤销'));
      await _pumpFrames(tester);
      expect(find.text('待发送队列 · 2'), findsOneWidget);

      // 5. 从队列项直接点「引导发送」→ 软打断当前流并立即开启下一轮。
      await tester.tap(find.byKey(ValueKey('queue-steer-${items[0].id}')));
      final stream1 = await _waitForStream(tester, provider, 1);
      _emitCompleteText(stream1, '已按队列引导处理');

      // 「第二条待发」在下一轮完成后自动出队。
      final stream2 = await _waitForStream(tester, provider, 2);
      _emitCompleteText(stream2, '第二条也完成了');

      await pumpUntil(
        tester,
        () =>
            !container.read(chatControllerProvider).isConversationRunning(cid),
        reason: '等待队列全部执行完成',
      );
      await _pumpFrames(tester);

      // 6. 验证切换设置为「单击引导 · 长按排队」后长按触发排队。
      await tester.runAsync(
        () => container
            .read(generatingSendModeControllerProvider.notifier)
            .setMode(GeneratingSendMode.tapSteerLongPressQueue),
      );
      await _pumpFrames(tester);
      await tester.enterText(inputFinder, '再来一轮');
      await _pumpFrames(tester);
      await tester.tap(find.byType(ChatSendButton));
      final stream3 = await _waitForStream(tester, provider, 3);
      await tester.enterText(inputFinder, '长按排队项');
      await _pumpFrames(tester);
      expect(find.byTooltip('引导发送（长按加入队列）'), findsOneWidget);
      await tester.longPress(find.byType(ChatSendButton));
      await _pumpFrames(tester);
      expect(find.text('待发送队列 · 1'), findsOneWidget);
      expect(find.text('长按排队项'), findsOneWidget);

      _emitCompleteText(stream3, '主轮结束');
      final stream4 = await _waitForStream(tester, provider, 4);
      _emitCompleteText(stream4, '长按排队项回复');
      await pumpUntil(
        tester,
        () =>
            !container.read(chatControllerProvider).isConversationRunning(cid),
        reason: '等待最后排队项完成',
      );
      await _pumpFrames(tester);
      if (!stream0.isClosed) await tester.runAsync(stream0.close);
      expect(tester.takeException(), isNull);
    });
  });
}
