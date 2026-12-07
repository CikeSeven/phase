import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';

/// 巧月发送 / 停止按钮：44×44 圆角 12；可发与运行态为墨底 `inkBtn`/`onInkBtn`，禁用态为 `disBg`/`disFg`；
/// 发送箭头与停止方块以 420ms 回弹弹簧同步双向旋缩切换（±90° + 0.4↔1.0）+ 200ms 透明度交叉。
class ChatSendButton extends StatefulWidget {
  const ChatSendButton({
    required this.isGenerating,
    required this.onPressed,
    super.key,
  });

  final bool isGenerating;
  final VoidCallback? onPressed;

  @override
  State<ChatSendButton> createState() => _ChatSendButtonState();
}

class _ChatSendButtonState extends State<ChatSendButton>
    with SingleTickerProviderStateMixin {
  static const _surfaceSize = 44.0;

  late final AnimationController _swap = AnimationController(
    vsync: this,
    duration: AppMotion.toggleBounce,
    reverseDuration: AppMotion.toggleBounce,
    value: widget.isGenerating ? 1 : 0,
  );
  // 旋缩双向沿用回弹弹簧；CurvedAnimation 锁定本轮方向，中途反向不跳变。
  late final CurvedAnimation _spring = CurvedAnimation(
    parent: _swap,
    curve: AppMotion.bounceCurve,
    reverseCurve: AppMotion.bounceReverseCurve,
  );
  bool _reduced = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = AppMotion.reduce(context);
    if (_reduced) _swap.value = widget.isGenerating ? 1 : 0;
  }

  @override
  void didUpdateWidget(covariant ChatSendButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isGenerating == oldWidget.isGenerating) return;
    if (_reduced) {
      _swap.value = widget.isGenerating ? 1 : 0;
    } else if (widget.isGenerating) {
      _swap.forward();
    } else {
      _swap.reverse();
    }
  }

  @override
  void dispose() {
    _spring.dispose();
    _swap.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final enabled = widget.onPressed != null;
    final bg = enabled ? qy.inkBtn : qy.disBg;
    final fg = enabled ? qy.onInkBtn : qy.disFg;
    final colorDuration = _reduced ? Duration.zero : AppMotion.colorTransition;

    final label = widget.isGenerating ? '停止生成' : '发送';

    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      child: Tooltip(
        message: label,
        excludeFromSemantics: true,
        child: AnimatedContainer(
          duration: colorDuration,
          curve: Curves.easeOut,
          width: _surfaceSize,
          height: _surfaceSize,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: AppRadius.controlAll,
          ),
          clipBehavior: Clip.antiAlias,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: widget.onPressed,
              child: Center(
                child: ExcludeSemantics(
                  child: AnimatedBuilder(
                    animation: _swap,
                    builder: (context, _) {
                      final raw = _swap.value;
                      // 图标透明度 200ms 交叉；旋缩严格对齐 Prototype 420ms bounceCurve。
                      final arrowOpacity = Curves.easeOut.transform(
                        (1 - raw * (420 / 200)).clamp(0.0, 1.0),
                      );
                      final stopOpacity = Curves.easeOut.transform(
                        (raw * (420 / 200)).clamp(0.0, 1.0),
                      );
                      final spring = _reduced ? raw : _spring.value;

                      final arrowScale = (1.0 - 0.6 * spring).clamp(0.01, 1.5);
                      final arrowAngle = -math.pi / 2 * spring;
                      final stopScale = (0.4 + 0.6 * spring).clamp(0.01, 1.5);
                      final stopAngle = math.pi / 2 * (1 - spring);

                      return Stack(
                        alignment: Alignment.center,
                        children: [
                          if (arrowOpacity > 0.001)
                            Opacity(
                              opacity: arrowOpacity,
                              child: Transform.rotate(
                                angle: arrowAngle,
                                child: Transform.scale(
                                  scale: arrowScale,
                                  child: Icon(
                                    LucideIcons.arrowUp,
                                    key: const ValueKey(false),
                                    size: 20,
                                    color: fg,
                                  ),
                                ),
                              ),
                            ),
                          if (stopOpacity > 0.001)
                            Opacity(
                              opacity: stopOpacity,
                              child: Transform.rotate(
                                angle: stopAngle,
                                child: Transform.scale(
                                  scale: stopScale,
                                  child: Container(
                                    key: const ValueKey(true),
                                    width: 12,
                                    height: 12,
                                    decoration: BoxDecoration(
                                      color: fg,
                                      borderRadius: BorderRadius.circular(3),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
