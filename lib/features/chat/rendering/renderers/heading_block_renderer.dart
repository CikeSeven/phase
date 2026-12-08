import 'package:flutter/material.dart';

import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/qiaoyue_colors.dart';
import '../block_ir.dart';
import '../block_renderer.dart';
import '../inline_span_builder.dart';

/// Renders ATX/Setext headings: H1–H3 in Qiaoyue Serif, H4–H6 in Sans w600.
class HeadingBlockRenderer implements BlockRenderer {
  const HeadingBlockRenderer();

  @override
  Widget build(RenderBlock block, BlockRenderContext ctx) {
    final payload = block.payload as HeadingBlockPayload;
    final qy = ctx.colors;
    final level = payload.level.clamp(1, 6);
    final TextStyle headingStyle = switch (level) {
      1 => QiaoyueTypography.serif(
        fontSize: 19,
        height: 28,
        fontWeight: FontWeight.w600,
        color: ctx.baseTextStyle.color ?? qy.ink,
      ),
      2 => QiaoyueTypography.serif(
        fontSize: 17,
        height: 26,
        fontWeight: FontWeight.w600,
        color: ctx.baseTextStyle.color ?? qy.ink,
      ),
      3 => QiaoyueTypography.serif(
        fontSize: 16,
        height: 24,
        fontWeight: FontWeight.w600,
        color: ctx.baseTextStyle.color ?? qy.ink,
      ),
      4 => ctx.baseTextStyle.copyWith(
        fontSize: 15,
        height: 23 / 15,
        fontWeight: FontWeight.w600,
      ),
      _ => ctx.baseTextStyle.copyWith(
        fontSize: 14,
        height: 21 / 14,
        fontWeight: FontWeight.w600,
        color: qy.ink3,
      ),
    };

    final spans = payload.inlines.isEmpty
        ? <InlineSpan>[TextSpan(text: payload.text, style: headingStyle)]
        : buildInlineSpans(payload.inlines, ctx, styleOverride: headingStyle);

    return Padding(
      padding: EdgeInsets.only(
        top: level <= 2 ? AppSpacing.s : AppSpacing.xs,
        bottom: 2,
      ),
      child: Text.rich(TextSpan(style: headingStyle, children: spans)),
    );
  }
}
