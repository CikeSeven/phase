import 'dart:ui' show clampDouble;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_motion.dart';
import 'predictive_back_kinematics.dart';
import 'qiaoyue_colors.dart';

/// 应用页面转场与 Android 预测性返回手势过渡。
///
/// 输入：[PageRoute] 及其主 [Animation]、[MediaQuery]（屏幕尺寸、屏幕物理圆角、减少动画设置）
/// 与 [QiaoyueColors] 主题色令牌。
/// 输出：高帧率 GPU 合成的过渡子树——常规转场右进右出；预测性返回拖动期间严格锁定纵轴，
/// 整页缩小并向触发手势对侧水平偏移，松手确认后从当前缩略位置丝滑向右滑出，取消则平滑复原。
/// 副作用：注册/注销 [WidgetsBindingObserver] 监听 `SystemChannels.backGesture`，
/// 并将手势生命周期同步回当前 [PageRoute]。
class AppPageTransitionsBuilder extends PageTransitionsBuilder {
  const AppPageTransitionsBuilder();

  @override
  Duration get transitionDuration => AppMotion.pageOpen;

  @override
  Duration get reverseTransitionDuration => AppMotion.pageClose;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return PredictiveBackPageTransition(
      route: route,
      animation: animation,
      child: child,
    );
  }
}

enum _PredictiveBackPhase { idle, start, update, cancel, commit }

/// 统一页面水平转场与 Android 预测性返回过渡壳。
///
/// [predictivePreview] 为 `true` 时拖动实时缩略并偏移预览底层页面；
/// 为 `false` 时拖动与取消期间保持原位不动、不提前唤醒底页，仅在松手提交后水平滑出。
/// 两种模式共用同一组件树拓扑，运行时切换不重建页面子树。
class PredictiveBackPageTransition extends StatefulWidget {
  const PredictiveBackPageTransition({
    required this.route,
    required this.animation,
    required this.child,
    this.predictivePreview = true,
    this.showNormalSlideScrim = true,
    super.key,
  });

  final PageRoute<dynamic> route;
  final Animation<double> animation;
  final Widget child;
  final bool predictivePreview;
  final bool showNormalSlideScrim;

  @override
  State<PredictiveBackPageTransition> createState() =>
      _PredictiveBackPageTransitionState();
}

