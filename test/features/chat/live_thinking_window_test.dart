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
          '### **设计方案**\n\n改用四行窗口与步进滚行。';
      final slice = parseActiveThinkingSlice(raw);
      expect(slice.heading, '设计方案');
      expect(slice.body, '改用四行窗口与步进滚行。');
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

  group('LiveThinkingWindow', () {
    testWidgets('多行思考时视窗封顶 4 行高度（80dp）并支持系统字号缩放', (tester) async {
      final longText = List.generate(12, (i) => '推演思考第 $i 行内容').join('\n');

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
        final expectedHeight = (scale * 20 * 4).ceilToDouble();
        expect(scrollRect.height, closeTo(expectedHeight, 0.5));
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('高流速增量下静止停留后再离散步进，避免持续滚动', (tester) async {
      final text = ValueNotifier(
        List.generate(10, (i) => '初始推演第 $i 行').join('\n'),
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

      expect(bodyPos().maxScrollExtent, greaterThan(0));
      expect(bodyPos().pixels, 0);

      // 停留期内即使高速追加多行，视口仍保持静止方便阅读。
      await tester.pump(const Duration(milliseconds: 500));
      text.value = List.generate(18, (i) => '高速推演第 $i 行').join('\n');
      await tester.pump(const Duration(milliseconds: 300));
      expect(bodyPos().pixels, 0);

      // 达到 1100ms 停留阈值后触发 240ms 临界阻尼步进，一次到位。
      await tester.pump(AppMotion.thinkingStepDwell);
      await tester.pump(AppMotion.thinkingStepScroll);
      await tester.pump(const Duration(milliseconds: 60));
      expect(bodyPos().pixels, closeTo(bodyPos().maxScrollExtent, 1.0));

      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    });

    testWidgets('识别小节标题后首行锚定标题、下方 3 行展示正文，切节不塌陷高度', (tester) async {
      final text = ValueNotifier(
        '**分析滚动问题**\n'
        '${List.generate(8, (i) => '第一小节正文第 $i 行').join('\n')}',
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
      // 1 行标题（20dp）+ 3 行正文（60dp）= 80dp（加底部 6dp 间距为 86dp）。
      expect(bodyHeight, closeTo(60, 0.5));
      expect(totalHeightBefore, closeTo(86, 0.5));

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

    testWidgets('多步阶段思考行横向可点击范围与工具卡片完全一致，且浅深主题均可点右侧展开', (tester) async {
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
                        parts: const [
                          ReasoningPart(
                            publicText: '阶段思考内容详情',
                            durationMs: 2400,
                          ),
                          TextPart(text: '先检查环境配置。'),
                          ToolCallPart(toolCallId: 'call-1'),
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

        // 滚动窗口内默认展示 3 行预览；点击最右侧整行热区可切换钉住完整思考与回到预览。
        expect(
          find.byKey(const ValueKey('process-thinking-peek-think-m1-0')),
          findsOneWidget,
        );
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
        expect(find.text('阶段思考内容详情'), findsOneWidget);

        await tester.tapAt(
          Offset(thinkingRect.right - 16, thinkingRect.center.dy),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('process-thinking-full-think-m1-0')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('process-thinking-peek-think-m1-0')),
          findsOneWidget,
        );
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
