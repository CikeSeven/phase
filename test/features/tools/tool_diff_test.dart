import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/qiaoyue_syntax.dart';
import 'package:phase/core/widgets/highlighted_code_text.dart';
import 'package:phase/features/tools/tool_diff.dart';
import 'package:phase/features/tools/tool_diff_view.dart';

void main() {
  test('编辑 diff 对齐上下文、删除和新增，而非重复整段旧新文本', () {
    final diff = toolEditDiff([
      {'oldText': 'first\nold\nlast\n', 'newText': 'first\nnew\nlast\n'},
    ]);
    expect(diff.map((l) => (l.kind, l.text)), [
      (ToolDiffKind.context, 'first\n'),
      (ToolDiffKind.removed, 'old\n'),
      (ToolDiffKind.added, 'new\n'),
      (ToolDiffKind.context, 'last\n'),
    ]);
  });

  for (final (before, after) in [
    ('a\na\nb\n', 'a\nb\na\n'),
    ('a\nb\nc\n', 'a\nx\nb\ny\nc\n'),
    ('一\n二\n三', '一\n三'),
    ('', '新增\n'),
    ('删除\n', ''),
    ('空行\n\n', '空行\n'),
    ('final', 'final\n'),
    ('same\n', 'same\n'),
    ('原文\n' * 600, '新文\n' * 600),
  ]) {
    test('diff 保留完整两侧内容（${before.length}/${after.length}）', () {
      final diff = toolEditDiff([
        {'oldText': before, 'newText': after},
      ]);
      expect(
        diff
            .where((l) => l.kind != ToolDiffKind.added)
            .map((l) => l.text)
            .join(),
        before,
      );
      expect(
        diff
            .where((l) => l.kind != ToolDiffKind.removed)
            .map((l) => l.text)
            .join(),
        after,
      );
    });
  }

  test('新建内容全为新增，空内容不伪造一行', () {
    final diff = toolWriteDiff('第一行\n\n第三行\n');
    expect(diff.map((l) => (l.kind, l.text)), [
      (ToolDiffKind.added, '第一行\n'),
      (ToolDiffKind.added, '\n'),
      (ToolDiffKind.added, '第三行\n'),
    ]);
    expect(toolWriteDiff(''), isEmpty);
  });

  Iterable<TextSpan> leaves(InlineSpan span) sync* {
    if (span is! TextSpan) return;
    if (span.text != null && span.text!.isNotEmpty) yield span;
    for (final child in span.children ?? const <InlineSpan>[]) {
      yield* leaves(child);
    }
  }

  HighlightedCodeText groupCode(WidgetTester tester, String groupKey) =>
      tester.widget<HighlightedCodeText>(
        find.descendant(
          of: find.byKey(ValueKey(groupKey)),
          matching: find.byType(HighlightedCodeText),
        ),
      );

  testWidgets('ToolDiffView 按语言为上下文、删除与新增行统一着色，符号列承担增删语义', (tester) async {
    final diff = toolEditDiff([
      {
        'oldText': 'class Foo {\n  final int x = 1;\n}\n',
        'newText': 'class Foo {\n  final int x = 2;\n}\n',
      },
    ]);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ToolDiffView(lines: diff, language: 'dart'),
        ),
      ),
    );

    const palette = QiaoyueSyntaxPalette.light;
    final context = groupCode(tester, 'diff-context-0');
    expect(context.data, 'class Foo {');
    expect(
      leaves(context.highlightSpan)
          .any((s) => s.style?.color == palette.keyword),
      isTrue,
    );

    final removed = groupCode(tester, 'diff-removed-1');
    final added = groupCode(tester, 'diff-added-2');
    expect(removed.data, '  final int x = 1;');
    expect(added.data, '  final int x = 2;');
    // 增删行同样按语法着色：数字字面量取琥珀色，而非整行统一的增删前景色。
    for (final (widget, literal) in [(removed, '1'), (added, '2')]) {
      final number = leaves(widget.highlightSpan)
          .singleWhere((s) => s.text == literal);
      expect(number.style?.color, palette.number);
    }
    expect(find.text('+'), findsOneWidget);
    expect(find.text('−'), findsOneWidget);
  });

  testWidgets('整文件写入显示新文件行号，缺少末尾换行时追加附注行', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ToolDiffView(
            lines: toolWriteDiff('a: 1\nb: 2'),
            language: 'yaml',
            showLineNumbers: true,
          ),
        ),
      ),
    );
    expect(find.text('1\n2\n'), findsOneWidget);
    expect(groupCode(tester, 'diff-added-0').data, 'a: 1\nb: 2\n\\ 无末尾换行');
    expect(tester.takeException(), isNull);
  });

  testWidgets('无法识别语言时同组行合并为单个纯文本片段，不逐行着色', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ToolDiffView(lines: toolWriteDiff('第一行\n第二行\n第三行\n')),
        ),
      ),
    );
    final added = groupCode(tester, 'diff-added-0');
    expect(added.data, '第一行\n第二行\n第三行');
    final plain = leaves(added.highlightSpan).toList();
    expect(plain, hasLength(1));
    expect(plain.single.text, '第一行\n第二行\n第三行');
    expect(plain.single.style, isNull);
  });
}
