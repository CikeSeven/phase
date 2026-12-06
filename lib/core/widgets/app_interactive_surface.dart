import 'package:flutter/material.dart';

import '../theme/app_control_style.dart';
import '../theme/app_motion.dart';
import '../theme/app_radius.dart';
import '../theme/qiaoyue_colors.dart';

/// 巧月交互面：固定克制圆角，按压仅颜色变化，不做缩放与胶囊形变。
class AppInteractiveSurface extends StatelessWidget {
  const AppInteractiveSurface({
    this.selected,
    required this.onTap,
    required this.child,
    super.key,
    this.color,
    this.borderColor,
    this.radius = AppRadius.medium,
    this.animateShape = false,
    this.onLongPress,
    this.focusNode,
  });

  final bool? selected;
  final double radius;
  final bool animateShape;
  final VoidCallback? onLongPress;
  final VoidCallback? onTap;
  final Widget child;
  final Color? color;
  final Color? borderColor;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final reduced = AppMotion.reduce(context);
    final fill = color ?? (selected == true ? qy.sel : Colors.transparent);
    final borderRadius = BorderRadius.circular(radius);

    return TweenAnimationBuilder<Color?>(
      tween: ColorTween(end: fill),
      duration: reduced ? Duration.zero : AppMotion.effects,
      curve: Curves.easeOutCubic,
      builder: (context, resolvedColor, child) => Material(
        color: reduced ? fill : resolvedColor,
        shape: borderColor == null
            ? RoundedRectangleBorder(borderRadius: borderRadius)
            : RoundedRectangleBorder(
                borderRadius: borderRadius,
                side: BorderSide(color: borderColor!),
              ),
        clipBehavior: Clip.antiAlias,
        animationDuration: Duration.zero,
        child: child,
      ),
      child: Semantics(
        selected: selected,
        button: true,
        enabled: onTap != null,
        child: InkWell(
          focusNode: focusNode,
          onTap: onTap,
          onLongPress: onTap == null ? null : onLongPress,
          splashFactory: InkRipple.splashFactory,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minWidth: AppControlStyle.touchTarget,
              minHeight: AppControlStyle.compactHeight,
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}
