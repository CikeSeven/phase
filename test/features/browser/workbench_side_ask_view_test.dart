import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/reasoning_effort.dart';
import 'package:phase/data/models/side_ask.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/side_ask_repository.dart';
import 'package:phase/features/browser/browser_api.g.dart';
import 'package:phase/features/browser/browser_driver.dart';
import 'package:phase/features/browser/workbench/side_ask/side_ask_controller.dart';
import 'package:phase/features/browser/workbench/workbench_controller.dart';
import 'package:phase/features/browser/workbench/workbench_models.dart';
import 'package:phase/features/browser/workbench/workbench_panel.dart';
import 'package:phase/features/chat/model_selection.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/providers/ai_provider.dart';
import 'package:phase/providers/provider_factory.dart';

class _StubBrowserDriver implements BrowserDriver {
  final _events = StreamController<BrowserDriverEvent>.broadcast();

  @override
  Stream<BrowserDriverEvent> get events => _events.stream;

  void dispose() => unawaited(_events.close());

  BrowserResult _ok() =>
      BrowserResult(ok: true, tabs: const [], consoleEntries: const []);

  @override
  Future<BrowserResult> click(
    BrowserClickRequest request,
    RunCancellation cancellation,
  ) async => _ok();

  @override
  Future<BrowserResult> clearData(BrowserClearDataRequest request) async =>
      _ok();

  @override
  Future<BrowserResult> close(BrowserCloseRequest request) async => _ok();

  @override
  Future<BrowserResult> console(BrowserConsoleRequest request) async => _ok();

  @override
  Future<BrowserResult> createTab(BrowserCreateTabRequest request) async =>
      _ok();

  @override
  Future<BrowserResult> download(
    BrowserDownloadRequest request,
    RunCancellation cancellation,
  ) async => _ok();

  @override
  Future<BrowserResult> eval(
    BrowserEvalRequest request,
    RunCancellation cancellation,
  ) async => _ok();

  @override
  Future<BrowserResult> listTabs(String ownerId) async => _ok();

  @override
  Future<BrowserResult> navigate(
    BrowserNavigateRequest request,
    RunCancellation cancellation,
  ) async => _ok();

  @override
  Future<BrowserResult> snapshot(
    BrowserSnapshotRequest request,
    RunCancellation cancellation,
  ) async => _ok();

  @override
  Future<void> releaseOwner(String ownerId) async {}

  @override
  Future<BrowserResult> screenshot(
    BrowserScreenshotRequest request,
    RunCancellation cancellation,
  ) async => _ok();

  @override
  Future<BrowserResult> scroll(
    BrowserScrollRequest request,
    RunCancellation cancellation,
  ) async => _ok();

  @override
  Future<BrowserResult> select(
    BrowserSelectRequest request,
    RunCancellation cancellation,
  ) async => _ok();

  @override
  Future<BrowserResult> selectTab(BrowserTabActionRequest request) async =>
      _ok();

  @override
  Future<BrowserResult> setDesktopMode(BrowserTabActionRequest request) async =>
      _ok();

  @override
  Future<BrowserResult> stopLoading(BrowserTabActionRequest request) async =>
      _ok();

  @override
  Future<BrowserResult> type(
    BrowserTypeRequest request,
    RunCancellation cancellation,
  ) async => _ok();

  @override
  Future<BrowserResult> upload(
    BrowserUploadRequest request,
    RunCancellation cancellation,
  ) async => _ok();

  @override
  Future<BrowserResult> wait(
    BrowserWaitRequest request,
    RunCancellation cancellation,
  ) async => _ok();
}

class _StubKeyStorage implements SecureKeyStorage {
  @override
  Future<void> delete(String profileId) async {}

  @override
  Future<void> deleteMcp(String credentialRef) async {}

  @override
  Future<void> deleteWebSearch(String providerId) async {}

  @override
  Future<String?> read(String profileId) async => 'sk-side-ask';

