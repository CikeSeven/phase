import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/memory_entry.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/personalization.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/reasoning_effort.dart';
import 'package:phase/data/repositories/agent_context_repository.dart';
import 'package:phase/data/repositories/agent_run_repository.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/memory_repository.dart';
import 'package:phase/data/repositories/model_request_repository.dart';
import 'package:phase/data/repositories/personalization_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/chat/chat_model_selection.dart';
import 'package:phase/features/chat/context/awareness/context_awareness_models.dart';
import 'package:phase/features/chat/context/awareness/context_orchestrator.dart';
import 'package:phase/features/chat/context/awareness/context_query_builder.dart';
import 'package:phase/features/chat/context/awareness/context_sources.dart';
import 'package:phase/features/chat/context/chat_context_coordinator.dart';
import 'package:phase/features/chat/context/context_budget_governance.dart';
import 'package:phase/features/chat/context/run_dynamic_context_session.dart';
import 'package:phase/features/memory/memory_tools.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/providers/ai_provider.dart';
import 'package:phase/providers/tool_result_images.dart';

import '../../../support/fake_secure_storage.dart';

class _NoopAiProvider implements AiProvider {
  const _NoopAiProvider();

  @override
  ApiProtocol get protocol => ApiProtocol.openaiCompletions;

  @override
  Future<List<ProfileModel>> listModels() async => const [];

  @override
  Stream<ChatChunk> streamChat(ChatRequest request) async* {
    yield const ResponseEnd(complete: true);
  }
}

bool _hasLoneUtf16Surrogate(String text) {
  final units = text.codeUnits;
  for (var i = 0; i < units.length; i++) {
    final unit = units[i];
    if (unit >= 0xD800 && unit <= 0xDBFF) {
      if (i + 1 >= units.length) return true;
      final next = units[i + 1];
      if (next < 0xDC00 || next > 0xDFFF) return true;
      i++;
    } else if (unit >= 0xDC00 && unit <= 0xDFFF) {
      return true;
    }
  }
  return false;
}

String _allMessageTexts(List<ResolvedMessage> messages) => messages
    .expand((m) => m.parts.whereType<ResolvedText>())
    .map((p) => p.text)
    .join('\n');

ContextAssemblyDiagnostics _diag(List<String> selectedIds) =>
    ContextAssemblyDiagnostics(
      assembledAt: DateTime(2026, 12, 18),
      snapshotVersion: 'snap-v1',
      authorizationFingerprint: 'auth-1',
      isTemporarySession: false,
      personalizationEnabled: true,
      isOrdinaryQa: false,
      explicitRecallCue: false,
      budget: ContextBudgetAllocation.empty,
      traces: [
        for (final id in selectedIds)
          ContextTraceItem(
            candidateId: id,
            sourceKind: ContextSourceKind.longTermMemory,
            bucket: ContextBudgetBucket.longTermMemory,
            title: id,
            version: '1',
            estimatedTokens: 30,
            relevance: 0.9,
            selected: true,
            reason: '命中',
          ),
      ],
      sourceErrors: const {},
      durationMs: 2,
    );

