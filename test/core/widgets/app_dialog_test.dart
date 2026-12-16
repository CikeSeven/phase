import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_motion.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/widgets/app_option_sheet.dart';
import 'package:phase/core/widgets/icons/icons.dart';
import 'package:phase/core/widgets/app_dialog.dart';

void main() {
  testWidgets('从面板关闭参数卡片时外层遮罩不变，内层从第一段起连续淡出', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showAppOptionSheet<void>(
              context: context,
              builder: (sheet) => TextButton(
                onPressed: () => showAppDialog<void>(
                  context: sheet,
                  barrierDismissible: false,
                  builder: (_) =>
                      const AppDialog(title: '模型参数', content: Text('上下文')),
                ),
                child: const Text('参数'),
              ),
            ),
            child: const Text('打开'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    final barriers = find.byType(AnimatedModalBarrier);
    double alpha(Finder finder) =>
        tester.widget<AnimatedModalBarrier>(finder).color.value!.a;
    final base = alpha(barriers.first);
    await tester.tap(find.text('参数'));
    await tester.pumpAndSettle();
    expect(barriers, findsNWidgets(2));
    final full = alpha(barriers.last);
    await tester.binding.handlePopRoute();
    await tester.pump();
    var previous = full;
    for (var i = 0; i < 4; i++) {
      await tester.pump(AppMotion.menuClose ~/ 5);
      final current = alpha(barriers.last);
      expect(current, inExclusiveRange(0, previous));
      expect(alpha(barriers.first), base);
      previous = current;
    }
    expect(previous, lessThan(full * .2));
    await tester.pumpAndSettle();
    expect(barriers, findsOneWidget);
    expect(alpha(barriers), base);
  });

  testWidgets('弹窗打开和返回都有中间帧，淡入只覆盖卡片', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showAppDialog<void>(
              context: context,
              builder: (_) =>
                  const AppDialog(title: '选择外观', content: Text('浅色')),
            ),
            child: const Text('打开'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pump();
    final fade = find
        .descendant(
          of: find.byType(Dialog),
          matching: find.byType(FadeTransition),
        )
        .first;
    double opacity() => tester.widget<FadeTransition>(fade).opacity.value;
    await tester.pump(const Duration(milliseconds: 80));
    expect(opacity(), inExclusiveRange(0, 1));
    await tester.pumpAndSettle();
    expect(opacity(), 1);
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(opacity(), inExclusiveRange(0, 1));
    await tester.pumpAndSettle();
    expect(find.byType(AppDialog), findsNothing);
  });
  Future<void> pumpDialog(
    WidgetTester tester, {
    required TextScaler textScaler,
    required Size size,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: textScaler),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Center(
            child: FilledButton(
              onPressed: () => showDialog<bool>(
                context: context,
                builder: (context) => AppDialog(
                  title: '删除工作区',
                  description: '此操作不可撤销。',
                  icon: QiaoyueIcons.delete,
                  content: const Text(
                    '将删除工作区的全部文件与历史记录，'
                    '包括导出的产物、上传的附件和由模型生成的全部内容。'
                    '已删除的文件无法恢复。',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: const Text('取消'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: const Text('删除'),
                    ),
                  ],
                ),
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
  }

  for (final (size, scale) in [
    (const Size(320, 700), 2.0),
    (const Size(360, 400), 1.0),
    (const Size(800, 360), 2.0),
  ]) {
    testWidgets('矮视口或大字号时操作按钮固定在对话框底部 $size/$scale', (tester) async {
      await pumpDialog(
        tester,
        textScaler: TextScaler.linear(scale),
        size: size,
      );

      // Actions 不进滚动流：无需任何滚动即可直接点到。
      final confirm = find.text('删除');
      expect(confirm.hitTestable(), findsOneWidget);
      final confirmRect = tester.getRect(confirm);
      final dialogRect = tester.getRect(find.byType(AppDialog));
      expect(confirmRect.bottom, lessThan(dialogRect.bottom));
      expect(
        confirmRect.bottom,
        greaterThan(dialogRect.top + dialogRect.height * 0.5),
        reason: '按钮应靠近对话框底部而不是跟随内容滚出视口',
      );

      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(find.byType(AppDialog), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
