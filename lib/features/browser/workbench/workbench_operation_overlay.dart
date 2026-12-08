import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import 'workbench_models.dart';

/// 叠加在网页视口之上的操作可视化层（严格对齐设计稿 02 / 07 / 08 右列）。
///
/// 覆盖 4 类可视化信号：
/// - 点击：目标 2dp 茜色描边框 + 48dp 触点涟漪 + 实心茜点（2dp 白边）+ 步骤序号（上一步退为浅茜）；
/// - 输入：「输入中」浅茜胶囊 + 茜色光标（密码字段只显示 `•`）；
/// - 滑动：起点 28dp 环 + 2dp 茜色轨迹 + 方向箭头，结束后 300ms 淡出；
/// - 读取页面（快照 / 截图）：视口四角 16×16、2dp 茜色取景角标（距边 8dp）。
class WorkbenchOperationOverlay extends StatefulWidget {
  const WorkbenchOperationOverlay({required this.cue, super.key});

  final WorkbenchOperationCue cue;

  @override
  State<WorkbenchOperationOverlay> createState() =>
      _WorkbenchOperationOverlayState();
}

class _WorkbenchOperationOverlayState extends State<WorkbenchOperationOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );

  bool get _needsPulse =>
      widget.cue.kind == WorkbenchCueKind.click ||
      widget.cue.kind == WorkbenchCueKind.type;

  void _syncPulse() {
    final shouldAnimate =
        _needsPulse &&
        !AppMotion.reduce(context) &&
        TickerMode.valuesOf(context).enabled;
    if (shouldAnimate) {
      if (!_pulse.isAnimating) {
        _pulse.repeat(reverse: true);
      }
    } else {
      _pulse.stop();
      _pulse.value = 0.0;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncPulse();
  }

  @override
  void didUpdateWidget(covariant WorkbenchOperationOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cue.kind != widget.cue.kind) {
      _syncPulse();
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cue = widget.cue;
    final reduced = AppMotion.reduce(context);
    final child = switch (cue.kind) {
      WorkbenchCueKind.click => _buildClickOverlay(context, cue),
      WorkbenchCueKind.type => _buildTypeOverlay(context, cue),
      WorkbenchCueKind.scroll => _buildScrollOverlay(context, cue),
      WorkbenchCueKind.readPage => _buildReadPageOverlay(context),
    };

    return RepaintBoundary(
      child: IgnorePointer(
        child: AnimatedOpacity(
          duration: reduced ? Duration.zero : const Duration(milliseconds: 300),
          curve: Curves.easeOut,
          opacity: cue.fadingOut ? 0.0 : 1.0,
          child: child,
        ),
      ),
    );
  }

  Widget _buildClickOverlay(BuildContext context, WorkbenchOperationCue cue) {
    final qy = context.qy;
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final h = constraints.maxHeight;
        final point = cue.normalizedPoint ?? const Offset(0.55, 0.35);
        final px = (point.dx.clamp(0.05, 0.95)) * w;
        final py = (point.dy.clamp(0.05, 0.95)) * h;
        final prev = cue.previousMarker;
        final rect = cue.normalizedRect;

        return Stack(
          key: const ValueKey('workbench-overlay-click'),
          clipBehavior: Clip.none,
          children: [
            if (prev != null)
              Positioned(
                left: (prev.normalizedPoint.dx.clamp(0.05, 0.95) * w) - 10,
                top: (prev.normalizedPoint.dy.clamp(0.05, 0.95) * h) - 10,
                child: _StepBadge(
                  number: prev.stepNumber,
                  active: false,
                  qy: qy,
                ),
              ),
            if (rect != null)
              Positioned(
                left: math.max(0.0, rect.left * w - 5),
                top: math.max(0.0, rect.top * h - 5),
                width: math.max(24.0, rect.width * w + 10),
                height: math.max(24.0, rect.height * h + 10),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(13),
                    border: Border.all(color: qy.accent, width: 2),
                  ),
                ),
              ),
            Positioned(
              left: px - 24,
              top: py - 24,
              child: AnimatedBuilder(
                animation: _pulse,
                builder: (context, child) {
                  final scale = 0.94 + _pulse.value * 0.08;
                  return Transform.scale(scale: scale, child: child);
                },
                child: Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: qy.haloAlpha,
                    border: Border.all(color: qy.accent, width: 2),
                  ),
                  alignment: Alignment.center,
                  child: Container(
                    width: 14,
                    height: 14,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: qy.accent,
                      border: Border.all(color: qy.onAccent, width: 2),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: math.max(4.0, px - 34),
              top: math.max(4.0, py - 35),
              child: _StepBadge(number: cue.stepNumber, active: true, qy: qy),
            ),
          ],
        );
      },
    );
  }

  Widget _buildTypeOverlay(BuildContext context, WorkbenchOperationCue cue) {
    final qy = context.qy;
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final h = constraints.maxHeight;
        final rect =
            cue.normalizedRect ?? const Rect.fromLTWH(0.06, 0.16, 0.88, 0.08);
        final left = (rect.left * w)
            .clamp(8.0, math.max(8.0, w - 120))
            .toDouble();
        final top = (rect.top * h)
            .clamp(32.0, math.max(32.0, h - 80))
            .toDouble();
        final rawText = cue.typingPreview ?? '';
        final displayText = cue.isPassword
            ? '•' * math.max(1, rawText.length)
            : rawText;

        return Stack(
          key: const ValueKey('workbench-overlay-type'),
          children: [
            Positioned(
              left: left,
              top: math.max(8.0, top - 28),
              child: Container(
                height: 20,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                decoration: BoxDecoration(
                  color: qy.halo,
                  borderRadius: BorderRadius.circular(8),
                ),
                alignment: Alignment.center,
                child: Text(
                  '输入中',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: qy.accent,
                  ),
                ),
              ),
            ),
            Positioned(
              left: left,
              top: top,
              child: Container(
                constraints: BoxConstraints(
                  minWidth: 120,
                  maxWidth: math.max(120, w - left - 16),
                ),
                height: 36,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: qy.surface.withValues(alpha: 0.96),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: qy.accent, width: 1.5),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (displayText.isNotEmpty)
                      Flexible(
                        child: Text(
                          displayText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 14, color: qy.ink),
                        ),
                      ),
                    const SizedBox(width: 2),
                    AnimatedBuilder(
                      animation: _pulse,
                      builder: (_, _) => Opacity(
                        opacity: _pulse.value > 0.3 ? 1.0 : 0.25,
                        child: Container(
                          width: 2,
                          height: 18,
                          color: qy.accent,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildScrollOverlay(BuildContext context, WorkbenchOperationCue cue) {
    final qy = context.qy;
    return CustomPaint(
      key: const ValueKey('workbench-overlay-scroll'),
      size: Size.infinite,
      painter: _ScrollTrajectoryPainter(
        startNormalized: cue.normalizedPoint ?? const Offset(0.84, 0.72),
        endNormalized: cue.normalizedEndPoint ?? const Offset(0.84, 0.24),
        accent: qy.accent,
        haloAlpha: qy.haloAlpha,
      ),
    );
  }

  Widget _buildReadPageOverlay(BuildContext context) {
    final qy = context.qy;
    return Stack(
      key: const ValueKey('workbench-overlay-readpage'),
      children: [
        Positioned(
          left: 8,
          top: 8,
          child: _CornerBracket(top: true, left: true, color: qy.accent),
        ),
        Positioned(
          right: 8,
          top: 8,
          child: _CornerBracket(top: true, left: false, color: qy.accent),
        ),
        Positioned(
          left: 8,
          bottom: 8,
          child: _CornerBracket(top: false, left: true, color: qy.accent),
        ),
        Positioned(
          right: 8,
          bottom: 8,
          child: _CornerBracket(top: false, left: false, color: qy.accent),
        ),
      ],
    );
  }
}

class _StepBadge extends StatelessWidget {
  const _StepBadge({
    required this.number,
    required this.active,
    required this.qy,
  });

  final int number;
  final bool active;
  final QiaoyueColors qy;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 20,
      height: 20,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: active ? qy.accent : qy.halo,
        border: active ? null : Border.all(color: qy.thread, width: 1.5),
      ),
      alignment: Alignment.center,
      child: Text(
        '$number',
        style: QiaoyueTypography.mono(
          fontSize: 11,
          height: 14,
          fontWeight: FontWeight.w600,
          color: active ? qy.onAccent : qy.accent,
        ),
      ),
    );
  }
}

class _CornerBracket extends StatelessWidget {
  const _CornerBracket({
    required this.top,
    required this.left,
    required this.color,
  });

  final bool top;
  final bool left;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final side = BorderSide(color: color, width: 2);
    return Container(
      width: 16,
      height: 16,
      decoration: BoxDecoration(
        border: Border(
          top: top ? side : BorderSide.none,
          bottom: top ? BorderSide.none : side,
          left: left ? side : BorderSide.none,
          right: left ? BorderSide.none : side,
        ),
      ),
    );
  }
}

