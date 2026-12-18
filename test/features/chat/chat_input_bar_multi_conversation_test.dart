import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/app.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/theme/qiaoyue_colors.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/attachment_storage.dart';
import 'package:phase/data/datasources/local/model_catalog_cache.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/model_catalog.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/provider_profile_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/chat/chat_controller.dart';
import 'package:phase/features/chat/chat_input_bar.dart';
import 'package:phase/features/chat/chat_send_button.dart';
import 'package:phase/features/chat/model_selection.dart';
import 'package:phase/features/commands/command_channel_driver.dart';
import 'package:phase/features/execution/channel_driver.dart';
import 'package:phase/features/settings/theme_mode_controller.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/providers/ai_provider.dart';
import 'package:phase/providers/provider_factory.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/async_test_helpers.dart';
import '../../support/fake_channel_driver.dart';
import '../../support/fake_command_channel_driver.dart';
import '../../support/fake_secure_storage.dart';
import '../tools/tool_loop_harness.dart';

class _ControlledProvider implements AiProvider {
  final List<ChatRequest> requests = [];
  final List<StreamController<ChatChunk>> controllers = [];

  @override
  ApiProtocol get protocol => ApiProtocol.openaiCompletions;

  @override
  Future<List<ProfileModel>> listModels() async => const [];

  @override
  Stream<ChatChunk> streamChat(ChatRequest request) {
    requests.add(request);
    final controller = StreamController<ChatChunk>();
    controllers.add(controller);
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

Future<void> _pumpFrames(
  WidgetTester tester, {
  int count = 10,
  Duration step = const Duration(milliseconds: 40),
}) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(step);
  }
}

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

Color _sendButtonBg(WidgetTester tester) {
  final container = tester.widget<AnimatedContainer>(
    find.descendant(
      of: find.byType(ChatSendButton),
      matching: find.byType(AnimatedContainer),
    ),
  );
  return (container.decoration! as BoxDecoration).color!;
}

class _StagedSend {
  _StagedSend({required this.text, required this.onAccepted});

  final String text;
  final void Function()? onAccepted;
  final Completer<void> finish = Completer<void>();
}

class _StagedSendRecorder {
  final List<_StagedSend> sends = [];
  Failure? nextFailureBeforeAccept;
}

class _StagedSendController extends ChatController {
  _StagedSendController(this._recorder);

  final _StagedSendRecorder _recorder;

  @override
  Future<void> send(
    String text, {
    List<Attachment> attachments = const [],
    List<UiEventPart> uiEvents = const [],
    String? expectedConversationId,
    String? expectedBranchId,
    void Function()? onAccepted,
  }) async {
    final failure = _recorder.nextFailureBeforeAccept;
    if (failure != null) {
      _recorder.nextFailureBeforeAccept = null;
      throw failure;
    }
    final staged = _StagedSend(text: text, onAccepted: onAccepted);
    _recorder.sends.add(staged);
    await staged.finish.future;
  }
}

Future<({ProviderContainer container, _ControlledProvider provider})> _mountApp(
  WidgetTester tester, {
  required bool dark,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.reset);

  final tempDir = Directory.systemTemp.createTempSync('phase_multi_chat_ui');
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
      name: '多会话测试',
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
        (ref) =>
            AttachmentStorage(Directory(p.join(tempDir.path, 'attachments'))),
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

  await tester.runAsync(
    () => container
        .read(themeModeControllerProvider.notifier)
        .setThemeMode(dark ? ThemeMode.dark : ThemeMode.light),
  );

  await tester.pumpWidget(
    UncontrolledProviderScope(container: container, child: const PhaseApp()),
  );
  await pumpUntil(
    tester,
    () => container.read(modelSelectionProvider).value != null,
    reason: '等待模型就绪',
  );
  await tester.pumpAndSettle();
  return (container: container, provider: provider);
}

