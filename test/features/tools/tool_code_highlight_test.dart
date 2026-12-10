import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/theme/qiaoyue_colors.dart';
import 'package:phase/core/theme/qiaoyue_syntax.dart';
import 'package:phase/core/widgets/highlighted_code_text.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/features/chat/chat_code_highlighter.dart';
import 'package:phase/features/tools/tool_card.dart';
import 'package:phase/features/tools/tool_search_panel.dart';
import 'package:phase/core/widgets/icons/icons.dart';

import '../../support/qiaoyue_icon_finders.dart';

ToolCallRecord record(
  String toolName,
  Map<String, dynamic> arguments,
  String result, {
  ToolCallStatus status = ToolCallStatus.succeeded,
  String? id,
}) => ToolCallRecord(
  id: id ?? 'tool-$toolName',
  runId: 'run-1',
  assistantMessageId: 'msg-1',
  toolName: toolName,
  arguments: arguments,
  channel: ExecutionChannel.app,
  defaultPolicy: ToolPolicy.ask,
  status: status,
  result: result,
  createdAt: DateTime(2026, 10, 7),
);

Widget harness(Widget child, {bool dark = false}) => MaterialApp(
  theme: dark ? AppTheme.dark() : AppTheme.light(),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: true),
    child: child!,
  ),
  home: Scaffold(
    body: ListView(padding: const EdgeInsets.all(16), children: [child]),
  ),
);

Future<void> pumpExpanded(WidgetTester tester, ToolCallRecord r) async {
  await tester.pumpWidget(harness(ToolCard(record: r)));
  await tester.pump();
  await tester.tap(find.byKey(ValueKey('tool-toggle-${r.id}')));
  await tester.pumpAndSettle();
}

Iterable<TextSpan> leaves(InlineSpan span) sync* {
  if (span is! TextSpan) return;
  if (span.text != null && span.text!.isNotEmpty) yield span;
  for (final child in span.children ?? const <InlineSpan>[]) {
    yield* leaves(child);
  }
}

TextSpan leaf(InlineSpan root, String text) =>
    leaves(root).firstWhere((s) => s.text == text);

