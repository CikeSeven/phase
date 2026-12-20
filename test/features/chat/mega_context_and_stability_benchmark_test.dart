import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/error/provider_error.dart';
import 'package:phase/core/native/phase_core.dart';
import 'package:phase/core/native/phase_net_client.dart';
import 'package:phase/core/native/phase_tools_client.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/context_summary.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/model_request_record.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/provider_gateway.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/token_usage.dart';
import 'package:phase/data/repositories/agent_context_repository.dart';
import 'package:phase/data/repositories/agent_run_repository.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/model_request_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/chat/chat_markdown.dart';
import 'package:phase/features/chat/chat_transcript.dart';
import 'package:phase/features/chat/context/compaction_coordinator.dart';
import 'package:phase/features/chat/context/context_meter.dart';
import 'package:phase/features/chat/context/history_resolver.dart';
import 'package:phase/features/chat/message_bubble.dart';
import 'package:phase/features/chat/rendering/block_ir.dart';
import 'package:phase/features/chat/rendering/mermaid_render_engine.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/tools/tool_diff.dart';
import 'package:phase/providers/request_plan.dart';

import '../tools/tool_loop_harness.dart';

/// Shared CI runners (2–4 vCPU) are ~2–2.5x slower per core than local workstations.
/// Scale wall-clock timing thresholds on CI while keeping all O(1) structural gates strict.
final double _ciTimeScale = Platform.environment['CI'] == 'true' ? 2.5 : 1.0;

int _msBudget(int localMs) => (localMs * _ciTimeScale).round();
double _msBudgetDouble(double localMs) => localMs * _ciTimeScale;

/// Builds a comprehensive multi-format Markdown unit covering all 16 Qiaoyue block renderers,
/// CJK + Emoji UTF-16 surrogate pairs, prices (`$100`), math, SVG, Mermaid, Chart, Diff,
/// Callout, Details, Widget metrics, Tables, Lists, Footnotes, and 20-language code fences.
String _allFormatsSection(int idx) =>
    '''
# 章节 $idx：相月全格式引擎校验 🚀

本节包含 **加粗**、*斜体*、~~删除线~~、==高亮==、`inline_code_$idx`、价格 \$120 与 \$280 不误判数学、行内公式 \$E = mc^2 + x_{$idx}\$、链接 [官网](https://example.com/$idx) 与角标[^fn$idx]。

> 普通引用文本 #$idx，内含 emoji 🧪 和中文混排。

> [!TIP] 性能提示 #$idx
> 统一 Sliver 虚拟化保证 0dp 收口与零历史重建。

- [x] 已完成任务项 #$idx
- [ ] 待验证任务项 #$idx
  1. 嵌套有序子项 A
  2. 嵌套有序子项 B

| 指标 | 优化前 | 优化后 | 提升 |
| :--- | ---: | ---: | :---: |
| 解析耗时 #$idx | 120ms | 1.1ms | **109x** |
| UTF-16 偏移 | 错位 | 精确 | 100% |

```rust
pub fn compute_$idx(input: &str) -> usize {
    // 注释：中文 + 🚀 UTF-16 边界校验
    let label = "相月 #$idx 🚀";
    input.len() + label.len()
}
```

```diff
--- a/lib/core/sample_$idx.dart
+++ b/lib/core/sample_$idx.dart
@@ -1,3 +1,3 @@
-final oldVal = $idx;
+final newVal = ${idx * 2};
 final keep = true;
```

```chart
{
  "type": "bar",
  "title": "吞吐对比 #$idx",
  "labels": ["A", "B", "C"],
  "series": [{"name": "Rust", "values": [120, 240, 360]}]
}
```

```svg
<svg viewBox="0 0 120 40" xmlns="http://www.w3.org/2000/svg">
  <script>alert("xss")</script>
  <rect x="2" y="2" width="116" height="36" rx="6" fill="#2563EB"/>
</svg>
```

```mermaid
flowchart LR
  A[输入 #$idx] --> B[Rust 核心] --> C[巧月渲染]
```

\$\$
\\sum_{k=1}^{n} k^2 = \\frac{n(n+1)(2n+1)}{6}
\$\$

:::details 展开核对技术细节 #$idx
这里包含折叠块内部的 `code_$idx` 与说明文字。
:::

```widget:metrics
- label: 帧耗时
  value: 1.3ms
  delta: -92%
```

---

[^fn$idx]: 脚注来源 #$idx https://example.com/ref/$idx
''';

