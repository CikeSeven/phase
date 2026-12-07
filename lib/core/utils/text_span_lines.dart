import 'package:flutter/painting.dart';

/// 把一棵 [TextSpan] 树展平并按换行切成逐行片段。
///
/// 输入：高亮渲染得到的嵌套 span（父级样式经 [TextStyle.merge] 下沉到叶子），
/// 可选 [base] 作为根样式的继承起点。
/// 输出：行数等于原文 `'\n'` 数 + 1；空行对应空列表。
/// 用途：Diff 等场景需要先按整段源码着色（保留跨行注释 / 字符串的词法上下文），
/// 再逐行重新组装到带符号列或底色的行容器中。
List<List<TextSpan>> splitTextSpanLines(InlineSpan root, {TextStyle? base}) {
  final lines = <List<TextSpan>>[<TextSpan>[]];

  void visit(InlineSpan span, TextStyle? inherited) {
    if (span is! TextSpan) return;
    final own = span.style;
    final style = inherited == null
        ? own
        : own == null
        ? inherited
        : inherited.merge(own);
    final text = span.text;
    if (text != null && text.isNotEmpty) {
      var start = 0;
      while (true) {
        final newline = text.indexOf('\n', start);
        final end = newline < 0 ? text.length : newline;
        if (end > start) {
          lines.last.add(
            TextSpan(text: text.substring(start, end), style: style),
          );
        }
        if (newline < 0) break;
        lines.add(<TextSpan>[]);
        start = newline + 1;
      }
    }
    final children = span.children;
    if (children != null) {
      for (final child in children) {
        visit(child, style);
      }
    }
  }

  visit(root, base);
  return lines;
}
