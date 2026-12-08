import 'package:flutter/material.dart';

import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/theme/qiaoyue_syntax.dart';
import 'block_ir.dart';

/// Shared immutable render context passed to every pluggable [BlockRenderer].
class BlockRenderContext {
  const BlockRenderContext({
    required this.buildContext,
    required this.colors,
    required this.syntaxPalette,
    required this.baseTextStyle,
    required this.streaming,
    this.footnotesById = const {},
    this.onCitationTap,
    required this.renderNestedBlocks,
  });

  final BuildContext buildContext;
  final QiaoyueColors colors;
  final QiaoyueSyntaxPalette syntaxPalette;
  final TextStyle baseTextStyle;
  final bool streaming;
  final Map<String, FootnoteEntryIR> footnotesById;
  final void Function(String refId, FootnoteEntryIR? entry)? onCitationTap;
  final Widget Function(List<RenderBlock> children) renderNestedBlocks;
}

/// Pluggable contract implemented by each block renderer in `renderers/`.
abstract interface class BlockRenderer {
  Widget build(RenderBlock block, BlockRenderContext ctx);
}
