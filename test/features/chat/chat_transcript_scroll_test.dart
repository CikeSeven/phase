import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_spacing.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/features/chat/chat_transcript.dart';
import 'package:phase/features/chat/chat_turn_tail_spacer.dart';
import 'package:phase/features/chat/tool_call_card.dart';

ChatMessage _msg({
  required String id,
  ChatRole role = ChatRole.assistant,
  String text = '',
  List<MessagePart>? parts,
  MessageStatus status = MessageStatus.completed,
}) {
  return ChatMessage(
    id: id,
    conversationId: 'c1',
    role: role,
    status: status,
    parts: parts ?? [if (text.isNotEmpty) TextPart(text: text)],
    createdAt: DateTime(2026),
  );
}

List<ChatMessage> _history({int count = 30, String prefix = 'h'}) =>
    List.generate(
      count,
      (index) => _msg(
        id: '$prefix-$index',
        role: index.isEven ? ChatRole.user : ChatRole.assistant,
        text: '历史消息 $index\n${'滚动与留白测试文本。' * (index % 3 + 1)}',
      ),
    );

ToolCallRecord _toolRecord({
  required String id,
  required ToolCallStatus status,
  String? result,
}) {
  return ToolCallRecord(
    id: id,
    runId: 'run-1',
    assistantMessageId: 'a-live',
    toolName: 'write_file',
    arguments: {
      'path': 'demo.dart',
      'content': List.generate(30, (i) => 'final line$i = $i;').join('\n'),
    },
    target: '写入文件「demo.dart」',
    channel: ExecutionChannel.app,
    defaultPolicy: ToolPolicy.ask,
    status: status,
    decision: ToolDecision.approved,
    result: result,
    createdAt: DateTime(2026),
  );
}

