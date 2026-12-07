import 'package:flutter/material.dart';

import '../../../core/theme/qiaoyue_syntax.dart';
import '../chat/chat_code_highlighter.dart';
import 'shell_command_lexer.dart';

/// 把 Shell 命令渲染为「墨韵」配色的 [TextSpan]。
///
/// 输入：命令原文、基础等宽样式（决定字号行高与普通参数颜色）与色板
/// （终端容器默认 [QiaoyueSyntaxPalette.terminal]）。
/// 输出：命令名缃金加粗、选项青碧、字符串竹青、变量藤紫、管道 / 重定向黛蓝、
/// 注释苍灰斜体；带语言的 Here 文档正文转交 [ChatCodeHighlighter] 按代码着色。
/// 超长命令（> [maxChars]）直接返回纯文本，避免阻塞 UI 线程。
abstract final class ShellCommandHighlighter {
  static const int maxChars = 64 * 1024;
  static const int _maxCacheEntries = 48;

  static final _cache = <_ShellSpanKey, TextSpan>{};

  static TextSpan render(
    BuildContext context,
    String command,
    TextStyle base, {
    QiaoyueSyntaxPalette palette = QiaoyueSyntaxPalette.terminal,
  }) {
    if (command.isEmpty || command.length > maxChars) {
      return TextSpan(text: command, style: base);
    }
    final key = _ShellSpanKey(command, palette, base);
    final cached = _cache.remove(key);
    if (cached != null) return _cache[key] = cached;

    final children = <InlineSpan>[];
    for (final token in ShellCommandLexer.tokenize(command)) {
      final text = command.substring(token.start, token.end);
      if (token.kind == ShellTokenKind.heredocBody && token.language != null) {
        children.add(
          ChatCodeHighlighter.highlight(
            context,
            language: token.language,
            code: text,
            style: base,
            palette: palette,
          ),
        );
        continue;
      }
      children.add(TextSpan(text: text, style: _style(token.kind, palette)));
    }
    final span = TextSpan(style: base, children: children);
    _cache[key] = span;
    if (_cache.length > _maxCacheEntries) _cache.remove(_cache.keys.first);
    return span;
  }

  static TextStyle? _style(ShellTokenKind kind, QiaoyueSyntaxPalette p) =>
      switch (kind) {
        ShellTokenKind.plain => null,
        ShellTokenKind.command => TextStyle(
          color: p.command,
          fontWeight: FontWeight.w600,
        ),
        ShellTokenKind.keyword => TextStyle(
          color: p.keyword,
          fontWeight: FontWeight.w600,
        ),
        ShellTokenKind.operator => TextStyle(color: p.keyword),
        ShellTokenKind.option => TextStyle(color: p.type),
        ShellTokenKind.string ||
        ShellTokenKind.heredocBody => TextStyle(color: p.string),
        ShellTokenKind.variable ||
        ShellTokenKind.function => TextStyle(color: p.function),
        ShellTokenKind.number => TextStyle(color: p.number),
        ShellTokenKind.comment => TextStyle(
          color: p.comment,
          fontStyle: FontStyle.italic,
        ),
        ShellTokenKind.punctuation => TextStyle(color: p.punctuation),
        ShellTokenKind.heredocMarker => TextStyle(color: p.meta),
      };
}

class _ShellSpanKey {
  _ShellSpanKey(this.command, this.palette, this.base)
    : hashCode = Object.hash(command, identityHashCode(palette), base);

  final String command;
  final QiaoyueSyntaxPalette palette;
  final TextStyle base;

  @override
  final int hashCode;

  @override
  bool operator ==(Object other) =>
      other is _ShellSpanKey &&
      other.hashCode == hashCode &&
      identical(other.palette, palette) &&
      other.command == command &&
      other.base == base;
}
