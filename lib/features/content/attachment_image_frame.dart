import 'package:flutter/material.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/qiaoyue_colors.dart';

Widget attachmentImageFrame(
  BuildContext context,
  Widget image,
  int? frame,
  bool synchronous,
) {
  if (synchronous || AppMotion.reduce(context)) return image;
  final placeholderColor = context.qy.track;
  return TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: frame == null ? 0 : 1),
    duration: AppMotion.effects,
    curve: Curves.easeOutCubic,
    child: image,
    builder: (_, t, child) => t == 1
        ? child!
        : Stack(
            fit: StackFit.passthrough,
            children: [
              Positioned.fill(child: ColoredBox(color: placeholderColor)),
              Opacity(opacity: t, child: child),
            ],
          ),
  );
}
