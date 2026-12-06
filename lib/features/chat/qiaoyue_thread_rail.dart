import 'dart:async';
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
/// 完整实现巧月动效规范：
/// - 入场时（`animateEntrance`）：下段线 190ms 缓出生长、上段线 +60ms 生长、
///   结 +130ms 以 420ms 回弹弹簧弹出、正文内容 +30ms 以 300ms 标准弹簧升起；
/// - 状态切换时：结纵坐标（18 ↔ 23）与结形态 420ms 回弹过渡，丝线色彩 300ms 缓变，
///   切换至失败结时播放 360ms 水平轻抖（-3/+3/-2/+1/0）；
/// - 活跃节点（思考中 / 工具运行中 / 等待确认）播放 1.5s 循环呼吸光晕；
/// - 全部动效自动响应系统「减少动画」与 TickerMode。
class QiaoyueThreadRow extends StatefulWidget {
  const QiaoyueThreadRow({
    required this.child,
    super.key,
    this.topLine = QiaoyueLineTone.none,
    this.bottomLine = QiaoyueLineTone.none,
    this.knot = QiaoyueKnotKind.none,
    this.knotY = 18,
    this.railWidth = AppSpacing.rail,
    this.animateEntrance = false,
    this.staggerDelay = Duration.zero,
  });

  final Widget child;
  final QiaoyueLineTone topLine;
  final QiaoyueLineTone bottomLine;
  final QiaoyueKnotKind knot;
  final double knotY;
  final double railWidth;
  final bool animateEntrance;
  final Duration staggerDelay;

  bool get _breathes =>
      knot == QiaoyueKnotKind.thinkingLive ||
      knot == QiaoyueKnotKind.toolRunning ||
      knot == QiaoyueKnotKind.toolConfirming;

  @override
  State<QiaoyueThreadRow> createState() => _QiaoyueThreadRowState();
}

