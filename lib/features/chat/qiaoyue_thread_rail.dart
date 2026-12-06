import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';

/// 丝线节点（结）形态。
enum QiaoyueKnotKind {
  /// 无节点，仅延续左侧丝线（正文段落等）。
  none,

  /// 助手轮次起笔结（进行中 / 已完成，10dp 实心茜圆）。
  startAccent,

  /// 助手轮次起笔结（失败 / 中断，10dp 实心丝线圆）。
  startMuted,

  /// 已完成思考（8dp 空心丝线圆）。
  thinkingDone,

  /// 进行中思考（10dp 空心茜圆 + 4dp 呼吸晕）。
  thinkingLive,

  /// 已完成工具（8dp 旋转 45° 实心菱形）。
  toolDone,

  /// 活跃轮中已完成工具（8dp 旋转 45° 实心茜菱形）。
  toolDoneActive,

  /// 已拒绝 / 已取消工具（8dp 旋转 45° 空心丝线菱形）。
  toolMuted,

  /// 运行中工具（12dp 旋转 45° 实心茜菱形 + 5dp 呼吸晕）。
  toolRunning,

  /// 等待确认工具（14dp 茜色粗环 + 4dp 呼吸晕）。
  toolConfirming,

  /// 执行失败工具（14dp 赭色圆 + 内绘 ×）。
  toolFailed,

  /// 重试卡片（12dp 虚线圆结）。
  retryDashed,

  /// 轮次结尾操作栏（8dp 实心丝线圆）。
  endDone,
}

/// 丝线段落颜色与线型。
enum QiaoyueLineTone { none, thread, accent, dashed }

/// 巧月 32dp 左侧丝线轨道行包装。
///
/// 使用 CustomPaint 直接在左留白绘制丝线与结，不引入 IntrinsicHeight 额外布局开销，
/// 且可无缝贯穿普通气泡与超长消息虚拟化切片。
class QiaoyueThreadRow extends StatefulWidget {
  const QiaoyueThreadRow({
    required this.child,
    super.key,
    this.topLine = QiaoyueLineTone.none,
    this.bottomLine = QiaoyueLineTone.none,
    this.knot = QiaoyueKnotKind.none,
    this.knotY = 18,
    this.railWidth = AppSpacing.rail,
  });

  final Widget child;
  final QiaoyueLineTone topLine;
  final QiaoyueLineTone bottomLine;
  final QiaoyueKnotKind knot;
  final double knotY;
  final double railWidth;

  bool get _breathes =>
      knot == QiaoyueKnotKind.thinkingLive ||
      knot == QiaoyueKnotKind.toolRunning ||
      knot == QiaoyueKnotKind.toolConfirming;

  @override
  State<QiaoyueThreadRow> createState() => _QiaoyueThreadRowState();
}

class _QiaoyueThreadRowState extends State<QiaoyueThreadRow>
    with SingleTickerProviderStateMixin {
  AnimationController? _breathe;

  void _syncAnimation() {
    final shouldAnimate =
        widget._breathes &&
        !AppMotion.reduce(context) &&
        TickerMode.valuesOf(context).enabled;
    if (shouldAnimate) {
      _breathe ??= AnimationController(
        vsync: this,
        duration: AppMotion.haloBreathe,
      );
      if (!_breathe!.isAnimating) _breathe!.repeat(reverse: true);
    } else {
      _breathe?.stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant QiaoyueThreadRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget._breathes != widget._breathes) _syncAnimation();
  }

  @override
  void dispose() {
    _breathe?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return CustomPaint(
      painter: _QiaoyueThreadPainter(
        qy: qy,
        topLine: widget.topLine,
        bottomLine: widget.bottomLine,
        knot: widget.knot,
        knotY: widget.knotY,
        breathe: _breathe,
      ),
      child: Padding(
        padding: EdgeInsetsDirectional.only(start: widget.railWidth),
        child: widget.child,
      ),
    );
  }
}

