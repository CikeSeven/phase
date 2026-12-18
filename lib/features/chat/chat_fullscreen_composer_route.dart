/// 从聊天编辑框平滑形变扩展至全屏、再平滑退场回编辑框的非不透明路由（支持 Android 预测性返回）。
///
/// 输入：锚点矩形解析器 [resolveAnchorRect]、兜底矩形 [fallbackAnchorRect]、内容构建器 [builder]、
/// 减少动画开关 [reducedMotion] 与起止回调。
/// 输出：常规打开 380ms（`pageEnterCurve`）自底部编辑框原位扩展至全屏，常规关闭 320ms
/// （`pageReverseCurve`，起手即动、末尾缓停，严格遵守 `docs/rules/motion.md`）缩回编辑框；
/// 预测性返回拖动期间等比缩略至 0.88、向手势对侧水平偏移并微沉指向编辑框，取消平滑复原，
/// 确认提交后自当前缩略矩形首帧零跳变无缝收拢回编辑框。
/// 副作用：注册/注销 [WidgetsBindingObserver] 监听 `SystemChannels.backGesture`，
/// 并在手势起止成对维护 `NavigatorState.didStartUserGesture` / `didStopUserGesture`。
library;

import 'dart:math' as math;
import 'dart:ui' show clampDouble, lerpDouble;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/predictive_back_kinematics.dart';
import '../../core/theme/qiaoyue_colors.dart';

/// 供测试与动画壳引用的全屏输入框变形表面 Key。
const chatFullscreenComposerSurfaceKey = ValueKey(
  'chat-fullscreen-composer-surface',
);

/// 打开从编辑框平滑展开至全屏的输入框路由。
Future<void> showChatFullscreenComposer({
  required BuildContext context,
  required Rect? Function() resolveAnchorRect,
  required Rect fallbackAnchorRect,
  required Widget Function(
    BuildContext context,
    ValueListenable<double> morphProgress,
  )
  builder,
  VoidCallback? onPopStarted,
  VoidCallback? onTransitionFinished,
}) {
  final navigator = Navigator.of(context);
  return navigator.push<void>(
    ChatFullscreenComposerRoute(
      resolveAnchorRect: resolveAnchorRect,
      fallbackAnchorRect: fallbackAnchorRect,
      builder: builder,
      reducedMotion: AppMotion.reduce(context),
      onPopStarted: onPopStarted,
      onTransitionFinished: onTransitionFinished,
    ),
  );
}

/// 承载编辑框 ↔ 全屏输入框平滑形变与 Android 预测性返回的非不透明页面路由。
class ChatFullscreenComposerRoute extends PageRoute<void> {
  ChatFullscreenComposerRoute({
    required this.resolveAnchorRect,
    required this.fallbackAnchorRect,
    required this.builder,
    required this.reducedMotion,
    this.onPopStarted,
    this.onTransitionFinished,
    super.settings,
  });

  final Rect? Function() resolveAnchorRect;
  final Rect fallbackAnchorRect;
  final Widget Function(
    BuildContext context,
    ValueListenable<double> morphProgress,
  )
  builder;
  final bool reducedMotion;
  final VoidCallback? onPopStarted;
  final VoidCallback? onTransitionFinished;

  final ValueNotifier<double> _morphProgress = ValueNotifier<double>(0);
  bool _popStartedNotified = false;
  bool _transitionFinishedNotified = false;

  @override
  bool get opaque => false;

  @override
  bool get barrierDismissible => false;

  @override
  bool get maintainState => true;

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => null;

  @override
  Duration get transitionDuration =>
      reducedMotion ? Duration.zero : AppMotion.sheetOpen;

  @override
  Duration get reverseTransitionDuration =>
      reducedMotion ? Duration.zero : AppMotion.pageClose;

  void _notifyPopStarted() {
    if (_popStartedNotified) return;
    _popStartedNotified = true;
    onPopStarted?.call();
  }

  void _notifyTransitionFinished() {
    if (_transitionFinishedNotified) return;
    _transitionFinishedNotified = true;
    onTransitionFinished?.call();
  }

  @override
  bool didPop(void result) {
    _notifyPopStarted();
    return super.didPop(result);
  }

