import 'package:flutter/widgets.dart';

/// 弹窗、底板与媒体预览共用路由时钟。只改变遮罩颜色进度，保留原路由的
/// 点击行为和无障碍裁剪。手势预览的额外透明度在松手时保持，避免两次淡出。
mixin AppScrimMotion<T> on ModalRoute<T> {
  CurvedAnimation? _scrim;

  @override
  Widget buildModalBarrier() {
    final barrier = super.buildModalBarrier();
    final color = barrierColor;
    if (barrier is! AnimatedModalBarrier ||
        color == null ||
        transitionDuration == Duration.zero) {
      return barrier;
    }
    // 全程保留渐变余量，中途关闭不会遇到前半程已到顶的透明度平台。
    final opacity = _scrim ??= CurvedAnimation(
      parent: animation!,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeIn,
    );
    return AnimatedModalBarrier(
      color: opacity.drive(
        ColorTween(begin: color.withValues(alpha: 0), end: color),
      ),
      dismissible: barrier.dismissible,
      semanticsLabel: barrier.semanticsLabel,
      barrierSemanticsDismissible: barrier.barrierSemanticsDismissible,
      onDismiss: barrier.onDismiss,
      clipDetailsNotifier: barrier.clipDetailsNotifier,
      semanticsOnTapHint: barrier.semanticsOnTapHint,
    );
  }

  @override
  void dispose() {
    _scrim?.dispose();
    super.dispose();
  }
}