class _QiaoyueThreadPainter extends CustomPainter {
  _QiaoyueThreadPainter({
    required this.qy,
    required this.topLine,
    required this.bottomLine,
    required this.knot,
    required this.knotY,
    required this.breathe,
  }) : super(repaint: breathe);

  final QiaoyueColors qy;
  final QiaoyueLineTone topLine;
  final QiaoyueLineTone bottomLine;
  final QiaoyueKnotKind knot;
  final double knotY;
  final Animation<double>? breathe;

  static const _centerX = 10.0;

  @override
  void paint(Canvas canvas, Size size) {
    final cy = knotY.clamp(0.0, size.height);
    if (topLine != QiaoyueLineTone.none) {
      _drawSegment(canvas, 0, cy, topLine);
    }
    if (bottomLine != QiaoyueLineTone.none) {
      _drawSegment(canvas, cy, size.height, bottomLine);
    }
    if (knot != QiaoyueKnotKind.none) {
      _drawKnot(canvas, Offset(_centerX, cy));
    }
  }

  void _drawSegment(Canvas canvas, double y1, double y2, QiaoyueLineTone tone) {
    if (y2 <= y1) return;
    if (tone == QiaoyueLineTone.dashed) {
      final paint = Paint()
        ..color = qy.knotDash
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.butt;
      var y = y1;
      const dash = 4.0;
      const gap = 3.0;
      while (y < y2) {
        canvas.drawLine(
          Offset(_centerX, y),
          Offset(_centerX, math.min(y + dash, y2)),
          paint,
        );
        y += dash + gap;
      }
      return;
    }
    final paint = Paint()
      ..color = tone == QiaoyueLineTone.accent ? qy.accent : qy.thread
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.butt;
    canvas.drawLine(Offset(_centerX, y1), Offset(_centerX, y2), paint);
  }

  void _drawKnot(Canvas canvas, Offset c) {
    final pulse = breathe == null
        ? 0.5
        : Curves.easeInOut.transform(breathe!.value);
    switch (knot) {
      case QiaoyueKnotKind.none:
        return;
      case QiaoyueKnotKind.startAccent:
        canvas.drawCircle(c, 5, Paint()..color = qy.accent);
      case QiaoyueKnotKind.startMuted:
        canvas.drawCircle(c, 5, Paint()..color = qy.thread);
      case QiaoyueKnotKind.endDone:
        canvas.drawCircle(c, 4, Paint()..color = qy.thread);
      case QiaoyueKnotKind.thinkingDone:
        canvas.drawCircle(c, 4, Paint()..color = qy.bg);
        canvas.drawCircle(
          c,
          4,
          Paint()
            ..color = qy.thread
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2,
        );
      case QiaoyueKnotKind.thinkingLive:
        final haloR = 8.0 + pulse * 2.5;
        canvas.drawCircle(
          c,
          haloR,
          Paint()..color = qy.halo.withValues(alpha: 0.7 + pulse * 0.3),
        );
        canvas.drawCircle(c, 5, Paint()..color = qy.bg);
        canvas.drawCircle(
          c,
          5,
          Paint()
            ..color = qy.accent
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2,
        );
      case QiaoyueKnotKind.toolDone:
        _drawDiamond(canvas, c, size: 8, radius: 2, fill: qy.thread);
      case QiaoyueKnotKind.toolDoneActive:
        _drawDiamond(canvas, c, size: 8, radius: 2, fill: qy.accent);
      case QiaoyueKnotKind.toolMuted:
        _drawDiamond(
          canvas,
          c,
          size: 8,
          radius: 2,
          fill: qy.bg,
          stroke: qy.thread,
          strokeWidth: 2,
        );
      case QiaoyueKnotKind.toolRunning:
        final haloR = 9.5 + pulse * 2.8;
        canvas.drawCircle(
          c,
          haloR,
          Paint()..color = qy.halo.withValues(alpha: 0.72 + pulse * 0.28),
        );
        _drawDiamond(canvas, c, size: 11, radius: 2.5, fill: qy.accent);
      case QiaoyueKnotKind.toolConfirming:
        final haloR = 10.0 + pulse * 2.6;
        canvas.drawCircle(
          c,
          haloR,
          Paint()..color = qy.halo.withValues(alpha: 0.72 + pulse * 0.28),
        );
        canvas.drawCircle(c, 6.5, Paint()..color = qy.bg);
        canvas.drawCircle(
          c,
          6.5,
          Paint()
            ..color = qy.accent
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3,
        );
      case QiaoyueKnotKind.toolFailed:
        canvas.drawCircle(c, 7, Paint()..color = qy.bg);
        canvas.drawCircle(
          c,
          7,
          Paint()
            ..color = qy.err
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.6,
        );
        final xPaint = Paint()
          ..color = qy.err
          ..strokeWidth = 1.6
          ..strokeCap = StrokeCap.round;
        canvas.drawLine(
          c + const Offset(-2.6, -2.6),
          c + const Offset(2.6, 2.6),
          xPaint,
        );
        canvas.drawLine(
          c + const Offset(2.6, -2.6),
          c + const Offset(-2.6, 2.6),
          xPaint,
        );
      case QiaoyueKnotKind.retryDashed:
        canvas.drawCircle(c, 6, Paint()..color = qy.bg);
        final dashPaint = Paint()
          ..color = qy.knotDash
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..strokeCap = StrokeCap.round;
        const segments = 6;
        const sweep = (math.pi * 2) / segments * 0.55;
        final rect = Rect.fromCircle(center: c, radius: 6);
        for (var i = 0; i < segments; i++) {
          final start = i * (math.pi * 2 / segments);
          canvas.drawArc(rect, start, sweep, false, dashPaint);
        }
    }
  }

