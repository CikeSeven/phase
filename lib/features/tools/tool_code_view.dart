import 'package:flutter/material.dart';

import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/highlighted_code_text.dart';
import '../../../core/widgets/nested_scroll_handoff.dart';
import '../chat/chat_code_highlighter.dart';
import '../chat/chat_markdown_scroll_view.dart';

/// 工具面板内的只读代码视图：可选行号列 + 「墨韵」语法着色 + 横向滚动。
///
/// 输入：[code] 原文、[language] 高亮语言（`null` 时按内容启发式识别，
/// 识别不到则保持纯文本）、[startLine] 首行行号（`null` 不显示行号列）、
/// [previewMode] 滚动窗口尾部预览开关（仅截取末尾 20 行）与 [virtualizedHeight]（超过 120 行时启用 40 行分块虚拟化）。
/// 输出：行号列不参与选区；代码列不折行，超宽时在自身区域横滚，
/// 两列共用强制行高，保证含中日韩字符的行与行号严格对齐。
/// [textKey] 挂在代码文本上，供测试与外层定位。
class ToolCodeView extends StatelessWidget {
  const ToolCodeView({
    required this.code,
    this.language,
    this.startLine,
    this.textKey,
    this.padding = const EdgeInsets.all(12),
    this.cache = true,
    this.previewMode = false,
    this.virtualizedHeight,
    this.verticalController,
    this.scrollKey,
    this.scrollable = true,
    this.onScrollNotification,
    super.key,
  });

  static const double fontSize = 12;
  static const double lineHeight = 19;
  static const int _previewTailLines = 20;
  static const int _virtualLineThreshold = 120;
  static const int _virtualChunkLines = 40;

  final String code;
  final String? language;
  final int? startLine;
  final Key? textKey;
  final EdgeInsets padding;

  /// 流式预览等逐帧变化的文本传 false，避免挤占共享的高亮缓存。
  final bool cache;

  /// 滚动窗口紧凑预览模式：仅构建末尾 20 行，避免 2,000 行读取结果拖慢流式帧率。
  final bool previewMode;

  /// 非空且总行数超过 120 行时，按 40 行分块走固定高度 `ListView.builder` 虚拟化渲染。
  final double? virtualizedHeight;
  final ScrollController? verticalController;
  final Key? scrollKey;
  final bool scrollable;
  final bool Function(ScrollNotification notification)? onScrollNotification;

  static TextStyle codeStyle(QiaoyueColors qy) => TextStyle(
    fontFamily: 'monospace',
    fontFamilyFallback: QiaoyueTypography.monoFallback,
    fontSize: fontSize,
    height: lineHeight / fontSize,
    color: qy.ink,
  );

  static const strut = StrutStyle(
    fontFamily: 'monospace',
    fontFamilyFallback: QiaoyueTypography.monoFallback,
    fontSize: fontSize,
    height: lineHeight / fontSize,
    forceStrutHeight: true,
  );

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final style = codeStyle(qy);
    final totalLines = _countLines(code);

    if (previewMode && totalLines > _previewTailLines) {
      final (:sliced, :skippedLines) = _sliceTailLines(code, _previewTailLines);
      final first = startLine == null ? null : startLine! + skippedLines;
      return _buildSingleBlock(
        context,
        qy: qy,
        style: style,
        blockCode: sliced,
        firstLine: first,
        lineCount: totalLines - skippedLines,
        highlight: true,
        blockKey: textKey,
        blockPadding: padding,
      );
    }

    if (!previewMode &&
        virtualizedHeight != null &&
        totalLines > _virtualLineThreshold) {
      final chunks = _splitLineChunks(code, _virtualChunkLines);
      return LayoutBuilder(
        builder: (context, constraints) {
          final height = constraints.hasBoundedHeight
              ? constraints.maxHeight
              : virtualizedHeight!;
          return SizedBox(
            height: height,
            child: NestedScrollArea.builder(
              controller: verticalController,
              scrollable: scrollable,
              onScrollNotification: onScrollNotification,
              builder: (context, controller, physics) => ListView.builder(
                key: scrollKey,
                controller: controller,
                primary: false,
                physics: physics,
                addAutomaticKeepAlives: false,
                padding: padding,
                itemCount: chunks.length,
                itemBuilder: (context, index) {
                  final chunk = chunks[index];
                  final first = startLine == null
                      ? null
                      : startLine! + chunk.startLineOffset;
                  return _buildSingleBlock(
                    context,
                    qy: qy,
                    style: style,
                    blockCode: chunk.text,
                    firstLine: first,
                    lineCount: chunk.lineCount,
                    highlight: false,
                    blockKey: index == 0 ? textKey : null,
                    blockPadding: EdgeInsets.zero,
                  );
                },
              ),
            ),
          );
        },
      );
    }

