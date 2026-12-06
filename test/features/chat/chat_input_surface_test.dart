import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_motion.dart';
import 'package:phase/core/theme/app_radius.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/theme/qiaoyue_colors.dart';
import 'package:phase/features/chat/chat_input_surface.dart';

void main() {
  for (final dark in [false, true]) {
    final mode = dark ? '深色' : '浅色';
    final theme = dark ? AppTheme.dark() : AppTheme.light();

    Future<void> pumpSurface(
      WidgetTester tester, {
      bool focused = false,
      bool reduced = false,
      bool accessible = false,
    }) => tester.pumpWidget(
      MaterialApp(
        theme: theme,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: reduced,
            accessibleNavigation: accessible,
          ),
          child: child!,
        ),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 300,
              child: ChatInputSurface(
                focused: focused,
                child: const Text('输入消息…'),
              ),
            ),
          ),
        ),
      ),
    );

    AnimatedContainer surfaceBox(WidgetTester tester) =>
        tester.widget<AnimatedContainer>(
          find.descendant(
            of: find.byType(ChatInputSurface),
            matching: find.byType(AnimatedContainer),
          ),
        );

    testWidgets('$mode 输入栏采用巧月实底与圆角描边，不使用毛玻璃模糊', (tester) async {
      await pumpSurface(tester);
      final qy = tester.element(find.byType(ChatInputSurface)).qy;
      expect(find.byType(BackdropFilter), findsNothing);
      final container = surfaceBox(tester);
      expect(container.clipBehavior, Clip.antiAlias);
      expect(container.duration, AppMotion.colorTransition);
      final decoration = container.decoration! as BoxDecoration;
      expect(decoration.color, qy.surface);
      expect(decoration.color!.a, 1);
      expect(decoration.borderRadius, AppRadius.panelAll);
      expect(decoration.border, Border.all(color: qy.line, width: 1));
      expect(find.text('输入消息…'), findsOneWidget);

      await pumpSurface(tester, focused: true);
      final focusedDecoration = surfaceBox(tester).decoration! as BoxDecoration;
      expect(focusedDecoration.border, Border.all(color: qy.ink, width: 1.5));
      expect(tester.takeException(), isNull);
    });

    testWidgets('$mode 减少动态时切换聚焦动画归零，辅助导航不误关动效', (tester) async {
      await pumpSurface(tester, focused: true, reduced: true);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(surfaceBox(tester).duration, Duration.zero);
      expect((surfaceBox(tester).decoration! as BoxDecoration).color!.a, 1);

      await pumpSurface(tester, focused: true, accessible: true);
      expect(surfaceBox(tester).duration, AppMotion.colorTransition);
      expect(tester.takeException(), isNull);
    });
  }
}
