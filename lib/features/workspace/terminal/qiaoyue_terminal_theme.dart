import 'package:flutter/material.dart';
import 'package:xterm2/xterm.dart';

import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/theme/qiaoyue_syntax.dart';

/// 基于巧月 `QiaoyueColors` 与「墨韵」终端色板构建交互式终端配色。
///
/// 遵循 `DESIGN.md §2`：终端在浅深模式下均为深色底（`qy.term`），
/// 16 色 ANSI 调色板取自矿植颜料体系，保证在 `#22201C` / `#0F0D0A` 上清晰可读。
TerminalTheme qiaoyueTerminalTheme(QiaoyueColors qy) {
  const syntax = QiaoyueSyntaxPalette.terminal;
  return TerminalTheme(
    cursor: qy.termPrompt,
    selection: qy.termPrompt.withValues(alpha: 0.34),
    foreground: qy.termInk,
    background: qy.term,
    black: qy.termLine,
    red: qy.termPrompt,
    green: syntax.string,
    yellow: syntax.number,
    blue: syntax.keyword,
    magenta: syntax.function,
    cyan: syntax.type,
    white: qy.termInk,
    brightBlack: qy.termDim,
    brightRed: syntax.deletion,
    brightGreen: syntax.addition,
    brightYellow: syntax.command,
    brightBlue: const Color(0xFFB3C6EC),
    brightMagenta: const Color(0xFFD5BEEC),
    brightCyan: const Color(0xFFA7D5CE),
    brightWhite: const Color(0xFFFFFCF6),
    searchHitBackground: QiaoyueColors.light.halo,
    searchHitBackgroundCurrent: qy.termPrompt,
    searchHitForeground: qy.term,
  );
}
