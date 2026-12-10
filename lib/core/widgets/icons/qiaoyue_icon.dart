// 巧月丝线图标组件：用法对齐 Flutter `Icon`，由 CustomPaint 绘制 24 网格路径。
//
// 输入：`QiaoyueIconData`（生成常量）、尺寸与颜色（缺省读 IconTheme）；
// 输出：描边主体 + 结 + 实心填充；`active` 时只有结转茜色。
// 线宽按光学尺寸取：16dp 及以下 1.75，其余 1.5（网格单位，随尺寸等比缩放）。
import 'package:flutter/widgets.dart';

import '../../theme/qiaoyue_colors.dart';
import 'qiaoyue_icon_data.dart';

/// 网格边长：所有路径坐标都落在 24 × 24 内。
const double qiaoyueIconGrid = 24;

/// 光学线宽：小尺寸补粗，保证 16dp 下仍有约 1.2px 的笔画。
double qiaoyueStrokeWidthFor(double size) => size <= 16 ? 1.75 : 1.5;

class QiaoyueIcon extends StatelessWidget {
  const QiaoyueIcon(
    this.icon, {
    super.key,
    this.size,
    this.color,
    this.active = false,
    this.semanticLabel,
  });

  /// 为空时只占位，与 `Icon(null)` 一致。
  final QiaoyueIconData? icon;
  final double? size;
  final Color? color;

  /// 激活态：结取茜色，主体颜色不变。
  final bool active;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final iconTheme = IconTheme.of(context);
    final iconSize = size ?? iconTheme.size ?? qiaoyueIconGrid;
    final iconColor = resolveQiaoyueIconColor(context, color);
    final data = icon;
    final Widget painted = SizedBox.square(
      dimension: iconSize,
      child: data == null
          ? null
          : CustomPaint(
              painter: QiaoyueIconPainter(
                icon: data,
                color: iconColor,
                knotColor: active ? context.qy.accent : iconColor,
                strokeWidth: qiaoyueStrokeWidthFor(iconSize),
              ),
            ),
    );
    return Semantics(
      label: semanticLabel,
      child: ExcludeSemantics(child: painted),
    );
  }
}

/// 按 `Icon` 的规则解析颜色：显式颜色优先，否则取 IconTheme，并叠加主题透明度。
Color resolveQiaoyueIconColor(BuildContext context, Color? color) {
  final iconTheme = IconTheme.of(context);
  final base = color ?? iconTheme.color ?? context.qy.ink;
  final opacity = iconTheme.opacity ?? 1;
  return opacity == 1 ? base : base.withValues(alpha: base.a * opacity);
}

/// 在已缩放到 24 网格的画布上画一枚静态图标；动效的 `base` 图层也走这里。
void paintQiaoyueIcon(
  Canvas canvas,
  QiaoyueIconData icon, {
  required Color color,
  required Color knotColor,
  required double strokeWidth,
}) {
  if (icon.stroke.isNotEmpty) {
    canvas.drawPath(icon.strokePath, qiaoyueStrokePaint(color, strokeWidth));
  }
  if (icon.fill.isNotEmpty) {
    canvas.drawPath(icon.fillPath, qiaoyueFillPaint(color));
  }
  if (icon.knot.isNotEmpty) {
    canvas.drawPath(icon.knotPath, qiaoyueFillPaint(knotColor));
  }
}

Paint qiaoyueStrokePaint(Color color, double strokeWidth) => Paint()
  ..color = color
  ..style = PaintingStyle.stroke
  ..strokeWidth = strokeWidth
  ..strokeCap = StrokeCap.round
  ..strokeJoin = StrokeJoin.round
  ..isAntiAlias = true;

Paint qiaoyueFillPaint(Color color) => Paint()
  ..color = color
  ..style = PaintingStyle.fill
  ..isAntiAlias = true;

class QiaoyueIconPainter extends CustomPainter {
  const QiaoyueIconPainter({
    required this.icon,
    required this.color,
    required this.knotColor,
    required this.strokeWidth,
  });

  final QiaoyueIconData icon;
  final Color color;
  final Color knotColor;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    canvas
      ..save()
      ..scale(size.width / qiaoyueIconGrid, size.height / qiaoyueIconGrid);
    paintQiaoyueIcon(
      canvas,
      icon,
      color: color,
      knotColor: knotColor,
      strokeWidth: strokeWidth,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(QiaoyueIconPainter oldDelegate) =>
      !identical(oldDelegate.icon, icon) ||
      oldDelegate.color != color ||
      oldDelegate.knotColor != knotColor ||
      oldDelegate.strokeWidth != strokeWidth;
}
