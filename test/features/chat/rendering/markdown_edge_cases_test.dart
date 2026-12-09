import 'package:flutter/material.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/native/phase_core.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/features/chat/chat_markdown.dart';
import 'package:phase/features/chat/rendering/block_ir.dart';

Widget _wrap(
  Widget child, {
  Brightness brightness = Brightness.light,
  Size size = const Size(360, 780),
  double textScale = 1.0,
}) {
  return MaterialApp(
    theme: brightness == Brightness.dark ? AppTheme.dark() : AppTheme.light(),
    home: MediaQuery(
      data: MediaQueryData(
        size: size,
        textScaler: TextScaler.linear(textScale),
      ),
      child: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: child,
        ),
      ),
    ),
  );
}

void main() {
  group('GFM Table Edge-Case Torture Matrix', () {
    test('handles all real-world LLM table variations and separator typos', () {
      const cases = <String, ({int cols, int rows})>{
        'double-pipe middle': (cols: 3, rows: 4),
        'leading/trailing double pipes': (cols: 2, rows: 2),
        'no outer pipes': (cols: 3, rows: 2),
        'single-dash separator': (cols: 3, rows: 1),
        'header wider than separator': (cols: 4, rows: 1),
        'unequal body row lengths': (cols: 3, rows: 3),
      };

      const docs = <String, String>{
        'double-pipe middle': '''
| 模块 | 状态 | 变化 |
|:---|:---:||---:|
| Dart 客户端 | 已验收 | -38.4% |
| Swift 客户端 | 已验收 | -29.1% |
| Rust 网关 | 灰度中 | -21.7% |
| SQL 查询层 | 待评审 | -12.3% |
''',
        'leading/trailing double pipes': '''
| A | B |
||---|---|||
| 1 | 2 |
| 3 | 4 |
''',
        'no outer pipes': '''
名称 | 分数 | 结论
:--- | :---: | ---:
Rust | 99 | 优秀
Dart | 95 | 良好
''',
        'single-dash separator': '''
| X | Y | Z |
|-|-|-|
| a | b | c |
''',
        'header wider than separator': '''
| C1 | C2 | C3 | C4 |
|---|---|---|
| 1 | 2 | 3 | 4 |
''',
        'unequal body row lengths': '''
| A | B | C |
|---|---|---|
| only-one |
| | empty-first-and-last | |
| 1 | 2 | 3 | extra-ignored |
''',
      };

      for (final entry in cases.entries) {
        final blocks = PhaseCore.doc.parseFullSync(docs[entry.key]!);
        expect(blocks, hasLength(1), reason: 'Case "${entry.key}" block count');
        final table = blocks.single.payload as TableBlockPayload;
        expect(
          table.colCount,
          entry.value.cols,
          reason: 'Case "${entry.key}" colCount',
        );
        expect(
          table.rows.length,
          entry.value.rows,
          reason: 'Case "${entry.key}" rows',
        );
      }
    });

    test('preserves pipes inside single/double backtick code, escaped pipes, and inline math without corrupting price columns', () {
      const trickyTable = r'''
| 场景 | 内容 | 费用 |
|:---|:---:|---:|
| 单反引号 | `a | b` | $100 |
| 双反引号 | ``x | y | z`` | $200 |
| 行内公式 | $|x| + |y|$ | $300 |
| 双美元公式 | $$P(A|B)$$ | $400 |
| 转义竖线 | foo \| bar | $500 |
## 紧接无空行标题 | 含竖线
> 紧接引用 | 含竖线
''';
      final blocks = PhaseCore.doc.parseFullSync(trickyTable);
      expect(blocks, hasLength(3));
      final table = blocks[0].payload as TableBlockPayload;
      expect(table.colCount, 3);
      expect(table.rows, hasLength(5));
      expect(table.rows[0][1].text, '`a | b`');
      expect(table.rows[0][2].text, r'$100');
      expect(table.rows[1][1].text, '``x | y | z``');
      expect(table.rows[1][2].text, r'$200');
      expect(table.rows[2][1].text, r'$|x| + |y|$');
      expect(table.rows[2][2].text, r'$300');
      expect(table.rows[3][1].text, r'$$P(A|B)$$');
      expect(table.rows[3][2].text, r'$400');
      expect(table.rows[4][1].text, 'foo | bar');
      expect(table.rows[4][2].text, r'$500');
      expect(blocks[1].payload, isA<HeadingBlockPayload>());
      expect(blocks[2].payload, isA<BlockQuotePayload>());
    });

    testWidgets(
      'ultra-wide 16-column and 80-row tables render cleanly at 360px & 2.0x textScale in Light & Dark',
      (tester) async {
        final header = '| ${List.generate(16, (c) => '列$c').join(' | ')} |';
        final sep = '|${List.generate(16, (_) => ':---:').join('|')}|';
        final body = List.generate(
          80,
          (r) => '| ${List.generate(16, (c) => 'R${r}C$c').join(' | ')} |',
        ).join('\n');
        final hugeTable = '$header\n$sep\n$body\n';

        for (final brightness in [Brightness.light, Brightness.dark]) {
          await tester.pumpWidget(
            _wrap(
              ChatMarkdown(text: hugeTable),
              brightness: brightness,
              textScale: 2.0,
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.text('表格 · 80 行 × 16 列'), findsOneWidget);
        }
      },
    );
  });

  group('Inline Delimiter, Math, Price, CJK & URL Boundary Matrix', () {
    test('spaced operators (2 * 3, a == b, ** space) never poison later italic/mark/bold spans', () {
      const text =
          '计算 2 * 3 = 6，后方 *斜体* 有效；条件 x == y 时，==重点高亮== 有效；** 空格不加粗，后方 **「中文粗体」** 与 ***粗斜体*** 均有效。';
      final blocks = PhaseCore.doc.parseFullSync(text);
      expect(blocks, hasLength(1));
      final inlines = (blocks.single.payload as ParagraphBlockPayload).inlines
          .whereType<StyledInlineIR>()
          .toList();
      expect(
        inlines.any(
          (s) =>
              s.text == '斜体' && (s.styleFlags & InlineStyleFlags.italic) != 0,
        ),
        isTrue,
      );
      expect(
        inlines.any(
          (s) =>
              s.text == '重点高亮' && (s.styleFlags & InlineStyleFlags.mark) != 0,
        ),
        isTrue,
      );
      expect(
        inlines.any(
          (s) =>
              s.text == '「中文粗体」' && (s.styleFlags & InlineStyleFlags.bold) != 0,
        ),
        isTrue,
      );
      expect(
        inlines.any(
          (s) =>
              s.text == '粗斜体' &&
              (s.styleFlags &
                      (InlineStyleFlags.bold | InlineStyleFlags.italic)) ==
                  (InlineStyleFlags.bold | InlineStyleFlags.italic),
        ),
        isTrue,
      );
    });

    test('inline math (single-dollar, double-dollar, backslash-paren, backslash-bracket) and single-line display math with trailing prose preserve 100% text', () {
      const doc = r'''
价格 $100 与 $250 不误判公式，但 $E = mc^2$、\(a^2+b^2=c^2\)、$$F = ma$$、\[\nabla \cdot E = \frac{\rho}{\varepsilon_0}\] 均正常解析。

$$E=mc^2$$ 是爱因斯坦质能方程，不能丢失后半句！

\[x = \frac{-b \pm \sqrt{b^2-4ac}}{2a}\] 是求根公式。

$$
\int_0^1 x^2 \, dx = \frac{1}{3}
$$
''';
      final blocks = PhaseCore.doc.parseFullSync(doc);
      expect(blocks, hasLength(4));

      final p0 = blocks[0].payload as ParagraphBlockPayload;
      final m0 = p0.inlines
          .whereType<InlineMathIR>()
          .map((m) => m.latex)
          .toList();
      expect(m0, [
        'E = mc^2',
        'a^2+b^2=c^2',
        'F = ma',
        r'\nabla \cdot E = \frac{\rho}{\varepsilon_0}',
      ]);
      expect(p0.text, contains(r'$100'));
      expect(p0.text, contains(r'$250'));

      final p1 = blocks[1].payload as ParagraphBlockPayload;
      expect(p1.text, contains('不能丢失后半句'));
      expect(p1.inlines.whereType<InlineMathIR>(), hasLength(1));

      final p2 = blocks[2].payload as ParagraphBlockPayload;
      expect(p2.text, contains('是求根公式'));
      expect(p2.inlines.whereType<InlineMathIR>(), hasLength(1));

      expect(blocks[3].payload, isA<MathBlockPayload>());
    });

    test('balanced-paren Wikipedia links, CJK-terminated bare URLs, HTML inline tags, and surrogate-pair emoji offsets stay exact', () {
      const text =
          '参考 [维基](https://en.wikipedia.org/wiki/Rust_(programming_language))、裸链 https://example.com/docs/v2，还有 <u>下划线</u>、<mark>荧光</mark>、换行<br/>以及 🚀🎉👨‍👩‍👧‍👦 **强调**。';
      final blocks = PhaseCore.doc.parseFullSync(text);
      final inlines = (blocks.single.payload as ParagraphBlockPayload).inlines;
      final links = inlines.whereType<LinkInlineIR>().toList();
      expect(links, hasLength(2));
      expect(
        links[0].url,
        'https://en.wikipedia.org/wiki/Rust_(programming_language)',
      );
      expect(links[1].url, 'https://example.com/docs/v2');
      for (final span in inlines) {
        expect(span.u16Start, greaterThanOrEqualTo(0));
        expect(span.u16End, lessThanOrEqualTo(text.length));
        expect(span.u16Start, lessThanOrEqualTo(span.u16End));
      }
    });
  });

  group(
    'Streaming Anti-Jitter, Nested Blocks & Adversarial DoS Resilience',
    () {
      test('nested 4-backtick fence containing triple backticks, nested details, all 5 callouts, and partial streaming rows stay stable', () {
        const doc = '''
````markdown
```dart
void main() => print('nested');
```
````

> [!NOTE] 说明
> 第一条

> [!TIP] 技巧
> 第二条

> [!IMPORTANT] 重要
> 第三条

> [!WARNING] 警告
> 第四条

> [!CAUTION] 危险
> 第五条

:::details 外层折叠
- 一级列表
  - 二级列表
    - [x] 三级完成项
    - [ ] 三级待办项 `inline` \$a+b\$
:::
''';
        final blocks = PhaseCore.doc.parseFullSync(doc);
        expect(blocks[0].payload, isA<CodeBlockPayload>());
        expect(
          (blocks[0].payload as CodeBlockPayload).code,
          contains('```dart'),
        );
        expect(blocks.where((b) => b.payload is CalloutBlockPayload).length, 5);
        expect(blocks.last.payload, isA<DetailsBlockPayload>());
      });

      test('streaming incomplete table row withholds trailing partial row until closed pipe or newline (0dp anti-jitter)', () {
        final sid = PhaseCore.doc.createSession();
        addTearDown(() => PhaseCore.doc.closeSession(sid));

        final blocks = <RenderBlock>[];
        const partial = '| A | B |\n|---|---|\n| 1 | 2 |\n| 3 | half';
        final p1 = PhaseCore.doc.setText(sid, partial, finished: false);
        if (p1 != null) applyDocPatch(blocks, p1);
        final t1 = blocks.single.payload as TableBlockPayload;
        expect(t1.rows, hasLength(1));

        const complete = '| A | B |\n|---|---|\n| 1 | 2 |\n| 3 | full |';
        final p2 = PhaseCore.doc.setText(sid, complete, finished: false);
        if (p2 != null) applyDocPatch(blocks, p2);
        final t2 = blocks.single.payload as TableBlockPayload;
        expect(t2.rows, hasLength(2));

        final p3 = PhaseCore.doc.setText(sid, complete, finished: true);
        if (p3 != null) applyDocPatch(blocks, p3);
        final t3 = blocks.single.payload as TableBlockPayload;
        expect(t3.rows, hasLength(2));
      });

      test('adversarial pathological Markdown parses linearly in < 100ms', () {
        final evil = [
          '* ' * 5000,
          '== ' * 5000,
          '[' * 5000,
          r'$$ ' * 2000,
          '|' * 5000,
          '`' * 5000,
        ].join('\n\n');

        final sw = Stopwatch()..start();
        final blocks = PhaseCore.doc.parseFullSync(evil);
        sw.stop();

        expect(blocks, isNotEmpty);
        expect(sw.elapsedMilliseconds, lessThan(100));
      });

      testWidgets(
        'all mixed edge-case formats render cleanly together at 360x780 & 2.0x textScale in Light & Dark',
        (tester) async {
          const tortureDoc = r'''
# 全格式边界回归 🚀

计算 2 * 3 = 6，*斜体*、**「加粗」**、***粗斜体***、~~删除~~、==高亮==、<u>下划线</u>、价格 $100 与 $200、行内公式 $E=mc^2$、$$F=ma$$、\[a+b=c\]、[链接](https://en.wikipedia.org/wiki/Foo_(bar))[^e1]。

$$E=mc^2$$ 后接正文不丢失！

| 模块 | 表达式 | 状态 |
|:---|:---:||---:|
| 范数 | $|x| + |y|$ | $100 |
| 双反引号 | ``a | b`` | $200 |
| 转义 | x \| y | $300 |
## 紧接表格的标题 | 带竖线

```svg
<svg viewBox="0 0 80 40" xmlns="http://www.w3.org/2000/svg">
  <rect width="80" height="40" fill="#4A6B82"/>
</svg>
```

```chart
{"type":"bar","title":"负值与零值","categories":["A","B","C"],"series":[{"name":"Delta","values":[-12,0,28]}]}
```

```widget:compare
{"title":"对比","columns":["旧","新"],"rows":[{"label":"延迟","values":["120ms","1ms"]}]}
```

[^e1]: 边界验证来源 https://example.com/edge
''';
          for (final brightness in [Brightness.light, Brightness.dark]) {
            await tester.pumpWidget(
              _wrap(
                const ChatMarkdown(text: tortureDoc),
                brightness: brightness,
                textScale: 2.0,
              ),
            );
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            expect(find.byType(Math), findsWidgets);
            expect(find.byType(SvgPicture), findsOneWidget);
            expect(find.text('表格 · 3 行 × 3 列'), findsOneWidget);
            expect(find.textContaining('后接正文不丢失'), findsOneWidget);
            expect(find.textContaining('紧接表格的标题'), findsOneWidget);
          }
        },
      );
    },
  );
}
