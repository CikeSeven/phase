import 'package:flutter/material.dart';

import '../theme/app_motion.dart';
import '../theme/app_radius.dart';
import '../theme/qiaoyue_colors.dart';

class AppListLoadTransition extends StatelessWidget {
  const AppListLoadTransition({
    required this.child,
    this.slideIn = false,
    super.key,
  });

  final Widget child;
  final bool slideIn;

  @override
  Widget build(BuildContext context) {
    if (AppMotion.reduce(context)) return child;
    return AnimatedSwitcher(
      duration: slideIn ? AppMotion.contentRise : AppMotion.effects,
      transitionBuilder: slideIn
          ? _slide
          : AnimatedSwitcher.defaultTransitionBuilder,
      layoutBuilder: (current, outgoing) => Stack(
        fit: StackFit.expand,
        children: [
          ?current,
          for (final old in outgoing)
            IgnorePointer(child: ExcludeSemantics(child: old)),
        ],
      ),
      switchInCurve: Curves.linear,
      switchOutCurve: slideIn ? Curves.linear : Curves.easeIn,
      child: KeyedSubtree(
        key: ValueKey(child is AppListSkeleton),
        child: child,
      ),
    );
  }

  static Widget _slide(Widget child, Animation<double> progress) =>
      AnimatedBuilder(
        animation: progress,
        child: child,
        builder: (context, inner) {
          final raw = progress.value;
          final exiting =
              progress.status == AnimationStatus.reverse ||
              progress.status == AnimationStatus.dismissed;
          if (exiting) {
            final elapsed = (1.0 - raw).clamp(0.0, 1.0);
            final opacity =
                1.0 - Curves.easeOut.transform((elapsed * 1.8).clamp(0.0, 1.0));
            return Opacity(opacity: opacity, child: inner);
          }
          final opacity = Curves.easeOut.transform((raw * 1.8).clamp(0.0, 1.0));
          final t = AppMotion.contentRiseCurve.transform(raw);
          return Opacity(
            opacity: opacity,
            child: Transform.translate(
              offset: Offset(0, 10 * (1 - t)),
              child: inner,
            ),
          );
        },
      );
}

/// 巧月列表加载骨架：与分组卡片同构，内含虚线分隔与 1.3s 扫光。
class AppListSkeleton extends StatefulWidget {
  const AppListSkeleton({required this.label, super.key});

  final String label;

  @override
  State<AppListSkeleton> createState() => _AppListSkeletonState();
}

class _AppListSkeletonState extends State<AppListSkeleton>
    with SingleTickerProviderStateMixin {
  late final _sweep = AnimationController(
    vsync: this,
    duration: AppMotion.skeleton,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (AppMotion.reduce(context) || !TickerMode.valuesOf(context).enabled) {
      _sweep.stop();
    } else if (!_sweep.isAnimating) {
      _sweep.repeat();
    }
  }

  @override
  void dispose() {
    _sweep.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Semantics(
      label: widget.label,
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Align(
          alignment: Alignment.topCenter,
          child: RepaintBoundary(
            child: Container(
              width: double.infinity,
              height: 210,
              decoration: BoxDecoration(
                color: qy.surface,
                borderRadius: AppRadius.cardAll,
                border: Border.all(color: qy.line),
              ),
              child: CustomPaint(
                painter: _SkeletonPainter(
                  progress: _sweep,
                  baseColor: qy.track,
                  highlightColor: qy.code,
                  dashedColor: qy.dashed,
                  reduced: AppMotion.reduce(context),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SkeletonPainter extends CustomPainter {
  _SkeletonPainter({
    required this.progress,
    required this.baseColor,
    required this.highlightColor,
    required this.dashedColor,
    required this.reduced,
  }) : super(repaint: progress);

  final Animation<double> progress;
  final Color baseColor;
  final Color highlightColor;
  final Color dashedColor;
  final bool reduced;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = baseColor;
    if (!reduced && size.width > 0) {
      final x = (1.8 * progress.value - 0.4) * size.width;
      paint.shader =
          LinearGradient(colors: [baseColor, highlightColor, baseColor])
              .createShader(
                Rect.fromLTWH(
                  x - size.width * 0.25,
                  0,
                  size.width * 0.5,
                  size.height,
                ),
              );
    }

    final dashPaint = Paint()
      ..color = dashedColor
      ..strokeWidth = 1;

    for (var row = 0; row < 3; row++) {
      final top = row * 70.0;
      final y = top + 17.0;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(16, y, 36, 36),
          const Radius.circular(10),
        ),
        paint,
      );
      final width = (size.width - 84).clamp(0.0, 420.0);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(64, y + 3, width * (row == 1 ? 0.46 : 0.58), 11),
          const Radius.circular(5),
        ),
        paint,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(64, y + 21, width * (row == 2 ? 0.65 : 0.82), 9),
          const Radius.circular(4),
        ),
        paint,
      );
      if (row < 2) {
        final lineY = top + 70.0;
        var dx = 64.0;
        while (dx < size.width - 16) {
          canvas.drawLine(
            Offset(dx, lineY),
            Offset((dx + 3).clamp(0, size.width - 16), lineY),
            dashPaint,
          );
          dx += 6;
        }
      }
    }
  }

  @override
  bool shouldRepaint(_SkeletonPainter old) =>
      old.baseColor != baseColor ||
      old.highlightColor != highlightColor ||
      old.dashedColor != dashedColor ||
      old.reduced != reduced ||
      old.progress != progress;
}
