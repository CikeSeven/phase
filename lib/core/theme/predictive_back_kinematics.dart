import 'dart:math' as math;
import 'dart:ui' show clampDouble, lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_motion.dart';

/// 预测性返回与页面水平滑移的纯几何与动画参数计算。
///
/// 输入：屏幕尺寸、物理圆角、手势进度/触发边缘以及路由主动画值。
/// 输出：不可变的单帧视觉状态 [PageTransitionVisuals] 与松手瞬间快照 [PredictiveBackSnapshot]。
/// 副作用：无。
@immutable
class PredictiveBackSnapshot {
  const PredictiveBackSnapshot({
    required this.scale,
    required this.dx,
    required this.radius,
    required this.effectStrength,
    required this.scrimFactor,
    required this.hasDisplayRadii,
  });

  final double scale;
  final double dx;
  final BorderRadius radius;
  final double effectStrength;
  final double scrimFactor;
  final bool hasDisplayRadii;
}

@immutable
class PageTransitionVisuals {
  const PageTransitionVisuals({
    required this.scale,
    required this.dx,
    required this.radius,
    required this.borderAlpha,
    required this.scrimFactor,
    required this.active,
  });

  static const idle = PageTransitionVisuals(
    scale: 1,
    dx: 0,
    radius: BorderRadius.zero,
    borderAlpha: 0,
    scrimFactor: 0,
    active: false,
  );

  final double scale;
  final double dx;
  final BorderRadius radius;
  final double borderAlpha;
  final double scrimFactor;
  final bool active;
}

abstract final class PredictiveBackKinematics {
  // 拖动缩略时的目标比例与对侧安全留白：在 412dp 屏宽下缩小至 88%，
  // 对侧保留 8dp 呼吸距，手势侧露出约 41dp 底层页面预览；纵轴全程固定不动。
  static const double minScale = 0.88;
  static const double oppositeEdgeMargin = 8.0;
  static const double fallbackCornerRadius = 24.0;
  static const double exitBorderClearance = 2.0;

  // 将手势进度 [0, 1] 映射到路由动画的 (0, 1) 开区间内：
  // 1. 起手即 < 1.0，使 Overlay 立刻将当前层标记为非不透明并预热底层页面；
  // 2. 满进度仍 > 0.0，确保 handleCommitBackGesture 始终完整执行向右滑出动画，
  //    不会被 TransitionRoute 因 controller.value == 0 直接跳过离场动画。
  static const double minRouteAnim = 0.001;
  static const double maxRouteAnim = 0.9999;

  // 柔和跟手的拖动阻尼曲线：全程线性过渡自然，避免起步突跳后半段僵滞。
  static const Curve dragProgressCurve = Curves.easeOutQuad;
  static const Curve cancelCurve = Curves.easeOutCubic;

  static double routeAnimForDrag(double progress) =>
      lerpDouble(maxRouteAnim, minRouteAnim, clampDouble(progress, 0, 1))!;

  static double dragProgressFromRouteAnim(double routeAnim) => clampDouble(
    (maxRouteAnim - routeAnim) / (maxRouteAnim - minRouteAnim),
    0,
    1,
  );

  static PredictiveBackSnapshot computeDragSnapshot({
    required Size screenSize,
    required BorderRadius? displayRadii,
    required double progress,
    required SwipeEdge swipeEdge,
  }) {
    final eased = dragProgressCurve.transform(clampDouble(progress, 0, 1));
    final scale = lerpDouble(1.0, minScale, eased)!;
    // 严格水平移动：向触发手势的对侧偏移（左侧划入向右偏，右侧划入向左偏）。
    final maxXShift = math.max(
      0.0,
      screenSize.width * (1 - minScale) / 2 - oppositeEdgeMargin,
    );
    final direction = swipeEdge == SwipeEdge.right ? -1.0 : 1.0;
    final dx = direction * maxXShift * eased;

    final hasDisplayRadii =
        displayRadii != null && displayRadii != BorderRadius.zero;
    final radius = hasDisplayRadii
        ? displayRadii
        : BorderRadius.circular(fallbackCornerRadius * eased);

    return PredictiveBackSnapshot(
      scale: scale,
      dx: dx,
      radius: radius,
      effectStrength: eased,
      scrimFactor: lerpDouble(0.42, 0.22, eased)!,
      hasDisplayRadii: hasDisplayRadii,
    );
  }