    return _buildSingleBlock(
      context,
      qy: qy,
      style: style,
      blockCode: code,
      firstLine: startLine,
      lineCount: totalLines,
      highlight: true,
      blockKey: textKey,
      blockPadding: padding,
    );
  }

  Widget _buildSingleBlock(
    BuildContext context, {
    required QiaoyueColors qy,
    required TextStyle style,
    required String blockCode,
    required int? firstLine,
    required int lineCount,
    required bool highlight,
    required Key? blockKey,
    required EdgeInsets blockPadding,
  }) {
    final span = highlight
        ? ChatCodeHighlighter.highlight(
            context,
            language: language,
            code: blockCode,
            style: style,
            cache: cache,
          )
        : TextSpan(text: blockCode, style: style);
    return ChatMarkdownScrollView(
      padding: blockPadding,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (firstLine != null)
            SelectionContainer.disabled(
              child: Padding(
                padding: const EdgeInsets.only(right: 12),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: 22),
                  child: Text(
                    _lineNumbers(firstLine, lineCount),
                    textAlign: TextAlign.right,
                    softWrap: false,
                    strutStyle: strut,
                    style: style.copyWith(
                      color: qy.ink2.withValues(alpha: 0.6),
                      fontFeatures: QiaoyueTypography.tabularFeatures,
                    ),
                  ),
                ),
              ),
            ),
          HighlightedCodeText(
            blockCode,
            key: blockKey,
            style: style,
            softWrap: false,
            strutStyle: strut,
            highlightSpan: span,
          ),
        ],
      ),
    );
  }

  static int _countLines(String text) {
    var count = 1;
    for (var i = 0; i < text.length; i++) {
      if (text.codeUnitAt(i) == 0x0A) count++;
    }
    return count;
  }

  static ({String sliced, int skippedLines}) _sliceTailLines(
    String text,
    int keepLines,
  ) {
    var seen = 0;
    var cut = 0;
    for (var i = text.length - 1; i >= 0; i--) {
      if (text.codeUnitAt(i) == 0x0A) {
        seen++;
        if (seen >= keepLines) {
          cut = i + 1;
          break;
        }
      }
    }
    if (cut == 0) return (sliced: text, skippedLines: 0);
    var skipped = 0;
    for (var i = 0; i < cut; i++) {
      if (text.codeUnitAt(i) == 0x0A) skipped++;
    }
    return (sliced: text.substring(cut), skippedLines: skipped);
  }

  static List<({String text, int startLineOffset, int lineCount})>
  _splitLineChunks(String text, int chunkLines) {
    final chunks = <({String text, int startLineOffset, int lineCount})>[];
    var start = 0;
    var lineOffset = 0;
    var linesInChunk = 0;
    for (var i = 0; i < text.length; i++) {
      if (text.codeUnitAt(i) == 0x0A) {
        linesInChunk++;
        if (linesInChunk >= chunkLines) {
          chunks.add((
            text: text.substring(start, i),
            startLineOffset: lineOffset,
            lineCount: linesInChunk,
          ));
          start = i + 1;
          lineOffset += linesInChunk;
          linesInChunk = 0;
        }
      }
    }
    if (start <= text.length) {
      final tail = text.substring(start);
      chunks.add((
        text: tail,
        startLineOffset: lineOffset,
        lineCount: linesInChunk + 1,
      ));
    }
    return chunks;
  }

  static String _lineNumbers(int first, int count) {
    final buffer = StringBuffer();
    for (var i = 0; i < count; i++) {
      if (i > 0) buffer.write('\n');
      buffer.write(first + i);
    }
    return buffer.toString();
  }
}
