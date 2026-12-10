import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/theme/app_motion.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/widgets/app_menu_anchor.dart';
import 'package:phase/data/datasources/local/attachment_storage.dart';
import 'package:phase/data/datasources/local/model_catalog_cache.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/conversation.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/model_catalog.dart';
import 'package:phase/data/models/model_request_record.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/repositories/agent_context_repository.dart';
import 'package:phase/data/repositories/agent_run_repository.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/model_request_repository.dart';
import 'package:phase/data/repositories/provider_profile_repository.dart';
import 'package:phase/data/repositories/tool_call_repository.dart';
import 'package:phase/features/chat/chat_controller.dart';
import 'package:phase/features/chat/chat_drawer_push_back.dart';
import 'package:phase/features/chat/chat_empty_state.dart';
import 'package:phase/features/chat/chat_page.dart';
import 'package:phase/features/chat/chat_transcript.dart';
import 'package:phase/features/chat/context/context_preview.dart';
import 'package:phase/features/chat/turn_choreography.dart';
import 'package:phase/features/settings/theme_mode_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_secure_storage.dart';
import '../../support/memory_assistants.dart';
import 'chat_performance_test.dart' show buildRichUltraLongHistory;

class _FakeConversationRepo implements ConversationRepository {
  _FakeConversationRepo(this.conversations, this.threads);

  final List<Conversation> conversations;
  final Map<String, ConversationThread> threads;
  final _threadControllers = <String, StreamController<ConversationThread?>>{};

  void updateThread(String conversationId, ConversationThread thread) {
    threads[conversationId] = thread;
    final controller = _threadControllers[conversationId];
    if (controller != null && !controller.isClosed) {
      controller.add(thread);
    }
  }

  Future<void> dispose() async {
    for (final controller in _threadControllers.values) {
      await controller.close();
    }
  }

  @override
  Stream<ConversationThread?> watchThread(String conversationId) async* {
    yield threads[conversationId];
    final controller = _threadControllers.putIfAbsent(
      conversationId,
      () => StreamController<ConversationThread?>.broadcast(),
    );
    yield* controller.stream;
  }

  @override
  Future<ConversationThread?> getThread(String conversationId) async =>
      threads[conversationId];

  @override
  Stream<List<Conversation>> watchConversations() =>
      Stream.value(conversations);

  @override
  Future<List<Attachment>> attachmentsFor(String conversationId) async =>
      const [];

