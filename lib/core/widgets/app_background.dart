import 'package:flutter/material.dart';

import '../theme/qiaoyue_colors.dart';

/// 巧月风格素绢 / 墨纸纯色画布，不做渐变与光晕装饰。
class AppBackground extends StatelessWidget {
  const AppBackground({required this.child, super.key, this.subtle = false});

  final Widget child;
  final bool subtle;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(color: context.qy.bg, child: child);
  }
}
