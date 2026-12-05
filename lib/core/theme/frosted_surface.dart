import 'package:flutter/material.dart';

import 'app_radius.dart';
import 'qiaoyue_colors.dart';

/// 巧月风格的实色描边表面容器。
///
/// 巧月规范不在常规表面上做毛玻璃模糊；保留 `blur` 参数仅用于兼容既有调用签名。
class FrostedSurface extends StatelessWidget {
  const FrostedSurface({
    required this.child,
    super.key,
    this.borderRadius = AppRadius.largeAll,
    this.color,
    this.borderColor,
    this.blur = 0,
    this.revealAnimation,
    this.padding = EdgeInsets.zero,
  }) : assert(blur >= 0);

  final Widget child;
  final BorderRadius borderRadius;
  final Color? color;
  final Color? borderColor;
  final double blur;
  final Animation<double>? revealAnimation;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final reducedEffects = MediaQuery.maybeDisableAnimationsOf(context) == true;
    final fill = color ?? qy.surface;
    final border = borderColor ?? qy.line;
    final surface = Material(
      color: fill,
      surfaceTintColor: Colors.transparent,
      animationDuration: reducedEffects ? Duration.zero : kThemeChangeDuration,
      shape: RoundedRectangleBorder(
        borderRadius: borderRadius,
        side: border.a == 0 ? BorderSide.none : BorderSide(color: border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(padding: padding, child: child),
    );

    final animation = revealAnimation;
    return animation == null || reducedEffects
        ? surface
        : FadeTransition(
            opacity: animation,
            alwaysIncludeSemantics: true,
            child: RepaintBoundary(child: surface),
          );
  }
}
