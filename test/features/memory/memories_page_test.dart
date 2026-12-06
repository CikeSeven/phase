import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/permission_mode.dart';
import 'package:phase/data/repositories/memory_repository.dart';
import 'package:phase/features/chat/chat_controller.dart';
import 'package:phase/features/chat/chat_input_bar.dart';
import 'package:phase/features/memory/memories_page.dart';
import 'package:phase/features/tools/tool.dart';

import '../tools/tool_loop_harness.dart';

Future<void> _pumpPage(
  WidgetTester tester,
  ToolLoopHarness h,
  Widget child,
  double scale,
  bool dark,
) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: h.container,
      child: MaterialApp(
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: child,
      ),
    ),
  );
  for (var i = 0; i < 3; i++) {
    await tester.pump();
    await tester.runAsync(
      () async => Future<void>.delayed(const Duration(milliseconds: 40)),
    );
  }
  await tester.pumpAndSettle();
}

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(
    finder,
    160,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder.hitTestable());
  await tester.pumpAndSettle();
}

void main() {
  for (final (size, scale, dark) in [
    (const Size(360, 800), 1.0, false),
    (const Size(360, 800), 1.0, true),
    (const Size(320, 700), 2.0, false),
    (const Size(800, 360), 2.0, true),
  ]) {
    testWidgets('记忆表单可滚动取消保存并删除 $size $scale $dark', (tester) async {
      late ToolLoopHarness h;
      await tester.runAsync(() async {
        h = await ToolLoopHarness.create(registry: ToolRegistry([]));
      });
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);

      await _pumpPage(tester, h, const MemoriesPage(), scale, dark);
      final contentField = find.widgetWithText(TextField, '写入长期偏好或项目事实');
      await tester.tap(find.byTooltip('添加记忆'));
      await tester.pumpAndSettle();
      await tester.enterText(contentField, '新记忆');
      await tester.tap(find.text('取消').last);
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        expect(await MemoryRepository(h.database).watch().first, isEmpty);
      });
      await tester.tap(find.byTooltip('添加记忆'));
      await tester.pumpAndSettle();
      await tester.enterText(contentField, '用户选择的长期偏好');
      await tester.ensureVisible(find.text('保存'));
      await tester.tap(find.text('保存'));
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pumpAndSettle();
      expect(find.text('用户选择的长期偏好'), findsOneWidget);
      await _tapVisible(tester, find.text('用户选择的长期偏好'));
      await tester.enterText(contentField, '修改后的偏好');
      await tester.ensureVisible(find.text('保存'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pumpAndSettle();
      expect(find.text('修改后的偏好'), findsOneWidget);
      await _tapVisible(tester, find.text('修改后的偏好'));
      await tester.ensureVisible(find.text('删除'));
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(find.text('删除记忆？'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '删除'));
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        expect(await MemoryRepository(h.database).watch().first, isEmpty);
      });
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('输入栏审批与放行模式显式切换且触区无溢出 $size $scale $dark', (tester) async {
      late ToolLoopHarness h;
      await tester.runAsync(() async {
        h = await ToolLoopHarness.create(registry: ToolRegistry([]));
      });
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      await _pumpPage(
        tester,
        h,
        const Scaffold(
          body: Align(alignment: Alignment.bottomCenter, child: ChatInputBar()),
        ),
        scale,
        dark,
      );
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('chat-agent-mode')));
      await tester.pumpAndSettle();
      expect(find.text('审批'), findsWidgets);
      expect(find.text('放行'), findsOneWidget);
      expect(
        h.container.read(conversationPermissionsProvider).value!.mode,
        PermissionMode.basic,
      );
      await tester.tap(
        find.byKey(const ValueKey('permission-mode-fullAccess')),
      );
      await tester.pumpAndSettle();
      expect(
        h.container.read(conversationPermissionsProvider).value!.mode,
        PermissionMode.fullAccess,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