void main() {
  group('RunDynamicContextSession 冻结与增量失效机制', () {
    test('同轮多步工具循环内授权、摘要与预算稳定时复用冻结快照，且 Steer 不移动快照锚点', () {
      final session = RunDynamicContextSession();
      final frozenMsg = const ResolvedMessage(
        role: ChatRole.user,
        runtimeContextSections: {'personalization_snapshot'},
        isDynamicContext: true,
        snapshotVersion: 'snap-v1',
        parts: [
          ResolvedText(
            '<phase_reference_context>old</phase_reference_context>',
          ),
        ],
      );
      session.freeze(
        dynamicMessage: frozenMsg,
        diagnostics: _diag(['memory:m1']),
        assembledPrompt: null,
        stableSystemPrompt: 'stable',
        authorizationFingerprint: 'auth-1',
        isTemporarySession: false,
        activeSummaryId: 'sum-1',
        anchorUserMessageId: 'u0',
        snapshotTokens: 120,
      );

      expect(
        session.canReuse(
          authorizationFingerprint: 'auth-1',
          isTemporarySession: false,
          activeSummaryId: 'sum-1',
          availableRemainingTokens: 500,
        ),
        isTrue,
      );

      // 收到同轮 Steer 消息 u1 后，冻结快照仍锚定在 u0 之前，前缀保持不变
      final attached = attachDynamicContextSnapshot(
        const [
          ResolvedMessage(
            sourceMessageId: 'u0',
            role: ChatRole.user,
            parts: [ResolvedText('帮我审查 PR')],
          ),
          ResolvedMessage(
            sourceMessageId: 'a0',
            role: ChatRole.assistant,
            parts: [ResolvedText('先看改动')],
          ),
          ResolvedMessage(
            sourceMessageId: 'u1',
            role: ChatRole.user,
            parts: [ResolvedText('重点看上下文开销')],
          ),
        ],
        session.frozenDynamicMessage,
        anchorUserMessageId: session.anchorUserMessageId,
      );
      expect(attached, hasLength(4));
      expect(attached[0].isDynamicContext, isTrue);
      expect(attached[1].sourceMessageId, 'u0');
      expect(attached[3].sourceMessageId, 'u1');
    });

    test('同轮记忆更新命中冻结条目时追加尾部 memory_delta；删除/遗忘则优先清快照并要求重建', () {
      final session = RunDynamicContextSession();
      session.freeze(
        dynamicMessage: const ResolvedMessage(
          role: ChatRole.user,
          runtimeContextSections: {'personalization_snapshot'},
          isDynamicContext: true,
          parts: [ResolvedText('frozen')],
        ),
        diagnostics: _diag(['memory:m1']),
        assembledPrompt: null,
        stableSystemPrompt: 'stable',
        authorizationFingerprint: 'auth-1',
        isTemporarySession: false,
        activeSummaryId: null,
        anchorUserMessageId: 'u0',
        snapshotTokens: 80,
      );

      session.recordMemoryMutation(
        const MemoryMutationEvent(
          action: MemoryMutationAction.update,
          memoryId: 'm1',
          newRevision: 2,
        ),
      );
      final delta = session.buildMemoryDeltaMessage();
      expect(delta, isNotNull);
      expect(delta!.runtimeContextSections, {'memory_delta'});
      final text = (delta.parts.single as ResolvedText).text;
      expect(text, contains('记忆 #m1 已更新（v2）'));

      final attached = attachDynamicContextSnapshot(
        const [
          ResolvedMessage(
            sourceMessageId: 'u0',
            role: ChatRole.user,
            parts: [ResolvedText('更新我的偏好')],
          ),
        ],
        session.frozenDynamicMessage,
        anchorUserMessageId: session.anchorUserMessageId,
        trailingDeltaMessage: delta,
      );
      expect(attached.first.runtimeContextSections, {
        'personalization_snapshot',
      });
      expect(attached.last.runtimeContextSections, {'memory_delta'});

      // 删除/遗忘优先于同轮快照复用：清空旧快照与已排队增量，强制下一次请求重建。
      session.recordMemoryMutation(
        const MemoryMutationEvent(
          action: MemoryMutationAction.delete,
          memoryId: 'm2',
        ),
      );
      expect(session.frozenDynamicMessage, isNull);
      expect(session.requiresRebuild, isTrue);
      expect(session.buildMemoryDeltaMessage(), isNull);
      expect(
        session.canReuse(
          authorizationFingerprint: 'auth-1',
          isTemporarySession: false,
          activeSummaryId: null,
          availableRemainingTokens: 500,
        ),
        isFalse,
      );
    });

    test('授权变化、临时会话切换、摘要代次变更或剩余预算不足时必须失效重算', () {
      final session = RunDynamicContextSession();
      session.freeze(
        dynamicMessage: null,
        diagnostics: _diag(['memory:m1']),
        assembledPrompt: null,
        stableSystemPrompt: 'stable',
        authorizationFingerprint: 'auth-1',
        isTemporarySession: false,
        activeSummaryId: 'sum-1',
        anchorUserMessageId: 'u0',
        snapshotTokens: 200,
      );

      expect(
        session.canReuse(
          authorizationFingerprint: 'auth-2',
          isTemporarySession: false,
          activeSummaryId: 'sum-1',
          availableRemainingTokens: 1000,
        ),
        isFalse,
      );
      expect(
        session.canReuse(
          authorizationFingerprint: 'auth-1',
          isTemporarySession: true,
          activeSummaryId: 'sum-1',
          availableRemainingTokens: 1000,
        ),
        isFalse,
      );
      expect(
        session.canReuse(
          authorizationFingerprint: 'auth-1',
          isTemporarySession: false,
          activeSummaryId: 'sum-2',
          availableRemainingTokens: 1000,
        ),
        isFalse,
      );
      expect(
        session.canReuse(
          authorizationFingerprint: 'auth-1',
          isTemporarySession: false,
          activeSummaryId: 'sum-1',
          availableRemainingTokens: 150,
        ),
        isFalse,
      );
    });
  });

  group('同轮快照复用、Steer 换题重检与撤权/删除重建（端到端）', () {
    late Directory dir;
    late AppDatabase db;
    late WorkspaceRepository workspaces;
    late ConversationRepository conversations;
    late MemoryRepository memories;
    late PersonalizationRepository personalization;
    late AssistantRepository assistants;
    late AgentRunRepository runs;
    late AgentContextRepository summaries;
    late ModelRequestRepository requests;
    late SecureKeyStorage keys;
    late ChatContextCoordinator coordinator;
    late ChatModelSelection selection;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('phase_dyn_session');
      db = openAppDatabase(
        path: p.join(dir.path, 'phase.sqlite'),
        hexKey: 'fedcba9876543210' * 4,
        background: false,
      );
      workspaces = WorkspaceRepository(db, dir);
      conversations = ConversationRepository(db, workspaces: workspaces);
      memories = MemoryRepository(db);
      personalization = PersonalizationRepository(db);
      assistants = AssistantRepository(db);
      runs = AgentRunRepository(db);
      summaries = AgentContextRepository(db);
      requests = ModelRequestRepository(db);
      keys = SecureKeyStorage(FakeSecureStorage());

      final profile = ProviderProfile(
        id: 'p-dyn',
        name: 'Test',
        protocol: ApiProtocol.openaiCompletions,
        baseUrl: 'https://example.com/v1',
        defaultModel: 'm-dyn',
        models: const [ProfileModel(id: 'm-dyn', enabled: true)],
        createdAt: DateTime(2026, 12, 18),
      );
      selection = ChatModelSelection(
        profile: profile,
        model: 'm-dyn',
        supportsReasoning: false,
        supportsImages: false,
        supportsTools: true,
        effort: ReasoningEffort.off,
      );
      coordinator = ChatContextCoordinator(
        conversations: conversations,
        runs: runs,
        summaries: summaries,
        requests: requests,
        keys: keys,
        buildProvider: (_, _) => const _NoopAiProvider(),
        personalization: personalization,
        assistants: assistants,
        memories: memories,
      );
    });

    tearDown(() async {
      await db.close();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    Future<AgentRun> createRunFor({
      required String runId,
      required String conversationId,
      required String inputMessageId,
      required GlobalPersonalizationSettings global,
    }) async {
      final policy = resolveEffectiveContextPolicy(
        global: global,
        legacyAssistantMemoryScope: MemoryScope.assistantAndGlobal,
      );
      final stablePrompt = buildStablePersonalizationPrefix(
        assistant: null,
        globalSettings: global,
        policy: policy,
      );
      final run = AgentRun(
        id: runId,
        conversationId: conversationId,
        assistantId: null,
        inputMessageId: inputMessageId,
        createdAt: DateTime(2026, 12, 18, 10, 0),
        status: RunStatus.running,
        configuration: RunConfiguration(
          connection: const RunConnection(
            profileId: 'p-dyn',
            protocol: 'openaiCompletions',
            baseUrl: 'https://example.com/v1',
            requiresKey: false,
          ),
          modelSelection: const ModelSelection(
            profileId: 'p-dyn',
            modelId: 'm-dyn',
            maxOutputTokens: 512,
          ),
          systemPrompt: stablePrompt,
          memoryScope: MemoryScope.assistantAndGlobal,
          effectiveContextPolicy: policy,
          contextWindow: 16000,
          catalogMaxOutputTokens: 512,
        ),
      );
      await runs.create(run);
      return run;
    }

    test('普通工具循环内复用冻结快照（snapshotReused == true），版本与锚点保持不变', () async {
      const global = GlobalPersonalizationSettings();
      await personalization.save(global);
      await memories.add(
        content: 'SQLite 数据库加密迁移规范：升级必须保持幂等并补齐回归测试',
        category: MemoryCategory.project,
        sourceType: MemorySourceType.userExplicit,
      );

      final conv = await conversations.createConversation(title: '工具循环复用');
      final u1 = ChatMessage(
        id: 'loop-u1',
        conversationId: conv.id,
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '帮我检查 SQLite 数据库加密迁移方案')],
        createdAt: DateTime(2026, 12, 18, 10, 0),
      );
      await conversations.appendMessage(u1);
      final run = await createRunFor(
        runId: 'run-loop-reuse',
        conversationId: conv.id,
        inputMessageId: u1.id,
        global: global,
      );
      final session = RunDynamicContextSession();

      // Step 1：首次组装并冻结动态快照。
      final step1Messages = [
        ResolvedMessage(
          sourceMessageId: u1.id,
          role: ChatRole.user,
          parts: [ResolvedText(u1.text)],
        ),
      ];
      final built1 = await coordinator.buildForRun(
        run: run,
        selection: selection,
        registry: ToolRegistry(const []),
        tools: const [],
        provider: const _NoopAiProvider(),
        messages: step1Messages,
        attachments: const {},
        cancellation: RunCancellation(),
        dynamicSession: session,
      );
      final diag1 = built1.personalizationDiagnostics!;
      expect(diag1.snapshotReused, isFalse);
      expect(session.hasFrozenSnapshot, isTrue);
      expect(session.anchorUserMessageId, u1.id);
      expect(
        _allMessageTexts(built1.preparedRequest!.messages),
        contains('升级必须保持幂等并补齐回归测试'),
      );

      // Step 2：同轮工具调用回执到达，发起下一轮模型请求，必须复用冻结快照。
      final step2Messages = [
        ...step1Messages,
        const ResolvedMessage(
          sourceMessageId: 'loop-a1',
          role: ChatRole.assistant,
          parts: [
            ResolvedToolCall(
              callId: 'call_schema',
              toolName: 'read_file',
              arguments: {'path': 'app_database.dart'},
            ),
          ],
        ),
        const ResolvedMessage(
          role: ChatRole.tool,
          parts: [
            ResolvedToolResult(
              callId: 'call_schema',
              content: '{"schemaVersion":27}',
            ),
          ],
        ),
      ];
      final built2 = await coordinator.buildForRun(
        run: run,
        selection: selection,
        registry: ToolRegistry(const []),
        tools: const [],
        provider: const _NoopAiProvider(),
        messages: step2Messages,
        attachments: const {},
        cancellation: RunCancellation(),
        dynamicSession: session,
      );
      final diag2 = built2.personalizationDiagnostics!;
      expect(diag2.snapshotReused, isTrue);
      expect(diag2.snapshotVersion, diag1.snapshotVersion);
      expect(diag2.selectedTraces, isNotEmpty);
      expect(
        diag2.selectedTraces.every(
          (t) => t.status == ContextTraceStatus.snapshotReused,
        ),
        isTrue,
      );
      final finalMsgs = built2.preparedRequest!.messages;
      expect(finalMsgs[0].isDynamicContext, isTrue);
      expect(finalMsgs[0].snapshotVersion, diag1.snapshotVersion);
      expect(finalMsgs[1].sourceMessageId, u1.id);
    });

    test(
      'Steer 插话切题：hasTopicShift 准确判定并经 invalidateForTopicShift() 重检新话题背景',
      () async {
        const global = GlobalPersonalizationSettings();
        await personalization.save(global);
        await memories.add(
          content: 'SQLite 数据库加密迁移规范：每次变更必须幂等并带回归测试',
          category: MemoryCategory.project,
          sourceType: MemorySourceType.userExplicit,
        );
        await memories.add(
          content: '京都旅行偏好：喜欢住在鸭川沿岸的日式旅馆并避开早高峰',
          category: MemoryCategory.preference,
          sourceType: MemorySourceType.userExplicit,
        );

        final conv = await conversations.createConversation(title: 'Steer 换题');
        final u1 = ChatMessage(
          id: 'steer-u1',
          conversationId: conv.id,
          role: ChatRole.user,
          status: MessageStatus.completed,
          parts: const [TextPart(text: '帮我排查 SQLite 数据库加密迁移失败的原因')],
          createdAt: DateTime(2026, 12, 18, 10, 0),
        );
        await conversations.appendMessage(u1);

        // 1. 验证 buildContextQueryPlan 的 hasTopicShift 判定边界。
        final followUpPlan = buildContextQueryPlan(
          currentInput: '那迁移脚本呢？',
          recentMessages: [u1],
        );
        expect(followUpPlan.hasTopicShift, isFalse);

        final explicitShiftPlan = buildContextQueryPlan(
          currentInput: '换个话题，帮我安排下周去京都旅行的旅馆和行程',
          recentMessages: [u1],
        );
        expect(explicitShiftPlan.hasTopicShift, isTrue);

        final implicitShiftPlan = buildContextQueryPlan(
          currentInput: '帮我规划春季京都樱花徒步住宿预算路线',
          recentMessages: [u1],
        );
        expect(implicitShiftPlan.hasTopicShift, isTrue);

        final run = await createRunFor(
          runId: 'run-steer-shift',
          conversationId: conv.id,
          inputMessageId: u1.id,
          global: global,
        );
        final session = RunDynamicContextSession();

        // 2. Step 1 冻结旧话题（SQLite 迁移）快照。
        final built1 = await coordinator.buildForRun(
          run: run,
          selection: selection,
          registry: ToolRegistry(const []),
          tools: const [],
          provider: const _NoopAiProvider(),
          messages: [
            ResolvedMessage(
              sourceMessageId: u1.id,
              role: ChatRole.user,
              parts: [ResolvedText(u1.text)],
            ),
          ],
          attachments: const {},
          cancellation: RunCancellation(),
          dynamicSession: session,
        );
        expect(
          _allMessageTexts(built1.preparedRequest!.messages),
          contains('每次变更必须幂等并带回归测试'),
        );
        expect(session.anchorUserMessageId, u1.id);

        // 3. 收到切题 Steer 插话消息 u2，调用 invalidateForTopicShift() 清除旧快照并重新检索。
        final a1 = ChatMessage(
          id: 'steer-a1',
          conversationId: conv.id,
          parentId: u1.id,
          role: ChatRole.assistant,
          status: MessageStatus.completed,
          parts: const [TextPart(text: '我先检查一下迁移脚本。')],
          createdAt: DateTime(2026, 12, 18, 10, 1),
        );
        await conversations.appendMessage(a1);
        final u2 = ChatMessage(
          id: 'steer-u2',
          conversationId: conv.id,
          parentId: a1.id,
          role: ChatRole.user,
          status: MessageStatus.completed,
          parts: const [TextPart(text: '换个话题，帮我安排下周去京都旅行的旅馆和行程')],
          createdAt: DateTime(2026, 12, 18, 10, 2),
        );
        await conversations.appendMessage(u2);

        final thread = (await conversations.getThread(conv.id))!;
        expect(
          buildContextQueryPlan(
            currentInput: u2.text,
            recentMessages: thread.branch,
          ).hasTopicShift,
          isTrue,
        );

        session.invalidateForTopicShift();
        expect(session.frozenDynamicMessage, isNull);
        expect(session.anchorUserMessageId, isNull);
        expect(session.hasFrozenSnapshot, isFalse);
        expect(session.requiresRebuild, isTrue);
        expect(session.rebuildReason, 'topic_shift');

        final resolvedAfterSteer = await coordinator.resolve(
          messages: thread.branch,
          attachments: const {},
          selection: selection,
          registry: ToolRegistry(const []),
        );
        final built2 = await coordinator.buildForRun(
          run: run,
          selection: selection,
          registry: ToolRegistry(const []),
          tools: const [],
          provider: const _NoopAiProvider(),
          messages: resolvedAfterSteer,
          attachments: const {},
          cancellation: RunCancellation(),
          dynamicSession: session,
        );
        expect(built2.personalizationDiagnostics!.snapshotReused, isFalse);
        expect(session.anchorUserMessageId, u2.id);
        final snapMsg = built2.preparedRequest!.messages.singleWhere(
          (m) => m.isDynamicContext,
        );
        final snapText = (snapMsg.parts.single as ResolvedText).text;
        expect(snapText, contains('鸭川沿岸的日式旅馆'));
        expect(snapText, isNot(contains('每次变更必须幂等并带回归测试')));
      },
    );

    test('删除/遗忘记忆或权限收紧/撤权后，下一次发送不再携带原内容', () async {
      const initialGlobal = GlobalPersonalizationSettings(
        personalizationEnabled: true,
        memoryEnabled: true,
        preferences: UserPreferences(customInstructions: '绝密全局指令_REVOKE_GATE'),
      );
      await personalization.save(initialGlobal);
      final domainMem = await memories.add(
        content: '内部测试域名是 alpha-secret.internal',
        category: MemoryCategory.fact,
        sourceType: MemorySourceType.userExplicit,
      );
      await memories.add(
        content: '机密项目代号是 PROJECT_ORION',
        category: MemoryCategory.project,
        sourceType: MemorySourceType.userExplicit,
      );

      final conv = await conversations.createConversation(title: '删除与撤权重建');
      final u1 = ChatMessage(
        id: 'rev-u1',
        conversationId: conv.id,
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '核对内部测试域名与机密项目代号')],
        createdAt: DateTime(2026, 12, 18, 10, 0),
      );
      await conversations.appendMessage(u1);
      final run = await createRunFor(
        runId: 'run-revoke-rebuild',
        conversationId: conv.id,
        inputMessageId: u1.id,
        global: initialGlobal,
      );
      final session = RunDynamicContextSession();
      final baseMessages = [
        ResolvedMessage(
          sourceMessageId: u1.id,
          role: ChatRole.user,
          parts: [ResolvedText(u1.text)],
        ),
      ];

      // 1. 首次组装命中两条记忆与自定义指令。
      final built1 = await coordinator.buildForRun(
        run: run,
        selection: selection,
        registry: ToolRegistry(const []),
        tools: const [],
        provider: const _NoopAiProvider(),
        messages: baseMessages,
        attachments: const {},
        cancellation: RunCancellation(),
        dynamicSession: session,
      );
      expect(
        built1.preparedRequest!.systemPrompt,
        contains('绝密全局指令_REVOKE_GATE'),
      );
      final text1 = _allMessageTexts(built1.preparedRequest!.messages);
      expect(text1, contains('alpha-secret.internal'));
      expect(text1, contains('PROJECT_ORION'));

      // 2. 删除/遗忘第一条记忆并通知动态会话：下一次发送立即重建且绝不含被遗忘内容。
      await memories.delete(domainMem.id, suppress: true);
      session.recordMemoryMutation(
        MemoryMutationEvent(
          action: MemoryMutationAction.delete,
          memoryId: domainMem.id,
        ),
      );
      expect(session.requiresRebuild, isTrue);

      final builtAfterDelete = await coordinator.buildForRun(
        run: run,
        selection: selection,
        registry: ToolRegistry(const []),
        tools: const [],
        provider: const _NoopAiProvider(),
        messages: baseMessages,
        attachments: const {},
        cancellation: RunCancellation(),
        dynamicSession: session,
      );
      expect(
        builtAfterDelete.personalizationDiagnostics!.snapshotReused,
        isFalse,
      );
      final textAfterDelete = _allMessageTexts(
        builtAfterDelete.preparedRequest!.messages,
      );
      expect(textAfterDelete, isNot(contains('alpha-secret.internal')));
      expect(textAfterDelete, contains('PROJECT_ORION'));

      // 3. 外部收紧权限/撤权（关闭个性化与记忆）：下一次发送自动失效快照，剥离指令与全部记忆。
      await personalization.save(
        const GlobalPersonalizationSettings(
          personalizationEnabled: false,
          memoryEnabled: false,
          preferences: UserPreferences(
            customInstructions: '绝密全局指令_REVOKE_GATE',
          ),
        ),
      );
      final builtAfterRevoke = await coordinator.buildForRun(
        run: run,
        selection: selection,
        registry: ToolRegistry(const []),
        tools: const [],
        provider: const _NoopAiProvider(),
        messages: baseMessages,
        attachments: const {},
        cancellation: RunCancellation(),
        dynamicSession: session,
      );
      expect(
        builtAfterRevoke.personalizationDiagnostics!.snapshotReused,
        isFalse,
      );
      expect(
        builtAfterRevoke.preparedRequest!.systemPrompt,
        isNot(contains('绝密全局指令_REVOKE_GATE')),
      );
      expect(
        builtAfterRevoke.preparedRequest!.messages.any(
          (m) => m.isDynamicContext,
        ),
        isFalse,
      );
      expect(
        _allMessageTexts(builtAfterRevoke.preparedRequest!.messages),
        isNot(contains('PROJECT_ORION')),
      );
    });
  });

  group('动态快照裁剪安全与视觉工具投影透传', () {
    test('ContextBudgetGovernance 收缩含中文与 Emoji 代理对的超长快照不破坏代理对且保留闭合标签', () {
      // 构造超长多字节中文 + UTF-16 代理对 Emoji 的动态参考上下文（超过 480 runes 触发收缩）。
      final emojiBurst = '🚀🎯🧪🧠✨🌏' * 12;
      final hugeSnapshot =
          '<phase_reference_context section="personalization_snapshot" version="snap-emoji-1">\n'
          '[用户资料与记忆摘要]\n'
          '- [称呼·#m1] 称呼：小林 🌟\n'
          '- [沟通风格·#m2] 核心偏好：先给结论再展开边界与风险 $emojiBurst\n\n'
          '[长期记忆]\n'
          '- [全局·项目知识·#m3·v1] ${'多字节中文架构边界说明与 Emoji 标记🚀🧪🎯。' * 18}\n\n'
          '[近期其他会话]\n'
          '- 「旧会话讨论」：${'低优先级历史摘要片段🌏✨🔥。' * 20}\n'
          '</phase_reference_context>';
      expect(hugeSnapshot.runes.length, greaterThan(480));

      const deltaText =
          '<phase_runtime_context section="memory_delta">\n'
          '- 记忆 #m1 已更新（v2），请以最新工具结果为准。\n'
          '</phase_runtime_context>';

      final messages = [
        ResolvedMessage(
          role: ChatRole.user,
          runtimeContextSections: const {'personalization_snapshot'},
          isDynamicContext: true,
          snapshotVersion: 'snap-emoji-1',
          parts: [ResolvedText(hugeSnapshot)],
        ),
        const ResolvedMessage(
          sourceMessageId: 'u-latest',
          role: ChatRole.user,
          parts: [ResolvedText('请基于最新背景回答')],
        ),
        const ResolvedMessage(
          role: ChatRole.user,
          runtimeContextSections: {'memory_delta'},
          isDynamicContext: true,
          parts: [ResolvedText(deltaText)],
        ),
      ];

      final beforeTokens = ContextBudgetGovernance.estimateTextTokens(
        hugeSnapshot,
      );
      final trimmed = ContextBudgetGovernance.applyOverflowTrimming(
        messages: messages,
        fixedPrefixTokens: 0,
        // 预算略低于原超长快照但足以容纳收缩后的内容，确保精确触发 shrinkDynamicMemory。
        inputBudget: beforeTokens - 100,
        protectedMessageIds: const {'u-latest'},
      );

      expect(
        trimmed.appliedActions,
        contains(ContextTrimAction.shrinkDynamicMemory),
      );
      final shrunkMsg = trimmed.messages.firstWhere(
        (m) =>
            m.isDynamicContext &&
            m.runtimeContextSections.contains('personalization_snapshot'),
      );
      expect(shrunkMsg.isDynamicContext, isTrue);
      expect(shrunkMsg.snapshotVersion, 'snap-emoji-1');

      final shrunkText = (shrunkMsg.parts.single as ResolvedText).text;
      expect(shrunkText.runes.length, lessThan(hugeSnapshot.runes.length));
      expect(
        shrunkText,
        startsWith(
          '<phase_reference_context section="personalization_snapshot" version="snap-emoji-1">',
        ),
      );
      expect(shrunkText.trimRight(), endsWith('</phase_reference_context>'));
      expect(_hasLoneUtf16Surrogate(shrunkText), isFalse);
      expect(shrunkText, contains('[用户资料与记忆摘要]'));
      expect(shrunkText, contains('称呼：小林'));

      // memory_delta 保持完整不被收缩。
      final keptDelta = trimmed.messages.firstWhere(
        (m) => m.runtimeContextSections.contains('memory_delta'),
      );
      expect((keptDelta.parts.single as ResolvedText).text, deltaText);
    });

    test(
      'projectVisualToolImages 重建消息时完整透传 isDynamicContext 与 snapshotVersion',
      () {
        final img1 = Attachment(
          id: 'att-1',
          kind: AttachmentKind.image,
          name: 'screen_1.png',
          mimeType: 'image/png',
          size: 1024,
          localPath: '/tmp/screen_1.png',
          createdAt: DateTime(2026, 12, 18, 10, 0),
        );
        final img2 = Attachment(
          id: 'att-2',
          kind: AttachmentKind.image,
          name: 'screen_2.png',
          mimeType: 'image/png',
          size: 1024,
          localPath: '/tmp/screen_2.png',
          createdAt: DateTime(2026, 12, 18, 10, 1),
        );

        final messages = [
          const ResolvedMessage(
            role: ChatRole.user,
            runtimeContextSections: {'personalization_snapshot'},
            isDynamicContext: true,
            snapshotVersion: 'snap-vis-42',
            parts: [
              ResolvedText(
                '<phase_reference_context section="personalization_snapshot" version="snap-vis-42">\n'
                '[长期记忆]\n- 偏好简洁回答\n'
                '</phase_reference_context>',
              ),
            ],
          ),
          const ResolvedMessage(
            sourceMessageId: 'u-vis',
            role: ChatRole.user,
            parts: [ResolvedText('看下页面变化')],
          ),
          ResolvedMessage(
            role: ChatRole.tool,
            parts: [
              ResolvedToolResult(
                callId: 'c1',
                content: 'ok-1',
                images: [img1],
                visualImageTurnId: 'turn-1',
              ),
            ],
          ),
          ResolvedMessage(
            role: ChatRole.tool,
            parts: [
              ResolvedToolResult(
                callId: 'c2',
                content: 'ok-2',
                images: [img2],
                visualImageTurnId: 'turn-2',
              ),
            ],
          ),
          const ResolvedMessage(
            role: ChatRole.user,
            runtimeContextSections: {'memory_delta'},
            isDynamicContext: true,
            snapshotVersion: 'delta-v1',
            parts: [
              ResolvedText(
                '<phase_runtime_context section="memory_delta">updated</phase_runtime_context>',
              ),
            ],
          ),
        ];

        final projected = projectVisualToolImages(
          messages,
          policy: VisualImageRetentionPolicy.minimal,
        );
        expect(projected, hasLength(messages.length));

        // 旧轮视觉图被省略，最新轮保留。
        final firstToolResult = projected[2].parts.single as ResolvedToolResult;
        final secondToolResult =
            projected[3].parts.single as ResolvedToolResult;
        expect(firstToolResult.images, isEmpty);
        expect(firstToolResult.omittedImages, hasLength(1));
        expect(secondToolResult.images, hasLength(1));
        expect(secondToolResult.omittedImages, isEmpty);

        // 动态快照与增量消息的 isDynamicContext、snapshotVersion 及 runtimeContextSections 完整透传。
        final snap = projected[0];
        expect(snap.isDynamicContext, isTrue);
        expect(snap.snapshotVersion, 'snap-vis-42');
        expect(snap.runtimeContextSections, {'personalization_snapshot'});

        final delta = projected[4];
        expect(delta.isDynamicContext, isTrue);
        expect(delta.snapshotVersion, 'delta-v1');
        expect(delta.runtimeContextSections, {'memory_delta'});
      },
    );
  });
}
