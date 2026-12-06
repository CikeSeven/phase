import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../theme/app_radius.dart';
import '../theme/app_spacing.dart';
import '../theme/qiaoyue_colors.dart';
import 'app_card_dialog.dart';
import 'app_interactive_surface.dart';

/// 巧月列表行：选中态使用 `sel` 底色与茜色勾选；未选态透明或指定底色。
class AppListTile extends StatelessWidget {
  const AppListTile({
    required this.title,
    required this.onTap,
    super.key,
    this.subtitle,
    this.leading,
    this.trailing,
    this.selected,
    this.color,
    this.dialogTag,
  });

  final Widget title;
  final Widget? subtitle;
  final Widget? leading;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool? selected;
  final Color? color;
  final Object? dialogTag;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final fill = color ?? (selected == true ? qy.sel : qy.surface);
    final content = Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.l,
        vertical: AppSpacing.m,
      ),
      child: Row(
        children: [
          if (selected != null) ...[
            ExcludeSemantics(
              child: Icon(
                selected! ? LucideIcons.circleCheck : LucideIcons.circle,
                size: 18,
                color: selected! ? qy.accent : qy.outline,
              ),
            ),
            const SizedBox(width: AppSpacing.m),
          ],
          if (leading != null) ...[
            ExcludeSemantics(child: leading!),
            const SizedBox(width: AppSpacing.m),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                DefaultTextStyle.merge(
                  style: TextStyle(
                    fontSize: 15,
                    height: 22 / 15,
                    fontWeight: selected == true
                        ? FontWeight.w600
                        : FontWeight.w500,
                    color: qy.ink,
                  ),
                  child: title,
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 2),
                  DefaultTextStyle.merge(
                    style: TextStyle(
                      fontSize: 13,
                      height: 18 / 13,
                      color: qy.ink2,
                    ),
                    child: subtitle!,
                  ),
                ],
              ],
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: AppSpacing.m),
            ExcludeSemantics(child: trailing!),
          ],
        ],
      ),
    );
    Widget surface(Widget child) => DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: AppRadius.cardAll,
        border: Border.all(color: qy.line),
      ),
      child: AppInteractiveSurface(
        selected: selected,
        onTap: onTap,
        color: fill,
        radius: AppRadius.card,
        child: child,
      ),
    );
    final tag = dialogTag;
    return tag == null
        ? surface(content)
        : AppCardDialogHero(
            tag: tag,
            color: fill,
            radius: AppRadius.card,
            surfaceBuilder: surface,
            child: content,
          );
  }
}
