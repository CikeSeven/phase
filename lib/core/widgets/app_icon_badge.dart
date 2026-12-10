import 'package:flutter/material.dart';

import '../theme/app_radius.dart';
import '../theme/brand_colors.dart';
import '../theme/qiaoyue_colors.dart';
import 'icons/icons.dart';

/// 语义色调：常规（轨道/墨）、就绪（苔）、强调（茜）、提示/危险（赭）。
enum AppTone { primary, teal, lavender, gold, error }

/// 巧月 36×36 圆角 10 图标底块；常规用 `track`/`ink`，危险用 `errBg`/`err`。
class AppIconBadge extends StatelessWidget {
  const AppIconBadge({
    required this.icon,
    super.key,
    this.tone = AppTone.primary,
    this.size = 36,
    this.iconSize = 18,
    this.motion,
  }) : assert(size > 0),
       assert(iconSize > 0);

  final QiaoyueIconData icon;

  /// 徽标出现时播放一次的动效（如删除确认的掀盖）；为空时画静态图标。
  final QiaoyueMotion? motion;
  final AppTone tone;
  final double size;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final colors = _colorsFor(context, tone);
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: colors.container,
          borderRadius: AppRadius.innerAll,
        ),
        alignment: Alignment.center,
        child: motion == null
            ? QiaoyueIcon(icon, size: iconSize, color: colors.onContainer)
            : QiaoyueAnimatedIcon.trigger(
                motion!,
                trigger: icon,
                icon: icon,
                playOnMount: true,
                size: iconSize,
                color: colors.onContainer,
              ),
      ),
    );
  }
}

/// 巧月短标签（圆角 8），不以颜色单独表达状态。
class AppBadge extends StatelessWidget {
  const AppBadge({required this.label, super.key, this.tone = AppTone.primary});

  final String label;
  final AppTone tone;

  @override
  Widget build(BuildContext context) {
    final colors = _colorsFor(context, tone);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.container,
        borderRadius: AppRadius.tagAll,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        child: Text(
          label,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12,
            height: 16 / 12,
            fontWeight: FontWeight.w600,
            color: colors.onContainer,
          ),
        ),
      ),
    );
  }
}

({Color container, Color onContainer}) _colorsFor(
  BuildContext context,
  AppTone tone,
) {
  final qy = context.qy;
  return switch (tone) {
    AppTone.primary => (container: qy.track, onContainer: qy.ink),
    AppTone.teal => (container: qy.readyBg, onContainer: qy.ready),
    AppTone.lavender => (
      container: qy.halo,
      onContainer: context.brandColors.onLavenderContainer,
    ),
    AppTone.gold => (container: qy.errBg, onContainer: qy.err),
    AppTone.error => (container: qy.errBg, onContainer: qy.err),
  };
}
