import 'dart:async';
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
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/model_catalog.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/repositories/composer_draft_repository.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/provider_profile_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/chat/chat_controller.dart';
import 'package:phase/features/chat/chat_send_button.dart';
import 'package:phase/features/chat/composer_draft_controller.dart';
import 'package:phase/features/chat/message_bubble.dart';
import 'package:phase/features/chat/model_selection.dart';
import 'package:phase/features/commands/command_channel_driver.dart';
import 'package:phase/features/execution/channel_driver.dart';
import 'package:phase/providers/ai_provider.dart';
import 'package:phase/providers/provider_factory.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/async_test_helpers.dart';
import '../../support/fake_channel_driver.dart';
import '../../support/fake_command_channel_driver.dart';
import '../../support/fake_secure_storage.dart';

const _hexKey =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

class _ReplyProvider implements AiProvider {
  @override
  ApiProtocol get protocol => ApiProtocol.openaiCompletions;

  @override
  Future<List<ProfileModel>> listModels() async => const [];

  @override
  Stream<ChatChunk> streamChat(ChatRequest request) =>
      Stream<ChatChunk>.fromIterable(const [
        PartStart(partId: 'text-0', kind: PartKind.text),
        TextDelta(partId: 'text-0', text: '收到'),
        PartEnd(
          partId: 'text-0',
          part: TextPart(text: '收到', partId: 'text-0'),
        ),
        ResponseEnd(),
      ]);
}

class _DelayedDraftRepository extends ComposerDraftRepository {
  _DelayedDraftRepository(super.db, this.gate, this.initialDrafts);

  final Completer<void> gate;
  final Map<String, String> initialDrafts;

  @override
  Future<Map<String, String>> loadAll() async {
    await gate.future;
    return initialDrafts;
  }
}

Future<void> _pumpFrames(WidgetTester tester, {int count = 6}) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 40));
  }
}

