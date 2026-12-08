import 'package:flutter/material.dart';

import '../../chat_code_block.dart';
import '../block_ir.dart';
import '../block_renderer.dart';

/// Renders fenced code blocks consuming precomputed zero-copy Rust highlight triples.
class CodeBlockRenderer implements BlockRenderer {
  const CodeBlockRenderer();

  @override
  Widget build(RenderBlock block, BlockRenderContext ctx) {
    final payload = block.payload as CodeBlockPayload;
    return ChatCodeBlock(
      language: payload.lang,
      code: payload.code,
      closed: payload.closed,
      precomputedHighlights: payload.highlights,
      metaTitle: payload.meta.isEmpty ? null : payload.meta,
    );
  }
}
