import 'package:flutter/material.dart';
import 'package:gpt_markdown/gpt_markdown.dart';

import '../../../core/theme/app_spacing.dart';
import '../chat/chat_code_highlighter.dart';
import 'tool_card.dart';
import 'tool_diff.dart';

class _DiffGroup {
  const _DiffGroup({required this.kind, required this.text});

  final ToolDiffKind kind;
  final String text;
}

/// 整行背景区分增删；同类连续行合并排版，支持代码语法高亮。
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
    final dark = theme.brightness == Brightness.dark;
    final colors = theme.colorScheme;
    final cacheKey = (
      theme.brightness,
      colors.onSurface.toARGB32(),
      widget.language,
    );
    if (_cachedSpans != null && _spanCacheKey == cacheKey) {
      return _cachedSpans!;
    }
    final lang = widget.language ?? 'diff';
    final rendered = <({TextStyle style, TextSpan span})>[];
    for (final group in _groups) {
      final baseColor = switch (group.kind) {
        ToolDiffKind.added =>
          dark ? const Color(0xFF7EE787) : const Color(0xFF146C36),
        ToolDiffKind.removed =>
          dark ? const Color(0xFFFFA198) : const Color(0xFF991B1B),
        _ => colors.onSurface,
      };
      final baseStyle = theme.textTheme.bodySmall!.copyWith(
        fontFamily: kGptMarkdownMonoFontFamily,
        package: kGptMarkdownFontPackage,
        fontSize: 13,
        fontWeight: group.kind != ToolDiffKind.context
            ? FontWeight.w500
            : FontWeight.w400,
        color: baseColor,
        height: 1.6,
      );
      final parsed = ChatCodeHighlighter.parse(lang, group.text);
      final span = ChatCodeHighlighter.render(
        context,
        parsed,
        group.text,
        baseStyle,
      );
      rendered.add((style: baseStyle, span: span));
    }
    _spanCacheKey = cacheKey;
    _cachedSpans = rendered;
    return rendered;
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final rendered = _ensureSpans(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < _groups.length; i++)
          ColoredBox(
            key: ValueKey('diff-${_groups[i].kind.name}-$i'),
            color: switch (_groups[i].kind) {
              ToolDiffKind.added =>
                dark ? const Color(0xFF10281B) : const Color(0xFFE6F6ED),
              ToolDiffKind.removed =>
                dark ? const Color(0xFF331419) : const Color(0xFFFDE8E8),
              _ => Colors.transparent,
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.s,
                vertical: 2,
              ),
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
