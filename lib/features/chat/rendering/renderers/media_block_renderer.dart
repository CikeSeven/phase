import 'package:flutter/material.dart';

import '../../../../core/theme/app_radius.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../chat_markdown_media.dart';
import '../block_ir.dart';
import '../block_renderer.dart';
import '../../../../core/widgets/icons/icons.dart';

/// Renders standalone media blocks (`Image`, `Audio`, `Video`, `File`) connected
/// to [ChatMarkdownMediaScope].
class MediaBlockRenderer implements BlockRenderer {
  const MediaBlockRenderer();

  @override
  Widget build(RenderBlock block, BlockRenderContext ctx) {
    final payload = block.payload as MediaBlockPayload;
    if (payload.kind == MediaKindIR.image) {
      return ChatMarkdownImage(url: payload.src, alt: payload.alt);
    }
    final label = payload.alt.isNotEmpty
        ? payload.alt
        : (payload.title ?? payload.src);
    if (payload.kind == MediaKindIR.video) {
      return ChatMarkdownVideoCard(url: payload.src, label: label);
    }
    final qy = ctx.colors;
    final icon = switch (payload.kind) {
      MediaKindIR.audio => QiaoyueIcons.fileAudio,
      MediaKindIR.video => QiaoyueIcons.fileVideo,
      MediaKindIR.file => QiaoyueIcons.fileText,
      MediaKindIR.image => QiaoyueIcons.image,
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.s),
      child: Container(
        decoration: BoxDecoration(
          color: qy.surface,
          borderRadius: AppRadius.innerAll,
          border: Border.all(color: qy.line),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            QiaoyueIcon(icon, size: 18, color: qy.ink2),
            const SizedBox(width: AppSpacing.s),
            Expanded(
              child: ChatMarkdownLink(
                url: payload.src,
                span: TextSpan(
                  text: label,
                  style: ctx.baseTextStyle.copyWith(
                    fontSize: 13.5,
                    color: qy.accent,
                    decoration: TextDecoration.underline,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
