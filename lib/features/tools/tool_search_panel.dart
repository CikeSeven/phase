import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/utils/text_span_lines.dart';
import '../../../core/widgets/nested_scroll_handoff.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../chat/chat_code_highlighter.dart';
import 'tool_code_view.dart';

/// 一条 grep 结果行：`path:12: text` 为命中行，`path-12- text` 为上下文行。
class _GrepRow {
  const _GrepRow(this.path, this.line, this.text, {required this.match});

  final String path;
  final int line;
  final String text;
  final bool match;
}

class _GrepFile {
  _GrepFile(this.path);

  final String path;
  final rows = <_GrepRow>[];
}

/// 正则 / 通配搜索结果面板（grep / find）的成功态。
///
/// 输入：搜索模式与范围、`ignoreCase` / `literal` 参数及工具文本回执。
/// 输出：顶部茜晕模式胶囊 + 范围与命中统计；grep 结果按文件分组为 `code` 底卡片，
/// 每行带行号列，代码按文件扩展名做「墨韵」着色后再叠加命中片段的
/// `halo` 底 `accent` 字高亮；find 结果逐行列出路径（目录退后、文件名强调）。
/// 失败与运行占位由调用方处理。
class ToolSearchPanel extends StatelessWidget {
  const ToolSearchPanel({
    required this.findFiles,
    required this.pattern,
    required this.scope,
    required this.output,
    this.ignoreCase = false,
    this.literal = false,
    super.key,
  });

  /// 单个面板最多渲染的结果行数，超出部分仅计入统计。
  static const int maxRows = 40;

  static final _matchRow = RegExp(r'^(.*?):(\d+): (.*)$');
  static final _contextRow = RegExp(r'^(.*?)-(\d+)- (.*)$');

  final bool findFiles;
  final String pattern;
  final String scope;
  final String output;
  final bool ignoreCase;
  final bool literal;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final lines = output.split('\n');
    final files = <_GrepFile>[];
    final paths = <String>[];
    final notices = <String>[];
    var matchCount = 0;
    var rendered = 0;
    for (final raw in lines) {
      final line = raw.trimRight();
      if (line.isEmpty) continue;
      if (findFiles) {
        if (line.startsWith('[') || line == '没有匹配的文件') {
          notices.add(line);
        } else {
          matchCount++;
          if (rendered++ < maxRows) paths.add(line);
        }
        continue;
      }
      if (rendered >= maxRows) {
        if (_matchRow.hasMatch(line)) {
          matchCount++;
        } else if (!_contextRow.hasMatch(line)) {
          notices.add(line);
        }
        continue;
      }
      final row = _parseGrepRow(line);
      if (row == null) {
        notices.add(line);
        continue;
      }
      if (row.match) matchCount++;
      rendered++;
      if (files.isEmpty || files.last.path != row.path) {
        files.add(_GrepFile(row.path));
      }
      files.last.rows.add(row);
    }

    final itemCount = findFiles ? paths.length : files.length;
    final matcher = findFiles ? null : _matcher();
    final useFixedHeightList = itemCount > 6;
    final summary = findFiles ? '$matchCount 个文件' : '$matchCount 处匹配';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (pattern.isNotEmpty)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: qy.halo,
                  borderRadius: AppRadius.tagAll,
                ),
                child: Text(
                  pattern,
                  style: QiaoyueTypography.mono(
                    fontSize: 12,
                    height: 16,
                    fontWeight: FontWeight.w600,
                    color: qy.accent,
                  ),
                ),
              ),
            Text(
              '$scope · $summary',
              style: TextStyle(
                fontSize: 12,
                color: qy.ink2,
                fontFeatures: QiaoyueTypography.tabularFeatures,
              ),
            ),
          ],
        ),
        if (files.isNotEmpty || paths.isNotEmpty) ...[
          const SizedBox(height: 8),
          Container(
            height: useFixedHeightList ? 240 : null,
            decoration: BoxDecoration(
              color: qy.code,
              borderRadius: AppRadius.innerAll,
              border: Border.all(color: qy.line),
            ),
            clipBehavior: Clip.antiAlias,
            constraints: useFixedHeightList
                ? null
                : const BoxConstraints(maxHeight: 240),
            child: NestedScrollArea.builder(
              builder: (context, controller, physics) => ListView.separated(
                controller: controller,
                physics: physics,
                shrinkWrap: !useFixedHeightList,
                primary: false,
                padding: const EdgeInsets.symmetric(vertical: 4),
                itemCount: itemCount,
                separatorBuilder: (_, _) => const QiaoyueDashedDivider(),
                itemBuilder: (context, i) => findFiles
                    ? _PathRow(path: paths[i])
                    : _GrepFileBlock(file: files[i], matcher: matcher!),
              ),
            ),
          ),
        ],
        for (final notice in notices)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              notice,
              style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink2),
            ),
          ),
      ],
    );
  }

  static _GrepRow? _parseGrepRow(String line) {
    final match = _matchRow.firstMatch(line);
    if (match != null) {
      return _GrepRow(
        match.group(1)!,
        int.parse(match.group(2)!),
        match.group(3)!,
        match: true,
      );
    }
    final context = _contextRow.firstMatch(line);
    if (context != null) {
      return _GrepRow(
        context.group(1)!,
        int.parse(context.group(2)!),
        context.group(3)!,
        match: false,
      );
    }
    return null;
  }

  /// 命中区间查找：优先按 ripgrep 同义正则匹配，语法不兼容时退回字面量查找。
  Iterable<(int, int)> Function(String) _matcher() {
    if (pattern.isEmpty) return (_) => const [];
    RegExp? regex;
    if (!literal) {
      try {
        regex = RegExp(pattern, caseSensitive: !ignoreCase, unicode: true);
      } on FormatException {
        regex = null;
      }
    }
    regex ??= RegExp(RegExp.escape(pattern), caseSensitive: !ignoreCase);
    final compiled = regex;
    return (text) => compiled
        .allMatches(text)
        .where((m) => m.end > m.start)
        .map((m) => (m.start, m.end));
  }
}

