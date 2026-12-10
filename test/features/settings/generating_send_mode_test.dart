import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/generating_send_mode.dart';
import 'package:phase/features/settings/generating_send_mode_controller.dart';
import 'package:phase/features/settings/generating_send_mode_sheet.dart';
import 'package:phase/features/settings/settings_page.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../tools/tool_loop_harness.dart';
import '../../support/qiaoyue_icon_finders.dart';

Future<void> _pumpSettings(
  WidgetTester tester,
  ToolLoopHarness h,
  Widget page, {
  bool dark = false,
}) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: h.container,
      child: MaterialApp(
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        home: page,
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
    testWidgets('设置首页切换生成中发送方式并持久化 (${dark ? '深色' : '浅色'})', (tester) async {
      late ToolLoopHarness h;
      await tester.runAsync(() async {
        h = await ToolLoopHarness.create(registry: ToolRegistry([]));
      });
      await _pumpSettings(tester, h, const SettingsPage(), dark: dark);

      final row = find.byKey(const ValueKey('settings-generating-send-mode'));
      await tester.scrollUntilVisible(
        row,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(row, findsOneWidget);
      expect(
        find.descendant(
          of: row,
          matching: find.byQiaoyueIcon(
            generatingSendModeIcon(GeneratingSendMode.tapQueueLongPressSteer),
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: row, matching: find.text('单击排队 · 长按引导')),
        findsOneWidget,
      );

      await tester.tap(row);
      await tester.pumpAndSettle();
      final steerFirstOption = find.byKey(
        const ValueKey('generating-send-mode-option-tapSteerLongPressQueue'),
      );
      expect(steerFirstOption, findsOneWidget);
      await tester.tap(steerFirstOption);
      await tester.pumpAndSettle();

      expect(
        h.container.read(generatingSendModeControllerProvider),
        GeneratingSendMode.tapSteerLongPressQueue,
      );
      final prefs = await tester.runAsync(SharedPreferences.getInstance);
      expect(
        prefs!.getString('generating_send_mode_v1'),
        'tapSteerLongPressQueue',
      );
      expect(
        find.descendant(of: row, matching: find.text('单击引导 · 长按排队')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('设置搜索可检索并直接修改生成中发送方式', (tester) async {
    late ToolLoopHarness h;
    await tester.runAsync(() async {
      h = await ToolLoopHarness.create(registry: ToolRegistry([]));
    });
    await _pumpSettings(tester, h, const SettingsPage());

    await tester.tap(find.byKey(const ValueKey('settings-search-field')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('settings-search-field')),
      'steer',
    );
    await tester.pumpAndSettle();

    expect(find.text('生成中发送方式'), findsOneWidget);
    await tester.tap(find.text('生成中发送方式'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(
        const ValueKey('generating-send-mode-option-tapSteerLongPressQueue'),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      h.container.read(generatingSendModeControllerProvider),
      GeneratingSendMode.tapSteerLongPressQueue,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