  @override
  Future<Map<String, ToolCallRecord>> toolCallsByIds(
    Iterable<String> ids,
  ) async => const {};

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeToolCalls implements ToolCallRepository {
  _FakeToolCalls(Map<String, ToolCallRecord> records)
    : _records = Map<String, ToolCallRecord>.of(records);

  final Map<String, ToolCallRecord> _records;

  void putAll(Map<String, ToolCallRecord> extra) => _records.addAll(extra);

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

class _FakeRuns implements AgentRunRepository {
  @override
  Future<List<RecoveredRun>> recover({
    bool afterRestart = false,
    String? activeRunId,
  }) async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeRequests implements ModelRequestRepository {
  @override
  Stream<List<ModelRequestRecord>> watch(String conversationId) =>
      Stream.value(const []);

  @override
  Future<List<ModelRequestRecord>> list(String conversationId) async =>
      const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSummaries implements AgentContextRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeKeys extends SecureKeyStorage {
  _FakeKeys() : super(FakeSecureStorage());
}

class _SmoothnessHost {
  _SmoothnessHost({
    required this.repo,
    required this.toolCalls,
    required this.conversation,
    required this.messages,
    required this.pushBack,
    required this.container,
  });

  final _FakeConversationRepo repo;
  final _FakeToolCalls toolCalls;
  final Conversation conversation;
  final List<ChatMessage> messages;
  final ChatDrawerPushBackController pushBack;
  final ProviderContainer container;
}

Future<_SmoothnessHost> _pumpChatPage(
  WidgetTester tester, {
  required int messageCount,
  bool giantMessages = false,
  int drawerConversationCount = 30,
}) async {
  tester.view.physicalSize = const Size(412, 915);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  SharedPreferences.setMockInitialValues({});
  final preferences = await SharedPreferences.getInstance();
  final tempDir = Directory.systemTemp.createTempSync('phase_drawer_smooth');
  addTearDown(() => tempDir.deleteSync(recursive: true));

  const convId = 'smooth-conv-0';
  final history = messageCount == 0
      ? (
          messages: const <ChatMessage>[],
          toolCalls: const <String, ToolCallRecord>{},
        )
      : buildRichUltraLongHistory(
          conversationId: convId,
          count: messageCount,
          includeToolCalls: true,
          giantMessages: giantMessages,
        );

  final conversations = List.generate(
    drawerConversationCount,
    (i) => Conversation(
      id: i == 0 ? convId : 'smooth-conv-$i',
      title: '会话 #$i',
      currentMessageId: i == 0 && history.messages.isNotEmpty
          ? history.messages.last.id
          : null,
      createdAt: DateTime(2026, 1, 1).subtract(Duration(hours: i * 4)),
      updatedAt: DateTime(2026, 1, 1).subtract(Duration(hours: i * 4)),
    ),
  );

  final threads = <String, ConversationThread>{
    if (messageCount > 0)
      convId: ConversationThread(
        conversation: conversations.first,
        messages: history.messages,
        branch: history.messages,
        currentMessageId: history.messages.last.id,
      ),
  };

  final repo = _FakeConversationRepo(conversations, threads);
  final toolCalls = _FakeToolCalls(history.toolCalls);
  addTearDown(repo.dispose);

  final profile = ProviderProfile(
    id: 'smooth-profile',
    name: 'SmoothProvider',
    protocol: ApiProtocol.openaiCompletions,
    baseUrl: 'https://example.com/v1',
    defaultModel: 'claude-sonnet-4-2026',
    createdAt: DateTime(2026),
  );

  final router = GoRouter(
    routes: [GoRoute(path: '/', builder: (_, _) => const ChatPage())],
  );
  addTearDown(router.dispose);

  await tester.pumpWidget(
    ProviderScope(
      retry: (_, _) => null,
      overrides: [
        modelCatalogProvider.overrideWith((_) async => ModelCatalog.empty),
        sharedPreferencesProvider.overrideWith((_) => preferences),
        attachmentStorageProvider.overrideWith(
          (_) => AttachmentStorage(Directory(p.join(tempDir.path, 'att'))),
        ),
        conversationRepositoryProvider.overrideWith((_) => repo),
        agentRunRepositoryProvider.overrideWith((_) => _FakeRuns()),
        modelRequestRepositoryProvider.overrideWith((_) => _FakeRequests()),
        agentContextRepositoryProvider.overrideWith((_) => _FakeSummaries()),
        contextPreviewProvider.overrideWith((_, _) async => null),
        toolCallRepositoryProvider.overrideWith((_) => toolCalls),
        assistantRepositoryProvider.overrideWith((_) => MemoryAssistants()),
        providerProfilesProvider.overrideWith((_) => Stream.value([profile])),
        secureKeyStorageProvider.overrideWith((_) => _FakeKeys()),
      ],
      child: Consumer(
        builder: (context, ref, _) {
          final themeMode = ref.watch(themeModeControllerProvider);
          return MaterialApp.router(
            theme: AppTheme.light(),
            darkTheme: AppTheme.dark(),
            themeMode: themeMode,
            routerConfig: router,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: false),
              child: AppMotionTheme(child: child!),
            ),
          );
        },
      ),
    ),
  );

  final container = ProviderScope.containerOf(
    tester.element(find.byType(ChatPage)),
  );
  if (messageCount > 0) {
    container.read(activeConversationProvider.notifier).open(convId);
  }
  await tester.pumpAndSettle();

  final pushBack = tester
      .widget<ChatDrawerPushBackScope>(find.byType(ChatDrawerPushBackScope))
      .controller;

  return _SmoothnessHost(
    repo: repo,
    toolCalls: toolCalls,
    conversation: conversations.first,
    messages: history.messages,
    pushBack: pushBack,
    container: container,
  );
}

bool _isDescendantOf(RenderObject ro, RenderObject ancestor) {
  RenderObject? current = ro;
  while (current != null) {
    if (identical(current, ancestor)) return true;
    current = current.parent;
  }
  return false;
}

/// 验证指定上下文规模下，侧滑手势与按钮开关侧栏全链路满足零卡顿约束：
/// - 页面与消息列表 0 重建（不因侧栏开合/跨 50% 阈值重建 ChatPage/ChatTranscript/MessageBubble/ChatInputBar）；
/// - 推压期间仅首帧捕获 1 次纹理快照（顶栏 + 正文 = 2），不逐帧重绘矢量消息树；
/// - 侧栏列表菜单延迟挂载，不在拉出瞬间批量创建数十套浮层与焦点树；
/// - 侧栏完全收起后立即释放快照纹理且不再调度多余帧。
Future<void> _verifyZeroJankDrawerSlide(
  WidgetTester tester, {
  required String label,
  required int messageCount,
  bool giantMessages = false,
}) async {
  final host = await _pumpChatPage(
    tester,
    messageCount: messageCount,
    giantMessages: giantMessages,
  );
  final pushBack = host.pushBack;
  final transcriptRo = messageCount > 0
      ? tester.renderObject(find.byType(ChatTranscript))
      : null;

  final existingElements = <Element>{};
  void collect(Element e) {
    existingElements.add(e);
    e.visitChildren(collect);
  }

  collect(tester.binding.rootElement!);

  final forbiddenRebuilds = <String, int>{};
  const forbiddenTypes = {
    'ChatPage',
    'ChatTranscript',
    'MessageBubble',
    'ChatMarkdown',
    'ChatInputBar',
    'SelectionArea',
    'SelectableRegion',
  };
  var transcriptPaintsDuringSlide = 0;

  final prevRebuild = debugOnRebuildDirtyWidget;
  final prevPaint = debugOnProfilePaint;
  debugOnRebuildDirtyWidget = (Element e, bool _) {
    if (existingElements.contains(e)) {
      final name = e.widget.runtimeType.toString();
      if (forbiddenTypes.contains(name)) {
        forbiddenRebuilds[name] = (forbiddenRebuilds[name] ?? 0) + 1;
      }
    } else {
      existingElements.add(e);
    }
  };
  debugOnProfilePaint = (RenderObject ro) {
    if (pushBack.progress > 0 &&
        transcriptRo != null &&
        _isDescendantOf(ro, transcriptRo)) {
      transcriptPaintsDuringSlide++;
    }
  };
  addTearDown(() {
    debugOnRebuildDirtyWidget = prevRebuild;
    debugOnProfilePaint = prevPaint;
  });

  // 1) 手指横向滑动打开（覆盖越过 36dp 门槛、50% onDrawerChanged 与松手惯性落定）
  pushBack.debugResetMetrics();
  final openDrag = await tester.startGesture(const Offset(12, 450));
  for (var i = 0; i < 20; i++) {
    await openDrag.moveBy(const Offset(14, 0));
    await tester.pump(const Duration(milliseconds: 8));
  }
  expect(find.byType(Drawer), findsOneWidget);
  // 侧栏列表项不应在展开首帧提前挂载任何 AppMenuAnchor。
  expect(
    find.descendant(
      of: find.byType(Drawer),
      matching: find.byType(AppMenuAnchor),
    ),
    findsNothing,
  );
  await openDrag.up();
  await tester.pumpAndSettle();

  final scaffold = tester.state<ScaffoldState>(find.byType(Scaffold));
  expect(scaffold.isDrawerOpen, isTrue, reason: '[$label] 侧滑后应完全展开');
  expect(pushBack.progress, 1.0);
  expect(pushBack.debugHasActiveSnapshot, isTrue);
  expect(
    pushBack.debugSnapshotCaptureCount,
    2,
    reason: '[$label] 顶栏与正文应仅各抓 1 次纹理快照',
  );
  expect(
    pushBack.debugLivePaintCountDuringPushBack,
    0,
    reason: '[$label] 推压滑行期间不得回退实时重绘矢量消息树',
  );
  expect(tester.binding.hasScheduledFrame, isFalse);

  // 2) 手指反向滑动关闭（复用已有快照，不重复抓图、不重绘消息列表）
  final closeDrag = await tester.startGesture(const Offset(360, 450));
  for (var i = 0; i < 18; i++) {
    await closeDrag.moveBy(const Offset(-16, 0));
    await tester.pump(const Duration(milliseconds: 8));
  }
  await closeDrag.up();
  await tester.pumpAndSettle();

  expect(scaffold.isDrawerOpen, isFalse, reason: '[$label] 反向侧滑后应完全收起');
  expect(pushBack.progress, 0.0);
  expect(
    pushBack.debugHasActiveSnapshot,
    isFalse,
    reason: '[$label] 侧栏收起后必须立即释放 GPU 快照纹理',
  );
  expect(pushBack.debugSnapshotCaptureCount, 2);
  expect(pushBack.debugLivePaintCountDuringPushBack, 0);
  expect(tester.binding.hasScheduledFrame, isFalse);

  // 3) 点击顶栏按钮展开与关闭，同样满足 0 重建、0 实时重绘、0 纹理泄漏
  pushBack.debugResetMetrics();
  await tester.tap(find.byTooltip('打开侧栏'));
  await tester.pumpAndSettle();
  expect(scaffold.isDrawerOpen, isTrue);
  expect(pushBack.debugSnapshotCaptureCount, 2);
  expect(pushBack.debugLivePaintCountDuringPushBack, 0);
  expect(pushBack.debugHasActiveSnapshot, isTrue);

  await tester.tap(find.byTooltip('关闭侧栏'));
  await tester.pumpAndSettle();
  expect(scaffold.isDrawerOpen, isFalse);
  expect(pushBack.debugSnapshotCaptureCount, 2);
  expect(pushBack.debugLivePaintCountDuringPushBack, 0);
  expect(pushBack.debugHasActiveSnapshot, isFalse);
  expect(tester.binding.hasScheduledFrame, isFalse);

  expect(
    forbiddenRebuilds,
    isEmpty,
    reason: '[$label] 侧栏开关与拖拽不得触发页面或消息树重建: $forbiddenRebuilds',
  );
  expect(
    transcriptPaintsDuringSlide,
    0,
    reason: '[$label] 侧栏滑动推压期间消息列表绘制次数必须为 0',
  );
  expect(tester.takeException(), isNull);

  debugOnRebuildDirtyWidget = prevRebuild;
  debugOnProfilePaint = prevPaint;
  await tester.pumpWidget(const SizedBox.shrink());
}

void main() {
  testWidgets('空会话打开与关闭侧栏保持零重建与单次快照复原', (tester) async {
    await _verifyZeroJankDrawerSlide(tester, label: '空会话', messageCount: 0);
  });

  testWidgets('常规短上下文（10 条富消息）打开与侧滑侧栏零卡顿、零消息树重建与重绘', (tester) async {
    await _verifyZeroJankDrawerSlide(
      tester,
      label: '10 条富消息',
      messageCount: 10,
    );
  });

  testWidgets('长上下文（500 条富消息+工具调用）打开与侧滑侧栏零卡顿、与空会话同为 O(1) 快照合成', (tester) async {
    await _verifyZeroJankDrawerSlide(
      tester,
      label: '500 条富消息',
      messageCount: 500,
    );
  });

  testWidgets('超长上下文（5000 条消息）打开与侧滑侧栏保持 O(1) 零重建与零消息树重绘', (tester) async {
    await _verifyZeroJankDrawerSlide(
      tester,
      label: '5000 条超长上下文',
      messageCount: 5000,
    );
  });

  testWidgets('超大单条 Markdown 上下文（40 条 × ~1万字）侧滑侧栏仍只抓一次快照且零消息树重绘', (
    tester,
  ) async {
    await _verifyZeroJankDrawerSlide(
      tester,
      label: '40 条超大消息',
      messageCount: 40,
      giantMessages: true,
    );
  });

  testWidgets('500 条上下文持续高频流式输出期间侧滑侧栏不反复重抓快照，收起后立即显示最新内容', (tester) async {
    final host = await _pumpChatPage(tester, messageCount: 500);
    final pushBack = host.pushBack;
    final baseMessages = List<ChatMessage>.of(host.messages);
    final tail = baseMessages.last;
    final streamBuffer = StringBuffer(tail.text);

    pushBack.debugResetMetrics();
    final openDrag = await tester.startGesture(const Offset(12, 450));
    for (var i = 0; i < 20; i++) {
      await openDrag.moveBy(const Offset(14, 0));
      if (i >= 5 && i % 3 == 0) {
        streamBuffer.write('\n流式增量片段 #$i');
        final updated = [
          ...baseMessages.sublist(0, baseMessages.length - 1),
          tail.copyWith(
            status: MessageStatus.streaming,
            parts: [TextPart(text: streamBuffer.toString())],
          ),
        ];
        host.repo.updateThread(
          host.conversation.id,
          ConversationThread(
            conversation: host.conversation,
            messages: updated,
            branch: updated,
            currentMessageId: tail.id,
          ),
        );
      }
      await tester.pump(const Duration(milliseconds: 8));
    }
    // 拖动中途持续流式推送期间：绝不反复重抓纹理快照，也绝不回退实时重绘。
    expect(pushBack.debugSnapshotCaptureCount, 2);
    expect(pushBack.debugLivePaintCountDuringPushBack, 0);

    await openDrag.up();
    // 流式态有呼吸光标循环动画，用固定步进覆盖落定过程而非 pumpAndSettle。
    for (var i = 0; i < 45; i++) {
      await tester.pump(const Duration(milliseconds: 8));
    }

    // 侧滑落定后仍不反复重抓快照。
    expect(pushBack.progress, 1.0);
    expect(pushBack.debugSnapshotCaptureCount, 2);

    // 收起侧栏后释放快照并完整呈现最新流式文本。
    tester.state<ScaffoldState>(find.byType(Scaffold)).closeDrawer();
    for (var i = 0; i < 45; i++) {
      await tester.pump(const Duration(milliseconds: 8));
    }
    expect(pushBack.progress, 0.0);
    expect(pushBack.debugHasActiveSnapshot, isFalse);
    expect(
      find.textContaining('流式增量片段 #18', findRichText: true),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('有消息会话打开侧栏后点击新会话、切换深色模式及懒加载会话菜单均正常无残影', (tester) async {
    final host = await _pumpChatPage(
      tester,
      messageCount: 100,
      drawerConversationCount: 40,
    );
    final pushBack = host.pushBack;

    // 1) 打开侧栏：会话菜单延迟挂载，点击更多按钮才即时挂载并弹出。
    await tester.tap(find.byTooltip('打开侧栏'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(Drawer),
        matching: find.byType(AppMenuAnchor),
      ),
      findsNothing,
    );
    expect(pushBack.debugHasActiveSnapshot, isTrue);

    await tester.tap(
      find.byKey(const ValueKey('conversation-menu-smooth-conv-0')),
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(Drawer),
        matching: find.byType(AppMenuAnchor),
      ),
      findsOneWidget,
    );
    expect(find.text('重命名'), findsOneWidget);
    // 关闭菜单
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    // 2) 侧栏不再展示深色模式开关；打开状态下外部切换深色模式时，应实时更新底色且不保留浅色旧快照。
    expect(find.text('深色'), findsNothing);
    await host.container
        .read(themeModeControllerProvider.notifier)
        .setThemeMode(ThemeMode.dark);
    await tester.pumpAndSettle();
    expect(pushBack.debugHasActiveSnapshot, isFalse);
    expect(
      Theme.of(tester.element(find.byType(ChatPage))).brightness,
      Brightness.dark,
    );

    // 3) 点击「新会话」清空消息列表并收起侧栏，快照立即失效释放且展示空状态。
    await tester.tap(find.text('新会话'));
    await tester.pumpAndSettle();
    expect(find.byType(Drawer), findsNothing);
    expect(find.byType(ChatEmptyState), findsOneWidget);
    expect(pushBack.debugHasActiveSnapshot, isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('活跃滚动窗口高频挤出、珠子飞行与巨型工具调用期间侧滑侧栏零重抓快照与零实时回退', (tester) async {
    final host = await _pumpChatPage(tester, messageCount: 500);
    final pushBack = host.pushBack;
    final baseMessages = List<ChatMessage>.of(host.messages);
    final baseTime = DateTime(2026, 12, 7, 20, 0);

    final giantShellStdout = List.generate(
      5000,
      (line) => '[00:01.$line] PASS auth_suite_case_$line',
    ).join('\n');
    final giantDiffOld = List.generate(
      2000,
      (line) => 'final oldToken$line = $line;',
    ).join('\n');
    final giantDiffNew = List.generate(
      2000,
      (line) => 'final newToken$line = ${line * 2};',
    ).join('\n');
    final giantThinking = List.generate(
      400,
      (line) => '第 $line 段：追踪并发刷新锁与原子会话落盘逻辑，确认无死锁与竞态。',
    ).join('\n');

    final extraRecords = <String, ToolCallRecord>{};
    final parts = <MessagePart>[];
    for (var i = 0; i < 6; i++) {
      parts.add(
        ReasoningPart(
          publicText: i == 5
              ? '### 排查阶段 $i\n$giantThinking'
              : '### 排查阶段 $i\n持续跟踪并发刷新锁与会话存储原子写入。',
          durationMs: 1500,
          startedAt: baseTime.add(Duration(seconds: i * 2)),
        ),
      );
      final id = 'rw-tc-$i';
      parts.add(ToolCallPart(toolCallId: id));
      extraRecords[id] = i.isEven
          ? ToolCallRecord(
              id: id,
              runId: 'run-rw-drawer',
              assistantMessageId: 'a-live-rw',
              toolName: 'shell',
              arguments: {
                'command': 'flutter test test/auth_$i.dart',
                'description': '运行第 $i 组测试（5000 行日志）',
              },
              channel: ExecutionChannel.app,
              defaultPolicy: ToolPolicy.allow,
              status: ToolCallStatus.succeeded,
              result:
                  '{"stdout":"${giantShellStdout.replaceAll('\n', '\\n')}","stderr":"","exitCode":0}',
              createdAt: baseTime.add(Duration(seconds: i * 2)),
              finishedAt: baseTime.add(Duration(seconds: i * 2 + 1)),
            )
          : ToolCallRecord(
              id: id,
              runId: 'run-rw-drawer',
              assistantMessageId: 'a-live-rw',
              toolName: 'edit_file',
              arguments: {
                'path': 'lib/auth/session_store_$i.dart',
                'edits': [
                  {'oldText': giantDiffOld, 'newText': giantDiffNew},
                ],
              },
              channel: ExecutionChannel.app,
              defaultPolicy: ToolPolicy.allow,
              status: ToolCallStatus.succeeded,
              result: '已替换 1 处文本。',
              createdAt: baseTime.add(Duration(seconds: i * 2)),
              finishedAt: baseTime.add(Duration(seconds: i * 2 + 1)),
            );
    }
    host.toolCalls.putAll(extraRecords);

    final liveMsg = ChatMessage(
      id: 'a-live-rw',
      conversationId: host.conversation.id,
      parentId: baseMessages.last.id,
      role: ChatRole.assistant,
      status: MessageStatus.streaming,
      modelLabel: '相月',
      parts: parts.sublist(0, 6),
      createdAt: baseTime,
    );

    host.repo.updateThread(
      host.conversation.id,
      ConversationThread(
        conversation: host.conversation,
        messages: [...baseMessages, liveMsg],
        branch: [...baseMessages, liveMsg],
        currentMessageId: liveMsg.id,
      ),
    );
    await tester.pump(const Duration(milliseconds: 32));

    pushBack.debugResetMetrics();
    final openDrag = await tester.startGesture(const Offset(12, 450));
    for (var i = 0; i < 20; i++) {
      await openDrag.moveBy(const Offset(14, 0));
      if (i == 6 || i == 12 || i == 16) {
        final take = i == 6
            ? 8
            : i == 12
            ? 10
            : 12;
        final updated = [
          ...baseMessages,
          liveMsg.copyWith(parts: parts.sublist(0, take)),
        ];
        host.repo.updateThread(
          host.conversation.id,
          ConversationThread(
            conversation: host.conversation,
            messages: updated,
            branch: updated,
            currentMessageId: liveMsg.id,
          ),
        );
      }
      await tester.pump(const Duration(milliseconds: 8));
    }

    // 滚动窗口高频推进与挤出期间侧滑侧栏：绝不反复重抓快照，绝不回退实时绘制。
    expect(pushBack.debugSnapshotCaptureCount, 2);
    expect(pushBack.debugLivePaintCountDuringPushBack, 0);

    await openDrag.up();
    for (var i = 0; i < 45; i++) {
      await tester.pump(const Duration(milliseconds: 8));
    }
    expect(pushBack.progress, 1.0);
    expect(pushBack.debugSnapshotCaptureCount, 2);

    tester.state<ScaffoldState>(find.byType(Scaffold)).closeDrawer();
    for (var i = 0; i < 45; i++) {
      await tester.pump(const Duration(milliseconds: 8));
    }
    expect(pushBack.progress, 0.0);
    expect(pushBack.debugHasActiveSnapshot, isFalse);
    expect(
      find.text('已收起 ${parts.length - kDefaultChoreographyWindowSize} 条'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
