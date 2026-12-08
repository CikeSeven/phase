import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/conversation.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/tool_call_repository.dart';
import 'package:phase/features/chat/chat_markdown.dart';
import 'package:phase/features/chat/chat_markdown_blocks.dart';
import 'package:phase/features/chat/chat_projection.dart';
import 'package:phase/features/chat/chat_state.dart';
import 'package:phase/features/chat/chat_transcript.dart';
import 'package:phase/features/chat/message_bubble.dart';

class _MemoryToolCallRepository implements ToolCallRepository {
  _MemoryToolCallRepository(this._records);

  final Map<String, ToolCallRecord> _records;

  @override
  Stream<ToolCallRecord> watchById(String id) {
    final record = _records[id];
    if (record == null) return const Stream.empty();
    return Stream.value(record);
  }

  @override
  Stream<Map<String, ToolCallRecord>> watchByIds(List<String> ids) =>
      Stream.value({
        for (final id in ids)
          if (_records[id] != null) id: _records[id]!,
      });

  @override
  Future<ToolCallRecord> getById(String id) async => _records[id]!;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final baseTime = DateTime(2026, 12, 8, 12, 0);

  ToolCallRecord makeToolRecord(String id, int index) {
    final start = baseTime.add(Duration(seconds: index * 2));
    final outLines = List.generate(
      8,
      (line) => 'check #$index line $line: passed',
    ).join('\n');
    return ToolCallRecord(
      id: id,
      runId: 'run-stable',
      assistantMessageId: 'a-report',
      toolName: 'shell',
      arguments: {
        'command': 'flutter test test/step_$index.dart',
        'description': '执行第 $index 项稳定性检查',
      },
      channel: ExecutionChannel.app,
      defaultPolicy: ToolPolicy.allow,
      status: ToolCallStatus.succeeded,
      result:
          '{"stdout":"${outLines.replaceAll('\n', '\\n')}","stderr":"","exitCode":0}',
      createdAt: start,
      startedAt: start,
      finishedAt: start.add(const Duration(seconds: 2)),
    );
  }

  List<ChatMessage> makeHistory(int count, {String conversationId = 'c-stab'}) {
    return List.generate(
      count,
      (i) => ChatMessage(
        id: 'hist-$i',
        conversationId: conversationId,
        role: i.isEven ? ChatRole.user : ChatRole.assistant,
        status: MessageStatus.completed,
        modelLabel: '相月',
        parts: [
          TextPart(
            text:
                '历史消息 #$i\n${i.isEven ? '请继续检查并汇报结果。' : '已完成第 $i 轮前期排查，关键日志已归档。'}',
          ),
        ],
        createdAt: baseTime.subtract(Duration(minutes: count - i)),
      ),
    );
  }

  /// 构造包含 8 条过程步骤（4 条已入针脚 + 4 条留在滚动窗口内）与长篇最终汇报的助手回合。
  ({ChatMessage message, Map<String, ToolCallRecord> records})
  makeToolReportTurn({
    required String finalReport,
    required bool streaming,
    int stepCount = 8,
    String conversationId = 'c-stab',
  }) {
    final parts = <MessagePart>[];
    final records = <String, ToolCallRecord>{};
    for (var i = 0; i < stepCount; i++) {
      if (i.isEven) {
        parts.add(
          ReasoningPart(
            publicText: '### 阶段排查 $i\n核对渲染管线与滚动视口尺寸同步时机，确认无多帧滞后与重复布局导致的上下抖动问题。',
            durationMs: 1800,
            startedAt: baseTime.add(Duration(seconds: i * 2)),
          ),
        );
      } else {
        final tcId = 'tc-stab-$i';
        parts.add(ToolCallPart(toolCallId: tcId));
        records[tcId] = makeToolRecord(tcId, i);
      }
    }
    if (finalReport.isNotEmpty) {
      parts.add(TextPart(text: finalReport));
    }
    return (
      message: ChatMessage(
        id: 'a-report',
        conversationId: conversationId,
        role: ChatRole.assistant,
        status: streaming ? MessageStatus.streaming : MessageStatus.completed,
        modelLabel: '相月',
        parts: parts,
        createdAt: baseTime,
      ),
      records: records,
    );
  }

  final longReportBlocks = <String>[
    '## 一、执行总览',
    '本次共完成六个子模块的深度排查与回归验证，所有核心链路均已切入同构块级渲染与同帧布局锁定方案，下面按模块给出完整汇报。',
    '### 二、根因定位清单\n- 流式尾部重置导致已输出段落高度归零\n- 完成后四步过程折叠与贴底跟随脱节\n- 落库异步空窗短暂回退到旧节流快照\n- 围栏代码块闭合前尾随空行导致单行回缩',
    '```dart\nclass LayoutLock {\n  const LayoutLock(this.target);\n  final double target;\n\n  double apply(double min, double max) {\n    return target.clamp(min, max);\n  }\n}\n```',
    '| 优化项 | 优化前抖动 | 优化后结果 |\n| --- | --- | --- |\n| 块级渲染 | 150-400dp 坍塌 | 0.0dp 零漂移 |\n| 代码块闭合 | 19dp 回缩 | 0.0dp 严格单调 |\n| 完工四步折叠 | 350-500dp 上拽 | 0.0dp 同帧锁稳 |',
    '> 关键结论：凡是发生在最终正文上方的自动高度收缩，都必须在绘制前的同一 layout pass 内完成像素补偿，才能杜绝单帧跳动与越界回弹。',
    '### 三、流式正文段间一致性验证\n第一项验证聚焦于段落从流式态进入完成态时是否发生布局模型切换。统一块间距与渲染树后，整段内容在收口瞬间保持原位。',
    '### 四、长汇报中段阅读稳定性\n当用户在正文不断涌出时向上回看前几段，后台收尾会同时展开针脚摘要并折叠四个窗口步骤。此时视口按上方过程高度差精确补偿，屏幕内正在阅读的文字纹丝不动。',
    '### 五、边界场景与降级策略\n当用户已经滑回很早的历史消息时，活跃回合的正文不在当前视口内，系统不会触发错误补偿，确保历史消息坐标完全静止。',
    '### 六、大字缩放与深色主题核验\n在墨纸深色主题与两倍字号缩放条件下，所有标题、列表、代码块、表格与针脚行均保持完整排版且无溢出或残留动效。',
    '### 七、性能与内存开销\n已落定块复用缓存与 RepaintBoundary，流式增量仅按尾块 O(tail) 拆分解析，历史消息气泡在流式期间零重建。',
    '### 八、后续回归门禁\n上述全部稳定性不变量已写入自动化测试套件，覆盖逐帧坐标采样、单调高度校验与落库过渡桥接，防止后续迭代引入回退。',
  ];

