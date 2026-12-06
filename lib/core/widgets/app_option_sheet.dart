import 'dart:ui' show clampDouble, lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_motion.dart';
import '../theme/qiaoyue_colors.dart';

/// 巧月底部弹出面板路由与 Android 预测性返回手势过渡。
///
/// 输入：内容构造器 [builder]、主题捕获、遮罩样式与 [AnimationStyle]。
/// 输出：统一呈现的底部弹出面板路由——常规开关保持 380ms 标准弹簧入场 / 280ms 临界阻尼退场；
/// 预测性返回拖动期间以屏幕底部居中为锚点等比缩小并向下轻移，遮罩同步轻微减淡；
/// 取消时平滑复原，松手确认后从当前缩略位置顺滑向下滑出并淡出遮罩。
/// 副作用：注册/注销 [WidgetsBindingObserver] 监听 `SystemChannels.backGesture`，
/// 并在手势起止时同步维护 `Navigator.didStartUserGesture` / `didStopUserGesture`。
Future<T?> showAppOptionSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  Color? backgroundColor,
  bool? showDragHandle,
}) {
  final navigator = Navigator.of(context);
  final labels = MaterialLocalizations.of(context);
  return navigator.push(
    AppOptionSheetRoute<T>(
      builder: builder,
      capturedThemes: InheritedTheme.capture(
        from: context,
        to: navigator.context,
      ),
      barrierLabel: labels.scrimLabel,
      barrierOnTapHint: labels.scrimOnTapHint(labels.bottomSheetLabel),
      modalBarrierColor: Theme.of(context).bottomSheetTheme.modalBarrierColor,
      backgroundColor: backgroundColor,
      showDragHandle: showDragHandle,
      sheetAnimationStyle: AppMotion.sheetStyle(context),
    ),
  );
}

/// 巧月底部面板路由：380ms 标准弹簧上滑入场、280ms 临界阻尼退场（不回弹）、200ms 遮罩淡入，
/// 并支持向下缩小预览与顺滑下滑离场的预测性返回手势。
class AppOptionSheetRoute<T> extends ModalBottomSheetRoute<T> {
  // ModalBottomSheetRoute 的 CurvedAnimation 在反向退场 (1.0 -> 0.0) 时直接按
  // reverseCurve.transform(t) 求值，必须传入翻转后的减速曲线才能实现“起手即滑、末尾缓停”。
  static final Curve _sheetCloseReverseCurve = AppMotion.pageExitCurve.flipped;

  static AnimationStyle? _resolveAnimationStyle(AnimationStyle? style) {
    if (style == null ||
        style == AnimationStyle.noAnimation ||
        style.reverseDuration == Duration.zero) {
      return style;
    }
    return style.copyWith(reverseCurve: _sheetCloseReverseCurve);
  }

  AppOptionSheetRoute({
    required WidgetBuilder builder,
    super.capturedThemes,
    required super.barrierLabel,
    super.barrierOnTapHint,
    super.modalBarrierColor,
    super.backgroundColor,
    super.showDragHandle,
    required AnimationStyle? sheetAnimationStyle,
  }) : super(
         sheetAnimationStyle: _resolveAnimationStyle(sheetAnimationStyle),
         isScrollControlled: true,
         useSafeArea: true,
         clipBehavior: Clip.none,
         builder: (context) {
           final content = RepaintBoundary(child: builder(context));
           // 非透明底的紧凑底板（如消息操作、导出）也补齐底部 48dp 延伸裙边，
           // 防止标准弹簧向上超调时在屏幕底部露出缝隙。
           if (backgroundColor == Colors.transparent) return content;
           return Stack(
             clipBehavior: Clip.none,
             children: [
               Positioned(
                 left: 0,
                 right: 0,
                 bottom: -48,
                 height: 48,
                 child: ColoredBox(
                   color: backgroundColor ?? context.qy.surface,
                 ),
               ),
               content,
             ],
           );
         },
       );

