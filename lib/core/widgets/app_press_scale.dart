import 'package:flutter/material.dart';

/// 巧月规范不做按压缩放，按压仅保留颜色变化；此包装保留状态控制器签名供调用方兼容。
class AppPressScale extends StatefulWidget {
  const AppPressScale({required this.builder, super.key});

  final Widget Function(BuildContext context, WidgetStatesController states)
  builder;

  @override
  State<AppPressScale> createState() => _AppPressScaleState();
}

class _AppPressScaleState extends State<AppPressScale> {
  final _states = WidgetStatesController();

  @override
  void dispose() {
    _states.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _states);
}
