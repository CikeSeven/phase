import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/widgets/app_linear_progress_indicator.dart';
import 'package:phase/core/widgets/app_sheet.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/model_catalog_cache.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/memory_entry.dart';
import 'package:phase/data/models/memory_vector_codec.dart';
import 'package:phase/data/models/model_catalog.dart';
import 'package:phase/data/models/model_routing.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/personalization.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/reasoning_effort.dart';
import 'package:phase/data/repositories/memory_repository.dart';
import 'package:phase/data/repositories/personalization_repository.dart';
import 'package:phase/data/repositories/provider_profile_repository.dart';
import 'package:phase/features/memory/memory_embedding_service.dart';
import 'package:phase/features/settings/model_routing_controller.dart';
import 'package:phase/features/settings/model_routing_page.dart';
import 'package:phase/features/settings/settings_page.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/providers/embedding_provider.dart';
import 'package:phase/providers/provider_factory.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/async_test_helpers.dart';
import '../../support/fake_secure_storage.dart';
import '../tools/tool_loop_harness.dart';

void main() {
  Future<ToolLoopHarness> createHarnessWithModels() async {
    final h = await ToolLoopHarness.create(registry: ToolRegistry([]));
    final repo = await h.container.read(
      providerProfileRepositoryProvider.future,
    );
    await repo.saveProfile(
      ProviderProfile(
        id: 'p-route',
        name: '路由测试服务商',
        protocol: ApiProtocol.openaiCompletions,
        baseUrl: 'https://api.example.com/v1',
        requiresKey: false,
        models: const [
          ProfileModel(
            id: 'fast-reason',
            displayName: 'Fast Reason',
            supportsTools: true,
            supportsImages: true,
            supportsReasoning: true,
          ),
          ProfileModel(
            id: 'text-only',
            displayName: 'Text Only',
            supportsTools: false,
            supportsImages: false,
            supportsReasoning: false,
          ),
        ],
        createdAt: DateTime(2026, 12, 8),
      ),
    );
    return h;
  }

  for (final dark in [false, true]) {
    final themeLabel = dark ? '深色（墨纸）' : '浅色（素绢）';

    testWidgets('模型路由页：选模型、选思考强度、无工具警告、恢复跟随与轮次上限（$themeLabel · 320dp）', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 800);
      addTearDown(tester.view.reset);

      late ToolLoopHarness h;
      await tester.runAsync(() async {
        h = await createHarnessWithModels();
      });

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: h.container,
          child: MaterialApp(
            theme: dark ? AppTheme.dark() : AppTheme.light(),
            home: const ModelRoutingPage(),
          ),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pumpAndSettle();

      expect(find.text('模型路由'), findsOneWidget);
      expect(find.text('跟随主模型'), findsNWidgets(3));
      expect(find.text('未绑定'), findsOneWidget);
      expect(find.text('不限'), findsOneWidget);

      // 1. 为子代理选择支持推理的 fast-reason，并设置思考强度为「中」。
      await tester.tap(find.byKey(const ValueKey('routing-role-subagent')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('routing-option-p-route-fast-reason')),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pumpAndSettle();

      expect(find.text('路由测试服务商 · Fast Reason'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('routing-effort-subagent')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('routing-effort-subagent')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('routing-effort-option-medium')),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pumpAndSettle();

      expect(
        h.container
            .read(modelRoutingControllerProvider)
            .subagent
            ?.reasoningEffort,
        ReasoningEffort.medium,
      );

      // 2. 切换子代理为不支持工具的 text-only：应弹出无工具警告并自动将思考强度归零。
      await tester.tap(find.byKey(const ValueKey('routing-role-subagent')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('routing-option-p-route-text-only')),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('routing-no-tools-warning-subagent')),
        findsOneWidget,
      );
      expect(
        h.container
            .read(modelRoutingControllerProvider)
            .subagent
            ?.reasoningEffort,
        ReasoningEffort.off,
      );

      // 3. 修改轮次安全阀为 60 轮，再恢复为不限（0）。
      await tester.ensureVisible(
        find.byKey(const ValueKey('routing-subagent-max-turns')),
      );
      await tester.tap(
        find.byKey(const ValueKey('routing-subagent-max-turns')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('subagent-max-turns-60')));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pumpAndSettle();
      expect(
        h.container
            .read(modelRoutingControllerProvider)
            .subagentDefaultMaxTurns,
        60,
      );
      expect(find.text('60 轮'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('routing-subagent-max-turns')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('subagent-max-turns-0')));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pumpAndSettle();
      expect(
        h.container
            .read(modelRoutingControllerProvider)
            .subagentDefaultMaxTurns,
        0,
      );
      expect(find.text('不限'), findsOneWidget);

      // 4. 恢复跟随主模型。
      await tester.ensureVisible(
        find.byKey(const ValueKey('routing-role-subagent')),
      );
      await tester.tap(find.byKey(const ValueKey('routing-role-subagent')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('routing-pick-follow-main')));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pumpAndSettle();
      expect(h.container.read(modelRoutingControllerProvider).subagent, isNull);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('配置指向已删除服务商时显示失效提示，且设置首页与搜索均可直达模型路由', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);

    late ToolLoopHarness h;
    await tester.runAsync(() async {
      h = await createHarnessWithModels();
      await h.container
          .read(modelRoutingControllerProvider.notifier)
          .setRoleModel(
            ModelRoutingRole.summaryAndTitle,
            const ModelSelection(profileId: 'p-deleted', modelId: 'old-mini'),
          );
    });

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: h.container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const ModelRoutingPage(),
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('routing-unavailable-summaryAndTitle')),
      findsOneWidget,
    );
    expect(find.text('已失效'), findsOneWidget);

    // 切到设置首页：模型与助手分组展示「模型路由」行及已失效徽章；搜索「子代理」命中。
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: h.container,
        child: MaterialApp(theme: AppTheme.light(), home: const SettingsPage()),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('settings-model-routing')),
      findsOneWidget,
    );
    expect(find.text('模型路由'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('settings-search-field')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('settings-search-field')),
      '子代理',
    );
    await tester.pumpAndSettle();
    expect(find.text('模型路由'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final dark in [false, true]) {
    final themeLabel = dark ? '深色（墨纸）' : '浅色（素绢）';

    testWidgets(
      '记忆整理与记忆向量槽位：Anthropic 禁用、自定义模型与维度递增版本、非个人测试样例、覆盖进度与未授权确认底板（$themeLabel · 320dp）',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(320, 800);
        addTearDown(tester.view.reset);

        SharedPreferences.setMockInitialValues({});
        final preferences = await SharedPreferences.getInstance();
        final tempDir = Directory.systemTemp.createTempSync(
          'phase_model_routing_embedding',
        );
        addTearDown(() => tempDir.deleteSync(recursive: true));
        final db = openAppDatabase(
          path: p.join(tempDir.path, 'phase.sqlite'),
          hexKey: '0123456789abcdef' * 4,
          background: false,
        );
        final recordedRequests = <EmbeddingRequest>[];

        const openAiBaseUrl = 'https://api.openai-test.example/v1';
        final openAiProfile = ProviderProfile(
          id: 'p-openai',
          name: 'OpenAI 路由服务商',
          protocol: ApiProtocol.openaiCompletions,
          baseUrl: openAiBaseUrl,
          requiresKey: false,
          models: const [
            ProfileModel(
              id: 'fast-reason',
              displayName: 'Fast Reason',
              supportsTools: true,
              supportsImages: true,
              supportsReasoning: true,
            ),
            ProfileModel(
              id: 'gpt-5',
              displayName: 'GPT-5',
              supportsTools: true,
              supportsImages: true,
              supportsReasoning: true,
            ),
            ProfileModel(
              id: 'text-only',
              displayName: 'Text Only',
              supportsTools: false,
              supportsImages: false,
              supportsReasoning: false,
            ),
          ],
          createdAt: DateTime(2026, 12, 18),
        );
        final anthropicProfile = ProviderProfile(
          id: 'p-claude',
          name: 'Anthropic 服务商',
          protocol: ApiProtocol.anthropicMessages,
          baseUrl: 'https://api.anthropic.example/v1',
          requiresKey: false,
          models: const [
            ProfileModel(
              id: 'claude-sonnet',
              displayName: 'Claude Sonnet',
              supportsTools: true,
            ),
          ],
          createdAt: DateTime(2026, 12, 18),
        );

        final keys = SecureKeyStorage(FakeSecureStorage());
        await tester.runAsync(() async {
          final profileRepo = ProviderProfileRepository(db, keys);
          await profileRepo.saveProfile(openAiProfile);
          await profileRepo.saveProfile(anthropicProfile);

          final memoryRepo = MemoryRepository(db);
          final targetModelKey = buildEmbeddingModelKey(
            profileId: openAiProfile.id,
            endpointFingerprint: computeEndpointFingerprint(openAiBaseUrl),
            modelId: 'custom-embed-v2',
            outputDimension: 256,
            encodingProfile: 'openai_float',
          );
          const indexedContent = '用户日常开发偏好 Flutter 与 Riverpod';
          await memoryRepo.add(
            content: indexedContent,
            scopeType: MemoryScopeType.global,
            embedding: List<double>.generate(256, (i) => i == 0 ? 1.0 : 0.01),
            embeddingModelKey: targetModelKey,
            embeddingDim: 256,
            embeddingContentHash: computeMemoryEmbeddingContentHash(
              content: indexedContent,
              topic: '',
            ),
          );
          await memoryRepo.add(
            content: '私密日程：周五下午三点牙科复诊',
            scopeType: MemoryScopeType.global,
          );
        });

        await tester.pumpWidget(
          ProviderScope(
            retry: (_, _) => null,
            overrides: [
              sharedPreferencesProvider.overrideWithValue(preferences),
              appDatabaseProvider.overrideWith((ref) => db),
              secureKeyStorageProvider.overrideWith((ref) => keys),
              modelCatalogProvider.overrideWith(
                (_) async => const ModelCatalog(
                  providers: {
                    'openai': {
                      'gpt-5': ModelCatalogEntry(
                        reasoningEfforts: [
                          ReasoningEffort.low,
                          ReasoningEffort.medium,
                          ReasoningEffort.high,
                        ],
                      ),
                    },
                  },
                ),
              ),
              embeddingProviderFactoryProvider.overrideWithValue(
                (profile, _) => _RecordingEmbeddingProvider(
                  profile: profile,
                  recordedRequests: recordedRequests,
                ),
              ),
            ],
            child: MaterialApp(
              theme: dark ? AppTheme.dark() : AppTheme.light(),
              home: const ModelRoutingPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final container = ProviderScope.containerOf(
          tester.element(find.byType(ModelRoutingPage)),
        );
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          await closeDatabaseInWidgetTest(tester, db);
        });

        // 1. 「记忆整理」槽位：绑定支持关闭思考的推理模型时默认关并支持调整思考强度；
        // 绑定不支持关闭思考的 GPT-5 时自动收敛为「低」，选项不含「关」与「最高」。
        final consolidationRow = find.byKey(
          const ValueKey('routing-role-memoryConsolidation'),
        );
        await _scrollRoutingTo(tester, consolidationRow);
        await tester.tap(consolidationRow);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('routing-option-p-openai-fast-reason')),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pumpAndSettle();

        var consolidationBinding = container
            .read(modelRoutingControllerProvider)
            .memoryConsolidation;
        expect(consolidationBinding?.profileId, 'p-openai');
        expect(consolidationBinding?.modelId, 'fast-reason');
        expect(consolidationBinding?.reasoningEffort, ReasoningEffort.off);
        final consolidationEffortRow = find.byKey(
          const ValueKey('routing-effort-memoryConsolidation'),
        );
        expect(consolidationEffortRow, findsOneWidget);

        await _scrollRoutingTo(tester, consolidationEffortRow);
        await tester.tap(consolidationEffortRow);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('routing-effort-option-medium')),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pumpAndSettle();
        expect(
          container
              .read(modelRoutingControllerProvider)
              .memoryConsolidation
              ?.reasoningEffort,
          ReasoningEffort.medium,
        );

        // 切换记忆整理模型为 GPT-5（先恢复关再切，验证不支持 off 时自动落到 low）。
        await _scrollRoutingTo(tester, consolidationEffortRow);
        await tester.tap(consolidationEffortRow);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('routing-effort-option-off')),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pumpAndSettle();

        await _scrollRoutingTo(tester, consolidationRow);
        await tester.tap(consolidationRow);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('routing-option-p-openai-gpt-5')),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pumpAndSettle();
        consolidationBinding = container
            .read(modelRoutingControllerProvider)
            .memoryConsolidation;
        expect(consolidationBinding?.modelId, 'gpt-5');
        expect(consolidationBinding?.reasoningEffort, ReasoningEffort.low);

        await _scrollRoutingTo(tester, consolidationEffortRow);
        await tester.tap(consolidationEffortRow);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('routing-effort-option-off')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('routing-effort-option-xhigh')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('routing-effort-option-max')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('routing-effort-option-low')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('routing-effort-option-medium')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('routing-effort-option-high')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey('routing-effort-option-high')),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pumpAndSettle();
        expect(
          container
              .read(modelRoutingControllerProvider)
              .memoryConsolidation
              ?.reasoningEffort,
          ReasoningEffort.high,
        );

        // 2. 「记忆向量」槽位：Anthropic 标注不支持向量接口并禁用不可选；自定义模型 ID 与输出维度保存并递增版本。
        final initialVersion = container
            .read(modelRoutingControllerProvider)
            .embeddingConfigVersion;
        final embeddingRow = find.byKey(
          const ValueKey('routing-role-memoryEmbedding'),
        );
        await _scrollRoutingTo(tester, embeddingRow);
        await tester.tap(embeddingRow);
        await tester.pumpAndSettle();

        final claudeRow = find.byKey(
          const ValueKey('embedding-provider-p-claude'),
        );
        expect(claudeRow, findsOneWidget);
        expect(
          find.descendant(of: claudeRow, matching: find.text('不支持向量接口')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: claudeRow, matching: find.byType(InkWell)),
          findsNothing,
        );
        expect(tester.widget<Semantics>(claudeRow).properties.enabled, isFalse);
        // 尝试点击禁用的 Anthropic 行不应切换选中目标。
        await tester.tap(claudeRow, warnIfMissed: false);
        await tester.pumpAndSettle();

        final modelField = find.byKey(
          const ValueKey('embedding-model-id-field'),
        );
        await tester.ensureVisible(modelField);
        await tester.enterText(modelField, 'custom-embed-v2');
        final dimField = find.byKey(
          const ValueKey('embedding-dimension-field'),
        );
        await tester.ensureVisible(dimField);
        await tester.enterText(dimField, '256');
        await tester.pumpAndSettle();

        final saveButton = find.byKey(const ValueKey('embedding-save-button'));
        await tester.ensureVisible(saveButton);
        await tester.tap(saveButton);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.pumpAndSettle();

        final updatedRouting = container.read(modelRoutingControllerProvider);
        expect(updatedRouting.memoryEmbedding?.profileId, 'p-openai');
        expect(updatedRouting.memoryEmbedding?.modelId, 'custom-embed-v2');
        expect(updatedRouting.memoryEmbeddingOutputDimension, 256);
        expect(updatedRouting.embeddingConfigVersion, initialVersion + 1);

        // 3. 展示索引覆盖进度（纯本地只读统计，零静默外发）。
        final coverageBox = find.byKey(
          const ValueKey('routing-embedding-coverage'),
        );
        await _scrollRoutingTo(tester, coverageBox);
        expect(coverageBox, findsOneWidget);
        expect(find.text('已绑定'), findsOneWidget);
        expect(
          find.text('OpenAI 路由服务商 · custom-embed-v2 · 256 维'),
          findsOneWidget,
        );
        expect(find.text('已索引 1 / 2 条'), findsOneWidget);
        expect(find.text('256 维'), findsOneWidget);
        expect(find.text('未授权回填'), findsOneWidget);
        final progressIndicator = tester.widget<AppLinearProgressIndicator>(
          find.descendant(
            of: coverageBox,
            matching: find.byType(AppLinearProgressIndicator),
          ),
        );
        expect(progressIndicator.value, closeTo(0.5, 0.001));
        expect(find.text('一键补齐索引'), findsOneWidget);
        expect(recordedRequests, isEmpty);

        // 4. 点击「测试连接与维度」仅发送固定非个人样例并展示探测维度。
        final testButton = find.byKey(const ValueKey('routing-embedding-test'));
        await _scrollRoutingTo(tester, testButton);
        await tester.tap(testButton);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.pumpAndSettle();

        expect(recordedRequests, hasLength(1));
        expect(recordedRequests.single.inputs, const [
          MemoryEmbeddingService.connectionTestSampleText,
        ]);
        expect(recordedRequests.single.inputs.single, isNot(contains('私密日程')));
        expect(
          recordedRequests.single.inputs.single,
          isNot(contains('Flutter')),
        );
        expect(recordedRequests.single.modelId, 'custom-embed-v2');
        expect(recordedRequests.single.outputDimension, 256);
        expect(
          find.byKey(const ValueKey('routing-embedding-test-result')),
          findsOneWidget,
        );
        expect(find.textContaining('连接正常 · 256 维 · '), findsOneWidget);

        // 5. 未授权时点击「一键补齐索引」弹出授权确认底板，绝不静默外发用户记忆。
        final backfillButton = find.byKey(
          const ValueKey('routing-embedding-backfill'),
        );
        await _scrollRoutingTo(tester, backfillButton);
        await tester.tap(backfillButton);
        await tester.pumpAndSettle();

        expect(find.text('授权远端向量回填'), findsOneWidget);
        expect(find.text('接收方：OpenAI 路由服务商'), findsOneWidget);
        expect(find.textContaining('预计待回填 1 条'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('embedding-auth-confirm')),
          findsOneWidget,
        );
        expect(recordedRequests, hasLength(1));

        // 取消关闭底板后依然零外发且保持未授权。
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('授权远端向量回填'), findsNothing);
        expect(recordedRequests, hasLength(1));
        late GlobalPersonalizationSettings settingsBeforeAuth;
        await tester.runAsync(() async {
          settingsBeforeAuth = await PersonalizationRepository(db).load();
        });
        expect(settingsBeforeAuth.embeddingAuthorization.authorized, isFalse);

        // 再次点击并在底板明确点击「授权并补齐」，完成缺失记忆回填并刷新覆盖进度。
        await tester.tap(backfillButton);
        await tester.pumpAndSettle();
        final confirmAuth = find.byKey(
          const ValueKey('embedding-auth-confirm'),
        );
        await tester.ensureVisible(confirmAuth);
        await tester.tap(confirmAuth);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)),
        );
        await tester.pumpAndSettle();

        expect(recordedRequests, hasLength(2));
        expect(recordedRequests.last.inputs, hasLength(1));
        expect(recordedRequests.last.inputs.single, contains('私密日程'));
        late GlobalPersonalizationSettings settingsAfterAuth;
        await tester.runAsync(() async {
          settingsAfterAuth = await PersonalizationRepository(db).load();
        });
        expect(settingsAfterAuth.embeddingAuthorization.authorized, isTrue);
        expect(
          settingsAfterAuth.embeddingAuthorization.allowHistoricalBackfill,
          isTrue,
        );
        expect(find.text('已索引 2 / 2 条'), findsOneWidget);
        expect(find.text('未授权回填'), findsNothing);
        expect(find.text('重建索引'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('记忆整理模型与向量模型底板在长列表下均可纵向滚动选择（$themeLabel · 360×640）', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 640);
      addTearDown(tester.view.reset);

      late ToolLoopHarness h;
      await tester.runAsync(() async {
        h = await ToolLoopHarness.create(registry: ToolRegistry([]));
        final repo = await h.container.read(
          providerProfileRepositoryProvider.future,
        );
        for (var p = 0; p < 10; p++) {
          await repo.saveProfile(
            ProviderProfile(
              id: 'p-many-$p',
              name: '服务商 $p',
              protocol: ApiProtocol.openaiCompletions,
              baseUrl: 'https://api-$p.example.com/v1',
              requiresKey: false,
              models: [
                for (var m = 0; m < 3; m++)
                  ProfileModel(
                    id: 'model-$p-$m',
                    displayName: '候选模型 $p-$m',
                    supportsTools: true,
                  ),
              ],
              createdAt: DateTime(2026, 12, 8, 0, p),
            ),
          );
        }
      });

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: h.container,
          child: MaterialApp(
            theme: dark ? AppTheme.dark() : AppTheme.light(),
            home: const ModelRoutingPage(),
          ),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pumpAndSettle();

      // 1. 打开「选择记忆整理模型」面板，滑到底部选中最后一个模型。
      final memoryRoleRow = find.byKey(
        const ValueKey('routing-role-memoryConsolidation'),
      );
      await _scrollRoutingTo(tester, memoryRoleRow);
      await tester.tap(memoryRoleRow);
      await tester.pumpAndSettle();
      expect(find.text('选择记忆整理模型'), findsOneWidget);
      expect(tester.takeException(), isNull);

      final lastModelOption = find.byKey(
        const ValueKey('routing-option-p-many-9-model-9-2'),
      );
      final modelSheetScroll = find
          .descendant(
            of: find.byType(AppSheet),
            matching: find.byType(SingleChildScrollView),
          )
          .first;
      expect(tester.getTopLeft(lastModelOption).dy, greaterThan(640));
      for (
        var i = 0;
        i < 12 && tester.getTopLeft(lastModelOption).dy > 560;
        i++
      ) {
        await tester.drag(modelSheetScroll, const Offset(0, -300));
        await tester.pumpAndSettle();
      }
      expect(tester.getTopLeft(lastModelOption).dy, lessThanOrEqualTo(560));
      await tester.tap(lastModelOption);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pumpAndSettle();

      final savedMemory = h.container
          .read(modelRoutingControllerProvider)
          .memoryConsolidation;
      expect(savedMemory?.profileId, 'p-many-9');
      expect(savedMemory?.modelId, 'model-9-2');

      // 2. 打开「配置记忆向量模型」面板，多服务商场景下可真实拖拽滚动到底部输入并保存。
      final embeddingRow = find.byKey(
        const ValueKey('routing-role-memoryEmbedding'),
      );
      await _scrollRoutingTo(tester, embeddingRow);
      await tester.tap(embeddingRow);
      await tester.pumpAndSettle();
      expect(find.text('配置记忆向量模型'), findsOneWidget);
      expect(tester.takeException(), isNull);

      final embeddingSheetScroll = find
          .descendant(
            of: find.byType(AppSheet),
            matching: find.byType(SingleChildScrollView),
          )
          .first;
      final modelField = find.byKey(const ValueKey('embedding-model-id-field'));
      expect(tester.getTopLeft(modelField).dy, greaterThan(640));
      for (var i = 0; i < 10 && tester.getTopLeft(modelField).dy > 540; i++) {
        await tester.drag(embeddingSheetScroll, const Offset(0, -260));
        await tester.pumpAndSettle();
      }
      expect(tester.getTopLeft(modelField).dy, lessThanOrEqualTo(540));
      await tester.enterText(modelField, 'text-embedding-3-small');
      await tester.pumpAndSettle();

      final saveButton = find.byKey(const ValueKey('embedding-save-button'));
      for (var i = 0; i < 6 && tester.getBottomLeft(saveButton).dy > 640; i++) {
        await tester.drag(embeddingSheetScroll, const Offset(0, -260));
        await tester.pumpAndSettle();
      }
      expect(tester.getBottomLeft(saveButton).dy, lessThanOrEqualTo(640));
      await tester.tap(saveButton);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pumpAndSettle();

      expect(
        h.container
            .read(modelRoutingControllerProvider)
            .memoryEmbedding
            ?.modelId,
        'text-embedding-3-small',
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}

Future<void> _scrollRoutingTo(WidgetTester tester, Finder target) async {
  await tester.scrollUntilVisible(
    target,
    180,
    scrollable: find
        .descendant(
          of: find.byType(ModelRoutingPage),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  await tester.pumpAndSettle();
}

class _RecordingEmbeddingProvider implements EmbeddingProvider {
  _RecordingEmbeddingProvider({
    required this.profile,
    required this.recordedRequests,
  });

  static const _defaultDimension = 512;

  final ProviderProfile profile;
  final List<EmbeddingRequest> recordedRequests;

  @override
  ApiProtocol get protocol => profile.protocol;

  @override
  bool get isSupported => profile.protocol != ApiProtocol.anthropicMessages;

  @override
  String modelKeyFor({required String modelId, int? outputDimension}) {
    if (!isSupported) return '';
    return buildEmbeddingModelKey(
      profileId: profile.id,
      endpointFingerprint: computeEndpointFingerprint(profile.baseUrl),
      modelId: modelId,
      outputDimension: outputDimension,
      encodingProfile: 'openai_float',
    );
  }

  @override
  Future<EmbeddingBatchResult> embed(
    EmbeddingRequest request, {
    CancelToken? cancelToken,
  }) async {
    recordedRequests.add(request);
    final dim = request.outputDimension ?? _defaultDimension;
    final vectors = [
      for (var i = 0; i < request.inputs.length; i++)
        List<double>.generate(dim, (j) => j == 0 ? 1.0 : 0.01),
    ];
    return EmbeddingBatchResult(
      vectors: vectors,
      dimension: dim,
      modelKey: modelKeyFor(
        modelId: request.modelId,
        outputDimension: request.outputDimension,
      ),
      responseModelId: request.modelId,
    );
  }
}
