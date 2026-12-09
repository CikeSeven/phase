import 'dart:ui' show clampDouble, lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_motion.dart';
import '../theme/qiaoyue_colors.dart';

/// 以「底部面板样式」向上滑入、向下滑出的大图预览页面路由（不使用 BottomSheet 布局）。
///
/// - 输入：页面构建器 [builder]、减少动画开关 [reducedMotion] 与遮罩色 [scrimColor]。
/// - 输出：非不透明 [PageRoute]，常规打开 380ms 标准弹簧向上展开、关闭 280ms
///   起手即滑的翻转减速曲线向下退场（遵守 docs/rules/motion.md），并支持 Android
///   预测性返回手势（底部中点锚定等比微缩下沉，取消复原、确认顺滑下滑退场）与顶部把手下拉关闭。
/// - 副作用：打开前主动释放输入框焦点，防止关闭预览后软键盘回弹；手势期间维护
///   [NavigatorState.didStartUserGesture] / [NavigatorState.didStopUserGesture]。

/// 打开底部展开式大图预览页面（自动先收起软键盘焦点）。
Future<T?> showAppMediaPreview<T>({
  required BuildContext context,
  required WidgetBuilder builder,
}) {
  FocusManager.instance.primaryFocus?.unfocus();
  final navigator = Navigator.of(context);
  final labels = MaterialLocalizations.of(context);
  final scrimColor =
      Theme.of(context).bottomSheetTheme.modalBarrierColor ?? context.qy.scrim;
  return navigator.push<T>(
    AppMediaPreviewRoute<T>(
      builder: builder,
      reducedMotion: AppMotion.reduce(context),
      barrierLabel: labels.scrimLabel,
      scrimColor: scrimColor,
    ),
  );
}

/// 供面板内把手下拉手势与路由协同的控制器范围。
class AppMediaPreviewRouteScope extends InheritedWidget {
  const AppMediaPreviewRouteScope({
    required this.onDragProgressChanged,
    required this.onDismissImmediately,
    required super.child,
    super.key,
  });

  /// 外部把手下拉进度（0.0 静止 → 1.0 完全滑出），用于同步减淡背景遮罩。
  final ValueChanged<double> onDragProgressChanged;

  /// 把手下拉已将面板滑出屏幕后直接退栈，避免再重复播放一遍路由下滑动画。
  final VoidCallback onDismissImmediately;

  static AppMediaPreviewRouteScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppMediaPreviewRouteScope>();

  @override
  bool updateShouldNotify(AppMediaPreviewRouteScope oldWidget) =>
      onDragProgressChanged != oldWidget.onDragProgressChanged ||
      onDismissImmediately != oldWidget.onDismissImmediately;
}

class AppMediaPreviewRoute<T> extends PageRoute<T> {
  AppMediaPreviewRoute({
    required this.builder,
    required this.reducedMotion,
    required this.scrimColor,
    required this.barrierLabel,
    super.settings,
  });

  final WidgetBuilder builder;
  final bool reducedMotion;
  final Color scrimColor;

  @override
  final String barrierLabel;

  final ValueNotifier<double> _barrierOpacityFactor = ValueNotifier<double>(1);
  bool _dismissedByDrag = false;

  @override
  bool get opaque => false;

  @override
  bool get barrierDismissible => true;

  @override
  bool get maintainState => true;

  @override
  Color get barrierColor => scrimColor;

  @override
  Curve get barrierCurve => const Interval(0, 200 / 380, curve: Curves.easeOut);

  @override
  Duration get transitionDuration =>
      reducedMotion ? Duration.zero : AppMotion.sheetOpen;

  @override
  Duration get reverseTransitionDuration => (reducedMotion || _dismissedByDrag)
      ? Duration.zero
      : AppMotion.sheetClose;

  void _updateDragBarrier(double dragProgress) {
    final p = clampDouble(dragProgress, 0, 1);
    _barrierOpacityFactor.value = lerpDouble(1.0, 0.25, p)!;
  }

  void _dismissAfterDrag() {
    _dismissedByDrag = true;
    _barrierOpacityFactor.value = 0;
    navigator?.pop();
  }

  @override
  void dispose() {
    _barrierOpacityFactor.dispose();
    super.dispose();
  }

