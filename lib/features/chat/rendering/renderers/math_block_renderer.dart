import 'package:flutter/material.dart';
import 'package:flutter_math_fork/flutter_math.dart';

import '../../../../core/theme/app_radius.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/qiaoyue_colors.dart';
import '../../chat_markdown_scroll_view.dart';
import '../block_ir.dart';
import '../block_renderer.dart';

/// Renders display math (`$$...$$`, `\[...\]`, ```math```) with horizontal scrolling
/// and an anti-jitter monospace draft view while unclosed during streaming.
class MathBlockRenderer implements BlockRenderer {
  const MathBlockRenderer();

  @override
  Widget build(RenderBlock block, BlockRenderContext ctx) {
    final payload = block.payload as MathBlockPayload;
    final qy = ctx.colors;
    final latex = payload.latex.trim();
    if (latex.isEmpty) return const SizedBox.shrink();

    // Unclosed streaming formula renders as stable monospace draft to prevent parser jitter.
    if (!payload.closed && ctx.streaming) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.s),
        child: Container(
          decoration: BoxDecoration(
            color: qy.code,
            borderRadius: AppRadius.innerAll,
            border: Border.all(color: qy.line),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Text(
            latex,
            style: QiaoyueTypography.mono(
              fontSize: 12.5,
              height: 19,
              color: qy.ink2,
              tabular: false,
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.s),
      child: MediaQuery.withNoTextScaling(
        child: ChatMarkdownScrollView(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Math.tex(
            latex,
            mathStyle: MathStyle.display,
            textStyle: ctx.baseTextStyle.copyWith(
              fontSize: 16,
              color: ctx.baseTextStyle.color ?? qy.ink,
            ),
            onErrorFallback: (_) => Container(
              decoration: BoxDecoration(
                color: qy.code,
                borderRadius: AppRadius.innerAll,
                border: Border.all(color: qy.line),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Text(
                latex,
                style: QiaoyueTypography.mono(
                  fontSize: 12.5,
                  height: 19,
                  color: qy.ink3,
                  tabular: false,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
