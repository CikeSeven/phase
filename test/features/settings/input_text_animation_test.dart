import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/widgets/app_elastic_switch.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/features/chat/chat_animated_text_field.dart';
import 'package:phase/features/chat/chat_input_bar.dart';
import 'package:phase/features/settings/input_text_animation_controller.dart';
import 'package:phase/features/settings/settings_page.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../tools/tool_loop_harness.dart';

class _FailingInputAnimationStorage extends SettingsStorage {
  _FailingInputAnimationStorage(super.prefs);

  int writeCalls = 0;

  @override
  Future<void> writeInputTextAnimationEnabled(bool enabled) async {
    writeCalls++;
    throw const StorageFailure('输入框文字动画设置保存失败');
  }
}

Future<void> _pumpPage(
  WidgetTester tester,
  ProviderContainer container,
  Widget page, {
  bool dark = false,
}) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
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
    testWidgets('设置首页切换输入框文字动画并持久化，同步控制输入与删除动效 (${dark ? '深色' : '浅色'})', (
      tester,
    ) async {
      late ToolLoopHarness h;
      await tester.runAsync(() async {
        h = await ToolLoopHarness.create(registry: ToolRegistry([]));
      });
      await _pumpPage(tester, h.container, const SettingsPage(), dark: dark);

      final row = find.byKey(const ValueKey('settings-input-text-animation'));
      await tester.scrollUntilVisible(
        row,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(row, findsOneWidget);
      expect(
        find.descendant(of: row, matching: find.text('输入框文字动画')),
        findsOneWidget,
      );

      final switchFinder = find.byKey(
        const ValueKey('settings-input-text-animation-switch'),
      );
      expect(tester.widget<AppElasticSwitch>(switchFinder).value, isTrue);
      expect(h.container.read(inputTextAnimationControllerProvider), isTrue);

      // 关闭开关并验证持久化。
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(tester.widget<AppElasticSwitch>(switchFinder).value, isFalse);
      expect(h.container.read(inputTextAnimationControllerProvider), isFalse);
      final prefs = await tester.runAsync(SharedPreferences.getInstance);
      expect(prefs!.getBool('input_text_animation_v1'), isFalse);

      // 切换到 ChatInputBar 验证关闭状态下输入与删除均不播放文字动效。
      await _pumpPage(
        tester,
        h.container,
        const Scaffold(
          body: Align(alignment: Alignment.bottomCenter, child: ChatInputBar()),
        ),
        dark: dark,
      );
      final fieldState = tester.state<ChatAnimatedTextFieldState>(
        find.byType(ChatAnimatedTextField),
      );
      final textField = tester.widget<TextField>(
        find.byKey(const ValueKey('chat-message-input')),
      );
      final controller = textField.controller!;
      expect(textField.showCursor, isTrue);

      controller.value = const TextEditingValue(
        text: '测试输入',
        selection: TextSelection.collapsed(offset: 4),
      );
      await tester.pump();
      expect(fieldState.debugEngine.entering, isEmpty);
      expect(fieldState.debugIsTicking, isFalse);

      controller.value = const TextEditingValue(
        text: '测试输',
        selection: TextSelection.collapsed(offset: 3),
      );
      await tester.pump();
      expect(fieldState.debugEngine.ghosts, isEmpty);
      expect(fieldState.debugIsTicking, isFalse);

      // 重新开启后输入与删除均恢复动效。
      await h.container
          .read(inputTextAnimationControllerProvider.notifier)
          .setEnabled(true);
      await tester.pump();
      expect(prefs.getBool('input_text_animation_v1'), isTrue);

      controller.value = const TextEditingValue(
        text: '测试输入',
        selection: TextSelection.collapsed(offset: 4),
      );
      await tester.pump();
      expect(fieldState.debugEngine.entering.length, 1);
      expect(fieldState.debugIsTicking, isTrue);
      await tester.pumpAndSettle();

      controller.value = const TextEditingValue(
        text: '测试输',
        selection: TextSelection.collapsed(offset: 3),
      );
      await tester.pump();
      expect(fieldState.debugEngine.ghosts.length, 1);
      expect(fieldState.debugIsTicking, isTrue);
      await tester.pumpAndSettle();
      expect(fieldState.debugEngine.ghosts, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('设置搜索可检索输入框文字动画并直接切换开关', (tester) async {
    late ToolLoopHarness h;
    await tester.runAsync(() async {
      h = await ToolLoopHarness.create(registry: ToolRegistry([]));
    });
    await _pumpPage(tester, h.container, const SettingsPage());

    await tester.tap(find.byKey(const ValueKey('settings-search-field')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '剪线');
    await tester.pumpAndSettle();

    expect(find.text('输入框文字动画'), findsOneWidget);
    expect(find.textContaining('当前：已开启'), findsOneWidget);

    await tester.tap(find.text('输入框文字动画'));
    await tester.pumpAndSettle();
    expect(h.container.read(inputTextAnimationControllerProvider), isFalse);
    expect(find.textContaining('当前：已关闭'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('持久化写入失败时保持原状态并展示错误提示', (tester) async {
    late ToolLoopHarness h;
    await tester.runAsync(() async {
      h = await ToolLoopHarness.create(registry: ToolRegistry([]));
    });
    final prefs = await tester.runAsync(SharedPreferences.getInstance);
    final failingStorage = _FailingInputAnimationStorage(prefs!);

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

    final row = find.byKey(const ValueKey('settings-input-text-animation'));
    await tester.scrollUntilVisible(
      row,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();

    await tester.tap(row);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final scopedContainer = ProviderScope.containerOf(
      tester.element(find.byType(SettingsPage)),
    );
    expect(failingStorage.writeCalls, 1);
    expect(scopedContainer.read(inputTextAnimationControllerProvider), isTrue);
    expect(find.text(const StorageFailure('').userMessage), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
