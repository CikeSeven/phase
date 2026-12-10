import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_motion.dart';
import 'package:phase/core/theme/app_radius.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/theme/qiaoyue_colors.dart';
import 'package:phase/data/models/generating_send_mode.dart';
import 'package:phase/features/chat/chat_send_button.dart';
import 'package:phase/core/widgets/icons/icons.dart';

import '../../support/qiaoyue_icon_finders.dart';

void main() {
  for (final dark in [false, true]) {
    final mode = dark ? '深色' : '浅色';

    testWidgets('$mode 44dp 圆角色面和 20dp 图标，按压取消与边缘点击正确', (tester) async {
      var calls = 0;
      await _pump(
        tester,
        dark: dark,
        child: ChatSendButton(isGenerating: false, onPressed: () => calls++),
      );
      final button = find.byType(ChatSendButton);
      final rect = tester.getRect(button);
      expect(rect.size, const Size.square(44));
      expect(
        tester.getSize(find.byQiaoyueIcon(QiaoyueIcons.send)),
        const Size.square(20),
      );
      final decoration =
          tester.widget<AnimatedContainer>(_container()).decoration!
              as BoxDecoration;
      expect(decoration.borderRadius, AppRadius.controlAll);

      final press = await tester.startGesture(rect.center);
      await tester.pump();
      await tester.pump(AppMotion.effects);
      expect(calls, 0);
      expect(tester.getRect(button), rect);
      await press.cancel();
      await tester.pumpAndSettle();
      expect(calls, 0);

      final edge = Offset(rect.left + 2, rect.center.dy);
      await tester.tapAt(edge);
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(tester.getRect(button), rect);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$mode 发送箭头与停止方块双向旋缩过渡，动画中立即响应停止且触区稳定', (tester) async {
      var generating = false;
      var sends = 0;
      var stops = 0;
      await _pump(
        tester,
        dark: dark,
        child: StatefulBuilder(
          builder: (context, setState) => ChatSendButton(
            isGenerating: generating,
            onPressed: () => setState(() {
              if (generating) {
                stops++;
              } else {
                sends++;
              }
              generating = !generating;
            }),
          ),
        ),
      );
      final button = find.byType(ChatSendButton);
      final rect = tester.getRect(button);
      await tester.tap(find.byTooltip('发送'));
      await tester.pump();
      expect(sends, 1);
      expect(stops, 0);
      expect(find.byTooltip('停止生成'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 80));
      // 透明度 200ms 交叉期间发送箭头与停止方块同时可见。
      expect(find.byKey(const ValueKey(false)), findsOneWidget);
      expect(find.byKey(const ValueKey(true)), findsOneWidget);
      expect(tester.getRect(button), rect);

      // 无需等待箭头退场就能停止，不重放发送回调。
      await tester.tap(find.byTooltip('停止生成'));
      await tester.pump();
      expect(sends, 1);
      expect(stops, 1);
      expect(find.byTooltip('发送'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey(false)), findsOneWidget);
      expect(find.byKey(const ValueKey(true)), findsNothing);
      expect(tester.getRect(button), rect);
      expect(tester.binding.transientCallbackCount, 0);

      await tester.tap(button);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$mode 发送与停止采用巧月墨底高对比配色，停止后恢复发送图标', (tester) async {
      var generating = false;
      await _pump(
        tester,
        dark: dark,
        child: StatefulBuilder(
          builder: (context, setState) => ChatSendButton(
            isGenerating: generating,
            onPressed: () => setState(() => generating = !generating),
          ),
        ),
      );
      final qy = tester.element(find.byType(ChatSendButton)).qy;
      final sendBg =
          (tester.widget<AnimatedContainer>(_container()).decoration!
                  as BoxDecoration)
              .color!;
      final sendFg = tester
          .widget<QiaoyueAnimatedIcon>(find.byQiaoyueIcon(QiaoyueIcons.send))
          .color!;
      expect(sendBg, qy.inkBtn);
      expect(sendFg, qy.onInkBtn);
      final sendLums = [sendBg.computeLuminance(), sendFg.computeLuminance()]
        ..sort();
      expect(
        (sendLums.last + 0.05) / (sendLums.first + 0.05),
        greaterThanOrEqualTo(4.5),
      );

      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();
      final stopBox = tester.widget<Container>(
        find.byKey(const ValueKey(true)),
      );
      final stopFg = (stopBox.decoration! as BoxDecoration).color!;
      expect(stopFg, qy.onInkBtn);

      await tester.tap(find.byTooltip('停止生成'));
      await tester.pumpAndSettle();
      expect(find.byQiaoyueIcon(QiaoyueIcons.send), findsOneWidget);
      expect(
        (tester.widget<AnimatedContainer>(_container()).decoration!
                as BoxDecoration)
            .color,
        sendBg,
      );
      expect(tester.takeException(), isNull);
    });
  }

  for (final accessible in [false, true]) {
    testWidgets('切换减少动画偏好立即清理退场图标（辅助导航：$accessible）', (tester) async {
      var reduced = false;
      var generating = false;
      late StateSetter update;
      await _pump(
        tester,
        child: StatefulBuilder(
          builder: (context, setState) {
            update = setState;
            return MediaQuery(
              data: MediaQuery.of(context).copyWith(
                disableAnimations: reduced,
                accessibleNavigation: accessible,
              ),
              child: ChatSendButton(
                isGenerating: generating,
                onPressed: () => setState(() => generating = !generating),
              ),
            );
          },
        ),
      );
      final inkWellElement = tester.element(find.byType(InkWell));
      await tester.tap(find.byTooltip('发送'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      expect(find.byKey(const ValueKey(false)), findsOneWidget);
      update(() => reduced = true);
      await tester.pump();
      expect(find.byKey(const ValueKey(false)), findsNothing);
      expect(find.byKey(const ValueKey(true)), findsOneWidget);
      expect(tester.element(find.byType(InkWell)), same(inkWellElement));
      expect(
        tester.widget<AnimatedContainer>(_container()).duration,
        Duration.zero,
      );
      await tester.pumpAndSettle();
      expect(tester.binding.transientCallbackCount, 0);

      await tester.tap(find.byTooltip('停止生成'));
      await tester.pump();
      expect(generating, isFalse);
      expect(find.byKey(const ValueKey(true)), findsNothing);
      expect(find.byKey(const ValueKey(false)), findsOneWidget);
      update(() => reduced = false);
      await tester.pumpAndSettle();
      expect(tester.element(find.byType(InkWell)), same(inkWellElement));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('键盘激活与禁用语义保留，禁用态配色正确且不触发动作', (tester) async {
    var enabled = true;
    var calls = 0;
    late StateSetter update;
    await _pump(
      tester,
      child: StatefulBuilder(
        builder: (context, setState) {
          update = setState;
          return ChatSendButton(
            isGenerating: false,
            onPressed: enabled ? () => calls++ : null,
          );
        },
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(calls, 1);

    update(() => enabled = false);
    await tester.pumpAndSettle();
    final qy = tester.element(find.byType(ChatSendButton)).qy;
    expect(
      (tester.widget<AnimatedContainer>(_container()).decoration!
              as BoxDecoration)
          .color,
      qy.disBg,
    );
    final semantics = tester.getSemantics(find.byType(ChatSendButton));
    expect(semantics.label, contains('发送'));
    expect(semantics.flagsCollection.isButton, isTrue);
    expect(semantics.flagsCollection.isEnabled, isNot(Tristate.isTrue));

    await tester.tap(find.byType(ChatSendButton));
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('生成中保持单按钮：空输入显示停止，非空按单击/长按分别触发排队与引导模式', (tester) async {
    var tapCount = 0;
    var longPressCount = 0;
    var hasContent = false;
    var tapAction = GeneratingSendAction.queue;
    late StateSetter update;

    await _pump(
      tester,
      child: StatefulBuilder(
        builder: (context, setState) {
          update = setState;
          return ChatSendButton(
            isGenerating: true,
            hasContent: hasContent,
            generatingTapAction: tapAction,
            onPressed: () => tapCount++,
            onLongPress: hasContent ? () => longPressCount++ : null,
          );
        },
      ),
    );

    // 生成中且空输入：显示停止方块，长按不触发发送。
    expect(find.byTooltip('停止生成'), findsOneWidget);
    expect(find.byKey(const ValueKey(true)), findsOneWidget);
    await tester.longPress(find.byType(ChatSendButton));
    await tester.pumpAndSettle();
    expect(longPressCount, 0);

    // 生成中且输入非空（默认单击排队、长按引导）：切回排队图标并分别触发。
    update(() => hasContent = true);
    await tester.pumpAndSettle();
    expect(find.byTooltip('加入队列（长按引导发送）'), findsOneWidget);
    expect(find.byQiaoyueIcon(QiaoyueIcons.queueSend), findsOneWidget);

    await tester.tap(find.byType(ChatSendButton));
    await tester.pumpAndSettle();
    expect(tapCount, 1);
    expect(longPressCount, 0);

    await tester.longPress(find.byType(ChatSendButton));
    await tester.pumpAndSettle();
    expect(tapCount, 1);
    expect(longPressCount, 1);

    // 切换为「单击引导、长按排队」后图标与提示同步切换。
    update(() => tapAction = GeneratingSendAction.steer);
    await tester.pumpAndSettle();
    expect(find.byTooltip('引导发送（长按加入队列）'), findsOneWidget);
    expect(find.byQiaoyueIcon(QiaoyueIcons.steerSend), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('单击发送按当前模式图标播放发送动效，停止方块不播放', (tester) async {
    var hasContent = true;
    var isGenerating = false;
    late StateSetter update;
    await _pump(
      tester,
      child: StatefulBuilder(
        builder: (context, setState) {
          update = setState;
          return ChatSendButton(
            isGenerating: isGenerating,
            hasContent: hasContent,
            generatingTapAction: GeneratingSendAction.queue,
            onPressed: () {},
          );
        },
      ),
    );
    QiaoyueAnimatedIcon sendIcon() =>
        tester.widget<QiaoyueAnimatedIcon>(find.byType(QiaoyueAnimatedIcon));
    expect(sendIcon().motion, same(QiaoyueMotions.send));
    final before = sendIcon().trigger;

    await tester.tap(find.byType(ChatSendButton));
    await tester.pump();
    expect(sendIcon().trigger, isNot(before));
    expect(tester.hasRunningAnimations, isTrue);
    await tester.pumpAndSettle();

    // 生成中非空输入切到排队图标，动效随之换成入队滑入。
    update(() => isGenerating = true);
    await tester.pumpAndSettle();
    expect(sendIcon().motion, same(QiaoyueMotions.queueSend));

    // 空输入显示停止方块：单击只停止，恢复输入后发送动效的触发值不变。
    final stopTrigger = sendIcon().trigger;
    update(() => hasContent = false);
    await tester.pumpAndSettle();
    expect(find.byType(QiaoyueAnimatedIcon), findsNothing);
    await tester.tap(find.byType(ChatSendButton));
    await tester.pumpAndSettle();
    update(() => hasContent = true);
    await tester.pumpAndSettle();
    expect(sendIcon().trigger, stopTrigger);
  });

  testWidgets('等待后台任务态延续排队模式：空输入不显示停止方块，非空单击/长按分别触发排队与立即发送', (tester) async {
    var tapCount = 0;
    var longPressCount = 0;
    var hasContent = false;
    var tapAction = GeneratingSendAction.queue;
    late StateSetter update;

    await _pump(
      tester,
      child: StatefulBuilder(
        builder: (context, setState) {
          update = setState;
          return ChatSendButton(
            isGenerating: false,
            awaitingBackgroundTasks: true,
            hasContent: hasContent,
            generatingTapAction: tapAction,
            onPressed: hasContent ? () => tapCount++ : null,
            onLongPress: hasContent ? () => longPressCount++ : null,
          );
        },
      ),
    );

    // 空输入时不误显停止方块，展示禁用态排队图标。
    expect(find.byTooltip('停止生成'), findsNothing);
    expect(find.byTooltip('加入队列（长按立即发送）'), findsOneWidget);
    expect(find.byQiaoyueIcon(QiaoyueIcons.queueSend), findsOneWidget);

    update(() => hasContent = true);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(ChatSendButton));
    await tester.pumpAndSettle();
    expect(tapCount, 1);
    expect(longPressCount, 0);

    await tester.longPress(find.byType(ChatSendButton));
    await tester.pumpAndSettle();
    expect(tapCount, 1);
    expect(longPressCount, 1);

    update(() => tapAction = GeneratingSendAction.steer);
    await tester.pumpAndSettle();
    expect(find.byTooltip('立即发送（长按加入队列）'), findsOneWidget);
    expect(find.byQiaoyueIcon(QiaoyueIcons.steerSend), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

Finder _container() => find.descendant(
  of: find.byType(ChatSendButton),
  matching: find.byType(AnimatedContainer),
);

Future<void> _pump(
  WidgetTester tester, {
  required Widget child,
  bool dark = false,
}) async {
  tester.view.physicalSize = const Size(320, 720);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: dark ? AppTheme.dark() : AppTheme.light(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(2)),
        child: child!,
      ),
      home: Scaffold(body: Center(child: child)),
    ),
  );
  await tester.pumpAndSettle();
}
