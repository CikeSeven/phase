import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/model_routing.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/reasoning_effort.dart';
import 'package:phase/data/repositories/provider_profile_repository.dart';
import 'package:phase/features/settings/model_routing_controller.dart';
import 'package:phase/features/settings/model_routing_page.dart';
import 'package:phase/features/settings/settings_page.dart';
import 'package:phase/features/tools/tool.dart';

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
      expect(find.text('跟随主模型'), findsNWidgets(2));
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
}
