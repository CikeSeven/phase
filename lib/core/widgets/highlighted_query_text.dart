import 'package:flutter/material.dart';

import '../../data/datasources/local/conversation_search_fts.dart';
import '../theme/qiaoyue_colors.dart';

/// 巧月多关键词搜索高亮文本组件。
///
/// 输入：原文 [text]、原始查询 [query] 与基础样式 [style]。
/// 输出：命中词段叠加 `qy.halo` 底色与 `qy.accent` w600 文字（遵守 `DESIGN.md §2`），
/// 无命中或空查询时直接退化为普通 [Text]，支持单行/多行省略且不破坏 CJK 折行。
/// 副作用：无。
class HighlightedQueryText extends StatelessWidget {
  const HighlightedQueryText({
    required this.text,
    required this.query,
    required this.style,
    this.maxLines,
    this.overflow,
    super.key,
  });

  final String text;
  final String query;
  final TextStyle style;
  final int? maxLines;
  final TextOverflow? overflow;

  @override
  Widget build(BuildContext context) {
    final trimmed = query.trim();
    if (trimmed.isEmpty || text.isEmpty) {
      return Text(text, style: style, maxLines: maxLines, overflow: overflow);
    }

    final ranges = _findHighlightRanges(text, trimmed);
    if (ranges.isEmpty) {
      return Text(text, style: style, maxLines: maxLines, overflow: overflow);
    }

    final qy = context.qy;
    final highlightStyle = style.copyWith(
      backgroundColor: qy.halo,
      color: qy.accent,
      fontWeight: FontWeight.w600,
    );

    final spans = <InlineSpan>[];
    var cursor = 0;
    for (final range in ranges) {
      if (range.start > cursor) {
        spans.add(TextSpan(text: text.substring(cursor, range.start)));
      }
      spans.add(
        TextSpan(
          text: text.substring(range.start, range.end),
          style: highlightStyle,
        ),
      );
      cursor = range.end;
    }
    if (cursor < text.length) {
      spans.add(TextSpan(text: text.substring(cursor)));
    }

    return Text.rich(
      TextSpan(style: style, children: spans),
      maxLines: maxLines,
      overflow: overflow ?? TextOverflow.clip,
    );
  }

  static List<({int start, int end})> _findHighlightRanges(
    String text,
    String query,
  ) {
    final lowerText = text.toLowerCase();
    final terms =
        <String>{
            query.toLowerCase(),
            for (final term in extractSearchHighlightTerms(query))
              term.toLowerCase(),
          }.where((t) => t.isNotEmpty).toList()
          ..sort((a, b) => b.length.compareTo(a.length));

    final raw = <({int start, int end})>[];
    for (final term in terms) {
      var from = 0;
      while (from < lowerText.length) {
        final idx = lowerText.indexOf(term, from);
        if (idx < 0) break;
        raw.add((start: idx, end: idx + term.length));
        from = idx + term.length;
        if (raw.length >= 24) break;
      }
    }
    if (raw.isEmpty) return const [];
    raw.sort((a, b) {
      final byStart = a.start.compareTo(b.start);
      return byStart != 0 ? byStart : b.end.compareTo(a.end);
    });

    final merged = <({int start, int end})>[raw.first];
    for (var i = 1; i < raw.length; i++) {
      final next = raw[i];
      final last = merged.last;
      if (next.start <= last.end) {
        if (next.end > last.end) {
          merged[merged.length - 1] = (start: last.start, end: next.end);
        }
      } else {
        merged.add(next);
      }
    }
    return merged;
  }
}