  @override
  Future<String?> readMcp(String credentialRef) async => null;

  @override
  Future<String?> readWebSearch(String providerId) async => null;

  @override
  Future<void> write(String profileId, String apiKey) async {}

  @override
  Future<void> writeMcp(String credentialRef, String value) async {}

  @override
  Future<void> writeWebSearch(String providerId, String apiKey) async {}
}

class _FixedModelSelection extends ModelSelection {
  _FixedModelSelection(this._value);

  final ChatModelSelection? _value;

  @override
  Future<ChatModelSelection?> build() async => _value;
}

class _StubAiProvider implements AiProvider {
  _StubAiProvider(this._streamBuilder);

  final Stream<ChatChunk> Function(ChatRequest request) _streamBuilder;

  @override
  ApiProtocol get protocol => ApiProtocol.openaiCompletions;

  @override
  Future<List<ProfileModel>> listModels() async => const [];

  @override
  Stream<ChatChunk> streamChat(ChatRequest request) => _streamBuilder(request);
}

ChatModelSelection _selection() => ChatModelSelection(
  profile: ProviderProfile(
    id: 'p1',
    name: 'Test',
    protocol: ApiProtocol.openaiCompletions,
    baseUrl: 'https://example.invalid/v1',
    requiresKey: true,
    defaultModel: 'gpt-test',
    createdAt: DateTime(2026, 12, 8),
  ),
  model: 'gpt-test',
  supportsReasoning: false,
  supportsImages: false,
  supportsTools: false,
  effort: ReasoningEffort.off,
);

class _StubConversationRepository implements ConversationRepository {
  @override
  Future<ConversationThread?> getThread(String conversationId) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late AppDatabase db;
  late ConversationRepository conversations;
  late SideAskRepository sideAsks;
  late _StubBrowserDriver driver;