class _ScrollTrajectoryPainter extends CustomPainter {
  const _ScrollTrajectoryPainter({
    required this.startNormalized,
    required this.endNormalized,
    required this.accent,
    required this.haloAlpha,
  });

  final Offset startNormalized;
  final Offset endNormalized;
  final Color accent;
  final Color haloAlpha;

  @override
  void paint(Canvas canvas, Size size) {
    final start = Offset(
      startNormalized.dx.clamp(0.05, 0.95) * size.width,
      startNormalized.dy.clamp(0.08, 0.92) * size.height,
    );
    final end = Offset(
      endNormalized.dx.clamp(0.05, 0.95) * size.width,
      endNormalized.dy.clamp(0.08, 0.92) * size.height,
    );

    // 起点 28dp 茜晕圆环
    canvas.drawCircle(start, 14, Paint()..color = haloAlpha);
    canvas.drawCircle(
      start,
      13,
      Paint()
        ..color = accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );

    // 2dp 轨迹线
    final linePaint = Paint()
      ..color = accent
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(start, end, linePaint);

    // 末端方向箭头
    final delta = end - start;
    if (delta.distance > 4) {
      final angle = math.atan2(delta.dy, delta.dx);
      const wing = 8.0;
      const spread = 0.65;
      final p1 =
          end -
          Offset(
            wing * math.cos(angle - spread),
            wing * math.sin(angle - spread),
          );
      final p2 =
          end -
          Offset(
            wing * math.cos(angle + spread),
            wing * math.sin(angle + spread),
          );
      final arrowPath = Path()
        ..moveTo(p1.dx, p1.dy)
        ..lineTo(end.dx, end.dy)
        ..lineTo(p2.dx, p2.dy);
      canvas.drawPath(
        arrowPath,
        Paint()
          ..color = accent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
    }
  }

  @override
  bool shouldRepaint(_ScrollTrajectoryPainter oldDelegate) =>
      startNormalized != oldDelegate.startNormalized ||
      endNormalized != oldDelegate.endNormalized ||
      accent != oldDelegate.accent ||
      haloAlpha != oldDelegate.haloAlpha;
}