  void _drawDiamond(
    Canvas canvas,
    Offset c, {
    required double size,
    required double radius,
    required Color fill,
    Color? stroke,
    double strokeWidth = 0,
  }) {
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(math.pi / 4);
    final rect = Rect.fromCenter(
      center: Offset.zero,
      width: size,
      height: size,
    );
    final rrect = RRect.fromRectAndRadius(rect, Radius.circular(radius));
    canvas.drawRRect(rrect, Paint()..color = fill);
    if (stroke != null) {
      canvas.drawRRect(
        rrect,
        Paint()
          ..color = stroke
          ..style = PaintingStyle.stroke
          ..strokeWidth = strokeWidth,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_QiaoyueThreadPainter old) =>
      old.qy != qy ||
      old.topLine != topLine ||
      old.bottomLine != bottomLine ||
      old.knot != knot ||
      old.knotY != knotY ||
      old.breathe != breathe;
}

/// 侧栏会话列表里的运行/待确认小型茜色菱形标记。
class QiaoyueLiveDiamondBadge extends StatelessWidget {
  const QiaoyueLiveDiamondBadge({super.key, this.confirming = false});

  final bool confirming;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return ExcludeSemantics(
      child: SizedBox(
        width: 14,
        height: 14,
        child: CustomPaint(
          painter: _MiniDiamondPainter(
            accent: qy.accent,
            halo: qy.halo,
            bg: qy.surface,
            confirming: confirming,
          ),
        ),
      ),
    );
  }
}

class _MiniDiamondPainter extends CustomPainter {
  const _MiniDiamondPainter({
    required this.accent,
    required this.halo,
    required this.bg,
    required this.confirming,
  });

  final Color accent;
  final Color halo;
  final Color bg;
  final bool confirming;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    canvas.drawCircle(c, 6.5, Paint()..color = halo);
    if (confirming) {
      canvas.drawCircle(c, 4, Paint()..color = bg);
      canvas.drawCircle(
        c,
        4,
        Paint()
          ..color = accent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
      return;
    }
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(math.pi / 4);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset.zero, width: 6.5, height: 6.5),
        const Radius.circular(1.5),
      ),
      Paint()..color = accent,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_MiniDiamondPainter old) =>
      old.accent != accent ||
      old.halo != halo ||
      old.bg != bg ||
      old.confirming != confirming;
}
