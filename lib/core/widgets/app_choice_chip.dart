import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../theme/app_radius.dart';
import '../theme/qiaoyue_colors.dart';

/// 巧月选择片：高 36dp、圆角 10；选中呈 `track` 底 + `1dp ink` 描边 + 勾选图标。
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
  final IconData? icon;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final disabled = onSelected == null;
    final fg = disabled ? qy.disFg : (selected ? qy.ink : qy.ink3);
    final bg = disabled ? qy.disBg : (selected ? qy.track : Colors.transparent);
    final border = disabled ? qy.line : (selected ? qy.ink : qy.outline);

    final chip = Semantics(
      selected: selected,
      button: true,
      enabled: !disabled,
      child: Material(
        color: bg,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.innerAll,
          side: BorderSide(color: border),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: disabled ? null : () => onSelected!(!selected),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 36, minWidth: 44),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (selected || icon != null) ...[
                    ExcludeSemantics(
                      child: Icon(
                        selected ? LucideIcons.check : icon,
                        size: 15,
                        color: fg,
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  Flexible(
                    child: Text(
                      label,
                      style: TextStyle(
                        fontSize: 13,
                        height: 18 / 13,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w400,
                        color: fg,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    return tooltip == null ? chip : Tooltip(message: tooltip!, child: chip);
  }
}