void main() {
  Future<
    ({
      ProviderContainer container,
      AppDatabase db,
      String? seededConversationId,
      Future<void> Function({bool flushDrafts}) unmountAndClose,
    })
  >
  mountSession(
    WidgetTester tester, {
    required Directory tempDir,
    required SecureKeyStorage keys,
    required SharedPreferences preferences,
    bool seedInitialData = false,
  }) async {
    final db = openAppDatabase(
      path: p.join(tempDir.path, 'phase.sqlite'),
      hexKey: _hexKey,
      background: false,
    );
    String? seededConversationId;
    if (seedInitialData) {
      await tester.runAsync(() async {
        final profile = await ProviderProfileRepository(db, keys).createProfile(
          name: '草稿测试',
          baseUrl: 'https://example.invalid/v1',
          protocol: ApiProtocol.openaiCompletions,
          defaultModel: 'test-model',
          models: const [ProfileModel(id: 'test-model', enabled: true)],
        );
        await keys.write(profile.id, 'test-only');
        final repo = ConversationRepository(
          db,
          workspaces: WorkspaceRepository(db, tempDir),
        );
        final created = await repo.createConversation(title: '已有会话');
        await repo.appendMessage(
          ChatMessage(
            id: 'u-existing',
            conversationId: created.id,
            role: ChatRole.user,
            parts: const [TextPart(text: '历史问题')],
            createdAt: DateTime(2026, 12, 10),
          ),
        );
        seededConversationId = created.id;
      });
    }
    final provider = _ReplyProvider();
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
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const PhaseApp()),
    );
    await pumpUntil(
      tester,
      () => container.read(modelSelectionProvider).value != null,
      reason: '等待模型就绪',
    );
    await _pumpFrames(tester);

    var closed = false;
    Future<void> unmountAndClose({bool flushDrafts = true}) async {
      if (closed) return;
      closed = true;
      if (flushDrafts) {
        var flushed = false;
        unawaited(
          container
              .read(composerDraftControllerProvider.notifier)
              .flushAll()
              .whenComplete(() => flushed = true),
        );
        await pumpUntil(tester, () => flushed, reason: '等待退出前草稿落盘');
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      container.dispose();
      await closeDatabaseInWidgetTest(tester, db);
    }

    addTearDown(unmountAndClose);
    return (
      container: container,
      db: db,
      seededConversationId: seededConversationId,
      unmountAndClose: unmountAndClose,
    );
  }

  testWidgets('未发送文字在新会话与已有会话间独立保留，重启应用后同样恢复，发送后清空原槽位', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);

    final tempDir = Directory.systemTemp.createTempSync('phase_composer_draft');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final keys = SecureKeyStorage(FakeSecureStorage());
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();

    final firstLaunch = await mountSession(
      tester,
      tempDir: tempDir,
      keys: keys,
      preferences: preferences,
      seedInitialData: true,
    );
    final inputFinder = find.byKey(const ValueKey('chat-message-input'));
    String inputText() =>
        tester.widget<TextField>(inputFinder).controller!.text;
    final convId = firstLaunch.seededConversationId!;

    Future<void> openConv(ProviderContainer container, String id) async {
      final opening = container
          .read(chatControllerProvider.notifier)
          .openConversation(id);
      await pumpUntil(
        tester,
        () =>
            container.read(activeConversationProvider).conversationId == id &&
            !container.read(conversationPermissionsProvider).isLoading,
        reason: '等待切换到已有会话',
      );
      await opening;
      await _pumpFrames(tester);
    }

    // 1. 新建会话输入 123。
    await tester.enterText(inputFinder, '123');
    await tester.pump();
    expect(inputText(), '123');

    // 2. 切换到已有会话：输入框清空并输入 234。
    await openConv(firstLaunch.container, convId);
    expect(inputText(), isEmpty);
    await tester.enterText(inputFinder, '234');
    await tester.pump();
    expect(inputText(), '234');

    // 3. 切回新会话：保留 123。
    firstLaunch.container
        .read(chatControllerProvider.notifier)
        .startNewConversation();
    await _pumpFrames(tester);
    expect(inputText(), '123');

    // 4. 再切回已有会话：保留 234。
    await openConv(firstLaunch.container, convId);
    expect(inputText(), '234');

    // 5. 模拟应用退后台（不等待防抖结束，验证生命周期回调立即落盘）并重启：
    // 重新挂载 PhaseApp + 新容器共用同一加密数据库。
    await tester.enterText(inputFinder, '234-bg');
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await pumpUntil(
      tester,
      () async =>
          (await ComposerDraftRepository(firstLaunch.db)
              .loadAll())[composerDraftScopeKeyFor(conversationId: convId)] ==
          '234-bg',
      reason: '应用进入后台后应立即将未发送文字 234-bg 刷入加密库',
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await firstLaunch.unmountAndClose(flushDrafts: false);

    final secondLaunch = await mountSession(
      tester,
      tempDir: tempDir,
      keys: keys,
      preferences: preferences,
    );
    await pumpUntil(
      tester,
      () => inputText() == '123',
      reason: '重启后新会话应自动恢复未发送文字 123',
    );
    expect(
      tester.widget<ChatSendButton>(find.byType(ChatSendButton)).onPressed,
      isNotNull,
    );

    // 切到已有会话，验证 234-bg 同样在重启后保留。
    await openConv(secondLaunch.container, convId);
    expect(inputText(), '234-bg');

    // 6. 编辑历史消息后取消：不能覆盖已有会话原本的未发送草稿 234-bg。
    final userId = tester
        .widgetList<MessageBubble>(find.byType(MessageBubble))
        .firstWhere((b) => b.message.role == ChatRole.user)
        .message
        .id;
    await tester.tap(find.byKey(ValueKey('user-message-bubble-$userId')));
    await _pumpFrames(tester);
    await tester.tap(find.byKey(ValueKey('edit-user-message-$userId')));
    await _pumpFrames(tester);
    expect(inputText(), '历史问题');

    await tester.tap(find.byKey(const ValueKey('chat-cancel-edit')));
    await _pumpFrames(tester);
    expect(inputText(), '234-bg');

    // 7. 切回新会话发送 123：新建会话采纳后，再次点击「新会话」应清空，而已有会话 234-bg 不受影响。
    secondLaunch.container
        .read(chatControllerProvider.notifier)
        .startNewConversation();
    await _pumpFrames(tester);
    expect(inputText(), '123');
    await tester.tap(find.byType(ChatSendButton));
    await pumpUntil(
      tester,
      () => find.text('收到', findRichText: true).evaluate().isNotEmpty,
      reason: '等待新会话首条消息回复完成',
    );
    await _pumpFrames(tester);
    expect(inputText(), isEmpty);

    secondLaunch.container
        .read(chatControllerProvider.notifier)
        .startNewConversation();
    await _pumpFrames(tester);
    expect(inputText(), isEmpty);

    await openConv(secondLaunch.container, convId);
    expect(inputText(), '234-bg');

    // 8. 删除已有会话后同时清理该会话的草稿。
    final deleting = secondLaunch.container
        .read(chatControllerProvider.notifier)
        .deleteConversation(convId);
    await pumpUntil(
      tester,
      () =>
          secondLaunch.container
              .read(activeConversationProvider)
              .conversationId ==
          null,
      reason: '等待删除当前会话并切回新会话',
    );
    await deleting;
    await _pumpFrames(tester);
    var flushedAfterDelete = false;
    unawaited(
      secondLaunch.container
          .read(composerDraftControllerProvider.notifier)
          .flushAll()
          .whenComplete(() => flushedAfterDelete = true),
    );
    await pumpUntil(tester, () => flushedAfterDelete, reason: '等待删除会话后草稿清理落库');
    final remaining = await tester.runAsync(
      () => ComposerDraftRepository(secondLaunch.db).loadAll(),
    );
    expect(
      remaining!.containsKey(composerDraftScopeKeyFor(conversationId: convId)),
      isFalse,
    );
    expect(tester.takeException(), isNull);
  });

  test('冷启动异步恢复晚于用户输入时，不覆盖用户刚输入的新草稿', () async {
    final tempDir = Directory.systemTemp.createTempSync('phase_draft_race');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final db = openAppDatabase(
      path: p.join(tempDir.path, 'phase.sqlite'),
      hexKey: _hexKey,
      background: false,
    );
    addTearDown(db.close);

    final gate = Completer<void>();
    final container = ProviderContainer(
      overrides: [
        composerDraftRepositoryProvider.overrideWith(
          (ref) async => _DelayedDraftRepository(db, gate, {
            'new': '旧草稿',
            'conversation:c1': '会话1旧草稿',
          }),
        ),
      ],
    );
    addTearDown(container.dispose);

    final notifier = container.read(composerDraftControllerProvider.notifier);
    final initFuture = notifier.initialize();
    notifier.updateDraft('new', '刚输入的内容');
    gate.complete();
    await initFuture;

    expect(notifier.draftFor('new'), '刚输入的内容');
    expect(notifier.draftFor('conversation:c1'), '会话1旧草稿');
    await notifier.flushAll();
  });
}
