import 'package:flutter/material.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/icons/icons.dart';

/// 在列表离开底部且停稳片刻后浮现、重新滚动时立即收起：420ms 回弹弹簧进入、240ms 临界阻尼退出。
class ChatReturnToBottomButton extends StatefulWidget {
  const ChatReturnToBottomButton({
    required this.visible,
    required this.onPressed,
    super.key,
  });

  final bool visible;
  final VoidCallback onPressed;

  @override
  State<ChatReturnToBottomButton> createState() =>
      _ChatReturnToBottomButtonState();
}

class _ChatReturnToBottomButtonState extends State<ChatReturnToBottomButton>
    with SingleTickerProviderStateMixin {
  late final _reveal = AnimationController(
    vsync: this,
    duration: AppMotion.cardBounce,
    reverseDuration: AppMotion.menuClose,
    value: widget.visible ? 1 : 0,
  );
  late final _transform = CurvedAnimation(
    parent: _reveal,
    curve: AppMotion.bounceCurve,
    reverseCurve: AppMotion.criticalFastReverseCurve,
  );
  late final _opacity = CurvedAnimation(
    parent: _reveal,
    curve: const Interval(0, 120 / 420, curve: Curves.easeOut),
    reverseCurve: const Interval(0.4, 1.0, curve: Curves.easeIn),
  );
  bool _reduced = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = AppMotion.reduce(context);
    if (_reduced) _reveal.value = widget.visible ? 1 : 0;
  }

  @override
  void didUpdateWidget(covariant ChatReturnToBottomButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible == oldWidget.visible) return;
    if (_reduced) {
      _reveal.value = widget.visible ? 1 : 0;
    } else if (widget.visible) {
      _reveal.forward();
    } else {
      _reveal.reverse();
    }
  }

  @override
  void dispose() {
    _transform.dispose();
    _opacity.dispose();
    _reveal.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return AnimatedBuilder(
      animation: _reveal,
      builder: (context, child) {
        if (_reveal.isDismissed) return const SizedBox.shrink();
        final t = _transform.value;
        final scale = 0.92 + 0.08 * t;
        return IgnorePointer(
          ignoring: !widget.visible,
          child: ExcludeFocus(
            excluding: !widget.visible,
            child: ExcludeSemantics(
              excluding: !widget.visible,
              child: FadeTransition(
                opacity: _opacity,
                child: Transform(
                  alignment: Alignment.bottomCenter,
                  transform: Matrix4.translationValues(
                    0,
                    AppSpacing.m * (1 - t),
                    0,
                  )..scaleByDouble(scale, scale, 1, 1),
                  child: child,
                ),
              ),
            ),
          ),
        );
      },
      child: Container(
        decoration: BoxDecoration(
          borderRadius: AppRadius.controlAll,
          boxShadow: [
            BoxShadow(
              color: qy.shadow,
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Material(
          color: qy.surface,
          shape: RoundedRectangleBorder(
            borderRadius: AppRadius.controlAll,
            side: BorderSide(color: qy.line),
          ),
          clipBehavior: Clip.antiAlias,
          child: IconButton(
            key: const ValueKey('chat-scroll-to-bottom'),
            tooltip: '回到底部',
            onPressed: widget.onPressed,
            style: IconButton.styleFrom(
              fixedSize: const Size(44, 44),
              foregroundColor: qy.ink,
              padding: EdgeInsets.zero,
            ),
            icon: const QiaoyueIcon(QiaoyueIcons.toBottom, size: 20),
          ),
        ),
      ),
    );
  }
}
