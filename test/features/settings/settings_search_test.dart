import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:phase/core/router/settings_material_page.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/theme/qiaoyue_colors.dart';
import 'package:phase/core/widgets/app_top_bar.dart';
import 'package:phase/core/widgets/icons/icons.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/features/commands/command_channel_driver.dart';
import 'package:phase/features/execution/channel_driver.dart';
import 'package:phase/features/settings/settings_page.dart';
import 'package:phase/features/workspace/workspace_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/async_test_helpers.dart';
import '../../support/fake_channel_driver.dart';
import '../../support/fake_command_channel_driver.dart';
import '../../support/qiaoyue_icon_finders.dart';

class _PushCounter extends NavigatorObserver {
  int pushes = 0;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushes++;
  }
}

final _searchField = find.byKey(const ValueKey('settings-search-field'));

/// 从根页推入设置首页，使顶栏带返回按钮，贴近应用内真实入口。
Future<_PushCounter> _openSettings(
  WidgetTester tester, {
  bool dark = false,
}) async {
  // 手机视口：正文未触发 720dp 限宽，顶栏与正文的左右边距可直接比较。
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final preferences = await SharedPreferences.getInstance();
  final database = AppDatabase(NativeDatabase.memory());
  final observer = _PushCounter();
  final router = GoRouter(
    observers: [observer],
    routes: [
      GoRoute(
        path: '/',
        builder: (context, _) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => context.push('/settings'),
              child: const Text('打开设置'),
            ),
          ),
        ),
      ),
      GoRoute(
        path: '/settings',
        pageBuilder: (_, state) => SettingsMaterialPage(
          key: state.pageKey,
          child: const SettingsPage(),
        ),
      ),
    ],
  );
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    router.dispose();
    await closeDatabaseInWidgetTest(tester, database);
  });
  await tester.pumpWidget(
    ProviderScope(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        appDatabaseProvider.overrideWith((ref) => database),
        runtimeEnvironmentProvider.overrideWith((_) => const Stream.empty()),
        commandChannelDriverProvider.overrideWith(
          (ref) => FakeCommandChannelDriver(),
        ),
        channelDriverProvider.overrideWith((ref) => FakeChannelDriver()),
      ],
      child: MaterialApp.router(
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        routerConfig: router,
      ),
    ),
  );
  await tester.tap(find.text('打开设置'));
  await tester.pumpAndSettle();
  return observer;
}

void main() {
  for (final dark in [false, true]) {
    testWidgets('标题在顶栏，搜索框固定在顶栏下方且底色可辨认 (${dark ? '深色' : '浅色'})', (
      tester,
    ) async {
      await _openSettings(tester, dark: dark);

      final topBar = find.byType(AppTopBar);
      expect(
        find.descendant(of: topBar, matching: find.text('设置')),
        findsOneWidget,
      );
      expect(find.descendant(of: topBar, matching: _searchField), findsNothing);
      final fieldRect = tester.getRect(_searchField);
      expect(
        fieldRect.top,
        greaterThanOrEqualTo(tester.getRect(topBar).bottom),
      );
      expect(find.text('就绪情况'), findsNothing);
      expect(find.textContaining('缺少的那一项'), findsNothing);
      expect(find.text('模型与助手'), findsOneWidget);

      // 搜索框用 track 底，与画布、卡片表面都拉开差距，提示文字保持正文对比度。
      final qy = tester.element(_searchField).qy;
      final box = tester.widget<Container>(
        find
            .descendant(of: _searchField, matching: find.byType(Container))
            .first,
      );
      expect((box.decoration! as BoxDecoration).color, qy.track);
      expect(qy.track, isNot(qy.bg));
      expect(_contrast(qy.ink2, qy.track), greaterThanOrEqualTo(4.5));

      // 列表滚动时搜索框不跟随移走。
      await tester.drag(find.text('模型与助手'), const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(tester.getRect(_searchField), fieldRect);
      expect(_searchField.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('搜索时标题与输入框固定在原位，清除后恢复设置列表', (tester) async {
    final observer = await _openSettings(tester);
    final pushesBefore = observer.pushes;
    final fieldRect = tester.getRect(_searchField);

    await tester.tap(_searchField);
    await tester.pumpAndSettle();

    expect(observer.pushes, pushesBefore);
    expect(find.text('常用入口'), findsOneWidget);
    // 分组列表离屏保留，搜索态下不可见。
    expect(find.text('模型与助手'), findsNothing);

    expect(tester.getRect(_searchField), fieldRect);
    expect(find.text('设置').hitTestable(), findsOneWidget);
    expect(
      tester.getRect(find.text('常用入口')).top,
      greaterThanOrEqualTo(fieldRect.bottom),
    );
    expect(_searchField.hitTestable(), findsOneWidget);

    await tester.enterText(find.byType(TextField), '放行');
    await tester.pumpAndSettle();
    expect(find.textContaining(RegExp(r'^找到 \d+ 项$')), findsOneWidget);
    expect(find.text('默认权限'), findsOneWidget);
    expect(find.textContaining('同义词也会匹配'), findsNothing);

    await tester.enterText(find.byType(TextField), '不存在的设置项');
    await tester.pumpAndSettle();
    expect(find.text('未找到「不存在的设置项」相关设置'), findsOneWidget);
    expect(tester.takeException(), isNull);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    expect(find.text('未找到「不存在的设置项」相关设置'), findsOneWidget);
    await tester.tap(find.byQiaoyueIcon(QiaoyueIcons.close));
    await tester.pumpAndSettle();
    expect(find.text('模型与助手'), findsOneWidget);
    expect(tester.getRect(_searchField), fieldRect);
  });

  for (final systemBack in [true, false]) {
    testWidgets('搜索时${systemBack ? '系统' : '顶栏'}返回一次直接离开设置', (tester) async {
      await _openSettings(tester, dark: systemBack);
      final fieldRect = tester.getRect(_searchField);
      await tester.tap(_searchField);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(tester.getRect(_searchField), fieldRect);
      await tester.enterText(find.byType(TextField), 'theme');
      await tester.pumpAndSettle();
      expect(find.text('外观与主题'), findsOneWidget);
      expect(tester.getRect(_searchField), fieldRect);
      if (systemBack) {
        await tester.binding.handlePopRoute();
      } else {
        await tester.tap(find.byQiaoyueIcon(QiaoyueIcons.back));
      }
      await tester.pumpAndSettle();
      expect(find.byType(SettingsPage), findsNothing);
      expect(find.text('打开设置'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}

double _contrast(Color foreground, Color background) {
  final a = foreground.computeLuminance();
  final b = background.computeLuminance();
  return (a > b ? a + 0.05 : b + 0.05) / (a > b ? b + 0.05 : a + 0.05);
}
