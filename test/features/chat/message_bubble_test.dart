import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/features/chat/chat_markdown.dart';
import 'package:phase/features/chat/chat_selection_area.dart';
import 'package:phase/features/chat/message_bubble.dart';
import 'package:phase/features/chat/thinking_panel.dart';
import 'package:phase/features/content/content_toolbox.dart';

ChatMessage _aiMessage(String content, MessageStatus status) {
  return ChatMessage(
    id: 'm1',
    conversationId: 'c1',
    role: ChatRole.assistant,
    parts: [if (content.isNotEmpty) TextPart(text: content)],
    status: status,
    createdAt: DateTime(2026),
    modelLabel: 'test-model',
  );
}

/// Part 结构下的局部更新：正文替换/追加、思考设置或移除、状态切换。
extension on ChatMessage {
  ChatMessage withParts({
    String? text,
    String? thinking,
    MessageStatus? status,
  }) {
    final next = <MessagePart>[];
    for (final part in parts) {
      switch (part) {
        case TextPart():
          if (text == null) next.add(part);
        case ReasoningPart():
          if (thinking == null) next.add(part);
        default:
          next.add(part);
      }
    }
    if (text != null && text.isNotEmpty) next.add(TextPart(text: text));
    if (thinking != null && thinking.isNotEmpty) {
      next.add(ReasoningPart(publicText: thinking));
    }
    return copyWith(parts: next, status: status);
  }
}

