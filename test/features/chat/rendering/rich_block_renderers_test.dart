import 'package:flutter/material.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:phase/core/native/phase_core.dart';
import 'package:phase/core/theme/app_motion.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/features/chat/chat_markdown.dart';
import 'package:phase/features/chat/rendering/block_ir.dart';

Widget _wrap(
  Widget child, {
  Brightness brightness = Brightness.light,
  double textScale = 1.0,
}) {
  return MaterialApp(
    theme: brightness == Brightness.dark ? AppTheme.dark() : AppTheme.light(),
    home: MediaQuery(
      data: MediaQueryData(
        size: const Size(412, 915),
        textScaler: TextScaler.linear(textScale),
      ),
      child: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: child,
        ),
      ),
    ),
  );
}

void main() {
  group('All 16 Block Formats Rendering (Light / Dark / 2.0x TextScale)', () {
    const comprehensiveDoc = r'''
# 一级标题 H1
## 二级标题 H2
### 三级标题 H3

普通段落包含 **粗体**、*斜体*、~~删除线~~、==高亮==、`inline_code()`、价格 $100 到 $200、行内公式 $E = mc^2$、Emoji 🚀🎉、中文混合与引用[^1]。

---

- 无序项 A
- [x] 已完成任务
- [ ] 待办任务
  1. 嵌套有序 1
  2. 嵌套有序 2

> 普通引用段落，支持 `代码` 与 **强调**。

> [!WARNING] **重要提示** · 注意边界
> 这是带行内 Markdown 标题的 Callout 警告卡片。

```rust
// 中文注释 🚀
fn greet(name: &str) -> String {
    format!("你好, {name}!")
}
```

```diff
--- a/lib/foo.dart
+++ b/lib/foo.dart
@@ -10,3 +10,3 @@
-final oldValue = 42;
+final newValue = 99;
 final keep = true;
```

$$
\int_0^\infty e^{-x^2}\,dx = \frac{\sqrt{\pi}}{2}
$$

| 指标 | 优化前 | 优化后 |
| :--- | ---: | ---: |
| 延迟 | 120ms | 1.2ms |
| 吞吐 | 100/s | 10000/s |

```svg
<svg viewBox="0 0 120 60" xmlns="http://www.w3.org/2000/svg">
  <script>alert('xss')</script>
  <foreignObject><div>evil</div></foreignObject>
  <rect x="4" y="4" width="112" height="52" rx="8" fill="#4A6B82" onload="evil()"/>
  <circle cx="60" cy="30" r="16" fill="#E8DFD1"/>
</svg>
```

```chart
{
  "type": "bar",
  "title": "月度延迟对比",
  "categories": ["一月", "二月", "三月"],
  "series": [
    {"name": "P50", "values": [12, 8, 3]},
    {"name": "P99", "values": [45, 22, 9]}
  ]
}
```

```mermaid
flowchart LR
  A[Rust Core] --> B[Flutter Sliver]
```

<details>
<summary>展开详细原理说明</summary>

折叠容器内部的 **Markdown** 正文与 `代码示例`。

</details>

```widget:metrics
{
  "title": "核心性能指标",
  "items": [
    {"label": "帧耗时", "value": "1.6ms", "delta": "+100x"},
    {"label": "内存峰值", "value": "42MB", "delta": "-68%"}
  ]
}
```

[^1]: Phase 架构重构文档 https://example.com/phase
''';

    for (final brightness in [Brightness.light, Brightness.dark]) {
      testWidgets(
        'renders all 16 rich block formats cleanly in ${brightness.name} theme',
        (tester) async {
          await tester.pumpWidget(
            _wrap(
              const ChatMarkdown(text: comprehensiveDoc),
              brightness: brightness,
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(find.textContaining('一级标题 H1'), findsOneWidget);
          expect(find.textContaining('月度延迟对比'), findsOneWidget);
          expect(find.text('SVG 矢量图'), findsOneWidget);
          expect(find.byType(SvgPicture), findsAtLeastNWidgets(1));
          expect(find.byType(Math), findsWidgets);
          expect(find.text('展开详细原理说明'), findsOneWidget);
          expect(find.text('核心性能指标'), findsOneWidget);
          expect(find.text('1.6ms'), findsOneWidget);
          expect(find.textContaining('参考来源 · 1 条'), findsOneWidget);
        },
      );
    }

    testWidgets('renders cleanly at 2.0x text scale without overflow', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(const ChatMarkdown(text: comprehensiveDoc), textScale: 2.0),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  group('SVG Sanitization, Source Toggle & Invalid Fallback', () {
    test(
      'Rust SVG sanitizer strips script, foreignObject, on*, and unsafe href',
      () {
        const maliciousSvg = '''
```svg
<svg viewBox="0 0 100 100" xmlns="http://www.w3.org/2000/svg">
  <script>alert(1)</script>
  <foreignObject><body onload="x()">bad</body></foreignObject>
  <a href="javascript:alert(1)"><rect width="50" height="50" onclick="steal()" fill="#333"/></a>
  <image href="https://evil.example/tracker.png" width="10" height="10"/>
  <circle cx="50" cy="50" r="20" fill="#224466"/>
</svg>
```
''';
        final blocks = PhaseCore.doc.parseFullSync(maliciousSvg);
        expect(blocks, hasLength(1));
        final payload = blocks.single.payload as DiagramBlockPayload;
        expect(payload.valid, isTrue);
        expect(payload.source, isNot(contains('<script')));
        expect(payload.source, isNot(contains('foreignObject')));
        expect(payload.source, isNot(contains('onclick')));
        expect(payload.source, isNot(contains('javascript:')));
        expect(payload.source, isNot(contains('evil.example')));
        expect(payload.source, contains('<circle'));
      },
    );

    testWidgets('malformed SVG falls back gracefully to source view', (
      tester,
    ) async {
      const broken = '```svg\n<svg><rect unclosed\n```';
      await tester.pumpWidget(_wrap(const ChatMarkdown(text: broken)));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(SvgPicture), findsNothing);
      expect(find.textContaining('unclosed'), findsOneWidget);
    });

    testWidgets('SVG source toggle and fullscreen preview work cleanly', (
      tester,
    ) async {
      const svgDoc = '''
```svg
<svg viewBox="0 0 80 40" xmlns="http://www.w3.org/2000/svg">
  <rect width="80" height="40" fill="#4A6B82"/>
</svg>
```
''';
      await tester.pumpWidget(_wrap(const ChatMarkdown(text: svgDoc)));
      await tester.pumpAndSettle();
      expect(find.byType(SvgPicture), findsOneWidget);

      await tester.tap(find.byIcon(LucideIcons.codeXml));
      await tester.pumpAndSettle();
      expect(find.textContaining('<rect'), findsOneWidget);

      await tester.tap(find.byIcon(LucideIcons.eye));
      await tester.pumpAndSettle();
      expect(find.byType(SvgPicture), findsOneWidget);

      await tester.tap(find.byIcon(LucideIcons.maximize2));
      await tester.pumpAndSettle();
      expect(find.byType(InteractiveViewer), findsOneWidget);
      await tester.tap(find.byIcon(LucideIcons.x));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  group('All 7 Chart Types + YAML + View Modes + Invalid Fallback', () {
    final chartSamples = <String, String>{
      'bar': '{"type":"bar","title":"柱状","categories":["A","B"],"series":[{"name":"S1","values":[10,20]}]}',
      'line': '{"type":"line","title":"折线","categories":["A","B","C"],"series":[{"name":"S1","values":[5,15,9]}]}',
      'area': '{"type":"area","title":"面积","categories":["A","B","C"],"series":[{"name":"S1","values":[4,12,18]}]}',
      'pie': '{"type":"pie","title":"饼图","categories":["X","Y"],"series":[{"name":"占比","values":[60,40]}]}',
      'donut': '{"type":"donut","title":"环形","categories":["X","Y"],"series":[{"name":"占比","values":[70,30]}]}',
      'scatter': '{"type":"scatter","title":"散点","series":[{"name":"点集","points":[[1,2],[3,4],[5,1]]}]}',
      'radar': '{"type":"radar","title":"雷达","categories":["速度","内存","稳定","体验","体积"],"series":[{"name":"Phase","values":[95,90,99,92,88]}]}',
    };

    for (final entry in chartSamples.entries) {
      testWidgets(
        'renders ${entry.key} chart cleanly and toggles table/source',
        (tester) async {
          final doc = '```chart\n${entry.value}\n```';
          await tester.pumpWidget(_wrap(ChatMarkdown(text: doc)));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.byType(CustomPaint), findsWidgets);

          final tableBtn = find.byIcon(LucideIcons.table2);
          if (tableBtn.evaluate().isNotEmpty) {
            await tester.tap(tableBtn);
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
          }
          final codeBtn = find.byIcon(LucideIcons.code);
          if (codeBtn.evaluate().isNotEmpty) {
            await tester.tap(codeBtn);
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
          }
        },
      );
    }

    testWidgets('parses YAML chart block and degrades invalid chart cleanly', (
      tester,
    ) async {
      const yamlChart = '''
```chart
type: line
title: YAML 折线图
categories: [Q1, Q2, Q3]
series:
  - name: 吞吐
    values: [100, 240, 520]
```
''';
      await tester.pumpWidget(_wrap(const ChatMarkdown(text: yamlChart)));
      await tester.pumpAndSettle();
      expect(find.textContaining('YAML 折线图'), findsOneWidget);
      expect(tester.takeException(), isNull);

      const badChart = '```chart\n{not valid json at all\n```';
      await tester.pumpWidget(_wrap(const ChatMarkdown(text: badChart)));
      await tester.pumpAndSettle();
      expect(find.textContaining('not valid json'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('All 4 Widget Block Types + Invalid Fallback', () {
    const widgetSamples = '''
```widget:metrics
{"title":"指标卡","items":[{"label":"QPS","value":"12k","delta":"+40%"}]}
```

```widget:steps
{"title":"执行步骤","steps":[{"title":"拉取代码","status":"done","detail":"0.2s"},{"title":"编译","status":"active"},{"title":"发布","status":"pending"}]}
```

```widget:compare
{"title":"方案对比","columns":["Dart","Rust"],"rows":[{"label":"解析耗时","values":["18ms","0.15ms"]}]}
```

```widget:card
{"title":"状态摘要","subtitle":"Rust 核心已就绪","body":"零拷贝管线正常。","badges":["16KB","120Hz"]}
```

```widget:unknown
{"bad": true}
```

```widget:metrics
{broken json
```
''';

    testWidgets('renders metrics/steps/compare/card and falls back safely', (
      tester,
    ) async {
      await tester.pumpWidget(_wrap(const ChatMarkdown(text: widgetSamples)));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('指标卡'), findsOneWidget);
      expect(find.text('执行步骤'), findsOneWidget);
      expect(find.text('方案对比'), findsOneWidget);
      expect(find.text('状态摘要'), findsOneWidget);
      expect(find.textContaining('broken json'), findsOneWidget);
    });
  });

  group(
    'DetailsBlock Motion Spec (docs/rules/motion.md) & Footnote Provenance',
    () {
      testWidgets(
        'DetailsBlock collapse moves immediately (>=40% drop at 20% duration)',
        (tester) async {
          const doc = '''
<details open>
<summary>动效规范验证</summary>

第一行正文内容。

第二行正文内容。

第三行正文内容。

</details>
''';
          await tester.pumpWidget(_wrap(const ChatMarkdown(text: doc)));
          await tester.pumpAndSettle();
          expect(find.textContaining('第一行正文内容'), findsOneWidget);

          final openHeight = tester.getSize(find.byType(ChatMarkdown)).height;
          await tester.tap(find.text('动效规范验证'));
          await tester.pump();
          final earlyStep = Duration(
            milliseconds: (AppMotion.expansionClose.inMilliseconds * 0.2)
                .round(),
          );
          await tester.pump(earlyStep);
          final midHeight = tester.getSize(find.byType(ChatMarkdown)).height;
          await tester.pumpAndSettle();
          final closedHeight = tester.getSize(find.byType(ChatMarkdown)).height;

          final totalDelta = openHeight - closedHeight;
          final earlyDelta = openHeight - midHeight;
          expect(totalDelta, greaterThan(20));
          expect(
            earlyDelta / totalDelta,
            greaterThanOrEqualTo(0.40),
            reason: '收起动效必须起手即动：前 20% 时长内进度推进 >= 40%',
          );
        },
      );

      testWidgets('Citation tap opens AppSheet provenance popover', (
        tester,
      ) async {
        const doc = '''
性能已大幅提升[^1]。

[^1]: 官方基准测试报告 https://example.com/bench
''';
        await tester.pumpWidget(_wrap(const ChatMarkdown(text: doc)));
        await tester.pumpAndSettle();

        await tester.tap(find.textContaining('参考来源 · 1 条'));
        await tester.pumpAndSettle();
        expect(find.textContaining('官方基准测试报告'), findsOneWidget);

        await tester.tap(find.text('1').first);
        await tester.pumpAndSettle();
        expect(find.textContaining('引用溯源 · [1]'), findsOneWidget);
        expect(find.text('打开来源链接'), findsOneWidget);
      });
    },
  );

  group('20 Tier-1 Tree-Sitter Languages & UTF-16 CJK+Emoji Highlighting', () {
    const samples = <String, String>{
      'dart': 'final msg = "你好🚀"; // 注释\nint add(int a, int b) => a + b;',
      'rust': 'fn main() { let s = "你好🎉"; println!("{s}"); }',
      'python': 'def calc(x: int) -> str:\n    # 注释\n    return f"值={x}🚀"',
      'javascript': r'const fn = (a) => `结果:${a}✨`; // js',
      'typescript': 'interface User { name: string; age: number; }',
      'tsx': 'export const App = () => <div className="a">你好</div>;',
      'kotlin': r'fun greet(name: String): String = "你好 $name"',
      'java': 'public class Demo { public static void main(String[] args) {} }',
      'go': 'package main\nfunc main() { const x = "中文" }',
      'c': '#include <stdio.h>\nint main(void) { return 0; }',
      'cpp': 'template<typename T> T id(T x) { return x; }',
      'bash': 'export FOO="bar"\necho "你好 \$FOO"',
      'json': '{"key": "中文🚀", "num": 42, "ok": true}',
      'yaml': 'name: phase\nversion: 2\nenabled: true',
      'toml': '[package]\nname = "phase"\nversion = "1.0.0"',
      'sql': 'SELECT id, name FROM users WHERE active = 1;',
      'html': '<div id="app"><span>你好</span></div>',
      'css': '.card { color: #123456; padding: 12px; }',
      'xml': '<root attr="1"><item>文本</item></root>',
      'markdown': '# Title\n- **bold** and `code`',
    };

    test('all 20 languages highlight non-empty valid UTF-16 token spans', () {
      for (final entry in samples.entries) {
        final runs = PhaseCore.doc.highlightCodeSync(entry.key, entry.value);
        expect(
          runs.length,
          greaterThanOrEqualTo(3),
          reason: 'language ${entry.key} should produce syntax highlight runs',
        );
        expect(runs.length % 3, 0);
        for (var i = 0; i < runs.length; i += 3) {
          final start = runs[i];
          final end = runs[i + 1];
          final slot = runs[i + 2];
          expect(start, greaterThanOrEqualTo(0));
          expect(end, greaterThan(start));
          expect(
            end,
            lessThanOrEqualTo(entry.value.length),
            reason: 'UTF-16 range out of bounds for ${entry.key}',
          );
          expect(slot, inInclusiveRange(0, 11));
        }
      }
    });
  });

  group('Streaming Equivalence & Malformed Math Resilience', () {
    test('streaming char-by-char matches full parse on mixed rich doc', () {
      const sample =
          '# 标题\n\n段落 **粗体** 和 \$a+b\$。\n\n```rust\nfn x() {}\n```\n\n| A | B |\n|---|---|\n| 1 | 2 |\n';
      final sid = PhaseCore.doc.createSession();
      final blocks = <RenderBlock>[];
      try {
        for (var i = 1; i <= sample.length; i += 3) {
          final patch = PhaseCore.doc.setText(
            sid,
            sample.substring(0, i),
            finished: false,
          );
          if (patch != null) applyDocPatch(blocks, patch);
        }
        final finalPatch = PhaseCore.doc.setText(sid, sample, finished: true);
        if (finalPatch != null) applyDocPatch(blocks, finalPatch);

        final full = PhaseCore.doc.parseFullSync(sample);
        expect(blocks.length, full.length);
        for (var i = 0; i < full.length; i++) {
          expect(blocks[i].payload.runtimeType, full[i].payload.runtimeType);
          expect(blocks[i].settled, isTrue);
        }
      } finally {
        PhaseCore.doc.closeSession(sid);
      }
    });

    testWidgets('malformed LaTeX degrades cleanly without crash', (
      tester,
    ) async {
      const badMath = r'$$\frac{1}{unclosed_brace + \unknowncmd{$$';
      await tester.pumpWidget(_wrap(const ChatMarkdown(text: badMath)));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });
}