  final ValueNotifier<double> _predictiveBarrierOpacity = ValueNotifier<double>(
    1,
  );

  @override
  Curve get barrierCurve => const Interval(0, 200 / 380, curve: Curves.easeOut);

  @override
  void dispose() {
    _predictiveBarrierOpacity.dispose();
    super.dispose();
  }

  @override
  Widget buildModalBarrier() {
    final barrier = super.buildModalBarrier();
    if (barrierColor.a == 0 || offstage) return barrier;
    // opacity == 1.0 时 FadeTransition 直接透传绘制，零离屏层开销，
    // 同时完整保留父类 ModalBottomSheetRoute 的语义裁剪与点击关闭行为。
    return FadeTransition(
      opacity: Animation.fromValueListenable(_predictiveBarrierOpacity),
      child: barrier,
    );
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return _PredictiveBackSheetTransition(
      route: this,
      animation: animation,
      barrierOpacity: _predictiveBarrierOpacity,
      child: child,
    );
  }
}

enum _SheetBackPhase { idle, dragging, cancelling, committing }

class _PredictiveBackSheetTransition extends StatefulWidget {
  const _PredictiveBackSheetTransition({
    required this.route,
    required this.animation,
    required this.barrierOpacity,
    required this.child,
  });

  final AppOptionSheetRoute<dynamic> route;
  final Animation<double> animation;
  final ValueNotifier<double> barrierOpacity;
  final Widget child;

  @override
  State<_PredictiveBackSheetTransition> createState() =>
      _PredictiveBackSheetTransitionState();
}

