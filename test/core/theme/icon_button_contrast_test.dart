import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/widgets/icons/icons.dart';
import 'package:phase/core/widgets/icons/qiaoyue_icon.dart';

import '../../support/qiaoyue_icon_finders.dart';

void main() {
  for (final theme in [AppTheme.light(), AppTheme.dark()]) {
    testWidgets('${theme.brightness} 填色发送按钮图标保持可见对比度', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: Center(
              child: IconButton.filled(
                tooltip: '发送',
                onPressed: () {},
                icon: const QiaoyueIcon(QiaoyueIcons.send),
              ),
            ),
          ),
        ),
      );
      final icon = find.byQiaoyueIcon(QiaoyueIcons.send);
      // 丝线图标用 CustomPaint 绘制，前景色取自实际绘制它的 painter。
      final paint = tester.widget<CustomPaint>(
        find.descendant(of: icon, matching: find.byType(CustomPaint)),
      );
      final material = tester.widget<Material>(
        find.ancestor(of: icon, matching: find.byType(Material)).first,
      );
      final background = material.color!;
      final foreground = (paint.painter! as QiaoyueIconPainter).color;
      final front = Color.alphaBlend(foreground, background).computeLuminance();
      final back = background.computeLuminance();
      final ratio =
          (math.max(front, back) + 0.05) / (math.min(front, back) + 0.05);
      expect(ratio, greaterThanOrEqualTo(3));
    });
  }
}