void main() {
  ScrollPosition scrollPosition(WidgetTester tester, {String id = 'c1'}) =>
      tester
          .widget<CustomScrollView>(find.byKey(ValueKey('transcript-$id')))
          .controller!
          .position;

  Future<void> pumpFrames(WidgetTester tester, int count) async {
    for (var i = 0; i < count; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  group('TurnTailMetrics', () {
    test('轮次内容不足可见高度时补足差值，超出或虚拟化后归零', () {
      final metrics = TurnTailMetrics();
      const userKey = ValueKey('u1');
      const replyKey = ValueKey('a1');

      expect(metrics.isActive, isFalse);
      expect(metrics.computeExtraSpace(600), 0);

      metrics.syncActiveKeys([userKey, replyKey], virtualized: false);
      expect(metrics.isActive, isTrue);
      expect(metrics.computeExtraSpace(600), 600);

      metrics.recordHeight(userKey, 64);
      metrics.recordHeight(replyKey, 180);
      expect(metrics.measuredTurnHeight, 244);
      expect(metrics.computeExtraSpace(600), 356);

      metrics.recordHeight(replyKey, 580);
      expect(metrics.computeExtraSpace(600), 0);

      metrics.syncActiveKeys([userKey, replyKey], virtualized: true);
      expect(metrics.isActive, isFalse);
      expect(metrics.computeExtraSpace(600), 0);

      metrics.clear();
      expect(metrics.isActive, isFalse);
      expect(metrics.measuredTurnHeight, 0);
    });
  });

  testWidgets('长会话发送新消息置顶留白，AI 上半部分填充时不移动用户消息，超出一屏后平滑贴底', (tester) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    const topPadding = 64.0;
    const bottomPadding = 96.0;
    final history = _history(count: 30);

    Future<void> pump(
      List<ChatMessage> messages, {
      bool isGenerating = false,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: Scaffold(
            body: ChatTranscript(
              conversationId: 'c1',
              messages: messages,
              isGenerating: isGenerating,
              topPadding: topPadding,
              bottomPadding: bottomPadding,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    // 首次进入历史会话：末条紧贴底栏留白，不产生额外空白。
    await pump(history);
    expect(scrollPosition(tester).extentAfter, lessThan(1));
    final lastHistoryBottom = tester
        .getBottomLeft(find.byKey(const ValueKey('h-29#footer')))
        .dy;
    expect(lastHistoryBottom, closeTo(720 - bottomPadding - AppSpacing.m, 1.5));

    // 发送新消息 u-new：滚到顶栏正下方，底下留出大片空白区域。
    final userNew = _msg(id: 'u-new', role: ChatRole.user, text: '帮我规划今天的安排');
    await pump([...history, userNew], isGenerating: true);

    final userTop = tester.getTopLeft(find.byKey(const ValueKey('u-new'))).dy;
    final userBottom = tester
        .getBottomLeft(find.byKey(const ValueKey('u-new')))
        .dy;
    const expectedTop = topPadding + AppSpacing.m;
    expect(userTop, closeTo(expectedTop, 1.5));
    expect(720 - bottomPadding - userBottom, greaterThan(360));

    // AI 在用户消息正下方开始流式输出（上半部分），用户消息稳稳停在顶部不跳动。
    final replyShort = _msg(
      id: 'a-new',
      role: ChatRole.assistant,
      text: '好的，先列出上午的重点：\n1. 完成滚动交互重构\n2. 补齐边界测试',
      status: MessageStatus.streaming,
    );
    await pump([...history, userNew, replyShort], isGenerating: true);
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('u-new'))).dy,
      closeTo(expectedTop, 1.5),
    );
    final replyTop1 = tester.getTopLeft(find.byKey(const ValueKey('a-new'))).dy;
    final replyBottom1 = tester
        .getBottomLeft(find.byKey(const ValueKey('a-new#footer')))
        .dy;
    expect(replyTop1, closeTo(userBottom, 1.5));
    expect(replyBottom1, lessThan(720 - bottomPadding - 180));

    // AI 继续增长但仍未超出一屏：用户消息仍锚定在顶部，AI 向下自然消耗留白。
    final replyMedium = replyShort.copyWith(
      parts: [
        TextPart(
          text: List.generate(8, (i) => '第 ${i + 1} 项任务安排说明内容。').join('\n'),
        ),
      ],
    );
    await pump([...history, userNew, replyMedium], isGenerating: true);
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('u-new'))).dy,
      closeTo(expectedTop, 1.5),
    );
    expect(
      tester.getBottomLeft(find.byKey(const ValueKey('a-new#footer'))).dy,
      greaterThan(replyBottom1),
    );

    // AI 输出超过一屏：留白收尽并贴底跟随最新输出，用户消息自然滑出顶栏上方。
    final replyLong = replyShort.copyWith(
      parts: [
        TextPart(
          text: List.generate(
            42,
            (i) => '超出一屏的详细段落第 ${i + 1} 行：验证动态留白归零后继续跟底。',
          ).join('\n'),
        ),
      ],
    );
    await pump([...history, userNew, replyLong], isGenerating: true);
    expect(scrollPosition(tester).extentAfter, lessThan(1));
    expect(
      tester.getBottomLeft(find.byKey(const ValueKey('a-new#footer'))).dy,
      closeTo(720 - bottomPadding - AppSpacing.m, 1.5),
    );

    // 继续发送下一条新用户消息 u-new-2：新消息再次滚至顶部并重新展开留白。
    final userNew2 = _msg(id: 'u-new-2', role: ChatRole.user, text: '第二轮新问题');
    await pump([
      ...history,
      userNew,
      replyLong.copyWith(status: MessageStatus.completed),
      userNew2,
    ], isGenerating: true);
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('u-new-2'))).dy,
      closeTo(expectedTop, 1.5),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('短会话与回看历史状态发送新消息均自动置顶并隐藏回到底部按钮', (tester) async {
    tester.view.physicalSize = const Size(360, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // 1. 短会话（不足一屏，_tailAnchored == false）：发第二条消息后仍能置顶。
    final shortHistory = [
      _msg(id: 's-1', role: ChatRole.user, text: '第一轮短问题'),
      _msg(id: 's-2', role: ChatRole.assistant, text: '第一轮简短回复\n第二行'),
    ];
    Future<void> pump(
      String id,
      List<ChatMessage> messages, {
      bool isGenerating = false,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: Scaffold(
            body: ChatTranscript(
              conversationId: id,
              messages: messages,
              isGenerating: isGenerating,
              topPadding: 56,
              bottomPadding: 88,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await pump('short', shortHistory);
    final s3 = _msg(id: 's-3', role: ChatRole.user, text: '第二轮问题应置顶');
    await pump('short', [...shortHistory, s3], isGenerating: true);
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('s-3'))).dy,
      closeTo(56 + AppSpacing.m, 1.5),
    );

    // 2. 长会话正在深度回看历史时发送新消息：立刻退出回看并置顶新消息。
    final longHistory = _history(count: 36, prefix: 'l');
    await pump('long', longHistory);
    await tester.drag(
      find.byKey(const ValueKey('transcript-long')),
      const Offset(0, 700),
    );
    await tester.pumpAndSettle();
    await tester.drag(
      find.byKey(const ValueKey('transcript-long')),
      const Offset(0, -80),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('回到底部'), findsOneWidget);

    final fresh = _msg(id: 'l-new', role: ChatRole.user, text: '回看时发出的新消息');
    await pump('long', [...longHistory, fresh], isGenerating: true);
    expect(find.byTooltip('回到底部'), findsNothing);
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('l-new'))).dy,
      closeTo(56 + AppSpacing.m, 1.5),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('开启动画时工具卡片出现后突然收起与阶段折叠不丢失消息跟随', (tester) async {
    tester.view.physicalSize = const Size(360, 680);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final history = _history(count: 24);
    final toolUpdates = StreamController<ToolCallRecord>.broadcast();
    addTearDown(toolUpdates.close);

    final messagesNotifier = ValueNotifier<List<ChatMessage>>([
      ...history,
      _msg(
        id: 'a-live',
        role: ChatRole.assistant,
        status: MessageStatus.streaming,
        parts: const [
          TextPart(text: '先准备写入目标文件。'),
          ToolCallPart(toolCallId: 'tool-1'),
        ],
      ),
    ]);
    addTearDown(messagesNotifier.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          toolCallRecordProvider('tool-1').overrideWith((ref) async* {
            yield _toolRecord(id: 'tool-1', status: ToolCallStatus.executing);
            yield* toolUpdates.stream;
          }),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: ValueListenableBuilder<List<ChatMessage>>(
              valueListenable: messagesNotifier,
              builder: (_, messages, _) => ChatTranscript(
                conversationId: 'c1',
                messages: messages,
                isGenerating: true,
              ),
            ),
          ),
        ),
      ),
    );

    // 推进若干帧让抬升工具卡片展开且平滑跟随 ticker 正在追底。
    await pumpFrames(tester, 18);
    expect(scrollPosition(tester).extentAfter, lessThan(24));

    // 在平滑跟随尚未静止时，追加更多文本触发 ticker 移动，同帧让工具卡片完成并骤然收起折叠。
    messagesNotifier.value = [
      ...history,
      _msg(
        id: 'a-live',
        role: ChatRole.assistant,
        status: MessageStatus.streaming,
        parts: [
          const TextPart(text: '先准备写入目标文件。'),
          const ToolCallPart(toolCallId: 'tool-1'),
          TextPart(text: '开始整理输出：\n${'铺垫正文行。\n' * 6}'),
        ],
      ),
    ];
    await tester.pump(const Duration(milliseconds: 16));
    toolUpdates.add(
      _toolRecord(
        id: 'tool-1',
        status: ToolCallStatus.succeeded,
        result: '已写入 demo.dart',
      ),
    );
    // 让抬升卡片收起与阶段 440ms 折展动画完整跑完。
    await pumpFrames(tester, 40);

    // 卡片收起后继续流式输出大量新正文：必须仍保持跟随并平滑滚动到最新末尾。
    final buffer = StringBuffer('开始整理输出：\n');
    for (var round = 0; round < 10; round++) {
      buffer.writeln('卡片收起后的连续输出第 $round 段：第一行内容。');
      buffer.writeln('卡片收起后的连续输出第 $round 段：第二行内容。');
      buffer.writeln('卡片收起后的连续输出第 $round 段：第三行内容。');
      messagesNotifier.value = [
        ...history,
        _msg(
          id: 'a-live',
          role: ChatRole.assistant,
          status: MessageStatus.streaming,
          parts: [
            const TextPart(text: '先准备写入目标文件。'),
            const ToolCallPart(toolCallId: 'tool-1'),
            TextPart(text: buffer.toString()),
          ],
        ),
      ];
      await pumpFrames(tester, 6);
    }
    await pumpFrames(tester, 30);

    expect(scrollPosition(tester).extentAfter, lessThan(2.0));
    expect(
      find.textContaining('卡片收起后的连续输出第 9 段：第三行内容。', findRichText: true),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('开启动画时输入栏高度骤缩不丢失流式跟随，发送新消息置顶中途拖动可立即接管', (tester) async {
    tester.view.physicalSize = const Size(360, 680);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final history = _history(count: 26);
    final composerHeight = ValueNotifier<double>(168);
    final messagesNotifier = ValueNotifier<List<ChatMessage>>(history);
    final generatingNotifier = ValueNotifier<bool>(false);
    addTearDown(composerHeight.dispose);
    addTearDown(messagesNotifier.dispose);
    addTearDown(generatingNotifier.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: Listenable.merge([
              messagesNotifier,
              generatingNotifier,
            ]),
            builder: (_, _) => ChatTranscript(
              conversationId: 'c1',
              messages: messagesNotifier.value,
              isGenerating: generatingNotifier.value,
              topPadding: 60,
              bottomPaddingListenable: composerHeight,
            ),
          ),
        ),
      ),
    );
    await pumpFrames(tester, 10);

    // 模拟用户发完多行消息后输入栏收缩为单行，同时启动新消息置顶平滑动画。
    final u1 = _msg(id: 'u-1', role: ChatRole.user, text: '第一条多行发送测试');
    messagesNotifier.value = [...history, u1];
    generatingNotifier.value = true;
    await tester.pump(const Duration(milliseconds: 16));
    composerHeight.value = 104;
    await pumpFrames(tester, 35);

    expect(
      tester.getTopLeft(find.byKey(const ValueKey('u-1'))).dy,
      closeTo(60 + AppSpacing.m, 2.0),
    );

    // AI 输出超过一屏后让跟随推进到位，再令输入栏骤缩制造 maxScrollExtent < pixels，
    // 随后继续流式输出：验证不因越界回弹丢失跟随。
    final longText = List.generate(
      36,
      (i) => '连续流式输出第 $i 行，测试底部高度收缩后仍贴底。',
    ).join('\n');
    messagesNotifier.value = [
      ...history,
      u1,
      _msg(
        id: 'a-1',
        role: ChatRole.assistant,
        text: longText,
        status: MessageStatus.streaming,
      ),
    ];
    await pumpFrames(tester, 65);
    expect(scrollPosition(tester).extentAfter, lessThan(2.0));

    // 在平滑跟随刚刚推进的同时让输入栏骤缩（产生越界回弹风险），随后继续追加内容。
    messagesNotifier.value = [
      ...history,
      u1,
      _msg(
        id: 'a-1',
        role: ChatRole.assistant,
        text: '$longText\n收缩触发前的微增行',
        status: MessageStatus.streaming,
      ),
    ];
    await tester.pump(const Duration(milliseconds: 16));
    composerHeight.value = 56;
    await pumpFrames(tester, 20);
    messagesNotifier.value = [
      ...history,
      u1,
      _msg(
        id: 'a-1',
        role: ChatRole.assistant,
        text:
            '$longText\n收缩触发前的微增行\n'
            '${List.generate(12, (i) => '输入栏收缩后继续输出第 $i 行').join('\n')}',
        status: MessageStatus.streaming,
      ),
    ];
    await pumpFrames(tester, 45);
    expect(scrollPosition(tester).extentAfter, lessThan(2.0));
    expect(
      find.textContaining('输入栏收缩后继续输出第 11 行', findRichText: true),
      findsOneWidget,
    );

    // 发送第二条新消息并在置顶动画中途手动向上拖动回看：立即让出控制权。
    final u2 = _msg(id: 'u-2', role: ChatRole.user, text: '第二条置顶被打断测试');
    messagesNotifier.value = [
      ...history,
      u1,
      _msg(
        id: 'a-1',
        role: ChatRole.assistant,
        text: longText,
        status: MessageStatus.completed,
      ),
      u2,
    ];
    await pumpFrames(tester, 4);
    await tester.drag(
      find.byKey(const ValueKey('transcript-c1')),
      const Offset(0, 320),
    );
    await pumpFrames(tester, 25);
    expect(scrollPosition(tester).extentAfter, greaterThan(150));
    expect(tester.takeException(), isNull);
  });

  testWidgets('历史会话触发重新生成时原用户消息跨中心锚点置顶留白，AI 在上半部分重新输出', (tester) async {
    tester.view.physicalSize = const Size(360, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // 20 条消息触发 _tailAnchored == true，末条为助手回复，倒数第二条（u-18）在反向 sliver 中。
    final history = _history(count: 20, prefix: 'r');
    Future<void> pump(
      List<ChatMessage> messages, {
      required bool isGenerating,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: Scaffold(
            body: ChatTranscript(
              conversationId: 'regen',
              messages: messages,
              isGenerating: isGenerating,
              topPadding: 64,
              bottomPadding: 96,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await pump(history, isGenerating: false);
    expect(scrollPosition(tester, id: 'regen').extentAfter, lessThan(1));

    // 点击重新生成：移除旧回复 r-19，回到 r-18（用户消息）并进入生成态。
    final truncated = history.sublist(0, history.length - 1);
    await pump(truncated, isGenerating: true);

    const expectedTop = 64 + AppSpacing.m;
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('r-18'))).dy,
      closeTo(expectedTop, 1.5),
    );

    // AI 开始输出新答复：原用户消息稳停顶部，新答复落在上半部分。
    final regeneratedReply = _msg(
      id: 'r-19-new',
      role: ChatRole.assistant,
      text: '这是重新生成的第一段回复\n位于屏幕上半部分',
      status: MessageStatus.streaming,
    );
    await pump([...truncated, regeneratedReply], isGenerating: true);
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('r-18'))).dy,
      closeTo(expectedTop, 1.5),
    );
    expect(
      tester.getRect(find.byKey(const ValueKey('r-19-new'))).bottom,
      lessThan(700 - 96 - 180),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('多轮工具卡片反复出现与突然消失后仍持续跟随新消息，且用户滑回底部恢复跟随', (tester) async {
    tester.view.physicalSize = const Size(360, 680);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final history = _history(count: 22, prefix: 'm');
    final tool1 = StreamController<ToolCallRecord>.broadcast();
    final tool2 = StreamController<ToolCallRecord>.broadcast();
    addTearDown(tool1.close);
    addTearDown(tool2.close);

    final messagesNotifier = ValueNotifier<List<ChatMessage>>([
      ...history,
      _msg(
        id: 'a-live',
        role: ChatRole.assistant,
        status: MessageStatus.streaming,
        parts: const [
          ReasoningPart(publicText: '先分析需要执行的步骤……\n第一行\n第二行\n第三行\n第四行'),
          ToolCallPart(toolCallId: 'tool-1'),
        ],
      ),
    ]);
    addTearDown(messagesNotifier.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          toolCallRecordProvider('tool-1').overrideWith((ref) async* {
            yield _toolRecord(id: 'tool-1', status: ToolCallStatus.executing);
            yield* tool1.stream;
          }),
          toolCallRecordProvider('tool-2').overrideWith((ref) async* {
            yield _toolRecord(id: 'tool-2', status: ToolCallStatus.executing);
            yield* tool2.stream;
          }),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: ValueListenableBuilder<List<ChatMessage>>(
              valueListenable: messagesNotifier,
              builder: (_, messages, _) => ChatTranscript(
                conversationId: 'c1',
                messages: messages,
                isGenerating: true,
              ),
            ),
          ),
        ),
      ),
    );

    // 第 1 张抬升卡出现 -> 追底 -> 突然完成收起。
    await pumpFrames(tester, 16);
    tool1.add(
      _toolRecord(
        id: 'tool-1',
        status: ToolCallStatus.succeeded,
        result: '已写入 demo.dart',
      ),
    );
    await pumpFrames(tester, 10);

    // 第 2 张抬升卡出现 -> 追底 -> 突然完成并折叠进针脚行 -> 流式吐出长终答。
    messagesNotifier.value = [
      ...history,
      _msg(
        id: 'a-live',
        role: ChatRole.assistant,
        status: MessageStatus.streaming,
        parts: const [
          ReasoningPart(publicText: '先分析需要执行的步骤……\n第一行\n第二行\n第三行\n第四行'),
          ToolCallPart(toolCallId: 'tool-1'),
          TextPart(text: '接着做第二步检查。'),
          ToolCallPart(toolCallId: 'tool-2'),
        ],
      ),
    ];
    await pumpFrames(tester, 14);
    tool2.add(
      _toolRecord(
        id: 'tool-2',
        status: ToolCallStatus.succeeded,
        result: '第二步完成',
      ),
    );
    await tester.pump(const Duration(milliseconds: 16));

    messagesNotifier.value = [
      ...history,
      _msg(
        id: 'a-live',
        role: ChatRole.assistant,
        status: MessageStatus.streaming,
        parts: [
          const ReasoningPart(publicText: '先分析需要执行的步骤……\n第一行\n第二行\n第三行\n第四行'),
          const ToolCallPart(toolCallId: 'tool-1'),
          const TextPart(text: '接着做第二步检查。'),
          const ToolCallPart(toolCallId: 'tool-2'),
          TextPart(
            text: List.generate(
              24,
              (i) => '最终回复内容第 ${i + 1} 行：验证两轮卡片收起后仍持续跟底。',
            ).join('\n'),
          ),
        ],
      ),
    ];
    await pumpFrames(tester, 55);
    expect(scrollPosition(tester).extentAfter, lessThan(2.0));
    expect(
      find.textContaining('最终回复内容第 24 行', findRichText: true),
      findsOneWidget,
    );

    // 用户向上回看一段后，再滑回到底部，后续流式增量恢复跟随。
    await tester.drag(
      find.byKey(const ValueKey('transcript-c1')),
      const Offset(0, 260),
    );
    await pumpFrames(tester, 15);
    expect(scrollPosition(tester).extentAfter, greaterThan(120));

    await tester.drag(
      find.byKey(const ValueKey('transcript-c1')),
      const Offset(0, -400),
    );
    await pumpFrames(tester, 20);
    expect(scrollPosition(tester).extentAfter, lessThan(4.0));

    messagesNotifier.value = [
      ...history,
      _msg(
        id: 'a-live',
        role: ChatRole.assistant,
        status: MessageStatus.streaming,
        parts: [
          const ReasoningPart(publicText: '先分析需要执行的步骤……\n第一行\n第二行\n第三行\n第四行'),
          const ToolCallPart(toolCallId: 'tool-1'),
          const TextPart(text: '接着做第二步检查。'),
          const ToolCallPart(toolCallId: 'tool-2'),
          TextPart(
            text: List.generate(
              34,
              (i) => '最终回复内容第 ${i + 1} 行：验证两轮卡片收起后仍持续跟底。',
            ).join('\n'),
          ),
        ],
      ),
    ];
    await pumpFrames(tester, 45);
    expect(scrollPosition(tester).extentAfter, lessThan(2.0));
    expect(
      find.textContaining('最终回复内容第 34 行', findRichText: true),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
