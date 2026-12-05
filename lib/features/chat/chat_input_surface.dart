import 'package:flutter/material.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';

/// 巧月底部输入栏表面：`surface` 实色底 + `1dp line`（聚焦 `1.5dp ink`）描边 + 圆角 `16`。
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
    return Material(
      color: qy.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: AppRadius.panelAll,
        side: BorderSide(
          color: focused ? qy.ink : qy.line,
          width: focused ? 1.5 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(AppSpacing.m, 2, AppSpacing.m, 6),
        child: child,
      ),
    );
  }
}
