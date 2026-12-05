import 'package:flutter/material.dart';

import '../../../core/widgets/app_icon_badge.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';

/// 设置分区入口，统一遵循巧月设置行规范。
class SettingsEntry extends StatelessWidget {
  const SettingsEntry({
    required this.icon,
    required this.title,
    super.key,
    this.subtitle,
    this.tone = AppTone.primary,
    this.trailingText,
    this.trailing,
    this.onTap,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final AppTone tone;
  final String? trailingText;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => QiaoyueSettingsRow(
    icon: icon,
    title: title,
    subtitle: subtitle,
    trailingText: trailingText,
    trailing: trailing,
    showChevron: onTap != null,
    onTap: onTap,
  );
}
