import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/widgets/qiaoyue_motion.dart';
import 'package:phase/data/models/permission_mode.dart';
import 'package:phase/features/settings/default_permission_mode_controller.dart';
import 'package:phase/features/settings/settings_page.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/tools/tool_presentation.dart';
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
    testWidgets('设置首页切换默认权限并持久化 (${dark ? '深色' : '浅色'})', (tester) async {
      late ToolLoopHarness h;
      await tester.runAsync(() async {
        h = await ToolLoopHarness.create(registry: ToolRegistry([]));
      });
      await _pumpSettings(tester, h, const SettingsPage(), dark: dark);

      final row = find.byKey(
        const ValueKey('settings-default-permission-mode'),
      );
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
            permissionModeIcon(PermissionMode.basic),
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: row, matching: find.text('审批')),
        findsOneWidget,
      );

      // 打开底板并选择「放行」。
      await tester.tap(row);
      await tester.pumpAndSettle();
      final fullAccessOption = find.byKey(
        const ValueKey('default-permission-option-fullAccess'),
      );
      expect(fullAccessOption, findsOneWidget);
      expect(find.byType(QiaoyueBounceCheck), findsNothing);
      await tester.tap(fullAccessOption);
      await tester.pumpAndSettle();

      expect(
        h.container.read(defaultPermissionModeControllerProvider),
        PermissionMode.fullAccess,
      );
      final prefs = await tester.runAsync(SharedPreferences.getInstance);
      expect(prefs!.getString('default_permission_mode_v1'), 'fullAccess');
      expect(
        find.descendant(
          of: row,
          matching: find.byQiaoyueIcon(
            permissionModeIcon(PermissionMode.fullAccess),
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: row, matching: find.text('放行')),
        findsOneWidget,
      );

      // 打开底板后直接关闭不改动已保存模式。
      await tester.tap(row);
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(
        h.container.read(defaultPermissionModeControllerProvider),
        PermissionMode.fullAccess,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('设置搜索可检索并直接修改默认权限', (tester) async {
    late ToolLoopHarness h;
    await tester.runAsync(() async {
      h = await ToolLoopHarness.create(registry: ToolRegistry([]));
    });
    await _pumpSettings(tester, h, const SettingsPage());

    await tester.tap(find.byKey(const ValueKey('settings-search-field')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '放行');
    await tester.pumpAndSettle();
    expect(find.text('默认权限'), findsOneWidget);

    await tester.tap(find.text('默认权限'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('default-permission-option-fullAccess')),
    );
    await tester.pumpAndSettle();

    expect(
      h.container.read(defaultPermissionModeControllerProvider),
      PermissionMode.fullAccess,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
