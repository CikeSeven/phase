import 'package:flutter/material.dart';

import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/theme/qiaoyue_syntax.dart';
import '../../../core/utils/text_span_lines.dart';
import '../../../core/widgets/highlighted_code_text.dart';
import '../../../core/widgets/nested_scroll_handoff.dart';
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
/// [showLineNumbers] 为整文件写入时按新文件顺序编号（片段替换不虚构绝对行号），
/// [previewMode] 为滚动窗口尾部预览开关（仅截取末尾 20 行 O(1) 渲染），
/// [virtualizedHeight] 在超长 Diff（`> 120` 行）时启用固定高度 `ListView.builder` 40 行分块虚拟化。
/// 输出：左侧可选 `34dp` 行号列 + 符号列 + 横向滚动的代码列。
/// 着色策略：小中型 Diff 把「新侧」（上下文 + 新增）与「旧侧」（上下文 + 删除）各自作为整段
/// 源码高亮以保留跨行词法上下文；超过 120 行的超大 Diff 直接按虚拟化分块纯文本展示，避免阻塞主线程。
class ToolDiffView extends StatefulWidget {
  const ToolDiffView({
    required this.lines,
    this.language,
    this.showLineNumbers = false,
    this.previewMode = false,
    this.virtualizedHeight,
    this.verticalController,
    this.scrollKey,
    this.scrollable = true,
    this.onScrollNotification,
    super.key,
  });

  final List<ToolDiffLine> lines;
  final String? language;
  final bool showLineNumbers;

  /// 滚动窗口紧凑预览模式：仅构建末尾 20 行，2,000 行大改动仍保持 O(1) 布局。
  final bool previewMode;

  /// 外部限高（非 null 且非预览模式、总行数 > 400 时切换为固定高度虚拟化分块列表）。
  final double? virtualizedHeight;
  final ScrollController? verticalController;
  final Key? scrollKey;
  final bool scrollable;
  final bool Function(ScrollNotification notification)? onScrollNotification;

  @override
  State<ToolDiffView> createState() => _ToolDiffViewState();
}

class _ToolDiffViewState extends State<ToolDiffView> {
  static const double _numberWidth = 34;
  static const double _signWidth = 12;
  static const int _previewTailLines = 20;
  static const int _virtualThreshold = 400;
  static const int _virtualChunkMaxRows = 40;

  late List<_DiffGroup> _groups;
  late bool _isVirtualized;
  (QiaoyueSyntaxPalette, int, String?)? _spanCacheKey;
  List<List<List<TextSpan>?>>? _groupLineSpans;

  @override
  void initState() {
    super.initState();
    _rebuildGroups();
  }

  @override
  void didUpdateWidget(covariant ToolDiffView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextVirtual = _shouldVirtualize();
    if (!identical(oldWidget.lines, widget.lines) ||
        oldWidget.language != widget.language ||
        oldWidget.showLineNumbers != widget.showLineNumbers ||
        oldWidget.previewMode != widget.previewMode ||
        nextVirtual != _isVirtualized) {
      _rebuildGroups();
      _spanCacheKey = null;
      _groupLineSpans = null;
    }
  }

  bool _shouldVirtualize() =>
      !widget.previewMode &&
      widget.virtualizedHeight != null &&
      widget.lines.length > _virtualThreshold;

  void _rebuildGroups() {
    _isVirtualized = _shouldVirtualize();
    final lines = widget.lines;
    if (widget.previewMode && lines.length > _previewTailLines) {
      final start = lines.length - _previewTailLines;
      var startNumber = 0;
      if (widget.showLineNumbers) {
        for (var i = 0; i < start; i++) {
          final kind = lines[i].kind;
          if (kind == ToolDiffKind.separator) {
            startNumber = 0;
          } else if (kind != ToolDiffKind.removed) {
            startNumber++;
          }
        }
      }
      _groups = _buildGroups(
        lines.sublist(start),
        widget.showLineNumbers,
        initialNumber: startNumber,
      );
      return;
    }
    _groups = _buildGroups(
      lines,
      widget.showLineNumbers,
      maxRowsPerGroup: _isVirtualized ? _virtualChunkMaxRows : null,
    );
  }

  static String _stripNewline(String text) =>
      text.endsWith('\n') ? text.substring(0, text.length - 1) : text;

  static List<_DiffGroup> _buildGroups(
    List<ToolDiffLine> lines,
    bool numbered, {
    int initialNumber = 0,
    int? maxRowsPerGroup,
  }) {
    final groups = <_DiffGroup>[];
    var number = initialNumber;
    for (final line in lines) {
      if (groups.isEmpty ||
          groups.last.kind != line.kind ||
          (maxRowsPerGroup != null &&
              groups.last.rows.length >= maxRowsPerGroup)) {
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
    if (_isVirtualized) {
      _spanCacheKey = cacheKey;
      _groupLineSpans = result;
      return result;
    }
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
    const strut = ToolCodeView.strut;
    final gutterStyle = codeStyle.copyWith(
      color: qy.ink2.withValues(alpha: 0.6),
      fontFeatures: QiaoyueTypography.tabularFeatures,
    );
    final noteStyle = codeStyle.copyWith(
      color: qy.ink2,
      fontStyle: FontStyle.italic,
    );

    if (_isVirtualized) {
      return LayoutBuilder(
        builder: (context, constraints) {
          final height = constraints.hasBoundedHeight
              ? constraints.maxHeight
              : widget.virtualizedHeight!;
          return SizedBox(
            height: height,
            child: NestedScrollArea.builder(
              controller: widget.verticalController,
              scrollable: widget.scrollable,
              onScrollNotification: widget.onScrollNotification,
              builder: (context, controller, physics) => ListView.builder(
                key: widget.scrollKey,
                controller: controller,
                primary: false,
                physics: physics,
                addAutomaticKeepAlives: false,
                padding: const EdgeInsets.symmetric(vertical: 6),
                itemCount: _groups.length,
                itemBuilder: (context, g) {
                  final group = _groups[g];
                  final emptySpans = List<List<TextSpan>?>.filled(
                    group.rows.length,
                    null,
                  );
                  return ChatMarkdownScrollView(
                    padding: EdgeInsets.zero,
                    child: _buildGroup(
                      qy,
                      g,
                      emptySpans,
                      codeStyle: codeStyle,
                      gutterStyle: gutterStyle,
                      noteStyle: noteStyle,
                      strut: strut,
                    ),
                  );
                },
              ),
            ),
          );
        },
      );
    }

    final lineSpans = _ensureLineSpans(context, codeStyle);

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
