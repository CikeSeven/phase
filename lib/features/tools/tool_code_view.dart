import 'package:flutter/material.dart';
import 'package:gpt_markdown/gpt_markdown.dart';

import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/highlighted_code_text.dart';
import '../chat/chat_code_highlighter.dart';
import '../chat/chat_markdown_scroll_view.dart';

/// 工具面板内的只读代码视图：可选行号列 + 「墨韵」语法着色 + 横向滚动。
///
/// 输入：[code] 原文、[language] 高亮语言（`null` 时按内容启发式识别，
/// 识别不到则保持纯文本）、[startLine] 首行行号（`null` 不显示行号列）。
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
    super.key,
  });

  static const double fontSize = 12;
  static const double lineHeight = 19;

  final String code;
  final String? language;
  final int? startLine;
  final Key? textKey;
  final EdgeInsets padding;

  /// 流式预览等逐帧变化的文本传 false，避免挤占共享的高亮缓存。
  final bool cache;

  static TextStyle codeStyle(QiaoyueColors qy) => TextStyle(
    fontFamily: kGptMarkdownMonoFontFamily,
    package: kGptMarkdownFontPackage,
    fontFamilyFallback: QiaoyueTypography.monoFallback,
    fontSize: fontSize,
    height: lineHeight / fontSize,
    color: qy.ink,
  );

  static const strut = StrutStyle(
    fontFamily: kGptMarkdownMonoFontFamily,
    package: kGptMarkdownFontPackage,
    fontFamilyFallback: QiaoyueTypography.monoFallback,
    fontSize: fontSize,
    height: lineHeight / fontSize,
    forceStrutHeight: true,
  );

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final style = codeStyle(qy);
    final span = ChatCodeHighlighter.highlight(
      context,
      language: language,
      code: code,
      style: style,
      cache: cache,
    );
    final first = startLine;
    return ChatMarkdownScrollView(
      padding: padding,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (first != null)
            SelectionContainer.disabled(
              child: Padding(
                padding: const EdgeInsets.only(right: 12),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: 22),
                  child: Text(
                    _lineNumbers(first, _countLines(code)),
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
            code,
            key: textKey,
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

  static String _lineNumbers(int first, int count) {
    final buffer = StringBuffer();
    for (var i = 0; i < count; i++) {
      if (i > 0) buffer.write('\n');
      buffer.write(first + i);
    }
    return buffer.toString();
  }
}