  Future<void> seedConversation(String id, String title) async {
    final now = DateTime(2026, 12, 8, 12, 0);
    await db
        .into(db.conversations)
        .insert(
          ConversationsCompanion.insert(
            id: id,
            title: title,
            createdAt: now,
            updatedAt: now,
          ),
        );
  }

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    conversations = _StubConversationRepository();
    sideAsks = SideAskRepository(db);
    driver = _StubBrowserDriver();
  });

  tearDown(() async {
    driver.dispose();
    await db.close();
  });

  for (final dark in [false, true]) {
    testWidgets('工作台首页与空白浏览器页展示浏览器/文件管理/侧问三入口，无旧文案（dark=$dark）', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await seedConversation('conv-home', '项目方案');
      final container = ProviderContainer(
        overrides: [
          browserDriverProvider.overrideWithValue(driver),
          appDatabaseProvider.overrideWith((_) async => db),
          conversationRepositoryProvider.overrideWith(
            (_) async => conversations,
          ),
          sideAskRepositoryProvider.overrideWith((_) async => sideAsks),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: dark ? AppTheme.dark() : AppTheme.light(),
            home: WorkbenchPanel(
              ownerId: 'conv-home',
              conversationTitle: '项目方案',
              onCollapse: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 首页直接呈现三入口，不再展示旧「内置浏览器 / 点击上方地址栏...」文案
      expect(find.byKey(const ValueKey('workbench-launcher')), findsOneWidget);
      expect(find.text('内置浏览器'), findsNothing);
      expect(find.textContaining('点击上方地址栏'), findsNothing);
      expect(find.text('浏览器'), findsOneWidget);
      expect(find.text('文件管理'), findsOneWidget);
      expect(find.text('侧问'), findsOneWidget);

      // 点击「浏览器」新建浏览器标签并直接激活地址栏；失焦后空白页同样呈现三入口
      await tester.tap(
        find.byKey(const ValueKey('workbench-launcher-browser')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('workbench-address-text-field')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('workbench-launcher')), findsOneWidget);
      expect(find.textContaining('点击上方地址栏'), findsNothing);

      // 在空白浏览器页点击「侧问」应原位替换空白标签，不残留空「新标签页」
      await tester.tap(
        find.byKey(const ValueKey('workbench-launcher-sideask')),
      );
      await tester.pumpAndSettle();
      final tabs = container
          .read(workbenchControllerProvider)['conv-home']!
          .tabs;
      expect(tabs, hasLength(1));
      expect(tabs.single.kind, WorkbenchTabKind.sideAsk);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('新建侧问未发送消息时展示当前会话侧问列表，可打开历史、返回列表、发起新追问并删除', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await seedConversation('conv-1', '宋词研究');
    await seedConversation('conv-2', '其他会话');

    final t1 = await sideAsks.createThread(
      conversationId: 'conv-1',
      title: '东坡词风演变',
      lastPreview: '早年豪放、晚年旷达。',
    );
    await sideAsks.insertMessage(
      threadId: t1.id,
      role: SideAskRole.user,
      content: '苏轼词风如何演变？',
    );
    await sideAsks.insertMessage(
      threadId: t1.id,
      role: SideAskRole.assistant,
      content: '早年豪放、晚年旷达。',
    );
    final t2 = await sideAsks.createThread(
      conversationId: 'conv-1',
      title: '词牌与平仄关系',
      lastPreview: '每个词牌规定字数、句式与平仄。',
    );
    await sideAsks.createThread(
      conversationId: 'conv-2',
      title: '其他会话专属侧问',
      lastPreview: '不应出现在 conv1 列表',
    );

    final provider = _StubAiProvider((request) async* {
      yield const PartStart(partId: 't1', kind: PartKind.text);
      yield const TextDelta(partId: 't1', text: '辛弃疾代表作包括《青玉案·元夕》。');
      yield const ResponseEnd(complete: true);
    });

    final container = ProviderContainer(
      overrides: [
        browserDriverProvider.overrideWithValue(driver),
        appDatabaseProvider.overrideWith((_) async => db),
        conversationRepositoryProvider.overrideWith((_) async => conversations),
        sideAskRepositoryProvider.overrideWith((_) async => sideAsks),
        secureKeyStorageProvider.overrideWithValue(_StubKeyStorage()),
        aiProviderFactoryProvider.overrideWithValue((_, _) => provider),
        modelSelectionProvider.overrideWith(
          () => _FixedModelSelection(_selection()),
        ),
      ],
    );
    addTearDown(container.dispose);

    var nestedBackBlocked = false;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: WorkbenchPanel(
              ownerId: 'conv-1',
              conversationTitle: '宋词研究',
              onNestedBackChanged: (v) => nestedBackBlocked = v,
              onCollapse: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 从工作台入口点击「侧问」进入新建侧问（未发送消息）
    await tester.tap(find.byKey(const ValueKey('workbench-launcher-sideask')));
    await tester.pumpAndSettle();

    // 仅展示当前会话（conv1）的侧问列表，不串入 conv2
    expect(
      find.byKey(const ValueKey('workbench-sideask-history-list')),
      findsOneWidget,
    );
    expect(find.text('当前会话的侧问'), findsOneWidget);
    expect(find.text('2 条'), findsOneWidget);
    expect(find.text('东坡词风演变'), findsOneWidget);
    expect(find.text('词牌与平仄关系'), findsOneWidget);
    expect(find.text('其他会话专属侧问'), findsNothing);

    // 点选历史侧问后该标签绑定至 t1，不注册局部返回、不展示退回列表箭头
    await tester.tap(find.byKey(ValueKey('sideask-history-${t1.id}')));
    await tester.pumpAndSettle();
    expect(find.text('苏轼词风如何演变？'), findsOneWidget);
    expect(find.text('早年豪放、晚年旷达。'), findsOneWidget);
    expect(nestedBackBlocked, isFalse);
    expect(
      find.byKey(const ValueKey('workbench-sideask-back-list')),
      findsNothing,
    );

    // 按系统返回不会解绑退回侧问列表，该标签依然绑定 t1
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      container
          .read(workbenchControllerProvider)['conv-1']!
          .activeTab!
          .sideAskThreadId,
      t1.id,
    );
    expect(
      find.byKey(const ValueKey('workbench-sideask-history-list')),
      findsNothing,
    );

    // 点顶栏「新建侧问」另开一个新侧问标签（保留原 t1 标签不动），新标签展示侧问列表
    await tester.tap(find.byKey(const ValueKey('workbench-sideask-new')));
    await tester.pumpAndSettle();
    expect(
      container.read(workbenchControllerProvider)['conv-1']!.tabs,
      hasLength(2),
    );
    expect(
      find.byKey(const ValueKey('workbench-sideask-history-list')),
      findsOneWidget,
    );

    // 在新侧问标签直接发送一条新问题，立即绑定至新线程并收到流式回复
    await tester.enterText(
      find.byKey(const ValueKey('workbench-sideask-input')),
      '辛弃疾有哪些代表作？',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('workbench-sideask-send')));
    await tester.pump();

    final boundId = container
        .read(workbenchControllerProvider)['conv-1']!
        .activeTab!
        .sideAskThreadId;
    expect(boundId, isNotNull);
    expect(boundId, isNot(t1.id));
    await container
        .read(sideAskControllerProvider.notifier)
        .waitForIdle(boundId!);
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byKey(ValueKey('workbench-sideask-messages-$boundId')),
        matching: find.text('辛弃疾有哪些代表作？'),
      ),
      findsOneWidget,
    );
    expect(find.text('辛弃疾代表作包括《青玉案·元夕》。'), findsOneWidget);

    // 提问后按系统返回同样不再退回侧问列表，该标签持续绑定新侧问会话
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      container
          .read(workbenchControllerProvider)['conv-1']!
          .activeTab!
          .sideAskThreadId,
      boundId,
    );
    expect(
      find.byKey(const ValueKey('workbench-sideask-history-list')),
      findsNothing,
    );

    // 再另开一个侧问标签查看列表，现为 3 条，删除 t2 后剩余 2 条
    await tester.tap(find.byKey(const ValueKey('workbench-sideask-new')));
    await tester.pumpAndSettle();
    expect(find.text('3 条'), findsOneWidget);

    await tester.tap(find.byKey(ValueKey('sideask-delete-${t2.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('sideask-confirm-delete')));
    await tester.pumpAndSettle();
    expect(find.text('2 条'), findsOneWidget);
    expect(find.text('词牌与平仄关系'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('侧问拉起键盘后输入框跟随键盘顶缘上移，收起键盘后恢复原位', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await seedConversation('conv-kb', '键盘跟随测试');
    final container = ProviderContainer(
      overrides: [
        browserDriverProvider.overrideWithValue(driver),
        appDatabaseProvider.overrideWith((_) async => db),
        conversationRepositoryProvider.overrideWith((_) async => conversations),
        sideAskRepositoryProvider.overrideWith((_) async => sideAsks),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: WorkbenchPanel(
            ownerId: 'conv-kb',
            conversationTitle: '键盘跟随测试',
            onCollapse: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('workbench-launcher-sideask')));
    await tester.pumpAndSettle();

    final composerFinder = find.byKey(
      const ValueKey('workbench-sideask-composer'),
    );
    final beforeBottom = tester.getRect(composerFinder).bottom;
    expect(beforeBottom, greaterThan(700));

    // 拉起 300dp 输入法后，侧问输入框应跟随贴齐键盘上方，不被遮挡
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    final afterBottom = tester.getRect(composerFinder).bottom;
    expect(afterBottom, lessThanOrEqualTo(844 - 300));
    expect(beforeBottom - afterBottom, greaterThan(200));

    // 收起输入法后恢复到底部标签栏上方
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pumpAndSettle();
    expect(tester.getRect(composerFinder).bottom, closeTo(beforeBottom, 0.5));
    expect(tester.takeException(), isNull);
  });
}
