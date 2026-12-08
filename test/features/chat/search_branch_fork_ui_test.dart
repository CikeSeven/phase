import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/theme/qiaoyue_colors.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/conversation.dart';
import 'package:phase/data/models/conversation_search_result.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/features/chat/chat_controller.dart';
import 'package:phase/features/chat/chat_transcript.dart';
import 'package:phase/features/chat/conversation_drawer.dart';
import 'package:phase/features/projects/project_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final baseTime = DateTime(2026, 12, 8, 10);

  ConversationThread makeThread(
    List<ChatMessage> messages,
    String currentId, {
    String title = '测试会话',
  }) {
    final byId = {for (final m in messages) m.id: m};
    final branch = <ChatMessage>[];
    String? cursor = currentId;
    final seen = <String>{};
    while (cursor != null && seen.add(cursor)) {
      final m = byId[cursor];
      if (m == null) break;
      branch.add(m);
      cursor = m.parentId;
    }
    return ConversationThread(
      conversation: Conversation(
        id: 'c1',
        title: title,
        createdAt: baseTime,
        updatedAt: baseTime,
        currentMessageId: currentId,
      ),
      messages: messages,
      branch: branch.reversed.toList(),
      currentMessageId: currentId,
    );
  }

  ChatMessage msg(
    String id, {
    String? parentId,
    required ChatRole role,
    required String text,
    int seconds = 0,
  }) => ChatMessage(
    id: id,
    conversationId: 'c1',
    parentId: parentId,
    role: role,
    status: MessageStatus.completed,
    parts: [TextPart(text: text)],
    createdAt: baseTime.add(Duration(seconds: seconds)),
  );

  for (final brightness in [Brightness.light, Brightness.dark]) {
    testWidgets('用户与助手同级分支切换、Fork 按钮在 320dp 窄屏与 $brightness 主题下无溢出且回调准确', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final allMessages = [
        msg('u1a', role: ChatRole.user, text: '初版问题', seconds: 0),
        msg('u1b', role: ChatRole.user, text: '修改后的问题', seconds: 1),
        msg(
          'a1a',
          parentId: 'u1b',
          role: ChatRole.assistant,
          text: '旧回答',
          seconds: 2,
        ),
        msg(
          'a1b',
          parentId: 'u1b',
          role: ChatRole.assistant,
          text: '新回答正文内容',
          seconds: 3,
        ),
      ];
      final thread = makeThread(allMessages, 'a1b');
      final visible = visibleMessages(thread, const ChatState());
      final projection = computeBranchProjection(
        thread: thread,
        visibleMessages: visible,
        isGeneratingThisConversation: false,
      );

      final switched = <(String, String)>[];
      final forked = <String>[];

      await tester.pumpWidget(
        MaterialApp(
          theme: brightness == Brightness.dark
              ? AppTheme.dark()
              : AppTheme.light(),
          home: Scaffold(
            body: ChatTranscript(
              conversationId: 'c1',
              messages: visible,
              branchProjection: projection,
              onRegenerate: () async {},
              onSwitchBranch: (info, targetRootId) {
                switched.add((info.visibleMessageId, targetRootId));
              },
              onForkMessage: (tailMessageId) async {
                forked.add(tailMessageId);
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 用户消息 u1b 显示 2/2，点击上一分支切向 u1a。
      expect(find.byKey(const ValueKey('branch-counter-u1b')), findsOneWidget);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('branch-counter-u1b')))
            .data,
        '2/2',
      );
      await tester.tap(find.byKey(const ValueKey('branch-prev-u1b')));
      await tester.pump();
      expect(switched, [('u1b', 'u1a')]);

      // 助手消息 a1b 显示 2/2 与 Fork 按钮，点击分别触发上一分支与 Fork。
      expect(find.byKey(const ValueKey('branch-counter-a1b')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('branch-prev-a1b')));
      await tester.pump();
      expect(switched.last, ('a1b', 'a1a'));

      await tester.tap(find.byKey(const ValueKey('fork-message-a1b')));
      await tester.pumpAndSettle();
      expect(forked, ['a1b']);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('超长虚拟化助手消息底部切片仍展示 Fork 与分支切换器', (tester) async {
    tester.view.physicalSize = const Size(360, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final longBody = List.generate(
      14,
      (i) => '## 段落 $i\n\n${'这是用于触发超长消息虚拟化切片渲染的详细说明内容。' * 8}',
    ).join('\n\n');
    final allMessages = [
      msg('u1', role: ChatRole.user, text: '给我完整报告', seconds: 0),
      msg(
        'a1',
        parentId: 'u1',
        role: ChatRole.assistant,
        text: '旧版本短答',
        seconds: 1,
      ),
      msg(
        'a2',
        parentId: 'u1',
        role: ChatRole.assistant,
        text: longBody,
        seconds: 2,
      ),
    ];
    final thread = makeThread(allMessages, 'a2', title: '长文会话');
    final visible = visibleMessages(thread, const ChatState());
    final projection = computeBranchProjection(
      thread: thread,
      visibleMessages: visible,
      isGeneratingThisConversation: false,
    );

    String? forkedTail;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: ChatTranscript(
            conversationId: 'c1',
            messages: visible,
            branchProjection: projection,
            onRegenerate: () async {},
            onSwitchBranch: (_, _) {},
            onForkMessage: (tailId) async {
              forkedTail = tailId;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('fork-message-a2')), findsOneWidget);
    expect(find.byKey(const ValueKey('branch-counter-a2')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('fork-message-a2')));
    await tester.pumpAndSettle();
    expect(forkedTail, 'a2');
    expect(tester.takeException(), isNull);
  });

  testWidgets('ChatTranscript 收到搜索跳转目标后滚至历史消息、消费 nonce 并触发后消退茜晕高亮', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // 构造 40 条消息（触发尾部锚定模式），依次测试深层历史（index 21）与顶部历史（index 1）的跳转定位与高亮消退。
    final allMessages = <ChatMessage>[];
    String? parentId;
    for (var i = 0; i < 40; i++) {
      final id = i.isEven ? 'u$i' : 'a$i';
      final text = i == 1
          ? '这里埋藏了顶部命中词TopFTS5目标'
          : i == 21
          ? '这里埋藏了深层历史命中词MidFTS5目标'
          : '第 $i 条历史对话内容，补充若干文字以拉高列表总滚动高度。';
      allMessages.add(
        msg(
          id,
          parentId: parentId,
          role: i.isEven ? ChatRole.user : ChatRole.assistant,
          text: text,
          seconds: i,
        ),
      );
      parentId = id;
    }

    final thread = makeThread(allMessages, allMessages.last.id, title: '长历史会话');
    final visible = visibleMessages(thread, const ChatState());
    final projection = computeBranchProjection(
      thread: thread,
      visibleMessages: visible,
      isGeneratingThisConversation: false,
    );

    final consumed = <int>[];
    final jumpTarget = ValueNotifier<ChatJumpTarget?>(null);
    addTearDown(jumpTarget.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(360, 640),
            disableAnimations: true,
          ),
          child: Scaffold(
            body: ValueListenableBuilder<ChatJumpTarget?>(
              valueListenable: jumpTarget,
              builder: (_, target, _) => ChatTranscript(
                conversationId: 'c1',
                messages: visible,
                branchProjection: projection,
                jumpTarget: target,
                onJumpTargetConsumed: consumed.add,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 初始停留在末尾，看不到早期消息 a21 与 a1。
    expect(find.byKey(const ValueKey('a21')), findsNothing);
    expect(find.byKey(const ValueKey('a1')), findsNothing);

    // 1. 跳至深层历史 a21（保持尾部锚定模式 O(1) 重定位）。
    jumpTarget.value = const ChatJumpTarget(
      conversationId: 'c1',
      messageId: 'a21',
      query: 'MidFTS5',
      nonce: 6,
    );
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }
    expect(consumed, [6]);
    expect(find.byKey(const ValueKey('a21')), findsOneWidget);

    // 2. 跳至顶部历史 a1（切至顶对齐模式并重置偏移，不滚出屏幕）。
    jumpTarget.value = const ChatJumpTarget(
      conversationId: 'c1',
      messageId: 'a1',
      query: 'TopFTS5',
      nonce: 7,
    );
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }

    expect(consumed, [6, 7]);
    expect(find.byKey(const ValueKey('a1')), findsOneWidget);

    // 验证命中时目标容器涂上茜晕高亮色 qy.halo。
    final highlightFinder = find.descendant(
      of: find.byKey(const ValueKey('a1')),
      matching: find.byWidgetPredicate(
        (w) =>
            w is AnimatedContainer &&
            w.decoration is BoxDecoration &&
            (w.decoration! as BoxDecoration).color == QiaoyueColors.light.halo,
      ),
    );
    expect(highlightFinder, findsOneWidget);

    // 1.25 秒后高亮自动消退为透明。
    await tester.pump(const Duration(milliseconds: 1250));
    expect(highlightFinder, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ConversationDrawer 全文搜索展示项目标签、正文片段与命中次数并触发跳转回调', (tester) async {
    tester.view.physicalSize = const Size(360, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();

    final conv = Conversation(
      id: 'c-proj',
      title: '性能优化记录',
      projectId: 'p1',
      createdAt: baseTime,
      updatedAt: baseTime,
    );
    final hit = ConversationSearchHit(
      conversation: conv,
      titleMatched: false,
      matchedMessageId: 'm-hit',
      matchedMessageRole: ChatRole.assistant,
      snippet: '…推荐开启 FTS5 全文索引并配合 BM25 排序…',
      matchCount: 3,
      matchedAt: baseTime,
      projectName: '相月客户端',
    );

    ConversationSearchHit? openedHit;
    String? openedQuery;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          standaloneConversationsProvider.overrideWith(
            (ref) => Stream.value(const []),
          ),
          projectsProvider.overrideWith((ref) => Stream.value(const [])),
          conversationSearchProvider(query: 'FTS5')
              .overrideWith((ref) async => [hit]),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: ConversationDrawer(
              width: 320,
              onOpenSearchHit: (h, q) {
                openedHit = h;
                openedQuery = q;
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('conversation-search')),
      'FTS5',
    );
    // 等待 150ms 防抖触发 FTS5 provider 查询。
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();

    expect(find.text('搜索结果'), findsOneWidget);
    expect(find.text('相月客户端'), findsOneWidget);
    expect(find.text('3 条消息命中'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('conversation-search-hit-c-proj')),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey('conversation-search-hit-c-proj')),
    );
    await tester.pumpAndSettle();

    expect(openedHit?.conversation.id, 'c-proj');
    expect(openedHit?.matchedMessageId, 'm-hit');
    expect(openedQuery, 'FTS5');
    expect(tester.takeException(), isNull);
  });
}
