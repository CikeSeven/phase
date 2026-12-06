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
    return AnimatedContainer(
      duration: reduced ? Duration.zero : AppMotion.colorTransition,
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
        child: Padding(
          padding: const EdgeInsets.fromLTRB(AppSpacing.m, 2, AppSpacing.m, 6),
          child: child,
        ),
      ),
    );
  }
}
