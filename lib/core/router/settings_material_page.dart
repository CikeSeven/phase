import 'package:flutter/material.dart';

import '../theme/app_page_transitions.dart';

/// 向路由子树提供「设置与助手页返回手势预测」开关状态，缺省为关闭。
///
/// 由应用根装配层挂载在 [Navigator] 之外，使已打开的设置或助手页在切换开关后
/// 立即生效，无需重建路由器或重新进入页面。
class SettingsPredictiveBackScope extends InheritedWidget {
  const SettingsPredictiveBackScope({
    required this.enabled,
    required super.child,
    super.key,
  });

  final bool enabled;

  static bool of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<SettingsPredictiveBackScope>()
          ?.enabled ??
      false;

  @override
  bool updateShouldNotify(SettingsPredictiveBackScope oldWidget) =>
      enabled != oldWidget.enabled;
}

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
  ) => PredictiveBackPageTransition(
    route: this,
    animation: animation,
    predictivePreview: SettingsPredictiveBackScope.of(context),
    showNormalSlideScrim: false,
    child: child,
  );
}
