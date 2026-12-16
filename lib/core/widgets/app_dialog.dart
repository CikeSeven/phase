import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/app_motion.dart';
import '../theme/app_radius.dart';
import '../theme/app_spacing.dart';
import '../theme/frosted_surface.dart';
import '../theme/qiaoyue_colors.dart';
import 'app_card_dialog.dart';
import 'app_dialog_reveal.dart';
import 'app_icon_badge.dart';
import 'app_popup_transition.dart';
import 'app_scrim_motion.dart';
import 'icons/icons.dart';

Future<T?> showAppDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  AppDialogOrigin? origin,
  bool barrierDismissible = true,
}) {
  final navigator = Navigator.of(context, rootNavigator: true);
  final route = _AppDialogRoute<T>(
    origin: origin,
    context: context,
    builder: builder,
    barrierDismissible: barrierDismissible,
    themes: InheritedTheme.capture(from: context, to: navigator.context),
    barrierColor: context.qy.scrim,
    traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
    reduced: AppMotion.reduce(context),
  );
  final result = navigator.push(route);
  if (origin == null || route.reduced) return result;
  // pop 返回时收起动画才刚开始，等浮层真正移除后再交还入口。
  origin.onTransition(route.revealProgress);
  return route.completed;
}

class _AppDialogRoute<T> extends DialogRoute<T> with AppScrimMotion<T> {
  _AppDialogRoute({
    required this.origin,
    required super.context,
    required super.builder,
    required super.barrierDismissible,
    required super.themes,
    required super.traversalEdgeBehavior,
    required super.barrierColor,
    required this.reduced,
  });
  final bool reduced;
  final AppDialogOrigin? origin;
  CurvedAnimation? _reveal;

  // 入口与浮层共享同一条曲线，提前收回时也沿着相同位置交接。
  Animation<double> get revealProgress => _reveal ??= CurvedAnimation(
    parent: animation!,
    curve: AppMotion.cardRevealCurve,
    reverseCurve: AppMotion.cardRevealReverseCurve,
  );

  @override
  Duration get transitionDuration =>
      reduced ? Duration.zero : AppMotion.cardBounce;

  @override
  Duration get reverseTransitionDuration =>
      reduced ? Duration.zero : AppMotion.menuClose;

  @override
  void dispose() {
    _reveal?.dispose();
    super.dispose();
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => child;
}

class _DialogSurfaceTransition extends StatelessWidget {
  const _DialogSurfaceTransition({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final route = ModalRoute.of(context);
    final qy = context.qy;
    if (route is _AppDialogRoute && !route.reduced && route.origin != null) {
      return AppDialogReveal(
        origin: route.origin!,
        progress: route.revealProgress,
        child: Material(type: MaterialType.transparency, child: child),
      );
    }
    if (route is AppCardDialogRoute) {
      return AppCardDialogHero(
        tag: route.tag,
        color: qy.surface,
        radius: AppRadius.sheet,
        surfaceBuilder: (content) => Material(
          color: qy.surface,
          shape: RoundedRectangleBorder(
            borderRadius: AppRadius.sheetAll,
            side: BorderSide(color: qy.line),
          ),
          clipBehavior: Clip.antiAlias,
          child: content,
        ),
        child: child,
      );
    }
    final surface = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: AppRadius.sheetAll,
        boxShadow: [
          BoxShadow(
            color: qy.shadow,
            blurRadius: 28,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: FrostedSurface(
        borderRadius: AppRadius.sheetAll,
        color: qy.surface,
        borderColor: qy.line,
        blur: 0,
        child: child,
      ),
    );
    return route is _AppDialogRoute
        ? AppPopupTransition(progress: route.animation!, child: surface)
        : surface;
  }
}

/// 巧月限宽对话框：圆角 20、`surface` 底色 + `line` 描边、Serif 19/28 标题。
class AppDialog extends StatelessWidget {
  const AppDialog({
    required this.title,
    required this.content,
    super.key,
    this.description,
    this.titleStyle,
    this.icon,
    this.tone = AppTone.primary,
    this.actions = const [],
    this.scrollableContent = false,
  });

  final String title;
  final String? description;
  final TextStyle? titleStyle;
  final QiaoyueIconData? icon;
  final AppTone tone;
  final Widget content;
  final List<Widget> actions;
  final bool scrollableContent;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final media = MediaQuery.maybeOf(context);
    final scale = math.max(1.0, (media?.textScaler.scale(14) ?? 14) / 14);
    final header = Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xl,
        AppSpacing.xl,
        AppSpacing.xl,
        AppSpacing.m,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (icon != null) ...[
                AppIconBadge(
                  icon: icon!,
                  tone: tone,
                  size: 36,
                  iconSize: 18,
                  // 删除确认弹出时掀一次盖，提示这是删除操作。
                  motion: identical(icon, QiaoyueIcons.delete)
                      ? QiaoyueMotions.delete
                      : null,
                ),
                const SizedBox(width: AppSpacing.m),
              ],
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    title,
                    style:
                        titleStyle ??
                        QiaoyueTypography.serif(
                          fontSize: 19,
                          height: 28,
                          fontWeight: FontWeight.w600,
                          color: qy.ink,
                        ),
                  ),
                ),
              ),
            ],
          ),
          if (description != null) ...[
            const SizedBox(height: AppSpacing.s),
            Text(
              description!,
              style: TextStyle(fontSize: 14, height: 22 / 14, color: qy.ink2),
            ),
          ],
        ],
      ),
    );
    final footer = Padding(
      padding: EdgeInsets.fromLTRB(
        AppSpacing.xl,
        actions.isEmpty ? 0 : AppSpacing.l,
        AppSpacing.xl,
        AppSpacing.xl,
      ),
      child: actions.isEmpty
          ? const SizedBox.shrink()
          : OverflowBar(
              alignment: MainAxisAlignment.end,
              overflowAlignment: OverflowBarAlignment.end,
              spacing: AppSpacing.s,
              overflowSpacing: AppSpacing.s,
              children: actions,
            ),
    );
    final insetContent = Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xl),
      child: content,
    );

    final fromCard = ModalRoute.of(context) is AppCardDialogRoute;
    return Dialog(
      // 外层只定位。继承 DialogTheme 的描边会在卡片展开前画出终点轮廓。
      shape: const RoundedRectangleBorder(borderRadius: AppRadius.sheetAll),
      clipBehavior: Clip.none,
      constraints: const BoxConstraints(maxWidth: 440),
      insetPadding: fromCard
          ? const EdgeInsets.symmetric(
              horizontal: AppSpacing.m,
              vertical: AppSpacing.xl,
            )
          : const EdgeInsets.all(AppSpacing.xl),
      insetAnimationDuration: media?.disableAnimations == true
          ? Duration.zero
          : const Duration(milliseconds: 200),
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      child: _DialogSurfaceTransition(
        child: LayoutBuilder(
          builder: (context, constraints) {
            if (constraints.maxHeight < 360 * scale) {
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Flexible(
                    child: SingleChildScrollView(
                      primary: false,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          header,
                          if (!scrollableContent) insetContent,
                        ],
                      ),
                    ),
                  ),
                  if (scrollableContent) Flexible(child: insetContent),
                  footer,
                ],
              );
            }
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: constraints.maxHeight * 0.35,
                  ),
                  child: SingleChildScrollView(primary: false, child: header),
                ),
                Flexible(
                  child: scrollableContent
                      ? insetContent
                      : SingleChildScrollView(
                          primary: false,
                          child: insetContent,
                        ),
                ),
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: constraints.maxHeight * 0.35,
                  ),
                  child: SingleChildScrollView(primary: false, child: footer),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
