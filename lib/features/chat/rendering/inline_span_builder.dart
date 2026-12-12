import 'package:flutter/material.dart';
import 'package:flutter_math_fork/flutter_math.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../chat_markdown_media.dart';
import 'block_ir.dart';
import 'block_renderer.dart';

/// Marker [TextSpan] for inline code so styling and tests can inspect inline code spans
/// directly without depending on `gpt_markdown`.
class PhaseInlineCodeSpan extends TextSpan {
  const PhaseInlineCodeSpan({
    required String code,
    required TextStyle super.style,
  }) : super(text: code);
}

/// Builds a flat [List<InlineSpan>] from Rust-parsed [InlineSpanIR] in a single O(N) loop.
List<InlineSpan> buildInlineSpans(
  List<InlineSpanIR> inlines,
  BlockRenderContext ctx, {
  TextStyle? styleOverride,
}) {
  final baseStyle = styleOverride ?? ctx.baseTextStyle;
  final qy = ctx.colors;
  final spans = <InlineSpan>[];

  for (final item in inlines) {
    switch (item) {
      case PlainInlineIR(:final text):
        if (text.isNotEmpty) {
          spans.add(TextSpan(text: text, style: baseStyle));
        }

      case StyledInlineIR(:final text, :final styleFlags):
        if (text.isNotEmpty) {
          spans.add(
            TextSpan(
              text: text,
              style: _applyStyleFlags(baseStyle, styleFlags, qy),
            ),
          );
        }

      case InlineCodeIR(:final code):
        final codeFontSize = ((baseStyle.fontSize ?? 15) * 0.88).clamp(
          11.0,
          24.0,
        );
        spans.add(
          PhaseInlineCodeSpan(
            code: code,
            style: TextStyle(
              fontFamily: 'monospace',
              fontFamilyFallback: QiaoyueTypography.monoFallback,
              fontSize: codeFontSize,
              height: baseStyle.height,
              color: baseStyle.color ?? qy.ink,
              backgroundColor: qy.code,
            ),
          ),
        );

      case LinkInlineIR(:final label, :final url, :final styleFlags):
        final linkStyle = _applyStyleFlags(baseStyle, styleFlags, qy).copyWith(
          color: qy.accent,
          decoration: TextDecoration.underline,
          decorationColor: qy.accent.withValues(alpha: 0.45),
        );
        final display = label.isNotEmpty ? label : url;
        spans.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            child: ChatMarkdownLink(
              url: url,
              span: TextSpan(text: display, style: linkStyle),
            ),
          ),
        );

      case InlineMathIR(:final latex):
        spans.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: _InlineMathChip(latex: latex, baseStyle: baseStyle, qy: qy),
          ),
        );

      case CitationInlineIR(:final refId, :final label):
        final footnote = ctx.footnotesById[refId];
        spans.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: SelectionContainer.disabled(
              child: _CitationBadge(
                label: label,
                hasTarget: footnote != null || ctx.onCitationTap != null,
                qy: qy,
                onTap: () => ctx.onCitationTap?.call(refId, footnote),
              ),
            ),
          ),
        );

      case InlineImageIR(:final src, :final alt):
        spans.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: ChatMarkdownImage(url: src, alt: alt),
          ),
        );
    }
  }

  return spans;
}

TextStyle _applyStyleFlags(TextStyle base, int flags, QiaoyueColors qy) {
  final decorations = <TextDecoration>[
    if (base.decoration != null && base.decoration != TextDecoration.none)
      base.decoration!,
    if ((flags & InlineStyleFlags.strike) != 0) TextDecoration.lineThrough,
    if ((flags & InlineStyleFlags.underline) != 0) TextDecoration.underline,
  ];
  return base.copyWith(
    fontWeight: (flags & InlineStyleFlags.bold) != 0
        ? FontWeight.w600
        : base.fontWeight,
    fontStyle: (flags & InlineStyleFlags.italic) != 0
        ? FontStyle.italic
        : base.fontStyle,
    decoration: decorations.isEmpty
        ? base.decoration
        : TextDecoration.combine(decorations),
    backgroundColor: (flags & InlineStyleFlags.mark) != 0
        ? qy.halo
        : base.backgroundColor,
  );
}

class _InlineMathChip extends StatelessWidget {
  const _InlineMathChip({
    required this.latex,
    required this.baseStyle,
    required this.qy,
  });

  final String latex;
  final TextStyle baseStyle;
  final QiaoyueColors qy;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Math.tex(
          latex,
          mathStyle: MathStyle.text,
          textStyle: baseStyle.copyWith(color: baseStyle.color ?? qy.ink),
          onErrorFallback: (_) => Text(
            latex,
            style: QiaoyueTypography.mono(
              fontSize: (baseStyle.fontSize ?? 15) * 0.9,
              height: 20,
              color: qy.ink2,
              tabular: false,
            ),
          ),
        ),
      ),
    );
  }
}

class _CitationBadge extends StatelessWidget {
  const _CitationBadge({
    required this.label,
    required this.hasTarget,
    required this.qy,
    required this.onTap,
  });

  final String label;
  final bool hasTarget;
  final QiaoyueColors qy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final badge = Container(
      margin: const EdgeInsets.symmetric(horizontal: 2),
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: qy.tag,
        borderRadius: AppRadius.tagAll,
        border: Border.all(color: qy.line, width: 0.8),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontFamily: 'monospace',
          fontFamilyFallback: QiaoyueTypography.monoFallback,
          fontSize: 11,
          height: 15 / 11,
          fontWeight: FontWeight.w600,
          color: qy.ink3,
          fontFeatures: QiaoyueTypography.tabularFeatures,
        ),
      ),
    );
    if (!hasTarget) return badge;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: badge,
    );
  }
}