void main() {
  const terminal = QiaoyueSyntaxPalette.terminal;

  testWidgets('终端输入命令按墨韵终端色板着色：命令名、选项、管道与变量各自取色', (tester) async {
    final r = record('shell', {
      'command': r'flutter test --name smoke | tee "$LOG"',
    }, jsonEncode({'stdout': 'ok\n', 'stderr': '', 'exitCode': 0}));
    await pumpExpanded(tester, r);

    final input = tester.widget<Text>(
      find.byKey(ValueKey('tool-arguments-${r.id}')),
    );
    final span = input.textSpan!;
    expect(span.toPlainText(), r'$ flutter test --name smoke | tee "$LOG"');
    expect(leaf(span, 'flutter').style?.color, terminal.command);
    expect(leaf(span, 'flutter').style?.fontWeight, FontWeight.w600);
    expect(leaf(span, '--name').style?.color, terminal.type);
    expect(leaf(span, '|').style?.color, terminal.keyword);
    expect(leaf(span, r'$LOG').style?.color, terminal.function);
    expect(tester.takeException(), isNull);
  });

  testWidgets('已结束的结构化输出着色，失败输出保持赭色纯文本', (tester) async {
    final ok = record('shell', {
      'command': 'cat package.json',
    }, jsonEncode({'stdout': '{\n  "name": "phase"\n}\n', 'stderr': ''}));
    await pumpExpanded(tester, ok);
    final output = tester.widget<HighlightedCodeText>(
      find.byKey(ValueKey('tool-result-${ok.id}')),
    );
    expect(leaf(output.highlightSpan, '"phase"').style?.color, terminal.string);

    final failed = record(
      'shell',
      {'command': 'cat missing.json'},
      jsonEncode({
        'stdout': '{"error": "missing"}',
        'stderr': '',
        'exitCode': 1,
      }),
      status: ToolCallStatus.failed,
      id: 'tool-shell-failed',
    );
    await pumpExpanded(tester, failed);
    final failedOutput = tester.widget<Text>(
      find.byKey(ValueKey('tool-result-${failed.id}')),
    );
    expect(failedOutput, isNot(isA<HighlightedCodeText>()));
    expect(failedOutput.style?.color, QiaoyueColors.dark.err);
  });

  testWidgets('read_file 页脚折算为顶栏行范围，行号从实际首行开始', (tester) async {
    final r = record('read_file', {
      'path': 'lib/app.py',
      'offset': 12,
    }, 'import os\nprint(os.name)\n\n[第 12–13 行；继续读取：offset=14]');
    await pumpExpanded(tester, r);

    expect(find.text('12–13 行 · 未完'), findsOneWidget);
    expect(find.text('12\n13'), findsOneWidget);
    final code = tester.widget<HighlightedCodeText>(
      find.byKey(ValueKey('tool-result-${r.id}')),
    );
    expect(code.data, 'import os\nprint(os.name)');
    expect(
      leaf(code.highlightSpan, 'import').style?.color,
      QiaoyueSyntaxPalette.light.keyword,
    );
  });

  testWidgets('read_file 无页脚时整段视为正文，空文件显示占位', (tester) async {
    final empty = record('read_file', {
      'path': 'empty.txt',
    }, '\n\n[第 1–0 行；已到结尾]');
    await pumpExpanded(tester, empty);
    expect(find.text('（空文件）'), findsOneWidget);
    expect(find.textContaining('行 ·'), findsNothing);
  });

  testWidgets('grep 结果按文件分组，代码着色后叠加命中高亮，上下文行不高亮', (tester) async {
    final r = record(
      'grep',
      {'pattern': r'jump\w+', 'path': 'lib'},
      'a/list.dart:42:   c.jumpTo(0);\n'
          'a/list.dart-43-   return jumpy;\n'
          'b/scroll.dart:9: void jumpTo() {}\n'
          '\n[已达到 100 处匹配；增大 limit 或缩小搜索范围]',
    );
    await pumpExpanded(tester, r);

    expect(find.text('lib · 2 处匹配'), findsOneWidget);
    expect(find.byQiaoyueIcon(QiaoyueIcons.fileCode), findsNWidgets(2));
    expect(find.textContaining('已达到 100 处匹配'), findsOneWidget);

    final qy = QiaoyueColors.light;
    final rows = tester
        .widgetList<Text>(find.byType(Text))
        .where((t) => t.textSpan != null)
        .map((t) => t.textSpan!)
        .toList();
    final matchRow = rows.firstWhere(
      (s) => s.toPlainText() == '  c.jumpTo(0);',
    );
    expect(leaf(matchRow, 'jumpTo').style?.backgroundColor, qy.halo);
    expect(leaf(matchRow, '0').style?.color, QiaoyueSyntaxPalette.light.number);
    final contextRow = rows.firstWhere(
      (s) => s.toPlainText() == '  return jumpy;',
    );
    expect(
      leaves(contextRow).every((s) => s.style?.backgroundColor == null),
      isTrue,
    );
  });

  test('按路径推断高亮语言，纯文本扩展名不强行着色', () {
    expect(ChatCodeHighlighter.languageForPath('lib/main.dart'), 'dart');
    expect(ChatCodeHighlighter.languageForPath('src/App.TSX'), 'tsx');
    expect(ChatCodeHighlighter.languageForPath('Dockerfile'), 'dockerfile');
    expect(ChatCodeHighlighter.languageForPath('.env.local'), 'bash');
    expect(ChatCodeHighlighter.languageForPath('Cargo.toml'), 'toml');
    expect(ChatCodeHighlighter.languageForPath('notes.txt'), isNull);
    expect(ChatCodeHighlighter.languageForPath('LICENSE'), isNull);
  });

  test('命中区间叠加只切分命中边界，保留其余片段样式', () {
    const keyword = TextStyle(color: Color(0xFF0000FF));
    final result = overlayTextRanges(
      const [TextSpan(text: 'final x', style: keyword), TextSpan(text: '=1')],
      const [(4, 9)],
      const TextStyle(backgroundColor: Color(0xFFFFEEEE)),
    );
    expect(result.map((s) => s.text), ['fina', 'l x', '=1']);
    expect(result[0].style, keyword);
    expect(result[1].style?.color, keyword.color);
    expect(result[1].style?.backgroundColor, const Color(0xFFFFEEEE));
    expect(result[2].style?.backgroundColor, const Color(0xFFFFEEEE));
  });
}
