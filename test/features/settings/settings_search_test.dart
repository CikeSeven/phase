import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/widgets/app_top_bar.dart';
import 'package:phase/features/settings/settings_page.dart';
import 'package:phase/features/tools/tool.dart';

import '../tools/tool_loop_harness.dart';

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
  late ToolLoopHarness h;
  await tester.runAsync(() async {
    h = await ToolLoopHarness.create(registry: ToolRegistry([]));
  });
  final observer = _PushCounter();
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: h.container,
      child: MaterialApp(
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        navigatorObservers: [observer],
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
                ),
                child: const Text('打开设置'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开设置'));
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 30)),
  );
  await tester.pumpAndSettle();
  return observer;
}

void main() {
  for (final dark in [false, true]) {
    testWidgets('设置标题与搜索框位于顶栏，首页不再有就绪情况卡片 (${dark ? '深色' : '浅色'})', (
      tester,
    ) async {
      await _openSettings(tester, dark: dark);

      final topBar = find.byType(AppTopBar);
      expect(
        find.descendant(of: topBar, matching: find.text('设置')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: topBar, matching: _searchField),
        findsOneWidget,
      );
      expect(find.text('就绪情况'), findsNothing);
      expect(find.textContaining('缺少的那一项'), findsNothing);
      expect(find.text('模型与助手'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('点按搜索框原位进入搜索态，不推入新页面且不显示同义词提示', (tester) async {
    final observer = await _openSettings(tester);
    final pushesBefore = observer.pushes;

    await tester.tap(_searchField);
    await tester.pumpAndSettle();

    expect(observer.pushes, pushesBefore);
    expect(find.text('常用入口'), findsOneWidget);
    // 分组列表离屏保留，搜索态下不可见。
    expect(find.text('模型与助手'), findsNothing);
    // 顶栏标题随搜索框展开完全收起。
    expect(find.text('设置').hitTestable(), findsNothing);

    await tester.enterText(find.byType(TextField), '放行');
    await tester.pumpAndSettle();
    expect(find.textContaining(RegExp(r'^找到 \d+ 项$')), findsOneWidget);
    expect(find.text('默认权限'), findsOneWidget);
    expect(find.textContaining('同义词也会匹配'), findsNothing);

    await tester.enterText(find.byType(TextField), '不存在的设置项');
    await tester.pumpAndSettle();
    expect(find.text('未找到「不存在的设置项」相关设置'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('搜索态下返回先退出搜索并清空关键词，再次返回才离开设置页', (tester) async {
    await _openSettings(tester);

    await tester.tap(_searchField);
    await tester.pumpAndSettle();
    // 同义词命中：标题不含关键词，结果行保持纯文本便于断言。
    await tester.enterText(find.byType(TextField), 'theme');
    await tester.pumpAndSettle();
    expect(find.text('外观与主题'), findsOneWidget);

    // 系统返回（含预测性返回提交）只退出搜索态。
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(find.text('模型与助手'), findsOneWidget);
    expect(find.text('外观与主题'), findsNothing);
    expect(find.text('设置').hitTestable(), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller?.text,
      '',
    );

    // 顶栏返回按钮同样先退出搜索态。
    await tester.tap(_searchField);
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(LucideIcons.arrowLeft));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(find.text('模型与助手'), findsOneWidget);

    // 非搜索态返回离开设置页。
    await tester.tap(find.byIcon(LucideIcons.arrowLeft));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsNothing);
    expect(find.text('打开设置'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