  @override
  void dispose() {
    _notifyTransitionFinished();
    _morphProgress.dispose();
    super.dispose();
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    if (reducedMotion && _morphProgress.value != 1.0) {
      _morphProgress.value = 1.0;
    }
    return builder(context, _morphProgress);
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (reducedMotion) {
      final qy = context.qy;
      final screenSize = MediaQuery.sizeOf(context);
      final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
      final visibleHeight = math.max(120.0, screenSize.height - keyboardInset);
      return Stack(
        fit: StackFit.expand,
        children: [
          Positioned(
            left: 0,
            top: 0,
            width: screenSize.width,
            height: visibleHeight,
            child: ColoredBox(
              key: chatFullscreenComposerSurfaceKey,
              color: qy.surface,
              child: child,
            ),
          ),
        ],
      );
    }
    return _FullscreenComposerMorphTransition(
      route: this,
      animation: animation,
      morphProgress: _morphProgress,
      child: child,
    );
  }
}

enum _ComposerBackPhase { idle, dragging, cancelling, committing }

@immutable
class _ComposerBackSnapshot {
  const _ComposerBackSnapshot({
    required this.rect,
    required this.scale,
    required this.radius,
    required this.borderAlpha,
    required this.scrimFactor,
  });

  final Rect rect;
  final double scale;
  final BorderRadius radius;
  final double borderAlpha;
  final double scrimFactor;
}

class _FullscreenComposerMorphTransition extends StatefulWidget {
  const _FullscreenComposerMorphTransition({
    required this.route,
    required this.animation,
    required this.morphProgress,
    required this.child,
  });

  final ChatFullscreenComposerRoute route;
  final Animation<double> animation;
  final ValueNotifier<double> morphProgress;
  final Widget child;

  @override
  State<_FullscreenComposerMorphTransition> createState() =>
      _FullscreenComposerMorphTransitionState();
}