class _QiaoyueThreadRowState extends State<QiaoyueThreadRow>
    with TickerProviderStateMixin {
  static const _entranceTotalMs = 550; // 130ms delay + 420ms knot pop

  AnimationController? _breathe;
  AnimationController? _entrance;
  AnimationController? _morph;
  AnimationController? _lineFade;
  AnimationController? _failShake;
  Timer? _staggerTimer;
  Timer? _shakeDelayTimer;

  late double _fromKnotY = widget.knotY;
  late double _toKnotY = widget.knotY;
  late QiaoyueLineTone _fromTopLine = widget.topLine;
  late QiaoyueLineTone _fromBottomLine = widget.bottomLine;
  bool _entranceScheduled = false;
  bool _reduced = false;

  @override
  void initState() {
    super.initState();
    if (widget.animateEntrance) {
      _entrance = AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: _entranceTotalMs),
      );
    }
  }

  void _syncBreathe() {
    final shouldAnimate =
        widget._breathes && !_reduced && TickerMode.valuesOf(context).enabled;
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

  void _startEntranceIfNeeded() {
    if (_entranceScheduled || _entrance == null) return;
    _entranceScheduled = true;
    if (_reduced) {
      _entrance!.value = 1;
      return;
    }
    if (widget.staggerDelay == Duration.zero) {
      _entrance!.forward();
    } else {
      _staggerTimer = Timer(widget.staggerDelay, () {
        if (mounted) _entrance?.forward();
      });
    }
  }

  void _triggerFailShake() {
    if (_reduced) return;
    _failShake ??= AnimationController(
      vsync: this,
      duration: AppMotion.failShake,
    );
    _shakeDelayTimer?.cancel();
    _shakeDelayTimer = Timer(AppMotion.failShakeDelay, () {
      if (mounted) _failShake?.forward(from: 0);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = AppMotion.reduce(context);
    if (_reduced) {
      _staggerTimer?.cancel();
      _shakeDelayTimer?.cancel();
      _entrance?.value = 1;
      _morph?.value = 1;
      _lineFade?.value = 1;
      _failShake?.value = 1;
    }
    _startEntranceIfNeeded();
    _syncBreathe();
  }

  @override
  void didUpdateWidget(covariant QiaoyueThreadRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget._breathes != widget._breathes) _syncBreathe();

    if (oldWidget.knotY != widget.knotY || oldWidget.knot != widget.knot) {
      final currentY = _currentKnotY();
      _fromKnotY = currentY;
      _toKnotY = widget.knotY;
      if (!_reduced) {
        _morph ??= AnimationController(
          vsync: this,
          duration: AppMotion.knotPop,
        );
        _morph!.forward(from: 0);
      } else {
        _fromKnotY = widget.knotY;
      }
      if (widget.knot == QiaoyueKnotKind.toolFailed &&
          oldWidget.knot != QiaoyueKnotKind.toolFailed) {
        _triggerFailShake();
      }
    }

    if (oldWidget.topLine != widget.topLine ||
        oldWidget.bottomLine != widget.bottomLine) {
      _fromTopLine = oldWidget.topLine;
      _fromBottomLine = oldWidget.bottomLine;
      if (!_reduced) {
        _lineFade ??= AnimationController(
          vsync: this,
          duration: AppMotion.lineColorFade,
        );
        _lineFade!.forward(from: 0);
      } else {
        _fromTopLine = widget.topLine;
        _fromBottomLine = widget.bottomLine;
      }
    }
  }

  double _currentKnotY() {
    final morph = _morph;
    if (morph == null || morph.value >= 1 || _reduced) return _toKnotY;
    final t = AppMotion.bounceCurve.transform(morph.value);
    return _fromKnotY + (_toKnotY - _fromKnotY) * t;
  }

  @override
  void dispose() {
    _staggerTimer?.cancel();
    _shakeDelayTimer?.cancel();
    _breathe?.dispose();
    _entrance?.dispose();
    _morph?.dispose();
    _lineFade?.dispose();
    _failShake?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final paintRepaint = Listenable.merge([
      ?_breathe,
      ?_entrance,
      ?_morph,
      ?_lineFade,
      ?_failShake,
    ]);

    Widget content = Padding(
      padding: EdgeInsetsDirectional.only(start: widget.railWidth),
      child: widget.child,
    );

    if (_entrance != null && !_reduced) {
      content = AnimatedBuilder(
        animation: _entrance!,
        child: content,
        builder: (context, child) {
          final ms = _entrance!.value * _entranceTotalMs;
          final raw =
              ((ms - AppMotion.contentRiseDelay.inMilliseconds) /
                      AppMotion.contentRise.inMilliseconds)
                  .clamp(0.0, 1.0);
          final settled = raw >= 1;
          final opacity = settled
              ? 1.0
              : Curves.easeOut.transform((raw * 1.8).clamp(0.0, 1.0));
          final t = settled ? 1.0 : AppMotion.contentRiseCurve.transform(raw);
          // 保持与入场动画期间一致的包装树，防止 raw 达到 1 时拆壳重建内部 ToolCard 状态。
          return Opacity(
            opacity: opacity,
            child: Transform(
              alignment: Alignment.centerLeft,
              transform: settled
                  ? Matrix4.identity()
                  : (Matrix4.translationValues(0, 14 * (1 - t), 0)
                      ..scaleByDouble(0.98 + 0.02 * t, 0.98 + 0.02 * t, 1, 1)),
              child: child,
            ),
          );
        },
      );
    }

    return CustomPaint(
      painter: _QiaoyueThreadPainter(
        qy: qy,
        repaint: paintRepaint,
        topLine: widget.topLine,
        fromTopLine: _fromTopLine,
        bottomLine: widget.bottomLine,
        fromBottomLine: _fromBottomLine,
        knot: widget.knot,
        fromKnotY: _fromKnotY,
        toKnotY: _toKnotY,
        breathe: _breathe,
        entrance: _entrance,
        morph: _morph,
        lineFade: _lineFade,
        failShake: _failShake,
        reduced: _reduced,
      ),
      child: content,
    );
  }
}

class _QiaoyueThreadPainter extends CustomPainter {
  _QiaoyueThreadPainter({
    required this.qy,
    required Listenable repaint,
    required this.topLine,
    required this.fromTopLine,
    required this.bottomLine,
    required this.fromBottomLine,
    required this.knot,
    required this.fromKnotY,
    required this.toKnotY,
    required this.breathe,
    required this.entrance,
    required this.morph,
    required this.lineFade,
    required this.failShake,
    required this.reduced,
  }) : super(repaint: repaint);

  final QiaoyueColors qy;
  final QiaoyueLineTone topLine;
  final QiaoyueLineTone fromTopLine;
  final QiaoyueLineTone bottomLine;
  final QiaoyueLineTone fromBottomLine;
  final QiaoyueKnotKind knot;
  final double fromKnotY;
  final double toKnotY;
  final Animation<double>? breathe;
  final Animation<double>? entrance;
  final Animation<double>? morph;
  final Animation<double>? lineFade;
  final Animation<double>? failShake;
  final bool reduced;

  static const _centerX = 10.0;
  static const _entranceTotalMs = 550.0;

  Color _colorForTone(QiaoyueLineTone tone) => switch (tone) {
    QiaoyueLineTone.accent => qy.accent,
    QiaoyueLineTone.dashed => qy.knotDash,
    QiaoyueLineTone.thread => qy.thread,
    QiaoyueLineTone.none => Colors.transparent,
  };

  Color _resolvedLineColor(QiaoyueLineTone from, QiaoyueLineTone to) {
    final target = _colorForTone(to);
    if (reduced ||
        lineFade == null ||
        lineFade!.value >= 1 ||
        from == to ||
        from == QiaoyueLineTone.none) {
      return target;
    }
    final t = Curves.easeOut.transform(lineFade!.value);
    return Color.lerp(_colorForTone(from), target, t) ?? target;
  }

  double _shakeOffset() {
    if (reduced ||
        failShake == null ||
        failShake!.value >= 1 ||
        failShake!.value <= 0) {
      return 0;
    }
    final t = failShake!.value;
    // 严格对应 Prototype @keyframes qy-shake: 20% -3, 40% +3, 60% -2, 80% +1, 100% 0
    if (t < 0.2) return -3.0 * (t / 0.2);
    if (t < 0.4) return -3.0 + 6.0 * ((t - 0.2) / 0.2);
    if (t < 0.6) return 3.0 - 5.0 * ((t - 0.4) / 0.2);
    if (t < 0.8) return -2.0 + 3.0 * ((t - 0.6) / 0.2);
    return 1.0 * (1 - (t - 0.8) / 0.2);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final morphT = (reduced || morph == null || morph!.value >= 1)
        ? 1.0
        : AppMotion.bounceCurve.transform(morph!.value);
    final cy = (fromKnotY + (toKnotY - fromKnotY) * morphT).clamp(
      0.0,
      size.height,
    );

    var topScale = 1.0;
    var bottomScale = 1.0;
    var knotScale = 1.0;
    var knotAlpha = 1.0;
    if (!reduced && entrance != null && entrance!.value < 1) {
      final ms = entrance!.value * _entranceTotalMs;
      final bRaw = (ms / AppMotion.lineGrow.inMilliseconds).clamp(0.0, 1.0);
      bottomScale = AppMotion.lineOutCurve.transform(bRaw);
      final tRaw =
          ((ms - AppMotion.topLineDelay.inMilliseconds) /
                  AppMotion.lineGrow.inMilliseconds)
              .clamp(0.0, 1.0);
      topScale = AppMotion.lineOutCurve.transform(tRaw);
      final kRaw =
          ((ms - AppMotion.knotPopDelay.inMilliseconds) /
                  AppMotion.knotPop.inMilliseconds)
              .clamp(0.0, 1.0);
      if (kRaw <= 0) {
        knotScale = 0;
        knotAlpha = 0;
      } else {
        knotScale = 0.2 + 0.8 * AppMotion.bounceCurve.transform(kRaw);
        knotAlpha = Curves.easeOut.transform((kRaw * 2.5).clamp(0.0, 1.0));
      }
    }

    if (topLine != QiaoyueLineTone.none && topScale > 0) {
      _drawSegment(
        canvas,
        0,
        cy * topScale,
        topLine,
        _resolvedLineColor(fromTopLine, topLine),
      );
    }
    if (bottomLine != QiaoyueLineTone.none && bottomScale > 0) {
      _drawSegment(
        canvas,
        cy,
        cy + (size.height - cy) * bottomScale,
        bottomLine,
        _resolvedLineColor(fromBottomLine, bottomLine),
      );
    }
    if (knot != QiaoyueKnotKind.none && knotScale > 0) {
      final center = Offset(
        _centerX + (knot == QiaoyueKnotKind.toolFailed ? _shakeOffset() : 0),
        cy,
      );
      canvas.save();
      if ((knotScale - 1.0).abs() > 0.001) {
        canvas.translate(center.dx, center.dy);
        canvas.scale(knotScale, knotScale);
        canvas.translate(-center.dx, -center.dy);
      }
      _drawKnot(canvas, center, knotAlpha);
      canvas.restore();
    }
  }

  void _drawSegment(
    Canvas canvas,
    double y1,
    double y2,
    QiaoyueLineTone tone,
    Color color,
  ) {
    if (y2 <= y1) return;
    if (tone == QiaoyueLineTone.dashed) {
      final paint = Paint()
        ..color = color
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
      ..color = color
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.butt;
    canvas.drawLine(Offset(_centerX, y1), Offset(_centerX, y2), paint);
  }

  void _drawKnot(Canvas canvas, Offset c, double alpha) {
    Color fade(Color color) =>
        alpha >= 0.999 ? color : color.withValues(alpha: color.a * alpha);
    final pulse = breathe == null
        ? 0.5
        : Curves.easeInOut.transform(breathe!.value);
    switch (knot) {
      case QiaoyueKnotKind.none:
        return;
      case QiaoyueKnotKind.startAccent:
        canvas.drawCircle(c, 5, Paint()..color = fade(qy.accent));
      case QiaoyueKnotKind.startMuted:
        canvas.drawCircle(c, 5, Paint()..color = fade(qy.thread));
      case QiaoyueKnotKind.endDone:
        canvas.drawCircle(c, 4, Paint()..color = fade(qy.thread));
      case QiaoyueKnotKind.thinkingDone:
        canvas.drawCircle(c, 4, Paint()..color = fade(qy.bg));
        canvas.drawCircle(
          c,
          4,
          Paint()
            ..color = fade(qy.thread)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2,
        );
      case QiaoyueKnotKind.thinkingLive:
        final haloR = 8.0 + pulse * 2.5;
        canvas.drawCircle(
          c,
          haloR,
          Paint()..color = fade(qy.halo.withValues(alpha: 0.7 + pulse * 0.3)),
        );
        canvas.drawCircle(c, 5, Paint()..color = fade(qy.bg));
        canvas.drawCircle(
          c,
          5,
          Paint()
            ..color = fade(qy.accent)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2,
        );
      case QiaoyueKnotKind.toolDone:
        _drawDiamond(canvas, c, size: 8, radius: 2, fill: fade(qy.thread));
      case QiaoyueKnotKind.toolDoneActive:
        _drawDiamond(canvas, c, size: 8, radius: 2, fill: fade(qy.accent));
      case QiaoyueKnotKind.toolMuted:
        _drawDiamond(
          canvas,
          c,
          size: 8,
          radius: 2,
          fill: fade(qy.bg),
          stroke: fade(qy.thread),
          strokeWidth: 2,
        );
      case QiaoyueKnotKind.toolRunning:
        final haloR = 9.5 + pulse * 2.8;
        canvas.drawCircle(
          c,
          haloR,
          Paint()..color = fade(qy.halo.withValues(alpha: 0.72 + pulse * 0.28)),
        );
        _drawDiamond(canvas, c, size: 11, radius: 2.5, fill: fade(qy.accent));
      case QiaoyueKnotKind.toolConfirming:
        final haloR = 10.0 + pulse * 2.6;
        canvas.drawCircle(
          c,
          haloR,
          Paint()..color = fade(qy.halo.withValues(alpha: 0.72 + pulse * 0.28)),
        );
        canvas.drawCircle(c, 6.5, Paint()..color = fade(qy.bg));
        canvas.drawCircle(
          c,
          6.5,
          Paint()
            ..color = fade(qy.accent)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3,
        );
      case QiaoyueKnotKind.toolFailed:
        canvas.drawCircle(c, 7, Paint()..color = fade(qy.bg));
        canvas.drawCircle(
          c,
          7,
          Paint()
            ..color = fade(qy.err)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.6,
        );
        final xPaint = Paint()
          ..color = fade(qy.err)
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
        canvas.drawCircle(c, 6, Paint()..color = fade(qy.bg));
        final dashPaint = Paint()
          ..color = fade(qy.knotDash)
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
      old.fromTopLine != fromTopLine ||
      old.bottomLine != bottomLine ||
      old.fromBottomLine != fromBottomLine ||
      old.knot != knot ||
      old.fromKnotY != fromKnotY ||
      old.toKnotY != toKnotY ||
      old.breathe != breathe ||
      old.entrance != entrance ||
      old.morph != morph ||
      old.lineFade != lineFade ||
      old.failShake != failShake ||
      old.reduced != reduced;
}

/// 侧栏会话列表里的运行/待确认小型茜色菱形标记（1.5s 呼吸光晕）。
class QiaoyueLiveDiamondBadge extends StatefulWidget {
  const QiaoyueLiveDiamondBadge({super.key, this.confirming = false});

  final bool confirming;

  @override
  State<QiaoyueLiveDiamondBadge> createState() =>
      _QiaoyueLiveDiamondBadgeState();
}

class _QiaoyueLiveDiamondBadgeState extends State<QiaoyueLiveDiamondBadge>
    with SingleTickerProviderStateMixin {
  AnimationController? _breathe;

  void _sync() {
    final animate =
        !AppMotion.reduce(context) && TickerMode.valuesOf(context).enabled;
    if (animate) {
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
    _sync();
  }

  @override
  void dispose() {
    _breathe?.dispose();
    super.dispose();
  }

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
            confirming: widget.confirming,
            breathe: _breathe,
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
    required this.breathe,
  }) : super(repaint: breathe);

  final Color accent;
  final Color halo;
  final Color bg;
  final bool confirming;
  final Animation<double>? breathe;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final pulse = breathe == null
        ? 0.5
        : Curves.easeInOut.transform(breathe!.value);
    canvas.drawCircle(
      c,
      5.8 + pulse * 1.4,
      Paint()..color = halo.withValues(alpha: 0.72 + pulse * 0.28),
    );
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
      old.confirming != confirming ||
      old.breathe != breathe;
}
