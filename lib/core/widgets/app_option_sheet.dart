import 'package:flutter/material.dart';

import '../theme/app_motion.dart';
import '../theme/qiaoyue_colors.dart';

Future<T?> showAppOptionSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  Color? backgroundColor,
  bool? showDragHandle,
}) {
  final navigator = Navigator.of(context);
  final labels = MaterialLocalizations.of(context);
  return navigator.push(
    AppOptionSheetRoute<T>(
      builder: builder,
      capturedThemes: InheritedTheme.capture(
        from: context,
        to: navigator.context,
      ),
      barrierLabel: labels.scrimLabel,
      barrierOnTapHint: labels.scrimOnTapHint(labels.bottomSheetLabel),
      modalBarrierColor: Theme.of(context).bottomSheetTheme.modalBarrierColor,
      backgroundColor: backgroundColor,
      showDragHandle: showDragHandle,
      sheetAnimationStyle: AppMotion.sheetStyle(context),
    ),
  );
}

/// 巧月底部面板路由：380ms 标准弹簧上滑入场、280ms 临界阻尼退场（不回弹）、200ms 遮罩淡入。
class AppOptionSheetRoute<T> extends ModalBottomSheetRoute<T> {
  AppOptionSheetRoute({
    required WidgetBuilder builder,
    super.capturedThemes,
    required super.barrierLabel,
    super.barrierOnTapHint,
    super.modalBarrierColor,
    super.backgroundColor,
    super.showDragHandle,
    required super.sheetAnimationStyle,
  }) : super(
         isScrollControlled: true,
         useSafeArea: true,
         clipBehavior: Clip.none,
         builder: (context) {
           final content = RepaintBoundary(child: builder(context));
           // 非透明底的紧凑底板（如消息操作、导出）也补齐底部 48dp 延伸裙边，
           // 防止标准弹簧向上超调时在屏幕底部露出缝隙。
           if (backgroundColor == Colors.transparent) return content;
           return Stack(
             clipBehavior: Clip.none,
             children: [
               Positioned(
                 left: 0,
                 right: 0,
                 bottom: -48,
                 height: 48,
                 child: ColoredBox(
                   color: backgroundColor ?? context.qy.surface,
                 ),
               ),
               content,
             ],
           );
         },
       );

  @override
  Curve get barrierCurve => const Interval(0, 200 / 380, curve: Curves.easeOut);
}
