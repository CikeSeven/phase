import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_motion.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/features/chat/choreography_primitives.dart';
import 'package:phase/features/chat/message_bubble.dart';
import 'package:phase/features/chat/qiaoyue_thread_rail.dart';
import 'package:phase/features/chat/thinking_panel.dart';
import 'package:phase/features/chat/tool_call_card.dart';
import 'package:phase/features/chat/turn_choreography.dart';
import 'package:phase/features/chat/turn_section_widgets.dart';

void main() {
  group('parseActiveThinkingSlice', () {
    test('无小节标题时原样保留纯思考文本', () {
      const raw = '先查看实现\n再确认滚动行为';
      final slice = parseActiveThinkingSlice(raw);
      expect(slice.heading, isNull);
      expect(slice.body, raw);
      expect(slice.sectionIndex, 0);
    });

    test('识别独立加粗与 Markdown 小节标题，并切换至最新小节', () {
      const raw =
          '**分析现状：**\n\n旧逻辑每帧追底。\n\n'
          '### **设计方案**\n\n改用五行窗口与保留末行步进。';
      final slice = parseActiveThinkingSlice(raw);
      expect(slice.heading, '设计方案');
      expect(slice.body, '改用五行窗口与保留末行步进。');
      expect(slice.sectionIndex, 2);
    });

    test('排除行内加粗、多段加粗、未换行半截标题与超长加粗段落', () {
      final longBold = '**${'很长的小节正文' * 15}**\n下一行';
      for (final sample in [
        '需要修改 **LiveThinkingWindow** 这个类\n下一行',
        '**A** 和 **B**\n下一行',
        '**正在流式吐出的标题**',
        longBold,
      ]) {
        final slice = parseActiveThinkingSlice(sample);
        expect(slice.heading, isNull, reason: '不应误识别为小节标题: $sample');
        expect(slice.body, sample);
        expect(slice.sectionIndex, 0);
      }
    });

    test('新标题刚以换行结束且正文尚未到达时返回新标题与空正文', () {
      const raw = '**第一步**\n已经看完代码\n\n**第二步**\n';
      final slice = parseActiveThinkingSlice(raw);
      expect(slice.heading, '第二步');
      expect(slice.body, isEmpty);
      expect(slice.sectionIndex, 2);
    });
  });

  group('computeThinkingPostStreamHold 与 extractThinkingHoldTail', () {
    test('停留时长随内容阅读重量单调递增并严格落在 1.5s ~ 2.5s', () {
      final emptyHold = computeThinkingPostStreamHold('');
      final shortHold = computeThinkingPostStreamHold('先核对输入。');
      final mediumHold = computeThinkingPostStreamHold(
        '第一行检查参数边界与默认值\n第二行确认滚动动画曲线是否连贯\n第三行验证思考结束后的排空时机',
      );
      final denseHold = computeThinkingPostStreamHold(
        List.generate(
          6,
          (i) => '第 $i 行：详细推演多阶段状态切换、缓存一致性与异常恢复边界条件。',
        ).join('\n'),
      );

      expect(emptyHold, AppMotion.thinkingHoldMin);
      expect(shortHold.inMilliseconds, inInclusiveRange(1500, 1650));
      expect(mediumHold.inMilliseconds, inInclusiveRange(1800, 2350));
      expect(denseHold, AppMotion.thinkingHoldMax);
      expect(shortHold <= mediumHold, isTrue);
      expect(mediumHold <= denseHold, isTrue);
    });

    test('按末尾排空行数截取停留评估片段，且不截断 UTF-16 代理对', () {
      final body = List.generate(
        10,
        (i) => '推演结论第 $i 行：说明关键细节与边界条件。',
      ).join('\n');
      final oneLine = extractThinkingHoldTail(
        body: body,
        visibleLines: 5,
        hasScrolled: true,
        drainedLinesAfterStop: 1,
      );
      final threeLines = extractThinkingHoldTail(
        body: body,
        visibleLines: 5,
        hasScrolled: true,
        drainedLinesAfterStop: 3,
      );
      expect(threeLines.length, greaterThan(oneLine.length));

      final withEmoji = '${'思考内容' * 40}🚀验证代理对安全';
      final tail = extractThinkingHoldTail(
        body: withEmoji,
        visibleLines: 5,
        hasScrolled: true,
        drainedLinesAfterStop: 0,
      );
      expect(tail.isNotEmpty, isTrue);
      expect(tail.endsWith('验证代理对安全'), isTrue);
    });
  });

  group('LiveThinkingWindow', () {
    testWidgets('多行思考时默认封顶 5 行高度（100dp）并支持系统字号缩放', (tester) async {
      final longText = List.generate(14, (i) => '推演思考第 $i 行内容').join('\n');

      for (final scale in [1.0, 1.5]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                disableAnimations: true,
                textScaler: TextScaler.linear(scale),
              ),
              child: child!,
            ),
            home: Scaffold(
              body: SizedBox(
                width: 320,
                child: LiveThinkingWindow(text: longText, streaming: true),
              ),
            ),
          ),
        );
        await tester.pump();

        final scrollRect = tester.getRect(find.byType(SingleChildScrollView));
        final expectedHeight = (scale * 20 * 5).ceilToDouble();
        expect(scrollRect.height, closeTo(expectedHeight, 0.5));
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('新内容堆积后以平滑动画步进并保留旧内容最后一行，禁止突然整屏跳变', (tester) async {
      final text = ValueNotifier(
        List.generate(16, (i) => '推演第 $i 行').join('\n'),
      );
      addTearDown(text.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SizedBox(
              width: 320,
              child: ValueListenableBuilder<String>(
                valueListenable: text,
                builder: (_, value, _) =>
                    LiveThinkingWindow(text: value, streaming: true),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      ScrollPosition bodyPos() => tester
          .widget<SingleChildScrollView>(find.byType(SingleChildScrollView))
          .controller!
          .position;

      // 16 行（320dp）在 5 行视口（100dp）下溢出 220dp，初始停在首屏（第 0~4 行）。
      expect(bodyPos().viewportDimension, closeTo(100, 0.5));
      expect(bodyPos().maxScrollExtent, closeTo(220, 1.0));
      expect(bodyPos().pixels, 0);

      // 停留期内继续高速追加到 24 行，视口仍保持静止方便阅读。
      await tester.pump(const Duration(milliseconds: 220));
      text.value = List.generate(24, (i) => '推演第 $i 行').join('\n');
      await tester.pump(const Duration(milliseconds: 120));
      expect(bodyPos().pixels, 0);

      // 大量堆积触发赶进度停留（420ms），到达阈值后进入约 310ms 轻快平滑滑行。
      await tester.pump(const Duration(milliseconds: 100));
      // 动画中途（起手轻快滑行约 90ms）处于连续平滑过渡中，不会瞬间跳到末尾。
      await tester.pump(const Duration(milliseconds: 90));
      expect(bodyPos().pixels, greaterThan(15));
      expect(bodyPos().pixels, lessThan(75));

      // 第一拍结束：推进 4 行（80dp），旧屏末行（第 4 行）正好停留在新屏首行（y=80dp）。
      await tester.pump(const Duration(milliseconds: 260));
      expect(bodyPos().pixels, closeTo(80.0, 0.5));

      // 第二拍再次推进 4 行（80dp -> 160dp），继续保留上一屏末行（第 8 行）。
      await tester.pump(AppMotion.thinkingStepDwellCatchUp);
      await tester.pump(AppMotion.thinkingStepScroll);
      await tester.pump(const Duration(milliseconds: 60));
      expect(bodyPos().pixels, closeTo(160.0, 0.5));

      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    });

    testWidgets('识别小节标题后首行锚定标题、下方 4 行展示正文，切节不塌陷高度', (tester) async {
      final text = ValueNotifier(
        '**分析滚动问题**\n'
        '${List.generate(9, (i) => '第一小节正文第 $i 行').join('\n')}',
      );
      addTearDown(text.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: Scaffold(
            body: SizedBox(
              width: 320,
              child: ValueListenableBuilder<String>(
                valueListenable: text,
                builder: (_, value, _) =>
                    LiveThinkingWindow(text: value, streaming: true),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('分析滚动问题'), findsOneWidget);
      final totalHeightBefore = tester
          .getSize(find.byType(LiveThinkingWindow))
          .height;
      final bodyHeight = tester
          .getSize(find.byType(SingleChildScrollView))
          .height;
      // 1 行标题（20dp）+ 4 行正文（80dp）= 100dp（加底部 6dp 间距为 106dp）。
      expect(bodyHeight, closeTo(80, 0.5));
      expect(totalHeightBefore, closeTo(106, 0.5));

      // 切换到新小节且仅有 1 行正文时，锚定标题更新、正文重置到顶且整体高度不回缩抖动。
      text.value = '${text.value}\n\n**编写验证测试**\n刚进入第二小节';
      await tester.pump();
      await tester.pump();

      expect(find.text('编写验证测试'), findsOneWidget);
      expect(find.text('刚进入第二小节'), findsOneWidget);
      final totalHeightAfter = tester
          .getSize(find.byType(LiveThinkingWindow))
          .height;
      expect(totalHeightAfter, closeTo(totalHeightBefore, 0.5));
      final pos = tester
          .widget<SingleChildScrollView>(find.byType(SingleChildScrollView))
          .controller!
          .position;
      expect(pos.pixels, 0);
    });

    testWidgets('点按预览区右侧任意位置即可触发 onTap 展开回调', (tester) async {
      var taps = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: Scaffold(
            body: SizedBox(
              width: 320,
              child: LiveThinkingWindow(
                text: '短思考内容',
                streaming: true,
                onTap: () => taps++,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final rect = tester.getRect(find.byType(LiveThinkingWindow));
      await tester.tapAt(Offset(rect.right - 12, rect.center.dy));
      await tester.pump();
      expect(taps, 1);
    });
  });

  group('思考结束后排空末尾堆积行与 1.5s ~ 2.5s 停留关闭', () {
    testWidgets('末尾堆积 3 行后思考结束：先平滑展示全部 3 行并停留 1.5~2.5s，再起手即收关闭面板', (
      tester,
    ) async {
      final state = ValueNotifier<({String text, bool streaming})>((
        text: List.generate(
          8,
          (i) => '深度思考第 ${i + 1} 行：核对滚动与结束停留逻辑。',
        ).join('\n'),
        streaming: true,
      ));
      addTearDown(state.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SizedBox(
              width: 340,
              child: ValueListenableBuilder<({String text, bool streaming})>(
                valueListenable: state,
                builder: (_, current, _) => ThinkingPanel(
                  reasoning: current.text,
                  streaming: current.streaming,
                  duration: const Duration(seconds: 3),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final previewFinder = find.byKey(const ValueKey('thinking-live-window'));
      expect(previewFinder, findsOneWidget);
      ScrollPosition bodyPos() => tester
          .widget<SingleChildScrollView>(find.byType(SingleChildScrollView))
          .controller!
          .position;
      // 前 5 行正在展示，后面堆积了 3 行（60dp）。
      expect(bodyPos().pixels, 0);
      expect(bodyPos().maxScrollExtent, closeTo(60, 1.0));

      // 仅过 300ms 思考即结束：不应直接关闭，而应先平滑把后 3 行滚入视野。
      await tester.pump(const Duration(milliseconds: 300));
      state.value = (text: state.value.text, streaming: false);
      await tester.pump();

      expect(previewFinder, findsOneWidget);
      expect(find.text('已思考 3.0 秒'), findsOneWidget);

      // 3 行排空动画耗时约 275ms：先 pump 一帧启动 Ticker，再推进 90ms 验证轻快平滑滑行。
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      expect(bodyPos().pixels, greaterThan(15));
      expect(bodyPos().pixels, lessThan(55));
      await tester.pump(const Duration(milliseconds: 220));
      expect(bodyPos().pixels, closeTo(bodyPos().maxScrollExtent, 0.5));
      expect(previewFinder, findsOneWidget);

      final fullPreviewHeight = tester
          .getSize(find.byType(QiaoyueCollapsible).first)
          .height;
      expect(fullPreviewHeight, greaterThan(95));

      // 停留期内（1.4s）仍保持打开，方便完整阅读最后 3 行。
      await tester.pump(const Duration(milliseconds: 1400));
      expect(previewFinder, findsOneWidget);
      expect(
        tester.getSize(find.byType(QiaoyueCollapsible).first).height,
        closeTo(fullPreviewHeight, 0.5),
      );

      // 超过 2.5s 上限后触发收起，并验证收起起手即动（20% 时长内已收掉 > 40%）。
      await tester.pump(const Duration(milliseconds: 1150));
      await tester.pump(const Duration(milliseconds: 90));
      final collapsingHeight = tester
          .getSize(find.byType(QiaoyueCollapsible).first)
          .height;
      expect(collapsingHeight, lessThan(fullPreviewHeight * 0.6));

      await tester.pumpAndSettle();
      expect(previewFinder, findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('短思考与满屏思考结束后停留时长区分明显且都在 1.5s ~ 2.5s 范围内', (tester) async {
      Future<void> pumpPanel(
        ValueNotifier<({String text, bool streaming})> state,
      ) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: SizedBox(
                width: 340,
                child: ValueListenableBuilder<({String text, bool streaming})>(
                  valueListenable: state,
                  builder: (_, current, _) => ThinkingPanel(
                    reasoning: current.text,
                    streaming: current.streaming,
                    duration: const Duration(seconds: 2),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
      }

      // 1) 极短单行思考：约 1.5s 后即开始关闭，1.65s + 500ms 应完全收起。
      final shortState = ValueNotifier<({String text, bool streaming})>((
        text: '先核对参数。',
        streaming: true,
      ));
      addTearDown(shortState.dispose);
      await pumpPanel(shortState);
      shortState.value = (text: shortState.value.text, streaming: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1400));
      expect(
        find.byKey(const ValueKey('thinking-live-window')),
        findsOneWidget,
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('thinking-live-window')), findsNothing);

      // 2) 满 5 行稠密思考（单行不折行）：在 2.1s 时仍未关闭，超过 2.5s 后才关闭。
      final denseText = List.generate(
        5,
        (i) => '第${i + 1}行完整推演多模块边界条件与交互节奏细节',
      ).join('\n');
      final denseState = ValueNotifier<({String text, bool streaming})>((
        text: denseText,
        streaming: true,
      ));
      addTearDown(denseState.dispose);
      await pumpPanel(denseState);
      denseState.value = (text: denseState.value.text, streaming: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 2100));
      expect(
        find.byKey(const ValueKey('thinking-live-window')),
        findsOneWidget,
      );
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('thinking-live-window')), findsNothing);
    });

    testWidgets('结束停留期间点击可立即展开全文；重新恢复流式则取消关闭计时', (tester) async {
      final state = ValueNotifier<({String text, bool streaming})>((
        text: '第一行思考\n第二行思考\n第三行思考',
        streaming: true,
      ));
      addTearDown(state.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: SizedBox(
              width: 340,
              child: ValueListenableBuilder<({String text, bool streaming})>(
                valueListenable: state,
                builder: (_, current, _) => ThinkingPanel(
                  reasoning: current.text,
                  streaming: current.streaming,
                  duration: const Duration(seconds: 2),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // 结束思考进入停留，600ms 后又恢复流式 -> 取消关闭计时并继续保持打开。
      state.value = (text: state.value.text, streaming: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      state.value = (text: '${state.value.text}\n第四行继续推演', streaming: true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 2600));
      expect(
        find.byKey(const ValueKey('thinking-live-window')),
        findsOneWidget,
      );

      // 再次结束并在停留期间点按预览窗：立即展开全文并收起预览窗。
      state.value = (text: state.value.text, streaming: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const ValueKey('thinking-live-window')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('thinking-live-window')), findsNothing);
      expect(find.byType(ExpandedThinkingBody), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('思考行全宽点击与流式展开增强', () {
    testWidgets('ThinkingPanel 流式期间点按预览窗右侧可展开全文，收起后点按标题右侧也可展开', (tester) async {
      final streaming = ValueNotifier(true);
      addTearDown(streaming.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: Scaffold(
            body: SizedBox(
              width: 340,
              child: ValueListenableBuilder<bool>(
                valueListenable: streaming,
                builder: (_, live, _) => ThinkingPanel(
                  reasoning: '流式推演第一行\n流式推演第二行',
                  streaming: live,
                  duration: const Duration(seconds: 2),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final previewFinder = find.byKey(const ValueKey('thinking-live-window'));
      expect(previewFinder, findsOneWidget);
      final previewRect = tester.getRect(previewFinder);
      await tester.tapAt(Offset(previewRect.right - 16, previewRect.center.dy));
      await tester.pump();

      expect(previewFinder, findsNothing);
      expect(find.byType(ExpandedThinkingBody), findsOneWidget);

      // 再次点击标题行右侧空白处收起。
      final panelRect = tester.getRect(find.byType(ThinkingPanel));
      await tester.tapAt(Offset(panelRect.right - 20, panelRect.top + 18));
      await tester.pump();
      expect(find.byType(ExpandedThinkingBody), findsNothing);
    });

    testWidgets('多步阶段思考行横向可点击范围与工具卡片完全一致，默认展示 5 行预览且浅深主题均可点右侧展开', (
      tester,
    ) async {
      final stored = ToolCallRecord(
        id: 'call-1',
        runId: 'run-1',
        assistantMessageId: 'm1',
        toolName: 'shell',
        arguments: const {'command': 'echo hi'},
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.allow,
        result: '{"stdout":"hi","stderr":"","exitCode":0}',
        status: ToolCallStatus.succeeded,
        createdAt: DateTime(2026),
      );
      final multiLineReasoning = List.generate(
        8,
        (i) => '阶段思考内容第 ${i + 1} 行',
      ).join('\n');

      for (final theme in [AppTheme.light(), AppTheme.dark()]) {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              toolCallRecordProvider('call-1')
                  .overrideWith((ref) => Stream.value(stored)),
            ],
            child: MaterialApp(
              theme: theme,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(disableAnimations: true),
                child: child!,
              ),
              home: Scaffold(
                body: ListView(
                  children: [
                    MessageBubble(
                      message: ChatMessage(
                        id: 'm1',
                        conversationId: 'c1',
                        role: ChatRole.assistant,
                        status: MessageStatus.streaming,
                        createdAt: DateTime(2026),
                        parts: [
                          ReasoningPart(
                            publicText: multiLineReasoning,
                            durationMs: 2400,
                          ),
                          const TextPart(text: '先检查环境配置。'),
                          const ToolCallPart(toolCallId: 'call-1'),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final thinkingToggle = find.byKey(
          const ValueKey('process-thinking-toggle-think-m1-0'),
        );
        final toolCard = find.byKey(const ValueKey('tool-card-call-1'));
        expect(thinkingToggle, findsOneWidget);
        expect(toolCard, findsOneWidget);

        final thinkingRect = tester.getRect(thinkingToggle);
        final toolRect = tester.getRect(toolCard);
        expect(thinkingRect.left, closeTo(toolRect.left, 0.5));
        expect(thinkingRect.right, closeTo(toolRect.right, 0.5));

        // 滚动窗口内默认展示 5 行预览（100dp + 10dp 底部间距）；点击最右侧可切换钉住全文与回到预览。
        final peekFinder = find.byKey(
          const ValueKey('process-thinking-peek-think-m1-0'),
        );
        expect(peekFinder, findsOneWidget);
        expect(tester.getSize(peekFinder).height, closeTo(110, 0.5));
        expect(
          find.byKey(const ValueKey('process-thinking-full-think-m1-0')),
          findsNothing,
        );
        await tester.tapAt(
          Offset(thinkingRect.right - 16, thinkingRect.center.dy),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('process-thinking-full-think-m1-0')),
          findsOneWidget,
        );
        expect(find.text(multiLineReasoning), findsOneWidget);

        await tester.tapAt(
          Offset(thinkingRect.right - 16, thinkingRect.center.dy),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('process-thinking-full-think-m1-0')),
          findsNothing,
        );
        expect(peekFinder, findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('ProcessThinkingRow 展开完整思考后手动上滑暂停贴底，流式增量不再拉回', (tester) async {
      final reasoning = ValueNotifier(
        List.generate(30, (i) => '流式思考第 $i 行内容').join('\n'),
      );
      addTearDown(reasoning.dispose);

      ThinkingChoreographyRow buildRow(String text) => ThinkingChoreographyRow(
        index: 0,
        sectionIndex: 0,
        stableId: 'think-live-0',
        isActive: false,
        folded: false,
        stitches: const [StitchKind.think],
        reasoning: text,
        heading: '分析日志',
        body: text,
        streaming: false,
        startedAt: DateTime(2026),
        duration: const Duration(seconds: 2),
        topLine: QiaoyueLineTone.thread,
        bottomLine: QiaoyueLineTone.none,
      );

      var pinned = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: Scaffold(
            body: SizedBox(
              width: 340,
              child: StatefulBuilder(
                builder: (context, setState) => ValueListenableBuilder<String>(
                  valueListenable: reasoning,
                  builder: (_, text, _) => ProcessThinkingRow(
                    row: buildRow(text),
                    inWindow: true,
                    pinned: pinned,
                    onTogglePin: () => setState(() => pinned = !pinned),
                    animateEntrance: false,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final peekFinder = find.byKey(
        const ValueKey('process-thinking-peek-think-live-0'),
      );
      expect(peekFinder, findsOneWidget);
      final previewRect = tester.getRect(peekFinder);
      await tester.tapAt(Offset(previewRect.right - 16, previewRect.center.dy));
      await tester.pump();

      expect(peekFinder, findsNothing);
      expect(find.byType(ExpandedThinkingBody), findsOneWidget);

      final scrollFinder = find.descendant(
        of: find.byType(ExpandedThinkingBody),
        matching: find.byType(SingleChildScrollView),
      );
      final controller = tester
          .widget<SingleChildScrollView>(scrollFinder)
          .controller!;
      expect(
        controller.position.pixels,
        closeTo(controller.position.maxScrollExtent, 1.0),
      );

      // 手动向下拖动使内容回滚至顶部，暂停自动贴底。
      await tester.drag(scrollFinder, const Offset(0, 600));
      await tester.pump();
      final pausedOffset = controller.position.pixels;
      expect(pausedOffset, lessThan(controller.position.maxScrollExtent - 50));

      // 继续追加思考内容，视口不再被强行拉回底部。
      reasoning.value = '${reasoning.value}\n新增思考第 30 行\n新增思考第 31 行';
      await tester.pump();
      expect(controller.position.pixels, closeTo(pausedOffset, 1.0));
    });
  });
}
