import 'dart:async';

import 'package:flutter/material.dart';

import '../theme/app_motion.dart';
import '../theme/qiaoyue_colors.dart';

/// 巧月克制环形加载指示器：细描边环形，默认使用茜色。
class AppLoadingIndicator extends StatelessWidget {
  const AppLoadingIndicator({
    super.key,
    this.size = 28,
    this.color,
    this.semanticsLabel = '正在加载',
  }) : _inheritColor = false;

  const AppLoadingIndicator.small({
    super.key,
    this.size = 18,
    this.color,
    this.semanticsLabel = '正在加载',
  }) : _inheritColor = true;

  final double size;
  final Color? color;
  final String semanticsLabel;
  final bool _inheritColor;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final reduced = AppMotion.reduce(context);
    final active =
        color ?? (_inheritColor ? IconTheme.of(context).color : qy.accent);
    return SizedBox.square(
      dimension: size,
      child: RepaintBoundary(
        child: TickerMode(
          enabled: !reduced,
          child: CircularProgressIndicator(
            value: reduced ? 0.72 : null,
            strokeWidth: size <= 20 ? 2.0 : 2.4,
            color: active,
            backgroundColor: qy.ringTrack,
            semanticsLabel: semanticsLabel,
          ),
        ),
      ),
    );
  }
}

/// 固定反馈槽位；短操作不闪现图形，慢操作仍显示真实加载状态。
class AppDelayedLoadingIndicator extends StatefulWidget {
  const AppDelayedLoadingIndicator({
    required this.loading,
    required this.semanticsLabel,
    super.key,
    this.placeholder,
    this.collapseWhenIdle = false,
    this.padding,
  });

  final bool loading;
  final String semanticsLabel;
  final Widget? placeholder;
  final bool collapseWhenIdle;
  final EdgeInsetsGeometry? padding;

  @override
  State<AppDelayedLoadingIndicator> createState() =>
      _AppDelayedLoadingIndicatorState();
}

class _AppDelayedLoadingIndicatorState
    extends State<AppDelayedLoadingIndicator> {
  Timer? _delay;
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    _update();
  }

  @override
  void didUpdateWidget(AppDelayedLoadingIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.loading != widget.loading) _update();
  }

  void _update() {
    _delay?.cancel();
    _visible = false;
    if (widget.loading) {
      _delay = Timer(const Duration(milliseconds: 200), () {
        if (mounted) setState(() => _visible = true);
      });
    }
  }

  @override
  void dispose() {
    _delay?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.collapseWhenIdle && !_visible && widget.placeholder == null) {
      return const SizedBox.shrink();
    }
    final child = SizedBox.square(
      dimension: 20,
      child: _visible
          ? AppLoadingIndicator.small(semanticsLabel: widget.semanticsLabel)
          : widget.placeholder,
    );
    return widget.padding == null
        ? child
        : Padding(padding: widget.padding!, child: child);
  }
}
