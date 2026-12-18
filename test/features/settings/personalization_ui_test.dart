import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/model_catalog_cache.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/memory_consolidation.dart';
import 'package:phase/data/models/memory_entry.dart';
import 'package:phase/data/models/memory_vector_codec.dart';
import 'package:phase/data/models/model_catalog.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/personalization.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/token_usage.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/memory_consolidation_repository.dart';
import 'package:phase/data/repositories/memory_governance.dart';
import 'package:phase/data/repositories/memory_repository.dart';
import 'package:phase/data/repositories/personalization_repository.dart';
import 'package:phase/data/repositories/provider_profile_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/chat/context/awareness/context_awareness_models.dart';
import 'package:phase/features/chat/context/chat_context_coordinator.dart';
import 'package:phase/features/chat/context/context_budget_governance.dart';
import 'package:phase/features/chat/context/context_debug_sheet.dart';
import 'package:phase/features/chat/context/context_preview.dart';
import 'package:phase/features/memory/dreaming/dreaming_scheduler.dart';
import 'package:phase/features/memory/memory_consolidation_job_detail_sheet.dart';
import 'package:phase/features/memory/memory_embedding_service.dart';
import 'package:phase/features/settings/model_routing_controller.dart';
import 'package:phase/features/settings/personalization_advanced_sheet.dart';
import 'package:phase/features/settings/personalization_page.dart';
import 'package:phase/providers/embedding_provider.dart';
import 'package:phase/providers/provider_factory.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/async_test_helpers.dart';
import '../../support/fake_secure_storage.dart';

Future<void> _settleDb(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.pump();
    await tester.runAsync(
      () async => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
  }
  await tester.pumpAndSettle();
}

Future<void> _scrollIn(
  WidgetTester tester,
  Finder target, {
  required Key scrollableContainerKey,
  double delta = 220,
}) async {
  final scrollable = find
      .descendant(
        of: find.byKey(scrollableContainerKey),
        matching: find.byType(Scrollable),
      )
      .first;
  await tester.scrollUntilVisible(target, delta, scrollable: scrollable);
  await tester.pumpAndSettle();
}

class _ControllableEmbeddingProvider implements EmbeddingProvider {
  _ControllableEmbeddingProvider({required this.profile});

  final ProviderProfile profile;
  bool holdNext = false;
  CancelToken? lastHeldCancelToken;
  Completer<EmbeddingBatchResult>? heldCompleter;
  int callCount = 0;

  @override
  ApiProtocol get protocol => profile.protocol;

  @override
  bool get isSupported => true;

  @override
  String modelKeyFor({required String modelId, int? outputDimension}) =>
      'fake-emb:${profile.id}:$modelId:${outputDimension ?? 'default'}';

  @override
  Future<EmbeddingBatchResult> embed(
    EmbeddingRequest request, {
    CancelToken? cancelToken,
  }) {
    callCount++;
    final key = modelKeyFor(
      modelId: request.modelId,
      outputDimension: request.outputDimension,
    );
    if (holdNext) {
      holdNext = false;
      lastHeldCancelToken = cancelToken;
      final completer = Completer<EmbeddingBatchResult>();
      heldCompleter = completer;
      return completer.future;
    }
    return Future.value(
      EmbeddingBatchResult(
        vectors: [
          for (var i = 0; i < request.inputs.length; i++) const [0.6, 0.8, 0.0],
        ],
        dimension: 3,
        modelKey: key,
        responseModelId: request.modelId,
      ),
    );
  }
}