class _PredictiveBackPageTransitionState
    extends State<PredictiveBackPageTransition>
    with WidgetsBindingObserver {
  _PredictiveBackPhase _phase = _PredictiveBackPhase.idle;
  SwipeEdge _swipeEdge = SwipeEdge.left;
  bool _deferredGesture = false;

  PredictiveBackSnapshot? _releaseSnapshot;
  double _cancelStartRouteAnim = PredictiveBackKinematics.maxRouteAnim;
  late CurvedAnimation _normalSlideCurve;

  CurvedAnimation _createNormalSlideCurve(Animation<double> animation) =>
      CurvedAnimation(
        parent: animation,
        curve: AppMotion.pageEnterCurve,
        reverseCurve: AppMotion.pageReverseCurve,
      );

  bool get _canStartGesture {
    if (!mounted) return false;
    if (AppMotion.reduce(context)) return false;
    return widget.route.isCurrent && widget.route.popGestureEnabled;
  }

  @override
  void initState() {
    super.initState();
    _normalSlideCurve = _createNormalSlideCurve(widget.animation);
    WidgetsBinding.instance.addObserver(this);
    widget.animation.addStatusListener(_handleAnimationStatus);
  }

  @override
  void didUpdateWidget(PredictiveBackPageTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      oldWidget.animation.removeStatusListener(_handleAnimationStatus);
      _normalSlideCurve.dispose();
      _normalSlideCurve = _createNormalSlideCurve(widget.animation);
      widget.animation.addStatusListener(_handleAnimationStatus);
    }
    if (oldWidget.predictivePreview != widget.predictivePreview) {
      _deferredGesture = false;
      if (!widget.predictivePreview &&
          (_phase == _PredictiveBackPhase.start ||
              _phase == _PredictiveBackPhase.update)) {
        widget.route.handleCancelBackGesture();
        _phase = _PredictiveBackPhase.idle;
        _releaseSnapshot = null;
      }
    }
  }

  @override
  void dispose() {
    widget.animation.removeStatusListener(_handleAnimationStatus);
    _normalSlideCurve.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _handleAnimationStatus(AnimationStatus status) {
    if (!mounted) return;
    if (_phase == _PredictiveBackPhase.cancel &&
        status == AnimationStatus.completed) {
      _resetToIdle();
    }
  }

  void _resetToIdle() {
    if (_phase == _PredictiveBackPhase.idle && _releaseSnapshot == null) return;
    setState(() {
      _phase = _PredictiveBackPhase.idle;
      _releaseSnapshot = null;
    });
  }

  PredictiveBackSnapshot _captureCurrentSnapshot(
    Size screenSize,
    BorderRadius? displayRadii,
  ) {
    return PredictiveBackKinematics.computeDragSnapshot(
      screenSize: screenSize,
      displayRadii: displayRadii,
      progress: PredictiveBackKinematics.dragProgressFromRouteAnim(
        widget.animation.value,
      ),
      swipeEdge: _swipeEdge,
    );
  }

  // WidgetsBindingObserver: 系统预测性返回手势回调。

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    if (backEvent.isButtonEvent || !_canStartGesture) {
      return false;
    }
    if (!widget.predictivePreview) {
      // 关闭拖动预览时仅接管手势，不在拖动与取消期间驱动路由控制器，
      // 也不提前唤醒底层页面；松手提交时由 maybePop 触发水平退场。
      _deferredGesture = true;
      return true;
    }
    setState(() {
      _phase = _PredictiveBackPhase.start;
      _swipeEdge = backEvent.swipeEdge;
      _releaseSnapshot = null;
    });
    widget.route.handleStartBackGesture(
      progress: PredictiveBackKinematics.routeAnimForDrag(backEvent.progress),
    );
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    if (_deferredGesture || !widget.predictivePreview) return;
    if (!mounted ||
        !widget.route.isCurrent ||
        _phase == _PredictiveBackPhase.idle ||
        _phase == _PredictiveBackPhase.commit) {
      return;
    }
    // 拖动期间仅由 route.animation 驱动 Transform，避免逐帧 setState 重建整个过渡壳。
    _phase = _PredictiveBackPhase.update;
    _swipeEdge = backEvent.swipeEdge;
    widget.route.handleUpdateBackGestureProgress(
      progress: PredictiveBackKinematics.routeAnimForDrag(backEvent.progress),
    );
  }

  @override
  void handleCancelBackGesture() {
    if (_deferredGesture) {
      _deferredGesture = false;
      return;
    }
    if (!mounted ||
        _phase == _PredictiveBackPhase.idle ||
        _phase == _PredictiveBackPhase.commit) {
      return;
    }
    if (!widget.route.isCurrent) {
      widget.route.handleCancelBackGesture();
      _resetToIdle();
      return;
    }
    final snapshot = _captureCurrentSnapshot(
      MediaQuery.sizeOf(context),
      MediaQuery.maybeDisplayCornerRadiiOf(context),
    );
    setState(() {
      _phase = _PredictiveBackPhase.cancel;
      _releaseSnapshot = snapshot;
      _cancelStartRouteAnim = widget.animation.value;
    });
    widget.route.handleCancelBackGesture();
    if (widget.animation.isCompleted) {
      _resetToIdle();
    }
  }

  @override
  void handleCommitBackGesture() {
    if (_deferredGesture) {
      _deferredGesture = false;
      if (mounted && widget.route.isCurrent) {
        widget.route.navigator?.maybePop();
      }
      return;
    }
    if (!mounted || _phase == _PredictiveBackPhase.idle) return;
    if (!widget.route.isCurrent) {
      widget.route.handleCancelBackGesture();
      _resetToIdle();
      return;
    }
    final snapshot = _captureCurrentSnapshot(
      MediaQuery.sizeOf(context),
      MediaQuery.maybeDisplayCornerRadiiOf(context),
    );
    setState(() {
      _phase = _PredictiveBackPhase.commit;
      _releaseSnapshot = snapshot;
    });
    widget.route.handleCommitBackGesture();
  }

  PageTransitionVisuals _resolveVisuals(
    Size screenSize,
    BorderRadius? displayRadii,
  ) {
    return switch (_phase) {
      _PredictiveBackPhase.start ||
      _PredictiveBackPhase.update => PredictiveBackKinematics.fromDragSnapshot(
        _captureCurrentSnapshot(screenSize, displayRadii),
      ),
      _PredictiveBackPhase.cancel =>
        _releaseSnapshot == null || widget.animation.isCompleted
            ? PageTransitionVisuals.idle
            : PredictiveBackKinematics.resolveCancel(
                snap: _releaseSnapshot!,
                routeAnim: widget.animation.value,
                cancelStartRouteAnim: _cancelStartRouteAnim,
              ),
      _PredictiveBackPhase.commit =>
        _releaseSnapshot == null
            ? PageTransitionVisuals.idle
            : PredictiveBackKinematics.resolveCommit(
                screenSize: screenSize,
                snap: _releaseSnapshot!,
                routeAnim: widget.animation.value,
              ),
      _PredictiveBackPhase.idle =>
        widget.animation.isCompleted
            ? PageTransitionVisuals.idle
            : PredictiveBackKinematics.resolveNormalSlide(
                screenSize: screenSize,
                curvedProgress: _normalSlideCurve.value,
                showScrim: widget.showNormalSlideScrim,
              ),
    };
  }

  Widget _buildSurface({
    required BorderRadius radius,
    required Color? borderColor,
    required Widget content,
  }) {
    // 放进 Transform 内部的 RepaintBoundary：圆角裁剪与 1dp 描边只光栅化一次，
    // 动画帧只更新 GPU 仿射矩阵，避免全屏逐帧重绘与模糊开销。
    return RepaintBoundary(
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: borderColor == null
            ? const BoxDecoration()
            : BoxDecoration(
                borderRadius: radius,
                border: Border.all(color: borderColor),
              ),
        child: ClipRRect(
          borderRadius: radius,
          clipBehavior: radius == BorderRadius.zero
              ? Clip.none
              : Clip.antiAlias,
          child: content,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (AppMotion.reduce(context)) return widget.child;

    final screenSize = MediaQuery.sizeOf(context);
    final displayRadii = MediaQuery.maybeDisplayCornerRadiiOf(context);
    final hasDisplayRadii =
        displayRadii != null && displayRadii != BorderRadius.zero;
    final qy = context.qy;

    // 静息/常规滑移、物理圆角真机全过程、以及提交滑出期均保持常量圆角与边框，
    // 表面层直接复用为 AnimatedBuilder.child，做到全程零重绘、纯 GPU 合成。
    final canCacheSurface =
        _phase == _PredictiveBackPhase.idle ||
        _phase == _PredictiveBackPhase.commit ||
        hasDisplayRadii;

    final Widget? cachedSurface;
    if (canCacheSurface) {
      final BorderRadius staticRadius;
      final Color? staticBorder;
      if (_phase == _PredictiveBackPhase.idle) {
        staticRadius = BorderRadius.zero;
        staticBorder = null;
      } else if (_phase == _PredictiveBackPhase.commit) {
        final snap = _releaseSnapshot;
        staticRadius = snap?.radius ?? BorderRadius.zero;
        staticBorder = snap != null && snap.effectStrength > 0.001
            ? qy.line.withValues(
                alpha: clampDouble(snap.effectStrength * 0.85, 0, 1),
              )
            : null;
      } else {
        staticRadius = displayRadii!;
        staticBorder = qy.line.withValues(alpha: 0.85);
      }
      cachedSurface = _buildSurface(
        radius: staticRadius,
        borderColor: staticBorder,
        content: widget.child,
      );
    } else {
      cachedSurface = null;
    }

    return AnimatedBuilder(
      animation: widget.animation,
      child: cachedSurface ?? widget.child,
      builder: (context, child) {
        final v = _resolveVisuals(screenSize, displayRadii);
        final scrimColor = v.active && v.scrimFactor > 0.001
            ? qy.scrim.withValues(
                alpha: clampDouble(qy.scrim.a * v.scrimFactor, 0, 1),
              )
            : Colors.transparent;
        final matrix = !v.active
            ? Matrix4.identity()
            : (Matrix4.translationValues(v.dx, 0, 0)
                ..scaleByDouble(v.scale, v.scale, 1, 1));

        final Widget pageSurface;
        if (canCacheSurface) {
          pageSurface = child!;
        } else {
          final borderColor = v.active && v.borderAlpha > 0.001
              ? qy.line.withValues(alpha: clampDouble(v.borderAlpha, 0, 1))
              : null;
          pageSurface = _buildSurface(
            radius: v.radius,
            borderColor: borderColor,
            content: child!,
          );
        }

        // 保持静息态与转场态节点拓扑一致，避免子树 reparent 引起闪烁或状态重置。
        return Stack(
          fit: StackFit.passthrough,
          children: [
            Positioned.fill(
              child: IgnorePointer(child: ColoredBox(color: scrimColor)),
            ),
            Transform(
              alignment: Alignment.center,
              transform: matrix,
              child: pageSurface,
            ),
          ],
        );
      },
    );
  }
}
