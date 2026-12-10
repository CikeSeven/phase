import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/qiaoyue_colors.dart';
import '../block_ir.dart';
import '../block_renderer.dart';
import '../inline_span_builder.dart';
import '../../../../core/widgets/icons/icons.dart';

/// Renders ordered, unordered (5dp rotated 45° Qiaoyue diamond bullets), and GFM task lists.
class ListBlockRenderer implements BlockRenderer {
  const ListBlockRenderer();

  @override
  Widget build(RenderBlock block, BlockRenderContext ctx) {
    final payload = block.payload as ListBlockPayload;
    if (payload.items.isEmpty) return const SizedBox.shrink();
    final qy = ctx.colors;
    var ordinalCounter = payload.start;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < payload.items.length; i++) ...[
          if (i > 0) const SizedBox(height: 6),
          _ListItemRow(
            item: payload.items[i],
            ordered: payload.ordered,
            ordinal: payload.items[i].ordinal > 0
                ? payload.items[i].ordinal
                : ordinalCounter++,
            qy: qy,
            ctx: ctx,
          ),
        ],
      ],
    );
  }
}

class _ListItemRow extends StatelessWidget {
  const _ListItemRow({
    required this.item,
    required this.ordered,
    required this.ordinal,
    required this.qy,
    required this.ctx,
  });

  final ListItemIR item;
  final bool ordered;
  final int ordinal;
  final QiaoyueColors qy;
  final BlockRenderContext ctx;

  @override
  Widget build(BuildContext context) {
    final indent = item.depth * 18.0;
    final lineHeight =
        (ctx.baseTextStyle.fontSize ?? 15.0) *
        (ctx.baseTextStyle.height ?? 1.6);

    final Widget marker;
    if (item.checked != null) {
      final done = item.checked!;
      marker = Padding(
        padding: EdgeInsets.only(top: math.max(0, (lineHeight - 16) / 2)),
        child: QiaoyueIcon(
          done ? QiaoyueIcons.taskCheck : QiaoyueIcons.taskOpen,
          size: 15,
          color: done ? qy.ready : qy.ink2,
        ),
      );
    } else if (ordered) {
      marker = ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 20),
        child: Text(
          '$ordinal.',
          textAlign: TextAlign.right,
          style: ctx.baseTextStyle.copyWith(
            color: qy.ink2,
            fontFeatures: QiaoyueTypography.tabularFeatures,
          ),
        ),
      );
    } else {
      // DESIGN.md §4: 5dp rotated 45° solid diamond bullet.
      marker = Padding(
        padding: EdgeInsets.only(top: math.max(0, (lineHeight - 5) / 2)),
        child: SizedBox(
          width: 14,
          child: Center(
            child: Transform.rotate(
              angle: math.pi / 4,
              child: Container(width: 5, height: 5, color: qy.ink2),
            ),
          ),
        ),
      );
    }

    final textStyle = item.checked == true
        ? ctx.baseTextStyle.copyWith(
            color: qy.ink2,
            decoration: TextDecoration.lineThrough,
            decorationColor: qy.ink2,
          )
        : ctx.baseTextStyle;

    final spans = item.inlines.isEmpty
        ? <InlineSpan>[TextSpan(text: item.text, style: textStyle)]
        : buildInlineSpans(item.inlines, ctx, styleOverride: textStyle);

    return Padding(
      padding: EdgeInsets.only(left: indent),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SelectionContainer.disabled(child: marker),
          const SizedBox(width: AppSpacing.s),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text.rich(TextSpan(style: textStyle, children: spans)),
                if (item.children.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  ctx.renderNestedBlocks(item.children),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
