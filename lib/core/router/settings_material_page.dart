import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_motion.dart';

class SettingsMaterialPage extends MaterialPage<void> {
  const SettingsMaterialPage({required super.child, super.key});

  @override
  Route<void> createRoute(BuildContext context) => _SettingsRoute(this);
}

class _SettingsRoute extends PageRoute<void>
    with MaterialRouteTransitionMixin<void> {
  _SettingsRoute(SettingsMaterialPage page) : super(settings: page);

  @override
  bool get maintainState => true;

  @override
  Widget buildContent(BuildContext context) =>
      (settings as SettingsMaterialPage).child;

  // 不把上层动画委托给聊天页面，避免退出时短暂缩小底页。
  @override
  bool canTransitionFrom(TransitionRoute<dynamic> previousRoute) => false;

  @override
  DelegatedTransitionBuilder? get delegatedTransition => null;

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => _SettingsSlide(route: this, animation: animation, child: child);
}

class _SettingsSlide extends StatefulWidget {
  const _SettingsSlide({
    required this.route,
    required this.animation,
    required this.child,
  });

  final PageRoute<void> route;
  final Animation<double> animation;
  final Widget child;

  @override
  State<_SettingsSlide> createState() => _SettingsSlideState();
}

class _SettingsSlideState extends State<_SettingsSlide>
    with WidgetsBindingObserver {
  late final _progress = CurvedAnimation(
    parent: widget.animation,
    curve: AppMotion.pageEnterCurve,
    reverseCurve: AppMotion.pageReverseCurve,
  );
  late final _position = _progress.drive(
    Tween(begin: const Offset(1, 0), end: Offset.zero),
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _progress.dispose();
    super.dispose();
  }

  // 系统只在手势提交时通知导航器。拖动和取消均不驱动路由控制器，
  // 也不提前唤醒底层会话。maybePop 会重新检查编辑页的未保存拦截。
  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) =>
      !backEvent.isButtonEvent &&
      widget.route.isCurrent &&
      widget.route.popGestureEnabled &&
      !AppMotion.reduce(context);

  @override
  void handleCommitBackGesture() {
    if (mounted && widget.route.isCurrent) {
      widget.route.navigator?.maybePop();
    }
  }

  @override
  Widget build(BuildContext context) => SlideTransition(
    position: AppMotion.reduce(context)
        ? const AlwaysStoppedAnimation(Offset.zero)
        : _position,
    child: RepaintBoundary(child: widget.child),
  );
}
