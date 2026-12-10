import 'package:flutter/material.dart';

import '../theme/app_motion.dart';
import '../theme/app_radius.dart';
import '../theme/qiaoyue_colors.dart';
import 'qiaoyue_motion.dart';
import 'icons/icons.dart';

/// 巧月选择片：高 36dp、圆角 10；选中呈 `track` 底 + `1dp ink` 描边 + 回弹勾选图标。
class AppChoiceChip extends StatelessWidget {
  const AppChoiceChip({
    required this.label,
    required this.selected,
    required this.onSelected,
    super.key,
    this.icon,
    this.tooltip,
  });

  final String label;
  final bool selected;
  final ValueChanged<bool>? onSelected;
  final QiaoyueIconData? icon;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final reduced = AppMotion.reduce(context);
    final disabled = onSelected == null;
    final fg = disabled ? qy.disFg : (selected ? qy.ink : qy.ink3);
    final bg = disabled ? qy.disBg : (selected ? qy.track : Colors.transparent);
    final border = disabled ? qy.line : (selected ? qy.ink : qy.outline);
    final colorDuration = reduced ? Duration.zero : AppMotion.colorTransition;

    final chip = Semantics(
      selected: selected,
      button: true,
      enabled: !disabled,
      child: AnimatedContainer(
        duration: colorDuration,
        curve: Curves.easeOut,
        decoration: BoxDecoration(
          color: bg,
          borderRadius: AppRadius.innerAll,
          border: Border.all(color: border),
        ),
        clipBehavior: Clip.antiAlias,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: disabled ? null : () => onSelected!(!selected),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 36, minWidth: 44),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 7,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (selected) ...[
                      QiaoyueBounceCheck(selected: true, size: 15, color: fg),
                      const SizedBox(width: 4),
                    ] else if (icon != null) ...[
                      ExcludeSemantics(
                        child: QiaoyueIcon(icon, size: 15, color: fg),
                      ),
                      const SizedBox(width: 6),
                    ],
                    Flexible(
                      child: AnimatedDefaultTextStyle(
                        duration: colorDuration,
                        curve: Curves.easeOut,
                        style: TextStyle(
                          fontSize: 13,
                          height: 18 / 13,
                          fontWeight: selected
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: fg,
                        ),
                        child: Text(label),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return tooltip == null ? chip : Tooltip(message: tooltip!, child: chip);
  }
}