void main() {
  for (final (size, dark) in [
    (const Size(360, 800), false),
    (const Size(320, 740), true),
  ]) {
    testWidgets(
      '个性化极简 5 块首页移除旧档案与感知开关，支持一键切换自动更新与暂停保留 $size ${dark ? '深色' : '浅色'}',
      (tester) async {
        final dir = Directory.systemTemp.createTempSync('phase_pers_ui');
        final db = openAppDatabase(
          path: p.join(dir.path, 'phase.sqlite'),
          hexKey: '0123456789abcdef' * 4,
          background: false,
        );
        addTearDown(() async {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });

        await tester.runAsync(() async {
          await PersonalizationRepository(db).save(
            const GlobalPersonalizationSettings(
              dreaming: DreamingConfig(
                updateMode: MemoryUpdateMode.confirmBeforeUpdate,
                migratedFromBlockedAutoWrite: true,
              ),
            ),
          );
          await MemoryRepository(db)
              .add(content: '保留已有长期记忆', topic: '核心事实', locked: true);
        });

        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(tester.view.reset);

        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWith((ref) => prefs),
            appDatabaseProvider.overrideWith((ref) => db),
            secureKeyStorageProvider.overrideWith(
              (ref) => SecureKeyStorage(FakeSecureStorage()),
            ),
            modelCatalogProvider.overrideWith(
              (ref) async => ModelCatalog.empty,
            ),
          ],
        );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              darkTheme: AppTheme.dark(),
              themeMode: dark ? ThemeMode.dark : ThemeMode.light,
              home: const PersonalizationPage(),
            ),
          ),
        );
        await _settleDb(tester);

        // 1. 断言 5 块极简首页结构齐全，且旧 6 项档案表单与 3 项感知开关已移除。
        expect(find.text('个性化'), findsOneWidget);
        expect(find.text('暂停个性化'), findsOneWidget);
        expect(find.text('自定义指令与风格'), findsOneWidget);
        expect(find.text('长期记忆与历史聊天'), findsOneWidget);
        expect(find.text('参考已保存记忆'), findsOneWidget);
        expect(find.text('参考历史聊天'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('personalization-memory-update-mode')),
          findsOneWidget,
        );
        expect(find.text('自动更新'), findsOneWidget);
        expect(find.text('更新前确认'), findsOneWidget);
        expect(find.text('仅明确要求'), findsOneWidget);

        // 旧 6 项档案表单、旧主开关文案与 3 项独立感知开关不再出现在个性化首页。
        expect(find.text('启用个性化'), findsNothing);
        expect(
          find.byKey(const ValueKey('personalization-nickname')),
          findsNothing,
        );
        expect(find.text('称呼'), findsNothing);
        expect(find.text('职业/身份'), findsNothing);
        expect(find.text('所在地'), findsNothing);
        expect(find.text('常用时区'), findsNothing);
        expect(find.text('关于我'), findsNothing);
        expect(find.text('补充资料'), findsNothing);
        expect(find.text('项目资料感知'), findsNothing);
        expect(find.text('设备环境感知'), findsNothing);
        expect(find.text('界面状态感知'), findsNothing);

        // 2. migratedFromBlockedAutoWrite 一键切回自动更新横幅生效并持久化。
        final migrationBanner = find.byKey(
          const ValueKey('personalization-auto-update-migration-banner'),
        );
        await _scrollIn(
          tester,
          migrationBanner,
          scrollableContainerKey: const ValueKey('personalization-scroll'),
        );
        expect(migrationBanner, findsOneWidget);
        expect(find.text('可一键切回自动更新'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('personalization-switch-auto-update')),
        );
        await _settleDb(tester);

        expect(migrationBanner, findsNothing);
        final afterMigration = await tester.runAsync(
          () => PersonalizationRepository(db).load(),
        );
        expect(
          afterMigration!.dreaming.updateMode,
          MemoryUpdateMode.autoUpdate,
        );
        expect(afterMigration.dreaming.migratedFromBlockedAutoWrite, isFalse);

        // 3. 验证「关于你」卡片、「管理记忆」与「高级设置」入口都在首页呈现。
        await _scrollIn(
          tester,
          find.byKey(const ValueKey('personalization-open-advanced')),
          scrollableContainerKey: const ValueKey('personalization-scroll'),
        );
        expect(
          find.byKey(const ValueKey('personalization-about-you-card')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('personalization-open-memories')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('personalization-open-advanced')),
          findsOneWidget,
        );

        // 4. 滚回顶部编辑自定义指令与基础风格，并切换历史聊天与记忆更新方式后保存。
        await _scrollIn(
          tester,
          find.byKey(const ValueKey('personalization-instructions')),
          scrollableContainerKey: const ValueKey('personalization-scroll'),
          delta: -260,
        );
        await tester.enterText(
          find.byKey(const ValueKey('personalization-instructions')),
          '默认用简体中文先给结论',
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('personalization-style-verbosity')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('简洁'));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('save-personalization')));
        await _settleDb(tester);

        final saved = await tester.runAsync(
          () => PersonalizationRepository(db).load(),
        );
        expect(saved!.preferences.customInstructions, '默认用简体中文先给结论');
        expect(saved.preferences.verbosity, ResponseVerbosity.concise);
        expect(saved.personalizationEnabled, isTrue);
        expect(saved.projectContextEnabled, isTrue);
        expect(saved.environmentContextEnabled, isTrue);
        expect(saved.uiPerceptionEnabled, isTrue);

        // 5. 开启「暂停个性化」并保存：仅暂停使用，原有记忆、指令与三项独立感知开关均保留。
        final masterToggle = find.byKey(
          const ValueKey('personalization-master-toggle'),
        );
        await _scrollIn(
          tester,
          masterToggle,
          scrollableContainerKey: const ValueKey('personalization-scroll'),
          delta: -260,
        );
        await tester.tap(masterToggle);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('save-personalization')));
        await _settleDb(tester);

        final paused = await tester.runAsync(
          () => PersonalizationRepository(db).load(),
        );
        final retainedMemories = await tester.runAsync(
          () => MemoryRepository(db).listAll(),
        );
        expect(paused!.personalizationEnabled, isFalse);
        expect(paused.preferences.customInstructions, '默认用简体中文先给结论');
        expect(paused.preferences.verbosity, ResponseVerbosity.concise);
        expect(paused.projectContextEnabled, isTrue);
        expect(paused.environmentContextEnabled, isTrue);
        expect(paused.uiPerceptionEnabled, isTrue);
        expect(retainedMemories!.map((e) => e.content), contains('保留已有长期记忆'));
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(Duration.zero);
        container.dispose();
        await closeDatabaseInWidgetTest(tester, db);
      },
    );
  }

  testWidgets('上下文调试面板展示脱敏装配来源、预算分桶与自动整理统计', (tester) async {
    final dir = Directory.systemTemp.createTempSync('phase_debug_ui');
    final db = openAppDatabase(
      path: p.join(dir.path, 'phase.sqlite'),
      hexKey: '0123456789abcdef' * 4,
      background: false,
    );
    addTearDown(() async {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    final previewDiagnostics = ContextAssemblyDiagnostics(
      assembledAt: DateTime(2026, 6, 1),
      snapshotVersion: 'abc123def456',
      authorizationFingerprint: 'fp-1',
      isTemporarySession: false,
      personalizationEnabled: true,
      isOrdinaryQa: false,
      explicitRecallCue: true,
      isLocalEstimate: true,
      cacheHits: 1,
      budget: const ContextBudgetAllocation(
        effectiveInputWindow: 64000,
        availableRemainingTokens: 32000,
        totalBudgetTokens: 6400,
        usedTokens: 480,
        bucketBudgets: {
          ContextBudgetBucket.profileAndSummary: 1600,
          ContextBudgetBucket.longTermMemory: 2560,
          ContextBudgetBucket.recentConversations: 1280,
          ContextBudgetBucket.projectAndEnvironment: 960,
        },
        bucketUsed: {
          ContextBudgetBucket.profileAndSummary: 120,
          ContextBudgetBucket.longTermMemory: 360,
          ContextBudgetBucket.recentConversations: 0,
          ContextBudgetBucket.projectAndEnvironment: 0,
        },
        borrowedTokens: 0,
      ),
      traces: const [
        ContextTraceItem(
          candidateId: 'summary:global:global',
          sourceKind: ContextSourceKind.userProfileAndSummary,
          bucket: ContextBudgetBucket.profileAndSummary,
          title: '全局记忆摘要',
          version: 's:sum1:v2+local(1r/1p:m1@v2,m2@v1)',
          estimatedTokens: 120,
          relevance: 0.78,
          selected: true,
          reason: '本地增量回退摘要（保留 1 条有效要点，补齐 1 条受影响记忆）',
          metadata: {
            'summaryOrigin': 'localIncrementalFallback',
            'summarySourceLabel': '本地增量回退',
            'sourceEntryIds': ['m1', 'm2'],
          },
        ),
        ContextTraceItem(
          candidateId: 'memory:m1',
          sourceKind: ContextSourceKind.longTermMemory,
          bucket: ContextBudgetBucket.longTermMemory,
          title: '全局记忆（偏好）',
          version: 'm:m1:v2',
          estimatedTokens: 360,
          relevance: 0.91,
          selected: false,
          status: ContextTraceStatus.deduplicated,
          winnerId: 'summary:global:global',
          reason: '来源已包含在已入选的核心信息或个人摘要中，避免跨层重复注入',
          metadata: {
            'sourceEntryIds': ['m1'],
          },
        ),
      ],
      sourceErrors: const {},
      durationMs: 14,
    );
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWith((ref) => db),
        nextTurnContextPreviewProvider('conv-debug').overrideWith(
          (ref) async => NextTurnContextPreview(
            conversationId: 'conv-debug',
            assembledPrompt: null,
            breakdown: const ContextTokenBreakdown(
              dynamicMemoryAndRecallTokens: 480,
              outputAndReasoningReserveTokens: 4096,
            ),
            moduleOrder: const ['system_prompt', 'personalization_snapshot'],
            personalizationDiagnostics: previewDiagnostics,
          ),
        ),
      ],
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(
            body: SingleChildScrollView(
              padding: EdgeInsets.all(16),
              child: ContextDebugPanel(conversationId: 'conv-debug'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('下一轮个性化预览'), findsOneWidget);
    expect(find.text('480 / 6400 token'), findsOneWidget);
    expect(find.text('摘要：本地增量回退'), findsOneWidget);
    expect(find.textContaining('来源 ID：m1, m2'), findsOneWidget);
    expect(find.textContaining('全局记忆（偏好）'), findsOneWidget);
    expect(find.text('胜出：summary:global:global'), findsOneWidget);
    expect(find.text('自动记忆整理'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('context-debug-consolidation-records')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
    await closeDatabaseInWidgetTest(tester, db);
  });

  for (final (size, dark) in [
    (const Size(320, 740), false),
    (const Size(390, 844), true),
  ]) {
    testWidgets(
      '个性化管理记忆与高级设置同步全局整理运行状态，并可查看成功与失败的整理记录详情 $size ${dark ? '深色' : '浅色'}',
      (tester) async {
        final dir = Directory.systemTemp.createTempSync('phase_dream_records');
        final db = openAppDatabase(
          path: p.join(dir.path, 'phase.sqlite'),
          hexKey: '0123456789abcdef' * 4,
          background: false,
        );
        addTearDown(() async {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });

        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(tester.view.reset);

        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();

        final convRepo = ConversationRepository(
          db,
          workspaces: WorkspaceRepository(db, dir),
        );
        final consRepo = MemoryConsolidationRepository(db);
        await tester.runAsync(() async {
          final conv = await convRepo.createConversation(title: '架构讨论');
          final baseTime = DateTime(2026, 12, 18, 12, 0);
          await consRepo.enqueueIfAbsent(
            MemoryConsolidationJob(
              id: 'job-ok',
              idempotencyKey: 'k-ok',
              conversationId: conv.id,
              sourceVersionHash: 'h-ok',
              status: ConsolidationJobStatus.completed,
              messageIds: const ['m1', 'm2'],
              modelId: 'gpt-4o-mini',
              usage: const TokenUsage(promptTokens: 320, outputTokens: 80),
              latencyMs: 640,
              estimatedCostUsd: 0.0012,
              candidateOps: const [
                ConsolidationCandidateOp(
                  id: 'op-1',
                  kind: ConsolidationCandidateOpKind.create,
                  scopeType: MemoryScopeType.global,
                  content: '用户偏好先给结论再展开细节',
                  category: MemoryCategory.preference,
                  reason: '连续多轮要求简洁先给结论',
                  approved: true,
                ),
              ],
              createdAt: baseTime,
              startedAt: baseTime,
              finishedAt: baseTime.add(const Duration(seconds: 2)),
            ),
          );
          await consRepo.enqueueIfAbsent(
            MemoryConsolidationJob(
              id: 'job-fail',
              idempotencyKey: 'k-fail',
              conversationId: conv.id,
              sourceVersionHash: 'h-fail',
              status: ConsolidationJobStatus.failed,
              messageIds: const ['m3'],
              modelId: 'gpt-4o-mini',
              errorMessage: '请求失败：https://api.example.com/v1?api_key=SECRET123 Bearer sk-1234567890abcdef',
              createdAt: baseTime.add(const Duration(minutes: 1)),
              startedAt: baseTime.add(const Duration(minutes: 1)),
              finishedAt: baseTime.add(const Duration(minutes: 1, seconds: 1)),
            ),
          );
        });

        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWith((ref) => prefs),
            appDatabaseProvider.overrideWith((ref) => db),
            conversationRepositoryProvider.overrideWith(
              (ref) async => convRepo,
            ),
            secureKeyStorageProvider.overrideWith(
              (ref) => SecureKeyStorage(FakeSecureStorage()),
            ),
            modelCatalogProvider.overrideWith(
              (ref) async => ModelCatalog.empty,
            ),
          ],
        );
        // 模拟离开页面前已触发的全局整理仍在运行。
        container.read(dreamingRunActivityProvider.notifier).begin();

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              darkTheme: AppTheme.dark(),
              themeMode: dark ? ThemeMode.dark : ThemeMode.light,
              home: const PersonalizationPage(),
            ),
          ),
        );
        // 有循环加载指示器，使用固定泵帧避免 pumpAndSettle 超时。
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }

        // 首页「管理记忆」入口同步展示「整理中」状态。
        final openMemories = find.byKey(
          const ValueKey('personalization-open-memories'),
        );
        await tester.scrollUntilVisible(
          openMemories,
          260,
          scrollable: find
              .descendant(
                of: find.byKey(const ValueKey('personalization-scroll')),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(find.text('整理中'), findsOneWidget);

        // 进入「高级设置」查看运行按钮与整理记录详情。
        final openAdvanced = find.byKey(
          const ValueKey('personalization-open-advanced'),
        );
        await tester.scrollUntilVisible(
          openAdvanced,
          260,
          scrollable: find
              .descendant(
                of: find.byKey(const ValueKey('personalization-scroll')),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.tap(openAdvanced);
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }

        final runButton = find.byKey(
          const ValueKey('personalization-run-dreaming-now'),
        );
        await tester.scrollUntilVisible(
          runButton,
          300,
          scrollable: find
              .descendant(
                of: find.byKey(
                  const ValueKey('personalization-advanced-scroll'),
                ),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(find.text('正在整理…'), findsOneWidget);

        // 点击「整理记录」进入列表底板。
        await tester.tap(
          find.byKey(const ValueKey('personalization-dreaming-records')),
        );
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(find.text('整理记录'), findsWidgets);
        expect(
          find.byKey(const ValueKey('consolidation-job-job-ok')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('consolidation-job-job-fail')),
          findsOneWidget,
        );

        // 点击失败任务查看详情，确认脱敏后的错误原因完整展示。
        await tester.tap(
          find.byKey(const ValueKey('consolidation-job-job-fail')),
        );
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(find.text('整理记录详情'), findsOneWidget);
        expect(find.textContaining('SECRET123'), findsNothing);
        expect(find.textContaining('sk-1234567890abcdef'), findsNothing);
        expect(
          find.textContaining('https://api.example.com/v1?…'),
          findsWidgets,
        );
        await tester.scrollUntilVisible(
          find.text('未完成原因'),
          200,
          scrollable: find.byType(Scrollable).last,
        );
        expect(find.text('未完成原因'), findsOneWidget);

        // 返回列表再点击成功任务，查看产出记忆操作详情。
        Navigator.of(tester.element(find.text('整理记录详情'))).pop();
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        await tester.tap(
          find.byKey(const ValueKey('consolidation-job-job-ok')),
        );
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(find.text('输入 320 · 输出 80'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('用户偏好先给结论再展开细节'),
          200,
          scrollable: find.byType(Scrollable).last,
        );
        expect(find.text('用户偏好先给结论再展开细节'), findsOneWidget);
        expect(find.text('已写入'), findsOneWidget);

        // 结束全局运行状态，确认高级设置内按钮恢复「立即整理」。
        container.read(dreamingRunActivityProvider.notifier).end();
        Navigator.of(tester.element(find.text('整理记录详情'))).pop();
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        Navigator.of(
          tester.element(
            find.byKey(const ValueKey('consolidation-job-job-ok')),
          ),
        ).pop();
        await tester.pumpAndSettle();
        expect(find.text('立即整理'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(Duration.zero);
        container.dispose();
        await closeDatabaseInWidgetTest(tester, db);
      },
    );
  }

  for (final (size, dark) in [
    (const Size(360, 800), false),
    (const Size(320, 740), true),
  ]) {
    testWidgets('关于你卡片支持单来源直改、锁定切换与删除撤销，并同步更新摘要 $size ${dark ? '深色' : '浅色'}', (
      tester,
    ) async {
      final dir = Directory.systemTemp.createTempSync('phase_about_single');
      final db = openAppDatabase(
        path: p.join(dir.path, 'phase.sqlite'),
        hexKey: '0123456789abcdef' * 4,
        background: false,
      );
      addTearDown(() async {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });

      final memRepo = MemoryRepository(db);
      late MemoryEntry entry;
      await tester.runAsync(() async {
        entry = await memRepo.add(
          content: '常用称呼是小林',
          topic: '称呼',
          category: MemoryCategory.fact,
        );
      });

      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWith((ref) => prefs),
          appDatabaseProvider.overrideWith((ref) => db),
          secureKeyStorageProvider.overrideWith(
            (ref) => SecureKeyStorage(FakeSecureStorage()),
          ),
          modelCatalogProvider.overrideWith((ref) async => ModelCatalog.empty),
        ],
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            darkTheme: AppTheme.dark(),
            themeMode: dark ? ThemeMode.dark : ThemeMode.light,
            home: const PersonalizationPage(),
          ),
        ),
      );
      await _settleDb(tester);

      final itemRow = find.byKey(ValueKey('about-you-item-${entry.id}'));
      await _scrollIn(
        tester,
        itemRow,
        scrollableContainerKey: const ValueKey('personalization-scroll'),
      );
      expect(find.text('常用称呼是小林'), findsOneWidget);

      // 1. 行内快捷锁定切换。
      await tester.tap(find.byKey(ValueKey('about-you-lock-${entry.id}')));
      await _settleDb(tester);

      final lockedEntry = await tester.runAsync(
        () => memRepo.getById(entry.id),
      );
      expect(lockedEntry!.locked, isTrue);
      expect(find.text('已锁定'), findsOneWidget);

      // 2. 单来源要点直接修改正文并自动重建摘要。
      await tester.tap(itemRow);
      await _settleDb(tester);
      expect(find.text('编辑要点'), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('about-you-single-content')),
        '常用称呼是小陈',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('about-you-single-save')));
      await _settleDb(tester);

      final updated = await tester.runAsync(() => memRepo.getById(entry.id));
      final summaryAfterEdit = await tester.runAsync(
        () => memRepo.getValidSummary(scopeType: MemoryScopeType.global),
      );
      expect(updated!.content, '常用称呼是小陈');
      expect(updated.locked, isTrue);
      expect(summaryAfterEdit, isNotNull);
      expect(summaryAfterEdit!.content, contains('常用称呼是小陈'));
      expect(find.text('常用称呼是小陈'), findsOneWidget);

      // 3. 删除并经由 SnackBar「撤销」恢复原条目与锁定状态。
      await tester.tap(itemRow);
      await _settleDb(tester);
      await tester.tap(find.byKey(const ValueKey('about-you-single-delete')));
      await tester.pumpAndSettle();
      expect(find.text('删除这条记忆？'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '删除'));
      await _settleDb(tester);

      expect(await tester.runAsync(() => memRepo.getById(entry.id)), isNull);
      expect(find.text('暂无个人要点'), findsOneWidget);

      final undoAction = find.widgetWithText(SnackBarAction, '撤销');
      expect(undoAction, findsOneWidget);
      await tester.tap(undoAction);
      await _settleDb(tester);

      final restored = await tester.runAsync(() => memRepo.getById(entry.id));
      expect(restored, isNotNull);
      expect(restored!.content, '常用称呼是小陈');
      expect(restored.locked, isTrue);
      expect(find.text('常用称呼是小陈'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await closeDatabaseInWidgetTest(tester, db);
    });

    testWidgets(
      '关于你多来源要点先选目标事实，仅改勾选项不改写未选项且重建后保留手改 $size ${dark ? '深色' : '浅色'}',
      (tester) async {
        final dir = Directory.systemTemp.createTempSync('phase_about_multi');
        final db = openAppDatabase(
          path: p.join(dir.path, 'phase.sqlite'),
          hexKey: '0123456789abcdef' * 4,
          background: false,
        );
        addTearDown(() async {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });

        final memRepo = MemoryRepository(db);
        late MemoryEntry s1;
        late MemoryEntry s2;
        await tester.runAsync(() async {
          s1 = await memRepo.add(
            content: '日常问答保持简短直接',
            topic: '回复风格',
            category: MemoryCategory.preference,
          );
          s2 = await memRepo.add(
            content: '架构评审时需要详细展开利弊',
            topic: '回复风格',
            category: MemoryCategory.preference,
            locked: true,
          );
          await memRepo.saveSummary(
            scopeType: MemoryScopeType.global,
            content: '- [回复风格] 日常简短、架构评审详细',
            sourceEntries: [s1, s2],
            structuredItems: [
              MemorySummaryItem(
                id: 'multi-style',
                topic: '回复风格',
                text: '日常简短、架构评审详细',
                condition: '按场景切换',
                sourceEntryIds: [s1.id, s2.id],
                sourceRevisions: {s1.id: s1.revision, s2.id: s2.revision},
              ),
            ],
            sourceModel: 'test-model',
          );
        });

        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(tester.view.reset);

        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWith((ref) => prefs),
            appDatabaseProvider.overrideWith((ref) => db),
            secureKeyStorageProvider.overrideWith(
              (ref) => SecureKeyStorage(FakeSecureStorage()),
            ),
            modelCatalogProvider.overrideWith(
              (ref) async => ModelCatalog.empty,
            ),
          ],
        );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              darkTheme: AppTheme.dark(),
              themeMode: dark ? ThemeMode.dark : ThemeMode.light,
              home: const PersonalizationPage(),
            ),
          ),
        );
        await _settleDb(tester);

        final multiItem = find.byKey(
          const ValueKey('about-you-item-multi-style'),
        );
        await _scrollIn(
          tester,
          multiItem,
          scrollableContainerKey: const ValueKey('personalization-scroll'),
        );
        expect(find.text('日常简短、架构评审详细'), findsOneWidget);
        expect(find.text('适用：按场景切换'), findsOneWidget);
        expect(find.text('部分锁定'), findsOneWidget);
        expect(find.text('2 条来源'), findsOneWidget);

        // 打开多来源编辑底板：未勾选前保存按钮禁用。
        await tester.tap(multiItem);
        await _settleDb(tester);
        expect(find.text('选择要修改的来源'), findsOneWidget);
        expect(find.text('已勾选 0 条'), findsOneWidget);
        final submitBtn = tester.widget<FilledButton>(
          find.byKey(const ValueKey('about-you-multi-submit')),
        );
        expect(submitBtn.onPressed, isNull);

        // 仅勾选 s1 并修改其正文，保持 s2 未勾选。
        final s1Card = find.byKey(ValueKey('about-you-source-${s1.id}'));
        final s2Card = find.byKey(ValueKey('about-you-source-${s2.id}'));
        expect(s1Card, findsOneWidget);
        expect(s2Card, findsOneWidget);

        await tester.tap(find.text('日常问答保持简短直接'));
        await tester.pumpAndSettle();
        expect(find.text('已勾选 1 条'), findsOneWidget);

        final s1Field = find.descendant(
          of: s1Card,
          matching: find.byType(TextField),
        );
        expect(s1Field, findsOneWidget);
        expect(
          find.descendant(of: s2Card, matching: find.byType(TextField)),
          findsNothing,
        );

        await tester.enterText(s1Field, '日常问答先给 3 点要点');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('about-you-multi-submit')));
        await _settleDb(tester);

        // 校验仅 s1 被更新，未勾选的 s2 原文、版本与锁定状态保持不变。
        final s1After = await tester.runAsync(() => memRepo.getById(s1.id));
        final s2After = await tester.runAsync(() => memRepo.getById(s2.id));
        expect(s1After!.content, '日常问答先给 3 点要点');
        expect(s1After.revision, s1.revision + 1);
        expect(s2After!.content, '架构评审时需要详细展开利弊');
        expect(s2After.revision, s2.revision);
        expect(s2After.locked, isTrue);

        // 手动点击「重建摘要」，重建后仍保留手改与未选项原文。
        final rebuildBtn = find.byKey(
          const ValueKey('about-you-rebuild-summary'),
        );
        await _scrollIn(
          tester,
          rebuildBtn,
          scrollableContainerKey: const ValueKey('personalization-scroll'),
          delta: -180,
        );
        await tester.tap(rebuildBtn);
        await _settleDb(tester);

        final rebuilt = await tester.runAsync(
          () => memRepo.getValidSummary(scopeType: MemoryScopeType.global),
        );
        expect(rebuilt, isNotNull);
        expect(rebuilt!.content, contains('日常问答先给 3 点要点'));
        expect(rebuilt.content, contains('架构评审时需要详细展开利弊'));
        expect(find.text('日常问答先给 3 点要点'), findsOneWidget);
        expect(find.text('架构评审时需要详细展开利弊'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(Duration.zero);
        container.dispose();
        await closeDatabaseInWidgetTest(tester, db);
      },
    );

    testWidgets(
      '高级设置不含向量模型选择器直达模型路由，首次出站授权披露并支持撤销使缓存与在途失效 $size ${dark ? '深色' : '浅色'}',
      (tester) async {
        final dir = Directory.systemTemp.createTempSync('phase_emb_auth_ui');
        final db = openAppDatabase(
          path: p.join(dir.path, 'phase.sqlite'),
          hexKey: '0123456789abcdef' * 4,
          background: false,
        );
        addTearDown(() async {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });

        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(tester.view.reset);

        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final fakeKeys = SecureKeyStorage(FakeSecureStorage());
        final profileRepo = ProviderProfileRepository(db, fakeKeys);
        final memRepo = MemoryRepository(db);
        final persRepo = PersonalizationRepository(db);

        late ProviderProfile profile;
        late _ControllableEmbeddingProvider fakeEmbProvider;
        await tester.runAsync(() async {
          profile = await profileRepo.createProfile(
            name: 'OpenAI 兼容',
            baseUrl: 'https://api.openai.com/v1?api_key=SECRET_URL_KEY',
            protocol: ApiProtocol.openaiCompletions,
            requiresKey: false,
            models: const [
              ProfileModel(id: 'text-embedding-3-small', enabled: true),
            ],
            defaultModel: 'text-embedding-3-small',
          );
          fakeEmbProvider = _ControllableEmbeddingProvider(profile: profile);
          final modelKey = fakeEmbProvider.modelKeyFor(
            modelId: 'text-embedding-3-small',
          );
          // 1 条已索引记忆（用于触发查询缓存命中路径）+ 2 条缺失向量的历史记忆（验证回填缺失条数=2）。
          final indexedContent = '已有向量的检索锚点记忆';
          await memRepo.add(
            content: indexedContent,
            topic: '锚点',
            embedding: const [0.6, 0.8, 0.0],
            embeddingModelKey: modelKey,
            embeddingDim: 3,
            embeddingContentHash: computeMemoryEmbeddingContentHash(
              content: indexedContent,
              topic: '锚点',
            ),
          );
          await memRepo.add(content: '第一条待回填的历史偏好记忆', topic: '偏好');
          await memRepo.add(content: '第二条待回填的项目事实记忆', topic: '项目');
          await persRepo.save(
            const GlobalPersonalizationSettings(semanticHybridEnabled: false),
          );
        });

        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWith((ref) => prefs),
            appDatabaseProvider.overrideWith((ref) => db),
            secureKeyStorageProvider.overrideWith((ref) => fakeKeys),
            modelCatalogProvider.overrideWith(
              (ref) async => ModelCatalog.empty,
            ),
            embeddingProviderFactoryProvider.overrideWith(
              (ref) =>
                  (p, apiKey) => fakeEmbProvider,
            ),
          ],
        );

        await tester.runAsync(() async {
          await container
              .read(modelRoutingControllerProvider.notifier)
              .setMemoryEmbedding(
                selection: ModelSelection(
                  profileId: profile.id,
                  modelId: 'text-embedding-3-small',
                ),
              );
        });

        final router = GoRouter(
          initialLocation: '/',
          routes: [
            GoRoute(path: '/', builder: (_, _) => const PersonalizationPage()),
            GoRoute(
              path: '/settings/model-routing',
              builder: (_, _) => const Scaffold(
                body: Center(child: Text('MODEL_ROUTING_PAGE')),
              ),
            ),
          ],
        );
        addTearDown(router.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(
              theme: AppTheme.light(),
              darkTheme: AppTheme.dark(),
              themeMode: dark ? ThemeMode.dark : ThemeMode.light,
              routerConfig: router,
            ),
          ),
        );
        await _settleDb(tester);

        // 进入高级设置。
        final openAdvanced = find.byKey(
          const ValueKey('personalization-open-advanced'),
        );
        await _scrollIn(
          tester,
          openAdvanced,
          scrollableContainerKey: const ValueKey('personalization-scroll'),
        );
        await tester.tap(openAdvanced);
        await _settleDb(tester);

        // 1. 高级设置内不放向量模型选择器，提供直达 `/settings/model-routing` 的入口。
        final routingRow = find.byKey(
          const ValueKey('personalization-open-model-routing'),
        );
        await _scrollIn(
          tester,
          routingRow,
          scrollableContainerKey: const ValueKey(
            'personalization-advanced-scroll',
          ),
        );
        expect(find.text('选择向量模型'), findsNothing);
        expect(find.text('记忆向量模型'), findsNothing);
        expect(find.text('OpenAI 兼容 · text-embedding-3-small'), findsOneWidget);

        await tester.tap(routingRow);
        await tester.pumpAndSettle();
        expect(find.text('MODEL_ROUTING_PAGE'), findsOneWidget);
        router.pop();
        await _settleDb(tester);

        // 2. 首次开启「语义混合检索」弹出向量服务出站授权底板，披露接收方/数据范围/用途与独立历史回填估算。
        final semanticRow = find.byKey(
          const ValueKey('personalization-semantic-hybrid'),
        );
        await _scrollIn(
          tester,
          semanticRow,
          scrollableContainerKey: const ValueKey(
            'personalization-advanced-scroll',
          ),
          delta: -160,
        );
        await tester.tap(semanticRow);
        await _settleDb(tester);

        expect(find.text('向量服务出站授权'), findsOneWidget);
        expect(find.text('接收方与用途'), findsOneWidget);
        expect(find.text('OpenAI 兼容'), findsOneWidget);
        expect(find.textContaining('https://api.openai.com/v1'), findsWidgets);
        expect(find.textContaining('SECRET_URL_KEY'), findsNothing);
        expect(find.textContaining('指纹：'), findsOneWidget);
        expect(find.text('text-embedding-3-small'), findsOneWidget);
        expect(find.text('仅用于语义向量检索'), findsOneWidget);
        expect(find.text('出站数据范围'), findsOneWidget);
        expect(find.text('发送检索查询文本'), findsOneWidget);
        expect(find.text('发送后续新增与修改的记忆'), findsOneWidget);

        // 滚至「历史记忆回填（独立授权）」，确认默认关闭且单独展示缺失条数与参考成本。
        final backfillRow = find.byKey(
          const ValueKey('embedding-auth-backfill'),
        );
        final authSheetScrollable = find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first;
        await tester.scrollUntilVisible(
          backfillRow,
          200,
          scrollable: authSheetScrollable,
        );
        await tester.pumpAndSettle();
        expect(find.text('历史记忆回填（独立授权）'), findsOneWidget);
        expect(
          find.textContaining(RegExp(r'预计回填 2 条 · 约 \d+ token（约 .*\$')),
          findsOneWidget,
        );

        // 主动勾选历史回填并确认授权。
        await tester.tap(backfillRow);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('embedding-auth-confirm')));
        await pumpUntil(
          tester,
          () =>
              find.text('向量服务出站授权').evaluate().isEmpty &&
              find
                  .byKey(const ValueKey('save-personalization-advanced'))
                  .evaluate()
                  .isNotEmpty,
          reason: '等待授权底板关闭并出现高级设置保存按钮',
        );
        await tester.pumpAndSettle();

        // 保存语义混合检索开关并核对持久化授权状态。
        await tester.tap(
          find.byKey(const ValueKey('save-personalization-advanced')),
        );
        await pumpUntil(
          tester,
          () => find
              .byKey(const ValueKey('save-personalization-advanced'))
              .evaluate()
              .isEmpty,
          reason: '等待高级设置保存完成',
        );
        await tester.pumpAndSettle();

        final grantedSettings = await tester.runAsync(() => persRepo.load());
        expect(grantedSettings!.semanticHybridEnabled, isTrue);
        expect(grantedSettings.embeddingAuthorization.authorized, isTrue);
        expect(
          grantedSettings.embeddingAuthorization.allowHistoricalBackfill,
          isTrue,
        );
        expect(grantedSettings.embeddingAuthorization.configVersion, 2);

        // 3. 先触发一次查询填充缓存，再启动一个挂起中的在途向量请求，随后点击「撤销授权」验证联动。
        final embService = container
            .read(memoryEmbeddingServiceProvider)
            .requireValue;
        final policy = resolveEffectiveContextPolicy(global: grantedSettings);
        QueryEmbeddingResult? cachedRes;
        unawaited(
          embService
              .embedQueryForSearch(
                minimalQuery: '锚点偏好查询',
                policy: policy,
                globalSettings: grantedSettings,
                authorizedScopes: const {MemoryScopeType.global},
                timeout: const Duration(seconds: 5),
              )
              .then((res) => cachedRes = res),
        );
        await pumpUntil(
          tester,
          () => cachedRes != null,
          reason: '等待首次查询向量化并写入缓存',
        );
        expect(cachedRes!.isUsable, isTrue);
        expect(embService.cachedQueryCount, 1);

        fakeEmbProvider.holdNext = true;
        QueryEmbeddingResult? lateResult;
        unawaited(
          embService
              .embedQueryForSearch(
                minimalQuery: '待取消的在途向量查询',
                policy: policy,
                globalSettings: grantedSettings,
                authorizedScopes: const {MemoryScopeType.global},
                timeout: const Duration(seconds: 15),
              )
              .then((res) => lateResult = res),
        );
        await pumpUntil(
          tester,
          () => fakeEmbProvider.lastHeldCancelToken != null,
          reason: '等待在途向量请求进入发送阶段',
        );
        expect(fakeEmbProvider.lastHeldCancelToken!.isCancelled, isFalse);

        final revokeBtn = find.byKey(const ValueKey('embedding-auth-revoke'));
        await _scrollIn(
          tester,
          revokeBtn,
          scrollableContainerKey: const ValueKey(
            'personalization-advanced-scroll',
          ),
        );
        await tester.tap(revokeBtn);
        await pumpUntil(
          tester,
          () => find.text('配置出站授权').evaluate().isNotEmpty,
          reason: '等待撤销授权生效并刷新界面',
          timeout: const Duration(seconds: 5),
        );
        await tester.pumpAndSettle();

        final revokedSettings = await tester.runAsync(() => persRepo.load());
        expect(revokedSettings!.embeddingAuthorization.authorized, isFalse);
        expect(revokedSettings.embeddingAuthorization.configVersion, 3);
        expect(embService.cachedQueryCount, 0);
        expect(fakeEmbProvider.lastHeldCancelToken!.isCancelled, isTrue);

        // 即使在途请求的远端响应迟到返回，也不得重新填充查询缓存。
        fakeEmbProvider.heldCompleter!.complete(
          EmbeddingBatchResult(
            vectors: const [
              [0.6, 0.8, 0.0],
            ],
            dimension: 3,
            modelKey: fakeEmbProvider.modelKeyFor(
              modelId: 'text-embedding-3-small',
            ),
          ),
        );
        await pumpUntil(tester, () => lateResult != null, reason: '等待迟到向量响应收口');
        expect(lateResult!.isUsable, isFalse);
        expect(embService.cachedQueryCount, 0);
        expect(find.text('未授权'), findsOneWidget);
        expect(find.text('配置出站授权'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(Duration.zero);
        container.dispose();
        await closeDatabaseInWidgetTest(tester, db);
      },
    );
  }

  for (final dark in [false, true]) {
    testWidgets(
      '窄屏 320dp 2x 字号下高级设置 40/100 候选与失败任务「重试此会话积压」无溢出 ${dark ? '深色' : '浅色'}',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(320, 640);
        addTearDown(tester.view.reset);

        final failedJob = MemoryConsolidationJob(
          id: 'job-failed-narrow-1',
          idempotencyKey: 'idem-failed-1',
          conversationId: 'conv-failed-1',
          scopeSnapshot: const {},
          messageIds: const ['m1', 'm2', 'm3'],
          sourceVersionHash: 'vh-1',
          status: ConsolidationJobStatus.failed,
          errorMessage: '网络超时，稍后将自动重试或可手动触发恢复',
          usage: const TokenUsage(promptTokens: 1200, outputTokens: 280),
          estimatedCostUsd: 0.0012,
          createdAt: DateTime(2026, 12, 18, 10, 0),
          finishedAt: DateTime(2026, 12, 18, 10, 1),
        );

        final container = ProviderContainer(
          overrides: [
            consolidationJobProvider(failedJob.id)
                .overrideWith((_) => Stream.value(failedJob)),
          ],
        );
        addTearDown(container.dispose);

        // 1. 验证失败整理详情底板「重试此会话积压」在 320dp + 2x 字体下浅/深色无 RenderFlex 溢出。
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: dark ? AppTheme.dark() : AppTheme.light(),
              builder: (context, child) => MediaQuery(
                data: const MediaQueryData(
                  size: Size(320, 640),
                  textScaler: TextScaler.linear(2.0),
                ),
                child: child!,
              ),
              home: Scaffold(
                body: Builder(
                  builder: (context) => ElevatedButton(
                    onPressed: () => showMemoryConsolidationJobDetailSheet(
                      context,
                      jobId: failedJob.id,
                      conversationTitle: '超长灰度审批回滚复盘会话标题测试',
                    ),
                    child: const Text('打开详情'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('打开详情'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('整理记录详情'), findsOneWidget);
        expect(find.text('任务状态'), findsOneWidget);
        final retryBtn = find.byKey(
          const ValueKey('consolidation-job-retry-session'),
        );
        await tester.scrollUntilVisible(
          retryBtn,
          160,
          scrollable: find
              .descendant(
                of: find.byType(ListView),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        expect(retryBtn, findsOneWidget);
        expect(find.text('重试此会话积压'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // 2. 验证高级设置页「近期会话候选数」默认 40 与手动上限 100 在 320dp + 2x 字体下无溢出。
        final dir = Directory.systemTemp.createTempSync('phase_adv_narrow');
        final db = openAppDatabase(
          path: p.join(dir.path, 'phase.sqlite'),
          hexKey: '0123456789abcdef' * 4,
          background: false,
        );
        addTearDown(() async {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final advContainer = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWith((_) async => db),
            settingsStorageProvider.overrideWithValue(SettingsStorage(prefs)),
            secureKeyStorageProvider.overrideWithValue(
              SecureKeyStorage(FakeSecureStorage()),
            ),
          ],
        );
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: advContainer,
            child: MaterialApp(
              theme: dark ? AppTheme.dark() : AppTheme.light(),
              home: MediaQuery(
                data: const MediaQueryData(
                  size: Size(320, 640),
                  textScaler: TextScaler.linear(2.0),
                ),
                child: PersonalizationAdvancedPage(
                  initialSettings: const GlobalPersonalizationSettings(),
                  onPersisted: (_) {},
                ),
              ),
            ),
          ),
        );
        await _settleDb(tester);
        final candidateDropdown = find.byKey(
          const ValueKey('personalization-recall-limit'),
        );
        await _scrollIn(
          tester,
          candidateDropdown,
          scrollableContainerKey: const ValueKey(
            'personalization-advanced-scroll',
          ),
        );
        expect(find.text('近期会话候选数'), findsWidgets);
        expect(candidateDropdown, findsOneWidget);
        expect(find.text('40 个'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(Duration.zero);
        advContainer.dispose();
        await closeDatabaseInWidgetTest(tester, db);
      },
    );
  }
}
