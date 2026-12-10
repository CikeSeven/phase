import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../data/models/generating_send_mode.dart';
import '../../core/widgets/icons/icons.dart';

/// 巧月发送 / 停止单按钮：44×44 圆角 12；可发与运行态为墨底 `inkBtn`/`onInkBtn`，禁用态为 `disBg`/`disFg`。
///
/// 始终保持单个按钮：
/// - 空闲态：显示发送箭头，点击直接发送；
/// - 生成中且输入为空：旋缩切换为停止方块，点击停止生成；
/// - 生成中且输入非空：旋缩切回当前单击模式图标（排队 / 引导），单击与长按分别触发对应发送模式；
/// - 等待后台任务续答态：沿用排队/引导模式图标（输入为空时保持禁用态，不显示停止方块）。
class ChatSendButton extends StatefulWidget {
  const ChatSendButton({
    required this.isGenerating,
    required this.onPressed,
    this.awaitingBackgroundTasks = false,
    this.hasContent = false,
    this.generatingTapAction,
    this.onLongPress,
    super.key,
  });

  final bool isGenerating;
  final bool awaitingBackgroundTasks;
  final bool hasContent;
  final GeneratingSendAction? generatingTapAction;
  final VoidCallback? onPressed;
  final VoidCallback? onLongPress;

  bool get showStop => isGenerating && !hasContent;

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
    value: widget.showStop ? 1 : 0,
  );
  // 旋缩双向沿用回弹弹簧；CurvedAnimation 锁定本轮方向，中途反向不跳变。
  late final CurvedAnimation _spring = CurvedAnimation(
    parent: _swap,
    curve: AppMotion.bounceCurve,
    reverseCurve: AppMotion.bounceReverseCurve,
  );
  bool _reduced = false;

  /// 单击发送的次数：驱动发送图标的触发动效（箭头上抛 / 引导折线 / 入队滑入）。
  int _sendPulse = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = AppMotion.reduce(context);
    if (_reduced) _swap.value = widget.showStop ? 1 : 0;
  }

  @override
  void didUpdateWidget(covariant ChatSendButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.showStop == oldWidget.showStop) return;
    if (_reduced) {
      _swap.value = widget.showStop ? 1 : 0;
    } else if (widget.showStop) {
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

  bool get _inQueueMode =>
      widget.isGenerating || widget.awaitingBackgroundTasks;

  QiaoyueIconData get _sendIcon {
    if (!_inQueueMode) return QiaoyueIcons.send;
    return switch (widget.generatingTapAction ?? GeneratingSendAction.queue) {
      GeneratingSendAction.queue => QiaoyueIcons.queueSend,
      GeneratingSendAction.steer => QiaoyueIcons.steerSend,
    };
  }

  String get _semanticLabel {
    if (widget.showStop) return '停止生成';
    if (widget.isGenerating) {
      return switch (widget.generatingTapAction ?? GeneratingSendAction.queue) {
        GeneratingSendAction.queue => '加入队列（长按引导发送）',
        GeneratingSendAction.steer => '引导发送（长按加入队列）',
      };
    }
    if (widget.awaitingBackgroundTasks) {
      return switch (widget.generatingTapAction ?? GeneratingSendAction.queue) {
        GeneratingSendAction.queue => '加入队列（长按立即发送）',
        GeneratingSendAction.steer => '立即发送（长按加入队列）',
      };
    }
    return '发送';
  }

  void _handleTap() {
    // 停止方块不播发送动效；其余单击都按当前模式图标播一次。
    if (!widget.showStop) setState(() => _sendPulse++);
    widget.onPressed?.call();
  }

  static QiaoyueMotion _motionFor(QiaoyueIconData icon) =>
      identical(icon, QiaoyueIcons.queueSend)
      ? QiaoyueMotions.queueSend
      : identical(icon, QiaoyueIcons.steerSend)
      ? QiaoyueMotions.steerSend
      : QiaoyueMotions.send;

  void _handleLongPress() {
    final callback = widget.onLongPress;
    if (callback == null) return;
    HapticFeedback.mediumImpact();
    callback();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final enabled = widget.onPressed != null || widget.onLongPress != null;
    final bg = enabled ? qy.inkBtn : qy.disBg;
    final fg = enabled ? qy.onInkBtn : qy.disFg;
    final colorDuration = _reduced ? Duration.zero : AppMotion.colorTransition;
    final label = _semanticLabel;
    final iconData = _sendIcon;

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
              onTap: widget.onPressed == null ? null : _handleTap,
              onLongPress: widget.onLongPress == null ? null : _handleLongPress,
              child: Center(
                child: ExcludeSemantics(
                  child: AnimatedBuilder(
                    animation: _swap,
                    builder: (context, _) {
                      final raw = _swap.value;
                      // 图标透明度 200ms 交叉；旋缩严格对齐 Prototype 420ms bounceCurve。
                      final sendOpacity = Curves.easeOut.transform(
                        (1 - raw * (420 / 200)).clamp(0.0, 1.0),
                      );
                      final stopOpacity = Curves.easeOut.transform(
                        (raw * (420 / 200)).clamp(0.0, 1.0),
                      );
                      final spring = _reduced ? raw : _spring.value;

                      final sendScale = (1.0 - 0.6 * spring).clamp(0.01, 1.5);
                      final sendAngle = -math.pi / 2 * spring;
                      final stopScale = (0.4 + 0.6 * spring).clamp(0.01, 1.5);
                      final stopAngle = math.pi / 2 * (1 - spring);

                      return Stack(
                        alignment: Alignment.center,
                        children: [
                          if (sendOpacity > 0.001)
                            Opacity(
                              opacity: sendOpacity,
                              child: Transform.rotate(
                                angle: sendAngle,
                                child: Transform.scale(
                                  scale: sendScale,
                                  child: KeyedSubtree(
                                    key: const ValueKey(false),
                                    child: AnimatedSwitcher(
                                      duration: _reduced
                                          ? Duration.zero
                                          : AppMotion.effects,
                                      switchInCurve: Curves.easeOut,
                                      // switchOutCurve 被倒放：easeIn 倒放即起手即淡的 easeOut。
                                      switchOutCurve: Curves.easeIn,
                                      child: QiaoyueAnimatedIcon.trigger(
                                        _motionFor(iconData),
                                        key: ValueKey(iconData),
                                        trigger: _sendPulse,
                                        icon: iconData,
                                        size: 20,
                                        color: fg,
                                      ),
                                    ),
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
