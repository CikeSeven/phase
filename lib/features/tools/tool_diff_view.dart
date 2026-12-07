import 'package:flutter/material.dart';

import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/theme/qiaoyue_syntax.dart';
import '../../../core/utils/text_span_lines.dart';
import '../../../core/widgets/highlighted_code_text.dart';
import '../chat/chat_code_highlighter.dart';
import '../chat/chat_markdown_scroll_view.dart';
import 'tool_code_view.dart';
import 'tool_diff.dart';

/// 一行 Diff 展示单元；[note] 为「无末尾换行」等附注行，不参与着色与编号。
class _DiffRow {
  const _DiffRow({
    required this.kind,
    required this.code,
    this.number,
    this.note = false,
  });

  final ToolDiffKind kind;
  final String code;
  final int? number;
  final bool note;
}

/// 连续同类行合并为一个底色带，减少组件数并让底色连续。
class _DiffGroup {
  _DiffGroup(this.kind);

  final ToolDiffKind kind;
  final rows = <_DiffRow>[];
}

/// 巧月 Diff 视图：新增用苔（`addBg` + `+`），删除用赭（`errBg` + `−`），等宽 12/19。
///
/// 输入：[lines] 改动行，[language] 高亮语言（通常由文件路径推断），
/// [showLineNumbers] 为整文件写入时按新文件顺序编号（片段替换不虚构绝对行号）。
/// 输出：左侧可选 `34dp` 行号列 + 符号列 + 横向滚动的代码列。
/// 着色策略：先把「新侧」（上下文 + 新增）与「旧侧」（上下文 + 删除）各自作为整段
/// 源码高亮，保留跨行注释 / 字符串的词法上下文，再逐行回填到对应行；
/// 增删行同样按语法着色，底色与符号列承担增删语义。
class ToolDiffView extends StatefulWidget {
  const ToolDiffView({
    required this.lines,
    this.language,
    this.showLineNumbers = false,
    super.key,
  });

  final List<ToolDiffLine> lines;
  final String? language;
  final bool showLineNumbers;

  @override
  State<ToolDiffView> createState() => _ToolDiffViewState();
}

class _ToolDiffViewState extends State<ToolDiffView> {
  static const double _numberWidth = 34;
  static const double _signWidth = 12;

  late List<_DiffGroup> _groups;
  (QiaoyueSyntaxPalette, int, String?)? _spanCacheKey;
  List<List<List<TextSpan>?>>? _groupLineSpans;

  @override
  void initState() {
    super.initState();
    _groups = _buildGroups(widget.lines, widget.showLineNumbers);
  }

