import 'package:flutter/material.dart';

import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/theme/qiaoyue_syntax.dart';
import 'block_ir.dart';
import 'block_renderer.dart';
import 'renderers/chart_block_renderer.dart';
import 'renderers/code_block_renderer.dart';
import 'renderers/details_block_renderer.dart';
import 'renderers/diff_block_renderer.dart';
import 'renderers/footnote_block_renderer.dart';
import 'renderers/heading_block_renderer.dart';
import 'renderers/list_block_renderer.dart';
import 'renderers/math_block_renderer.dart';
import 'renderers/media_block_renderer.dart';
import 'renderers/mermaid_block_renderer.dart';
import 'renderers/paragraph_block_renderer.dart';
import 'renderers/quote_callout_renderer.dart';
import 'renderers/svg_block_renderer.dart';
import 'renderers/table_block_renderer.dart';
import 'renderers/widget_block_renderer.dart';

/// Central pluggable registry routing all 16 [BlockPayload] types to Qiaoyue renderers.
final class BlockRendererRegistry {
  const BlockRendererRegistry._();

  static const _paragraph = ParagraphBlockRenderer();
  static const _heading = HeadingBlockRenderer();
  static const _list = ListBlockRenderer();
  static const _quoteCallout = QuoteCalloutRenderer();
  static const _code = CodeBlockRenderer();
  static const _diff = DiffBlockRenderer();
  static const _math = MathBlockRenderer();
  static const _table = TableBlockRenderer();
  static const _media = MediaBlockRenderer();
  static const _svg = SvgBlockRenderer();
  static const _mermaid = MermaidBlockRenderer();
  static const _chart = ChartBlockRenderer();
  static const _details = DetailsBlockRenderer();
  static const _footnote = FootnoteBlockRenderer();
  static const _widget = WidgetBlockRenderer();

  static Widget buildBlock(RenderBlock block, BlockRenderContext ctx) {
    final payload = block.payload;
    return switch (payload) {
      ParagraphBlockPayload() => _paragraph.build(block, ctx),
      HeadingBlockPayload() => _heading.build(block, ctx),
      ListBlockPayload() => _list.build(block, ctx),
      BlockQuotePayload() ||
      CalloutBlockPayload() => _quoteCallout.build(block, ctx),
      ThematicBreakPayload() => Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.s),
        child: Divider(height: 1, thickness: 1, color: ctx.colors.line),
      ),
      CodeBlockPayload() => _code.build(block, ctx),
      DiffBlockPayload() => _diff.build(block, ctx),
      MathBlockPayload() => _math.build(block, ctx),
      TableBlockPayload() => _table.build(block, ctx),
      MediaBlockPayload() => _media.build(block, ctx),
      DiagramBlockPayload(:final engine) => switch (engine) {
        DiagramEngineIR.svg => _svg.build(block, ctx),
        DiagramEngineIR.mermaid => _mermaid.build(block, ctx),
      },
      ChartBlockPayload() => _chart.build(block, ctx),
      DetailsBlockPayload() => _details.build(block, ctx),
      FootnoteListPayload() => _footnote.build(block, ctx),
      WidgetBlockPayload() => _widget.build(block, ctx),
    };
  }
}

/// Zero-rebuild memoized wrapper around a single [RenderBlock].
///
/// Keyed by `(blockId, rev, themeFingerprint)` so settled blocks skip rebuilds completely
/// during 120Hz streaming of subsequent tail blocks.
class BlockSlotWidget extends StatefulWidget {
  const BlockSlotWidget({
    required this.block,
    required this.baseTextStyle,
    required this.streaming,
    this.footnotesById = const {},
    this.onCitationTap,
    super.key,
  });

  final RenderBlock block;
  final TextStyle baseTextStyle;
  final bool streaming;
  final Map<String, FootnoteEntryIR> footnotesById;
  final void Function(String refId, FootnoteEntryIR? entry)? onCitationTap;

  @override
  State<BlockSlotWidget> createState() => _BlockSlotWidgetState();
}

class _BlockSlotWidgetState extends State<BlockSlotWidget> {
  Widget? _cached;
  RenderBlock? _cachedBlock;
  Object? _cacheKey;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final syntax = QiaoyueSyntaxPalette.of(context);
    final brightness = Theme.of(context).brightness;
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final key = (
      widget.block.blockId,
      widget.block.rev,
      widget.block.settled,
      widget.streaming,
      brightness,
      qy.ink.toARGB32(),
      widget.baseTextStyle.fontSize,
      widget.baseTextStyle.color?.toARGB32(),
      textScale,
      widget.footnotesById.length,
    );

    final sameBlock =
        identical(_cachedBlock, widget.block) ||
        (_cachedBlock != null &&
            _cachedBlock!.blockId == widget.block.blockId &&
            _cachedBlock!.rev == widget.block.rev &&
            identical(_cachedBlock!.payload, widget.block.payload));
    if (_cached == null || !sameBlock || _cacheKey != key) {
      final ctx = _makeContext(context, qy, syntax);
      _cached = RepaintBoundary(
        child: BlockRendererRegistry.buildBlock(widget.block, ctx),
      );
      _cachedBlock = widget.block;
      _cacheKey = key;
    }
    return _cached!;
  }

  BlockRenderContext _makeContext(
    BuildContext context,
    QiaoyueColors qy,
    QiaoyueSyntaxPalette syntax,
  ) {
    return BlockRenderContext(
      buildContext: context,
      colors: qy,
      syntaxPalette: syntax,
      baseTextStyle: widget.baseTextStyle,
      streaming: widget.streaming,
      footnotesById: widget.footnotesById,
      onCitationTap:
          widget.onCitationTap ??
          (refId, entry) =>
              showCitationProvenanceSheet(context, refId: refId, entry: entry),
      renderNestedBlocks: (children) {
        if (children.isEmpty) return const SizedBox.shrink();
        final nestedCtx = _makeContext(context, qy, syntax);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0) const SizedBox(height: AppSpacing.s),
              BlockRendererRegistry.buildBlock(children[i], nestedCtx),
            ],
          ],
        );
      },
    );
  }
}
