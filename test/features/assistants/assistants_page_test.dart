import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/widgets/app_scaffold.dart';
import 'package:phase/core/widgets/icons/icons.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/attachment_storage.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/assistant.dart';
import 'package:phase/data/models/memory_consolidation.dart';
import 'package:phase/data/models/memory_entry.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/personalization.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/reasoning_effort.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/memory_consolidation_repository.dart';
import 'package:phase/data/repositories/memory_governance.dart';
import 'package:phase/data/repositories/memory_repository.dart';
import 'package:phase/data/repositories/personalization_repository.dart';
import 'package:phase/data/repositories/provider_profile_repository.dart';
import 'package:phase/data/repositories/skill_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/assistants/assistant_create_page.dart';
import 'package:phase/features/assistants/assistant_detail_page.dart';
import 'package:phase/features/assistants/assistant_memories_page.dart';
import 'package:phase/features/assistants/assistant_memory_policy_page.dart';
import 'package:phase/features/assistants/assistant_picker_sheet.dart';
import 'package:phase/features/assistants/assistant_profile_edit_page.dart';
import 'package:phase/features/assistants/assistants_page.dart';
import 'package:phase/features/chat/active_conversation.dart';
import 'package:phase/features/chat/chat_empty_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/async_test_helpers.dart';
import '../../support/fake_secure_storage.dart';
import '../../support/qiaoyue_icon_finders.dart';

