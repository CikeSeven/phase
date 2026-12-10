import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/app_spacing.dart';
import '../theme/qiaoyue_colors.dart';
import 'app_icon_badge.dart';
import 'qiaoyue_primitives.dart';
import 'icons/icons.dart';

/// 巧月空状态：自带纵向滚动、Serif 22/30 标题与可选丝线图形或图标。
class AppEmptyState extends StatelessWidget {
  const AppEmptyState({
    required this.title,
    required this.message,
    super.key,
    this.icon,
    this.action,
    this.tone = AppTone.primary,
    this.showThreadArtwork = false,
  });

  final QiaoyueIconData? icon;
  final String title;
  final String message;
  final Widget? action;
  final AppTone tone;
  final bool showThreadArtwork;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          primary: false,
          padding: const EdgeInsets.all(AppSpacing.xl),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: constraints.hasBoundedHeight
                  ? math.max(0, constraints.maxHeight - AppSpacing.section)
                  : 0,
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (showThreadArtwork || icon == null)
                      const QiaoyueThreadEmptyArtwork(width: 136, height: 86)
                    else
                      AppIconBadge(
                        icon: icon!,
                        tone: tone,
                        size: 52,
                        iconSize: 24,
                      ),
                    const SizedBox(height: AppSpacing.l),
                    Semantics(
                      header: true,
                      child: Text(
                        title,
                        style: QiaoyueTypography.serif(
                          fontSize: 22,
                          height: 30,
                          fontWeight: FontWeight.w600,
                          color: qy.ink,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.s),
                    Text(
                      message,
                      style: TextStyle(
                        fontSize: 14,
                        height: 22 / 14,
                        color: qy.ink2,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    if (action != null) ...[
                      const SizedBox(height: AppSpacing.xl),
                      action!,
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
