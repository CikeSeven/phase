import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/qiaoyue_colors.dart';
import 'package:phase/core/theme/qiaoyue_syntax.dart';
import 'package:phase/core/utils/text_span_lines.dart';

double contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final (hi, lo) = la > lb ? (la, lb) : (lb, la);
  return (hi + 0.05) / (lo + 0.05);
}

Map<String, Color> tokens(QiaoyueSyntaxPalette p) => {
  'keyword': p.keyword,
  'function': p.function,
  'type': p.type,
  'string': p.string,
  'number': p.number,
  'command': p.command,
  'meta': p.meta,
  'comment': p.comment,
  'punctuation': p.punctuation,
  'addition': p.addition,
  'deletion': p.deletion,
};

void main() {
  test('墨韵词元在所有承载底色上对比度不低于 4.5:1', () {
    const light = QiaoyueColors.light;
    const dark = QiaoyueColors.dark;
    final cases = <(String, QiaoyueSyntaxPalette, Map<String, Color>)>[
      (
        'light',
        QiaoyueSyntaxPalette.light,
        {
          'code': light.code,
          'surface': light.surface,
          'addBg': light.addBg,
          'errBg': light.errBg,
        },
      ),
      (
        'dark',
        QiaoyueSyntaxPalette.dark,
        {
          'code': dark.code,
          'surface': dark.surface,
          'addBg': dark.addBg,
          'errBg': dark.errBg,
        },
      ),
      (
        'terminal',
        QiaoyueSyntaxPalette.terminal,
        {'term(light)': light.term, 'term(dark)': dark.term},
      ),
    ];
    for (final (name, palette, backgrounds) in cases) {
      for (final token in tokens(palette).entries) {
        for (final bg in backgrounds.entries) {
          expect(
            contrast(token.value, bg.value),
            greaterThanOrEqualTo(4.5),
            reason: '$name ${token.key} on ${bg.key}',
          );
        }
      }
    }
  });

  test('词法着色避开茜色强调与赭色错误，不与状态语义混淆', () {
    for (final (palette, qy) in [
      (QiaoyueSyntaxPalette.light, QiaoyueColors.light),
      (QiaoyueSyntaxPalette.dark, QiaoyueColors.dark),
    ]) {
      final reserved = {qy.accent, qy.err, qy.termPrompt};
      // addition / deletion 是 diff 语言的增删语义，按规范沿用苔 / 赭，不在此列。
      final lexical = tokens(palette)
        ..remove('addition')
        ..remove('deletion');
      for (final color in lexical.values) {
        expect(reserved, isNot(contains(color)));
      }
    }
  });

  test('highlight.js 作用域表覆盖常用词元并按明暗取色板', () {
    final theme = QiaoyueSyntaxPalette.light.buildHighlightTheme();
    expect(theme['keyword']!.color, QiaoyueSyntaxPalette.light.keyword);
    expect(theme['string']!.color, QiaoyueSyntaxPalette.light.string);
    expect(theme['attr']!.color, QiaoyueSyntaxPalette.light.type);
    expect(theme['comment']!.fontStyle, FontStyle.italic);
    expect(
      QiaoyueSyntaxPalette.forBrightness(Brightness.dark),
      same(QiaoyueSyntaxPalette.dark),
    );
  });

  test('splitTextSpanLines 下沉父级样式并按换行切分，空行保留为空列表', () {
    const base = TextStyle(fontSize: 12);
    const red = TextStyle(color: Color(0xFFFF0000));
    final lines = splitTextSpanLines(
      const TextSpan(
        style: base,
        children: [
          TextSpan(text: 'a\n'),
          TextSpan(text: 'b\n\nc', style: red),
        ],
      ),
    );
    expect(lines.length, 4);
    expect(lines[0].single.text, 'a');
    expect(lines[0].single.style, base);
    expect(lines[1].single.text, 'b');
    expect(lines[1].single.style, base.merge(red));
    expect(lines[2], isEmpty);
    expect(lines[3].single.text, 'c');
    expect(splitTextSpanLines(const TextSpan(text: '')), [isEmpty]);
  });
}
