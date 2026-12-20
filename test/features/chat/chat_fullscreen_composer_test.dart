import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/theme/app_motion.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/attachment_storage.dart';
import 'package:phase/data/datasources/local/model_catalog_cache.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/context_summary.dart';
import 'package:phase/data/models/conversation.dart';
import 'package:phase/data/models/conversation_branch.dart';
import 'package:phase/data/models/conversation_mode.dart';
import 'package:phase/data/models/conversation_search_result.dart';
import 'package:phase/data/models/generation_speed.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/model_catalog.dart';
import 'package:phase/data/models/model_request_record.dart';
import 'package:phase/data/models/model_selection.dart' as model;
import 'package:phase/data/models/permission_mode.dart';
import 'package:phase/data/models/personalization.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/token_usage.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/repositories/agent_context_repository.dart';
import 'package:phase/data/repositories/agent_run_repository.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/model_request_repository.dart';
import 'package:phase/data/repositories/provider_profile_repository.dart';
import 'package:phase/data/repositories/tool_call_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/chat/branch_lineage.dart';
import 'package:phase/features/chat/chat_controller.dart';
import 'package:phase/features/chat/chat_editing_banner.dart';
import 'package:phase/features/chat/chat_expand_composer_button.dart';
import 'package:phase/features/chat/chat_fullscreen_composer_route.dart';
import 'package:phase/features/chat/chat_fullscreen_composer_sheet.dart';
import 'package:phase/features/chat/chat_input_surface.dart';
import 'package:phase/features/chat/chat_page.dart';
import 'package:phase/features/chat/chat_send_button.dart';
import 'package:phase/features/chat/context/context_preview.dart';
import 'package:phase/features/commands/command_channel_driver.dart';
import 'package:phase/features/execution/channel_driver.dart';
import 'package:phase/providers/ai_provider.dart';
import 'package:phase/providers/provider_factory.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/async_test_helpers.dart';
import '../../support/fake_channel_driver.dart';
import '../../support/fake_command_channel_driver.dart';
import '../../support/fake_secure_storage.dart';
import '../../support/memory_assistants.dart';

final _profile = ProviderProfile(
  id: 'profile',
  name: '测试服务商',
  protocol: ApiProtocol.openaiCompletions,
  baseUrl: 'https://example.com/v1',
  defaultModel: 'test-model',
  createdAt: DateTime(2026),
);

