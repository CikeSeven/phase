import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/widgets/app_elastic_switch.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/features/settings/predictive_back_controller.dart';
import 'package:phase/features/settings/settings_page.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../tools/tool_loop_harness.dart';
import 'settings_test_helpers.dart';

class _FailingPredictiveBackStorage extends SettingsStorage {
  _FailingPredictiveBackStorage(super.prefs);

  int writeCalls = 0;

  @override
  Future<void> writeSettingsPredictiveBackEnabled(bool enabled) async {
    writeCalls++;
    throw const StorageFailure('返回手势预测设置保存失败');
  }
}

Future<void> _pumpPage(
  WidgetTester tester,
  ProviderContainer container,
  Widget page, {
  bool dark = false,
  bool disableAnimations = false,
}) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MediaQuery(
        data: MediaQueryData(
          size: const Size(390, 844),
          disableAnimations: disableAnimations,
        ),
        child: MaterialApp(
          theme: AppTheme.light(),
          darkTheme: AppTheme.dark(),
          themeMode: dark ? ThemeMode.dark : ThemeMode.light,
          home: page,
        ),
      ),
    ),
  );
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 30)),
  );
  await tester.pumpAndSettle();
}

void main() {
  for (final dark in [false, true]) {
    testWidgets('设置首页切换返回手势预测并持久化 (${dark ? '深色' : '浅色'})', (tester) async {
      late ToolLoopHarness h;
      await tester.runAsync(() async {
        h = await ToolLoopHarness.create(registry: ToolRegistry([]));
      });
      await _pumpPage(tester, h.container, const SettingsPage(), dark: dark);

      final row = find.byKey(const ValueKey('settings-predictive-back'));
      await scrollSettingsTo(tester, row);
      expect(row, findsOneWidget);
      expect(
        find.descendant(of: row, matching: find.text('返回手势预测')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: row, matching: find.text('设置与助手页 · 松手水平退出')),
        findsOneWidget,
      );

      final switchFinder = find.byKey(
        const ValueKey('settings-predictive-back-switch'),
      );
      expect(tester.widget<AppElasticSwitch>(switchFinder).value, isFalse);
      expect(
        h.container.read(settingsPredictiveBackControllerProvider),
        isFalse,
      );

      // 开启开关并验证副标题与持久化。
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(tester.widget<AppElasticSwitch>(switchFinder).value, isTrue);
      expect(
        h.container.read(settingsPredictiveBackControllerProvider),
        isTrue,
      );
      expect(
        find.descendant(of: row, matching: find.text('设置与助手页 · 拖动缩略预览')),
        findsOneWidget,
      );
      final prefs = await tester.runAsync(SharedPreferences.getInstance);
      expect(prefs!.getBool('settings_predictive_back_v1'), isTrue);

      // 再次关闭开关并验证恢复默认状态。
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(tester.widget<AppElasticSwitch>(switchFinder).value, isFalse);
      expect(
        h.container.read(settingsPredictiveBackControllerProvider),
        isFalse,
      );
      expect(prefs.getBool('settings_predictive_back_v1'), isFalse);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('设置搜索可检索返回手势预测并直接切换开关', (tester) async {
    late ToolLoopHarness h;
    await tester.runAsync(() async {
      h = await ToolLoopHarness.create(registry: ToolRegistry([]));
    });
    await _pumpPage(tester, h.container, const SettingsPage());

    await tester.tap(find.byKey(const ValueKey('settings-search-field')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '预测性返回');
    await tester.pumpAndSettle();

    expect(find.text('返回手势预测'), findsOneWidget);
    expect(find.textContaining('已关闭（松手水平退出）'), findsOneWidget);

    await tester.tap(find.text('返回手势预测'));
    await tester.pumpAndSettle();
    expect(h.container.read(settingsPredictiveBackControllerProvider), isTrue);
    expect(find.textContaining('已开启（拖动缩略预览）'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('系统开启减少动态效果时副标题如实提示', (tester) async {
    late ToolLoopHarness h;
    await tester.runAsync(() async {
      h = await ToolLoopHarness.create(registry: ToolRegistry([]));
    });
    await _pumpPage(
      tester,
      h.container,
      const SettingsPage(),
      disableAnimations: true,
    );

    final row = find.byKey(const ValueKey('settings-predictive-back'));
    await scrollSettingsTo(tester, row);
    expect(
      find.descendant(of: row, matching: find.text('系统已开启减少动态效果')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('持久化写入失败时保持原状态并展示错误提示', (tester) async {
    late ToolLoopHarness h;
    await tester.runAsync(() async {
      h = await ToolLoopHarness.create(registry: ToolRegistry([]));
    });
    final prefs = await tester.runAsync(SharedPreferences.getInstance);
    final failingStorage = _FailingPredictiveBackStorage(prefs!);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: h.container,
        child: ProviderScope(
          overrides: [
            settingsStorageProvider.overrideWithValue(failingStorage),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const SettingsPage(),
          ),
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pumpAndSettle();

    final row = find.byKey(const ValueKey('settings-predictive-back'));
    await scrollSettingsTo(tester, row);

    await tester.tap(row);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final scopedContainer = ProviderScope.containerOf(
      tester.element(find.byType(SettingsPage)),
    );
    expect(failingStorage.writeCalls, 1);
    expect(
      scopedContainer.read(settingsPredictiveBackControllerProvider),
      isFalse,
    );
    expect(find.text(const StorageFailure('').userMessage), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