/// 单个文件的 grep 结果：文件名栏 + 行号列 + 着色代码行。
class _GrepFileBlock extends StatelessWidget {
  const _GrepFileBlock({required this.file, required this.matcher});

  final _GrepFile file;
  final Iterable<(int, int)> Function(String) matcher;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final style = ToolCodeView.codeStyle(qy);
    // 同一文件的结果行整段着色，连续的上下文行能保留跨行词法状态。
    final highlighted = splitTextSpanLines(
      ChatCodeHighlighter.highlight(
        context,
        language: ChatCodeHighlighter.languageForPath(file.path),
        code: file.rows.map((r) => r.text).join('\n'),
        style: style,
      ),
    );
    final hitStyle = TextStyle(
      backgroundColor: qy.halo,
      color: qy.accent,
      fontWeight: FontWeight.w600,
    );
    final matchCount = file.rows.where((r) => r.match).length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Row(
              children: [
                Icon(LucideIcons.fileCode, size: 13, color: qy.ink2),
                const SizedBox(width: 6),
                Expanded(child: _PathLabel(path: file.path)),
                const SizedBox(width: 8),
                Text(
                  '$matchCount',
                  style: QiaoyueTypography.mono(
                    fontSize: 11,
                    height: 16,
                    color: qy.ink2,
                  ),
                ),
              ],
            ),
          ),
          for (var i = 0; i < file.rows.length; i++)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectionContainer.disabled(
                  child: SizedBox(
                    width: 34,
                    child: Text(
                      '${file.rows[i].line}',
                      textAlign: TextAlign.right,
                      strutStyle: ToolCodeView.strut,
                      style: style.copyWith(
                        color: file.rows[i].match
                            ? qy.ink2
                            : qy.ink2.withValues(alpha: 0.55),
                        fontFeatures: QiaoyueTypography.tabularFeatures,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      style: style,
                      children: file.rows[i].match
                          ? overlayTextRanges(
                              i < highlighted.length
                                  ? highlighted[i]
                                  : [TextSpan(text: file.rows[i].text)],
                              matcher(file.rows[i].text),
                              hitStyle,
                            )
                          : (i < highlighted.length
                                ? highlighted[i]
                                : [TextSpan(text: file.rows[i].text)]),
                    ),
                    strutStyle: ToolCodeView.strut,
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

/// find 结果行：目录退后、文件名强调。
class _PathRow extends StatelessWidget {
  const _PathRow({required this.path});

  final String path;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final directory = path.endsWith('/');
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: Row(
        children: [
          Icon(
            directory ? LucideIcons.folder : LucideIcons.file,
            size: 13,
            color: qy.ink2,
          ),
          const SizedBox(width: 6),
          Expanded(child: _PathLabel(path: path)),
        ],
      ),
    );
  }
}

class _PathLabel extends StatelessWidget {
  const _PathLabel({required this.path});

  final String path;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final trimmed = path.endsWith('/') && path.length > 1
        ? path.substring(0, path.length - 1)
        : path;
    final slash = trimmed.lastIndexOf('/');
    final directory = slash < 0 ? '' : path.substring(0, slash + 1);
    final name = path.substring(directory.length);
    return Text.rich(
      TextSpan(
        children: [
          if (directory.isNotEmpty)
            TextSpan(
              text: directory,
              style: TextStyle(color: qy.ink2),
            ),
          TextSpan(
            text: name,
            style: TextStyle(color: qy.ink3, fontWeight: FontWeight.w600),
          ),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: QiaoyueTypography.mono(fontSize: 11.5, height: 16),
    );
  }
}

/// 在已着色的单行片段上叠加区间样式（命中高亮），按区间边界切分片段。
///
/// [ranges] 为按原文偏移的半开区间，可乱序、可重叠；区间外片段原样保留。
List<TextSpan> overlayTextRanges(
  List<TextSpan> spans,
  Iterable<(int, int)> ranges,
  TextStyle overlay,
) {
  final sorted = ranges.toList()..sort((a, b) => a.$1.compareTo(b.$1));
  if (sorted.isEmpty) return spans;
  bool inRange(int offset) {
    for (final (start, end) in sorted) {
      if (offset < start) return false;
      if (offset < end) return true;
    }
    return false;
  }

  final boundaries = <int>{
    for (final (s, e) in sorted) ...[s, e],
  };
  final result = <TextSpan>[];
  var offset = 0;
  for (final span in spans) {
    final text = span.text ?? '';
    var segmentStart = 0;
    for (var i = 1; i <= text.length; i++) {
      if (i < text.length && !boundaries.contains(offset + i)) continue;
      final piece = text.substring(segmentStart, i);
      final highlighted = inRange(offset + segmentStart);
      result.add(
        TextSpan(
          text: piece,
          style: highlighted
              ? (span.style?.merge(overlay) ?? overlay)
              : span.style,
        ),
      );
      segmentStart = i;
    }
    offset += text.length;
  }
  return result;
}
