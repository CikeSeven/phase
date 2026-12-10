import 'package:flutter/material.dart';

import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/icons/icons.dart';

/// 工作台各标签页共用的收起工作台图标按钮。
class WorkbenchCollapseIconButton extends StatelessWidget {
  const WorkbenchCollapseIconButton({required this.onPressed, super.key});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Semantics(
      button: true,
      label: '收起工作台',
      child: Tooltip(
        message: '收起工作台',
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onPressed,
          child: SizedBox(
            width: 40,
            height: 44,
            child: Center(
              child: QiaoyueIcon(
                QiaoyueIcons.workbenchClose,
                size: 20,
                color: qy.ink,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 170×110 巧月丝线插画（严格复刻设计稿 05 / 06 SVG 贝塞尔路径与节点坐标）。
class WorkbenchSilkThreadIllustration extends StatelessWidget {
  const WorkbenchSilkThreadIllustration({
    required this.threadColor,
    required this.accentColor,
    required this.bgColor,
    required this.hollowNode,
    super.key,
  });

  final Color threadColor;
  final Color accentColor;
  final Color bgColor;
  final bool hollowNode;

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: SizedBox(
        width: 170,
        height: 110,
        child: CustomPaint(
          painter: _SilkThreadPainter(
            threadColor: threadColor,
            accentColor: accentColor,
            bgColor: bgColor,
            hollowNode: hollowNode,
          ),
        ),
      ),
    );
  }
}

class _SilkThreadPainter extends CustomPainter {
  const _SilkThreadPainter({
    required this.threadColor,
    required this.accentColor,
    required this.bgColor,
    required this.hollowNode,
  });

  final Color threadColor;
  final Color accentColor;
  final Color bgColor;
  final bool hollowNode;

  @override
  void paint(Canvas canvas, Size size) {
    // M4 98 C 40 98, 52 24, 96 36 S 146 84, 160 18
    // 平滑二段三次贝塞尔：控制点 1 = 2*(96,36) - (52,24) = (140, 48)。
    final path = Path()
      ..moveTo(4, 98)
      ..cubicTo(40, 98, 52, 24, 96, 36)
      ..cubicTo(140, 48, 146, 84, 160, 18);
    canvas.drawPath(
      path,
      Paint()
        ..color = threadColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round,
    );

    if (hollowNode) {
      canvas.drawCircle(const Offset(70, 62), 4, Paint()..color = bgColor);
      canvas.drawCircle(
        const Offset(70, 62),
        4,
        Paint()
          ..color = threadColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
    } else {
      canvas.save();
      canvas.translate(70, 62);
      canvas.rotate(0.7853981633974483); // 45°
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(-4, -4, 8, 8),
          const Radius.circular(2),
        ),
        Paint()..color = threadColor,
      );
      canvas.restore();
    }

    canvas.drawCircle(const Offset(160, 18), 5, Paint()..color = accentColor);
  }

  @override
  bool shouldRepaint(_SilkThreadPainter oldDelegate) =>
      threadColor != oldDelegate.threadColor ||
      accentColor != oldDelegate.accentColor ||
      bgColor != oldDelegate.bgColor ||
      hollowNode != oldDelegate.hollowNode;
}