void main() {
  for (final dark in [false, true]) {
    final mode = dark ? '深色' : '浅色';

    testWidgets('$mode 会话运行中新建会话时发送按钮恢复可点，并可并发运行多个会话', (tester) async {
      final env = await _mountApp(tester, dark: dark);
      final container = env.container;
      final provider = env.provider;
      final inputFinder = find.byKey(const ValueKey('chat-message-input'));

      // 1. 在会话 1 发送消息，保持流式生成运行中。
      await tester.enterText(inputFinder, '第一个会话的问题');
      await tester.pump();
      await tester.tap(find.byType(ChatSendButton));
      await tester.pump();
      final stream0 = await _waitForStream(tester, provider, 0);
      stream0
        ..add(const PartStart(partId: 'text_0', kind: PartKind.text))
        ..add(const TextDelta(partId: 'text_0', text: '第一个会话正在回复'));
      await pumpUntil(
        tester,
        () => find.byTooltip('停止生成').evaluate().isNotEmpty,
        reason: '等待会话 1 进入生成态',
      );
      final firstId = container.read(activeConversationProvider).conversationId;
      expect(firstId, isNotNull);

      // 2. 点击顶栏「新会话」：空白输入呈禁用灰态，输入文本后发送按钮立即亮起可点。
      await tester.tap(find.byTooltip('新会话'));
      await _pumpFrames(tester);
      expect(container.read(activeConversationProvider).conversationId, isNull);
      final qy = tester.element(find.byType(ChatSendButton)).qy;
      expect(
        tester.widget<ChatSendButton>(find.byType(ChatSendButton)).onPressed,
        isNull,
      );
      expect(_sendButtonBg(tester), qy.disBg);

      await tester.enterText(inputFinder, '第二个会话的问题');
      await _pumpFrames(tester);
      final sendButton = tester.widget<ChatSendButton>(
        find.byType(ChatSendButton),
      );
      expect(sendButton.isGenerating, isFalse);
      expect(sendButton.onPressed, isNotNull);
      expect(find.byTooltip('发送'), findsOneWidget);
      expect(_sendButtonBg(tester), qy.inkBtn);

      // 3. 在新会话点击发送：与会话 1 并发运行且各自独立收口。
      await tester.tap(find.byType(ChatSendButton));
      await tester.pump();
      final stream1 = await _waitForStream(tester, provider, 1);
      final secondId = container
          .read(activeConversationProvider)
          .conversationId;
      expect(secondId, isNotNull);
      expect(secondId, isNot(firstId));
      expect(
        container.read(chatControllerProvider).runningConversationIds,
        containsAll([firstId!, secondId!]),
      );

      _emitCompleteText(stream1, '第二个会话完成');
      await pumpUntil(
        tester,
        () => !container
            .read(chatControllerProvider)
            .isConversationRunning(secondId),
        reason: '等待会话 2 完成',
      );
      expect(
        container.read(chatControllerProvider).isConversationRunning(firstId),
        isTrue,
      );

      _emitCompleteText(stream0, '第一个会话完成');
      await pumpUntil(
        tester,
        () => !container
            .read(chatControllerProvider)
            .isConversationRunning(firstId),
        reason: '等待会话 1 完成',
      );
      await _pumpFrames(tester);

      final repo = await tester.runAsync(
        () => container.read(conversationRepositoryProvider.future),
      );
      final firstThread = await tester.runAsync(() => repo!.getThread(firstId));
      final secondThread = await tester.runAsync(
        () => repo!.getThread(secondId),
      );
      expect(firstThread!.branch.last.text, '第一个会话完成');
      expect(secondThread!.branch.last.text, '第二个会话完成');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('会话运行中切到已有空闲会话同样可直接发送并并发运行', (tester) async {
    final env = await _mountApp(tester, dark: false);
    final container = env.container;
    final provider = env.provider;
    final inputFinder = find.byKey(const ValueKey('chat-message-input'));

    final idleConversation = await tester.runAsync(() async {
      final repo = await container.read(conversationRepositoryProvider.future);
      return repo.createConversation(title: '已有空闲会话');
    });
    final idleId = idleConversation!.id;

    // 先在当前新会话发起运行并保持流打开。
    await tester.enterText(inputFinder, '先发会话A');
    await tester.pump();
    await tester.tap(find.byType(ChatSendButton));
    await tester.pump();
    final stream0 = await _waitForStream(tester, provider, 0);
    final firstId = container.read(activeConversationProvider).conversationId!;

    // 切换到已有空闲会话后输入文本，发送按钮应立即启用并可并发发送。
    final opening = container
        .read(chatControllerProvider.notifier)
        .openConversation(idleId);
    await pumpUntil(
      tester,
      () =>
          container.read(activeConversationProvider).conversationId == idleId &&
          !container.read(conversationPermissionsProvider).isLoading,
      reason: '等待切换到已有空闲会话',
    );
    await opening;
    await _pumpFrames(tester);
    await tester.enterText(inputFinder, '在已有会话B并发发送');
    await _pumpFrames(tester);
    expect(
      tester.widget<ChatSendButton>(find.byType(ChatSendButton)).onPressed,
      isNotNull,
    );

    await tester.tap(find.byType(ChatSendButton));
    await tester.pump();
    final stream1 = await _waitForStream(tester, provider, 1);
    expect(
      container.read(chatControllerProvider).runningConversationIds,
      containsAll([firstId, idleId]),
    );

    _emitCompleteText(stream0, '会话A完成');
    _emitCompleteText(stream1, '会话B完成');
    await pumpUntil(
      tester,
      () =>
          container.read(chatControllerProvider).runningConversationIds.isEmpty,
      reason: '等待两个并发会话完成',
    );
    await _pumpFrames(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('并发提交受理隔离：旧运行收尾不提前解锁新受理，前置失败后正确恢复发送按钮', (tester) async {
    late ToolLoopHarness h;
    final recorder = _StagedSendRecorder();
    await tester.runAsync(() async {
      h = await ToolLoopHarness.create(
        registry: ToolRegistry([]),
        controllerFactory: () => _StagedSendController(recorder),
      );
    });
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      h.container.dispose();
      await closeDatabaseInWidgetTest(tester, h.database);
    });

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: h.container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: ChatInputBar(),
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pumpAndSettle();

    final inputFinder = find.byKey(const ValueKey('chat-message-input'));
    final attachFinder = find.byKey(const ValueKey('chat-attach'));

    // 1. 第一次发送在受理后继续挂起运行，模拟后台运行中的会话 1。
    await tester.enterText(inputFinder, '第一次提交');
    await tester.pump();
    await tester.tap(find.byType(ChatSendButton));
    await pumpUntil(
      tester,
      () => recorder.sends.length == 1,
      reason: '等待第一次提交进入 controller.send',
    );
    final send1 = recorder.sends[0];
    // 受理前防连点锁生效。
    expect(
      tester.widget<ChatSendButton>(find.byType(ChatSendButton)).onPressed,
      isNull,
    );
    expect(tester.widget<IconButton>(attachFinder).onPressed, isNull);

    // 触发 onAccepted：释放受理锁，此时 send1 仍未结束。
    send1.onAccepted?.call();
    await tester.pump();
    expect(tester.widget<IconButton>(attachFinder).onPressed, isNotNull);

    // 2. 在 send1 仍在运行时发起第二次提交，但暂停在受理前。
    await tester.enterText(inputFinder, '第二次提交');
    await tester.pump();
    expect(
      tester.widget<ChatSendButton>(find.byType(ChatSendButton)).onPressed,
      isNotNull,
    );
    await tester.tap(find.byType(ChatSendButton));
    await pumpUntil(
      tester,
      () => recorder.sends.length == 2,
      reason: '等待第二次提交进入 controller.send',
    );
    final send2 = recorder.sends[1];
    expect(
      tester.widget<ChatSendButton>(find.byType(ChatSendButton)).onPressed,
      isNull,
    );
    expect(tester.widget<IconButton>(attachFinder).onPressed, isNull);

    // 让 send1 先结束（触发 send1 的 finally）：绝不能提前清掉 send2 的受理锁。
    send1.finish.complete();
    await tester.pump();
    expect(
      tester.widget<ChatSendButton>(find.byType(ChatSendButton)).onPressed,
      isNull,
    );
    expect(tester.widget<IconButton>(attachFinder).onPressed, isNull);

    // send2 受理并完成：锁恢复释放。
    send2.onAccepted?.call();
    send2.finish.complete();
    await tester.pump();
    expect(tester.widget<IconButton>(attachFinder).onPressed, isNotNull);

    // 3. 前置失败边界：send 在受理前抛出 Failure，错误提示展示且草稿保留、按钮立刻恢复可重试。
    recorder.nextFailureBeforeAccept = const OperationFailure('前置校验失败');
    await tester.enterText(inputFinder, '待重试消息');
    await tester.pump();
    await tester.tap(find.byType(ChatSendButton));
    await pumpUntil(
      tester,
      () => find.text('前置校验失败').evaluate().isNotEmpty,
      reason: '等待前置失败提示 SnackBar 出现',
    );
    await _pumpFrames(tester, count: 4);

    expect(find.text('前置校验失败'), findsOneWidget);
    final editable = tester.widget<EditableText>(find.byType(EditableText));
    expect(editable.controller.text, '待重试消息');
    expect(
      tester.widget<ChatSendButton>(find.byType(ChatSendButton)).onPressed,
      isNotNull,
    );

    // 收起底部提示后再次点击，应可正常发起提交。
    ScaffoldMessenger.of(tester.element(find.byType(ChatInputBar)))
        .hideCurrentSnackBar();
    await tester.pumpAndSettle();
    await tester.tap(find.byType(ChatSendButton));
    await pumpUntil(
      tester,
      () => recorder.sends.length == 3,
      reason: '前置失败恢复后再次点击应成功触发发送',
    );
    recorder.sends[2].onAccepted?.call();
    recorder.sends[2].finish.complete();
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
