import 'dart:async';

import 'package:flutter/material.dart';

import '../theme/app_motion.dart';
import 'icons/icons.dart';

/// 巧月入场动效形态（对应 Prototype 关键帧）。
enum QiaoyueRevealKind {
  /// 内容抬升：`translateY(14 -> 0) scale(0.98 -> 1)` + 淡入，标准弹簧 300ms。
  rise,

  /// 空状态抬升：`translateY(14 -> 0) scale(0.98 -> 1)` + 淡入，标准弹簧 360ms。
  emptyRise,

  /// 卡片回弹：`translateY(12 -> 0) scale(0.95 -> 1)` + 淡入，回弹弹簧 420ms。
  card,

  /// 侧栏列表项横向错峰滑入：`translateX(-16 -> 0)` + 淡入，标准弹簧 300ms。
  slideItem,

  /// 轻量向上浮现：`translateY(10 -> 0)` + 淡入，标准弹簧 300ms。
  up,

  /// 纯淡入：180ms ease。
  fade,
}

/// 巧月一次性入场动画容器；自动处理延迟错峰、TickerMode 与系统「减少动画」。
class QiaoyueReveal extends StatefulWidget {
  const QiaoyueReveal({
    required this.child,
    super.key,
    this.kind = QiaoyueRevealKind.rise,
    this.delay = Duration.zero,
    this.animate = true,
    this.alignment = Alignment.center,
  });

  final Widget child;
  final QiaoyueRevealKind kind;
  final Duration delay;
  final bool animate;
  final Alignment alignment;

  @override
  State<QiaoyueReveal> createState() => _QiaoyueRevealState();
}

class _QiaoyueRevealState extends State<QiaoyueReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: _durationFor(widget.kind),
    value: widget.animate ? 0 : 1,
  );
  Timer? _delayTimer;
  bool _started = false;

  static Duration _durationFor(QiaoyueRevealKind kind) => switch (kind) {
    QiaoyueRevealKind.rise => AppMotion.contentRise,
    QiaoyueRevealKind.emptyRise => AppMotion.emptyRise,
    QiaoyueRevealKind.card => AppMotion.cardBounce,
    QiaoyueRevealKind.slideItem => AppMotion.contentRise,
    QiaoyueRevealKind.up => AppMotion.contentRise,
    QiaoyueRevealKind.fade => AppMotion.effects,
  };

  Curve get _transformCurve => switch (widget.kind) {
    QiaoyueRevealKind.rise => AppMotion.contentRiseCurve,
    QiaoyueRevealKind.emptyRise => AppMotion.standardCurve,
    QiaoyueRevealKind.card => AppMotion.bounceCurve,
    QiaoyueRevealKind.slideItem => AppMotion.contentRiseCurve,
    QiaoyueRevealKind.up => AppMotion.contentRiseCurve,
    QiaoyueRevealKind.fade => Curves.easeOut,
  };

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = AppMotion.reduce(context);
    if (!widget.animate || reduced) {
      _delayTimer?.cancel();
      _delayTimer = null;
      _controller.value = 1;
      _started = true;
      return;
    }
    if (!_started) {
      _started = true;
      if (widget.delay == Duration.zero) {
        _controller.forward();
      } else {
        _delayTimer = Timer(widget.delay, () {
          if (mounted) _controller.forward();
        });
      }
    }
  }

  @override
  void dispose() {
    _delayTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.animate || AppMotion.reduce(context)) return widget.child;
    return AnimatedBuilder(
      animation: _controller,
      // 隔离入场变换/透明动画期间的子树重绘，避免每帧重复录制列表项 DisplayList。
      child: RepaintBoundary(child: widget.child),
      builder: (context, child) {
        final raw = _controller.value;
        final settled = raw >= 1;
        final opacity = settled
            ? 1.0
            : Curves.easeOut.transform((raw * 1.8).clamp(0.0, 1.0));
        final t = settled ? 1.0 : _transformCurve.transform(raw);
        // 保持与动效进行期一致的节点结构，避免动画结束帧拆壳导致子树重建闪烁。
        final Widget transformed = switch (widget.kind) {
          QiaoyueRevealKind.rise || QiaoyueRevealKind.emptyRise => Transform(
            alignment: widget.alignment,
            transform: settled
                ? Matrix4.identity()
                : (Matrix4.translationValues(0, 14 * (1 - t), 0)
                    ..scaleByDouble(0.98 + 0.02 * t, 0.98 + 0.02 * t, 1, 1)),
            child: child,
          ),
          QiaoyueRevealKind.card => Transform(
            alignment: widget.alignment,
            transform: settled
                ? Matrix4.identity()
                : (Matrix4.translationValues(0, 12 * (1 - t), 0)
                    ..scaleByDouble(0.95 + 0.05 * t, 0.95 + 0.05 * t, 1, 1)),
            child: child,
          ),
          QiaoyueRevealKind.slideItem => Transform.translate(
            offset: settled ? Offset.zero : Offset(-16 * (1 - t), 0),
            child: child,
          ),
          QiaoyueRevealKind.up => Transform.translate(
            offset: settled ? Offset.zero : Offset(0, 10 * (1 - t)),
            child: child,
          ),
          QiaoyueRevealKind.fade => child!,
        };
        return Opacity(opacity: opacity, child: transformed);
      },
    );
  }
}

/// 巧月勾选回弹图标：`scale(0.3 -> 1.0)` 420ms 回弹弹簧 + 160ms 透明度缓变。
class QiaoyueBounceCheck extends StatefulWidget {
  const QiaoyueBounceCheck({
    required this.selected,
    required this.color,
    super.key,
    this.size = 18,
    this.icon = QiaoyueIcons.confirm,
  });

  final bool selected;
  final Color color;
  final double size;
  final QiaoyueIconData icon;

  @override
  State<QiaoyueBounceCheck> createState() => _QiaoyueBounceCheckState();
}

class _QiaoyueBounceCheckState extends State<QiaoyueBounceCheck>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: AppMotion.toggleBounce,
    reverseDuration: AppMotion.effects,
    value: widget.selected ? 1 : 0,
  );
  // 取消勾选时 easeIn 被倒放成起手即缩的减速；CurvedAnimation 锁定本轮方向，连点不跳变。
  late final CurvedAnimation _scale = CurvedAnimation(
    parent: _controller,
    curve: AppMotion.bounceCurve,
    reverseCurve: Curves.easeIn,
  );
  late final CurvedAnimation _fade = CurvedAnimation(
    parent: _controller,
    curve: const Interval(0, 1 / 2.4, curve: Curves.easeOut),
    reverseCurve: const Interval(1 - 1 / 2.4, 1, curve: Curves.easeIn),
  );
  bool _reduced = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = AppMotion.reduce(context);
    if (_reduced) _controller.value = widget.selected ? 1 : 0;
  }

  @override
  void didUpdateWidget(covariant QiaoyueBounceCheck oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected == oldWidget.selected) return;
    if (_reduced) {
      _controller.value = widget.selected ? 1 : 0;
    } else if (widget.selected) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  void dispose() {
    _scale.dispose();
    _fade.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: widget.size + 2,
        child: AnimatedBuilder(
          animation: _controller,
          child: Center(
            child: QiaoyueIcon(
              widget.icon,
              size: widget.size,
              color: widget.color,
            ),
          ),
          builder: (context, child) {
            if (_controller.value <= 0.001) return const SizedBox.shrink();
            final scale = 0.3 + 0.7 * _scale.value;
            return Opacity(
              opacity: _fade.value,
              child: Transform.scale(scale: scale, child: child),
            );
          },
        ),
      ),
    );
  }
}
