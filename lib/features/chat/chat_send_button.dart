import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';

/// 巧月发送 / 停止按钮：44×44 圆角 12；可发与运行态皆为墨底 `inkBtn`/`onInkBtn`，禁用态为 `disBg`/`disFg`。
class ChatSendButton extends StatelessWidget {
  const ChatSendButton({
    required this.isGenerating,
    required this.onPressed,
    super.key,
  });

  final bool isGenerating;
  final VoidCallback? onPressed;

  static const _surfaceSize = 44.0;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final reduced = AppMotion.reduce(context);
    final enabled = onPressed != null;

    final bg = enabled ? qy.inkBtn : qy.disBg;
    final fg = enabled ? qy.onInkBtn : qy.disFg;

    final icon = isGenerating
        ? Container(
            key: const ValueKey(true),
            width: 12,
            height: 12,
            decoration: BoxDecoration(
              color: fg,
              borderRadius: BorderRadius.circular(3),
            ),
          )
        : Icon(
            LucideIcons.arrowUp,
            key: const ValueKey(false),
            size: 20,
            color: fg,
          );

    return Tooltip(
      message: isGenerating ? '停止生成' : '发送',
      child: Semantics(
        button: true,
        enabled: enabled,
        label: isGenerating ? '停止生成' : '发送',
        child: Material(
          color: bg,
          borderRadius: AppRadius.controlAll,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: SizedBox.square(
              dimension: _surfaceSize,
              child: Center(
                child: ExcludeSemantics(
                  child: reduced
                      ? icon
                      : AnimatedSwitcher(
                          duration: AppMotion.effects,
                          transitionBuilder: (child, anim) => FadeTransition(
                            opacity: anim,
                            child: RotationTransition(
                              turns: Tween<double>(
                                begin: 0.88,
                                end: 1.0,
                              ).animate(anim),
                              child: child,
                            ),
                          ),
                          child: icon,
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
