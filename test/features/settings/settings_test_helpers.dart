import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/features/settings/settings_home_list.dart';

Future<void> scrollSettingsTo(WidgetTester tester, Finder target) async {
  // 搜索框也有独立的横向滚动区，按列表范围定位，避免依赖组件的遍历顺序。
  await tester.scrollUntilVisible(
    target,
    180,
    scrollable: find.descendant(
      of: find.byType(SettingsHomeList),
      matching: find.byType(Scrollable),
    ),
  );
  await tester.pumpAndSettle();
}