class _PredictiveBackSheetTransitionState
    extends State<_PredictiveBackSheetTransition>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  // 拖动预览时以屏幕底边中点为锚点等比缩小至 90% 并向下沉移 24dp，
  // 既与页面预测返回保持一致的手感语言，又完全藏住底部 48dp 防露缝裙边。
  static const double _minScale = 0.90;
  static const double _maxDownShift = 24.0;
  static const double _minBarrierOpacity = 0.72;
  static const Duration _cancelDuration = Duration(milliseconds: 220);

  static const Curve _dragCurve = Curves.easeOutQuad;
  static const Curve _cancelCurve = Curves.easeOutCubic;

  late final AnimationController _dragController = AnimationController(
    vsync: this,
    value: 0,
  );

  _SheetBackPhase _phase = _SheetBackPhase.idle;
  double _commitScale = 1;
  double _commitDy = 0;
  double _commitStartBarrier = 1;

  // 缓存手势发起时的 Navigator 引用，避免路由中途被外部 removeRoute 后无法成对释放计数。
  NavigatorState? _gestureNavigator;

  bool get _canStartGesture {
    if (!mounted) return false;
    if (AppMotion.reduce(context)) return false;
    return widget.route.isCurrent && widget.route.popGestureEnabled;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _dragController.addListener(_syncBarrierOpacity);
    widget.animation.addListener(_syncCommitBarrierOpacity);
    widget.animation.addStatusListener(_handleRouteAnimationStatus);
  }

  @override
  void didUpdateWidget(_PredictiveBackSheetTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      oldWidget.animation.removeListener(_syncCommitBarrierOpacity);
      oldWidget.animation.removeStatusListener(_handleRouteAnimationStatus);
      widget.animation.addListener(_syncCommitBarrierOpacity);
      widget.animation.addStatusListener(_handleRouteAnimationStatus);
    }
  }

  @override
  void dispose() {
    _stopUserGesture();
    widget.animation.removeListener(_syncCommitBarrierOpacity);
    widget.animation.removeStatusListener(_handleRouteAnimationStatus);
    _dragController.removeListener(_syncBarrierOpacity);
    _dragController.dispose();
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
    if (_phase == _SheetBackPhase.committing &&
        status == AnimationStatus.dismissed) {
      _stopUserGesture();
    }
  }

  void _syncBarrierOpacity() {
    if (_phase == _SheetBackPhase.committing) return;
    final eased = _dragCurve.transform(_dragController.value);
    widget.barrierOpacity.value = lerpDouble(1.0, _minBarrierOpacity, eased)!;
  }

  void _syncCommitBarrierOpacity() {
    if (_phase != _SheetBackPhase.committing) return;
    final commitRaw = clampDouble(1.0 - widget.animation.value, 0, 1);
    final fade = 1.0 - Curves.easeOut.transform(commitRaw);
    widget.barrierOpacity.value = _commitStartBarrier * fade;
  }

  // WidgetsBindingObserver: 系统预测性返回手势回调。

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    if (backEvent.isButtonEvent || !_canStartGesture) {
      return false;
    }
    _phase = _SheetBackPhase.dragging;
    _dragController.stop();
    _dragController.value = clampDouble(backEvent.progress, 0, 1);
    _startUserGesture();
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    if (!mounted ||
        !widget.route.isCurrent ||
        _phase != _SheetBackPhase.dragging) {
      return;
    }
    // 拖动期间仅更新 AnimationController.value，零 setState 开销。
    _dragController.value = clampDouble(backEvent.progress, 0, 1);
  }

  @override
  void handleCancelBackGesture() {
    if (!mounted ||
        _phase == _SheetBackPhase.idle ||
        _phase == _SheetBackPhase.committing) {
      return;
    }
    if (!widget.route.isCurrent || _dragController.value <= 0.001) {
      _dragController.value = 0;
      _phase = _SheetBackPhase.idle;
      widget.barrierOpacity.value = 1;
      _stopUserGesture();
      return;
    }
    _phase = _SheetBackPhase.cancelling;
    _dragController
        .animateTo(0, duration: _cancelDuration, curve: _cancelCurve)
        .whenCompleteOrCancel(() {
          if (!mounted || _phase != _SheetBackPhase.cancelling) return;
          _phase = _SheetBackPhase.idle;
          widget.barrierOpacity.value = 1;
          _stopUserGesture();
        });
  }

  @override
  void handleCommitBackGesture() {
    if (!mounted ||
        _phase == _SheetBackPhase.idle ||
        _phase == _SheetBackPhase.committing) {
      return;
    }
    if (!widget.route.isCurrent) {
      _dragController.value = 0;
      _phase = _SheetBackPhase.idle;
      widget.barrierOpacity.value = 1;
      _stopUserGesture();
      return;
    }
    final eased = _dragCurve.transform(_dragController.value);
    setState(() {
      _commitScale = lerpDouble(1.0, _minScale, eased)!;
      _commitDy = lerpDouble(0.0, _maxDownShift, eased)!;
      _commitStartBarrier = lerpDouble(1.0, _minBarrierOpacity, eased)!;
      _phase = _SheetBackPhase.committing;
    });
    _syncCommitBarrierOpacity();

    widget.route.navigator?.pop();
    if (widget.animation.isDismissed) {
      _stopUserGesture();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (AppMotion.reduce(context)) return widget.child;

    return AnimatedBuilder(
      animation: _dragController,
      child: widget.child,
      builder: (context, child) {
        final double scale;
        final double dy;
        switch (_phase) {
          case _SheetBackPhase.idle:
            scale = 1;
            dy = 0;
          case _SheetBackPhase.dragging:
          case _SheetBackPhase.cancelling:
            final eased = _dragCurve.transform(_dragController.value);
            scale = lerpDouble(1.0, _minScale, eased)!;
            dy = lerpDouble(0.0, _maxDownShift, eased)!;
          case _SheetBackPhase.committing:
            // 松手后保持当前缩略比例与沉移基线，由 ModalBottomSheetRoute 主动画
            // 沿临界阻尼曲线顺滑向下移出屏幕底部，首帧零跳变。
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
