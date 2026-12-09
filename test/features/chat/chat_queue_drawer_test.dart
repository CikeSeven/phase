import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/features/chat/chat_message_queue.dart';
import 'package:phase/features/chat/chat_queue_drawer.dart';

QueuedChatMessage _queued(
  String id,
  String text, {
  QueuedMessageKind kind = QueuedMessageKind.queue,
  List<Attachment> attachments = const [],
}) => QueuedChatMessage(
  id: id,
  conversationId: 'c1',
  text: text,
  attachments: attachments,
  createdAt: DateTime(2026),
  kind: kind,
);

Widget _harness({
  required ConversationMessageQueueState queue,
  bool isGenerating = true,
  bool awaitingBackgroundTasks = false,
  bool hidden = false,
  bool dark = false,
  bool reduceMotion = false,
  ValueChanged<QueuedChatMessage>? onSteer,
  ValueChanged<QueuedChatMessage>? onRecall,
  ValueChanged<QueuedChatMessage>? onDelete,
  VoidCallback? onResume,
}) => MaterialApp(
  theme: AppTheme.light(),
  darkTheme: AppTheme.dark(),
  themeMode: dark ? ThemeMode.dark : ThemeMode.light,
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: reduceMotion),
    child: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: ChatQueueDrawer(
          queue: queue,
          isGenerating: isGenerating,
          awaitingBackgroundTasks: awaitingBackgroundTasks,
          hidden: hidden,
          onSteer: onSteer ?? (_) {},
          onRecall: onRecall ?? (_) {},
          onDelete: onDelete ?? (_) {},
          onResume: onResume ?? () {},
        ),
      ),
    ),
  ),
);

void main() {
  for (final dark in [false, true]) {
    final mode = dark ? '深色' : '浅色';

    testWidgets('$mode 展示排队与即将引导条目，支持引导/撤回/删除/恢复操作', (tester) async {
      final steered = <String>[];
      final recalled = <String>[];
      final deleted = <String>[];
      var resumed = 0;

      final queue = ConversationMessageQueueState(
        pendingSteers: [
          _queued('s1', '优先改用 JSON 输出', kind: QueuedMessageKind.steering),
        ],
        queuedMessages: [
          _queued(
            'q1',
            '补充单元测试',
            attachments: [
              Attachment(
                id: 'img1',
                kind: AttachmentKind.image,
                name: 'shot.png',
                mimeType: 'image/png',
                size: 1024,
                localPath: '/tmp/shot.png',
                createdAt: DateTime(2026),
              ),
            ],
          ),
        ],
        paused: true,
      );

      await tester.pumpWidget(
        _harness(
          queue: queue,
          dark: dark,
          onSteer: (item) => steered.add(item.id),
          onRecall: (item) => recalled.add(item.id),
          onDelete: (item) => deleted.add(item.id),
          onResume: () => resumed++,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('已暂停 · 2 条待发送'), findsOneWidget);
      expect(find.text('即将引导'), findsOneWidget);
      expect(find.text('优先改用 JSON 输出'), findsOneWidget);
      expect(find.text('补充单元测试'), findsOneWidget);
      expect(find.text('1 张图片'), findsOneWidget);
      // 已处于即将引导态的条目不再重复展示引导按钮。
      expect(find.byKey(const ValueKey('queue-steer-s1')), findsNothing);
      expect(find.byKey(const ValueKey('queue-steer-q1')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('queue-steer-q1')));
      await tester.tap(find.byKey(const ValueKey('queue-recall-q1')));
      await tester.tap(find.byKey(const ValueKey('queue-delete-s1')));
      await tester.tap(find.byKey(const ValueKey('chat-queue-resume')));
      await tester.pump();

      expect(steered, ['q1']);
      expect(recalled, ['q1']);
      expect(deleted, ['s1']);
      expect(resumed, 1);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('动效规范：收起起手即动（约 20% 时长收掉超 40% 高度），中途反向连续不跳变', (tester) async {
    final populated = ConversationMessageQueueState(
      queuedMessages: [_queued('q1', '第一条排队消息'), _queued('q2', '第二条排队消息')],
    );

    await tester.pumpWidget(_harness(queue: populated));
    await tester.pumpAndSettle();
    final drawer = find.byKey(const ValueKey('chat-queue-drawer'));
    final openHeight = tester.getSize(drawer).height;
    expect(openHeight, greaterThan(80));

    // 反向关闭（menuClose = 240ms）：20% 时长 ≈ 48ms 内已完成 40% 以上高度收起。
    await tester.pumpWidget(
      _harness(queue: const ConversationMessageQueueState()),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    final collapsedEarly = tester.getSize(drawer).height;
    expect(collapsedEarly, lessThan(openHeight * 0.6));
    expect(collapsedEarly, greaterThan(0));

    // 中途反向重新展开：下一帧高度连续不跳变。
    await tester.pumpWidget(_harness(queue: populated));
    await tester.pump();
    expect(tester.getSize(drawer).height, closeTo(collapsedEarly, 2));
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.getSize(drawer).height, greaterThan(collapsedEarly));
    await tester.pumpAndSettle();
    expect(tester.getSize(drawer).height, closeTo(openHeight, 1));
  });

  testWidgets('减少动画偏好下展开与收起即时到位', (tester) async {
    final populated = ConversationMessageQueueState(
      queuedMessages: [_queued('q1', '单条排队')],
    );

    await tester.pumpWidget(_harness(queue: populated, reduceMotion: true));
    expect(find.text('待发送队列 · 1'), findsOneWidget);
    expect(tester.hasRunningAnimations, isFalse);

    await tester.pumpWidget(
      _harness(
        queue: const ConversationMessageQueueState(),
        reduceMotion: true,
      ),
    );
    expect(find.text('待发送队列 · 1'), findsNothing);
    expect(tester.hasRunningAnimations, isFalse);
  });

  for (final dark in [false, true]) {
    testWidgets('等待后台任务态展示等待标题并提供单条立即发送（${dark ? '深色' : '浅色'}）', (
      tester,
    ) async {
      QueuedChatMessage? sent;
      final item = _queued('q-bg', '等构建完再跑测试');

      await tester.pumpWidget(
        _harness(
          queue: ConversationMessageQueueState(queuedMessages: [item]),
          isGenerating: false,
          awaitingBackgroundTasks: true,
          dark: dark,
          onSteer: (m) => sent = m,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('等待后台任务 · 1 条待发送'), findsOneWidget);
      expect(find.byKey(const ValueKey('chat-queue-resume')), findsNothing);
      expect(find.byTooltip('立即发送'), findsOneWidget);

      await tester.tap(find.byKey(ValueKey('queue-steer-${item.id}')));
      await tester.pump();
      expect(sent?.id, 'q-bg');
      expect(tester.takeException(), isNull);
    });
  }
}