void main() {
  late Directory temp;
  late AppDatabase db;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('phase_assistants');
    // widget 测试的 fake-async 无法驱动后台 isolate：同 isolate 打开加密库。
    db = openAppDatabase(
      path: p.join(temp.path, 'phase.sqlite'),
      hexKey: '0123456789abcdef' * 4,
      background: false,
    );
  });

  tearDown(() async {
    await db.close();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  Future<Assistant> seedAssistant({
    String? id,
    String name = '代码助手',
    String? avatar,
    String bio = '',
    String identity = '',
    String persona = '',
    String prompt = '只回答与代码有关的问题。',
    ModelSelection? selection,
    MemoryScope memoryScope = MemoryScope.disabled,
    AssistantContextPolicy? contextPolicy,
  }) async {
    final repository = AssistantRepository(db);
    final assistant = Assistant(
      id: id ?? 'a-$name',
      name: name,
      avatar: avatar,
      bio: bio,
      identity: identity,
      persona: persona,
      systemPrompt: prompt,
      defaultModelSelection: selection,
      memoryScope: memoryScope,
      contextPolicy: contextPolicy,
      createdAt: DateTime(2026),
    );
    await repository.save(assistant);
    return assistant;
  }

  Future<({ProviderContainer container, GoRouter router})> pumpHost(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    double scale = 1,
    ThemeMode themeMode = ThemeMode.light,
    ValueNotifier<ThemeMode>? themeModeListenable,
    String initialLocation = '/assistants',
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWith((ref) => preferences),
        appDatabaseProvider.overrideWith((ref) => db),
        skillRepositoryProvider.overrideWith(
          (ref) => SkillRepository(db, Directory(p.join(temp.path, 'skills'))),
        ),
        workspaceRepositoryProvider.overrideWith(
          (ref) =>
              WorkspaceRepository(db, Directory(p.join(temp.path, 'linux'))),
        ),
        attachmentStorageProvider.overrideWith(
          (ref) => AttachmentStorage(Directory(p.join(temp.path, 'files'))),
        ),
        secureKeyStorageProvider.overrideWith(
          (ref) => SecureKeyStorage(FakeSecureStorage()),
        ),
      ],
    );
    final router = GoRouter(
      initialLocation: initialLocation,
      routes: [
        GoRoute(
          path: '/assistants',
          builder: (context, state) => const AssistantsPage(),
          routes: [
            GoRoute(
              path: 'new',
              builder: (context, state) => const AssistantCreatePage(),
            ),
            GoRoute(
              path: ':id',
              builder: (context, state) =>
                  AssistantDetailPage(assistantId: state.pathParameters['id']!),
              routes: [
                GoRoute(
                  path: 'memories',
                  builder: (context, state) => AssistantMemoriesPage(
                    assistantId: state.pathParameters['id']!,
                    initialTab: AssistantMemoriesTab.fromName(
                      state.uri.queryParameters['tab'],
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
        GoRoute(
          path: '/picker',
          builder: (context, state) => Scaffold(
            body: Center(
              child: FilledButton(
                key: const ValueKey('open-assistant-picker'),
                onPressed: () => showAssistantPickerSheet(context),
                child: const Text('打开助手选择器'),
              ),
            ),
          ),
        ),
        GoRoute(
          path: '/empty',
          builder: (context, state) => Scaffold(
            body: ChatEmptyState(
              assistantName: state.uri.queryParameters['name'],
            ),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);

    Widget buildApp(ThemeMode mode) => MaterialApp.router(
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: mode,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      routerConfig: router,
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: themeModeListenable == null
            ? buildApp(themeMode)
            : ValueListenableBuilder<ThemeMode>(
                valueListenable: themeModeListenable,
                builder: (_, mode, _) => buildApp(mode),
              ),
      ),
    );
    await tester.pumpAndSettle();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      container.dispose();
      await closeDatabaseInWidgetTest(tester, db);
    });
    return (container: container, router: router);
  }

  Future<void> closeHost(
    WidgetTester tester,
    ProviderContainer container,
  ) async {
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
    await closeDatabaseInWidgetTest(tester, db);
  }

  Future<void> scrollContainerTo(
    WidgetTester tester,
    Key scrollKey,
    Finder finder,
  ) async {
    if (finder.evaluate().isNotEmpty) {
      await Scrollable.ensureVisible(
        tester.element(finder.first),
        alignment: 0.4,
      );
      await tester.pumpAndSettle();
      return;
    }
    await tester.scrollUntilVisible(
      finder,
      160,
      scrollable: find
          .descendant(
            of: find.byKey(scrollKey),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
  }

  Future<void> openMemoryPolicySubpage(WidgetTester tester) async {
    final row = find.byKey(const ValueKey('assistant-open-memory-policy'));
    await scrollContainerTo(
      tester,
      const ValueKey('assistant-detail-scroll'),
      row,
    );
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.byType(AssistantMemoryPolicyPage), findsOneWidget);
  }

  Future<void> pickPolicyOption(
    WidgetTester tester,
    Key rowKey,
    String optionLabel,
  ) async {
    final row = find.byKey(rowKey);
    await scrollContainerTo(
      tester,
      const ValueKey('assistant-memory-policy-scroll'),
      row,
    );
    await tester.tap(row);
    await tester.pumpAndSettle();
    await tester.tap(find.text(optionLabel).last);
    await tester.pumpAndSettle();
  }

  testWidgets('列出真实助手：名称、默认模型、专属记忆条数并标记当前，顶部单入口新建无底部重复按钮', (tester) async {
    final codeAssistant = await seedAssistant();
    final emptyAssistant = await seedAssistant(name: '空白助手', prompt: '');
    final seeded = await seedAssistant(
      name: '写作助手',
      prompt: '',
      selection: const ModelSelection(
        profileId: 'p1',
        modelId: 'deepseek-chat',
      ),
    );
    await MemoryRepository(db).add(
      content: '优先输出带边界注释的 Dart 3 代码',
      scopeType: MemoryScopeType.assistant,
      ownerId: seeded.id,
      assistantId: seeded.id,
    );
    final host = await pumpHost(tester);

    expect(find.text('代码助手'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(ValueKey('assistant-${codeAssistant.id}')),
        matching: find.text('默认模型：跟随当前选择'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(ValueKey('assistant-${emptyAssistant.id}')),
        matching: find.text('默认配置 · 跟随当前模型'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(ValueKey('assistant-${seeded.id}')),
        matching: find.text('默认模型：deepseek-chat · 1 条记忆'),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('assistant-current-badge')),
      findsOneWidget,
    );
    expect(
      tester.widget<AppScaffold>(find.byType(AppScaffold)).bottomBar,
      isNull,
    );
    expect(find.byKey(const ValueKey('add-assistant')), findsOneWidget);

    await closeHost(tester, host.container);
  });

  testWidgets('点击助手进入详情中心页（无未保存条），新建入口打开精简创建页', (tester) async {
    await seedAssistant();
    final host = await pumpHost(tester);

    await tester.tap(find.byKey(const ValueKey('assistant-a-代码助手')));
    await tester.pumpAndSettle();
    expect(find.byType(AssistantDetailPage), findsOneWidget);
    expect(
      tester.widget<AppScaffold>(find.byType(AppScaffold)).bottomBar,
      isNull,
    );
    expect(
      find.byKey(const ValueKey('assistant-open-memories')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('assistant-open-memory-policy')),
      findsOneWidget,
    );
    await scrollContainerTo(
      tester,
      const ValueKey('assistant-detail-scroll'),
      find.byKey(const ValueKey('delete-assistant')),
    );
    expect(find.byKey(const ValueKey('delete-assistant')), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('add-assistant')));
    await tester.pumpAndSettle();
    expect(find.byType(AssistantCreatePage), findsOneWidget);
    expect(find.text('新建助手'), findsOneWidget);
    expect(find.byKey(const ValueKey('delete-assistant')), findsNothing);
    expect(find.byKey(const ValueKey('save-assistant')), findsOneWidget);

    await closeHost(tester, host.container);
  });

  testWidgets('默认相月经身份与人格子页改名保存，再次打开仍无删除入口', (tester) async {
    final host = await pumpHost(tester);
    final row = find.byKey(const ValueKey('assistant-$defaultAssistantId'));
    expect(find.text('相月'), findsOneWidget);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('delete-assistant')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('assistant-profile-row')));
    await tester.pumpAndSettle();
    expect(find.byType(AssistantProfileEditPage), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('assistant-name')),
      '我的助手',
    );
    await tester.tap(find.byKey(const ValueKey('save-assistant')));
    await tester.pumpAndSettle();

    expect(
      (await AssistantRepository(db).getById(defaultAssistantId))!.name,
      '我的助手',
    );
    expect(find.byType(AssistantDetailPage), findsOneWidget);
    expect(find.byKey(const ValueKey('delete-assistant')), findsNothing);
    await closeHost(tester, host.container);
  });

  testWidgets('窄屏与大字号下助手列表、详情中心页与记忆策略子页无溢出且操作可达', (tester) async {
    final assistant = await seedAssistant(
      name: '很长很长的助手名称用于验证窄屏省略与不溢出',
      bio: '这是一段很长的简介文案，用于验证窄屏两倍字号不会产生溢出。',
      prompt: '这是一段很长的系统提示词。',
    );
    final host = await pumpHost(tester, size: const Size(320, 760), scale: 2);

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('add-assistant')), findsOneWidget);
    expect(find.byQiaoyueIcon(QiaoyueIcons.add), findsOneWidget);

    await tester.tap(find.byKey(ValueKey('assistant-${assistant.id}')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await openMemoryPolicySubpage(tester);
    await pickPolicyOption(
      tester,
      const ValueKey('assistant-memory-access-scope'),
      '仅当前助手',
    );
    expect(tester.takeException(), isNull);
    expect(
      find.byKey(const ValueKey('save-memory-policy')).hitTestable(),
      findsOneWidget,
    );

    await closeHost(tester, host.container);
  });

  testWidgets('自建同名相月保留删除入口，取消不删除，确认后回到列表并移除', (tester) async {
    final assistant = await seedAssistant(name: '相月');
    final host = await pumpHost(tester);

    await tester.tap(find.byKey(ValueKey('assistant-${assistant.id}')));
    await tester.pumpAndSettle();
    final deleteRow = find.byKey(const ValueKey('delete-assistant'));
    await scrollContainerTo(
      tester,
      const ValueKey('assistant-detail-scroll'),
      deleteRow,
    );
    await tester.tap(deleteRow);
    await tester.pumpAndSettle();
    expect(find.text('删除助手？'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('cancel-delete-assistant')));
    await tester.pumpAndSettle();
    expect(await AssistantRepository(db).getById(assistant.id), isNotNull);

    await tester.tap(deleteRow);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirm-delete-assistant')));
    await tester.pumpAndSettle();

    expect(find.byKey(ValueKey('assistant-${assistant.id}')), findsNothing);
    expect(find.text('相月'), findsOneWidget);
    await closeHost(tester, host.container);
  });

  testWidgets('记忆策略子页：取消提示放弃且不保存，确认保存并支持项目记忆范围', (tester) async {
    final assistant = await seedAssistant();
    final host = await pumpHost(tester);
    await tester.tap(find.byKey(ValueKey('assistant-${assistant.id}')));
    await tester.pumpAndSettle();

    await openMemoryPolicySubpage(tester);
    await pickPolicyOption(
      tester,
      const ValueKey('assistant-memory-access-scope'),
      '仅当前助手',
    );
    expect(
      (await AssistantRepository(db).getById(assistant.id))!.memoryScope,
      MemoryScope.disabled,
    );

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('放弃未保存的更改？'), findsOneWidget);
    await tester.tap(
      find.descendant(of: find.byType(Dialog), matching: find.text('放弃更改')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(AssistantDetailPage), findsOneWidget);
    expect(
      (await AssistantRepository(db).getById(assistant.id))!.memoryScope,
      MemoryScope.disabled,
    );

    await openMemoryPolicySubpage(tester);
    await pickPolicyOption(
      tester,
      const ValueKey('assistant-memory-access-scope'),
      '助手、项目与全局',
    );
    await tester.tap(find.byKey(const ValueKey('save-memory-policy')));
    await tester.pumpAndSettle();

    final saved = (await AssistantRepository(db).getById(assistant.id))!;
    expect(saved.memoryScope, MemoryScope.assistantAndGlobal);
    expect(
      saved.contextPolicy?.memoryReadScope,
      MemoryAccessScope.assistantProjectAndGlobal,
    );
    expect(
      saved.contextPolicy?.memoryWriteScope,
      MemoryAccessScope.assistantProjectAndGlobal,
    );
    await closeHost(tester, host.container);
  });

  testWidgets('记忆策略保存失败保留草稿，恢复存储后可重试保存', (tester) async {
    final assistant = await seedAssistant();
    final host = await pumpHost(tester);
    await tester.tap(find.byKey(ValueKey('assistant-${assistant.id}')));
    await tester.pumpAndSettle();

    await openMemoryPolicySubpage(tester);
    await pickPolicyOption(
      tester,
      const ValueKey('assistant-memory-access-scope'),
      '当前助手与全局',
    );
    await db.customStatement(
      "CREATE TRIGGER reject_policy BEFORE UPDATE ON assistants BEGIN SELECT RAISE(ABORT, 'test failure'); END",
    );
    await tester.tap(find.byKey(const ValueKey('save-memory-policy')));
    await tester.pumpAndSettle();
    expect(find.byType(AssistantMemoryPolicyPage), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('assistant-memory-access-scope')),
        matching: find.text('当前助手与全局'),
      ),
      findsOneWidget,
    );
    expect(
      (await AssistantRepository(db).getById(assistant.id))!.memoryScope,
      MemoryScope.disabled,
    );

    await db.customStatement('DROP TRIGGER reject_policy');
    await tester.tap(find.byKey(const ValueKey('save-memory-policy')));
    await tester.pumpAndSettle();
    expect(
      (await AssistantRepository(db).getById(assistant.id))!.memoryScope,
      MemoryScope.assistantAndGlobal,
    );
    await closeHost(tester, host.container);
  });

  testWidgets('调整记忆范围保留显式关闭的自动整理，并兼容旧版默认关闭迁移', (tester) async {
    final repo = AssistantRepository(db);
    await repo.save(
      Assistant(
        id: 'a-explicit-off',
        name: '显式关闭整理助手',
        systemPrompt: '',
        memoryScope: MemoryScope.disabled,
        contextPolicy: const AssistantContextPolicy(
          memoryReadScope: MemoryAccessScope.none,
          memoryWriteScope: MemoryAccessScope.none,
          proactiveInjectionEnabled: false,
          autoConsolidationEnabled: false,
        ),
        createdAt: DateTime(2026, 6, 1),
      ),
    );
    await repo.save(
      Assistant(
        id: 'a-legacy-disabled',
        name: '旧版禁用记忆助手',
        systemPrompt: '',
        memoryScope: MemoryScope.disabled,
        createdAt: DateTime(2026, 6, 1),
      ),
    );
    final host = await pumpHost(tester);

    // 1. 显式关闭 autoConsolidationEnabled=false 的助手，放开读取范围后仍保留显式关闭。
    await tester.tap(find.byKey(const ValueKey('assistant-a-explicit-off')));
    await tester.pumpAndSettle();
    await openMemoryPolicySubpage(tester);
    await pickPolicyOption(
      tester,
      const ValueKey('assistant-memory-access-scope'),
      '当前助手与全局',
    );
    await tester.tap(find.byKey(const ValueKey('save-memory-policy')));
    await tester.pumpAndSettle();
    final savedExplicit = (await repo.getById('a-explicit-off'))!;
    expect(
      savedExplicit.contextPolicy?.memoryReadScope,
      MemoryAccessScope.assistantAndGlobal,
    );
    expect(savedExplicit.contextPolicy?.autoConsolidationEnabled, isFalse);

    await tester.pageBack();
    await tester.pumpAndSettle();

    // 2. 旧版单列 disabled（contextPolicy == null）放开记忆范围后解除旧默认值。
    await tester.tap(find.byKey(const ValueKey('assistant-a-legacy-disabled')));
    await tester.pumpAndSettle();
    await openMemoryPolicySubpage(tester);
    await pickPolicyOption(
      tester,
      const ValueKey('assistant-memory-access-scope'),
      '当前助手与全局',
    );
    await tester.tap(find.byKey(const ValueKey('save-memory-policy')));
    await tester.pumpAndSettle();
    final savedLegacy = (await repo.getById('a-legacy-disabled'))!;
    expect(
      savedLegacy.contextPolicy?.memoryReadScope,
      MemoryAccessScope.assistantAndGlobal,
    );
    expect(savedLegacy.contextPolicy?.autoConsolidationEnabled, isNull);

    await closeHost(tester, host.container);
  });

  testWidgets('仅填名称新建助手默认落库空覆盖继承全局，创建后进入助手中心页', (tester) async {
    final host = await pumpHost(tester);

    await tester.tap(find.byKey(const ValueKey('add-assistant')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('assistant-name')),
      '纯名新建助手',
    );
    await tester.tap(find.byKey(const ValueKey('save-assistant')));
    await tester.pumpAndSettle();

    expect(find.byType(AssistantDetailPage), findsOneWidget);
    final assistants = await AssistantRepository(db).getAssistants();
    final created = assistants.firstWhere((item) => item.name == '纯名新建助手');
    expect(created.contextPolicy, const AssistantContextPolicy());
    expect(created.contextPolicy!.hasAnyOverride, isFalse);

    await openMemoryPolicySubpage(tester);
    expect(
      find.byKey(const ValueKey('reset-assistant-context-policy')),
      findsNothing,
    );
    expect(find.text('读取：助手、项目与全局 · 写入：助手、项目与全局'), findsOneWidget);
    await closeHost(tester, host.container);
  });

  testWidgets('覆写后点击恢复继承真正清空覆盖，修改全局配置实时同步生效（深色墨纸）', (tester) async {
    final personalizationRepo = PersonalizationRepository(db);
    await personalizationRepo.save(
      const GlobalPersonalizationSettings(
        memoryReadScope: MemoryAccessScope.assistantProjectAndGlobal,
        memoryWriteScope: MemoryAccessScope.assistantProjectAndGlobal,
        dreaming: DreamingConfig(
          updateMode: MemoryUpdateMode.confirmBeforeUpdate,
        ),
      ),
    );
    final assistant = await seedAssistant(
      id: 'a-inherit-sync',
      name: '同步测试助手',
      prompt: '',
      contextPolicy: const AssistantContextPolicy(),
    );
    final host = await pumpHost(tester, themeMode: ThemeMode.dark);

    await tester.tap(find.byKey(ValueKey('assistant-${assistant.id}')));
    await tester.pumpAndSettle();
    await openMemoryPolicySubpage(tester);

    await pickPolicyOption(
      tester,
      const ValueKey('assistant-memory-access-scope'),
      '仅当前助手',
    );
    await pickPolicyOption(
      tester,
      const ValueKey('assistant-background-update-mode'),
      '仅按明确要求记住',
    );
    expect(find.text('读取：仅当前助手 · 写入：仅当前助手'), findsOneWidget);
    expect(find.text('后台更新：仅按明确要求记住 · 主会话：写入前确认'), findsOneWidget);

    final resetButton = find.byKey(
      const ValueKey('reset-assistant-context-policy'),
    );
    await tester.tap(resetButton);
    await tester.pumpAndSettle();
    expect(resetButton, findsNothing);

    await tester.tap(find.byKey(const ValueKey('save-memory-policy')));
    await tester.pumpAndSettle();
    final saved = (await AssistantRepository(db).getById(assistant.id))!;
    expect(saved.contextPolicy, const AssistantContextPolicy());
    expect(saved.contextPolicy!.hasAnyOverride, isFalse);

    await openMemoryPolicySubpage(tester);
    await personalizationRepo.update(
      (current) => current.copyWith(
        memoryReadScope: MemoryAccessScope.assistantAndGlobal,
        memoryWriteScope: MemoryAccessScope.assistantOnly,
        dreaming: current.dreaming.copyWith(
          updateMode: MemoryUpdateMode.autoUpdate,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('读取：当前助手与全局 · 写入：仅当前助手'), findsOneWidget);
    expect(find.text('后台更新：自动更新 · 主会话：写入前确认'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await closeHost(tester, host.container);
  });

  testWidgets('旧禁用助手仅改名保存不静默扩权，仍保持记忆关闭', (tester) async {
    await PersonalizationRepository(db).save(
      const GlobalPersonalizationSettings(
        memoryEnabled: true,
        memoryReadScope: MemoryAccessScope.assistantProjectAndGlobal,
        memoryWriteScope: MemoryAccessScope.assistantProjectAndGlobal,
        dreaming: DreamingConfig(updateMode: MemoryUpdateMode.autoUpdate),
      ),
    );
    final legacy = await seedAssistant(
      id: 'a-legacy-keep-off',
      name: '旧版禁用助手',
      prompt: '',
      memoryScope: MemoryScope.disabled,
      contextPolicy: null,
    );
    final host = await pumpHost(tester);

    await tester.tap(find.byKey(ValueKey('assistant-${legacy.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('assistant-profile-row')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('assistant-name')),
      '旧版禁用助手已改名',
    );
    await tester.tap(find.byKey(const ValueKey('save-assistant')));
    await tester.pumpAndSettle();

    final saved = (await AssistantRepository(db).getById(legacy.id))!;
    final afterPolicy = resolveEffectiveContextPolicy(
      global: await PersonalizationRepository(db).load(),
      assistantPolicy: saved.contextPolicy,
      legacyAssistantMemoryScope: saved.memoryScope,
      hasProject: true,
    );
    expect(afterPolicy.memoryReadScope, MemoryAccessScope.none);
    expect(afterPolicy.memoryWriteScope, MemoryAccessScope.none);
    expect(afterPolicy.memoryWriteDisabled, isTrue);
    expect(afterPolicy.proactiveInjectionEnabled, isFalse);
    expect(afterPolicy.backgroundUpdateMode, MemoryUpdateMode.explicitOnly);
    await closeHost(tester, host.container);
  });

  testWidgets('能力与扩展内界面状态感知底板独立于暂停个性化，精细策略覆盖可单独暂停此助手个性化', (tester) async {
    final personalizationRepo = PersonalizationRepository(db);
    await personalizationRepo.save(
      const GlobalPersonalizationSettings(
        personalizationEnabled: false,
        uiPerceptionEnabled: true,
      ),
    );
    final assistant = await seedAssistant(
      id: 'a-ui-perception',
      name: '感知独立助手',
      prompt: '',
      contextPolicy: const AssistantContextPolicy(),
    );
    final host = await pumpHost(tester);

    await tester.tap(find.byKey(ValueKey('assistant-${assistant.id}')));
    await tester.pumpAndSettle();

    final uiRow = find.byKey(const ValueKey('assistant-ui-perception-row'));
    await scrollContainerTo(
      tester,
      const ValueKey('assistant-detail-scroll'),
      uiRow,
    );
    expect(
      find.descendant(of: uiRow, matching: find.text('继承全局（开启）')),
      findsOneWidget,
    );
    expect(find.text('受全局扩展设置关闭限制'), findsNothing);

    await tester.tap(uiRow);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('assistant-ui-perception-enabled')),
    );
    await tester.pumpAndSettle();

    await openMemoryPolicySubpage(tester);
    final moreRow = find.byKey(
      const ValueKey('toggle-assistant-policy-advanced'),
    );
    await scrollContainerTo(
      tester,
      const ValueKey('assistant-memory-policy-scroll'),
      moreRow,
    );
    await tester.tap(moreRow);
    await tester.pumpAndSettle();
    await pickPolicyOption(
      tester,
      const ValueKey('assistant-personalization-override'),
      '暂停此助手个性化',
    );
    await tester.tap(find.byKey(const ValueKey('save-memory-policy')));
    await tester.pumpAndSettle();

    final saved = (await AssistantRepository(db).getById(assistant.id))!;
    expect(saved.contextPolicy?.personalizationEnabled, isFalse);
    expect(saved.contextPolicy?.uiPerceptionEnabled, isTrue);

    await personalizationRepo.save(
      const GlobalPersonalizationSettings(
        personalizationEnabled: true,
        uiPerceptionEnabled: true,
      ),
    );
    final resolved = resolveEffectiveContextPolicy(
      global: await personalizationRepo.load(),
      assistantPolicy: saved.contextPolicy,
      legacyAssistantMemoryScope: saved.memoryScope,
    );
    expect(resolved.personalizationEnabled, isFalse);
    expect(resolved.uiPerceptionEnabled, isTrue);
    await closeHost(tester, host.container);
  });

  testWidgets('助手专属记忆页：只展示该助手记忆与待确认建议，支持锁定归属新增与重建摘要（浅/深双主题）', (tester) async {
    final target = await seedAssistant(
      id: 'a-mem-target',
      name: '架构师',
      prompt: '',
      contextPolicy: const AssistantContextPolicy(),
    );
    final other = await seedAssistant(
      id: 'a-mem-other',
      name: '翻译官',
      prompt: '',
      contextPolicy: const AssistantContextPolicy(),
    );
    final memRepo = MemoryRepository(db);
    await memRepo.add(
      content: '全局记忆：不要出现在专属页',
      scopeType: MemoryScopeType.global,
    );
    await memRepo.add(
      content: '翻译官专属：偏好英式拼写',
      scopeType: MemoryScopeType.assistant,
      ownerId: other.id,
      assistantId: other.id,
    );
    await memRepo.add(
      content: '架构师专属：先给分层图再给代码',
      topic: '回答结构',
      scopeType: MemoryScopeType.assistant,
      ownerId: target.id,
      assistantId: target.id,
    );
    await MemoryConsolidationRepository(db).enqueueIfAbsent(
      MemoryConsolidationJob(
        id: 'job-a-pending',
        idempotencyKey: 'k-a-pending',
        conversationId: 'conv-1',
        sourceVersionHash: 'h1',
        status: ConsolidationJobStatus.awaitingApproval,
        messageIds: const ['m1'],
        candidateOps: [
          ConsolidationCandidateOp(
            id: 'op-target',
            kind: ConsolidationCandidateOpKind.create,
            scopeType: MemoryScopeType.assistant,
            ownerId: target.id,
            content: '架构师待审：接口设计优先考虑幂等性',
            category: MemoryCategory.assistantKnowledge,
          ),
          ConsolidationCandidateOp(
            id: 'op-other',
            kind: ConsolidationCandidateOpKind.create,
            scopeType: MemoryScopeType.assistant,
            ownerId: other.id,
            content: '翻译官待审：不该出现在架构师页',
            category: MemoryCategory.assistantKnowledge,
          ),
        ],
        createdAt: DateTime(2026, 12, 18),
      ),
    );

    final themeMode = ValueNotifier<ThemeMode>(ThemeMode.light);
    addTearDown(themeMode.dispose);
    final host = await pumpHost(
      tester,
      size: const Size(360, 800),
      initialLocation: '/assistants/${target.id}',
      themeModeListenable: themeMode,
    );

    // 1. 中心页记忆区显示该助手的实时条数与待确认徽章。
    final memRow = find.byKey(const ValueKey('assistant-open-memories'));
    expect(
      find.descendant(of: memRow, matching: find.text('1 条记忆')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: memRow, matching: find.text('待确认 1')),
      findsOneWidget,
    );

    // 2. 进入助手专属记忆页：只看到该助手条目，绝不混入全局或其他助手。
    await tester.tap(memRow);
    await tester.pumpAndSettle();
    expect(find.byType(AssistantMemoriesPage), findsOneWidget);
    expect(find.text('架构师专属：先给分层图再给代码'), findsOneWidget);
    expect(find.text('全局记忆：不要出现在专属页'), findsNothing);
    expect(find.text('翻译官专属：偏好英式拼写'), findsNothing);

    // 3. 重建该助手摘要并在顶部摘要卡直接展示。
    await tester.tap(find.byKey(const ValueKey('assistant-rebuild-summary')));
    await tester.pumpAndSettle();
    final summary = await memRepo.getValidSummary(
      scopeType: MemoryScopeType.assistant,
      ownerId: target.id,
    );
    expect(summary, isNotNull);
    expect(summary!.content, contains('架构师专属：先给分层图再给代码'));

    // 4. 点右上角 + 添加专属记忆：锁定归属当前助手（不显示范围下拉框），落库归属正确。
    await tester.tap(find.byKey(const ValueKey('assistant-add-memory')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('memory-editor-scope')), findsNothing);
    expect(find.text('归属：助手 · 架构师'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextField, '写入长期偏好或项目事实'),
      '架构师专属：评审先指出数据一致性风险',
    );
    await tester.ensureVisible(find.text('保存'));
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final allAfterAdd = await memRepo.listAll();
    final added = allAfterAdd.firstWhere(
      (e) => e.content == '架构师专属：评审先指出数据一致性风险',
    );
    expect(added.scopeType, MemoryScopeType.assistant);
    expect(added.ownerId, target.id);
    expect(added.assistantId, target.id);

    // 5. 切到深色主题并查看「待确认」与「历史与抑制」：只展示当前助手，且历史页隐藏全局清空副本按钮。
    themeMode.value = ThemeMode.dark;
    await tester.pumpAndSettle();
    await tester.tap(find.text('待确认 (1)'));
    await tester.pumpAndSettle();
    expect(find.text('架构师待审：接口设计优先考虑幂等性'), findsOneWidget);
    expect(find.text('翻译官待审：不该出现在架构师页'), findsNothing);

    await tester.tap(find.text('历史与抑制'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('memory-purge-snapshots')), findsNothing);
    expect(tester.takeException(), isNull);
    await closeHost(tester, host.container);
  });

  testWidgets('助手专属记忆为空且策略关闭时，空态给出调整记忆策略快捷入口', (tester) async {
    final disabledAssistant = await seedAssistant(
      id: 'a-mem-empty-off',
      name: '无记忆助手',
      prompt: '',
      memoryScope: MemoryScope.disabled,
      contextPolicy: null,
    );
    final host = await pumpHost(
      tester,
      initialLocation: '/assistants/${disabledAssistant.id}/memories',
    );

    expect(find.text('还没有专属记忆'), findsOneWidget);
    final policyBtn = find.byKey(const ValueKey('assistant-empty-open-policy'));
    expect(policyBtn, findsOneWidget);
    await tester.tap(policyBtn);
    await tester.pumpAndSettle();
    expect(find.byType(AssistantMemoryPolicyPage), findsOneWidget);
    expect(tester.takeException(), isNull);
    await closeHost(tester, host.container);
  });

  testWidgets(
    'AssistantsPage 与 AssistantPickerSheet 展示自定义 avatar 与 bio（含深色墨纸与 320dp 窄屏）',
    (tester) async {
      final custom = await seedAssistant(
        id: 'a-custom-display',
        name: '星衡',
        avatar: '星印',
        bio: '专注源码架构与边界审阅',
        persona: '这段人格正文不会盖掉手写简介。',
        prompt: '',
        contextPolicy: const AssistantContextPolicy(),
      );
      final derived = await seedAssistant(
        id: 'a-derived-display',
        name: '数据专家',
        avatar: null,
        bio: '',
        persona: '你是资深数据库调优专家。擅长分析慢查询。',
        prompt: '',
        contextPolicy: const AssistantContextPolicy(),
      );

      final themeMode = ValueNotifier<ThemeMode>(ThemeMode.light);
      addTearDown(themeMode.dispose);
      final host = await pumpHost(
        tester,
        size: const Size(320, 760),
        themeModeListenable: themeMode,
      );

      final customRow = find.byKey(ValueKey('assistant-${custom.id}'));
      final derivedRow = find.byKey(ValueKey('assistant-${derived.id}'));
      expect(
        find.descendant(of: customRow, matching: find.text('星印')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: customRow,
          matching: find.textContaining('专注源码架构与边界审阅'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: derivedRow, matching: find.text('数')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: derivedRow,
          matching: find.textContaining('资深数据库调优专家'),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      themeMode.value = ThemeMode.dark;
      host.router.go('/picker');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('open-assistant-picker')));
      await tester.pumpAndSettle();

      final customOption = find.byKey(
        ValueKey('assistant-option-${custom.id}'),
      );
      final derivedOption = find.byKey(
        ValueKey('assistant-option-${derived.id}'),
      );
      expect(
        find.descendant(of: customOption, matching: find.text('星印')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: customOption, matching: find.text('专注源码架构与边界审阅')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: derivedOption, matching: find.text('数')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: derivedOption, matching: find.text('资深数据库调优专家')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await closeHost(tester, host.container);
    },
  );

  testWidgets('ChatEmptyState 按当前助手名称动态显示「向<助手名>提问」（浅/深色 + 320dp 窄屏无溢出）', (
    tester,
  ) async {
    final custom = await seedAssistant(
      id: 'a-star-river',
      name: '星河',
      prompt: '',
      contextPolicy: const AssistantContextPolicy(),
    );
    final themeMode = ValueNotifier<ThemeMode>(ThemeMode.light);
    addTearDown(themeMode.dispose);
    final host = await pumpHost(
      tester,
      size: const Size(320, 760),
      initialLocation: '/empty',
      themeModeListenable: themeMode,
    );

    expect(find.text('向相月提问'), findsOneWidget);
    expect(tester.takeException(), isNull);

    themeMode.value = ThemeMode.dark;
    host.container
        .read(activeConversationProvider.notifier)
        .draftAssistant(custom.id);
    await tester.pumpAndSettle();
    expect(find.text('向星河提问'), findsOneWidget);
    expect(find.text('向相月提问'), findsNothing);
    expect(tester.takeException(), isNull);

    final defaultAssistant = (await AssistantRepository(db)
        .getById(defaultAssistantId))!;
    await AssistantRepository(db).save(defaultAssistant.copyWith(name: '清川'));
    host.container
        .read(activeConversationProvider.notifier)
        .draftAssistant(defaultAssistantId);
    await tester.pumpAndSettle();
    expect(find.text('向清川提问'), findsOneWidget);
    expect(find.text('向相月提问'), findsNothing);

    host.router.go('/empty?name=临渊');
    await tester.pumpAndSettle();
    expect(find.text('向临渊提问'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await closeHost(tester, host.container);
  });

  testWidgets('浅色素绢与深色墨纸 320dp 窄屏下助手详情中心页与交流风格底板无溢出', (tester) async {
    final assistant = await seedAssistant(
      id: 'a-narrow-theme',
      name: '全量布局校验助手',
      avatar: '校',
      bio: '用于核验浅深双主题与窄屏布局',
      persona: '保持简洁清晰，关注边界情况。',
      prompt: '附加规则示例。',
      contextPolicy: const AssistantContextPolicy(),
    );
    final themeMode = ValueNotifier<ThemeMode>(ThemeMode.light);
    addTearDown(themeMode.dispose);
    final host = await pumpHost(
      tester,
      size: const Size(320, 760),
      initialLocation: '/assistants/${assistant.id}',
      themeModeListenable: themeMode,
    );

    expect(tester.takeException(), isNull);

    // 切换深色墨纸并打开「交流风格」底板（位于人设与模型分组）验证无溢出。
    themeMode.value = ThemeMode.dark;
    await tester.pumpAndSettle();
    final styleRow = find.byKey(const ValueKey('assistant-style-override-row'));
    await scrollContainerTo(
      tester,
      const ValueKey('assistant-detail-scroll'),
      styleRow,
    );
    await tester.tap(styleRow);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('style-override-done')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('style-override-done')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await closeHost(tester, host.container);
  });

  testWidgets('助手详情页默认模型仅选择模型，不展示或保存推理等级', (tester) async {
    final profileRepo = ProviderProfileRepository(
      db,
      SecureKeyStorage(FakeSecureStorage()),
    );
    final profile = await profileRepo.createProfile(
      name: '默认网关',
      baseUrl: 'https://example.invalid/v1',
      protocol: ApiProtocol.openaiResponses,
      models: const [
        ProfileModel(id: 'think-a', supportsReasoning: true),
        ProfileModel(id: 'think-b', supportsReasoning: true),
      ],
    );
    // 模拟历史数据残留 reasoningEffort，详情页与重选流程均不得展示或保留它。
    final assistant = await seedAssistant(
      id: 'a-legacy-effort',
      name: '历史模型助手',
      prompt: '',
      selection: ModelSelection(
        profileId: profile.id,
        modelId: 'think-a',
        reasoningEffort: ReasoningEffort.high,
      ),
      contextPolicy: const AssistantContextPolicy(),
    );

    final host = await pumpHost(
      tester,
      initialLocation: '/assistants/${assistant.id}',
    );

    final modelRow = find.byKey(const ValueKey('pick-default-model'));
    expect(
      find.descendant(of: modelRow, matching: find.text('think-a')),
      findsOneWidget,
    );
    expect(find.textContaining('推理'), findsNothing);

    await tester.tap(modelRow);
    await tester.pumpAndSettle();
    expect(find.text('推理等级'), findsNothing);

    final optionB = find.byKey(
      ValueKey('assistant-model-${profile.id}-think-b'),
    );
    await tester.tap(optionB);
    await tester.pumpAndSettle();

    final saved = (await AssistantRepository(db).getById(assistant.id))!;
    expect(saved.defaultModelSelection?.profileId, profile.id);
    expect(saved.defaultModelSelection?.modelId, 'think-b');
    expect(saved.defaultModelSelection?.reasoningEffort, ReasoningEffort.off);
    expect(
      find.descendant(of: modelRow, matching: find.text('think-b')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await closeHost(tester, host.container);
  });

  testWidgets('助手独立对话隐私：新建与详情页可开关落库、恢复继承不清除、浅/深双主题与窄屏大字号无溢出', (tester) async {
    final themeMode = ValueNotifier<ThemeMode>(ThemeMode.light);
    addTearDown(themeMode.dispose);
    final host = await pumpHost(
      tester,
      size: const Size(320, 760),
      scale: 1.4,
      themeModeListenable: themeMode,
    );

    // 1. 新建助手时直接开启「对话隐私」。
    await tester.tap(find.byKey(const ValueKey('add-assistant')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('assistant-name')),
      '私密研究助手',
    );
    final createPrivacyRow = find.byKey(
      const ValueKey('assistant-create-conversation-privacy-row'),
    );
    await scrollContainerTo(
      tester,
      const ValueKey('assistant-create-scroll'),
      createPrivacyRow,
    );
    await tester.tap(createPrivacyRow);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('save-assistant')));
    await tester.pumpAndSettle();

    expect(find.byType(AssistantDetailPage), findsOneWidget);
    final created = (await AssistantRepository(
      db,
    ).getAssistants()).firstWhere((item) => item.name == '私密研究助手');
    expect(created.conversationPrivacyEnabled, isTrue);
    expect(
      find.byKey(const ValueKey('assistant-detail-privacy-badge')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    // 2. 进入「记忆策略」子页可见对话隐私生效摘要；覆写并点击「恢复继承」后，对话隐私仍保持开启。
    await openMemoryPolicySubpage(tester);
    expect(find.text('对话隐私：已开启（仅此助手会话互通）'), findsOneWidget);
    await pickPolicyOption(
      tester,
      const ValueKey('assistant-memory-access-scope'),
      '仅当前助手',
    );
    await tester.tap(
      find.byKey(const ValueKey('reset-assistant-context-policy')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('save-memory-policy')));
    await tester.pumpAndSettle();

    final afterReset = (await AssistantRepository(db).getById(created.id))!;
    expect(afterReset.conversationPrivacyEnabled, isTrue);
    expect(afterReset.contextPolicy, const AssistantContextPolicy());

    // 3. 切深色墨纸并在详情页关闭、再开启「对话隐私」即时持久化。
    themeMode.value = ThemeMode.dark;
    await tester.pumpAndSettle();
    final detailPrivacyRow = find.byKey(
      const ValueKey('assistant-conversation-privacy-row'),
    );
    await scrollContainerTo(
      tester,
      const ValueKey('assistant-detail-scroll'),
      detailPrivacyRow,
    );
    await tester.tap(detailPrivacyRow);
    await tester.pumpAndSettle();
    expect(
      (await AssistantRepository(db).getById(created.id))!
          .conversationPrivacyEnabled,
      isFalse,
    );
    expect(
      find.byKey(const ValueKey('assistant-detail-privacy-badge')),
      findsNothing,
    );

    await tester.tap(detailPrivacyRow);
    await tester.pumpAndSettle();
    expect(
      (await AssistantRepository(db).getById(created.id))!
          .conversationPrivacyEnabled,
      isTrue,
    );
    expect(tester.takeException(), isNull);

    // 3b. 异常路径：持久化失败时保留原状态并给出错误提示，恢复后可正常切换。
    await db.customStatement(
      "CREATE TRIGGER reject_privacy BEFORE UPDATE ON assistants BEGIN SELECT RAISE(ABORT, 'privacy failure'); END",
    );
    await tester.tap(detailPrivacyRow);
    await tester.pumpAndSettle();
    expect(
      (await AssistantRepository(db).getById(created.id))!
          .conversationPrivacyEnabled,
      isTrue,
    );
    expect(find.byType(SnackBar), findsOneWidget);
    await db.customStatement('DROP TRIGGER reject_privacy');

    // 4. 返回助手列表页，可见「对话隐私」副标题摘要且无溢出。
    await tester.pageBack();
    await tester.pumpAndSettle();
    final row = find.byKey(ValueKey('assistant-${created.id}'));
    expect(
      find.descendant(of: row, matching: find.textContaining('对话隐私')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    await closeHost(tester, host.container);
  });
}
