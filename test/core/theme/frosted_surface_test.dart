import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/theme/frosted_surface.dart';
import 'package:phase/core/theme/qiaoyue_colors.dart';

void main() {
  testWidgets('无 MediaQuery 时可用，常态表面不创建毛玻璃滤镜', (tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Theme(
          data: AppTheme.light(),
          child: const FrostedSurface(
            blur: 0,
            padding: EdgeInsets.all(16),
            child: Text('纸面内容'),
          ),
        ),
      ),
    );
    expect(find.byType(BackdropFilter), findsNothing);
    final material = tester.widget<Material>(find.byType(Material));
    expect(material.color, QiaoyueColors.light.surface);
    expect(material.clipBehavior, Clip.antiAlias);
    expect(tester.takeException(), isNull);
  });

  testWidgets('巧月常态表面在普通与减少动画/辅助导航下均保持实底描边无模糊', (tester) async {
    for (final (reduced, accessible) in [
      (false, false),
      (true, false),
      (false, true),
      (false, false),
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              disableAnimations: reduced,
              accessibleNavigation: accessible,
            ),
            child: child!,
          ),
          home: const Center(
            child: FrostedSurface(child: SizedBox(width: 200, height: 100)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final material = tester.widget<Material>(
        find.descendant(
          of: find.byType(FrostedSurface),
          matching: find.byType(Material),
        ),
      );
      expect(find.byType(BackdropFilter), findsNothing);
      expect(material.color, QiaoyueColors.dark.surface);
      expect(material.color!.a, 1);
      expect(
        material.animationDuration,
        reduced ? Duration.zero : kThemeChangeDuration,
      );
      expect(tester.takeException(), isNull);
    }
  });
}