class _MemoryRequests implements ModelRequestRepository {
  @override
  Future<void> prepare(ModelRequestRecord record) async {}
  @override
  Future<void> start(String id, {Future<void> Function()? onStart}) async =>
      onStart?.call();
  @override
  Future<void> sample(
    String id,
    TokenUsage? usage,
    int revision, {
    String? responseModelId,
  }) async {}
  @override
  Future<List<ModelRequestRecord>> list(String id) async => [];
  @override
  Stream<List<ModelRequestRecord>> watch(String id) => Stream.value([]);
  @override
  Future<void> interruptPending({
    String? runId,
    String errorCode = 'interrupted',
  }) async {}
  @override
  Future<void> settle(
    String id, {
    required ModelRequestStatus status,
    required TokenUsage? usage,
    required int revision,
    bool usageComplete = false,
    ModelRequestTiming? timing,
    String? responseModelId,
    String? errorCode,
    Future<void> Function()? persistResult,
  }) async => persistResult?.call();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MemorySummaries implements AgentContextRepository {
  @override
  Future<List<ContextSummary>> list(String id) async => [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MemoryRuns implements AgentRunRepository {
  final runs = <String, AgentRun>{};

  @override
  Future<List<RecoveredRun>> recover({
    bool afterRestart = false,
    String? activeRunId,
  }) async => const [];

  @override
  Future<AgentRun> create(AgentRun run) async {
    runs[run.id] = run;
    return run;
  }

  @override
  Future<AgentRun> beginTurn(String runId) =>
      _update(runId, (run) => run.copyWith(turnCount: run.turnCount + 1));

  @override
  Future<AgentRun> countModelAttempt(String runId) => _update(
    runId,
    (run) => run.copyWith(modelAttemptCount: run.modelAttemptCount + 1),
  );

  @override
  Future<AgentRun> finishTurn(String runId, {String? currentMessageId}) =>
      _update(
        runId,
        (run) => run.copyWith(
          currentMessageId: currentMessageId,
          activeToolCallId: null,
        ),
      );

  @override
  Future<AgentRun> finish(
    String runId, {
    required RunStatus status,
    RunFinishReason? finishReason,
    String? currentMessageId,
  }) => _update(
    runId,
    (run) => run.copyWith(
      status: status,
      finishReason: finishReason,
      currentMessageId: currentMessageId,
      clearActiveToolCall: true,
      finishedAt: DateTime.now(),
    ),
  );

  Future<AgentRun> _update(
    String runId,
    AgentRun Function(AgentRun run) change,
  ) async {
    final updated = change(runs[runId]!);
    runs[runId] = updated;
    return updated;
  }

  @override
  Future<AgentRun?> getById(String runId) async => runs[runId];

  @override
  Future<List<AgentRun>> listByConversation(String conversationId) async =>
      runs.values.where((r) => r.conversationId == conversationId).toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('测试不涉及该运行仓储方法');
}

class _UnusedToolCalls implements ToolCallRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('测试不涉及工具记录');
}

class _MemoryConversations implements ConversationRepository {
  final items = <Conversation>[];
  final messages = <String, List<ChatMessage>>{};
  final _changes = StreamController<void>.broadcast(sync: true);
  int createCalls = 0;

  void _notify() {
    if (!_changes.isClosed) _changes.add(null);
  }

  void seedLongConversation(String id, int pairs) {
    final now = DateTime(2026, 9, 9);
    final list = <ChatMessage>[];
    String? parentId;
    for (var i = 0; i < pairs; i++) {
      final userMsg = ChatMessage(
        id: 'u-$i',
        conversationId: id,
        parentId: parentId,
        role: ChatRole.user,
        parts: [TextPart(text: '用户长消息 $i\n' * 4)],
        status: MessageStatus.completed,
        createdAt: now.add(Duration(seconds: i * 2)),
      );
      list.add(userMsg);
      final assistantMsg = ChatMessage(
        id: 'a-$i',
        conversationId: id,
        parentId: userMsg.id,
        role: ChatRole.assistant,
        parts: [TextPart(text: '助手回复 $i：用于撑起消息列表以便向上滚动触发回到底部按钮。\n' * 4)],
        status: MessageStatus.completed,
        createdAt: now.add(Duration(seconds: i * 2 + 1)),
      );
      list.add(assistantMsg);
      parentId = assistantMsg.id;
    }
    items.add(
      Conversation(
        id: id,
        title: '长历史会话',
        currentMessageId: parentId,
        createdAt: now,
        updatedAt: now,
      ),
    );
    messages[id] = list;
  }

  @override
  WorkspaceRepository get workspaces => throw UnimplementedError('测试不涉及工作区');

  @override
  AttachmentStorage? get attachments => null;

  @override
  Stream<List<Conversation>> watchConversations() async* {
    yield [...items];
    await for (final _ in _changes.stream) {
      yield [...items];
    }
  }

  @override
  Stream<ConversationThread?> watchThread(String conversationId) async* {
    ConversationThread build() {
      final branch = [...?messages[conversationId]];
      final conversation = items.firstWhere(
        (item) => item.id == conversationId,
        orElse: () => Conversation(
          id: conversationId,
          title: '',
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026),
        ),
      );
      return ConversationThread(
        conversation: conversation,
        messages: branch,
        branch: branch,
        currentMessageId: branch.isEmpty ? null : branch.last.id,
      );
    }

    yield build();
    await for (final _ in _changes.stream) {
      yield build();
    }
  }

  @override
  Future<ConversationThread?> getThread(String conversationId) =>
      watchThread(conversationId).first;

  @override
  Future<Conversation> createConversation({
    String title = '新会话',
    PermissionSelection permissions = const PermissionSelection(),
    ConversationMode conversationMode = ConversationMode.chat,
    String? assistantId,
    model.ModelSelection? modelSelectionOverride,
    bool isTemporary = false,
    SessionContextPolicy sessionContextPolicy = const SessionContextPolicy(),
  }) async {
    createCalls++;
    final conversation = Conversation(
      id: 'created-$createCalls',
      title: title,
      permissions: permissions,
      conversationMode: conversationMode,
      assistantId: assistantId,
      modelSelectionOverride: modelSelectionOverride,
      isTemporary: isTemporary,
      createdAt: DateTime(2026, 9, 9),
      updatedAt: DateTime(2026, 9, 9),
    );
    items.add(conversation);
    _notify();
    return conversation;
  }

  @override
  Future<ChatMessage> appendMessage(
    ChatMessage message, {
    bool updateTitle = false,
  }) async {
    messages.putIfAbsent(message.conversationId, () => []).add(message);
    final idx = items.indexWhere((c) => c.id == message.conversationId);
    if (idx >= 0) {
      items[idx] = items[idx].copyWith(currentMessageId: message.id);
    }
    _notify();
    return message;
  }

  @override
  Future<void> updateMessage({
    required String messageId,
    required List<MessagePart> parts,
    required MessageStatus status,
    int? thinkingDurationMs,
  }) async {
    for (final list in messages.values) {
      final idx = list.indexWhere((m) => m.id == messageId);
      if (idx >= 0) {
        list[idx] = list[idx].copyWith(
          parts: parts,
          status: status,
          thinkingDurationMs: thinkingDurationMs,
        );
      }
    }
    _notify();
  }

  @override
  Future<void> completeToolTurn({
    required String messageId,
    required String runId,
    required List<MessagePart> parts,
    required List<ToolCallRecord> calls,
    int? thinkingDurationMs,
  }) => updateMessage(
    messageId: messageId,
    parts: parts,
    status: MessageStatus.completed,
    thinkingDurationMs: thinkingDurationMs,
  );

  @override
  Future<void> discardEmptyStreamingMessage({
    required String messageId,
    required String conversationId,
    required String? previousMessageId,
    String? runId,
  }) async {
    messages[conversationId]?.removeWhere((m) => m.id == messageId);
    _notify();
  }

  @override
  Future<bool> setGeneratedTitleIfUnchanged(
    String id, {
    required String expectedTitle,
    required String title,
  }) async => true;

  @override
  Future<List<ConversationBranch>> listBranches(String conversationId) async =>
      const [];

  @override
  Future<BranchLineage> getBranchLineage(String conversationId) async =>
      BranchLineage.empty;

  @override
  Future<List<Attachment>> attachmentsFor(String conversationId) async =>
      const [];

  @override
  Future<Map<String, ToolCallRecord>> toolCallsByIds(
    Iterable<String> ids,
  ) async => const {};

  @override
  Future<List<ConversationSearchHit>> searchConversations(
    String query, {
    String? projectId,
    bool standaloneOnly = false,
    int limit = 40,
  }) async => const [];

  Future<void> close() => _changes.close();

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('测试不涉及 $invocation');
}

class _MemoryKeys extends SecureKeyStorage {
  _MemoryKeys() : super(FakeSecureStorage());
}

class _FakeAi implements AiProvider {
  final requests = <ChatRequest>[];

