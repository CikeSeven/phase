import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/theme/qiaoyue_colors.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/features/chat/chat_controller.dart';
import 'package:phase/features/chat/message_bubble.dart';
import 'package:phase/features/chat/streaming_tool_call.dart';
import 'package:phase/features/chat/streaming_tool_card.dart';
import 'package:phase/core/widgets/icons/icons.dart';

import '../../support/qiaoyue_icon_finders.dart';

class _StubChatController extends ChatController {
  _StubChatController(this._initial);
  final ChatState _initial;

  @override
  ChatState build() => _initial;
}

void main() {
  Widget wrap(
    Widget child, {
    bool dark = false,
    ChatState state = const ChatState(),
  }) => ProviderScope(
    overrides: [
      chatControllerProvider.overrideWith(() => _StubChatController(state)),
    ],
    child: MaterialApp(
      theme: dark ? AppTheme.dark() : AppTheme.light(),
      themeAnimationDuration: Duration.zero,
      builder: (context, inner) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: true),
        child: inner!,
      ),
      home: Scaffold(
        body: ListView(padding: const EdgeInsets.all(16), children: [child]),
      ),
    ),
  );

  group('StreamingToolCard 展示规格', () {
    testWidgets('shell 无描述时仅显示终端图标，不显示工具名与行数，也不抬升', (tester) async {
      final call = StreamingToolCall(
        id: 'live-shell-1',
        partId: 'tool_0',
        toolName: 'shell',
        startedAt: DateTime.now().subtract(const Duration(seconds: 2)),
        rawBytes: 1024,
      );

      await tester.pumpWidget(
        wrap(StreamingToolCard(call: call, showThreadRail: true)),
      );
      await tester.pump();

      expect(find.byQiaoyueIcon(QiaoyueIcons.terminal), findsOneWidget);
      expect(find.text('执行命令'), findsNothing);
      expect(
        find.byKey(const ValueKey('streaming-tool-metric-live-shell-1')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('streaming-tool-preview-live-shell-1')),
        findsNothing,
      );
    });

    testWidgets('shell 提供 description 时显示终端图标与描述，不显示行数', (tester) async {
      final call = StreamingToolCall(
        id: 'live-shell-2',
        partId: 'tool_0',
        toolName: 'shell',
        description: '构建并运行集成测试',
        startedAt: DateTime.now().subtract(const Duration(seconds: 2)),
        rawBytes: 2048,
      );

      await tester.pumpWidget(
        wrap(StreamingToolCard(call: call, showThreadRail: true)),
      );
      await tester.pump();

      expect(find.byQiaoyueIcon(QiaoyueIcons.terminal), findsOneWidget);
      expect(find.text('构建并运行集成测试'), findsOneWidget);
      expect(find.text('执行命令'), findsNothing);
      expect(
        find.byKey(const ValueKey('streaming-tool-metric-live-shell-2')),
        findsNothing,
      );
    });

    testWidgets('write_file 短内容初始保持紧凑单行，超过 300ms 或达 3 行后自动抬升展示尾部预览', (
      tester,
    ) async {
      final shortCall = StreamingToolCall(
        id: 'live-write-1',
        partId: 'tool_0',
        toolName: 'write_file',
        target: 'lib/app.dart',
        lineCount: 1,
        previewText: 'void main() {}',
        startedAt: DateTime.now(),
      );

      await tester.pumpWidget(
        wrap(StreamingToolCard(call: shortCall, showThreadRail: true)),
      );
      await tester.pump();

      expect(find.text('写入文件'), findsOneWidget);
      expect(find.text('lib/app.dart'), findsOneWidget);
      expect(find.text('1 行'), findsOneWidget);
      expect(find.textContaining('生成中'), findsNothing);
      expect(
        find.byKey(const ValueKey('streaming-tool-preview-live-write-1')),
        findsNothing,
      );

      // 超过 300ms 防抖阈值后平滑抬升展示预览窗。
      await tester.pump(const Duration(milliseconds: 350));
      expect(
        find.byKey(const ValueKey('streaming-tool-preview-live-write-1')),
        findsOneWidget,
      );
      expect(find.text('void main() {}'), findsOneWidget);
    });

    testWidgets('write_file 达到多行时在浅色与深色主题下立即抬升显示行数与代码预览', (tester) async {
      for (final dark in [false, true]) {
        final multiLineCall = StreamingToolCall(
          id: 'live-write-multi-$dark',
          partId: 'tool_0',
          toolName: 'write_file',
          description: '写入核心路由表',
          target: 'lib/core/router/app_router.dart',
          lineCount: 420,
          previewText: 'final router = GoRouter(\n  routes: [\n  ],\n);',
          startedAt: DateTime.now(),
        );

        await tester.pumpWidget(
          wrap(
            StreamingToolCard(call: multiLineCall, showThreadRail: true),
            dark: dark,
          ),
        );
        await tester.pump();

        expect(find.text('写入核心路由表'), findsOneWidget);
        expect(find.text('420 行'), findsOneWidget);
        expect(find.text('lib/core/router/app_router.dart'), findsOneWidget);
        expect(
          find.byKey(ValueKey('streaming-tool-preview-live-write-multi-$dark')),
          findsOneWidget,
        );
      }
    });
  });

  group('MessageBubble 流式工具与未完成提示行集成', () {
    testWidgets('流式消息只有流式工具块时直接渲染工具行，不误显示正在思考或多余光标', (tester) async {
      final call = StreamingToolCall(
        id: 'live-1',
        partId: 'tool_0',
        toolName: 'shell',
        description: '查看提交记录',
        startedAt: DateTime.now(),
      );
      final state = ChatState(
        activeConversationId: 'conv-1',
        isGenerating: true,
        runningConversationId: 'conv-1',
        streamingMessageId: 'msg-1',
        streamingParts: const [ToolCallPart(toolCallId: 'live-1')],
        streamingToolCalls: {'live-1': call},
      );
      final message = ChatMessage(
        id: 'msg-1',
        conversationId: 'conv-1',
        role: ChatRole.assistant,
        status: MessageStatus.streaming,
        parts: const [ToolCallPart(toolCallId: 'live-1')],
        createdAt: DateTime(2026, 12, 7),
      );

      await tester.pumpWidget(
        wrap(MessageBubble(message: message, isRunning: true), state: state),
      );
      await tester.pump();

      expect(find.byQiaoyueIcon(QiaoyueIcons.terminal), findsOneWidget);
      expect(find.text('查看提交记录'), findsOneWidget);
      expect(find.text('正在思考'), findsNothing);
      expect(find.byKey(const ValueKey('generation-cursor')), findsNothing);
    });

    testWidgets('已取消生成与生成中断的持久化工具痕迹按工具类型与主题色展示', (tester) async {
      final message = ChatMessage(
        id: 'msg-cancelled',
        conversationId: 'conv-1',
        role: ChatRole.assistant,
        status: MessageStatus.cancelled,
        parts: const [
          IncompleteToolCallPart(
            partId: 'tool_0',
            toolName: 'shell',
            reason: IncompleteToolCallReason.cancelled,
          ),
          IncompleteToolCallPart(
            partId: 'tool_1',
            toolName: 'write_file',
            target: 'lib/demo.dart',
            lineCount: 420,
            reason: IncompleteToolCallReason.cancelled,
          ),
          IncompleteToolCallPart(
            partId: 'tool_2',
            toolName: 'write_file',
            description: '覆盖配置文件',
            lineCount: 120,
            reason: IncompleteToolCallReason.interrupted,
          ),
        ],
        createdAt: DateTime(2026, 12, 7),
      );

      for (final dark in [false, true]) {
        await tester.pumpWidget(
          wrap(MessageBubble(message: message), dark: dark),
        );
        await tester.pump();

        expect(find.byQiaoyueIcon(QiaoyueIcons.terminal), findsOneWidget);
        expect(find.text('执行命令'), findsNothing);
        expect(find.text('已取消生成'), findsOneWidget);
        expect(find.text('lib/demo.dart'), findsOneWidget);
        expect(find.text('420 行 · 已取消生成'), findsOneWidget);
        expect(find.text('覆盖配置文件'), findsOneWidget);
        expect(find.text('120 行 · 生成中断'), findsOneWidget);

        final interruptedText = tester.widget<Text>(find.text('120 行 · 生成中断'));
        final expectedErr = dark
            ? QiaoyueColors.dark.err
            : QiaoyueColors.light.err;
        expect(interruptedText.style?.color, expectedErr);
      }
    });
  });
}
