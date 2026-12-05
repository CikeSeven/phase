import 'package:flutter/material.dart';

import '../theme/app_spacing.dart';
import '../theme/qiaoyue_colors.dart';

/// 固定操作栏，自行处理底部系统安全区；键盘位移由 AppScaffold 处理。
class AppBottomBar extends StatelessWidget {
  const AppBottomBar({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: qy.surface,
        border: Border(top: BorderSide(color: qy.line)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.l),
          child: child,
        ),
      ),
    );
  }
}
