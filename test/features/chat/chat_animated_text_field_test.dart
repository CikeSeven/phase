import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/theme/qiaoyue_colors.dart';
import 'package:phase/features/chat/chat_animated_text_field.dart';
import 'package:phase/features/chat/chat_input_motion_engine.dart';
import 'package:phase/features/chat/chat_input_surface.dart';

void main() {
  Widget buildHarness({
    required ChatAnimatedInputController controller,
    required FocusNode focusNode,
    bool dark = false,
    bool reduced = false,
    bool accessible = false,
    bool animateText = true,
    TextDirection textDirection = TextDirection.ltr,
  }) {
    return MaterialApp(
      theme: dark ? AppTheme.dark() : AppTheme.light(),
      builder: (context, child) => Directionality(
        textDirection: textDirection,
        child: MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: reduced,
            accessibleNavigation: accessible,
          ),
          child: child!,
        ),
      ),
      home: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: SizedBox(
            width: 360,
            child: Builder(
              builder: (context) {
                final qy = context.qy;
                return ChatInputSurface(
                  focused: focusNode.hasFocus,
                  child: ChatAnimatedTextField(
                    fieldKey: const ValueKey('chat-message-input'),
                    controller: controller,
                    focusNode: focusNode,
                    animateText: animateText,
                    style: TextStyle(
                      fontSize: 16,
                      height: 24 / 16,
                      color: qy.ink,
                    ),
                    hintText: '输入消息…',
                    hintStyle: TextStyle(
                      fontSize: 16,
                      height: 24 / 16,
                      color: qy.ink2,
                    ),
                    contentPadding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  for (final dark in [false, true]) {
    final mode = dark ? '深色' : '浅色';

    testWidgets('$mode 输入、删除、换行高度弹簧与静置停帧均按穿针规格运作', (tester) async {
      final controller = ChatAnimatedInputController();
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await tester.pumpWidget(
        buildHarness(controller: controller, focusNode: focusNode, dark: dark),
      );
      final state = tester.state<ChatAnimatedTextFieldState>(
        find.byType(ChatAnimatedTextField),
      );
      final fieldFinder = find.byType(ChatAnimatedTextField);
      final singleLineH = tester.getSize(fieldFinder).height;

      // 聚焦后静置不空转 Ticker。
      await tester.tap(find.byKey(const ValueKey('chat-message-input')));
      await tester.pumpAndSettle();
      expect(focusNode.hasFocus, isTrue);
      expect(state.debugIsTicking, isFalse);

      // 输入文字触发入场动效与实线针脚，且动效期间光标与字形基线零垂直漂移（不出现先下偏再上移归位）。
      controller.value = const TextEditingValue(
        text: '七夕快乐',
        selection: TextSelection.collapsed(offset: 4),
      );
      await tester.pump();
      expect(state.debugEngine.entering.length, 4);
      expect(state.debugEngine.burstOn, isTrue);
      expect(state.debugIsTicking, isTrue);
      final enteringCaretY = state.debugEngine.caretY.x;
      expect(enteringCaretY, closeTo(0.0, 0.05));
      expect(tester.getSize(fieldFinder).height, closeTo(singleLineH, 0.5));

      // 按 60Hz 推进 22 帧（约 352ms > 48ms 错峰 + 220ms 入场），入场字形应全部完成，
      // 动效中与稳态的光标纵坐标始终贴合基线（允许半物理像素取整，绝不再现 4dp 下偏）；
      // 停手 650ms 后实线收线入针并彻底停止 Ticker。
      for (var i = 0; i < 22; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(state.debugEngine.caretY.x, closeTo(0.0, 0.5));
      }
      expect(state.debugEngine.entering, isEmpty);
      expect(state.debugEngine.caretY.x, closeTo(enteringCaretY, 0.5));
      await tester.pump(const Duration(milliseconds: 660));
      await tester.pumpAndSettle();
      expect(state.debugEngine.burstOn, isFalse);
      expect(state.debugIsTicking, isFalse);

      // 增至 3 行触发高度弹簧平滑抬升并产生轻微过冲（约 3%），最终稳态收敛。
      controller.value = const TextEditingValue(
        text: '第一行\n第二行\n第三行',
        selection: TextSelection.collapsed(offset: 11),
      );
      await tester.pump();
      var peakHeight = singleLineH;
      for (var i = 0; i < 25; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        final h = tester.getSize(fieldFinder).height;
        if (h > peakHeight) peakHeight = h;
      }
      await tester.pumpAndSettle();
      final threeLineH = tester.getSize(fieldFinder).height;
      expect(threeLineH, greaterThan(singleLineH + 30));
      expect(peakHeight, greaterThan(threeLineH + 0.5));
      expect(state.debugIsTicking, isFalse);

      // 移动选区进入 nav 导航态并驱动光标弹簧，收敛后停帧。
      controller.value = const TextEditingValue(
        text: '第一行\n第二行\n第三行',
        selection: TextSelection.collapsed(offset: 1),
      );
      await tester.pump();
      expect(state.debugEngine.mode, StitchEditMode.nav);
      expect(state.debugIsTicking, isTrue);
      await tester.pumpAndSettle();
      expect(state.debugIsTicking, isFalse);

      // 停手 500ms 后启动 200ms 光标渐隐闪烁，一旦再次输入立即恢复常亮。
      await tester.pump(const Duration(milliseconds: 510));
      await tester.pump(const Duration(milliseconds: 100));
      expect(state.debugEngine.blinkOpacity, lessThan(1.0));
      controller.value = const TextEditingValue(
        text: '第一行！\n第二行\n第三行',
        selection: TextSelection.collapsed(offset: 4),
      );
      await tester.pump();
      expect(state.debugEngine.blinkOpacity, 1.0);
      await tester.pumpAndSettle();

      // 超过 5 行后高度封顶，不无限撑高。
      controller.value = const TextEditingValue(
        text: '1\n2\n3\n4\n5\n6\n7\n8',
        selection: TextSelection.collapsed(offset: 15),
      );
      await tester.pumpAndSettle();
      final cappedH = tester.getSize(fieldFinder).height;
      expect(cappedH, greaterThan(threeLineH));

      // 删除一字产生剪线残影并在 180ms 后自动清理。
      controller.value = const TextEditingValue(
        text: '1\n2\n3\n4\n5\n6\n7\n',
        selection: TextSelection.collapsed(offset: 14),
      );
      await tester.pump();
      expect(state.debugEngine.ghosts.length, 1);
      await tester.pumpAndSettle();
      expect(state.debugEngine.ghosts, isEmpty);
      expect(state.debugIsTicking, isFalse);

      // 发送清空走即时路径，不产生删除残影且平滑收回单行高度。
      controller.clearInstant();
      await tester.pump();
      expect(state.debugEngine.ghosts, isEmpty);
      await tester.pumpAndSettle();
      expect(tester.getSize(fieldFinder).height, closeTo(singleLineH, 1.0));
      expect(state.debugIsTicking, isFalse);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('减少动态效果即时切换且不启动 Ticker，辅助导航不误关动效', (tester) async {
    final controller = ChatAnimatedInputController();
    final focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);

    await tester.pumpWidget(
      buildHarness(controller: controller, focusNode: focusNode, reduced: true),
    );
    final state = tester.state<ChatAnimatedTextFieldState>(
      find.byType(ChatAnimatedTextField),
    );
    final field = tester.widget<TextField>(
      find.byKey(const ValueKey('chat-message-input')),
    );
    expect(field.showCursor, isTrue);
    expect(field.decoration!.hintText, '输入消息…');

    controller.value = const TextEditingValue(
      text: '第一行\n第二行',
      selection: TextSelection.collapsed(offset: 7),
    );
    await tester.pump();
    expect(state.debugEngine.entering, isEmpty);
    expect(state.debugIsTicking, isFalse);

    // 仅开启 accessibleNavigation 时不关闭穿针动效。
    await tester.pumpWidget(
      buildHarness(
        controller: controller,
        focusNode: focusNode,
        reduced: false,
        accessible: true,
      ),
    );
    controller.value = const TextEditingValue(
      text: '第一行\n第二行！',
      selection: TextSelection.collapsed(offset: 8),
    );
    await tester.pump();
    expect(state.debugEngine.entering.length, 1);
    expect(state.debugIsTicking, isTrue);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('5 万字超长内容下增删、导航与清空流畅无异常且静止后停帧', (tester) async {
    final controller = ChatAnimatedInputController();
    final focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);

    await tester.pumpWidget(
      buildHarness(controller: controller, focusNode: focusNode),
    );
    final state = tester.state<ChatAnimatedTextFieldState>(
      find.byType(ChatAnimatedTextField),
    );
    await tester.tap(find.byKey(const ValueKey('chat-message-input')));
    await tester.pumpAndSettle();

    final megaText = List<String>.generate(
      1600,
      (i) => '第$i行：相月穿针超长文档滚动与局部编辑性能验证内容。\n',
    ).join();
    expect(megaText.length, greaterThan(45000));

    // 大段粘贴后迅速完成绘制且活跃字数受预算严格约束。
    controller.value = TextEditingValue(
      text: megaText,
      selection: TextSelection.collapsed(offset: megaText.length),
    );
    await tester.pump();
    expect(
      state.debugEngine.entering.length,
      lessThanOrEqualTo(StitchInputMotionSpec.maxBulkTailAnimateChars),
    );
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pumpAndSettle();
    expect(state.debugIsTicking, isFalse);

    // 在 5 万字末尾继续单字输入与退格。
    final withExtra = '$megaText月';
    controller.value = TextEditingValue(
      text: withExtra,
      selection: TextSelection.collapsed(offset: withExtra.length),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    expect(state.debugEngine.entering.length, 1);

    controller.value = TextEditingValue(
      text: megaText,
      selection: TextSelection.collapsed(offset: megaText.length),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    expect(state.debugEngine.ghosts.length, 1);

    // 全选清空 5 万字：此前 32ms 的单字残影仍在场，本次新增不超过 24 字，总残影严格受预算保护。
    controller.value = const TextEditingValue(
      text: '',
      selection: TextSelection.collapsed(offset: 0),
    );
    await tester.pump();
    expect(
      state.debugEngine.ghosts.length,
      lessThanOrEqualTo(StitchInputMotionSpec.maxBulkDeleteGhosts + 1),
    );
    expect(
      state.debugEngine.ghosts.length,
      lessThanOrEqualTo(StitchInputMotionSpec.maxActiveGhosts),
    );
    await tester.pumpAndSettle();
    expect(state.debugEngine.ghosts, isEmpty);
    expect(state.debugIsTicking, isFalse);

    // 静置状态下全选清空 5 万字，仅生成不超过 maxBulkDeleteGhosts (24) 个残影。
    controller.setValueInstant(
      TextEditingValue(
        text: megaText,
        selection: TextSelection.collapsed(offset: megaText.length),
      ),
    );
    await tester.pump();
    controller.value = const TextEditingValue(
      text: '',
      selection: TextSelection.collapsed(offset: 0),
    );
    await tester.pump();
    expect(
      state.debugEngine.ghosts.length,
      lessThanOrEqualTo(StitchInputMotionSpec.maxBulkDeleteGhosts),
    );
    await tester.pumpAndSettle();
    expect(state.debugEngine.ghosts, isEmpty);
    expect(state.debugIsTicking, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('animateText 关闭时输入与删除均不播放动效，运行中切换即时生效', (tester) async {
    final controller = ChatAnimatedInputController();
    final focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);

    await tester.pumpWidget(
      buildHarness(
        controller: controller,
        focusNode: focusNode,
        animateText: false,
      ),
    );
    final state = tester.state<ChatAnimatedTextFieldState>(
      find.byType(ChatAnimatedTextField),
    );
    final field = tester.widget<TextField>(
      find.byKey(const ValueKey('chat-message-input')),
    );
    expect(field.showCursor, isTrue);
    expect(field.decoration!.hintText, '输入消息…');

    // 关闭开关后：输入与删除均不建入场字、不建剪线残影且不启动 Ticker。
    controller.value = const TextEditingValue(
      text: '整理会议纪要',
      selection: TextSelection.collapsed(offset: 6),
    );
    await tester.pump();
    expect(state.debugEngine.entering, isEmpty);
    expect(state.debugIsTicking, isFalse);

    controller.value = const TextEditingValue(
      text: '整理会议纪',
      selection: TextSelection.collapsed(offset: 5),
    );
    await tester.pump();
    expect(state.debugEngine.ghosts, isEmpty);
    expect(state.debugIsTicking, isFalse);

    // 重新开启开关：输入与删除均恢复动画。
    await tester.pumpWidget(
      buildHarness(
        controller: controller,
        focusNode: focusNode,
        animateText: true,
      ),
    );
    controller.value = const TextEditingValue(
      text: '整理会议纪要',
      selection: TextSelection.collapsed(offset: 6),
    );
    await tester.pump();
    expect(state.debugEngine.entering.length, 1);
    expect(state.debugIsTicking, isTrue);

    // 动效进行中关闭开关：立即清空活跃字形并停止 Ticker。
    await tester.pumpWidget(
      buildHarness(
        controller: controller,
        focusNode: focusNode,
        animateText: false,
      ),
    );
    expect(state.debugEngine.entering, isEmpty);
    expect(state.debugEngine.ghosts, isEmpty);
    expect(state.debugIsTicking, isFalse);

    // 再次开启并删除，确认删除剪线残影正常生成并在 180ms 后结束。
    await tester.pumpWidget(
      buildHarness(
        controller: controller,
        focusNode: focusNode,
        animateText: true,
      ),
    );
    controller.value = const TextEditingValue(
      text: '整理会议纪',
      selection: TextSelection.collapsed(offset: 5),
    );
    await tester.pump();
    expect(state.debugEngine.ghosts.length, 1);
    expect(state.debugIsTicking, isTrue);
    await tester.pumpAndSettle();
    expect(state.debugEngine.ghosts, isEmpty);
    expect(state.debugIsTicking, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('选区删除、彩色 Emoji 与 RTL 文本剪线退场绘制全程无异常', (tester) async {
    final controller = ChatAnimatedInputController();
    final focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);

    await tester.pumpWidget(
      buildHarness(
        controller: controller,
        focusNode: focusNode,
        dark: true,
        textDirection: TextDirection.rtl,
      ),
    );
    final state = tester.state<ChatAnimatedTextFieldState>(
      find.byType(ChatAnimatedTextField),
    );
    await tester.tap(find.byKey(const ValueKey('chat-message-input')));
    await tester.pumpAndSettle();

    controller.setValueInstant(
      const TextEditingValue(
        text: 'مرحبا 😀整理这周的会议纪要',
        selection: TextSelection.collapsed(offset: 16),
      ),
    );
    await tester.pump();

    // 选区删除含彩色 Emoji 与中文（共 10 个字素簇），推进多帧覆盖剪口保持、张开、淡出与移除阶段。
    controller.value = const TextEditingValue(
      text: 'مرحبا ',
      selection: TextSelection.collapsed(offset: 6),
    );
    await tester.pump();
    expect(state.debugEngine.ghosts.length, 10);
    for (var i = 0; i < 16; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pumpAndSettle();
    expect(state.debugEngine.ghosts, isEmpty);
    expect(state.debugIsTicking, isFalse);
    expect(tester.takeException(), isNull);
  });
}