  @override
  void didUpdateWidget(covariant ToolDiffView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.lines, widget.lines) ||
        oldWidget.language != widget.language ||
        oldWidget.showLineNumbers != widget.showLineNumbers) {
      _groups = _buildGroups(widget.lines, widget.showLineNumbers);
      _spanCacheKey = null;
      _groupLineSpans = null;
    }
  }

  static String _stripNewline(String text) =>
      text.endsWith('\n') ? text.substring(0, text.length - 1) : text;

  static List<_DiffGroup> _buildGroups(
    List<ToolDiffLine> lines,
    bool numbered,
  ) {
    final groups = <_DiffGroup>[];
    var number = 0;
    for (final line in lines) {
      if (groups.isEmpty || groups.last.kind != line.kind) {
        groups.add(_DiffGroup(line.kind));
      }
      final group = groups.last;
      if (line.kind == ToolDiffKind.separator) {
        number = 0;
        group.rows.add(_DiffRow(kind: line.kind, code: line.text));
        continue;
      }
      final onNewSide = line.kind != ToolDiffKind.removed;
      if (onNewSide) number++;
      group.rows.add(
        _DiffRow(
          kind: line.kind,
          code: _stripNewline(line.text),
          number: numbered && onNewSide ? number : null,
        ),
      );
      if (!line.text.endsWith('\n')) {
        group.rows.add(_DiffRow(kind: line.kind, code: r'\ 无末尾换行', note: true));
      }
    }
    return groups;
  }

  /// 每个分段（以 `⋯` 分隔的独立替换片段）分别高亮新旧两侧，再逐行映射回各组。
  List<List<List<TextSpan>?>> _ensureLineSpans(
    BuildContext context,
    TextStyle codeStyle,
  ) {
    final palette = QiaoyueSyntaxPalette.of(context);
    final cacheKey = (palette, codeStyle.color!.toARGB32(), widget.language);
    if (_groupLineSpans != null && _spanCacheKey == cacheKey) {
      return _groupLineSpans!;
    }

    final result = [
      for (final group in _groups)
        List<List<TextSpan>?>.filled(group.rows.length, null),
    ];
    var segmentStart = 0;
    while (segmentStart < _groups.length) {
      var segmentEnd = segmentStart;
      while (segmentEnd < _groups.length &&
          _groups[segmentEnd].kind != ToolDiffKind.separator) {
        segmentEnd++;
      }
      _highlightSegment(
        context,
        palette,
        codeStyle,
        segmentStart,
        segmentEnd,
        result,
      );
      segmentStart = segmentEnd + 1;
    }
    _spanCacheKey = cacheKey;
    _groupLineSpans = result;
    return result;
  }

  void _highlightSegment(
    BuildContext context,
    QiaoyueSyntaxPalette palette,
    TextStyle codeStyle,
    int start,
    int end,
    List<List<List<TextSpan>?>> out,
  ) {
    for (final side in const [true, false]) {
      // side == true：新侧（上下文 + 新增）；false：旧侧仅回填删除行。
      final positions = <(int, int)>[];
      final source = <String>[];
      for (var g = start; g < end; g++) {
        final group = _groups[g];
        final include = side
            ? group.kind != ToolDiffKind.removed
            : group.kind != ToolDiffKind.added;
        if (!include) continue;
        for (var r = 0; r < group.rows.length; r++) {
          if (group.rows[r].note) continue;
          positions.add((g, r));
          source.add(group.rows[r].code);
        }
      }
      if (positions.isEmpty) continue;
      final code = source.join('\n');
      final parsed = ChatCodeHighlighter.parse(widget.language, code);
      // 无法识别语言或超出高亮上限时保持 null，由组装阶段合并为整段纯文本，
      // 避免为超大写入逐行创建 span。
      if (parsed == null) continue;
      final lines = splitTextSpanLines(
        ChatCodeHighlighter.render(
          context,
          parsed,
          code,
          codeStyle,
          palette: palette,
        ),
      );
      for (var i = 0; i < positions.length && i < lines.length; i++) {
        final (g, r) = positions[i];
        // 上下文行已由新侧回填，旧侧只补删除行。
        if (side || _groups[g].kind == ToolDiffKind.removed) {
          out[g][r] = lines[i];
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final codeStyle = ToolCodeView.codeStyle(qy);
    final lineSpans = _ensureLineSpans(context, codeStyle);
    const strut = ToolCodeView.strut;
    final gutterStyle = codeStyle.copyWith(
      color: qy.ink2.withValues(alpha: 0.6),
      fontFeatures: QiaoyueTypography.tabularFeatures,
    );
    final noteStyle = codeStyle.copyWith(
      color: qy.ink2,
      fontStyle: FontStyle.italic,
    );

    return ChatMarkdownScrollView(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: IntrinsicWidth(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var g = 0; g < _groups.length; g++)
              _buildGroup(
                qy,
                g,
                lineSpans[g],
                codeStyle: codeStyle,
                gutterStyle: gutterStyle,
                noteStyle: noteStyle,
                strut: strut,
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildGroup(
    QiaoyueColors qy,
    int index,
    List<List<TextSpan>?> spans, {
    required TextStyle codeStyle,
    required TextStyle gutterStyle,
    required TextStyle noteStyle,
    required StrutStyle strut,
  }) {
    final group = _groups[index];
    final kind = group.kind;
    final rows = group.rows;
    final (sign, signColor, background) = switch (kind) {
      ToolDiffKind.added => ('+', qy.addInk, qy.addBg),
      ToolDiffKind.removed => ('−', qy.delInk, qy.errBg),
      ToolDiffKind.separator => ('⋯', qy.ink2, Colors.transparent),
      ToolDiffKind.context => ('', qy.ink2, Colors.transparent),
    };
    final signStyle = codeStyle.copyWith(
      color: signColor,
      fontWeight: FontWeight.w600,
    );

    final plain = rows
        .map((r) => kind == ToolDiffKind.separator ? '' : r.code)
        .join('\n');
    // 连续未着色的行合并进同一个缓冲 span；着色行与附注行打断缓冲。
    final children = <InlineSpan>[];
    final buffer = StringBuffer();
    void flush() {
      if (buffer.isEmpty) return;
      children.add(TextSpan(text: buffer.toString()));
      buffer.clear();
    }

    for (var r = 0; r < rows.length; r++) {
      if (r > 0) buffer.write('\n');
      final row = rows[r];
      final lineSpans = spans[r];
      if (row.note) {
        flush();
        children.add(TextSpan(text: row.code, style: noteStyle));
      } else if (kind == ToolDiffKind.separator) {
        continue;
      } else if (lineSpans == null) {
        buffer.write(row.code);
      } else {
        flush();
        children.addAll(lineSpans);
      }
    }
    flush();

    return ColoredBox(
      key: ValueKey('diff-${kind.name}-$index'),
      color: background,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SelectionContainer.disabled(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (widget.showLineNumbers)
                  SizedBox(
                    width: _numberWidth,
                    child: Text(
                      [for (final row in rows) row.number?.toString() ?? '']
                          .join('\n'),
                      textAlign: TextAlign.right,
                      softWrap: false,
                      strutStyle: strut,
                      style: gutterStyle,
                    ),
                  ),
                // 行号与符号、符号与代码之间各留呼吸间距，无行号时与卡片内边距对齐。
                SizedBox(width: widget.showLineNumbers ? 8 : 10),
                SizedBox(
                  width: _signWidth,
                  child: Text(
                    [for (final row in rows) row.note ? '' : sign].join('\n'),
                    textAlign: TextAlign.center,
                    softWrap: false,
                    strutStyle: strut,
                    style: signStyle,
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 6, right: 12),
            child: HighlightedCodeText(
              plain,
              style: codeStyle,
              softWrap: false,
              strutStyle: strut,
              highlightSpan: TextSpan(style: codeStyle, children: children),
            ),
          ),
        ],
      ),
    );
  }
}
