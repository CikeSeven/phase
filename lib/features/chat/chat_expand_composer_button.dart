/// 聊天输入栏全屏展开入口按钮与状态联动控制器。
///
/// 输入：由 [ChatInputBar] 同步的最大展示行数到达状态与全屏展开态。
/// 输出：与右侧「回到底部」按钮完全对称的 `44×44` 巧月浮动按钮（420ms 回弹弹簧进入、
/// 240ms 临界阻尼起手即收退场），并在点击时委托输入栏展开全屏编辑器。
/// 副作用：持有与销毁 [ValueNotifier] 及单个 [AnimationController]。
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/icons/icons.dart';

/// 连接 [ChatInputBar] 与外部左上角展开按钮的轻量状态控制器。
class ChatComposerExpandController {
  final ValueNotifier<bool> _canExpand = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _expanded = ValueNotifier<bool>(false);

  bool _maxLinesReached = false;
  VoidCallback? _onExpand;

  /// 是否应展示左上角展开按钮（内容达到最大展示行数且当前未处于全屏展开态）。
  ValueListenable<bool> get canExpandListenable => _canExpand;

  /// 当前是否正处于全屏展开或展开/退场过渡期间。
  ValueListenable<bool> get isExpandedListenable => _expanded;

  bool get canExpand => _canExpand.value;
  bool get isExpanded => _expanded.value;

  void attach(VoidCallback onExpand) {
    _onExpand = onExpand;
  }

  void detach(VoidCallback onExpand) {
    if (identical(_onExpand, onExpand)) {
      _onExpand = null;
    }
  }

  void setMaxLinesReached(bool reached) {
    if (_maxLinesReached == reached) return;
    _maxLinesReached = reached;
    _syncCanExpand();
  }

  void setExpanded(bool expanded) {
    if (_expanded.value == expanded) return;
    _expanded.value = expanded;
    _syncCanExpand();
  }

  void requestExpand() {
    if (!_canExpand.value) return;
    _onExpand?.call();
  }

  void _syncCanExpand() {
    final next = _maxLinesReached && !_expanded.value;
    if (_canExpand.value != next) {
      _canExpand.value = next;
    }
  }

  void dispose() {
    _onExpand = null;
    _canExpand.dispose();
    _expanded.dispose();
  }
}

/// 位于编辑框左上角外部、与右侧「回到底部」对称的展开按钮：
/// 420ms 回弹弹簧进入、240ms 临界阻尼起手即收退场。
class ChatExpandComposerButton extends StatefulWidget {
  const ChatExpandComposerButton({
    required this.visible,
    required this.onPressed,
    super.key,
  });

  final bool visible;
  final VoidCallback onPressed;

  @override
  State<ChatExpandComposerButton> createState() =>
      _ChatExpandComposerButtonState();
}

class _ChatExpandComposerButtonState extends State<ChatExpandComposerButton>
    with SingleTickerProviderStateMixin {
  late final _reveal = AnimationController(
    vsync: this,
    duration: AppMotion.cardBounce,
    reverseDuration: AppMotion.menuClose,
    value: widget.visible ? 1 : 0,
  );
  // 退场使用翻转令牌（docs/rules/motion.md）：起手即收、中途反向不跳变。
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
  void didUpdateWidget(covariant ChatExpandComposerButton oldWidget) {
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
            key: const ValueKey('chat-expand-composer'),
            tooltip: '展开输入框',
            onPressed: widget.onPressed,
            style: IconButton.styleFrom(
              fixedSize: const Size(44, 44),
              foregroundColor: qy.ink,
              padding: EdgeInsets.zero,
            ),
            icon: const QiaoyueIcon(QiaoyueIcons.fullscreen, size: 20),
          ),
        ),
      ),
    );
  }
}