class _FullscreenComposerMorphTransitionState
    extends State<_FullscreenComposerMorphTransition>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const double _minBackScale = PredictiveBackKinematics.minScale;
  static const double _oppositeEdgeMargin =
      PredictiveBackKinematics.oppositeEdgeMargin;
  static const double _maxBackDownShift = 20.0;
  static const double _fallbackBackRadius =
      PredictiveBackKinematics.fallbackCornerRadius;
  static const double _minBackScrimFactor = 0.52;
  static const Duration _cancelDuration = Duration(milliseconds: 220);

  static const Curve _dragCurve = PredictiveBackKinematics.dragProgressCurve;
  static const Curve _cancelCurve = PredictiveBackKinematics.cancelCurve;

  late CurvedAnimation _morphCurve;
  late final AnimationController _backDragController = AnimationController(
    vsync: this,
    value: 0,
  );
  late Listenable _combinedAnimation;

  _ComposerBackPhase _phase = _ComposerBackPhase.idle;
  SwipeEdge _swipeEdge = SwipeEdge.left;
  _ComposerBackSnapshot? _commitSnapshot;
  NavigatorState? _gestureNavigator;
  Rect? _lastAnchorRect;

  bool get _canStartBackGesture {
    if (!mounted) return false;
    if (AppMotion.reduce(context)) return false;
    if (_phase != _ComposerBackPhase.idle) return false;
    if (MediaQuery.viewInsetsOf(context).bottom > 0) return false;
    if (!widget.route.isCurrent || !widget.route.popGestureEnabled) {
      return false;
    }
    return widget.animation.value >= 0.95;
  }

  @override
  void initState() {
    super.initState();
    _lastAnchorRect = widget.route.fallbackAnchorRect;
    _morphCurve = _createMorphCurve(widget.animation);
    _combinedAnimation = Listenable.merge([
      widget.animation,
      _backDragController,
    ]);
    widget.animation.addListener(_syncMorphProgress);
    widget.animation.addStatusListener(_handleRouteAnimationStatus);
    _syncMorphProgress();
    WidgetsBinding.instance.addObserver(this);
  }

  CurvedAnimation _createMorphCurve(Animation<double> parent) =>
      CurvedAnimation(
        parent: parent,
        curve: AppMotion.pageEnterCurve,
        // 严格遵守 docs/rules/motion.md：退场使用翻转后的减速曲线，起手即动、末尾缓停。
        reverseCurve: AppMotion.pageReverseCurve,
      );

  @override
  void didUpdateWidget(_FullscreenComposerMorphTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      oldWidget.animation.removeListener(_syncMorphProgress);
      oldWidget.animation.removeStatusListener(_handleRouteAnimationStatus);
      _morphCurve.dispose();
      _morphCurve = _createMorphCurve(widget.animation);
      _combinedAnimation = Listenable.merge([
        widget.animation,
        _backDragController,
      ]);
      widget.animation.addListener(_syncMorphProgress);
      widget.animation.addStatusListener(_handleRouteAnimationStatus);
      _syncMorphProgress();
    }
  }

  @override
  void dispose() {
    _stopUserGesture();
    widget.animation.removeListener(_syncMorphProgress);
    widget.animation.removeStatusListener(_handleRouteAnimationStatus);
    _backDragController.dispose();
    _morphCurve.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _syncMorphProgress() {
    final double next;
    switch (_phase) {
      case _ComposerBackPhase.idle:
        next = clampDouble(_morphCurve.value, 0, 1);
      case _ComposerBackPhase.dragging:
      case _ComposerBackPhase.cancelling:
        next = 1.0;
      case _ComposerBackPhase.committing:
        final commitRaw = clampDouble(1.0 - widget.animation.value, 0, 1);
        next = clampDouble(
          1.0 - AppMotion.pageExitCurve.transform(commitRaw),
          0,
          1,
        );
    }
    if ((widget.morphProgress.value - next).abs() > 1e-4) {
      widget.morphProgress.value = next;
    }
  }

  void _startUserGesture() {
    if (_gestureNavigator != null) return;
    final navigator = widget.route.navigator;
    if (navigator == null) return;
    _gestureNavigator = navigator;
    navigator.didStartUserGesture();
  }

  void _stopUserGesture() {
    final navigator = _gestureNavigator;
    if (navigator == null) return;
    _gestureNavigator = null;
    if (navigator.mounted) {
      navigator.didStopUserGesture();
    }
  }

  void _handleRouteAnimationStatus(AnimationStatus status) {
    if (_phase == _ComposerBackPhase.committing &&
        status == AnimationStatus.dismissed) {
      _stopUserGesture();
    }
  }

  Rect _resolveTargetRect(Size screenSize, double keyboardInset) {
    final visibleHeight = math.max(120.0, screenSize.height - keyboardInset);
    return Rect.fromLTWH(0, 0, screenSize.width, visibleHeight);
  }

  Rect _resolveSourceRect(Size screenSize, double visibleHeight) {
    final live = widget.route.resolveAnchorRect();
    if (live != null && live.width > 1 && live.height > 1) {
      _lastAnchorRect = live;
    }
    final raw = _lastAnchorRect ?? widget.route.fallbackAnchorRect;
    final width = clampDouble(raw.width, 44, math.max(44, screenSize.width));
    final height = clampDouble(raw.height, 44, math.max(44, visibleHeight));
    final left = clampDouble(
      raw.left,
      0,
      math.max(0, screenSize.width - width),
    );
    final top = clampDouble(raw.top, 0, math.max(0, visibleHeight - height));
    return Rect.fromLTWH(left, top, width, height);
  }

  _ComposerBackSnapshot _computeDragSnapshot({
    required Rect targetRect,
    required BorderRadius? displayRadii,
    required double progress,
    required SwipeEdge swipeEdge,
  }) {
    final eased = _dragCurve.transform(clampDouble(progress, 0, 1));
    final scale = lerpDouble(1.0, _minBackScale, eased)!;
    final maxXShift = math.max(
      0.0,
      targetRect.width * (1 - _minBackScale) / 2 - _oppositeEdgeMargin,
    );
    final direction = swipeEdge == SwipeEdge.right ? -1.0 : 1.0;
    final dx = direction * maxXShift * eased;
    final dy = lerpDouble(0.0, _maxBackDownShift, eased)!;
    final hasDisplayRadii =
        displayRadii != null && displayRadii != BorderRadius.zero;
    final radius = hasDisplayRadii
        ? displayRadii
        : BorderRadius.circular(_fallbackBackRadius * eased);
    final rect = Rect.fromCenter(
      center: targetRect.center + Offset(dx, dy),
      width: targetRect.width * scale,
      height: targetRect.height * scale,
    );
    return _ComposerBackSnapshot(
      rect: rect,
      scale: scale,
      radius: radius,
      borderAlpha: eased * 0.85,
      scrimFactor: lerpDouble(1.0, _minBackScrimFactor, eased)!,
    );
  }

  // WidgetsBindingObserver: 系统预测性返回手势回调。

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    if (backEvent.isButtonEvent || !_canStartBackGesture) return false;
    _swipeEdge = backEvent.swipeEdge;
    _commitSnapshot = null;
    _backDragController.stop();
    _backDragController.value = clampDouble(backEvent.progress, 0, 1);
    _phase = _ComposerBackPhase.dragging;
    _syncMorphProgress();
    _startUserGesture();
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    if (!mounted ||
        !widget.route.isCurrent ||
        _phase != _ComposerBackPhase.dragging) {
      return;
    }
    // 拖动期间仅更新 AnimationController.value，零 setState 开销。
    _swipeEdge = backEvent.swipeEdge;
    _backDragController.value = clampDouble(backEvent.progress, 0, 1);
  }

  @override
  void handleCancelBackGesture() {
    if (!mounted ||
        _phase == _ComposerBackPhase.idle ||
        _phase == _ComposerBackPhase.committing) {
      return;
    }
    if (!widget.route.isCurrent || _backDragController.value <= 0.001) {
      _backDragController.value = 0;
      _phase = _ComposerBackPhase.idle;
      _syncMorphProgress();
      _stopUserGesture();
      return;
    }
    _phase = _ComposerBackPhase.cancelling;
    _backDragController
        .animateTo(0, duration: _cancelDuration, curve: _cancelCurve)
        .whenCompleteOrCancel(() {
          if (!mounted || _phase != _ComposerBackPhase.cancelling) return;
          _phase = _ComposerBackPhase.idle;
          _syncMorphProgress();
          _stopUserGesture();
        });
  }

  @override
  void handleCommitBackGesture() {
    if (!mounted ||
        _phase == _ComposerBackPhase.idle ||
        _phase == _ComposerBackPhase.committing) {
      return;
    }
    if (!widget.route.isCurrent) {
      _backDragController.value = 0;
      _phase = _ComposerBackPhase.idle;
      _syncMorphProgress();
      _stopUserGesture();
      return;
    }
    final screenSize = MediaQuery.sizeOf(context);
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    final targetRect = _resolveTargetRect(screenSize, keyboardInset);
    final displayRadii = MediaQuery.maybeDisplayCornerRadiiOf(context);
    final snapshot = _computeDragSnapshot(
      targetRect: targetRect,
      displayRadii: displayRadii,
      progress: _backDragController.value,
      swipeEdge: _swipeEdge,
    );
    _backDragController.stop();
    setState(() {
      _commitSnapshot = snapshot;
      _phase = _ComposerBackPhase.committing;
    });
    _syncMorphProgress();
    widget.route.navigator?.pop();
    if (widget.animation.isDismissed) {
      _stopUserGesture();
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final screenSize = MediaQuery.sizeOf(context);
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    final displayRadii = MediaQuery.maybeDisplayCornerRadiiOf(context);
    final targetRect = _resolveTargetRect(screenSize, keyboardInset);
    final cachedChild = RepaintBoundary(child: widget.child);

    return AnimatedBuilder(
      animation: _combinedAnimation,
      child: cachedChild,
      builder: (context, child) {
        final sourceRect = _resolveSourceRect(screenSize, targetRect.height);

        final Rect currentRect;
        final double contentScale;
        final BorderRadius currentRadius;
        final double borderAlpha;
        final double scrimFactor;
        final double shadowFactor;

        switch (_phase) {
          case _ComposerBackPhase.idle:
            final t = clampDouble(_morphCurve.value, 0, 1);
            currentRect = Rect.lerp(sourceRect, targetRect, t)!;
            contentScale = 1.0;
            currentRadius = BorderRadius.lerp(
              AppRadius.panelAll,
              BorderRadius.zero,
              t,
            )!;
            borderAlpha = clampDouble(1.0 - t, 0, 1);
            scrimFactor = t;
            // 形变中段叠加克制投影增强层级，完全铺满或落回编辑框后消退。
            shadowFactor = math.sin(t * math.pi);
          case _ComposerBackPhase.dragging:
          case _ComposerBackPhase.cancelling:
            final snap = _computeDragSnapshot(
              targetRect: targetRect,
              displayRadii: displayRadii,
              progress: _backDragController.value,
              swipeEdge: _swipeEdge,
            );
            currentRect = snap.rect;
            contentScale = snap.scale;
            currentRadius = snap.radius;
            borderAlpha = snap.borderAlpha;
            scrimFactor = snap.scrimFactor;
            shadowFactor = snap.borderAlpha;
          case _ComposerBackPhase.committing:
            final snap = _commitSnapshot;
            final commitRaw = clampDouble(1.0 - widget.animation.value, 0, 1);
            final t = AppMotion.pageExitCurve.transform(commitRaw);
            if (snap == null) {
              currentRect = Rect.lerp(targetRect, sourceRect, t)!;
              contentScale = 1.0;
              currentRadius = BorderRadius.lerp(
                BorderRadius.zero,
                AppRadius.panelAll,
                t,
              )!;
              borderAlpha = t;
              scrimFactor = 1.0 - Curves.easeOut.transform(commitRaw);
              shadowFactor = math.sin((1.0 - t) * math.pi);
            } else {
              // 自松手瞬间的缩略矩形与缩放系数平滑过渡至编辑框，首帧零跳变。
              currentRect = Rect.lerp(snap.rect, sourceRect, t)!;
              contentScale = lerpDouble(snap.scale, 1.0, t)!;
              currentRadius = BorderRadius.lerp(
                snap.radius,
                AppRadius.panelAll,
                t,
              )!;
              borderAlpha = lerpDouble(snap.borderAlpha, 1.0, t)!;
              scrimFactor =
                  snap.scrimFactor *
                  (1.0 - Curves.easeOut.transform(commitRaw));
              shadowFactor = snap.borderAlpha * (1.0 - t);
            }
        }

        final safeScale = clampDouble(contentScale, 0.5, 1.0);
        final logicalWidth = math.max(1.0, currentRect.width / safeScale);
        final logicalHeight = math.max(1.0, currentRect.height / safeScale);
        final scrimAlpha = clampDouble(qy.scrim.a * scrimFactor, 0, 1);
        final borderColor = borderAlpha > 0.001
            ? qy.line.withValues(alpha: clampDouble(borderAlpha, 0, 1))
            : null;
        final shadowColor = shadowFactor > 0.001
            ? qy.shadow.withValues(
                alpha: clampDouble(qy.shadow.a * shadowFactor, 0, 1),
              )
            : null;

        // 始终保持固定子树拓扑，避免阶段切换 reparent 导致输入框焦点或选区重置。
        return Stack(
          fit: StackFit.expand,
          children: [
            IgnorePointer(
              child: ColoredBox(
                color: scrimAlpha > 0.001
                    ? qy.scrim.withValues(alpha: scrimAlpha)
                    : Colors.transparent,
              ),
            ),
            Positioned(
              left: currentRect.left,
              top: currentRect.top,
              width: currentRect.width,
              height: currentRect.height,
              child: DecoratedBox(
                key: chatFullscreenComposerSurfaceKey,
                decoration: BoxDecoration(
                  borderRadius: currentRadius,
                  boxShadow: shadowColor == null
                      ? null
                      : [
                          BoxShadow(
                            color: shadowColor,
                            blurRadius: 20,
                            offset: const Offset(0, 6),
                          ),
                        ],
                ),
                child: DecoratedBox(
                  position: DecorationPosition.foreground,
                  decoration: borderColor == null
                      ? const BoxDecoration()
                      : BoxDecoration(
                          borderRadius: currentRadius,
                          border: Border.all(color: borderColor),
                        ),
                  child: ClipRRect(
                    borderRadius: currentRadius,
                    clipBehavior: currentRadius == BorderRadius.zero
                        ? Clip.none
                        : Clip.antiAlias,
                    child: ColoredBox(
                      color: qy.surface,
                      child: OverflowBox(
                        alignment: Alignment.topLeft,
                        minWidth: logicalWidth,
                        maxWidth: logicalWidth,
                        minHeight: logicalHeight,
                        maxHeight: logicalHeight,
                        child: Transform.scale(
                          scale: safeScale,
                          alignment: Alignment.topLeft,
                          child: child,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
