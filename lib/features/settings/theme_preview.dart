import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';

/// 巧月风格聊天微缩预览：浅色缣帛 / 深色乌墨 / 跟随系统对半切分。
class ThemePreview extends StatelessWidget {
  const ThemePreview({required this.mode, this.height = 72, super.key});

  final ThemeMode mode;
  final double height;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      height: height,
      decoration: BoxDecoration(
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: switch (mode) {
        ThemeMode.light => const _QiaoyueChatMiniature(
          palette: QiaoyueColors.light,
        ),
        ThemeMode.dark => const _QiaoyueChatMiniature(
          palette: QiaoyueColors.dark,
        ),
        ThemeMode.system => _SystemSplitMiniature(
          surface: qy.surface,
          line: qy.line,
          ink: qy.ink,
        ),
      },
    );
  }
}

class _QiaoyueChatMiniature extends StatelessWidget {
  const _QiaoyueChatMiniature({required this.palette});

  final QiaoyueColors palette;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: palette.bg,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final h = constraints.maxHeight;
          final w = constraints.maxWidth;
          final compact = h < 90;
          final topGap = compact ? 8.0 : 12.0;
          final userW = (w * 0.56).clamp(32.0, 64.0);
          final threadTop = compact ? 24.0 : 36.0;
          final threadH = (h - threadTop - (compact ? 22.0 : 28.0)).clamp(
            18.0,
            64.0,
          );
          final lineGap = compact ? 9.0 : 14.0;
          final barW1 = (w - 36).clamp(24.0, 64.0);
          final barW2 = (barW1 * 0.78).clamp(20.0, 52.0);
          final barW3 = (barW1 * 0.90).clamp(22.0, 58.0);

          return Stack(
            children: [
              Positioned(
                right: 10,
                top: topGap,
                child: Container(
                  width: userW,
                  height: compact ? 10 : 14,
                  decoration: BoxDecoration(
                    color: palette.user,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
              Positioned(
                left: 13,
                top: threadTop + 2,
                child: Container(
                  width: 2,
                  height: threadH,
                  color: palette.thread,
                ),
              ),
              Positioned(
                left: 10,
                top: threadTop,
                child: Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: palette.accent,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
              Positioned(
                left: 26,
                top: threadTop,
                child: Container(
                  width: barW1,
                  height: 5.5,
                  decoration: BoxDecoration(
                    color: palette.ink.withValues(alpha: 0.8),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
              Positioned(
                left: 26,
                top: threadTop + lineGap,
                child: Container(
                  width: barW2,
                  height: 5.5,
                  decoration: BoxDecoration(
                    color: palette.ink.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
              if (!compact)
                Positioned(
                  left: 26,
                  top: threadTop + lineGap * 2,
                  child: Container(
                    width: barW3,
                    height: 5.5,
                    decoration: BoxDecoration(
                      color: palette.ink.withValues(alpha: 0.35),
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                ),
              Positioned(
                left: 8,
                right: 8,
                bottom: 8,
                child: Container(
                  height: compact ? 12 : 16,
                  decoration: BoxDecoration(
                    color: palette.surface,
                    borderRadius: BorderRadius.circular(6),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _SystemSplitMiniature extends StatelessWidget {
  const _SystemSplitMiniature({
    required this.surface,
    required this.line,
    required this.ink,
  });

  final Color surface;
  final Color line;
  final Color ink;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        const Row(
          children: [
            Expanded(
              child: ColoredBox(
                color: Color(0xFFF6F1E7),
                child: SizedBox.expand(),
              ),
            ),
            Expanded(
              child: ColoredBox(
                color: Color(0xFF17140F),
                child: SizedBox.expand(),
              ),
            ),
          ],
        ),
        Center(
          child: Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: surface,
              shape: BoxShape.circle,
              border: Border.all(color: line),
            ),
            alignment: Alignment.center,
            child: Icon(LucideIcons.monitor, size: 15, color: ink),
          ),
        ),
      ],
    );
  }
}
