import 'package:flutter/material.dart';

import '../theme/app_motion.dart';

/// 巧月浮层/弹窗过渡：进入 420ms 回弹弹簧（位移 + 0.95→1.0 缩放 + 160ms 淡入），
/// 退出 240ms 临界阻尼（不回弹），遵守系统「减少动画」。
class AppPopupTransition extends StatefulWidget {
  const AppPopupTransition({
    required this.progress,
    required this.child,
    this.alignment = Alignment.center,
    this.slideY = 12,
    this.beginScale = 0.95,
    super.key,
  });

  final Animation<double> progress;
  final Widget child;
  final Alignment alignment;
  final double slideY;
  final double beginScale;

  @override
  State<AppPopupTransition> createState() => _AppPopupTransitionState();
}

class _AppPopupTransitionState extends State<AppPopupTransition> {
  late CurvedAnimation _transform;
  late CurvedAnimation _opacity;

  void _bind() {
    _transform = CurvedAnimation(
      parent: widget.progress,
      curve: AppMotion.bounceCurve,
      reverseCurve: AppMotion.criticalFastReverseCurve,
    );
    // 透明度使用夹紧缓动，避免回弹弹簧 > 1.0 触发 FadeTransition 断言。
    _opacity = CurvedAnimation(
      parent: widget.progress,
      curve: const Interval(0, 0.42, curve: Curves.easeOut),
      reverseCurve: const Interval(0.3, 1, curve: Curves.easeIn),
    );
  }

  @override
  void initState() {
    super.initState();
    _bind();
  }

  @override
  void didUpdateWidget(AppPopupTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.progress != widget.progress) {
      _transform.dispose();
      _opacity.dispose();
      _bind();
    }
  }

  @override
  void dispose() {
    _transform.dispose();
    _opacity.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (AppMotion.reduce(context)) return widget.child;
    return AnimatedBuilder(
      animation: widget.progress,
      child: RepaintBoundary(child: widget.child),
      builder: (context, child) {
        final t = _transform.value;
        final scale = widget.beginScale + (1 - widget.beginScale) * t;
        final dy = widget.slideY * (1 - t);
        return FadeTransition(
          opacity: _opacity,
          child: Transform(
            alignment: widget.alignment,
            transform: Matrix4.translationValues(0, dy, 0)
              ..scaleByDouble(scale, scale, 1, 1),
            child: child,
          ),
        );
      },
    );
  }
}