  static PageTransitionVisuals fromDragSnapshot(PredictiveBackSnapshot snap) =>
      PageTransitionVisuals(
        scale: snap.scale,
        dx: snap.dx,
        radius: snap.radius,
        borderAlpha: snap.effectStrength * 0.85,
        scrimFactor: snap.scrimFactor,
        active: true,
      );

  static PageTransitionVisuals resolveCancel({
    required PredictiveBackSnapshot snap,
    required double routeAnim,
    required double cancelStartRouteAnim,
  }) {
    final span = 1.0 - cancelStartRouteAnim;
    final raw = span <= 1e-6
        ? 1.0
        : clampDouble((routeAnim - cancelStartRouteAnim) / span, 0, 1);
    final t = cancelCurve.transform(raw);
    final effect = lerpDouble(snap.effectStrength, 0.0, t)!;
    return PageTransitionVisuals(
      scale: lerpDouble(snap.scale, 1.0, t)!,
      dx: lerpDouble(snap.dx, 0.0, t)!,
      radius: snap.hasDisplayRadii
          ? snap.radius
          : BorderRadius.lerp(snap.radius, BorderRadius.zero, t)!,
      borderAlpha: effect * 0.85,
      scrimFactor: lerpDouble(snap.scrimFactor, 0.0, t)!,
      active: true,
    );
  }

  static PageTransitionVisuals resolveCommit({
    required Size screenSize,
    required PredictiveBackSnapshot snap,
    required double routeAnim,
  }) {
    // commit 期间 route.animation 由 1.0 反向至 0.0，commitRaw 由 0.0 至 1.0。
    final commitRaw = clampDouble(1.0 - routeAnim, 0, 1);
    final t = AppMotion.pageExitCurve.transform(commitRaw);
    final scale = snap.scale;
    // 精确计算缩放页面完全离开右侧屏幕边缘的水平位移，避免额外离屏空跑时间。
    final endDx = screenSize.width * (1.0 + scale) / 2.0 + exitBorderClearance;
    final dx = lerpDouble(snap.dx, endDx, t)!;
    final scrimFade = 1.0 - Curves.easeOut.transform(commitRaw);
    return PageTransitionVisuals(
      scale: scale,
      dx: dx,
      radius: snap.radius,
      borderAlpha: snap.effectStrength * 0.85,
      scrimFactor: snap.scrimFactor * scrimFade,
      active: true,
    );
  }

  static PageTransitionVisuals resolveNormalSlide({
    required Size screenSize,
    required double routeAnim,
    required bool isReverse,
  }) {
    if (isReverse) {
      final raw = clampDouble(1.0 - routeAnim, 0, 1);
      final t = AppMotion.pageExitCurve.transform(raw);
      return PageTransitionVisuals(
        scale: 1,
        dx: t * screenSize.width,
        radius: BorderRadius.zero,
        borderAlpha: 0,
        scrimFactor: 0.22 * (1.0 - Curves.easeOut.transform(raw)),
        active: true,
      );
    }
    final raw = clampDouble(routeAnim, 0, 1);
    final t = AppMotion.pageEnterCurve.transform(raw);
    return PageTransitionVisuals(
      scale: 1,
      dx: (1.0 - t) * screenSize.width,
      radius: BorderRadius.zero,
      borderAlpha: 0,
      scrimFactor: 0.22 * raw,
      active: true,
    );
  }
}
