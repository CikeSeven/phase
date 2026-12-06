import 'package:flutter/material.dart';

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

  // 底层页面保持静止，无需订阅上层设置页的动画帧；
  // 自身转场与预测性返回手势直接沿用 MaterialRouteTransitionMixin 委托的主题实现。
  @override
  bool canTransitionFrom(TransitionRoute<dynamic> previousRoute) => false;

  @override
  DelegatedTransitionBuilder? get delegatedTransition => null;
}
