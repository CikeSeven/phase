import 'package:flutter/material.dart';
import 'package:gpt_markdown/gpt_markdown.dart';

import '../../../core/theme/qiaoyue_colors.dart';
import '../chat/chat_code_highlighter.dart';
import 'tool_card.dart';
import 'tool_diff.dart';

class _DiffGroup {
  const _DiffGroup({required this.kind, required this.text});

  final ToolDiffKind kind;
  final String text;
}

/// 巧月 Diff 视图：新增用苔（`addBg`/`addInk`），删除用赭（`errBg`/`delInk`），等宽 12/19。
class ToolDiffView extends StatefulWidget {
  const ToolDiffView({required this.lines, this.language, super.key});

  final List<ToolDiffLine> lines;
  final String? language;

  @override
  State<ToolDiffView> createState() => _ToolDiffViewState();
}

class _ToolDiffViewState extends State<ToolDiffView> {
  late List<_DiffGroup> _groups;
  (Brightness, int, String?)? _spanCacheKey;
  List<({TextStyle style, TextSpan span})>? _cachedSpans;

  @override
  void initState() {
    super.initState();
    _groups = _buildGroups(widget.lines);
  }

  @override
  void didUpdateWidget(covariant ToolDiffView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.lines, widget.lines) ||
        oldWidget.language != widget.language) {
      _groups = _buildGroups(widget.lines);
      _spanCacheKey = null;
      _cachedSpans = null;
    }
  }

  static List<_DiffGroup> _buildGroups(List<ToolDiffLine> lines) {
    final groups = <_DiffGroup>[];
    for (var i = 0; i < lines.length;) {
      final kind = lines[i].kind;
      final text = <String>[];
      do {
        final line = lines[i++];
        text.add(line.display);
        if (kind != ToolDiffKind.separator && !line.text.endsWith('\n')) {
          text.add(r'\ 无末尾换行');
        }
      } while (i < lines.length && lines[i].kind == kind);
      groups.add(_DiffGroup(kind: kind, text: text.join('\n')));
    }
    return groups;
  }

  List<({TextStyle style, TextSpan span})> _ensureSpans(BuildContext context) {
    final theme = Theme.of(context);
    final qy = context.qy;
    final cacheKey = (theme.brightness, qy.ink.toARGB32(), widget.language);
    if (_cachedSpans != null && _spanCacheKey == cacheKey) {
      return _cachedSpans!;
    }
    final lang = widget.language ?? 'diff';
    final rendered = <({TextStyle style, TextSpan span})>[];
    for (final group in _groups) {
      final baseColor = switch (group.kind) {
        ToolDiffKind.added => qy.addInk,
        ToolDiffKind.removed => qy.delInk,
        ToolDiffKind.separator => qy.ink2,
        ToolDiffKind.context => qy.ink,
      };
      final baseStyle = TextStyle(
        fontFamily: kGptMarkdownMonoFontFamily,
        package: kGptMarkdownFontPackage,
        fontFamilyFallback: QiaoyueTypography.monoFallback,
        fontSize: 12,
        fontWeight: group.kind != ToolDiffKind.context
            ? FontWeight.w500
            : FontWeight.w400,
        color: baseColor,
        height: 19 / 12,
        fontFeatures: QiaoyueTypography.tabularFeatures,
      );
      final parsed = group.kind == ToolDiffKind.context
          ? ChatCodeHighlighter.parse(lang, group.text)
          : null;
      final span = parsed == null
          ? TextSpan(text: group.text, style: baseStyle)
          : ChatCodeHighlighter.render(context, parsed, group.text, baseStyle);
      rendered.add((style: baseStyle, span: span));
    }
    _spanCacheKey = cacheKey;
    _cachedSpans = rendered;
    return rendered;
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final rendered = _ensureSpans(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < _groups.length; i++)
          ColoredBox(
            key: ValueKey('diff-${_groups[i].kind.name}-$i'),
            color: switch (_groups[i].kind) {
              ToolDiffKind.added => qy.addBg,
              ToolDiffKind.removed => qy.errBg,
              _ => Colors.transparent,
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
              child: HighlightedCodeText(
                _groups[i].text,
                highlightSpan: rendered[i].span,
                style: rendered[i].style,
              ),
            ),
          ),
      ],
    );
  }
}