  ScrollPosition scrollPosition(WidgetTester tester, {String id = 'c-stab'}) =>
      tester
          .widget<CustomScrollView>(find.byKey(ValueKey('transcript-$id')))
          .controller!
          .position;

  group('Markdown 块级拆分与流式渲染零跳动', () {
    test('splitAtomicBlocksWithBoundary 增量流式拆分与全量拆分逐块严格等价', () {
      final doc = [
        '# 标题段',
        '普通段落第一行\n普通段落第二行',
        '```dart\nvoid main() {\n\n  print(1);\n}\n```',
        '~~~\n波浪号围栏内空行\n\n继续内容\n~~~',
        '\$\$\na^2 + b^2 = c^2\n\nE = mc^2\n\$\$',
        '\\[\n\\int_0^1 x\\,dx = \\frac{1}{2}\n\n\\]',
        '| A | B |\n| --- | --- |\n| 1 | 2 |',
        '结尾总结段落，包含\r\nWindows 换行与尾随内容。',
      ].join('\n\n\n');

      for (var end = 1; end <= doc.length; end += 7) {
        final prefix = doc.substring(0, end);
        final full = ChatMarkdownBlocks.splitAtomicBlocks(prefix);
        final split = ChatMarkdownBlocks.splitAtomicBlocksWithBoundary(prefix);
        expect(split.blocks, full, reason: 'prefix length=$end');
        expect(split.settledBlockCount, inInclusiveRange(0, full.length));
        expect(split.settledOffset, inInclusiveRange(0, prefix.length));
        if (split.settledBlockCount > 0) {
          final tail = prefix.substring(split.settledOffset);
          final tailBlocks = ChatMarkdownBlocks.splitAtomicBlocks(tail);
          expect(
            [...full.take(split.settledBlockCount), ...tailBlocks],
            full,
            reason: 'incremental rejoin mismatch at length=$end',
          );
        }
      }
    });

    testWidgets('大段多结构汇报流式增长严格单调非减，已落定块零漂移，完成收口 0.0dp 跳变', (tester) async {
      tester.view.physicalSize = const Size(390, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final fullReport = longReportBlocks.join('\n\n');
      final textNotifier = ValueNotifier<String>('');
      final streamingNotifier = ValueNotifier<bool>(true);
      addTearDown(textNotifier.dispose);
      addTearDown(streamingNotifier.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: ValueListenableBuilder<String>(
                  valueListenable: textNotifier,
                  builder: (_, text, _) => ValueListenableBuilder<bool>(
                    valueListenable: streamingNotifier,
                    builder: (_, streaming, _) => ChatMarkdown(
                      key: const ValueKey('stability-md'),
                      text: text,
                      streaming: streaming,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      var prevHeight = 0.0;
      final settledTops = <int, double>{};
      final settledElements = <int, Element>{};

      // 按 36 字符步长逐段流式推入，跨过 240 / 900 / 1800 字与 12 个段落边界。
      for (var end = 36; end <= fullReport.length; end += 36) {
        final slice = fullReport.substring(0, math.min(end, fullReport.length));
        textNotifier.value = slice;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.takeException(), isNull);

        final mdRect = tester.getRect(
          find.byKey(const ValueKey('stability-md')),
        );
        expect(
          mdRect.height,
          greaterThanOrEqualTo(prevHeight - 0.01),
          reason: '流式长度 $end 时高度回缩: $prevHeight -> ${mdRect.height}',
        );
        prevHeight = mdRect.height;

        final blocks = ChatMarkdownBlocks.splitAtomicBlocks(slice);
        // 所有已落定块（index <= blocks.length - 2）相对顶部坐标与 Element 身份必须恒定。
        if (blocks.length >= 2) {
          for (var i = 0; i < blocks.length - 1; i++) {
            final blockFinder = find.byKey(ValueKey('md-block-$i'));
            expect(blockFinder, findsOneWidget);
            final relTop = tester.getTopLeft(blockFinder).dy - mdRect.top;
            final elem = tester.element(blockFinder);
            final expectedTop = settledTops[i];
            if (expectedTop == null) {
              settledTops[i] = relTop;
              settledElements[i] = elem;
            } else {
              expect(
                relTop,
                closeTo(expectedTop, 0.01),
                reason: '已落定块 md-block-$i 在流式长度 $end 时发生纵坐标漂移',
              );
              expect(
                identical(elem, settledElements[i]),
                isTrue,
                reason: '已落定块 md-block-$i 在流式长度 $end 时被重建',
              );
            }
          }
        }
      }

      // 补齐最后残余字符后切到完成态：高度差必须严格为 0.0dp，已落定块零重建。
      textNotifier.value = fullReport;
      await tester.pump();
      final streamingFinalHeight = tester
          .getSize(find.byKey(const ValueKey('stability-md')))
          .height;
      expect(streamingFinalHeight, greaterThanOrEqualTo(prevHeight - 0.01));

      streamingNotifier.value = false;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));

      final completedHeight = tester
          .getSize(find.byKey(const ValueKey('stability-md')))
          .height;
      expect(
        completedHeight,
        closeTo(streamingFinalHeight, 0.01),
        reason: 'streaming true -> false 完成收口瞬间出现高度跳变',
      );
      for (final entry in settledElements.entries) {
        final blockFinder = find.byKey(ValueKey('md-block-${entry.key}'));
        expect(
          identical(tester.element(blockFinder), entry.value),
          isTrue,
          reason: '完成后 md-block-${entry.key} Element 被重建',
        );
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('代码块流式尾随换行、半截闭合围栏与完整闭合严格零回缩', (tester) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final steps = <String>[
        '代码示例：\n\n```dart\n',
        '代码示例：\n\n```dart\nvoid main() {',
        '代码示例：\n\n```dart\nvoid main() {\n',
        '代码示例：\n\n```dart\nvoid main() {\n  print(42);',
        '代码示例：\n\n```dart\nvoid main() {\n  print(42);\n',
        '代码示例：\n\n```dart\nvoid main() {\n  print(42);\n}',
        '代码示例：\n\n```dart\nvoid main() {\n  print(42);\n}\n',
        '代码示例：\n\n```dart\nvoid main() {\n  print(42);\n}\n`',
        '代码示例：\n\n```dart\nvoid main() {\n  print(42);\n}\n``',
        '代码示例：\n\n```dart\nvoid main() {\n  print(42);\n}\n```',
        '代码示例：\n\n```dart\nvoid main() {\n  print(42);\n}\n```\n',
        '代码示例：\n\n```dart\nvoid main() {\n  print(42);\n}\n```\n\n后续总结段落。',
      ];

      var prevHeight = 0.0;
      double? heightBeforeClose;
      double? heightAtClose;

      for (var i = 0; i < steps.length; i++) {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 344,
                  child: ChatMarkdown(
                    key: const ValueKey('code-md'),
                    text: steps[i],
                    streaming: true,
                  ),
                ),
              ),
            ),
          ),
        );
        final height = tester
            .getSize(find.byKey(const ValueKey('code-md')))
            .height;
        expect(
          height,
          greaterThanOrEqualTo(prevHeight - 0.01),
          reason: '代码块步骤 #$i 高度回缩: $prevHeight -> $height',
        );
        if (i == 6) heightBeforeClose = height;
        if (i == 9) heightAtClose = height;
        prevHeight = height;
        expect(tester.takeException(), isNull);
      }

      // 闭合围栏到来瞬间与尾随换行态高度严格一致（0.0dp 差）。
      expect(heightAtClose, closeTo(heightBeforeClose!, 0.01));

      // 切换为已完成态同样 0.0dp 跳变。
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 344,
                child: ChatMarkdown(
                  key: const ValueKey('code-md'),
                  text: steps.last,
                  streaming: false,
                ),
              ),
            ),
          ),
        ),
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('code-md'))).height,
        closeTo(prevHeight, 0.01),
      );
    });

    testWidgets('Markdown 表格流式半截分隔线与半截数据行严格零回缩', (tester) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final steps = <String>[
        '| 指标 | 数值 | 状态 |\n| --- | --- | --- |',
        '| 指标 | 数值 | 状态 |\n| --- | --- | --- |\n| 帧率 | 60',
        '| 指标 | 数值 | 状态 |\n| --- | --- | --- |\n| 帧率 | 60 | 正常 |',
        '| 指标 | 数值 | 状态 |\n| --- | --- | --- |\n| 帧率 | 60 | 正常 |\n| 抖动 | 0dp',
        '| 指标 | 数值 | 状态 |\n| --- | --- | --- |\n| 帧率 | 60 | 正常 |\n| 抖动 | 0dp | 稳定 |',
      ];

      var prevHeight = 0.0;
      for (var i = 0; i < steps.length; i++) {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 344,
                  child: ChatMarkdown(
                    key: const ValueKey('table-md'),
                    text: steps[i],
                    streaming: true,
                  ),
                ),
              ),
            ),
          ),
        );
        final height = tester
            .getSize(find.byKey(const ValueKey('table-md')))
            .height;
        expect(
          height,
          greaterThanOrEqualTo(prevHeight - 0.01),
          reason: '表格步骤 #$i 高度回缩: $prevHeight -> $height',
        );
        prevHeight = height;
        expect(tester.takeException(), isNull);
      }

      // 完成收口高度严格为 0.0dp 差。
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 344,
                child: ChatMarkdown(
                  key: const ValueKey('table-md'),
                  text: steps.last,
                  streaming: false,
                ),
              ),
            ),
          ),
        ),
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('table-md'))).height,
        closeTo(prevHeight, 0.01),
      );
    });
  });

  group('AI 工作完毕收口全帧视口与正文稳定性', () {
    testWidgets('贴底跟随时，流式大段汇报与完工 440ms 四步折叠 + 针脚收尾全程 0 越界、0 跳动', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final history = makeHistory(6);
      final userPrompt = ChatMessage(
        id: 'u-report',
        conversationId: 'c-stab',
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '请完成排查并输出完整汇报')],
        createdAt: baseTime,
      );

      final initialTurn = makeToolReportTurn(
        finalReport: longReportBlocks.first,
        streaming: true,
      );
      final repo = _MemoryToolCallRepository(initialTurn.records);
      final messagesNotifier = ValueNotifier<List<ChatMessage>>([
        ...history,
        userPrompt,
        initialTurn.message,
      ]);
      final generatingNotifier = ValueNotifier<bool>(true);
      addTearDown(messagesNotifier.dispose);
      addTearDown(generatingNotifier.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            toolCallRepositoryProvider.overrideWith((ref) async => repo),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: ValueListenableBuilder<List<ChatMessage>>(
                valueListenable: messagesNotifier,
                builder: (_, messages, _) => ValueListenableBuilder<bool>(
                  valueListenable: generatingNotifier,
                  builder: (_, isGenerating, _) => ChatTranscript(
                    conversationId: 'c-stab',
                    messages: messages,
                    isGenerating: isGenerating,
                    topPadding: 56,
                    bottomPadding: 84,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));

      // 1) 逐块流式追加完整 12 段汇报，逐帧校验严格贴底且无越界。
      final buffer = StringBuffer(longReportBlocks.first);
      for (var i = 1; i < longReportBlocks.length; i++) {
        buffer
          ..write('\n\n')
          ..write(longReportBlocks[i]);
        final nextTurn = makeToolReportTurn(
          finalReport: buffer.toString(),
          streaming: true,
        );
        messagesNotifier.value = [...history, userPrompt, nextTurn.message];
        for (var frame = 0; frame < 3; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          final pos = scrollPosition(tester);
          expect(pos.outOfRange, isFalse, reason: '流式段 $i 帧 $frame 发生越界');
          expect(
            pos.extentAfter,
            lessThanOrEqualTo(1.0),
            reason: '流式段 $i 帧 $frame 滞后脱离底部: ${pos.extentAfter}',
          );
        }
      }

      // 2) AI 工作完毕：同时触发 4 个窗口步骤两拍收起、针脚摘要展开与 1.5s 指示针脚淡出。
      final completedTurn = makeToolReportTurn(
        finalReport: buffer.toString(),
        streaming: false,
      );
      messagesNotifier.value = [...history, userPrompt, completedTurn.message];
      generatingNotifier.value = false;
      await tester.pump();

      final lastBlockKey = ValueKey('md-block-${longReportBlocks.length - 1}');
      expect(find.byKey(lastBlockKey), findsOneWidget);
      final baselineLastBlockY = tester.getTopLeft(find.byKey(lastBlockKey)).dy;
      var prevY = baselineLastBlockY;
      var maxFrameJump = 0.0;
      var maxDriftFromBaseline = 0.0;

      // 以 16ms 步进采样 2400ms（150 帧），覆盖 160ms 延迟 + 440ms 四步折叠 + 针脚收尾切换。
      for (var frame = 0; frame < 150; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        final pos = scrollPosition(tester);
        expect(pos.outOfRange, isFalse, reason: '完工收口第 $frame 帧发生越界');
        expect(
          pos.extentAfter,
          lessThanOrEqualTo(1.0),
          reason: '完工收口第 $frame 帧脱离底部: ${pos.extentAfter}',
        );
        final currentY = tester.getTopLeft(find.byKey(lastBlockKey)).dy;
        maxFrameJump = math.max(maxFrameJump, (currentY - prevY).abs());
        maxDriftFromBaseline = math.max(
          maxDriftFromBaseline,
          (currentY - baselineLastBlockY).abs(),
        );
        prevY = currentY;
      }

      expect(
        maxFrameJump,
        lessThanOrEqualTo(0.5),
        reason: '完工收口期间末段出现帧间上下跳动: ${maxFrameJump}dp',
      );
      expect(
        maxDriftFromBaseline,
        lessThanOrEqualTo(0.5),
        reason: '完工收口期间末段累计漂移超限: ${maxDriftFromBaseline}dp',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('用户上滑阅读大段汇报中段时，AI 完工折叠上方四步与展开摘要，视口内正文 0dp 不跳动', (tester) async {
      tester.view.physicalSize = const Size(390, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final history = makeHistory(6);
      final userPrompt = ChatMessage(
        id: 'u-report',
        conversationId: 'c-stab',
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '请输出完整分析报告')],
        createdAt: baseTime,
      );

      final fullReport = longReportBlocks.join('\n\n');
      final liveTurn = makeToolReportTurn(
        finalReport: fullReport,
        streaming: true,
      );
      final repo = _MemoryToolCallRepository(liveTurn.records);
      final messagesNotifier = ValueNotifier<List<ChatMessage>>([
        ...history,
        userPrompt,
        liveTurn.message,
      ]);
      final generatingNotifier = ValueNotifier<bool>(true);
      addTearDown(messagesNotifier.dispose);
      addTearDown(generatingNotifier.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            toolCallRepositoryProvider.overrideWith((ref) async => repo),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: ValueListenableBuilder<List<ChatMessage>>(
                valueListenable: messagesNotifier,
                builder: (_, messages, _) => ValueListenableBuilder<bool>(
                  valueListenable: generatingNotifier,
                  builder: (_, isGenerating, _) => ChatTranscript(
                    conversationId: 'c-stab',
                    messages: messages,
                    isGenerating: isGenerating,
                    topPadding: 56,
                    bottomPadding: 84,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // 用户向上拖动，离开底部去阅读汇报前中段（保留下方仍有一大段正文未滑出）。
      final transcriptFinder = find.byKey(const ValueKey('transcript-c-stab'));
      await tester.drag(transcriptFinder, const Offset(0, 420));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // 选择当前正好落在视口可视区中部的某个正文块作为阅读锚点。
      const viewportTop = 72.0;
      const viewportBottom = 640.0;
      ValueKey<String>? readingBlockKey;
      double? baselineY;
      for (var i = 0; i < longReportBlocks.length; i++) {
        final key = ValueKey('md-block-$i');
        final finder = find.byKey(key);
        if (finder.evaluate().isEmpty) continue;
        final top = tester.getTopLeft(finder).dy;
        if (top >= viewportTop + 40 && top <= viewportBottom - 120) {
          readingBlockKey = key;
          baselineY = top;
          break;
        }
      }
      expect(readingBlockKey, isNotNull, reason: '应在可视区中找到正在阅读的正文块');
      expect(scrollPosition(tester).extentAfter, greaterThan(100));

      final pixelsBeforeFinish = scrollPosition(tester).pixels;

      // 此时 AI 工作完毕：上方 4 个过程步骤将在 160ms 后用 440ms 收起，针脚摘要同时展开。
      final doneTurn = makeToolReportTurn(
        finalReport: fullReport,
        streaming: false,
      );
      messagesNotifier.value = [...history, userPrompt, doneTurn.message];
      generatingNotifier.value = false;
      await tester.pump();

      var maxDrift = 0.0;
      for (var frame = 0; frame < 150; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        final pos = scrollPosition(tester);
        expect(pos.outOfRange, isFalse, reason: '阅读锚定第 $frame 帧出现越界');
        final currentY = tester.getTopLeft(find.byKey(readingBlockKey!)).dy;
        maxDrift = math.max(maxDrift, (currentY - baselineY!).abs());
      }

      // 确认上方过程确实折叠了相当高度（scroll pixels 显著减小以完成反向补偿）。
      expect(
        pixelsBeforeFinish - scrollPosition(tester).pixels,
        greaterThan(180),
        reason: '上方四步过程确实已折叠并被同帧补偿',
      );
      expect(
        maxDrift,
        lessThan(1.0),
        reason: '阅读中段期间屏幕内正文发生跳动: maxDrift=${maxDrift}dp',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('长会话尾部锚定（anchor: 1.0）下新轮次完工折叠，阅读中段正文同样 0dp 稳定', (tester) async {
      tester.view.physicalSize = const Size(390, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      // 超过 16 条历史消息触发 _tailAnchored == true（anchor: 1.0 双向视口）。
      final history = makeHistory(24, conversationId: 'c-anchored');
      final userPrompt = ChatMessage(
        id: 'u-anchored',
        conversationId: 'c-anchored',
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '长会话中请输出完整汇总汇报')],
        createdAt: baseTime,
      );
      final fullReport = longReportBlocks.join('\n\n');
      final liveTurn = makeToolReportTurn(
        finalReport: fullReport,
        streaming: true,
        conversationId: 'c-anchored',
      );
      final repo = _MemoryToolCallRepository(liveTurn.records);

      final messagesNotifier = ValueNotifier<List<ChatMessage>>(history);
      final generatingNotifier = ValueNotifier<bool>(false);
      addTearDown(messagesNotifier.dispose);
      addTearDown(generatingNotifier.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            toolCallRepositoryProvider.overrideWith((ref) async => repo),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: ValueListenableBuilder<List<ChatMessage>>(
                valueListenable: messagesNotifier,
                builder: (_, messages, _) => ValueListenableBuilder<bool>(
                  valueListenable: generatingNotifier,
                  builder: (_, isGenerating, _) => ChatTranscript(
                    conversationId: 'c-anchored',
                    messages: messages,
                    isGenerating: isGenerating,
                    topPadding: 56,
                    bottomPadding: 84,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 验证确实进入 anchor: 1.0 双向视口模式。
      final scrollView = tester.widget<CustomScrollView>(
        find.byKey(const ValueKey('transcript-c-anchored')),
      );
      expect(scrollView.anchor, 1.0);

      // 发出新轮次用户消息（激活 _pinnedTurnUserId 与动态留白）并流式吐出完整长汇报。
      messagesNotifier.value = [...history, userPrompt];
      generatingNotifier.value = true;
      for (var frame = 0; frame < 40; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }

      messagesNotifier.value = [...history, userPrompt, liveTurn.message];
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // 用户向上拖动停留在长汇报中段阅读。
      await tester.drag(
        find.byKey(const ValueKey('transcript-c-anchored')),
        const Offset(0, 420),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));

      ValueKey<String>? readingBlockKey;
      double? baselineY;
      for (var i = 0; i < longReportBlocks.length; i++) {
        final key = ValueKey('md-block-$i');
        final finder = find.byKey(key);
        if (finder.evaluate().isEmpty) continue;
        final top = tester.getTopLeft(finder).dy;
        if (top >= 112 && top <= 520) {
          readingBlockKey = key;
          baselineY = top;
          break;
        }
      }
      expect(readingBlockKey, isNotNull);

      final pixelsBeforeFinish = scrollPosition(
        tester,
        id: 'c-anchored',
      ).pixels;

      final doneTurn = makeToolReportTurn(
        finalReport: fullReport,
        streaming: false,
        conversationId: 'c-anchored',
      );
      messagesNotifier.value = [...history, userPrompt, doneTurn.message];
      generatingNotifier.value = false;
      await tester.pump();

      var maxDrift = 0.0;
      for (var frame = 0; frame < 150; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        final pos = scrollPosition(tester, id: 'c-anchored');
        expect(pos.outOfRange, isFalse, reason: 'anchor:1.0 第 $frame 帧越界');
        final currentY = tester.getTopLeft(find.byKey(readingBlockKey!)).dy;
        maxDrift = math.max(maxDrift, (currentY - baselineY!).abs());
      }

      expect(
        pixelsBeforeFinish - scrollPosition(tester, id: 'c-anchored').pixels,
        greaterThan(180),
      );
      expect(
        maxDrift,
        lessThan(1.0),
        reason: 'anchor:1.0 阅读中段期间发生跳动: maxDrift=${maxDrift}dp',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('用户回看遥远历史消息时，活跃回合完工折叠绝不误补偿干扰历史阅读', (tester) async {
      tester.view.physicalSize = const Size(390, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final history = makeHistory(24);
      final userPrompt = ChatMessage(
        id: 'u-report',
        conversationId: 'c-stab',
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '执行长任务')],
        createdAt: baseTime,
      );
      final fullReport = longReportBlocks.join('\n\n');
      final liveTurn = makeToolReportTurn(
        finalReport: fullReport,
        streaming: true,
      );
      final repo = _MemoryToolCallRepository(liveTurn.records);
      final messagesNotifier = ValueNotifier<List<ChatMessage>>([
        ...history,
        userPrompt,
        liveTurn.message,
      ]);
      final generatingNotifier = ValueNotifier<bool>(true);
      addTearDown(messagesNotifier.dispose);
      addTearDown(generatingNotifier.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            toolCallRepositoryProvider.overrideWith((ref) async => repo),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: ValueListenableBuilder<List<ChatMessage>>(
                valueListenable: messagesNotifier,
                builder: (_, messages, _) => ValueListenableBuilder<bool>(
                  valueListenable: generatingNotifier,
                  builder: (_, isGenerating, _) => ChatTranscript(
                    conversationId: 'c-stab',
                    messages: messages,
                    isGenerating: isGenerating,
                    topPadding: 56,
                    bottomPadding: 84,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // 大幅上滑远离活跃回合，停留在历史消息区域。
      final transcriptFinder = find.byKey(const ValueKey('transcript-c-stab'));
      for (var drag = 0; drag < 6; drag++) {
        await tester.drag(transcriptFinder, const Offset(0, 500));
        await tester.pump();
      }
      await tester.pump(const Duration(milliseconds: 100));

      // 找到当前停在视口内的一条历史消息。
      ValueKey<String>? historyAnchorKey;
      double? baselineY;
      for (var i = 0; i < 24; i++) {
        final key = ValueKey('hist-$i');
        final finder = find.byKey(key);
        if (finder.evaluate().isEmpty) continue;
        final top = tester.getTopLeft(finder).dy;
        if (top >= 80 && top <= 560) {
          historyAnchorKey = key;
          baselineY = top;
          break;
        }
      }
      expect(historyAnchorKey, isNotNull, reason: '应停留在历史消息阅读区');

      final doneTurn = makeToolReportTurn(
        finalReport: fullReport,
        streaming: false,
      );
      messagesNotifier.value = [...history, userPrompt, doneTurn.message];
      generatingNotifier.value = false;
      await tester.pump();

      var maxDrift = 0.0;
      for (var frame = 0; frame < 80; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        final currentY = tester.getTopLeft(find.byKey(historyAnchorKey!)).dy;
        maxDrift = math.max(maxDrift, (currentY - baselineY!).abs());
      }

      expect(
        maxDrift,
        lessThanOrEqualTo(0.5),
        reason: '阅读遥远历史时被下方活跃回合折叠误补偿干扰: ${maxDrift}dp',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('手动展开/收起历史过程面板不受自动锚点拦截干扰', (tester) async {
      tester.view.physicalSize = const Size(390, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final doneTurn = makeToolReportTurn(
        finalReport: longReportBlocks.take(4).join('\n\n'),
        streaming: false,
      );
      final repo = _MemoryToolCallRepository(doneTurn.records);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            toolCallRepositoryProvider.overrideWith((ref) async => repo),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: ChatTranscript(
                conversationId: 'c-stab',
                messages: [
                  ChatMessage(
                    id: 'u-1',
                    conversationId: 'c-stab',
                    role: ChatRole.user,
                    status: MessageStatus.completed,
                    parts: const [TextPart(text: '检查')],
                    createdAt: baseTime,
                  ),
                  doneTurn.message,
                ],
                isGenerating: false,
                topPadding: 56,
                bottomPadding: 84,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 上滑到顶部以便看到针脚汇总行。
      await tester.drag(
        find.byKey(const ValueKey('transcript-c-stab')),
        const Offset(0, 400),
      );
      await tester.pumpAndSettle();

      final toggle = find.byKey(const ValueKey('turn-stitch-toggle'));
      expect(toggle, findsOneWidget);
      final answerBeforeExpandY = tester
          .getTopLeft(find.byKey(const ValueKey('turn-final-answer-row')))
          .dy;

      // 点按针脚展开历史过程：最终回答应被自然推向下方，而非被自动锚点拉回。
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(find.text('收起过程'), findsOneWidget);
      final answerAfterExpandY = tester
          .getTopLeft(find.byKey(const ValueKey('turn-final-answer-row')))
          .dy;
      expect(answerAfterExpandY, greaterThan(answerBeforeExpandY + 120));

      // 再次点击收起历史过程：自然回位。
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(find.text('收起过程'), findsNothing);
      final answerAfterCollapseY = tester
          .getTopLeft(find.byKey(const ValueKey('turn-final-answer-row')))
          .dy;
      expect(answerAfterCollapseY, closeTo(answerBeforeExpandY, 2.0));
      expect(tester.takeException(), isNull);
    });

    testWidgets('纯问答超长流式回复（>2000 字）完成瞬间不拆切片、不重建气泡且零高度跳动', (tester) async {
      tester.view.physicalSize = const Size(390, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final giantText = List.generate(
        24,
        (i) =>
            '### 第 ${i + 1} 节长篇纯文本汇报\n这是用于验证超长纯文本流式回复在跨过 1800 字阈值后完成收口时，不触发虚拟化拆片、不重建气泡、不跳高度的完整段落说明内容。',
      ).join('\n\n');
      expect(
        giantText.length,
        greaterThan(ChatMarkdownBlocks.virtualizeThresholdChars),
      );

      final userMsg = ChatMessage(
        id: 'u-giant',
        conversationId: 'c-giant',
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '写一份超长汇报')],
        createdAt: baseTime,
      );
      final liveMsg = ChatMessage(
        id: 'a-giant',
        conversationId: 'c-giant',
        role: ChatRole.assistant,
        status: MessageStatus.streaming,
        modelLabel: '相月',
        parts: [TextPart(text: giantText)],
        createdAt: baseTime,
      );

      final messagesNotifier = ValueNotifier<List<ChatMessage>>([
        userMsg,
        liveMsg,
      ]);
      final generatingNotifier = ValueNotifier<bool>(true);
      addTearDown(messagesNotifier.dispose);
      addTearDown(generatingNotifier.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: ValueListenableBuilder<List<ChatMessage>>(
              valueListenable: messagesNotifier,
              builder: (_, messages, _) => ValueListenableBuilder<bool>(
                valueListenable: generatingNotifier,
                builder: (_, isGenerating, _) => ChatTranscript(
                  conversationId: 'c-giant',
                  messages: messages,
                  isGenerating: isGenerating,
                  topPadding: 56,
                  bottomPadding: 84,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));

      // 统一 Sliver 虚拟化：超长流式回复在生成中即按稳定 blockId 切片虚拟化，
      // 切换为 completed 时复用同一批 Sliver Element 且零高度跳动。
      final visibleSlicesBefore = tester
          .widgetList<MessageMarkdownSlice>(find.byType(MessageMarkdownSlice))
          .toList();
      expect(visibleSlicesBefore, isNotEmpty);
      final trackedKey = visibleSlicesBefore.last.key!;
      final trackedElement = tester.element(find.byKey(trackedKey));
      final sliceHeightBefore = tester.getSize(find.byKey(trackedKey)).height;

      // 切换为 completed：保持同一个 MessageMarkdownSlice Element 且零高度跳动。
      messagesNotifier.value = [
        userMsg,
        liveMsg.copyWith(status: MessageStatus.completed),
      ];
      generatingNotifier.value = false;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));

      expect(find.byType(MessageMarkdownSlice), findsWidgets);
      expect(
        identical(tester.element(find.byKey(trackedKey)), trackedElement),
        isTrue,
      );
      expect(
        tester.getSize(find.byKey(trackedKey)).height,
        closeTo(sliceHeightBefore, 0.01),
      );
      expect(scrollPosition(tester, id: 'c-giant').outOfRange, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('纯问答带思考面板在思考预览 460ms 自动收起期间，阅读态正文 0dp 不跳动', (tester) async {
      tester.view.physicalSize = const Size(390, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final history = makeHistory(6, conversationId: 'c-think');
      final userMsg = ChatMessage(
        id: 'u-think',
        conversationId: 'c-think',
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '深度分析并给结论')],
        createdAt: baseTime,
      );
      final reasoningText = List.generate(
        8,
        (i) => '思考推演第 ${i + 1} 行：正在权衡边界条件与最优架构实现路径。',
      ).join('\n');
      final answerText = longReportBlocks.take(9).join('\n\n');

      // 阶段 1：思考仍处于流式预览中（4 行预览窗打开），同时正文已流出多段。
      final thinkingLiveMsg = ChatMessage(
        id: 'a-think',
        conversationId: 'c-think',
        role: ChatRole.assistant,
        status: MessageStatus.streaming,
        modelLabel: '相月',
        parts: [
          ReasoningPart(publicText: reasoningText, startedAt: baseTime),
          TextPart(text: answerText),
        ],
        createdAt: baseTime,
      );
      // 先以纯思考态挂载使 ThinkingPanel 进入 live 预览，再追加正文。
      final onlyThinking = thinkingLiveMsg.copyWith(
        parts: [ReasoningPart(publicText: reasoningText, startedAt: baseTime)],
      );

      final messagesNotifier = ValueNotifier<List<ChatMessage>>([
        ...history,
        userMsg,
        onlyThinking,
      ]);
      final generatingNotifier = ValueNotifier<bool>(true);
      addTearDown(messagesNotifier.dispose);
      addTearDown(generatingNotifier.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: ValueListenableBuilder<List<ChatMessage>>(
              valueListenable: messagesNotifier,
              builder: (_, messages, _) => ValueListenableBuilder<bool>(
                valueListenable: generatingNotifier,
                builder: (_, isGenerating, _) => ChatTranscript(
                  conversationId: 'c-think',
                  messages: messages,
                  isGenerating: isGenerating,
                  topPadding: 56,
                  bottomPadding: 84,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // 切入正文流式（思考结束并开始 460ms 收起预览窗之前先保持思考展开、再同时流式正文）：
      // 先给正文一段后上滑进入阅读模式，随后思考完成（durationMs 落定），触发 460ms 自动收起。
      messagesNotifier.value = [...history, userMsg, thinkingLiveMsg];
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));

      await tester.drag(
        find.byKey(const ValueKey('transcript-c-think')),
        const Offset(0, 320),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      ValueKey<String>? readingBlockKey;
      double? baselineY;
      for (var i = 0; i < 9; i++) {
        final key = ValueKey('md-block-$i');
        final finder = find.byKey(key);
        if (finder.evaluate().isEmpty) continue;
        final top = tester.getTopLeft(finder).dy;
        if (top >= 120 && top <= 540) {
          readingBlockKey = key;
          baselineY = top;
          break;
        }
      }
      expect(readingBlockKey, isNotNull);

      // 思考落定并完成回答，预览窗在 460ms 内自动收起。
      messagesNotifier.value = [
        ...history,
        userMsg,
        thinkingLiveMsg.copyWith(
          status: MessageStatus.completed,
          parts: [
            ReasoningPart(publicText: reasoningText, durationMs: 3200),
            TextPart(text: answerText),
          ],
        ),
      ];
      generatingNotifier.value = false;
      await tester.pump();

      var maxDrift = 0.0;
      for (var frame = 0; frame < 40; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        final currentY = tester.getTopLeft(find.byKey(readingBlockKey!)).dy;
        maxDrift = math.max(maxDrift, (currentY - baselineY!).abs());
      }

      expect(maxDrift, lessThan(1.0));
      expect(tester.takeException(), isNull);
    });
  });

  group('落库异步空窗桥接稳定性 (ChatProjectionCache)', () {
    test('流式覆盖撤下而数据库仍滞留旧 streaming 快照时不回退正文，终态或切会话后立即释放', () {
      final cache = ChatProjectionCache();
      final conv1 = Conversation(
        id: 'c1',
        title: '会话1',
        createdAt: baseTime,
        updatedAt: baseTime,
      );
      final conv2 = Conversation(
        id: 'c2',
        title: '会话2',
        createdAt: baseTime,
        updatedAt: baseTime,
      );
      final user = ChatMessage(
        id: 'u1',
        conversationId: 'c1',
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '汇报')],
        createdAt: baseTime,
      );
      // 模拟数据库仍停留在 100ms 节流前的较短快照。
      final staleDbAssistant = ChatMessage(
        id: 'a1',
        conversationId: 'c1',
        role: ChatRole.assistant,
        status: MessageStatus.streaming,
        parts: const [TextPart(text: '前两段旧快照')],
        createdAt: baseTime,
      );
      final staleBranch = [user, staleDbAssistant];
      final staleThread = ConversationThread(
        conversation: conv1,
        messages: staleBranch,
        branch: staleBranch,
        currentMessageId: staleDbAssistant.id,
      );

      final fullParts = const [TextPart(text: '前两段旧快照\n\n第三段完整收尾汇报内容')];

      // 1) 流式活跃期：展示完整流式正文。
      final liveState = ChatState(
        activeConversationId: 'c1',
        runningConversationId: 'c1',
        isGenerating: true,
        streamingMessageId: 'a1',
        streamingParts: fullParts,
      );
      final liveProjected = cache.resolve(staleThread, liveState);
      expect(liveProjected.last.text, '前两段旧快照\n\n第三段完整收尾汇报内容');

      // 2) 流式结束事件已清空 streamingParts，但 Drift watch 尚未推来 completed 快照：
      // 必须继续桥接最后完整正文，绝不回退到「前两段旧快照」。
      final finishedState = const ChatState(
        activeConversationId: 'c1',
        isGenerating: false,
      );
      final bridged = cache.resolve(staleThread, finishedState);
      expect(bridged.last.text, '前两段旧快照\n\n第三段完整收尾汇报内容');

      // 3) Drift watch 推来 completed 终态快照：桥接释放，直接展示终态。
      final settledAssistant = staleDbAssistant.copyWith(
        parts: fullParts,
        status: MessageStatus.completed,
      );
      final settledBranch = [user, settledAssistant];
      final settledThread = ConversationThread(
        conversation: conv1,
        messages: settledBranch,
        branch: settledBranch,
        currentMessageId: settledAssistant.id,
      );
      final settled = cache.resolve(settledThread, finishedState);
      expect(settled.last.status, MessageStatus.completed);
      expect(settled.last.text, '前两段旧快照\n\n第三段完整收尾汇报内容');

      // 4) 切到新会话时同样立即清空桥接，不串台到别的会话。
      final live2 = cache.resolve(staleThread, liveState);
      expect(live2.last.text, '前两段旧快照\n\n第三段完整收尾汇报内容');
      final otherAssistant = ChatMessage(
        id: 'a2',
        conversationId: 'c2',
        role: ChatRole.assistant,
        status: MessageStatus.streaming,
        parts: const [TextPart(text: '另一会话内容')],
        createdAt: baseTime,
      );
      final otherThread = ConversationThread(
        conversation: conv2,
        messages: [otherAssistant],
        branch: [otherAssistant],
        currentMessageId: otherAssistant.id,
      );
      final switched = cache.resolve(
        otherThread,
        const ChatState(activeConversationId: 'c2', isGenerating: false),
      );
      expect(switched.last.text, '另一会话内容');
    });
  });

  group('深色主题 + 大字缩放 + 减少动效稳定性', () {
    testWidgets('墨纸深色主题 + 2.0x 字号下长篇汇报流式完成零溢出、零回缩、零跳动', (tester) async {
      tester.view.physicalSize = const Size(390, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      for (final disableAnimations in const [false, true]) {
        final fullReport = longReportBlocks.join('\n\n');
        final liveTurn = makeToolReportTurn(
          finalReport: fullReport,
          streaming: true,
          conversationId: 'c-dark-$disableAnimations',
        );
        final repo = _MemoryToolCallRepository(liveTurn.records);
        final userMsg = ChatMessage(
          id: 'u-dark',
          conversationId: 'c-dark-$disableAnimations',
          role: ChatRole.user,
          status: MessageStatus.completed,
          parts: const [TextPart(text: '深色大字核验')],
          createdAt: baseTime,
        );
        final messagesNotifier = ValueNotifier<List<ChatMessage>>([
          userMsg,
          liveTurn.message,
        ]);
        final generatingNotifier = ValueNotifier<bool>(true);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              toolCallRepositoryProvider.overrideWith((ref) async => repo),
            ],
            child: MaterialApp(
              theme: AppTheme.dark(),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: const TextScaler.linear(2.0),
                  disableAnimations: disableAnimations,
                ),
                child: child!,
              ),
              home: Scaffold(
                body: ValueListenableBuilder<List<ChatMessage>>(
                  valueListenable: messagesNotifier,
                  builder: (_, messages, _) => ValueListenableBuilder<bool>(
                    valueListenable: generatingNotifier,
                    builder: (_, isGenerating, _) => ChatTranscript(
                      conversationId: 'c-dark-$disableAnimations',
                      messages: messages,
                      isGenerating: isGenerating,
                      topPadding: 56,
                      bottomPadding: 84,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 32));

        final mdHeightBefore = tester
            .getSize(find.byKey(const ValueKey('message-markdown')))
            .height;

        final doneTurn = makeToolReportTurn(
          finalReport: fullReport,
          streaming: false,
          conversationId: 'c-dark-$disableAnimations',
        );
        messagesNotifier.value = [userMsg, doneTurn.message];
        generatingNotifier.value = false;
        await tester.pump();

        for (var frame = 0; frame < 60; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          final pos = scrollPosition(tester, id: 'c-dark-$disableAnimations');
          expect(pos.outOfRange, isFalse);
          expect(pos.extentAfter, lessThanOrEqualTo(1.0));
        }

        expect(
          tester.getSize(find.byKey(const ValueKey('message-markdown'))).height,
          closeTo(mdHeightBefore, 0.01),
        );
        expect(tester.takeException(), isNull);

        messagesNotifier.dispose();
        generatingNotifier.dispose();
      }
    });
  });
}
