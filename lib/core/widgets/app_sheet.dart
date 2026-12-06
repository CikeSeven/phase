import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../theme/app_radius.dart';
import '../theme/app_spacing.dart';
import '../theme/frosted_surface.dart';
import '../theme/qiaoyue_colors.dart';

/// 巧月底部面板：顶部圆角 20、居中 32×4 拖动杆、Serif 18/26 标题、`surface` 底色。
class AppSheet extends StatelessWidget {
  const AppSheet({
    required this.title,
    required this.child,
    super.key,
    this.titleWidget,
    this.subtitle,
    this.titleTrailing,
    this.footer,
    this.showClose = true,
    this.scrollableChild = true,
    this.footerMaxHeightFactor = 0.32,
  }) : assert(footerMaxHeightFactor > 0 && footerMaxHeightFactor <= 0.5);

  final String title;
  final Widget? titleWidget;
  final String? subtitle;
  final Widget? titleTrailing;
  final Widget child;
  final Widget? footer;
  final bool showClose;
  final bool scrollableChild;
  final double footerMaxHeightFactor;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final scale = math.max(
      1.0,
      MediaQuery.textScalerOf(context).scale(14) / 14,
    );
    final titleText = Semantics(
      header: true,
      child:
          titleWidget ??
          Text(
            title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: QiaoyueTypography.serif(
              fontSize: 18,
              height: 26,
              fontWeight: FontWeight.w600,
              color: qy.ink,
            ),
          ),
    );
    final trailing = titleTrailing;
    final titleRow = trailing == null
        ? titleText
        : LayoutBuilder(
            builder: (context, constraints) => Row(
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: constraints.maxWidth * 0.56,
                  ),
                  child: titleText,
                ),
                const SizedBox(width: AppSpacing.m),
                Expanded(
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: trailing,
                  ),
                ),
              ],
            ),
          );
    final header = Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.page,
        AppSpacing.m,
        AppSpacing.m,
        AppSpacing.m,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Center(
            child: Container(
              width: AppSpacing.xxl,
              height: AppSpacing.xs,
              decoration: BoxDecoration(
                color: qy.outline,
                borderRadius: AppRadius.fullAll,
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.m),
          Row(
            children: [
              Expanded(child: titleRow),
              if (showClose) ...[
                const SizedBox(width: AppSpacing.s),
                IconButton(
                  tooltip: '关闭',
                  onPressed: () => Navigator.of(context).maybePop(),
                  constraints: const BoxConstraints(
                    minWidth: 44,
                    minHeight: 44,
                  ),
                  icon: Icon(LucideIcons.x, size: 20, color: qy.ink2),
                ),
              ],
            ],
          ),
          if (subtitle != null) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              subtitle!,
              style: TextStyle(fontSize: 13, height: 20 / 13, color: qy.ink2),
            ),
          ],
        ],
      ),
    );
    final footerWidget = footer == null
        ? const SizedBox.shrink()
        : DecoratedBox(
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: qy.line)),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.page,
                AppSpacing.m,
                AppSpacing.page,
                AppSpacing.l,
              ),
              child: footer!,
            ),
          );

    return Padding(
      padding: EdgeInsets.only(bottom: keyboard),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final availableHeight = constraints.hasBoundedHeight
              ? constraints.maxHeight
              : math.max(0.0, MediaQuery.sizeOf(context).height - keyboard);
          return Align(
            alignment: Alignment.bottomCenter,
            heightFactor: 1,
            child: SizedBox(
              height: availableHeight * 0.85,
              width: math.min(constraints.maxWidth, 720),
              child: FrostedSurface(
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(AppRadius.sheet),
                ),
                color: qy.surface,
                borderColor: qy.line,
                blur: 0,
                child: SafeArea(
                  top: false,
                  child: LayoutBuilder(
                    builder: (context, panelConstraints) {
                      if (panelConstraints.maxHeight < 360 * scale) {
                        return SingleChildScrollView(
                          primary: false,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              header,
                              if (scrollableChild)
                                SizedBox(
                                  height: math.max(
                                    160 * scale,
                                    panelConstraints.maxHeight * 0.65,
                                  ),
                                  child: child,
                                )
                              else
                                child,
                              footerWidget,
                            ],
                          ),
                        );
                      }
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxHeight: panelConstraints.maxHeight * 0.32,
                            ),
                            child: SingleChildScrollView(
                              primary: false,
                              child: header,
                            ),
                          ),
                          Expanded(
                            child: scrollableChild
                                ? child
                                : SingleChildScrollView(
                                    primary: false,
                                    child: child,
                                  ),
                          ),
                          if (footer != null)
                            ConstrainedBox(
                              constraints: BoxConstraints(
                                maxHeight:
                                    panelConstraints.maxHeight *
                                    footerMaxHeightFactor,
                              ),
                              child: SingleChildScrollView(
                                primary: false,
                                child: footerWidget,
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
