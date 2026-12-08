import 'package:flutter/material.dart';

import '../../../../core/native/phase_core.dart';
import '../../chat_markdown_alert.dart';
import '../block_ir.dart';
import '../block_renderer.dart';
import '../inline_span_builder.dart';

/// Renders BlockQuotes (2dp Qiaoyue thread left bar) and Callout cards (`> [!NOTE]` / `:::note`).
class QuoteCalloutRenderer implements BlockRenderer {
  const QuoteCalloutRenderer();

  @override
  Widget build(RenderBlock block, BlockRenderContext ctx) {
    final payload = block.payload;
    if (payload is BlockQuotePayload) {
      return ChatMarkdownQuote(child: ctx.renderNestedBlocks(payload.children));
    }
    if (payload is CalloutBlockPayload) {
      final alertType = switch (payload.variant) {
        CalloutVariantIR.note => ChatAlertType.note,
        CalloutVariantIR.tip => ChatAlertType.tip,
        CalloutVariantIR.important => ChatAlertType.important,
        CalloutVariantIR.warning => ChatAlertType.warning,
        CalloutVariantIR.caution => ChatAlertType.caution,
      };
      Widget? titleWidget;
      final rawTitle = payload.title?.trim();
      if (rawTitle != null && rawTitle.isNotEmpty && PhaseCore.isInitialized) {
        final parsed = PhaseCore.doc.parseFullSync(rawTitle);
        if (parsed.isNotEmpty &&
            parsed.first.payload is ParagraphBlockPayload) {
          final inlines =
              (parsed.first.payload as ParagraphBlockPayload).inlines;
          if (inlines.isNotEmpty) {
            final fg = alertType.resolveColor(ctx.buildContext);
            final titleStyle = TextStyle(
              fontSize: 13,
              height: 18 / 13,
              color: fg,
              fontWeight: FontWeight.w600,
            );
            titleWidget = Text.rich(
              TextSpan(
                style: titleStyle,
                children: buildInlineSpans(
                  inlines,
                  ctx,
                  styleOverride: titleStyle,
                ),
              ),
            );
          }
        }
      }
      return ChatMarkdownAlert(
        type: alertType,
        title: payload.title,
        titleWidget: titleWidget,
        body: payload.children.isEmpty
            ? null
            : ctx.renderNestedBlocks(payload.children),
      );
    }
    return const SizedBox.shrink();
  }
}
