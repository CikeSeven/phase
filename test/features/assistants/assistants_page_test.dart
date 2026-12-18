import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/widgets/app_scaffold.dart';
import 'package:phase/core/widgets/app_dropdown.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/assistant.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/memory_entry.dart';
import 'package:phase/data/models/personalization.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/personalization_repository.dart';
import 'package:phase/data/repositories/skill_repository.dart';
import 'package:phase/features/assistants/assistant_edit_page.dart';
import 'package:phase/features/assistants/assistant_picker_sheet.dart';
import 'package:phase/features/assistants/assistants_page.dart';
import 'package:phase/features/chat/active_conversation.dart';
import 'package:phase/features/chat/chat_empty_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/async_test_helpers.dart';
import '../../support/fake_secure_storage.dart';

import 'package:phase/core/widgets/icons/icons.dart';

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

  /// 预置一个带系统提示词与默认模型的助手。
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
              builder: (context, state) => const AssistantEditPage(),
            ),
            GoRoute(
              path: ':id',
              builder: (context, state) =>
                  AssistantEditPage(assistantId: state.pathParameters['id']),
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

  /// 收尾：拆组件树 → 关容器 → 关库（drift 的流清理计时器需要这一步）。
  Future<void> closeHost(
    WidgetTester tester,
    ProviderContainer container,
  ) async {
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
    await closeDatabaseInWidgetTest(tester, db);
  }

  Future<void> scrollEditTo(WidgetTester tester, Finder finder) async {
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
            of: find.byKey(const ValueKey('assistant-edit-scroll')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
  }

  testWidgets('列出真实助手：名称、系统提示词状态与默认模型，并标记当前', (tester) async {
    await seedAssistant();
    final emptyAssistant = await seedAssistant(name: '空白助手', prompt: '');
    final seeded = await seedAssistant(
      name: '写作助手',
      prompt: '',
      selection: const ModelSelection(
        profileId: 'p1',
        modelId: 'deepseek-chat',
      ),
    );
    final host = await pumpHost(tester);

    expect(find.text('代码助手'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('assistant-a-代码助手')),
        matching: find.text('默认模型：跟随当前选择'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(ValueKey('assistant-${emptyAssistant.id}')),
        matching: find.text('还没有系统提示词'),
      ),
      findsOneWidget,
    );
    expect(find.text('默认模型：deepseek-chat'), findsOneWidget);
    // 列表里第一个助手是当前助手（内置默认排在更前，这里只有一个「当前」）。
    expect(
      find.byKey(const ValueKey('assistant-current-badge')),
      findsOneWidget,
    );
    expect(find.byKey(ValueKey('assistant-${seeded.id}')), findsOneWidget);

    await closeHost(tester, host.container);
  });

  testWidgets('点击助手进入编辑页，新建入口打开空白编辑页', (tester) async {
    await seedAssistant();
    final host = await pumpHost(tester);

    await tester.tap(find.byKey(const ValueKey('assistant-a-代码助手')));
    await tester.pumpAndSettle();
    expect(find.byType(AssistantEditPage), findsOneWidget);
    final topBar = find.byType(AppTopBar);
    expect(
      find.descendant(of: topBar, matching: find.text('代码助手')),
      findsOneWidget,
    );
    final saveAction = find.descendant(
      of: topBar,
      matching: find.byKey(const ValueKey('save-assistant')),
    );
    expect(saveAction.hitTestable(), findsOneWidget);
    expect(tester.widget<IconButton>(saveAction).tooltip, '保存助手');
    expect(tester.getSize(saveAction).shortestSide, greaterThanOrEqualTo(48));
    expect(
      tester.widget<AppScaffold>(find.byType(AppScaffold)).bottomBar,
      isNull,
    );
    await scrollEditTo(tester, find.byKey(const ValueKey('delete-assistant')));
    expect(find.byKey(const ValueKey('delete-assistant')), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('add-assistant')));
    await tester.pumpAndSettle();
    expect(find.text('新建助手'), findsOneWidget);
    expect(find.byKey(const ValueKey('delete-assistant')), findsNothing);
    expect(find.byKey(const ValueKey('save-assistant')), findsOneWidget);

    await closeHost(tester, host.container);
  });

  testWidgets('默认相月可编辑和保存，改名后再次打开仍没有删除入口', (tester) async {
    final host = await pumpHost(tester);
    final row = find.byKey(const ValueKey('assistant-$defaultAssistantId'));
    expect(find.text('相月'), findsOneWidget);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('delete-assistant')), findsNothing);
    expect(find.byTooltip('保存助手').hitTestable(), findsOneWidget);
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
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('delete-assistant')), findsNothing);
    expect(find.byTooltip('保存助手').hitTestable(), findsOneWidget);
    await closeHost(tester, host.container);
  });

  testWidgets('窄屏与大字号下列表与底部入口可用', (tester) async {
    await seedAssistant(
      name: '很长很长的助手名称用于验证窄屏省略',
      prompt: '这是一段很长的系统提示词，用于验证两行省略不会溢出，也不会把卡片撑破。',
    );
    final host = await pumpHost(tester, size: const Size(320, 760), scale: 2);

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('add-assistant')), findsOneWidget);
    expect(find.byQiaoyueIcon(QiaoyueIcons.add), findsWidgets);

    await closeHost(tester, host.container);
  });

  testWidgets('自建同名相月保留删除入口，取消不删除，确认后列表更新', (tester) async {
    final assistant = await seedAssistant(name: '相月');
    final host = await pumpHost(tester);

    await tester.tap(find.byKey(ValueKey('assistant-${assistant.id}')));
    await tester.pumpAndSettle();
    final deleteRow = find.byKey(const ValueKey('delete-assistant'));
    await scrollEditTo(tester, deleteRow);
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

    // 回到列表：该助手已不在列表里（内置默认助手仍在）。
    expect(find.byKey(ValueKey('assistant-${assistant.id}')), findsNothing);
    expect(find.text('相月'), findsOneWidget);
    expect(find.byType(AppScaffold), findsOneWidget);

    await closeHost(tester, host.container);
  });

  Future<void> ensureMemorySectionExpanded(WidgetTester tester) async {
    if (find
        .byKey(const ValueKey('assistant-memory-access-scope'))
        .evaluate()
        .isEmpty) {
      final header = find.byKey(const ValueKey('assistant-section-memory'));
      await scrollEditTo(tester, header);
      await tester.tap(header);
      await tester.pumpAndSettle();
    }
  }

  Future<void> ensureCapabilitiesSectionExpanded(WidgetTester tester) async {
    if (find
        .byKey(const ValueKey('assistant-ui-perception-override'))
        .evaluate()
        .isEmpty) {
      final header = find.byKey(
        const ValueKey('assistant-section-capabilities'),
      );
      await scrollEditTo(tester, header);
      await tester.tap(header);
      await tester.pumpAndSettle();
    }
  }

  Future<void> ensureAdvancedSectionExpanded(WidgetTester tester) async {
    if (find.byKey(const ValueKey('assistant-prompt')).evaluate().isEmpty) {
      final header = find.byKey(const ValueKey('assistant-section-advanced'));
      await scrollEditTo(tester, header);
      await tester.tap(header);
      await tester.pumpAndSettle();
    }
  }

  Future<void> selectDropdownOption(
    WidgetTester tester,
    Finder dropdown,
    String label,
  ) async {
    await scrollEditTo(tester, dropdown);
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(MenuItemButton, label).last);
    await tester.pumpAndSettle();
  }

  Future<void> changeMemoryScope(WidgetTester tester, String label) async {
    await ensureMemorySectionExpanded(tester);
    await selectDropdownOption(
      tester,
      find.byKey(const ValueKey('assistant-memory-access-scope')),
      label,
    );
  }

  String currentMemoryReadScopeValue(WidgetTester tester) => tester
      .widget<AppDropdown<String>>(
        find.byKey(const ValueKey('assistant-memory-access-scope')),
      )
      .value;

  testWidgets('助手记忆范围编辑取消不保存，确认后保存且支持启用项目记忆范围', (tester) async {
    final assistant = await seedAssistant();
    final host = await pumpHost(tester);
    await tester.tap(find.byKey(ValueKey('assistant-${assistant.id}')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('tool-policy-write_file')), findsNothing);
    expect(find.text('历史详情读取'), findsNothing);
    expect(find.text('记忆写入'), findsNothing);
    await changeMemoryScope(tester, '仅当前助手');
    expect(
      (await AssistantRepository(db).getById(assistant.id))!.memoryScope,
      MemoryScope.disabled,
    );
    await tester.pageBack();
    await tester.pumpAndSettle();
    // 有未保存改动时返回先确认放弃。
    expect(find.text('放弃未保存的更改？'), findsOneWidget);
    await tester.tap(
      find.descendant(of: find.byType(Dialog), matching: find.text('放弃')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('assistant-${assistant.id}')));
    await tester.pumpAndSettle();
    await ensureMemorySectionExpanded(tester);
    expect(currentMemoryReadScopeValue(tester), MemoryAccessScope.none.name);
    expect(find.byKey(const ValueKey('tool-policy-write_file')), findsNothing);
    expect(find.text('历史详情读取'), findsNothing);
    expect(find.text('记忆写入'), findsNothing);
    await changeMemoryScope(tester, '助手、项目与全局');
    await tester.tap(find.byKey(const ValueKey('save-assistant')));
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
    await tester.tap(find.byKey(ValueKey('assistant-${assistant.id}')));
    await tester.pumpAndSettle();
    await ensureMemorySectionExpanded(tester);
    expect(
      currentMemoryReadScopeValue(tester),
      MemoryAccessScope.assistantProjectAndGlobal.name,
    );
    await closeHost(tester, host.container);
  });

  testWidgets('助手记忆范围保存失败保留草稿，修复存储后可重试', (tester) async {
    final assistant = await seedAssistant();
    final host = await pumpHost(tester);
    await tester.tap(find.byKey(ValueKey('assistant-${assistant.id}')));
    await tester.pumpAndSettle();
    await changeMemoryScope(tester, '当前助手与全局');
    await db.customStatement(
      "CREATE TRIGGER reject_policy BEFORE UPDATE ON assistants BEGIN SELECT RAISE(ABORT, 'test failure'); END",
    );
    await tester.tap(find.byKey(const ValueKey('save-assistant')));
    await tester.pumpAndSettle();
    expect(find.byType(AssistantEditPage), findsOneWidget);
    expect(
      currentMemoryReadScopeValue(tester),
      MemoryAccessScope.assistantAndGlobal.name,
    );
    expect(
      (await AssistantRepository(db).getById(assistant.id))!.memoryScope,
      MemoryScope.disabled,
    );
    await db.customStatement('DROP TRIGGER reject_policy');
    await tester.tap(find.byKey(const ValueKey('save-assistant')));
    await tester.pumpAndSettle();
    expect(
      (await AssistantRepository(db).getById(assistant.id))!.memoryScope,
      MemoryScope.assistantAndGlobal,
    );
    await closeHost(tester, host.container);
  });

  testWidgets('320dp 两倍字号助手范围可滚动选择，保存仍可达', (tester) async {
    final assistant = await seedAssistant();
    final host = await pumpHost(tester, size: const Size(320, 760), scale: 2);
    await tester.tap(find.byKey(ValueKey('assistant-${assistant.id}')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('tool-policy-write_file')), findsNothing);
    expect(find.text('历史详情读取'), findsNothing);
    expect(find.text('记忆写入'), findsNothing);
    await changeMemoryScope(tester, '仅当前助手');
    expect(tester.takeException(), isNull);
    expect(
      find.byKey(const ValueKey('save-assistant')).hitTestable(),
      findsOneWidget,
    );
    await closeHost(tester, host.container);
  });

  testWidgets('调整记忆范围时保留助手明确关闭的自动整理，同时仍兼容旧版默认关闭迁移', (tester) async {
    final repo = AssistantRepository(db);
    final explicitOff = Assistant(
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
    );
    final legacyDisabled = Assistant(
      id: 'a-legacy-disabled',
      name: '旧版禁用记忆助手',
      systemPrompt: '',
      memoryScope: MemoryScope.disabled,
      createdAt: DateTime(2026, 6, 1),
    );
    await repo.save(explicitOff);
    await repo.save(legacyDisabled);

    final host = await pumpHost(tester);

    // 1. 已保存显式关闭 autoConsolidationEnabled=false 的助手，放开记忆范围后仍保留显式关闭。
    await tester.tap(find.byKey(const ValueKey('assistant-a-explicit-off')));
    await tester.pumpAndSettle();
    await changeMemoryScope(tester, '当前助手与全局');
    await tester.tap(find.byKey(const ValueKey('save-assistant')));
    await tester.pumpAndSettle();
    final savedExplicit = (await repo.getById('a-explicit-off'))!;
    expect(
      savedExplicit.contextPolicy?.memoryReadScope,
      MemoryAccessScope.assistantAndGlobal,
    );
    expect(savedExplicit.contextPolicy?.autoConsolidationEnabled, isFalse);

    // 2. 旧版单列 disabled（contextPolicy == null）放开记忆范围后，解除旧默认值改为继承全局。
    await tester.tap(find.byKey(const ValueKey('assistant-a-legacy-disabled')));
    await tester.pumpAndSettle();
    await changeMemoryScope(tester, '当前助手与全局');
    await tester.tap(find.byKey(const ValueKey('save-assistant')));
    await tester.pumpAndSettle();
    final savedLegacy = (await repo.getById('a-legacy-disabled'))!;
    expect(
      savedLegacy.contextPolicy?.memoryReadScope,
      MemoryAccessScope.assistantAndGlobal,
    );
    expect(savedLegacy.contextPolicy?.autoConsolidationEnabled, isNull);

    await closeHost(tester, host.container);
  });

  testWidgets('仅填名称新建助手默认落库空覆盖并继承全局策略', (tester) async {
    final host = await pumpHost(tester);

    await tester.tap(find.byKey(const ValueKey('add-assistant')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('assistant-name')),
      '纯名新建助手',
    );
    await tester.pumpAndSettle();

    await ensureMemorySectionExpanded(tester);
    expect(currentMemoryReadScopeValue(tester), '__inherit__');
    expect(
      find.byKey(const ValueKey('reset-assistant-context-policy')),
      findsNothing,
    );
    expect(find.text('读取：助手、项目与全局 · 写入：助手、项目与全局'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('save-assistant')));
    await tester.pumpAndSettle();

    final assistants = await AssistantRepository(db).getAssistants();
    final created = assistants.firstWhere((item) => item.name == '纯名新建助手');
    expect(created.contextPolicy, const AssistantContextPolicy());
    expect(created.contextPolicy!.hasAnyOverride, isFalse);
    final effective = resolveEffectiveContextPolicy(
      global: const GlobalPersonalizationSettings(),
      assistantPolicy: created.contextPolicy,
      legacyAssistantMemoryScope: created.memoryScope,
      hasProject: true,
    );
    expect(
      effective.memoryReadScope,
      MemoryAccessScope.assistantProjectAndGlobal,
    );
    expect(
      effective.memoryWriteScope,
      MemoryAccessScope.assistantProjectAndGlobal,
    );

    await closeHost(tester, host.container);
  });

  testWidgets('覆写后点击恢复继承真正清空覆盖，随后修改全局配置实时同步生效（深色墨纸）', (tester) async {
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

    // 1. 覆写读取范围与后台更新方式。
    await changeMemoryScope(tester, '仅当前助手');
    await selectDropdownOption(
      tester,
      find.byKey(const ValueKey('assistant-background-update-mode')),
      '仅按明确要求记住',
    );
    expect(find.text('读取：仅当前助手 · 写入：仅当前助手'), findsOneWidget);
    expect(find.text('后台更新：仅按明确要求记住 · 主会话：写入前确认'), findsOneWidget);

    // 2. 点击「恢复继承」，确认真正清空全部覆盖而非写死默认值。
    final resetButton = find.byKey(
      const ValueKey('reset-assistant-context-policy'),
    );
    await scrollEditTo(tester, resetButton);
    await tester.tap(resetButton);
    await tester.pumpAndSettle();

    expect(resetButton, findsNothing);
    expect(currentMemoryReadScopeValue(tester), '__inherit__');
    expect(
      tester
          .widget<AppDropdown<String>>(
            find.byKey(const ValueKey('assistant-background-update-mode')),
          )
          .value,
      '__inherit__',
    );

    await tester.tap(find.byKey(const ValueKey('save-assistant')));
    await tester.pumpAndSettle();
    final saved = (await AssistantRepository(db).getById(assistant.id))!;
    expect(saved.contextPolicy, const AssistantContextPolicy());
    expect(saved.contextPolicy!.hasAnyOverride, isFalse);

    // 3. 重新打开并修改全局配置，验证继承状态实时同步生效。
    await tester.tap(find.byKey(ValueKey('assistant-${assistant.id}')));
    await tester.pumpAndSettle();
    await ensureMemorySectionExpanded(tester);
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

  testWidgets('旧禁用助手保持禁用不扩权，仅编辑其他字段保存后仍保持关闭', (tester) async {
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

    final beforePolicy = resolveEffectiveContextPolicy(
      global: await PersonalizationRepository(db).load(),
      assistantPolicy: legacy.contextPolicy,
      legacyAssistantMemoryScope: legacy.memoryScope,
      hasProject: true,
    );
    expect(beforePolicy.memoryReadScope, MemoryAccessScope.none);
    expect(beforePolicy.memoryWriteScope, MemoryAccessScope.none);
    expect(beforePolicy.memoryWriteDisabled, isTrue);
    expect(beforePolicy.proactiveInjectionEnabled, isFalse);
    expect(beforePolicy.backgroundUpdateMode, MemoryUpdateMode.explicitOnly);

    final host = await pumpHost(tester);
    await tester.tap(find.byKey(ValueKey('assistant-${legacy.id}')));
    await tester.pumpAndSettle();
    await ensureMemorySectionExpanded(tester);

    expect(currentMemoryReadScopeValue(tester), MemoryAccessScope.none.name);
    expect(find.text('读取：关闭 · 写入：关闭'), findsOneWidget);
    expect(find.text('后台更新：仅按明确要求记住 · 主会话：禁止模型写入'), findsOneWidget);

    // 仅修改名称并保存，不应把旧禁用助手静默扩权为继承全局。
    final nameField = find.byKey(const ValueKey('assistant-name'));
    await scrollEditTo(tester, nameField);
    await tester.enterText(nameField, '旧版禁用助手已改名');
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

  testWidgets('工具与能力分区内界面状态感知开关独立于暂停个性化', (tester) async {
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

    // 1. 全局暂停个性化时，「工具与能力」内的界面状态感知仍继承全局开启且无受限提示。
    await ensureCapabilitiesSectionExpanded(tester);
    final uiDropdown = find.byKey(
      const ValueKey('assistant-ui-perception-override'),
    );
    expect(uiDropdown, findsOneWidget);
    expect(
      find.descendant(of: uiDropdown, matching: find.text('继承全局（开启）')),
      findsOneWidget,
    );
    expect(find.text('受全局扩展设置关闭限制'), findsNothing);

    final pausedGlobalPolicy = resolveEffectiveContextPolicy(
      global: await personalizationRepo.load(),
      assistantPolicy: assistant.contextPolicy,
      legacyAssistantMemoryScope: assistant.memoryScope,
    );
    expect(pausedGlobalPolicy.personalizationEnabled, isFalse);
    expect(pausedGlobalPolicy.uiPerceptionEnabled, isTrue);

    // 2. 助手级暂停个性化同时显式开启界面状态感知：两者相互独立。
    await selectDropdownOption(tester, uiDropdown, '此助手开启');
    await ensureMemorySectionExpanded(tester);
    final moreRow = find.byKey(
      const ValueKey('toggle-assistant-policy-advanced'),
    );
    await scrollEditTo(tester, moreRow);
    await tester.tap(moreRow);
    await tester.pumpAndSettle();
    await selectDropdownOption(
      tester,
      find.byKey(const ValueKey('assistant-personalization-override')),
      '暂停此助手个性化',
    );
    await tester.tap(find.byKey(const ValueKey('save-assistant')));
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

      // 1. AssistantsPage 浅色素绢 320dp 下展示自定义 avatar/bio 及自动归纳 bio。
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

      // 2. 切换深色墨纸并打开 AssistantPickerSheet 验证 avatar 与 bio 展示无溢出。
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

    // 1. 初始默认助手「相月」。
    expect(find.text('向相月提问'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 2. 切换到自定义助手「星河」并在深色墨纸下验证动态更新（无硬编码「向相月提问」）。
    themeMode.value = ThemeMode.dark;
    host.container
        .read(activeConversationProvider.notifier)
        .draftAssistant(custom.id);
    await tester.pumpAndSettle();
    expect(find.text('向星河提问'), findsOneWidget);
    expect(find.text('向相月提问'), findsNothing);
    expect(tester.takeException(), isNull);

    // 3. 改名内置助手并切回，验证不再出现旧硬编码名称。
    final defaultAssistant = (await AssistantRepository(db)
        .getById(defaultAssistantId))!;
    await AssistantRepository(db).save(defaultAssistant.copyWith(name: '清川'));
    host.container
        .read(activeConversationProvider.notifier)
        .draftAssistant(defaultAssistantId);
    await tester.pumpAndSettle();
    expect(find.text('向清川提问'), findsOneWidget);
    expect(find.text('向相月提问'), findsNothing);

    // 4. 显式传入 assistantName 时直接生效。
    host.router.go('/empty?name=临渊');
    await tester.pumpAndSettle();
    expect(find.text('向临渊提问'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await closeHost(tester, host.container);
  });

  testWidgets('浅色素绢与深色墨纸 320dp 窄屏下编辑页全部分组展开与交流风格底板无溢出', (tester) async {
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

    await ensureCapabilitiesSectionExpanded(tester);
    await ensureMemorySectionExpanded(tester);
    final moreRow = find.byKey(
      const ValueKey('toggle-assistant-policy-advanced'),
    );
    await scrollEditTo(tester, moreRow);
    await tester.tap(moreRow);
    await tester.pumpAndSettle();
    await ensureAdvancedSectionExpanded(tester);
    expect(tester.takeException(), isNull);

    // 切换深色墨纸并打开「交流风格覆盖」底板验证无溢出。
    themeMode.value = ThemeMode.dark;
    await tester.pumpAndSettle();
    final styleRow = find.byKey(const ValueKey('assistant-style-override-row'));
    await scrollEditTo(tester, styleRow);
    await tester.tap(styleRow);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('style-override-done')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('style-override-done')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await closeHost(tester, host.container);
  });
}
