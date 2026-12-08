import 'package:flutter/material.dart';

import '../block_ir.dart';
import '../block_renderer.dart';
import '../inline_span_builder.dart';

/// Renders CommonMark paragraphs via a single O(N) [Text.rich] span tree.
class ParagraphBlockRenderer implements BlockRenderer {
  const ParagraphBlockRenderer();

  @override
  Widget build(RenderBlock block, BlockRenderContext ctx) {
    final payload = block.payload as ParagraphBlockPayload;
    if (payload.inlines.isEmpty && payload.text.isEmpty) {
      return const SizedBox.shrink();
    }
    final spans = payload.inlines.isEmpty
        ? <InlineSpan>[TextSpan(text: payload.text, style: ctx.baseTextStyle)]
        : buildInlineSpans(payload.inlines, ctx);
    return Text.rich(TextSpan(style: ctx.baseTextStyle, children: spans));
  }
}