void main() {
  Future<void> pumpBubble(WidgetTester tester, ChatMessage message) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(children: [MessageBubble(message: message)]),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('流式占位（空内容）不报错', (tester) async {
    await pumpBubble(tester, _aiMessage('', MessageStatus.streaming));
    expect(tester.takeException(), isNull);
  });

  testWidgets('流式半截 Markdown（未闭合代码块）不报错', (tester) async {
    await pumpBubble(
      tester,
      _aiMessage('好的，代码如下：\n```dart\nvoid main() {', MessageStatus.streaming),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('流式半截表格不报错', (tester) async {
    await pumpBubble(
      tester,
      _aiMessage('| 列A | 列B |\n| --- |', MessageStatus.streaming),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('流式正文使用同构块级渲染，完成后无缝收口且零高度跳变', (tester) async {
    final streaming = _aiMessage('第一段内容\n\n第二段内容', MessageStatus.streaming);
    await pumpBubble(tester, streaming);
    final live = tester.widget<ChatMarkdown>(find.byType(ChatMarkdown));
    expect(live.streaming, isTrue);
    final streamingHeight = tester.getSize(find.byType(ChatMarkdown)).height;
    final firstBlockElement = tester.element(
      find.byKey(const ValueKey('md-block-0')),
    );

    await pumpBubble(
      tester,
      streaming.copyWith(status: MessageStatus.completed),
    );
    final completed = tester.widget<ChatMarkdown>(find.byType(ChatMarkdown));
    expect(completed.streaming, isFalse);
    expect(tester.getSize(find.byType(ChatMarkdown)).height, streamingHeight);
    expect(
      identical(
        tester.element(find.byKey(const ValueKey('md-block-0'))),
        firstBlockElement,
      ),
      isTrue,
    );
  });

  group('思考区块', () {
    testWidgets('分段耗时分别展示、无记录不伪造，持续接收的计时跨重建不归零', (tester) async {
      final startedAt = DateTime.now().subtract(const Duration(seconds: 4));
      final message = _aiMessage('', MessageStatus.streaming).copyWith(
        parts: [
          const ReasoningPart(publicText: '第一段', durationMs: 1200),
          const TextPart(text: '中间正文'),
          ReasoningPart(publicText: '还在接收', startedAt: startedAt),
        ],
      );
      await pumpBubble(tester, message);
      expect(find.text('已思考 1.2 秒'), findsOneWidget);
      final active = tester
          .widgetList<ThinkingPanel>(find.byType(ThinkingPanel))
          .last;
      expect(active.startedAt, startedAt);
      expect(active.streaming, isTrue);
      expect(find.textContaining('思考中… 4.'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpBubble(tester, message);
      expect(find.textContaining('思考中… 4.'), findsOneWidget);
      await pumpBubble(
        tester,
        message.copyWith(
          status: MessageStatus.completed,
          parts: const [
            ReasoningPart(publicText: '第一段', durationMs: 1200),
            TextPart(text: '中间正文'),
            ReasoningPart(publicText: '第二段', durationMs: 2400),
            TextPart(text: '下一轮'),
            ReasoningPart(publicText: '没有计时的段落'),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('已思考 1.2 秒'), findsOneWidget);
      expect(find.text('已思考 2.4 秒'), findsOneWidget);
      expect(find.text('已思考'), findsOneWidget);
      expect(find.text('第一段'), findsNothing);
      // 刚结束流式思考的第二段会先按内容停留 1.5s~2.5s，再自动关闭预览窗。
      expect(find.text('第二段'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 2600));
      await tester.pumpAndSettle();
      expect(find.text('第二段'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    ChatMessage reasoningMessage({
      String? reasoning = '推演过程',
      MessageStatus status = MessageStatus.completed,
    }) {
      return ChatMessage(
        id: 'm-reasoning',
        conversationId: 'c1',
        role: ChatRole.assistant,
        parts: [
          if (reasoning != null) ReasoningPart(publicText: reasoning),
          const TextPart(text: '答案'),
        ],
        status: status,
        modelLabel: 'model-a',
        createdAt: DateTime(2026),
      );
    }

    Widget buildBubble(ChatMessage message) {
      return MaterialApp(
        theme: AppTheme.light(),
        // 与 DESIGN 一致：降级模式下光标/计时静止，测试不悬挂周期计时器。
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: Scaffold(body: MessageBubble(message: message)),
      );
    }

    testWidgets('历史思考默认收起，展开可读全文，再次进入会话仍收起', (tester) async {
      await tester.pumpWidget(buildBubble(reasoningMessage()));
      expect(find.byType(ThinkingPanel), findsOneWidget);
      expect(find.text('已思考'), findsOneWidget);
      expect(find.text('推演过程'), findsNothing);
      expect(find.text('答案', findRichText: true), findsOneWidget);
      await tester.tap(find.text('已思考'));
      await tester.pumpAndSettle();
      expect(find.text('推演过程'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(buildBubble(reasoningMessage()));
      expect(find.text('推演过程'), findsNothing);
    });

    testWidgets('流式思考展示实时三行预览窗，点击可展开全文，正文开始后收起并结束思考中', (tester) async {
      final streaming = reasoningMessage(status: MessageStatus.streaming)
          .copyWith(parts: const [ReasoningPart(publicText: '推演过程')]);
      await tester.pumpWidget(buildBubble(streaming));
      expect(find.textContaining('思考中…'), findsOneWidget);
      // 思考流式期间自动展示三行实时预览窗（.tp），而非整段展开容器。
      expect(
        find.byKey(const ValueKey('thinking-live-window')),
        findsOneWidget,
      );
      expect(find.text('推演过程'), findsOneWidget);
      await tester.tap(find.textContaining('思考中…'));
      await tester.pump();
      expect(find.byKey(const ValueKey('thinking-live-window')), findsNothing);
      expect(find.text('推演过程'), findsOneWidget);
      await tester.pumpWidget(
        buildBubble(reasoningMessage(status: MessageStatus.streaming)),
      );
      expect(find.textContaining('思考中…'), findsNothing);
      expect(find.text('已思考'), findsOneWidget);
      expect(find.text('推演过程'), findsOneWidget);
    });

    testWidgets('无 reasoning 不因推理模型名或生成状态渲染思考区块', (tester) async {
      for (final status in MessageStatus.values) {
        await tester.pumpWidget(
          buildBubble(
            reasoningMessage(
              reasoning: null,
              status: status,
            ).copyWith(modelLabel: 'reasoning-thinking-model'),
          ),
        );
        expect(find.byType(ThinkingPanel), findsNothing);
        expect(find.text('已思考'), findsNothing);
        expect(find.textContaining('思考中…'), findsNothing);
      }
    });

    testWidgets('空串 reasoning 在流式与完成时都不渲染思考区块', (tester) async {
      for (final status in MessageStatus.values) {
        await tester.pumpWidget(
          buildBubble(reasoningMessage(reasoning: '', status: status)),
        );
        expect(find.byType(ThinkingPanel), findsNothing);
        expect(find.text('答案', findRichText: true), findsOneWidget);
      }
    });

    testWidgets('流式到完成保持思考区身份与默认折叠，展开后可读全文', (tester) async {
      final streaming = reasoningMessage(status: MessageStatus.streaming);
      await tester.pumpWidget(buildBubble(streaming));
      final panelState = tester.state(find.byType(ThinkingPanel));
      expect(find.text('答案', findRichText: true), findsOneWidget);
      expect(find.text('推演过程'), findsNothing);
      await tester.pumpWidget(
        buildBubble(streaming.copyWith(status: MessageStatus.completed)),
      );
      await tester.pumpAndSettle();
      expect(tester.state(find.byType(ThinkingPanel)), same(panelState));
      await tester.tap(find.text('已思考'));
      await tester.pumpAndSettle();
      expect(find.text('推演过程'), findsOneWidget);
      final header = find.descendant(
        of: find.byType(ThinkingPanel),
        matching: find.byType(InkWell),
      );
      expect(tester.getSize(header).height, 36);
    });

    testWidgets('思考限高内容在流式期间跟随最新底部，上翻暂停、回底恢复', (tester) async {
      String lines(int from, int to) =>
          [for (var i = from; i < to; i++) '推演第 $i 行'].join('\n');
      final message = ValueNotifier(
        _aiMessage(
          '',
          MessageStatus.streaming,
        ).withParts(thinking: lines(0, 120)),
      );
      addTearDown(message.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: Scaffold(
            body: ValueListenableBuilder<ChatMessage>(
              valueListenable: message,
              builder: (context, value, child) => MessageBubble(message: value),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.textContaining('思考中…'));
      await tester.pumpAndSettle();
      final inner = find.descendant(
        of: find.byType(ThinkingPanel),
        matching: find.byType(SingleChildScrollView),
      );
      ScrollPosition position() =>
          tester.widget<SingleChildScrollView>(inner).controller!.position;

      // 初始定位在最新内容底部。
      await tester.pumpAndSettle();
      expect(position().pixels, position().maxScrollExtent);

      // 流式增量跟随到底部。
      message.value = message.value.withParts(thinking: lines(0, 220));
      await tester.pumpAndSettle();
      expect(position().pixels, position().maxScrollExtent);
      expect(position().maxScrollExtent, greaterThan(0));

      // 用户下拉回看旧内容（offset 减小）暂停跟随，增量不再抢滚动。
      await tester.drag(inner, const Offset(0, 120));
      await tester.pumpAndSettle();
      final readingOffset = position().pixels;
      message.value = message.value.withParts(thinking: lines(0, 300));
      await tester.pumpAndSettle();
      expect(position().pixels, closeTo(readingOffset, 1));

      // 手动上滑回到底部后恢复跟随。
      await tester.drag(inner, const Offset(0, -4000));
      await tester.pumpAndSettle();
      message.value = message.value.withParts(thinking: lines(0, 360));
      await tester.pumpAndSettle();
      expect(position().pixels, position().maxScrollExtent);
      expect(tester.takeException(), isNull);
    });

    testWidgets('100ms 内完成的 reasoning 快照默认收起，手动展开可读全文', (tester) async {
      final message = ValueNotifier(_aiMessage('', MessageStatus.streaming));
      addTearDown(message.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder<ChatMessage>(
              valueListenable: message,
              builder: (context, value, child) => MessageBubble(message: value),
            ),
          ),
        ),
      );
      expect(find.byType(ThinkingPanel), findsNothing);
      await tester.pump(const Duration(milliseconds: 80));
      message.value = message.value.withParts(
        text: '快速回复正文',
        thinking: '完整推演第一行\n完整推演第二行',
        status: MessageStatus.completed,
      );
      await tester.pump(const Duration(milliseconds: 16));
      expect(find.text('完整推演第一行\n完整推演第二行'), findsNothing);
      await tester.tap(find.text('已思考'));
      await tester.pump();
      expect(find.text('完整推演第一行\n完整推演第二行'), findsOneWidget);
      expect(find.text('快速回复正文', findRichText: true), findsOneWidget);
      expect(find.text('已思考'), findsOneWidget);
      expect(find.byType(ThinkingPanel), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('手动收起后正文和思考增量及状态切换都不覆盖偏好', (tester) async {
      final streaming = reasoningMessage(status: MessageStatus.streaming);
      await tester.pumpWidget(buildBubble(streaming));
      await tester.tap(find.text('已思考'));
      await tester.pump();
      await tester.tap(find.text('已思考'));
      await tester.pump();
      expect(find.text('推演过程'), findsNothing);
      final updated = streaming.withParts(thinking: '完整思考：先分析，再校验。');
      await tester.pumpWidget(buildBubble(updated));
      expect(
        find.text(updated.parts.whereType<ReasoningPart>().single.publicText),
        findsNothing,
      );
      await tester.pumpWidget(
        buildBubble(updated.copyWith(status: MessageStatus.completed)),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(updated.parts.whereType<ReasoningPart>().single.publicText),
        findsNothing,
      );
      await tester.tap(find.text('已思考'));
      await tester.pumpAndSettle();
      expect(
        find.text(updated.parts.whereType<ReasoningPart>().single.publicText),
        findsOneWidget,
      );
    });

    testWidgets('手动重新展开后完成时不自动折叠，错误正文仍显示', (tester) async {
      final streaming = reasoningMessage(status: MessageStatus.streaming);
      await tester.pumpWidget(buildBubble(streaming));
      await tester.tap(find.text('已思考'));
      await tester.pump();
      await tester.pumpWidget(
        buildBubble(streaming.copyWith(status: MessageStatus.completed)),
      );
      await tester.pumpAndSettle();
      expect(find.text('推演过程'), findsOneWidget);

      await tester.pumpWidget(
        buildBubble(
          streaming.withParts(
            status: MessageStatus.failed,
            text: '网络连接失败，请检查网络后重试',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('推演过程'), findsOneWidget);
      expect(find.text('回复未完成'), findsOneWidget);
      expect(find.text('网络连接失败，请检查网络后重试', findRichText: true), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('减少动态效果时生成光标可见且静止，依赖变化与销毁安全', (tester) async {
    Widget cursorApp({required bool reduced, required bool streaming}) {
      return MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
          child: child!,
        ),
        home: Scaffold(
          body: MessageBubble(
            message: _aiMessage(
              '答案',
              streaming ? MessageStatus.streaming : MessageStatus.completed,
            ),
          ),
        ),
      );
    }

    await tester.pumpWidget(cursorApp(reduced: true, streaming: true));
    await tester.pumpAndSettle();
    final cursor = find.byKey(const ValueKey('generation-cursor'));
    final cursorFade = find.descendant(
      of: cursor,
      matching: find.byType(FadeTransition),
    );
    expect(cursor, findsOneWidget);
    expect(tester.widget<FadeTransition>(cursorFade).opacity.value, 1);
    expect(tester.hasRunningAnimations, isFalse);

    await tester.pumpWidget(cursorApp(reduced: false, streaming: true));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.hasRunningAnimations, isTrue);
    await tester.pumpWidget(cursorApp(reduced: true, streaming: true));
    await tester.pumpAndSettle();
    expect(tester.widget<FadeTransition>(cursorFade).opacity.value, 1);
    expect(tester.hasRunningAnimations, isFalse);
    await tester.pumpWidget(cursorApp(reduced: true, streaming: false));
    await tester.pumpAndSettle();
    expect(cursor, findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final width in [320.0, 360.0]) {
    for (final scale in [1.3, 2.0]) {
      testWidgets('长消息/模型名 $width dp ${scale}x 无溢出且正文不被压窄', (tester) async {
        tester.view.physicalSize = Size(width, 760);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        const modelName = '非常长的服务商模型名称-deep-reasoning-model-2026-preview';
        const content =
            '# 阅读优先\n\n一段足够长的正文，应自然换行而不挤在思考旁边。\n\n'
            '- 第一项内容\n- 第二项内容\n\n'
            '[模型文档](https://example.com/models/a-very-long-model-name)\n\n'
            '```dart\nfinal text = "这是一个较长的代码示例";\n```';
        for (final theme in [AppTheme.light(), AppTheme.dark()]) {
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(scale),
                  disableAnimations: true,
                ),
                child: child!,
              ),
              home: Scaffold(
                body: ListView(
                  children: [
                    MessageBubble(
                      message: ChatMessage(
                        id: 'user',
                        conversationId: 'c1',
                        role: ChatRole.user,
                        parts: const [
                          TextPart(text: '用户的一段较长输入，也应有合理宽度并在右侧对齐。'),
                        ],
                        createdAt: DateTime(2026),
                      ),
                    ),
                    MessageBubble(
                      message: ChatMessage(
                        id: 'assistant',
                        conversationId: 'c1',
                        role: ChatRole.assistant,
                        parts: [
                          const ReasoningPart(publicText: '推演过程也会自然换行，不截掉原文。'),
                          TextPart(text: content),
                        ],
                        modelLabel: modelName,
                        status: MessageStatus.streaming,
                        createdAt: DateTime(2026),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          // 巧月编排几何：左轨 26dp（中心 12dp）+ 右边距 20dp，正文占满剩余宽度（width - 46）。
          expect(tester.getSize(find.byType(ChatMarkdown)).width, width - 46);
          final label = tester.widget<Text>(find.text(modelName));
          expect(label.maxLines, 1);
          expect(label.overflow, TextOverflow.ellipsis);
          expect(find.byType(ThinkingPanel), findsOneWidget);
        }
      });
    }
  }

  testWidgets('助手结尾操作栏仅保留紧凑的复制与重试按钮，移除更多按钮', (tester) async {
    final copied = <String>[];
    var regenerated = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: ListView(
            children: [
              MessageBubble(
                message: _aiMessage('需要复制的正文', MessageStatus.completed),
                onRegenerate: () async {
                  regenerated++;
                },
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final copyFinder = find.byKey(const ValueKey('copy-message'));
    final regenFinder = find.byKey(const ValueKey('regenerate-message'));
    expect(copyFinder, findsOneWidget);
    expect(regenFinder, findsOneWidget);
    expect(find.byKey(const ValueKey('more-message-actions')), findsNothing);

    final copyRect = tester.getRect(copyFinder);
    final regenRect = tester.getRect(regenFinder);
    // 32dp 紧凑按钮且无额外间缝，中心距恰等于按钮宽（不再因 48dp padded 扩张拉远）。
    expect(
      regenRect.center.dx - copyRect.center.dx,
      closeTo(ContentToolbox.buttonWidth, 0.5),
    );

    await tester.tap(copyFinder);
    await tester.pumpAndSettle();
    expect(copied, ['需要复制的正文']);
    expect(find.text('已复制'), findsOneWidget);

    await tester.tap(regenFinder);
    await tester.pumpAndSettle();
    expect(regenerated, 1);
  });

  testWidgets('用户消息长按选中正文而非直接复制，点按在左侧展开编辑与复制按钮', (tester) async {
    final copied = <String>[];
    var edited = 0;
    final selectionController = ChatSelectionController();
    addTearDown(selectionController.dispose);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final userMsg = ChatMessage(
      id: 'u1',
      conversationId: 'c1',
      role: ChatRole.user,
      parts: const [TextPart(text: '用户输入正文用于长按选区测试')],
      createdAt: DateTime(2026),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: ChatSelectionScope(
          controller: selectionController,
          child: Scaffold(
            body: ListView(
              children: [
                MessageBubble(
                  message: userMsg,
                  onEditUserMessage: () => edited++,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 默认隐藏左侧按钮。
    expect(find.byKey(const ValueKey('edit-user-message-u1')), findsNothing);
    expect(find.byKey(const ValueKey('copy-user-message-u1')), findsNothing);

    // 长按选中文本，不触发直接复制。
    await tester.longPress(find.text('用户输入正文用于长按选区测试'));
    await tester.pumpAndSettle();
    expect(copied, isEmpty);
    expect(selectionController.hasSelection, isTrue);

    // 有选区时点按气泡先清除选区，不立即展开操作按钮。
    await tester.tap(find.byKey(const ValueKey('user-message-bubble-u1')));
    await tester.pumpAndSettle();
    expect(selectionController.hasSelection, isFalse);
    expect(find.byKey(const ValueKey('edit-user-message-u1')), findsNothing);

    // 再次点按用户消息，在气泡左侧展开编辑与复制按钮。
    await tester.tap(find.byKey(const ValueKey('user-message-bubble-u1')));
    await tester.pumpAndSettle();
    final editFinder = find.byKey(const ValueKey('edit-user-message-u1'));
    final copyFinder = find.byKey(const ValueKey('copy-user-message-u1'));
    final bubbleFinder = find.byKey(const ValueKey('user-message-bubble-u1'));
    expect(editFinder, findsOneWidget);
    expect(copyFinder, findsOneWidget);

    final editRect = tester.getRect(editFinder);
    final copyRect = tester.getRect(copyFinder);
    final bubbleRect = tester.getRect(bubbleFinder);
    expect(editRect.right, lessThanOrEqualTo(copyRect.left + 0.5));
    expect(copyRect.right, lessThan(bubbleRect.left));

    // 点按复制按钮复制正文并收起左侧按钮。
    await tester.tap(copyFinder);
    await tester.pumpAndSettle();
    expect(copied, ['用户输入正文用于长按选区测试']);
    expect(find.byKey(const ValueKey('copy-user-message-u1')), findsNothing);

    // 再次点按并点击编辑按钮触发编辑回调并收起左侧按钮。
    await tester.tap(bubbleFinder);
    await tester.pumpAndSettle();
    await tester.tap(editFinder);
    await tester.pumpAndSettle();
    expect(edited, 1);
    expect(find.byKey(const ValueKey('edit-user-message-u1')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('代码块复制仍调用剪贴板并保留原始代码', (tester) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await pumpBubble(
      tester,
      _aiMessage('```dart\nfinal answer = 42;\n```', MessageStatus.completed),
    );
    await tester.tap(find.byTooltip('复制代码'));
    await tester.pumpAndSettle();
    expect(copied.single.trim(), 'final answer = 42;');
    expect(tester.takeException(), isNull);
  });
}