  @override
  Widget buildModalBarrier() {
    final barrier = super.buildModalBarrier();
    if (barrierColor.a == 0 || offstage) return barrier;
    return FadeTransition(
      opacity: Animation.fromValueListenable(_barrierOpacityFactor),
      child: barrier,
    );
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return AppMediaPreviewRouteScope(
      onDragProgressChanged: _updateDragBarrier,
      onDismissImmediately: _dismissAfterDrag,
      child: builder(context),
    );
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (reducedMotion || _dismissedByDrag) return child;
    return _MediaPreviewSlideTransition(
      route: this,
      animation: animation,
      barrierOpacityFactor: _barrierOpacityFactor,
      child: child,
    );
  }
}

enum _PreviewBackPhase { idle, dragging, cancelling, committing }

class _MediaPreviewSlideTransition extends StatefulWidget {
  const _MediaPreviewSlideTransition({
    required this.route,
    required this.animation,
    required this.barrierOpacityFactor,
    required this.child,
  });

  final AppMediaPreviewRoute<dynamic> route;
  final Animation<double> animation;
  final ValueNotifier<double> barrierOpacityFactor;
  final Widget child;

  @override
  State<_MediaPreviewSlideTransition> createState() =>
      _MediaPreviewSlideTransitionState();
}

class _MediaPreviewSlideTransitionState
    extends State<_MediaPreviewSlideTransition>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const double _minScale = 0.90;
  static const double _maxDownShift = 24.0;
  static const double _minBarrierOpacity = 0.72;
  static const Duration _cancelDuration = Duration(milliseconds: 220);

  static const Curve _dragCurve = Curves.easeOutQuad;
  static const Curve _cancelCurve = Curves.easeOutCubic;

  late CurvedAnimation _slideCurve;
  late final AnimationController _backDragController = AnimationController(
    vsync: this,
    value: 0,
  );

  _PreviewBackPhase _phase = _PreviewBackPhase.idle;
  double _commitScale = 1;
  double _commitDy = 0;
  double _commitStartBarrier = 1;
  NavigatorState? _gestureNavigator;

  bool get _canStartBackGesture {
    if (!mounted) return false;
    if (AppMotion.reduce(context)) return false;
    return widget.route.isCurrent && widget.route.popGestureEnabled;
  }

  @override
  void initState() {
    super.initState();
    _slideCurve = _createSlideCurve(widget.animation);
    WidgetsBinding.instance.addObserver(this);
    _backDragController.addListener(_syncBackBarrierOpacity);
    widget.animation.addListener(_syncCommitBarrierOpacity);
    widget.animation.addStatusListener(_handleRouteAnimationStatus);
  }

  CurvedAnimation _createSlideCurve(Animation<double> parent) =>
      CurvedAnimation(
        parent: parent,
        curve: AppMotion.sheetOpenCurve,
        // 严格遵守 docs/rules/motion.md：退场使用翻转后的减速曲线，起手即滑、末尾缓停。
        reverseCurve: AppMotion.sheetCloseReverseCurve,
      );

  @override
  void didUpdateWidget(_MediaPreviewSlideTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      oldWidget.animation.removeListener(_syncCommitBarrierOpacity);
      oldWidget.animation.removeStatusListener(_handleRouteAnimationStatus);
      _slideCurve.dispose();
      _slideCurve = _createSlideCurve(widget.animation);
      widget.animation.addListener(_syncCommitBarrierOpacity);
      widget.animation.addStatusListener(_handleRouteAnimationStatus);
    }
  }

  @override
  void dispose() {
    _stopUserGesture();
    widget.animation.removeListener(_syncCommitBarrierOpacity);
    widget.animation.removeStatusListener(_handleRouteAnimationStatus);
    _backDragController.removeListener(_syncBackBarrierOpacity);
    _backDragController.dispose();
    _slideCurve.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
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
    if (_phase == _PreviewBackPhase.committing &&
        status == AnimationStatus.dismissed) {
      _stopUserGesture();
    }
  }

  void _syncBackBarrierOpacity() {
    if (_phase == _PreviewBackPhase.committing) return;
    final eased = _dragCurve.transform(_backDragController.value);
    widget.barrierOpacityFactor.value = lerpDouble(
      1.0,
      _minBarrierOpacity,
      eased,
    )!;
  }

  void _syncCommitBarrierOpacity() {
    if (_phase != _PreviewBackPhase.committing) return;
    final commitRaw = clampDouble(1.0 - widget.animation.value, 0, 1);
    final fade = 1.0 - Curves.easeOut.transform(commitRaw);
    widget.barrierOpacityFactor.value = _commitStartBarrier * fade;
  }

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    if (backEvent.isButtonEvent || !_canStartBackGesture) return false;
    _phase = _PreviewBackPhase.dragging;
    _backDragController.stop();
    _backDragController.value = clampDouble(backEvent.progress, 0, 1);
    _startUserGesture();
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    if (!mounted ||
        !widget.route.isCurrent ||
        _phase != _PreviewBackPhase.dragging) {
      return;
    }
    _backDragController.value = clampDouble(backEvent.progress, 0, 1);
  }

  @override
  void handleCancelBackGesture() {
    if (!mounted ||
        _phase == _PreviewBackPhase.idle ||
        _phase == _PreviewBackPhase.committing) {
      return;
    }
    if (!widget.route.isCurrent || _backDragController.value <= 0.001) {
      _backDragController.value = 0;
      _phase = _PreviewBackPhase.idle;
      widget.barrierOpacityFactor.value = 1;
      _stopUserGesture();
      return;
    }
    _phase = _PreviewBackPhase.cancelling;
    _backDragController
        .animateTo(0, duration: _cancelDuration, curve: _cancelCurve)
        .whenCompleteOrCancel(() {
          if (!mounted || _phase != _PreviewBackPhase.cancelling) return;
          _phase = _PreviewBackPhase.idle;
          widget.barrierOpacityFactor.value = 1;
          _stopUserGesture();
        });
  }

  @override
  void handleCommitBackGesture() {
    if (!mounted ||
        _phase == _PreviewBackPhase.idle ||
        _phase == _PreviewBackPhase.committing) {
      return;
    }
    if (!widget.route.isCurrent) {
      _backDragController.value = 0;
      _phase = _PreviewBackPhase.idle;
      widget.barrierOpacityFactor.value = 1;
      _stopUserGesture();
      return;
    }
    final eased = _dragCurve.transform(_backDragController.value);
    setState(() {
      _commitScale = lerpDouble(1.0, _minScale, eased)!;
      _commitDy = lerpDouble(0.0, _maxDownShift, eased)!;
      _commitStartBarrier = lerpDouble(1.0, _minBarrierOpacity, eased)!;
      _phase = _PreviewBackPhase.committing;
    });
    _syncCommitBarrierOpacity();
    widget.route.navigator?.pop();
    if (widget.animation.isDismissed) {
      _stopUserGesture();
    }
  }

  @override
  Widget build(BuildContext context) {
    final sliding = AnimatedBuilder(
      animation: _slideCurve,
      child: RepaintBoundary(child: widget.child),
      builder: (context, child) {
        final offsetY = 1.0 - _slideCurve.value;
        return FractionalTranslation(
          translation: Offset(0, offsetY),
          child: child,
        );
      },
    );

    return AnimatedBuilder(
      animation: _backDragController,
      child: sliding,
      builder: (context, child) {
        final double scale;
        final double dy;
        switch (_phase) {
          case _PreviewBackPhase.idle:
            scale = 1;
            dy = 0;
          case _PreviewBackPhase.dragging:
          case _PreviewBackPhase.cancelling:
            final eased = _dragCurve.transform(_backDragController.value);
            scale = lerpDouble(1.0, _minScale, eased)!;
            dy = lerpDouble(0.0, _maxDownShift, eased)!;
          case _PreviewBackPhase.committing:
            scale = _commitScale;
            dy = _commitDy;
        }
        final matrix = scale == 1 && dy == 0
            ? Matrix4.identity()
            : (Matrix4.translationValues(0, dy, 0)
                ..scaleByDouble(scale, scale, 1, 1));
        return Transform(
          alignment: Alignment.bottomCenter,
          transform: matrix,
          child: child,
        );
      },
    );
  }
}