  @override
  ApiProtocol get protocol => ApiProtocol.openaiCompletions;

  @override
  Stream<ChatChunk> streamChat(ChatRequest request) async* {
    requests.add(request);
    yield const PartStart(partId: 't0', kind: PartKind.text);
    yield const TextDelta(partId: 't0', text: '收到长内容');
    yield const ResponseEnd();
  }

  @override
  Future<List<ProfileModel>> listModels() async => const [];
}

Future<void> _sendBackGesture(
  String method, [
  Map<String, Object?>? args,
]) async {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const codec = StandardMethodCodec();
  await messenger.handlePlatformMessage(
    'flutter/backgesture',
    codec.encodeMethodCall(MethodCall(method, args)),
    (_) {},
  );
}

class _ChatHarness {
  const _ChatHarness(this.conversations, this.ai);

  final _MemoryConversations conversations;
  final _FakeAi ai;
}

Future<_ChatHarness> _pumpChatPage(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  double textScale = 1.0,
  bool dark = false,
  bool reduceMotion = false,
  double viewInsetBottom = 0,
  _MemoryConversations? repository,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.view.viewInsets = FakeViewPadding(bottom: viewInsetBottom);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetViewInsets);

  SharedPreferences.setMockInitialValues(const {});
  final preferences = await SharedPreferences.getInstance();
  final conversations = repository ?? _MemoryConversations();
  final ai = _FakeAi();
  final tempDir = Directory.systemTemp.createTempSync('phase_expand_composer');
  addTearDown(() => tempDir.deleteSync(recursive: true));
  final db = openAppDatabase(
    path: p.join(tempDir.path, 'phase.sqlite'),
    hexKey: '0123456789abcdef' * 4,
    background: false,
  );
  final router = GoRouter(
    routes: [
      GoRoute(path: '/', builder: (context, state) => const ChatPage()),
      GoRoute(
        path: '/settings/providers',
        builder: (context, state) => const Scaffold(body: Text('服务商配置')),
      ),
    ],
  );

