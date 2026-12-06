import 'package:flutter/material.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';

/// 巧月底部输入栏表面：`surface` 实色底 + `1dp line`（聚焦 `1.5dp ink`）描边 + 圆角 `16`，
/// 聚焦边框与主题底色以 220ms 缓变过渡。
class ChatInputSurface extends StatelessWidget {
  const ChatInputSurface({
    required this.focused,
    required this.child,
    super.key,
  });

  final bool focused;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final reduced = AppMotion.reduce(context);
    final duration = reduced ? Duration.zero : AppMotion.colorTransition;
    // 聚焦时描边由 1dp 增至 1.5dp，内边距同步收缩 0.5dp 保持外框尺寸稳定不跳动。
    final borderInset = focused ? 0.0 : 0.5;
    return AnimatedContainer(
      duration: duration,
      curve: Curves.easeOut,
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.panelAll,
        border: Border.all(
          color: focused ? qy.ink : qy.line,
          width: focused ? 1.5 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        type: MaterialType.transparency,
        child: AnimatedPadding(
          duration: duration,
          curve: Curves.easeOut,
          padding: EdgeInsets.fromLTRB(
            AppSpacing.m + borderInset,
            2 + borderInset,
            AppSpacing.m + borderInset,
            6 + borderInset,
          ),
          child: child,
        ),
      ),
    );
  }
}