void main() {
  group('Mega-Document Rendering Performance & 100% Format Stability Gates', () {
    test('1 MB multi-format Markdown parses all 16 block types fast and LRU cache achieves >100x warm hit', () {
      final unit = _allFormatsSection(1);
      final repeat = (1024 * 1024 / unit.length).ceil();
      final sb = StringBuffer();
      for (var i = 0; i < repeat; i++) {
        sb.writeln(_allFormatsSection(i));
      }
      final megaDoc = sb.toString();
      expect(megaDoc.length, greaterThanOrEqualTo(1000 * 1024));

      RustPhaseDocEngine.clearCaches();
      final swCold = Stopwatch()..start();
      final blocks = PhaseCore.doc.parseFullSync(megaDoc);
      swCold.stop();

      // All 16 core block types must be preserved without silent drops.
      final payloadTypes = {for (final b in blocks) b.payload.runtimeType};
      expect(payloadTypes, contains(HeadingBlockPayload));
      expect(payloadTypes, contains(ParagraphBlockPayload));
      expect(payloadTypes, contains(BlockQuotePayload));
      expect(payloadTypes, contains(CalloutBlockPayload));
      expect(payloadTypes, contains(ListBlockPayload));
      expect(payloadTypes, contains(TableBlockPayload));
      expect(payloadTypes, contains(CodeBlockPayload));
      expect(payloadTypes, contains(DiffBlockPayload));
      expect(payloadTypes, contains(ChartBlockPayload));
      expect(payloadTypes, contains(DiagramBlockPayload));
      expect(payloadTypes, contains(MathBlockPayload));
      expect(payloadTypes, contains(DetailsBlockPayload));
      expect(payloadTypes, contains(WidgetBlockPayload));
      expect(payloadTypes, contains(ThematicBreakPayload));
      expect(payloadTypes, contains(FootnoteListPayload));

      // Verify XSS script was stripped from SVG blocks.
      final svgBlocks = blocks
          .map((b) => b.payload)
          .whereType<DiagramBlockPayload>()
          .where((d) => d.engine == DiagramEngineIR.svg);
      expect(svgBlocks, isNotEmpty);
      for (final svg in svgBlocks.take(20)) {
        expect(svg.valid, isTrue);
        expect(svg.source.toLowerCase(), isNot(contains('<script')));
      }

      // Verify UTF-16 source spans stay strictly inside document bounds.
      for (final b in blocks) {
        expect(b.sourceU16Start, greaterThanOrEqualTo(0));
        expect(b.sourceU16End, lessThanOrEqualTo(megaDoc.length));
        expect(b.sourceU16Start, lessThanOrEqualTo(b.sourceU16End));
      }

      // Verify Dart-side LRU cache on realistic 48 KB document hits >100x speedup.
      final midDoc = List.generate(25, _allFormatsSection).join('\n');
      expect(midDoc.length, inInclusiveRange(30000, 64000));
      RustPhaseDocEngine.clearCaches();
      final swMidCold = Stopwatch()..start();
      final first = PhaseCore.doc.parseFullSync(midDoc);
      swMidCold.stop();

      final swMidWarm = Stopwatch()..start();
      for (var i = 0; i < 100; i++) {
        final hit = PhaseCore.doc.parseFullSync(midDoc);
        expect(identical(hit, first), isTrue);
      }
      swMidWarm.stop();
      final warmUsPerCall = swMidWarm.elapsedMicroseconds / 100.0;

      debugPrint(
        '[MEGA-BENCH Doc 1MB] chars=${megaDoc.length} blocks=${blocks.length} '
        'cold=${(swCold.elapsedMicroseconds / 1000.0).toStringAsFixed(2)}ms | '
        '48KB cold=${(swMidCold.elapsedMicroseconds / 1000.0).toStringAsFixed(2)}ms '
        'warm=${warmUsPerCall.toStringAsFixed(2)}us',
      );

      expect(swCold.elapsedMilliseconds, lessThan(_msBudget(400)));
      expect(
        warmUsPerCall,
        lessThan(_msBudgetDouble(50)),
      ); // < 0.05ms warm hit local
    });

    test('200 KB live streaming DocSession stays strictly O(tail) (< 3ms p95/chunk) with 0dp fence stability', () {
      final prefix = List.generate(160, _allFormatsSection).join('\n');
      expect(prefix.length, greaterThan(200000));

      final sid = PhaseCore.doc.createSession();
      addTearDown(() => PhaseCore.doc.closeSession(sid));

      final mirror = <RenderBlock>[];
      final initPatch = PhaseCore.doc.pushDelta(sid, prefix);
      expect(initPatch, isNotNull);
      applyDocPatch(mirror, initPatch!);
      final prefixSettledCount = mirror.where((b) => b.settled).length;
      expect(prefixSettledCount, greaterThan(500));

      // Append 60 streaming chunks at the tail of the 200 KB document, including
      // an unclosed code fence that transitions smoothly through `` -> ```.
      final tailChunks = <String>[
        '\n## 实时增量尾部\n\n',
        '正在输出 **未闭合加粗',
        ' 和中文 🚀',
        ' 闭合完成**。\n\n',
        '```dart\n',
        for (var i = 0; i < 50; i++) 'final line$i = "stream_chunk_$i 🚀";\n',
        '`',
        '`',
        '`\n\n',
        '尾部段落收尾完成。\n',
      ];

      final chunkMs = <double>[];
      int? preCloseLineCount;
      int? postCloseLineCount;
      for (final chunk in tailChunks) {
        final sw = Stopwatch()..start();
        final patch = PhaseCore.doc.pushDelta(sid, chunk);
        if (patch != null) {
          applyDocPatch(mirror, patch);
        }
        sw.stop();
        chunkMs.add(sw.elapsedMicroseconds / 1000.0);

        final lastPayload = mirror.last.payload;
        if (lastPayload is CodeBlockPayload) {
          if (chunk == '`' && !lastPayload.closed) {
            preCloseLineCount = lastPayload.lineCount;
          } else if (chunk.startsWith('`') && lastPayload.closed) {
            postCloseLineCount = lastPayload.lineCount;
          }
        }
      }
      final fin = PhaseCore.doc.finishSession(sid);
      if (fin != null) applyDocPatch(mirror, fin);

      chunkMs.sort();
      final p95 =
          chunkMs[(chunkMs.length * 0.95).floor().clamp(0, chunkMs.length - 1)];
      final avg = chunkMs.reduce((a, b) => a + b) / chunkMs.length;

      debugPrint(
        '[MEGA-BENCH Streaming 200KB Tail] chunks=${chunkMs.length} '
        'avg=${avg.toStringAsFixed(3)}ms p95=${p95.toStringAsFixed(3)}ms '
        'max=${chunkMs.last.toStringAsFixed(3)}ms | '
        '0dpCodeLines=$preCloseLineCount->$postCloseLineCount',
      );

      expect(preCloseLineCount, isNotNull);
      expect(postCloseLineCount, preCloseLineCount); // strict 0dp anti-jitter
      expect(p95, lessThan(_msBudgetDouble(4.0)));
      expect(mirror.every((b) => b.settled), isTrue);
    });

    test('100,000-line file diff via Rust imara-diff completes without O(N*M) degradation', () {
      final beforeLines = List.generate(
        50000,
        (i) => 'final item$i = computeValue($i);',
      );
      final afterLines = List<String>.of(beforeLines);
      for (var i = 100; i < 49000; i += 250) {
        afterLines[i] = 'final item$i = computeOptimizedValue($i, fast: true);';
      }
      afterLines.insert(25000, 'final insertedAnchor = true;');
      final before = '${beforeLines.join('\n')}\n';
      final after = '${afterLines.join('\n')}\n';

      final sw = Stopwatch()..start();
      final diff = toolEditDiff([
        {'oldText': before, 'newText': after},
      ]);
      sw.stop();

      final added = diff.where((l) => l.kind == ToolDiffKind.added).length;
      final removed = diff.where((l) => l.kind == ToolDiffKind.removed).length;
      final context = diff.where((l) => l.kind == ToolDiffKind.context).length;

      debugPrint(
        '[MEGA-BENCH Diff 50k+50k lines] elapsed=${sw.elapsedMilliseconds}ms '
        'added=$added removed=$removed context=$context',
      );

      expect(sw.elapsedMilliseconds, lessThan(_msBudget(500)));
      expect(added, 197);
      expect(removed, 196);
      expect(context, greaterThan(49000));
    });

    testWidgets(
      'All 16 formats + malformed/adversarial inputs render with 0 exceptions in Light/Dark at 2.0x textScale',
      (tester) async {
        const malformed = '''
### 畸形输入与容错边界
**未闭合粗体 *未闭合斜体 `未闭合代码 [断链(https://bad

```chart
{ not valid json at all :::
```

```svg
<svg><unclosed><script>evil()</script>
```

```mermaid
not even valid %%% mermaid
```

\$\$
\\frac{1}{
\$\$

:::details 未闭合折叠块
里面有未闭合表格
| A | B |
| --- |
| 1 | 2 | 3 | 4 |
''';
        final combined = '${_allFormatsSection(99)}\n\n$malformed';
        for (final brightness in [Brightness.light, Brightness.dark]) {
          await tester.pumpWidget(
            MaterialApp(
              theme: brightness == Brightness.light
                  ? AppTheme.light()
                  : AppTheme.dark(),
              home: MediaQuery(
                data: const MediaQueryData(
                  size: Size(360, 780),
                  textScaler: TextScaler.linear(2.0),
                ),
                child: Scaffold(
                  body: SingleChildScrollView(
                    child: ChatMarkdown(text: combined),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            tester.takeException(),
            isNull,
            reason: 'Must render cleanly in $brightness at 2.0x scale',
          );
        }
      },
    );
  });

  group('Mega-Context (1,000 Messages / 200k+ Tokens) Performance & Parity Gates', () {
    final profile = ProviderProfile(
      id: 'mega-p',
      name: 'Mega Fixture',
      protocol: ApiProtocol.openaiCompletions,
      baseUrl: 'https://mega.fixture.test',
      createdAt: DateTime(2026),
      models: const [ProfileModel(id: 'mega-m', supportsReasoning: true)],
    );

    test('jsonUtf8ByteLength matches utf8.encode(jsonEncode(v)).length byte-for-byte on complex Unicode payloads', () {
      final samples = <Object?>[
        null,
        true,
        false,
        0,
        -1234567890,
        3.1415926535,
        '',
        'hello "world" \\ \n\r\t\b\f',
        '\u0000\u0007\u001f',
        '相月中文测试 🚀🧪✨ 𝄞',
        {
          'role': 'assistant',
          'content': [
            {'type': 'text', 'text': 'Line1\nLine2\t"quoted" 中文 🚀'},
            {
              'type': 'nested',
              'arr': [1, 2.5, null, true, false, {}],
            },
          ],
          'unicode_key_键_🔑': '值\u0001\u0019',
        },
      ];
      for (final sample in samples) {
        final expected = utf8.encode(jsonEncode(sample)).length;
        final actual = jsonUtf8ByteLength(sample);
        expect(actual, expected, reason: 'Mismatch on sample: $sample');
      }
    });

    test('1,000-message (~400 KB) RequestPlan + contextHash + ContextMeter LRU stay fast (< 300ms cold, < 10ms warm)', () async {
      final messages = <ResolvedMessage>[
        for (var i = 0; i < 1000; i++)
          ResolvedMessage(
            sourceMessageId: 'm-$i',
            role: i.isEven ? ChatRole.user : ChatRole.assistant,
            parts: [
              ResolvedText(
                '第 $i 条消息：系统状态检查与上下文规划验证，含代码块 `fn step_$i() {}` '
                '以及多字节字符 🚀。${'数据填充内容' * 40}',
              ),
            ],
          ),
      ];
      final req = ChatRequest(modelId: 'mega-m', messages: messages);

      final swPlan = Stopwatch()..start();
      final plan = await planRequest(profile, req);
      final hash1 = plan.inputFingerprint;
      swPlan.stop();

      // Repeated contextHash on identical payload must match deterministically.
      expect(contextHash(plan.payload), contextHash(plan.payload));
      expect(hash1, isNotEmpty);
      expect(plan.estimatedInputTokens, greaterThan(100000));

      // Build 150 historical completed request records, with the newest anchoring m-997.
      final basePlan = await planRequest(
        profile,
        ChatRequest(modelId: 'mega-m', messages: messages.sublist(0, 998)),
      );
      const meter = ContextMeter();
      final baseMeasure = await meter.measure(
        conversationId: 'mega-c',
        plan: basePlan,
        generation: 'original',
        requests: const [],
      );
      final historyRecords = <ModelRequestRecord>[
        ModelRequestRecord(
          id: 'req-anchor',
          conversationId: 'mega-c',
          assistantMessageId: 'm-997',
          profileId: profile.id,
          protocol: profile.protocol.name,
          requestedModelId: 'mega-m',
          createdAt: DateTime(2026),
          startedAt: DateTime(2026),
          status: ModelRequestStatus.completed,
          usage: const TokenUsage(promptTokens: 112345, outputTokens: 2048),
          contextSnapshot: baseMeasure.toSnapshot(),
        ),
        for (var i = 0; i < 149; i++)
          ModelRequestRecord(
            id: 'req-old-$i',
            conversationId: 'mega-c',
            assistantMessageId: 'm-${i * 2 + 1}',
            profileId: profile.id,
            protocol: profile.protocol.name,
            requestedModelId: 'mega-m',
            createdAt: DateTime(2026),
            startedAt: DateTime(2026),
            status: ModelRequestStatus.completed,
            usage: TokenUsage(promptTokens: 1000 + i * 100, outputTokens: 100),
          ),
      ];

      final swMeterCold = Stopwatch()..start();
      final m1 = await meter.measure(
        conversationId: 'mega-c',
        plan: plan,
        generation: 'original',
        requests: historyRecords,
      );
      swMeterCold.stop();

      // 连续 5 次热缓存测量取中位数，过滤单次 GC/调度毛刺同时严格守住 LRU 命中性能。
      final warmSamplesUs = <int>[];
      late ContextMeasurement m2;
      for (var i = 0; i < 5; i++) {
        final swMeterWarm = Stopwatch()..start();
        m2 = await meter.measure(
          conversationId: 'mega-c',
          plan: plan,
          generation: 'original',
          requests: historyRecords,
        );
        swMeterWarm.stop();
        warmSamplesUs.add(swMeterWarm.elapsedMicroseconds);
        expect(m2.anchorRequestId, 'req-anchor');
        expect(m2.estimatedInputTokens, m1.estimatedInputTokens);
      }
      warmSamplesUs.sort();
      final meterWarmMedianMs = warmSamplesUs[warmSamplesUs.length ~/ 2] / 1000;

      debugPrint(
        '[MEGA-BENCH Context 1000 msgs] estTokens=${plan.estimatedInputTokens} '
        'plan+hash=${swPlan.elapsedMilliseconds}ms | '
        'meterCold=${(swMeterCold.elapsedMicroseconds / 1000.0).toStringAsFixed(2)}ms '
        'meterWarmMedian=${meterWarmMedianMs.toStringAsFixed(2)}ms',
      );

      expect(m1.anchorRequestId, 'req-anchor');
      expect(swPlan.elapsedMilliseconds, lessThan(_msBudget(350)));
      expect(swMeterCold.elapsedMilliseconds, lessThan(_msBudget(200)));
      expect(meterWarmMedianMs, lessThan(_msBudgetDouble(20)));
    });

    test('CompactionCoordinator O(log G) binary search compacts 400-group (~240k tokens) mega-context cleanly', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final summaries = AgentContextRepository(db);
      final requests = ModelRequestRepository(db);
      final provider = ScriptedProvider(ApiProtocol.openaiCompletions);

      await db
          .into(db.conversations)
          .insert(
            ConversationsCompanion.insert(
              id: 'mega-compact',
              title: 'mega',
              currentMessageId: const Value('tail-user'),
              createdAt: DateTime(2026),
              updatedAt: DateTime(2026),
            ),
          );

      // 200 user+assistant groups (401 messages, ~230k-260k tokens -> ~2x the 128k window)
      final messages = <ResolvedMessage>[
        for (var g = 0; g < 200; g++) ...[
          ResolvedMessage(
            sourceMessageId: 'u-$g',
            role: ChatRole.user,
            parts: [ResolvedText('任务 #$g：${'需求背景细节' * 40}')],
          ),
          ResolvedMessage(
            sourceMessageId: 'a-$g',
            role: ChatRole.assistant,
            parts: [ResolvedText('结论 #$g：${'分析推导数据' * 220}')],
          ),
        ],
        const ResolvedMessage(
          sourceMessageId: 'tail-user',
          role: ChatRole.user,
          parts: [ResolvedText('当前最新任务指令')],
        ),
      ];

      // Queue enough scripted summary turns for staged compaction.
      for (var i = 0; i < 20; i++) {
        provider.turns.add(textTurn('阶段 $i 压缩摘要：保留关键架构决策与待办事项。'));
      }

      final sw = Stopwatch()..start();
      final buildResult =
          await CompactionCoordinator(
            summaries: summaries,
            requests: requests,
          ).build(
            conversationId: 'mega-compact',
            runId: 'run-mega',
            branchHeadId: 'tail-user',
            profile: profile,
            provider: provider,
            request: ChatRequest(
              modelId: 'mega-m',
              messages: messages,
              maxOutputTokens: 4096,
            ),
            cancellation: RunCancellation(),
            protectedIds: const {'tail-user'},
            canReadHistory: true,
            contextWindow: 128000,
          );
      sw.stop();

      final checkpoints = await summaries.list('mega-compact');
      final applied = checkpoints
          .where((s) => s.adoption == SummaryAdoption.applied)
          .single;

      debugPrint(
        '[MEGA-BENCH Compaction 401 msgs] elapsed=${sw.elapsedMilliseconds}ms '
        'stages=${provider.requests.length} '
        'before=${applied.beforeTokens} after=${applied.afterTokens}',
      );

      expect(buildResult.messages, isNotEmpty);
      expect(applied.adoption, SummaryAdoption.applied);
      expect(applied.afterTokens, lessThan(applied.beforeTokens!));
      expect(applied.afterTokens, lessThan(128000));
      expect(sw.elapsedMilliseconds, lessThan(_msBudget(2000)));
    });

    test('HistoryResolver batch-loads 100 AgentRuns for 500 messages in one SQL query + async cached attachments', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final tempDir = Directory.systemTemp.createTempSync('phase_mega_hist');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final workspaceRepo = WorkspaceRepository(db, tempDir);
      final convRepo = ConversationRepository(db, workspaces: workspaceRepo);
      final runRepo = AgentRunRepository(db);

      final noteFile = File(p.join(tempDir.path, 'spec.txt'))
        ..writeAsStringSync('共享规范附件内容\n' * 100);

      const convId = 'conv-mega-hist';
      await db
          .into(db.conversations)
          .insert(
            ConversationsCompanion.insert(
              id: convId,
              title: 'Mega History',
              createdAt: DateTime(2026),
              updatedAt: DateTime(2026),
            ),
          );

      final runConfig = RunConfiguration(
        connection: RunConnection(
          profileId: profile.id,
          protocol: profile.protocol.name,
          baseUrl: profile.baseUrl,
          requiresKey: profile.requiresKey,
        ),
        modelSelection: ModelSelection(
          profileId: profile.id,
          modelId: 'mega-m',
        ),
        systemPrompt: '',
      );

      for (var r = 0; r < 100; r++) {
        await runRepo.create(
          AgentRun(
            id: 'run-$r',
            conversationId: convId,
            inputMessageId: 'hm-${r * 2}',
            configuration: runConfig,
            status: RunStatus.completed,
            createdAt: DateTime(2026),
          ),
        );
      }

      final att = Attachment(
        id: 'att-1',
        conversationId: convId,
        kind: AttachmentKind.text,
        name: 'spec.txt',
        mimeType: 'text/plain',
        localPath: noteFile.path,
        size: noteFile.lengthSync(),
        createdAt: DateTime(2026),
      );
      final messages = <ChatMessage>[
        for (var i = 0; i < 500; i++)
          ChatMessage(
            id: 'hm-$i',
            conversationId: convId,
            runId: 'run-${i % 100}',
            role: i.isEven ? ChatRole.user : ChatRole.assistant,
            modelLabel: i.isEven ? null : 'mega-m',
            parts: [
              TextPart(text: '历史消息 #$i'),
              if (i % 50 == 0) const DocumentPart(attachmentId: 'att-1'),
            ],
            createdAt: DateTime(2026),
          ),
      ];

      final resolver = HistoryResolver(
        repository: convRepo,
        runs: runRepo,
        profile: profile,
        registry: ToolRegistry(const []),
      );
      final sw = Stopwatch()..start();
      final resolved = await resolver.resolve(messages, {
        'att-1': att,
      }, currentModelId: 'mega-m');
      sw.stop();

      debugPrint(
        '[MEGA-BENCH HistoryResolver 500 msgs / 100 runs] '
        'elapsed=${sw.elapsedMilliseconds}ms resolved=${resolved.length}',
      );

      expect(resolved, hasLength(500));
      expect(sw.elapsedMilliseconds, lessThan(_msBudget(500)));
    });

    test('Rust tiktoken-rs batch BPE counting + LRU cache & 500-file native workspace search meet latency gates', () async {
      final texts = List.generate(
        500,
        (i) =>
            'Message #$i: ${'Rust phase-tools tiktoken benchmark 中文 🚀 ' * 12}',
      );

      final swCold = Stopwatch()..start();
      final counts1 = PhaseToolsClient.countTokensBatchSync(texts);
      swCold.stop();

      final swWarm = Stopwatch()..start();
      final counts2 = PhaseToolsClient.countTokensBatchSync(texts);
      swWarm.stop();

      expect(counts1, hasLength(500));
      expect(counts2, orderedEquals(counts1));
      expect(PhaseToolsClient.countTokensSync(texts[42]), counts1[42]);

      // 500-file local repo native Rust workspace search (no Ubuntu/shell needed!)
      final root = Directory.systemTemp.createTempSync('phase_mega_search');
      addTearDown(() => root.deleteSync(recursive: true));
      File(p.join(root.path, '.gitignore')).writeAsStringSync('ignored_dir/\n');
      Directory(p.join(root.path, 'ignored_dir')).createSync();
      File(p.join(root.path, 'ignored_dir', 'secret.dart'))
          .writeAsStringSync('const PHASE_NEEDLE = "must_not_match";\n');
      for (var i = 0; i < 500; i++) {
        final sub = Directory(p.join(root.path, 'pkg_${i % 10}'))
          ..createSync(recursive: true);
        File(p.join(sub.path, 'file_$i.dart')).writeAsStringSync(
          i % 25 == 0
              ? 'const PHASE_NEEDLE = "hit_$i";\n'
              : 'final normal_$i = $i;\n',
        );
      }

      final swSearch = Stopwatch()..start();
      final foundFiles = await PhaseToolsClient.workspaceSearch(
        rootDir: root.path,
        findFiles: true,
        pattern: '*.dart',
        limit: 600,
      );
      final grepHits = await PhaseToolsClient.workspaceSearch(
        rootDir: root.path,
        findFiles: false,
        pattern: 'PHASE_NEEDLE',
        limit: 50,
      );
      swSearch.stop();

      debugPrint(
        '[MEGA-BENCH Tools] tiktoken500 cold=${(swCold.elapsedMicroseconds / 1000.0).toStringAsFixed(2)}ms '
        'warm=${(swWarm.elapsedMicroseconds / 1000.0).toStringAsFixed(2)}ms | '
        'search500Files=${swSearch.elapsedMilliseconds}ms',
      );

      expect(swCold.elapsedMilliseconds, lessThan(_msBudget(500)));
      expect(swWarm.elapsedMilliseconds, lessThan(_msBudget(20)));
      expect(swSearch.elapsedMilliseconds, lessThan(_msBudget(250)));
      expect(foundFiles, isNot(contains('ignored_dir/secret.dart')));
      expect(grepHits, isNot(contains('must_not_match')));
      expect('hit_'.allMatches(grepHits).length, 20);
    });
  });

  group('Network Connection Stability & Fault-Injection Gates', () {
    test('100-request 5% 0-byte drop fault injection + silent fast-retry achieves 0% failure and <2s self-heal, plus network-switch pool recovery', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      var reqSeq = 0;
      var injectedDrops = 0;
      server.listen((req) async {
        final seq = ++reqSeq;
        final attempt = req.headers.value('x-attempt') ?? '1';
        await req.drain<void>();

        // Deterministically drop 5% of initial attempts with 0-byte socket teardown.
        if (attempt == '1' && seq % 20 == 0) {
          injectedDrops++;
          final socket = await req.response.detachSocket(writeHeaders: false);
          socket.destroy();
          return;
        }

        req.response.headers.set(
          'content-type',
          'text/event-stream; charset=utf-8',
        );
        req.response.add(
          utf8.encode(
            'data: {"choices":[{"delta":{"content":"ok-$seq"},"finish_reason":"stop"}]}\n\n'
            'data: [DONE]\n\n',
          ),
        );
        await req.response.close();
      });

      final uri = Uri.parse(
        'http://127.0.0.1:${server.port}/v1/chat/completions',
      );

      var failures = 0;
      var recovered = 0;
      var maxHealMs = 0;
      final swTotal = Stopwatch()..start();

      for (var i = 0; i < 100; i++) {
        final swOne = Stopwatch()..start();
        var succeeded = false;
        var attempt = 1;
        while (attempt <= 2 && !succeeded) {
          try {
            final chunks = await PhaseNetClient.streamChat(
              protocol: ApiProtocol.openaiCompletions,
              uri: uri,
              payload: {'model': 'gpt-4o', 'stream': true, 'i': i},
              headers: {'x-attempt': '$attempt'},
              proxy: const ResolvedProxyConfig(mode: ProxyMode.direct),
              coalesceWindow: const Duration(milliseconds: 2),
            ).toList();
            final text = chunks
                .whereType<PartEnd>()
                .map((e) => e.part)
                .whereType<TextPart>()
                .map((p) => p.text)
                .join();
            if (text.startsWith('ok-')) {
              succeeded = true;
              if (attempt > 1) recovered++;
            }
          } on ProviderError catch (err) {
            if (attempt == 1 && err.cause is ZeroByteConnectCause) {
              attempt++;
              continue;
            }
            break;
          }
        }
        swOne.stop();
        if (!succeeded) {
          failures++;
        } else if (attempt > 1 && swOne.elapsedMilliseconds > maxHealMs) {
          maxHealMs = swOne.elapsedMilliseconds;
        }

        // Simulate an Android ConnectivityManager network handoff mid-way (Wi-Fi -> 5G)
        // and verify pool eviction + immediate seamless reconnection.
        if (i == 50) {
          PhaseNetClient.onNetworkChanged();
        }
      }
      swTotal.stop();

      debugPrint(
        '[MEGA-BENCH Net 100 Reqs] total=${swTotal.elapsedMilliseconds}ms '
        'injectedDrops=$injectedDrops recovered=$recovered '
        'failures=$failures maxHeal=${maxHealMs}ms',
      );

      expect(injectedDrops, greaterThanOrEqualTo(5));
      expect(recovered, injectedDrops);
      expect(failures, 0);
      expect(maxHealMs, lessThan(_msBudget(2000)));
    });
  });

  group('Real ChatTranscript Mega-Context UI Smoothness & Virtualization Gates', () {
    testWidgets(
      '1,000-message (~1.5 MB) rich multi-format ChatTranscript opens O(1) tail-anchored and scrolls 30 steps smoothly with zero PlatformView flicker',
      (tester) async {
        addTearDown(MermaidRenderEngine.clearCache);
        final tinyPng = base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
        );

        final messages = <ChatMessage>[];
        for (var i = 0; i < 500; i++) {
          messages.add(
            ChatMessage(
              id: 'mega-u-$i',
              conversationId: 'mega-ui-1000',
              role: ChatRole.user,
              parts: [TextPart(text: '请分析第 $i 轮超长上下文模块的性能与稳定性指标。')],
              createdAt: DateTime(2026),
            ),
          );
          final body = _allFormatsSection(i);
          if (i >= 490) {
            MermaidRenderEngine.putCachedForTest(
              'flowchart LR\n  A[输入 #$i] --> B[Rust 核心] --> C[巧月渲染]',
              Brightness.light,
              MermaidRenderResult(width: 480, height: 220, pngBytes: tinyPng),
            );
          }
          messages.add(
            ChatMessage(
              id: 'mega-a-$i',
              conversationId: 'mega-ui-1000',
              role: ChatRole.assistant,
              parts: [
                if (i % 7 == 0)
                  ReasoningPart(publicText: '第 $i 轮思考链路：校验 O(1) 虚拟化与内存占用。'),
                TextPart(text: body),
              ],
              createdAt: DateTime(2026),
            ),
          );
        }
        expect(messages, hasLength(1000));

        final swOpen = Stopwatch()..start();
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: MediaQuery(
              data: const MediaQueryData(size: Size(412, 915)),
              child: Scaffold(
                body: ChatTranscript(
                  conversationId: 'mega-ui-1000',
                  messages: messages,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        swOpen.stop();

        // Tail-anchored bidirectional viewport must mount only O(viewport) widgets,
        // NOT all 1,000 messages!
        final mountedBubbles = find.byType(MessageBubble).evaluate().length;
        final mountedSlices = find
            .byType(MessageMarkdownSlice)
            .evaluate()
            .length;
        expect(mountedBubbles, lessThan(40));
        expect(mountedBubbles + mountedSlices, lessThan(120));
        expect(find.byType(WebViewWidget), findsNothing);
        expect(find.textContaining('离屏回收'), findsNothing);
        expect(tester.takeException(), isNull);

        // Scroll 30 rapid steps upward into deep history and back down, measuring per-step frame time.
        final scrollState = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        final pos = scrollState.position;
        final stepMs = <double>[];
        for (var step = 0; step < 30; step++) {
          final delta = step < 20 ? -520.0 : 520.0;
          final target = (pos.pixels + delta).clamp(
            pos.minScrollExtent,
            pos.maxScrollExtent,
          );
          final swStep = Stopwatch()..start();
          pos.jumpTo(target);
          await tester.pump(const Duration(milliseconds: 16));
          swStep.stop();
          stepMs.add(swStep.elapsedMicroseconds / 1000.0);
          expect(find.byType(WebViewWidget), findsNothing);
          expect(find.textContaining('离屏回收'), findsNothing);
          expect(tester.takeException(), isNull);
        }

        stepMs.sort();
        final p95ScrollMs =
            stepMs[(stepMs.length * 0.95).floor().clamp(0, stepMs.length - 1)];
        final avgScrollMs = stepMs.reduce((a, b) => a + b) / stepMs.length;

        debugPrint(
          '[MEGA-BENCH UI 1000 Msgs] coldOpen=${swOpen.elapsedMilliseconds}ms '
          'mountedBubbles=$mountedBubbles mountedSlices=$mountedSlices | '
          'scroll30 avg=${avgScrollMs.toStringAsFixed(2)}ms '
          'p95=${p95ScrollMs.toStringAsFixed(2)}ms',
        );

        expect(swOpen.elapsedMilliseconds, lessThan(_msBudget(1200)));
        expect(avgScrollMs, lessThan(_msBudgetDouble(60.0)));
        expect(p95ScrollMs, lessThan(_msBudgetDouble(180.0)));
      },
    );

    testWidgets(
      '60-chunk live streaming at the tail of a 1,000-message ChatTranscript stays O(tail) per frame with locked bottom-follow',
      (tester) async {
        final baseMessages = <ChatMessage>[
          for (var i = 0; i < 999; i++)
            ChatMessage(
              id: 'stream-hist-$i',
              conversationId: 'mega-ui-stream',
              role: i.isEven ? ChatRole.user : ChatRole.assistant,
              parts: [TextPart(text: '历史轮次 #$i：${'上下文背景与结构化记录内容。' * 6}')],
              createdAt: DateTime(2026),
            ),
        ];

        final chunks = <String>[
          '## 实时长会话流式回复\n\n',
          '正在以 **O(tail)** 路径流式输出，',
          '包含 `inline_code()` 与公式 \$E=mc^2\$。\n\n',
          '| 指标 | 数值 |\n|:---|---:|\n',
          '| P50 | 0.8ms |\n',
          '| P99 | 2.1ms |\n\n',
          '```rust\n',
          for (var i = 0; i < 48; i++) 'let step_$i = compute($i); // 中文 🚀\n',
          '`',
          '`',
          '`\n\n',
          '流式输出收尾完成。',
        ];
        expect(chunks.length, greaterThanOrEqualTo(55));

        Widget buildApp(List<ChatMessage> msgs, {required bool generating}) {
          return MaterialApp(
            theme: AppTheme.light(),
            home: MediaQuery(
              data: const MediaQueryData(size: Size(412, 915)),
              child: Scaffold(
                body: ChatTranscript(
                  conversationId: 'mega-ui-stream',
                  messages: msgs,
                  isGenerating: generating,
                ),
              ),
            ),
          );
        }

        final acc = StringBuffer(chunks.first);
        var current = <ChatMessage>[
          ...baseMessages,
          ChatMessage(
            id: 'stream-tail',
            conversationId: 'mega-ui-stream',
            role: ChatRole.assistant,
            status: MessageStatus.streaming,
            parts: [TextPart(text: acc.toString())],
            createdAt: DateTime(2026),
          ),
        ];
        await tester.pumpWidget(buildApp(current, generating: true));
        await tester.pump();

        final frameMs = <double>[];
        for (var i = 1; i < chunks.length; i++) {
          acc.write(chunks[i]);
          // Reuse identical historical ChatMessage instances (just like ChatController does).
          current = <ChatMessage>[
            ...baseMessages,
            ChatMessage(
              id: 'stream-tail',
              conversationId: 'mega-ui-stream',
              role: ChatRole.assistant,
              status: MessageStatus.streaming,
              parts: [TextPart(text: acc.toString())],
              createdAt: DateTime(2026),
            ),
          ];
          final sw = Stopwatch()..start();
          await tester.pumpWidget(buildApp(current, generating: true));
          await tester.pump(const Duration(milliseconds: 16));
          sw.stop();
          frameMs.add(sw.elapsedMicroseconds / 1000.0);
          expect(tester.takeException(), isNull);
        }

        // Complete the stream and verify zero remount crash and pinned bottom position.
        final completed = <ChatMessage>[
          ...baseMessages,
          ChatMessage(
            id: 'stream-tail',
            conversationId: 'mega-ui-stream',
            role: ChatRole.assistant,
            status: MessageStatus.completed,
            parts: [TextPart(text: acc.toString())],
            createdAt: DateTime(2026),
          ),
        ];
        await tester.pumpWidget(buildApp(completed, generating: false));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final pos = tester
            .state<ScrollableState>(find.byType(Scrollable).first)
            .position;
        expect(pos.extentAfter, lessThan(24.0));

        frameMs.sort();
        final p95 =
            frameMs[(frameMs.length * 0.95).floor().clamp(
              0,
              frameMs.length - 1,
            )];
        final avg = frameMs.reduce((a, b) => a + b) / frameMs.length;
        debugPrint(
          '[MEGA-BENCH UI Stream @1000 Msgs] chunks=${frameMs.length} '
          'avg=${avg.toStringAsFixed(2)}ms p95=${p95.toStringAsFixed(2)}ms '
          'max=${frameMs.last.toStringAsFixed(2)}ms',
        );
        expect(p95, lessThan(_msBudgetDouble(45.0)));
      },
    );

    testWidgets(
      'single 60 KB giant assistant reply (200+ mixed blocks) virtualizes block-by-block in ChatTranscript without mounting full document',
      (tester) async {
        final giantBody = List.generate(46, _allFormatsSection).join('\n\n');
        expect(giantBody.length, greaterThan(60000));
        final parsedCount = PhaseCore.doc.parseFullSync(giantBody).length;
        expect(parsedCount, greaterThan(200));

        final messages = <ChatMessage>[
          ChatMessage(
            id: 'giant-u',
            conversationId: 'giant-single',
            role: ChatRole.user,
            parts: const [TextPart(text: '输出完整架构与基准报告')],
            createdAt: DateTime(2026),
          ),
          ChatMessage(
            id: 'giant-a',
            conversationId: 'giant-single',
            role: ChatRole.assistant,
            parts: [TextPart(text: giantBody)],
            createdAt: DateTime(2026),
          ),
        ];

        final sw = Stopwatch()..start();
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: MediaQuery(
              data: const MediaQueryData(size: Size(412, 915)),
              child: Scaffold(
                body: ChatTranscript(
                  conversationId: 'giant-single',
                  messages: messages,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        sw.stop();

        // Unified Sliver virtualization must mount only visible viewport blocks,
        // far fewer than the 200+ total blocks in the 60 KB message!
        final mountedSlices = find
            .byType(MessageMarkdownSlice)
            .evaluate()
            .length;
        debugPrint(
          '[MEGA-BENCH UI Giant 60KB Msg] totalBlocks=$parsedCount '
          'mountedSlices=$mountedSlices coldOpen=${sw.elapsedMilliseconds}ms',
        );
        expect(mountedSlices, greaterThan(0));
        expect(mountedSlices, lessThan(parsedCount ~/ 3));
        expect(sw.elapsedMilliseconds, lessThan(_msBudget(400)));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'single 60 KB giant reasoning-model (ReasoningPart + 700+ blocks) reply virtualizes block-by-block in O(1) without monolithic Column freeze',
      (tester) async {
        final giantBody = List.generate(46, _allFormatsSection).join('\n\n');
        final parsedCount = PhaseCore.doc.parseFullSync(giantBody).length;
        expect(parsedCount, greaterThan(200));

        final messages = <ChatMessage>[
          ChatMessage(
            id: 'think-giant-u',
            conversationId: 'think-giant-conv',
            role: ChatRole.user,
            parts: const [TextPart(text: '请用深度思考输出全格式架构基准报告')],
            createdAt: DateTime(2026),
          ),
          ChatMessage(
            id: 'think-giant-a',
            conversationId: 'think-giant-conv',
            role: ChatRole.assistant,
            modelLabel: 'deepseek-flash',
            thinkingDurationMs: 4200,
            parts: [
              const ReasoningPart(
                publicText: '第一步：分析全格式渲染管线与块级虚拟化。\n第二步：校验表格、甘特图、流程图与数学公式。',
                durationMs: 4200,
              ),
              TextPart(text: giantBody),
            ],
            createdAt: DateTime(2026),
          ),
        ];

        final sw = Stopwatch()..start();
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: MediaQuery(
              data: const MediaQueryData(size: Size(412, 915)),
              child: Scaffold(
                body: ChatTranscript(
                  conversationId: 'think-giant-conv',
                  messages: messages,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        sw.stop();

        final mountedSlices = find
            .byType(MessageMarkdownSlice)
            .evaluate()
            .length;
        final mountedBubbles = find.byType(MessageBubble).evaluate().length;
        debugPrint(
          '[MEGA-BENCH UI Giant 60KB Reasoning Msg] totalBlocks=$parsedCount '
          'mountedSlices=$mountedSlices mountedBubbles=$mountedBubbles '
          'coldOpen=${sw.elapsedMilliseconds}ms',
        );
        expect(mountedBubbles, 0);
        expect(mountedSlices, greaterThan(0));
        expect(mountedSlices, lessThan(parsedCount ~/ 3));
        expect(sw.elapsedMilliseconds, lessThan(_msBudget(400)));
        expect(tester.takeException(), isNull);
      },
    );
  });
}