  await tester.pumpWidget(
    ProviderScope(
      retry: (retryCount, error) => null,
      overrides: [
        appDatabaseProvider.overrideWith((ref) => db),
        modelCatalogProvider.overrideWith((ref) async => ModelCatalog.empty),
        sharedPreferencesProvider.overrideWith((ref) => preferences),
        attachmentStorageProvider.overrideWith(
          (ref) => AttachmentStorage(Directory(p.join(tempDir.path, 'files'))),
        ),
        conversationRepositoryProvider.overrideWith((ref) => conversations),
        agentRunRepositoryProvider.overrideWith((ref) => _MemoryRuns()),
        modelRequestRepositoryProvider.overrideWith((ref) => _MemoryRequests()),
        agentContextRepositoryProvider.overrideWith(
          (ref) => _MemorySummaries(),
        ),
        contextPreviewProvider.overrideWith((ref, id) async => null),
        toolCallRepositoryProvider.overrideWith((ref) => _UnusedToolCalls()),
        assistantRepositoryProvider.overrideWith((ref) => MemoryAssistants()),
        providerProfilesProvider.overrideWith(
          (ref) => Stream.value([_profile]),
        ),
        secureKeyStorageProvider.overrideWith((ref) => _MemoryKeys()),
        aiProviderFactoryProvider.overrideWith(
          (ref) =>
              (_, _) => ai,
        ),
        commandChannelDriverProvider.overrideWith(
          (ref) => FakeCommandChannelDriver(),
        ),
        channelDriverProvider.overrideWith((ref) => FakeChannelDriver()),
        conversationTitleGeneratorProvider.overrideWith((ref) async => null),
      ],
      child: MaterialApp.router(
        theme: dark ? AppTheme.dark() : AppTheme.light(),
        routerConfig: router,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
            disableAnimations: reduceMotion,
          ),
          child: AppMotionTheme(child: child!),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();

  addTearDown(() async {
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    router.dispose();
    await conversations.close();
    await closeDatabaseInWidgetTest(tester, db);
  });

  return _ChatHarness(conversations, ai);
}

void main() {
  const inputKey = ValueKey('chat-message-input');
  const expandKey = ValueKey('chat-expand-composer');
  const collapseKey = ValueKey('chat-collapse-composer');
  const fullscreenInputKey = ValueKey('chat-fullscreen-message-input');
  const fiveLinesText = '第一行内容\n第二行内容\n第三行内容\n第四行内容\n第五行内容';
  const fourLinesText = '第一行内容\n第二行内容\n第三行内容\n第四行内容';

  group('编辑框最大展示行数展开按钮', () {
    testWidgets('不足 5 行隐藏，显式换行与软折行到达 5 行后在左上角外部浮现，删减回 4 行后起手即收退场', (
      tester,
    ) async {
      await _pumpChatPage(tester);

      expect(find.byKey(expandKey), findsNothing);

      await tester.enterText(find.byKey(inputKey), fourLinesText);
      await tester.pumpAndSettle();
      expect(find.byKey(expandKey), findsNothing);

      // 显式 5 行：左上角外部浮现展开按钮。
      await tester.enterText(find.byKey(inputKey), fiveLinesText);
      await tester.pumpAndSettle();
      expect(find.byKey(expandKey), findsOneWidget);

      final expandRect = tester.getRect(find.byKey(expandKey));
      final surfaceRect = tester.getRect(find.byType(ChatInputSurface));
      expect(expandRect.left, closeTo(16.0, 1.0));
      expect(expandRect.bottom, lessThan(surfaceRect.top));

      // 删减至 4 行：验证 docs/rules/motion.md 退场起手即收。
      await tester.enterText(find.byKey(inputKey), fourLinesText);
      await tester.pump();
      await tester.pump();
      final earlyStepMs = (AppMotion.menuClose.inMilliseconds * 0.25).round();
      await tester.pump(Duration(milliseconds: earlyStepMs));
      final retreatingRect = tester.getRect(find.byKey(expandKey));
      expect(retreatingRect.top, greaterThan(expandRect.top + 3.0));

      await tester.pumpAndSettle();
      expect(find.byKey(expandKey), findsNothing);

      // 单段落超长文本自动软折行达到 5 行时同样出现展开按钮。
      final longParagraph = '相月巧月丝线穿引测试长段落文本用于触发编辑框自动软折行达到最大展示行数' * 6;
      await tester.enterText(find.byKey(inputKey), longParagraph);
      await tester.pumpAndSettle();
      expect(find.byKey(expandKey), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('有消息列表上滑露出右侧「回到底部」按钮时，左侧展开按钮与右侧按钮像素级镜像对称', (tester) async {
      final repo = _MemoryConversations()..seedLongConversation('conv-1', 12);
      await _pumpChatPage(tester, repository: repo);

      // 打开历史会话，上滑消息列表等待回到底部按钮浮现。
      await tester.tap(find.byTooltip('打开侧栏'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('长历史会话'));
      await tester.pumpAndSettle();

      await tester.drag(find.byType(CustomScrollView), const Offset(0, 600));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(inputKey), fiveLinesText);
      await tester.pumpAndSettle();

      final expandFinder = find.byKey(expandKey);
      final returnFinder = find.byKey(const ValueKey('chat-scroll-to-bottom'));
      expect(expandFinder, findsOneWidget);
      expect(returnFinder, findsOneWidget);

      final expandRect = tester.getRect(expandFinder);
      final returnRect = tester.getRect(returnFinder);
      expect(expandRect.left, closeTo(16.0, 1.0));
      expect(390.0 - returnRect.right, closeTo(16.0, 1.0));
      expect(expandRect.center.dy, closeTo(returnRect.center.dy, 1.0));
      expect(expandRect.size, returnRect.size);
    });
  });

  group('编辑框 ↔ 全屏输入框流畅展开、退场与内容同步', () {
    testWidgets('浅色与深色主题下从编辑框原位平滑扩展至全屏、双向同步文本，收起 20% 时长内即收缩 ≥ 40%', (
      tester,
    ) async {
      for (final dark in const [false, true]) {
        await _pumpChatPage(tester, dark: dark);

        await tester.enterText(find.byKey(inputKey), fiveLinesText);
        await tester.pumpAndSettle();

        final originRect = tester.getRect(find.byType(ChatInputSurface));
        expect(find.byKey(expandKey), findsOneWidget);

        await tester.tap(find.byKey(expandKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 40));

        // 展开初段容器从底部编辑框向上平滑生长。
        final earlyOpenRect = tester.getRect(
          find.byKey(chatFullscreenComposerSurfaceKey),
        );
        expect(earlyOpenRect.height, greaterThan(originRect.height));
        expect(earlyOpenRect.height, lessThan(844.0));

        await tester.pumpAndSettle();

        final fullRect = tester.getRect(
          find.byKey(chatFullscreenComposerSurfaceKey),
        );
        expect(fullRect.top, closeTo(0.0, 1.0));
        expect(fullRect.width, closeTo(390.0, 1.0));
        expect(fullRect.height, closeTo(844.0, 1.0));

        // 文本同步，并在全屏中修改内容。
        final fullscreenField = tester.widget<TextField>(
          find.byKey(fullscreenInputKey),
        );
        expect(fullscreenField.controller?.text, fiveLinesText);
        const updatedText = '$fiveLinesText\n第六行在全屏补充';
        await tester.enterText(find.byKey(fullscreenInputKey), updatedText);
        await tester.pump();
        expect(
          find.byKey(const ValueKey('chat-fullscreen-char-count')),
          findsOneWidget,
        );

        // 点击收起按钮：验证 docs/rules/motion.md 起手即动（20% 时长收缩 ≥ 40%）。
        await tester.tap(find.byKey(collapseKey));
        await tester.pump();
        final exitStepMs = (AppMotion.pageClose.inMilliseconds * 0.2).round();
        await tester.pump(Duration(milliseconds: exitStepMs));

        final earlyCloseRect = tester.getRect(
          find.byKey(chatFullscreenComposerSurfaceKey),
        );
        final heightDelta = fullRect.height - originRect.height;
        final shrunkFraction =
            (fullRect.height - earlyCloseRect.height) / heightDelta;
        expect(shrunkFraction, greaterThanOrEqualTo(0.40));
        expect(earlyCloseRect.top, greaterThan(originRect.top * 0.40));

        await tester.pumpAndSettle();
        expect(find.byKey(fullscreenInputKey), findsNothing);
        expect(find.byKey(expandKey), findsOneWidget);
        final restoredField = tester.widget<TextField>(find.byKey(inputKey));
        expect(restoredField.controller?.text, updatedText);

        // 中途反向连续性校验：展开中途直接退栈，下一帧高度变化连续无跳变。
        await tester.tap(find.byKey(expandKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 110));
        final midOpenRect = tester.getRect(
          find.byKey(chatFullscreenComposerSurfaceKey),
        );
        Navigator.of(tester.element(find.byKey(fullscreenInputKey))).pop();
        await tester.pump();
        final nextFrameRect = tester.getRect(
          find.byKey(chatFullscreenComposerSurfaceKey),
        );
        expect(
          (nextFrameRect.height - midOpenRect.height).abs(),
          lessThan(40.0),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(fullscreenInputKey), findsNothing);
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('全屏输入框直接点击发送后提交消息并顺滑退场回到聊天页', (tester) async {
      final harness = await _pumpChatPage(tester);

      await tester.enterText(find.byKey(inputKey), fiveLinesText);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(expandKey));
      await tester.pumpAndSettle();
      expect(find.byKey(fullscreenInputKey), findsOneWidget);

      await tester.tap(
        find.descendant(
          of: find.byKey(chatFullscreenComposerSurfaceKey),
          matching: find.byType(ChatSendButton),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(fullscreenInputKey), findsNothing);
      expect(find.byKey(expandKey), findsNothing);
      expect(harness.ai.requests, hasLength(1));
      final inputField = tester.widget<TextField>(find.byKey(inputKey));
      expect(inputField.controller?.text, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('减少动态效果时展开按钮显隐与全屏开合均即时到位', (tester) async {
      await _pumpChatPage(tester, reduceMotion: true);

      await tester.enterText(find.byKey(inputKey), fiveLinesText);
      await tester.pump();
      await tester.pump();
      expect(find.byKey(expandKey), findsOneWidget);
      final immediateExpandRect = tester.getRect(find.byKey(expandKey));
      await tester.pumpAndSettle();
      expect(tester.getRect(find.byKey(expandKey)), immediateExpandRect);

      await tester.tap(find.byKey(expandKey));
      await tester.pump();
      expect(find.byKey(fullscreenInputKey), findsOneWidget);
      expect(
        tester.getRect(find.byKey(chatFullscreenComposerSurfaceKey)),
        const Rect.fromLTWH(0, 0, 390, 844),
      );

      await tester.tap(find.byKey(collapseKey));
      await tester.pump();
      expect(find.byKey(fullscreenInputKey), findsNothing);
    });
  });

  group('全屏输入框 Android 预测性返回手势与输入态返回', () {
    testWidgets('输入状态下按返回或侧滑仅关闭键盘并释放焦点，不收起全屏面板；退出输入态后再返回才退场', (tester) async {
      final textInputMethods = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.textInput, (call) async {
            textInputMethods.add(call.method);
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.textInput, null),
      );

      await _pumpChatPage(tester, viewInsetBottom: 280);

      await tester.enterText(find.byKey(inputKey), fiveLinesText);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(expandKey));
      await tester.pumpAndSettle();
      expect(find.byKey(fullscreenInputKey), findsOneWidget);

      final fullscreenField = tester.widget<TextField>(
        find.byKey(fullscreenInputKey),
      );
      expect(fullscreenField.focusNode?.hasFocus, isTrue);

      final fullRect = tester.getRect(
        find.byKey(chatFullscreenComposerSurfaceKey),
      );

      // 输入状态（焦点激活且软键盘展开）下发起侧滑返回：不启动缩略预览，松手后关闭键盘、停留在全屏面板。
      textInputMethods.clear();
      await _sendBackGesture('startBackGesture', {
        'touchOffset': <double>[8, 300],
        'progress': 0.1,
        'swipeEdge': 0,
      });
      await tester.pump();
      await _sendBackGesture('updateBackGestureProgress', {
        'touchOffset': <double>[180, 300],
        'progress': 0.6,
        'swipeEdge': 0,
      });
      await tester.pump();
      expect(
        tester.getRect(find.byKey(chatFullscreenComposerSurfaceKey)),
        fullRect,
      );

      await _sendBackGesture('commitBackGesture');
      await tester.pumpAndSettle();

      expect(find.byKey(fullscreenInputKey), findsOneWidget);
      expect(fullscreenField.focusNode?.hasFocus, isFalse);
      expect(textInputMethods, contains('TextInput.hide'));

      // 模拟系统软键盘随之收起：再次触发系统返回即可顺滑收起全屏面板。
      tester.view.viewInsets = FakeViewPadding.zero;
      await tester.pumpAndSettle();

      await _sendBackGesture('startBackGesture', {
        'touchOffset': <double>[8, 420],
        'progress': 0.2,
        'swipeEdge': 0,
      });
      await tester.pump();
      await _sendBackGesture('commitBackGesture');
      await tester.pumpAndSettle();

      expect(find.byKey(fullscreenInputKey), findsNothing);
      expect(find.byKey(expandKey), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('非输入态下支持拖动缩略预览、取消平滑复原，以及确认后自缩略位置首帧零跳变无缝退场回编辑框', (tester) async {
      await _pumpChatPage(tester);

      await tester.enterText(find.byKey(inputKey), fiveLinesText);
      await tester.pumpAndSettle();
      // 收起键盘（退出输入态）后再展开全屏。
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      final originRect = tester.getRect(find.byType(ChatInputSurface));

      await tester.tap(find.byKey(expandKey));
      await tester.pumpAndSettle();
      final fullRect = tester.getRect(
        find.byKey(chatFullscreenComposerSurfaceKey),
      );

      // 1. 左侧边缘发起预测性返回手势并拖动到 0.6 -> 缩略、向右偏移并轻微下沉。
      await _sendBackGesture('startBackGesture', {
        'touchOffset': <double>[8, 420],
        'progress': 0.1,
        'swipeEdge': 0,
      });
      await tester.pump();
      await _sendBackGesture('updateBackGestureProgress', {
        'touchOffset': <double>[180, 420],
        'progress': 0.6,
        'swipeEdge': 0,
      });
      await tester.pump();

      final draggingRect = tester.getRect(
        find.byKey(chatFullscreenComposerSurfaceKey),
      );
      expect(draggingRect.width, lessThan(fullRect.width * 0.95));
      expect(draggingRect.height, lessThan(fullRect.height * 0.95));
      expect(draggingRect.center.dx, greaterThan(fullRect.center.dx));
      expect(draggingRect.center.dy, greaterThan(fullRect.center.dy));

      // 2. 取消手势 -> 平滑复原至全屏，不退栈。
      await _sendBackGesture('cancelBackGesture');
      await tester.pumpAndSettle();
      expect(find.byKey(fullscreenInputKey), findsOneWidget);
      final restoredFullRect = tester.getRect(
        find.byKey(chatFullscreenComposerSurfaceKey),
      );
      expect(restoredFullRect.width, closeTo(fullRect.width, 0.5));
      expect(restoredFullRect.height, closeTo(fullRect.height, 0.5));

      // 3. 右侧边缘发起手势并提交 -> 首帧零跳变，20% 时长内起手收拢 ≥ 40%，最终回到编辑框。
      await _sendBackGesture('startBackGesture', {
        'touchOffset': <double>[382, 420],
        'progress': 0.2,
        'swipeEdge': 1,
      });
      await tester.pump();
      await _sendBackGesture('updateBackGestureProgress', {
        'touchOffset': <double>[160, 420],
        'progress': 0.75,
        'swipeEdge': 1,
      });
      await tester.pump();

      final dragEndRect = tester.getRect(
        find.byKey(chatFullscreenComposerSurfaceKey),
      );
      expect(dragEndRect.center.dx, lessThan(fullRect.center.dx));

      await _sendBackGesture('commitBackGesture');
      await tester.pump();
      final commitFirstFrameRect = tester.getRect(
        find.byKey(chatFullscreenComposerSurfaceKey),
      );
      expect(
        (commitFirstFrameRect.left - dragEndRect.left).abs(),
        lessThan(4.0),
      );
      expect((commitFirstFrameRect.top - dragEndRect.top).abs(), lessThan(4.0));
      expect(
        (commitFirstFrameRect.height - dragEndRect.height).abs(),
        lessThan(4.0),
      );

      final earlyCommitMs = (AppMotion.pageClose.inMilliseconds * 0.2).round();
      await tester.pump(Duration(milliseconds: earlyCommitMs));
      final earlyCommitRect = tester.getRect(
        find.byKey(chatFullscreenComposerSurfaceKey),
      );
      final totalShrink = dragEndRect.height - originRect.height;
      final shrunk =
          (dragEndRect.height - earlyCommitRect.height) / totalShrink;
      expect(shrunk, greaterThanOrEqualTo(0.40));

      await tester.pumpAndSettle();
      expect(find.byKey(fullscreenInputKey), findsNothing);
      expect(find.byKey(expandKey), findsOneWidget);
      final inputField = tester.widget<TextField>(find.byKey(inputKey));
      expect(inputField.controller?.text, fiveLinesText);
      expect(tester.takeException(), isNull);
    });
  });

  group('边界与极值排版校验', () {
    testWidgets('窄屏 320dp + 1.8x 大字号 + 万字长文 + 附件计数 + 编辑预览 + 软键盘避让下无溢出', (
      tester,
    ) async {
      await _pumpChatPage(
        tester,
        size: const Size(320, 680),
        textScale: 1.8,
        viewInsetBottom: 240,
      );

      final controller = TextEditingController(text: '相月长文测试' * 2000);
      final morphProgress = ValueNotifier<double>(1.0);
      final accepting = ValueNotifier<bool>(false);
      final editingTarget = ValueNotifier<ChatEditingTarget?>(
        ChatEditingTarget(
          message: ChatMessage(
            id: 'm1',
            conversationId: 'c1',
            role: ChatRole.user,
            parts: const [TextPart(text: '这是一条很长的历史编辑引用预览文案用于检验窄屏大字号下不会溢出')],
            status: MessageStatus.completed,
            createdAt: DateTime(2026),
          ),
          attachments: const [],
          revision: 1,
        ),
      );
      addTearDown(() {
        controller.dispose();
        morphProgress.dispose();
        accepting.dispose();
        editingTarget.dispose();
      });

      final navContext = tester.element(find.byType(ChatPage));
      unawaited(
        showChatFullscreenComposer(
          context: navContext,
          resolveAnchorRect: () => const Rect.fromLTWH(12, 260, 296, 170),
          fallbackAnchorRect: const Rect.fromLTWH(12, 260, 296, 170),
          builder: (routeContext, progress) => ChatFullscreenComposerSheet(
            controller: controller,
            morphProgress: progress,
            editingTargetListenable: editingTarget,
            attachmentCount: 12,
            acceptingListenable: accepting,
            initialFocus: false,
            onCollapse: () => Navigator.of(routeContext).pop(),
            onSubmitIdle: () {},
            onSubmitGenerating: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      final surfaceRect = tester.getRect(
        find.byKey(chatFullscreenComposerSurfaceKey),
      );
      // 软键盘占 240dp，全屏输入框可见区域高度精准为 680 - 240 = 440dp。
      expect(surfaceRect.height, closeTo(440.0, 1.0));
      expect(find.text('12000 字'), findsOneWidget);
      expect(find.text('12 个附件'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(collapseKey));
      await tester.pumpAndSettle();
      expect(find.byKey(fullscreenInputKey), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('ChatExpandComposerButton 控制器单独状态同步与清理', (tester) async {
      final controller = ChatComposerExpandController();
      var expandCalls = 0;
      void onExpand() => expandCalls++;

      controller.attach(onExpand);
      expect(controller.canExpand, isFalse);

      // 未达最大行数时调用 requestExpand 不触发。
      controller.requestExpand();
      expect(expandCalls, 0);

      controller.setMaxLinesReached(true);
      expect(controller.canExpand, isTrue);

      controller.requestExpand();
      expect(expandCalls, 1);

      controller.setExpanded(true);
      expect(controller.canExpand, isFalse);

      controller.setExpanded(false);
      expect(controller.canExpand, isTrue);

      controller.detach(onExpand);
      controller.dispose();
    });
  });
}
