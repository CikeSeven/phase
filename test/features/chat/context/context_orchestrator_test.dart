import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/assistant.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/context_policy.dart';
import 'package:phase/data/models/context_summary.dart';
import 'package:phase/data/models/conversation_mode.dart';
import 'package:phase/data/models/memory_entry.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/openai_compat.dart';
import 'package:phase/data/models/personalization.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/reasoning_effort.dart';
import 'package:phase/data/repositories/agent_context_repository.dart';
import 'package:phase/data/repositories/agent_run_repository.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/generated_ui_repository.dart';
import 'package:phase/data/repositories/memory_governance.dart';
import 'package:phase/data/repositories/memory_repository.dart';
import 'package:phase/data/repositories/model_request_repository.dart';
import 'package:phase/data/repositories/personalization_repository.dart';
import 'package:phase/data/repositories/project_repository.dart';
import 'package:phase/features/memory/memory_retrieval_service.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/chat/chat_model_selection.dart';
import 'package:phase/features/chat/context/awareness/context_awareness_models.dart';
import 'package:phase/features/chat/context/awareness/context_orchestrator.dart';
import 'package:phase/features/chat/context/awareness/context_query_builder.dart';
import 'package:phase/features/chat/context/awareness/context_sources.dart';
import 'package:phase/features/chat/context/awareness/ui_perception_port.dart';
import 'package:phase/features/chat/context/builtin_behavior_templates.dart';
import 'package:phase/features/chat/context/chat_context_coordinator.dart';
import 'package:phase/features/chat/context/context_builder.dart';
import 'package:phase/features/chat/context/prompt_assembly.dart';
import 'package:phase/features/generative_ui/models/ui_state_record.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/providers/ai_provider.dart';
import 'package:phase/providers/anthropic_messages/anthropic_decoder.dart';
import 'package:phase/providers/google_generative_ai/google_decoder.dart';
import 'package:phase/providers/openai_completions/openai_completions_provider.dart';
import 'package:phase/providers/openai_responses/responses_decoder.dart';

import '../../../support/fake_secure_storage.dart';

class _TestSummaryProvider implements AiProvider {
  _TestSummaryProvider(this.onSummary);

  final Future<String> Function(ChatRequest request) onSummary;

  @override
  ApiProtocol get protocol => ApiProtocol.openaiCompletions;

  @override
  Future<List<ProfileModel>> listModels() async => const [];

  @override
  Stream<ChatChunk> streamChat(ChatRequest request) async* {
    final text = await onSummary(request);
    yield const PartStart(partId: 't0', kind: PartKind.text);
    yield TextDelta(partId: 't0', text: text);
    yield PartEnd(
      partId: 't0',
      part: TextPart(text: text),
    );
    yield const ResponseEnd(complete: true);
  }
}

class _FakeUiPerception implements UiPerceptionContextProvider {
  const _FakeUiPerception(this.fields);
  final List<UiPerceptionSnapshotField> fields;

  @override
  Future<List<UiPerceptionSnapshotField>> snapshotFor({
    required String conversationId,
    required String query,
  }) async => fields;
}

class _SlowFailingSource implements ContextSource {
  const _SlowFailingSource({required this.delay});
  final Duration delay;

  @override
  ContextSourceKind get kind => ContextSourceKind.recentConversations;

  @override
  bool isEnabled(EffectiveContextPolicy policy) => true;

  @override
  Future<List<ContextCandidate>> gather(ContextGatherRequest request) async {
    await Future<void>.delayed(delay);
    return const [];
  }
}

class _StaticCandidatesSource implements ContextSource {
  const _StaticCandidatesSource(this.kind, this.candidates);

  @override
  final ContextSourceKind kind;
  final List<ContextCandidate> candidates;

  @override
  bool isEnabled(EffectiveContextPolicy policy) => true;

  @override
  Future<List<ContextCandidate>> gather(ContextGatherRequest request) async =>
      candidates;
}

void main() {
  late Directory dir;
  late AppDatabase db;
  late MemoryRepository memories;
  late WorkspaceRepository workspaces;
  late ConversationRepository conversations;
  late ProjectRepository projects;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('phase_ctx_orch');
    db = openAppDatabase(
      path: p.join(dir.path, 'phase.sqlite'),
      hexKey: '0123456789abcdef' * 4,
      background: false,
    );
    memories = MemoryRepository(db);
    workspaces = WorkspaceRepository(db, dir);
    conversations = ConversationRepository(db, workspaces: workspaces);
    projects = ProjectRepository(db, workspaces);
  });

  tearDown(() async {
    await db.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('主动上下文编排：多来源汇总、#43 UI 感知接入、普通问答防噪声、失效摘要剔除与跨桶借用', () async {
    final project = await projects.create('Phase 重构');
    await projects.updateDetails(
      project.id,
      description: '移动端多模型智能体客户端',
      instructions: '始终遵循巧月设计规范与 Riverpod 3 注解风格',
    );
    final m1 = await memories.add(
      content: '用户偏好简体中文回答，修改数据库后必须补齐迁移测试',
      category: MemoryCategory.preference,
      pinned: true,
    );
    await memories.rebuildDeterministicSummary(
      scopeType: MemoryScopeType.global,
    );

    final conv = await conversations.createProjectConversation(
      project.id,
      title: '当前项目会话',
    );

    const global = GlobalPersonalizationSettings(
      profile: UserProfile(
        nickname: '小七',
        occupation: '客户端架构师',
        timezone: 'Asia/Tokyo',
      ),
      preferences: UserPreferences(
        customInstructions: '回答先给结论再展开细节',
        verbosity: ResponseVerbosity.concise,
      ),
    );
    final assistant = Assistant(
      id: 'a-arch',
      name: '架构助手',
      identity: '你是严谨的移动端系统架构师',
      persona: '客观务实，关注边界与可测试性',
      systemPrompt: '保持接口向后兼容',
      memoryScope: MemoryScope.assistantAndGlobal,
      createdAt: DateTime(2026),
    );
    final policy = resolveEffectiveContextPolicy(
      global: global,
      assistantPolicy: const AssistantContextPolicy(
        memoryReadScope: MemoryAccessScope.assistantProjectAndGlobal,
      ),
      hasProject: true,
    );

    final orchestrator = ContextOrchestrator(
      sources: [
        UserProfileAndSummarySource(memories),
        LongTermMemorySource(memories),
        RecentConversationsSource(db),
        ProjectContextSource(projects: projects, conversations: conversations),
        const HostEnvironmentSource(),
        const GenerativeUiStateSource(
          _FakeUiPerception([
            UiPerceptionSnapshotField(
              id: 'filter-1',
              widgetType: 'kanban',
              label: '当前看板筛选',
              summaryText: '仅显示 P0 阻塞任务（共 3 项）',
              version: 'v1',
              relevance: 0.86,
            ),
          ]),
        ),
      ],
    );

    // 1. 正常项目问答：命中用户档案、摘要、置顶记忆、项目指令、时区日期与 #43 UI 状态。
    final snapshot = await orchestrator.assemble(
      conversationId: conv.id,
      policy: policy,
      globalSettings: global,
      assistant: assistant,
      projectId: project.id,
      projectName: project.name,
      currentInput: '今天数据库迁移测试和看板里的阻塞任务怎么排期？',
      effectiveInputWindow: 64000,
      availableRemainingTokens: 32000,
      now: DateTime(2026, 12, 18, 10, 30),
    );

    expect(snapshot.stableSystemPrompt, contains('严谨的移动端系统架构师'));
    expect(snapshot.stableSystemPrompt, contains('回答先给结论再展开细节'));
    expect(snapshot.dynamicMessage, isNotNull);
    expect(snapshot.dynamicMessage!.role, ChatRole.user);
    final snapText =
        (snapshot.dynamicMessage!.parts.single as ResolvedText).text;
    expect(snapText, contains('小七'));
    expect(snapText, contains('数据库后必须补齐迁移测试'));
    expect(snapText, contains('巧月设计规范'));
    expect(snapText, contains('仅显示 P0 阻塞任务'));
    expect(snapText, contains('2026-12-18'));
    // 诊断元数据脱敏，不含用户原文内容。
    final safeMeta = jsonEncode(snapshot.diagnostics.toSafeMetadataJson());
    expect(safeMeta, isNot(contains('小七')));
    expect(safeMeta, isNot(contains('仅显示 P0 阻塞任务')));

    // 2. 更新源记忆条目后，旧派生摘要同步失效，不再以有效摘要注入。
    await memories.update(m1.id, content: '用户改为偏好英文代码注释');
    expect(
      await memories.getValidSummary(scopeType: MemoryScopeType.global),
      isNull,
    );

    // 3. 普通无关通用问答（如「什么是快速排序」）：门控不硬塞无关记忆与历史。
    final qaSnap = await orchestrator.assemble(
      conversationId: conv.id,
      policy: policy,
      globalSettings: const GlobalPersonalizationSettings(),
      currentInput: '什么是快速排序',
      effectiveInputWindow: 64000,
      availableRemainingTokens: 32000,
      now: DateTime(2026, 12, 18, 10, 30),
    );
    expect(qaSnap.diagnostics.isOrdinaryQa, isTrue);
    expect(
      qaSnap.diagnostics.selectedTraces.where(
        (t) =>
            t.sourceKind == ContextSourceKind.longTermMemory ||
            t.sourceKind == ContextSourceKind.recentConversations,
      ),
      isEmpty,
    );
  });

  test('单来源超时或异常优雅降级，且动态预算支持跨桶借用而不超剩余空间', () async {
    final longMemory = await memories.add(
      content: '长期架构约束：${'严格分层与协议适配隔离。' * 120}',
      pinned: true,
    );
    final orchestrator = ContextOrchestrator(
      sourceTimeout: const Duration(milliseconds: 40),
      sources: [
        LongTermMemorySource(memories),
        const _SlowFailingSource(delay: Duration(milliseconds: 200)),
      ],
    );
    final policy = resolveEffectiveContextPolicy(
      global: const GlobalPersonalizationSettings(),
      legacyAssistantMemoryScope: MemoryScope.assistantAndGlobal,
    );

    final snap = await orchestrator.assemble(
      conversationId: 'c1',
      policy: policy,
      globalSettings: const GlobalPersonalizationSettings(),
      currentInput: '按照长期架构约束审查协议适配分层',
      effectiveInputWindow: 12000,
      availableRemainingTokens: 600,
    );

    expect(
      snap.diagnostics.sourceErrors[ContextSourceKind.recentConversations],
      contains('超时'),
    );
    expect(snap.diagnostics.budget.usedTokens, lessThanOrEqualTo(600));
    expect(snap.diagnostics.budget.totalBudgetTokens, 600);
    expect(
      snap.diagnostics.selectedTraces.any(
        (t) => t.candidateId == 'memory:${longMemory.id}',
      ),
      isTrue,
    );
    expect(snap.diagnostics.budget.borrowedTokens, greaterThan(0));
  });

  test('四协议真实请求构造兼容动态上下文快照与工具调用配对，且检索内容不提升为 system/developer 指令', () async {
    const dynamicMsg = ResolvedMessage(
      role: ChatRole.user,
      runtimeContextSections: {'personalization_snapshot'},
      isDynamicContext: true,
      snapshotVersion: 'snap-v1',
      parts: [
        ResolvedText(
          '<phase_reference_context section="personalization_snapshot" version="snap-v1">\n'
          '[长期记忆]\n- 偏好简洁回答\n'
          '</phase_reference_context>',
        ),
      ],
    );
    final baseMessages = [
      const ResolvedMessage(role: ChatRole.user, parts: [ResolvedText('先读记忆')]),
      const ResolvedMessage(
        role: ChatRole.assistant,
        parts: [
          ResolvedToolCall(
            callId: 'call_1',
            toolName: 'read_memory',
            arguments: {'query': '偏好'},
          ),
        ],
      ),
      const ResolvedMessage(
        role: ChatRole.tool,
        parts: [ResolvedToolResult(callId: 'call_1', content: '{"count":1}')],
      ),
      const ResolvedMessage(
        role: ChatRole.user,
        parts: [ResolvedText('现在按偏好总结')],
      ),
    ];
    final attached = attachDynamicContextSnapshot(baseMessages, dynamicMsg);
    // 动态快照插在最后一条用户消息之前，未打断先前的工具调用与回执配对。
    expect(attached[1].role, ChatRole.assistant);
    expect(attached[2].role, ChatRole.tool);
    expect(attached[3].isDynamicContext, isTrue);
    expect(attached[3].role, ChatRole.user);
    expect(attached[4].role, ChatRole.user);

    final req = ChatRequest(
      modelId: 'test-model',
      systemPrompt: '稳定助手身份与全局指令',
      messages: attached,
    );

    final completionsBody = await buildCompletionsPayload(
      req,
      compat: const OpenAiCompat(),
    );
    final compMessages = (completionsBody['messages'] as List)
        .cast<Map<String, dynamic>>();
    final compSnap = compMessages.firstWhere(
      (m) => jsonEncode(m).contains('personalization_snapshot'),
    );
    expect(compSnap['role'], 'user');
    expect(
      compMessages
          .where((m) => m['role'] == 'system' || m['role'] == 'developer')
          .every((m) => !jsonEncode(m).contains('personalization_snapshot')),
      isTrue,
    );

    final responsesBody = await buildResponsesPayload(req);
    final respInput = (responsesBody['input'] as List)
        .cast<Map<String, dynamic>>();
    final respSnap = respInput.firstWhere(
      (m) => jsonEncode(m).contains('personalization_snapshot'),
    );
    expect(respSnap['role'], 'user');
    expect(
      respInput
          .where((m) => m['role'] == 'system' || m['role'] == 'developer')
          .every((m) => !jsonEncode(m).contains('personalization_snapshot')),
      isTrue,
    );

    final anthropicBody = await buildAnthropicPayload(req);
    expect(jsonEncode(anthropicBody), contains('personalization_snapshot'));
    expect(
      jsonEncode(anthropicBody['system']),
      isNot(contains('personalization_snapshot')),
    );

    final googleBody = await buildGooglePayload(req);
    expect(jsonEncode(googleBody), contains('personalization_snapshot'));
    expect(
      jsonEncode(googleBody['systemInstruction']),
      isNot(contains('personalization_snapshot')),
    );
  });

  test('HostEnvironmentSource 在临时会话或关闭档案时隔离时区，且普通问答不因填写地区触发环境注入', () async {
    const source = HostEnvironmentSource();
    const globalWithProfile = GlobalPersonalizationSettings(
      profile: UserProfile(location: '东京', timezone: 'America/New_York'),
    );
    final tempPolicy = resolveEffectiveContextPolicy(
      global: globalWithProfile,
      isTemporarySession: true,
    );
    final normalPolicy = resolveEffectiveContextPolicy(
      global: globalWithProfile,
      isTemporarySession: false,
    );

    // 1. 临时会话即使触发时间线索，也绝不读取用户档案时区。
    final tempItems = await source.gather(
      ContextGatherRequest(
        conversationId: 'c-temp',
        queryText: '今天是星期几？',
        retrievalQuery: '今天 星期几',
        entities: const {},
        isOrdinaryQa: false,
        explicitRecallCue: false,
        policy: tempPolicy,
        globalSettings: globalWithProfile,
        now: DateTime(2026, 12, 18, 10, 30),
      ),
    );
    expect(tempItems, hasLength(1));
    expect(tempItems.single.content, isNot(contains('America/New_York')));
    expect(tempItems.single.content, contains('UTC'));

    // 2. 即使填写了地区和时区，无关普通问答不触发宿主环境注入。
    final ordinaryItems = await source.gather(
      ContextGatherRequest(
        conversationId: 'c-normal',
        queryText: '请解释什么是哈希冲突',
        retrievalQuery: '哈希冲突',
        entities: const {},
        isOrdinaryQa: true,
        explicitRecallCue: false,
        policy: normalPolicy,
        globalSettings: globalWithProfile,
        now: DateTime(2026, 12, 18, 10, 30),
      ),
    );
    expect(ordinaryItems, isEmpty);

    // 3. 正常会话触发时间线索时，设备当地时间标注实际设备时区，档案时区单独列出不混淆。
    final normalTimeItems = await source.gather(
      ContextGatherRequest(
        conversationId: 'c-normal',
        queryText: '现在几点？',
        retrievalQuery: '现在几点',
        entities: const {},
        isOrdinaryQa: false,
        explicitRecallCue: false,
        policy: normalPolicy,
        globalSettings: globalWithProfile,
        now: DateTime(2026, 12, 18, 10, 30),
      ),
    );
    expect(normalTimeItems, hasLength(1));
    expect(normalTimeItems.single.content, contains('当前设备日期：2026-12-18'));
    expect(normalTimeItems.single.content, contains('UTC'));
    expect(normalTimeItems.single.content, contains('用户常用时区：America/New_York'));
  });

  test('DatabaseUiPerceptionContextProvider 接通真实生成式界面状态且不与冻结事件重复注入', () async {
    const mortgageXml = '''
<phase-ui version="1" id="loan" form="card" title="房贷试算">
  <state name="principal" type="number" initial="100" min="10" max="500" perceive="贷款本金" unit="万"/>
  <state name="mode" type="string" initial="等额本息" options="等额本息,等额本金" perceive="方式"/>
  <computed name="monthly" label="月供" unit="元" perceive="月供" expr="pmt(0.036 / 12, 360, principal * 10000)"/>
  <Column gap="3">
    <Stat label="月供" value={formatNumber(monthly, 0)} unit="元"/>
    <Slider bind="principal" label="贷款本金" min={10} max={500} step={10} unit="万"/>
  </Column>
</phase-ui>''';

    final conv = await conversations.createConversation(title: '房贷试算会话');
    final u1 = ChatMessage(
      id: 'ui-u1',
      conversationId: conv.id,
      role: ChatRole.user,
      status: MessageStatus.completed,
      parts: const [TextPart(text: '帮我做个房贷试算')],
      createdAt: DateTime(2026, 12, 18, 10, 0),
    );
    await conversations.appendMessage(u1);
    final a1 = ChatMessage(
      id: 'ui-a1',
      conversationId: conv.id,
      parentId: u1.id,
      role: ChatRole.assistant,
      status: MessageStatus.completed,
      parts: const [
        GeneratedUiPart(
          uiId: 'loan',
          blockId: 'blk-loan-1',
          revision: 1,
          form: 'card',
          title: '房贷试算',
          rawSource: mortgageXml,
          status: GeneratedUiStatus.ready,
        ),
      ],
      createdAt: DateTime(2026, 12, 18, 10, 1),
    );
    await conversations.appendMessage(a1);
    final u2 = ChatMessage(
      id: 'ui-u2',
      conversationId: conv.id,
      parentId: a1.id,
      role: ChatRole.user,
      status: MessageStatus.completed,
      parts: const [TextPart(text: '按现在的房贷试算本金，月供高不高？')],
      createdAt: DateTime(2026, 12, 18, 10, 2),
    );
    await conversations.appendMessage(u2);

    final uiRepo = GeneratedUiRepository(db);
    await uiRepo.upsert(
      GeneratedUiStateRecord(
        id: GeneratedUiRepository.recordId(
          conversationId: conv.id,
          branchScopeKey: '',
          blockId: 'blk-loan-1',
        ),
        conversationId: conv.id,
        messageId: a1.id,
        branchScopeKey: '',
        uiId: 'loan',
        blockId: 'blk-loan-1',
        revision: 1,
        values: const {'principal': 240, 'mode': '等额本息'},
        updatedAt: DateTime(2026, 12, 18, 10, 1, 30),
      ),
    );

    final provider = DatabaseUiPerceptionContextProvider(
      loadConversations: () async => conversations,
      loadUiStates: () async => uiRepo,
    );

    final fields = await provider.snapshotFor(
      conversationId: conv.id,
      query: '按现在的房贷试算本金，月供高不高？',
    );
    expect(fields, hasLength(1));
    expect(fields.single.label, '房贷试算');
    expect(fields.single.summaryText, contains('240'));

    // 经 ContextOrchestrator 组装：开启时注入，关闭时不注入。
    final orchestrator = ContextOrchestrator(
      sources: [GenerativeUiStateSource(provider)],
    );
    final onSnap = await orchestrator.assemble(
      conversationId: conv.id,
      policy: resolveEffectiveContextPolicy(
        global: const GlobalPersonalizationSettings(uiPerceptionEnabled: true),
      ),
      globalSettings: const GlobalPersonalizationSettings(
        uiPerceptionEnabled: true,
      ),
      currentInput: '按现在的房贷试算本金，月供高不高？',
      effectiveInputWindow: 32000,
      availableRemainingTokens: 16000,
    );
    expect(
      (onSnap.dynamicMessage!.parts.first as ResolvedText).text,
      contains('房贷试算'),
    );

    final offSnap = await orchestrator.assemble(
      conversationId: conv.id,
      policy: resolveEffectiveContextPolicy(
        global: const GlobalPersonalizationSettings(uiPerceptionEnabled: false),
      ),
      globalSettings: const GlobalPersonalizationSettings(
        uiPerceptionEnabled: false,
      ),
      currentInput: '按现在的房贷试算本金，月供高不高？',
      effectiveInputWindow: 32000,
      availableRemainingTokens: 16000,
    );
    expect(offSnap.dynamicMessage, isNull);

    // 若最新用户消息已附带同一 uiId 的冻结快照，适配器避免重复注入。
    final u3 = ChatMessage(
      id: 'ui-u3',
      conversationId: conv.id,
      parentId: u2.id,
      role: ChatRole.user,
      status: MessageStatus.completed,
      parts: const [
        TextPart(text: '按房贷试算再评估一下'),
        UiEventPart(
          kind: UiEventKind.stateSnapshot,
          uiId: 'loan',
          title: '房贷试算 · 1 项',
          observationText: '<host_observation>loan</host_observation>',
        ),
      ],
      createdAt: DateTime(2026, 12, 18, 10, 3),
    );
    await conversations.appendMessage(u3);
    final deduped = await provider.snapshotFor(
      conversationId: conv.id,
      query: '按房贷试算再评估一下',
    );
    expect(deduped, isEmpty);
  });

  test(
    'ChatContextCoordinator 压缩期间授权收紧会重装请求，且按已压缩窗口真实 Token 计算个性化预算',
    () async {
      final personalization = PersonalizationRepository(db);
      final assistants = AssistantRepository(db);
      final runs = AgentRunRepository(db);
      final summaries = AgentContextRepository(db);
      final requests = ModelRequestRepository(db);

      await assistants.save(
        Assistant(
          id: 'a-coord',
          name: '架构助手',
          systemPrompt: '基础系统提示',
          memoryScope: MemoryScope.assistantAndGlobal,
          contextPolicy: const AssistantContextPolicy(
            memoryReadScope: MemoryAccessScope.assistantAndGlobal,
            memoryWriteScope: MemoryAccessScope.assistantAndGlobal,
            proactiveInjectionEnabled: true,
          ),
          createdAt: DateTime(2026, 12, 18),
        ),
      );
      await personalization.save(
        const GlobalPersonalizationSettings(
          personalizationEnabled: true,
          memoryEnabled: true,
          proactiveInjectionEnabled: true,
          preferences: UserPreferences(customInstructions: '绝密个人自定义指令_ALPHA'),
        ),
      );
      await memories.add(content: '长期架构记忆：核心总线使用事件驱动架构');

      final profile = ProviderProfile(
        id: 'p-test',
        name: 'Test',
        protocol: ApiProtocol.openaiCompletions,
        baseUrl: 'https://example.com/v1',
        defaultModel: 'm-test',
        models: const [ProfileModel(id: 'm-test', enabled: true)],
        createdAt: DateTime(2026, 12, 18),
      );
      final selection = ChatModelSelection(
        profile: profile,
        model: 'm-test',
        supportsReasoning: false,
        supportsImages: false,
        supportsTools: false,
        effort: ReasoningEffort.off,
      );
      final keys = SecureKeyStorage(FakeSecureStorage());

      // 1. 压缩等待期间用户关闭个性化：buildForRun 必须重新组装，剥离自定义指令、动态快照与已撤销记忆回执。
      final conv1 = await conversations.createConversation(
        title: '压缩期间收紧授权',
        assistantId: 'a-coord',
      );
      final m1 = ChatMessage(
        id: 'c1-u1',
        conversationId: conv1.id,
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '帮我规划事件驱动架构')],
        createdAt: DateTime(2026, 12, 18, 10, 0),
      );
      await conversations.appendMessage(m1);
      final m2 = ChatMessage(
        id: 'c1-a1',
        conversationId: conv1.id,
        parentId: m1.id,
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        parts: [TextPart(text: '这是一段需要压缩的旧助手回复。' * 120)],
        createdAt: DateTime(2026, 12, 18, 10, 1),
      );
      await conversations.appendMessage(m2);
      final m2b = ChatMessage(
        id: 'c1-a2',
        conversationId: conv1.id,
        parentId: m2.id,
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '这是最新一条被保护的助手回复。')],
        createdAt: DateTime(2026, 12, 18, 10, 1, 30),
      );
      await conversations.appendMessage(m2b);
      final m3 = ChatMessage(
        id: 'c1-u2',
        conversationId: conv1.id,
        parentId: m2b.id,
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '结合长期架构记忆继续设计事件驱动架构')],
        createdAt: DateTime(2026, 12, 18, 10, 2),
      );
      await conversations.appendMessage(m3);

      final initialPolicy = resolveEffectiveContextPolicy(
        global: await personalization.load(),
        assistantPolicy: (await assistants.getById('a-coord'))!.contextPolicy,
      );
      final initialSystem = buildStablePersonalizationPrefix(
        assistant: await assistants.getById('a-coord'),
        globalSettings: await personalization.load(),
        policy: initialPolicy,
      );
      expect(initialSystem, contains('绝密个人自定义指令_ALPHA'));

      final run1 = AgentRun(
        id: 'run-compact-revoke',
        conversationId: conv1.id,
        assistantId: 'a-coord',
        inputMessageId: m3.id,
        createdAt: DateTime(2026, 12, 18, 10, 2),
        status: RunStatus.running,
        configuration: RunConfiguration(
          connection: const RunConnection(
            profileId: 'p-test',
            protocol: 'openaiCompletions',
            baseUrl: 'https://example.com/v1',
            requiresKey: false,
          ),
          modelSelection: const ModelSelection(
            profileId: 'p-test',
            modelId: 'm-test',
            maxOutputTokens: 512,
          ),
          systemPrompt: initialSystem,
          memoryScope: MemoryScope.assistantAndGlobal,
          effectiveContextPolicy: initialPolicy,
          contextWindow: 12000,
          catalogMaxOutputTokens: 512,
        ),
      );
      await runs.create(run1);

      var summaryCalls = 0;
      final providerDuringCompaction = _TestSummaryProvider((_) async {
        summaryCalls++;
        // 模拟摘要请求发出后，用户在设置中关闭个性化并把当前会话切换为临时会话。
        await personalization.save(
          const GlobalPersonalizationSettings(
            personalizationEnabled: false,
            memoryEnabled: false,
            preferences: UserPreferences(customInstructions: '绝密个人自定义指令_ALPHA'),
          ),
        );
        await conversations.setTemporary(conv1.id, isTemporary: true);
        return '目标：架构设计\n已完成：初稿';
      });
      final coordinator = ChatContextCoordinator(
        conversations: conversations,
        runs: runs,
        summaries: summaries,
        requests: requests,
        keys: keys,
        buildProvider: (_, _) => providerDuringCompaction,
        personalization: personalization,
        assistants: assistants,
        memories: memories,
      );
      final resolved1 = await coordinator.resolve(
        messages: (await conversations.getThread(conv1.id))!.branch,
        attachments: const {},
        selection: selection,
        registry: ToolRegistry(const []),
      );
      final builtAfterRevoke = await coordinator.buildForRun(
        run: run1,
        selection: selection,
        registry: ToolRegistry(const []),
        tools: const [],
        provider: providerDuringCompaction,
        messages: resolved1,
        attachments: const {},
        cancellation: RunCancellation(),
        force: true,
      );
      expect(summaryCalls, 1);
      final finalReq = builtAfterRevoke.preparedRequest!;
      expect(finalReq.systemPrompt, isNot(contains('绝密个人自定义指令_ALPHA')));
      expect(finalReq.messages.any((m) => m.isDynamicContext), isFalse);
      expect(
        jsonEncode(
          finalReq.messages
              .expand((m) => m.parts.whereType<ResolvedText>())
              .map((p) => p.text)
              .toList(),
        ),
        isNot(contains('核心总线使用事件驱动架构')),
      );

      // 2. 长会话已激活滚动摘要时，个性化预算按压缩后实际窗口 Token（而非原始历史 UTF-8 字节）计算。
      await personalization.save(
        const GlobalPersonalizationSettings(
          personalizationEnabled: true,
          memoryEnabled: true,
          proactiveInjectionEnabled: true,
        ),
      );
      final conv2 = await conversations.createConversation(
        title: '已压缩长会话预算',
        assistantId: 'a-coord',
      );
      final oldU = ChatMessage(
        id: 'c2-u1',
        conversationId: conv2.id,
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '开始长任务')],
        createdAt: DateTime(2026, 12, 18, 11, 0),
      );
      await conversations.appendMessage(oldU);
      // 约 18,000 字节 UTF-8（旧算法按字节扣除会直接把 12,000 Token 窗口扣成负数），但已被滚动摘要替代。
      final hugeAssistant = ChatMessage(
        id: 'c2-a1',
        conversationId: conv2.id,
        parentId: oldU.id,
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        parts: [TextPart(text: '很长的历史中文实现细节说明。' * 500)],
        createdAt: DateTime(2026, 12, 18, 11, 1),
      );
      await conversations.appendMessage(hugeAssistant);
      final latestU = ChatMessage(
        id: 'c2-u2',
        conversationId: conv2.id,
        parentId: hugeAssistant.id,
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '请结合核心总线架构记忆给出下一步')],
        createdAt: DateTime(2026, 12, 18, 11, 2),
      );
      await conversations.appendMessage(latestU);

      final activeFp = const ContextBuilder().fingerprint([
        ResolvedMessage(
          role: ChatRole.assistant,
          sourceMessageId: hugeAssistant.id,
          parts: [ResolvedText(hugeAssistant.text)],
        ),
      ]);
      await summaries.save(
        ContextSummary(
          id: 'sum-c2',
          conversationId: conv2.id,
          runId: 'run-prev',
          branchEndId: latestU.id,
          coveredMessageIds: [hugeAssistant.id],
          fingerprint: activeFp,
          sourceModel: 'p-test/m-test',
          status: SummaryStatus.completed,
          adoption: SummaryAdoption.applied,
          text: '目标：架构迭代；已完成：初版模块。',
          createdAt: DateTime(2026, 12, 18, 11, 1, 30),
        ),
      );
      final policy2 = resolveEffectiveContextPolicy(
        global: await personalization.load(),
        assistantPolicy: (await assistants.getById('a-coord'))!.contextPolicy,
      );
      final run2 = AgentRun(
        id: 'run-post-summary-budget',
        conversationId: conv2.id,
        assistantId: 'a-coord',
        inputMessageId: latestU.id,
        createdAt: DateTime(2026, 12, 18, 11, 2),
        status: RunStatus.running,
        configuration: RunConfiguration(
          connection: const RunConnection(
            profileId: 'p-test',
            protocol: 'openaiCompletions',
            baseUrl: 'https://example.com/v1',
            requiresKey: false,
          ),
          modelSelection: const ModelSelection(
            profileId: 'p-test',
            modelId: 'm-test',
            maxOutputTokens: 1024,
          ),
          systemPrompt: '基础系统提示',
          memoryScope: MemoryScope.assistantAndGlobal,
          effectiveContextPolicy: policy2,
          contextWindow: 12000,
          catalogMaxOutputTokens: 1024,
          contextPolicy: const ContextPolicy(),
        ),
      );
      await runs.create(run2);
      final resolved2 = await coordinator.resolve(
        messages: (await conversations.getThread(conv2.id))!.branch,
        attachments: const {},
        selection: selection,
        registry: ToolRegistry(const []),
      );
      final builtPostSummary = await coordinator.buildForRun(
        run: run2,
        selection: selection,
        registry: ToolRegistry(const []),
        tools: const [],
        provider: providerDuringCompaction,
        messages: resolved2,
        attachments: const {},
        cancellation: RunCancellation(),
        measureOnly: true,
      );
      expect(builtPostSummary.summaryId, 'sum-c2');
      expect(
        builtPostSummary.personalizationDiagnostics?.budget.totalBudgetTokens,
        greaterThan(0),
      );
      expect(
        builtPostSummary.messages.any(
          (m) =>
              m.isDynamicContext &&
              m.parts.whereType<ResolvedText>().any(
                (p) => p.text.contains('核心总线使用事件驱动架构'),
              ),
        ),
        isTrue,
      );
    },
  );

  test('短自指问句与普通问答不再漏注入：称呼与核心事实在全新会话成功注入', () async {
    // 1. 保存「以后叫我小林」记忆与数据库选型普通记忆（均不依赖 pinned/locked）。
    await memories.add(
      content: '以后叫我小林',
      topic: '称呼',
      category: MemoryCategory.fact,
      sourceType: MemorySourceType.userExplicit,
    );
    await memories.add(
      content: '职业：移动端客户端工程师',
      category: MemoryCategory.fact,
      sourceType: MemorySourceType.userExplicit,
    );
    await memories.add(
      content: '本地持久化数据库首选 SQLite + Drift 并开启加密',
      category: MemoryCategory.preference,
      sourceType: MemorySourceType.userExplicit,
    );

    final freshConv = await conversations.createConversation(title: '全新会话');
    const global = GlobalPersonalizationSettings();
    final policy = resolveEffectiveContextPolicy(
      global: global,
      assistantPolicy: const AssistantContextPolicy(),
    );
    final orchestrator = ContextOrchestrator(
      sources: [
        UserProfileAndSummarySource(memories),
        LongTermMemorySource(memories),
      ],
    );

    // 2. 全新会话短自指问句（<= 14 字）：「我叫什么名字？」
    const selfQuery = '我叫什么名字？';
    expect(selfQuery.runes.length, lessThanOrEqualTo(14));
    final selfPlan = buildContextQueryPlan(currentInput: selfQuery);
    expect(selfPlan.isSelfInfoQuery, isTrue);
    expect(selfPlan.isOrdinaryQa, isFalse);
    expect(selfPlan.isPureChitChat, isFalse);

    final selfSnap = await orchestrator.assemble(
      conversationId: freshConv.id,
      policy: policy,
      globalSettings: global,
      currentInput: selfQuery,
      effectiveInputWindow: 32000,
      availableRemainingTokens: 16000,
      now: DateTime(2026, 12, 18, 12, 0),
    );
    expect(selfSnap.diagnostics.isSelfInfoQuery, isTrue);
    expect(selfSnap.dynamicMessage, isNotNull);
    final selfSnapText =
        (selfSnap.dynamicMessage!.parts.single as ResolvedText).text;
    expect(selfSnapText, contains('小林'));
    expect(selfSnapText, contains('移动端客户端工程师'));
    expect(
      selfSnap.diagnostics.selectedTraces.any(
        (t) => t.candidateId == 'profile:user',
      ),
      isTrue,
    );

    // 3. 非通用概念的短问句（<= 14 字，如「数据库怎么选？」）不再按字数粗暴跳过检索。
    const shortTopicQuery = '数据库怎么选？';
    expect(shortTopicQuery.runes.length, lessThanOrEqualTo(14));
    final shortSnap = await orchestrator.assemble(
      conversationId: freshConv.id,
      policy: policy,
      globalSettings: global,
      currentInput: shortTopicQuery,
      effectiveInputWindow: 32000,
      availableRemainingTokens: 16000,
      now: DateTime(2026, 12, 18, 12, 1),
    );
    expect(shortSnap.diagnostics.isOrdinaryQa, isFalse);
    expect(shortSnap.dynamicMessage, isNotNull);
    final shortSnapText =
        (shortSnap.dynamicMessage!.parts.single as ResolvedText).text;
    expect(shortSnapText, contains('SQLite + Drift'));
    expect(shortSnapText, contains('小林'));

    // 4. 普通通用知识问答（「什么是快速排序？」）仍保留核心信息，不漏注入称呼。
    final qaSnap = await orchestrator.assemble(
      conversationId: freshConv.id,
      policy: policy,
      globalSettings: global,
      currentInput: '什么是快速排序？',
      effectiveInputWindow: 32000,
      availableRemainingTokens: 16000,
      now: DateTime(2026, 12, 18, 12, 2),
    );
    expect(qaSnap.diagnostics.isOrdinaryQa, isTrue);
    expect(qaSnap.dynamicMessage, isNotNull);
    final qaSnapText =
        (qaSnap.dynamicMessage!.parts.single as ResolvedText).text;
    expect(qaSnapText, contains('小林'));
    expect(
      qaSnap.diagnostics.selectedTraces.any(
        (t) => t.candidateId == 'profile:user',
      ),
      isTrue,
    );
  });

  test('稳定偏好保留与层间去重：新增多条无关记忆不挤出核心偏好，摘要层跳过核心同源条目', () async {
    final nickname = await memories.add(
      content: '称呼：小林',
      topic: '称呼',
      category: MemoryCategory.fact,
      sourceType: MemorySourceType.userExplicit,
    );
    final lockedPref = await memories.add(
      content: '沟通原则：方案评审先给结论再列边界与风险',
      topic: '沟通风格',
      category: MemoryCategory.preference,
      locked: true,
      sourceType: MemorySourceType.userExplicit,
    );
    await memories.add(
      content: '团队协作：每周四下午固定同步版本发布节奏',
      topic: '协作节奏',
      category: MemoryCategory.project,
      sourceType: MemorySourceType.modelExplicitTool,
      confirmedAt: DateTime(2026, 12, 16),
    );
    // 追加 12 条无关低优先级记忆，模拟长期积累后记忆条数远超摘要容量上限。
    for (var i = 0; i < 12; i++) {
      await memories.add(
        content: '临时随手记录 #$i：某次无关日常备忘事项',
        category: MemoryCategory.other,
        sourceType: MemorySourceType.modelInferred,
      );
    }

    await memories.rebuildDeterministicSummary(
      scopeType: MemoryScopeType.global,
    );

    const global = GlobalPersonalizationSettings();
    final policy = resolveEffectiveContextPolicy(
      global: global,
      assistantPolicy: const AssistantContextPolicy(),
    );
    final source = UserProfileAndSummarySource(memories);
    final detailed = await source.gatherDetailed(
      ContextGatherRequest(
        conversationId: 'c-dedup',
        policy: policy,
        globalSettings: global,
        queryText: '帮我安排下周评审议程',
        retrievalQuery: '安排下周评审议程',
        entities: const {},
        isOrdinaryQa: false,
        explicitRecallCue: false,
        now: DateTime(2026, 12, 18, 12, 0),
      ),
    );

    final coreCandidate = detailed.candidates.firstWhere(
      (c) => c.id == 'profile:user',
    );
    expect(coreCandidate.content, contains('小林'));
    expect(coreCandidate.content, contains('方案评审先给结论再列边界与风险'));

    final summaryCandidate = detailed.candidates.firstWhere(
      (c) => c.id == 'summary:global:global',
    );
    // 摘要层自动跳过已在核心信息层出现的同源条目，同时保留尚未在核心层出现的普通条目。
    expect(summaryCandidate.content, contains('每周四下午固定同步版本发布节奏'));
    expect(summaryCandidate.content, isNot(contains('小林')));
    expect(summaryCandidate.content, isNot(contains('方案评审先给结论再列边界与风险')));

    // 若摘要全部要点均已包含在核心信息层，则整段摘要被跳过并在诊断中记为 deduplicated。
    await memories.saveSummary(
      scopeType: MemoryScopeType.global,
      content: '- [称呼] 称呼：小林\n- [沟通风格] 沟通原则：方案评审先给结论再列边界与风险',
      sourceEntries: [nickname, lockedPref],
      structuredItems: [
        MemorySummaryItem(
          id: nickname.id,
          topic: '称呼',
          text: nickname.content,
          sourceEntryIds: [nickname.id],
          sourceRevisions: {nickname.id: nickname.revision},
        ),
        MemorySummaryItem(
          id: lockedPref.id,
          topic: '沟通风格',
          text: lockedPref.content,
          sourceEntryIds: [lockedPref.id],
          sourceRevisions: {lockedPref.id: lockedPref.revision},
        ),
      ],
    );
    final orchestrator = ContextOrchestrator(sources: [source]);
    final snap = await orchestrator.assemble(
      conversationId: 'c-dedup-all',
      policy: policy,
      globalSettings: global,
      currentInput: '帮我准备评审',
      effectiveInputWindow: 32000,
      availableRemainingTokens: 16000,
      now: DateTime(2026, 12, 18, 12, 5),
    );
    expect(
      snap.diagnostics.selectedTraces.any(
        (t) => t.candidateId == 'summary:global:global',
      ),
      isFalse,
    );
    final dedupTrace = snap.diagnostics.traces.firstWhere(
      (t) =>
          t.candidateId == 'summary:global:global' &&
          t.status == ContextTraceStatus.deduplicated,
    );
    expect(dedupTrace.winnerId, 'profile:user');
  });

  test('统一消歧覆盖来源层与编排层：不同适用条件共存，同条件单值冲突按权威链裁决并记 winnerId', () async {
    // 1. 不同适用条件的详略偏好：来源层与编排层两道消歧后均完整保留。
    final conciseDefault = await memories.add(
      content: '通常喜欢简短回答',
      category: MemoryCategory.preference,
      sourceType: MemorySourceType.userExplicit,
      pinned: true,
    );
    final detailedReview = await memories.add(
      content: '架构评审时要详细展开',
      category: MemoryCategory.preference,
      sourceType: MemorySourceType.userExplicit,
      pinned: true,
    );

    const global = GlobalPersonalizationSettings();
    final policy = resolveEffectiveContextPolicy(
      global: global,
      assistantPolicy: const AssistantContextPolicy(),
    );
    final longTermSource = LongTermMemorySource(memories);
    final sourceRes = await longTermSource.gatherDetailed(
      ContextGatherRequest(
        conversationId: 'c-cond',
        policy: policy,
        globalSettings: global,
        queryText: '架构评审时我通常喜欢简短回答还是详细展开？',
        retrievalQuery: '架构评审 通常 简短回答 详细展开',
        entities: const {},
        isOrdinaryQa: false,
        explicitRecallCue: true,
        now: DateTime(2026, 12, 18, 12, 0),
      ),
    );
    final sourceIds = {for (final c in sourceRes.candidates) c.id};
    expect(sourceIds, contains('memory:${conciseDefault.id}'));
    expect(sourceIds, contains('memory:${detailedReview.id}'));
    expect(
      sourceRes.earlyTraces.where(
        (t) =>
            t.candidateId == 'memory:${conciseDefault.id}' ||
            t.candidateId == 'memory:${detailedReview.id}',
      ),
      isEmpty,
    );

    final condOrchestrator = ContextOrchestrator(sources: [longTermSource]);
    final condSnap = await condOrchestrator.assemble(
      conversationId: 'c-cond',
      policy: policy,
      globalSettings: global,
      currentInput: '架构评审时我通常喜欢简短回答还是详细展开？',
      effectiveInputWindow: 32000,
      availableRemainingTokens: 16000,
      now: DateTime(2026, 12, 18, 12, 0),
    );
    final condSelected = {
      for (final t in condSnap.diagnostics.selectedTraces) t.candidateId,
    };
    expect(condSelected, contains('memory:${conciseDefault.id}'));
    expect(condSelected, contains('memory:${detailedReview.id}'));
    final condText =
        (condSnap.dynamicMessage!.parts.single as ResolvedText).text;
    expect(condText, contains('通常喜欢简短回答'));
    expect(condText, contains('架构评审时要详细展开'));

    // 2. 同作用域同条件单值冲突严格按 locked > userExplicit > 较新 confirmedAt > modelInferred 裁决（pinned 不能压过 locked）。
    await memories.delete(conciseDefault.id);
    await memories.delete(detailedReview.id);

    // 2a. locked 压过 pinned + userExplicit
    final lockedName = await memories.add(
      content: '称呼：林深',
      topic: '称呼',
      locked: true,
      pinned: false,
      sourceType: MemorySourceType.modelInferred,
    );
    final pinnedExplicitName = await memories.add(
      content: '称呼：阿明',
      topic: '称呼',
      locked: false,
      pinned: true,
      sourceType: MemorySourceType.userExplicit,
    );

    // 2b. userExplicit 压过较新 confirmedAt 的 modelExplicitTool
    final explicitOccupation = await memories.add(
      content: '职业：系统架构师',
      topic: '职业',
      sourceType: MemorySourceType.userExplicit,
      confirmedAt: DateTime(2026, 12, 1),
    );
    final confirmedToolOccupation = await memories.add(
      content: '职业：前端工程师',
      topic: '职业',
      sourceType: MemorySourceType.modelExplicitTool,
      confirmedAt: DateTime(2026, 12, 18),
    );

    // 2c. 较新 confirmedAt 压过较旧 confirmedAt
    final olderConfirmedLoc = await memories.add(
      content: '所在地：北京',
      topic: '所在地',
      sourceType: MemorySourceType.modelExplicitTool,
      confirmedAt: DateTime(2026, 12, 1),
    );
    final newerConfirmedLoc = await memories.add(
      content: '所在地：上海',
      topic: '所在地',
      sourceType: MemorySourceType.modelExplicitTool,
      confirmedAt: DateTime(2026, 12, 15),
    );

    // 2d. 较新 confirmedAt 压过 pinned + modelInferred
    final confirmedVerbosity = await memories.add(
      content: '回答请尽量简短直接',
      topic: '回复详略',
      category: MemoryCategory.preference,
      sourceType: MemorySourceType.modelExplicitTool,
      confirmedAt: DateTime(2026, 12, 10),
    );
    final inferredPinnedVerbosity = await memories.add(
      content: '回答必须非常详细展开说明',
      topic: '回复详略',
      category: MemoryCategory.preference,
      sourceType: MemorySourceType.modelInferred,
      pinned: true,
    );

    final conflictSnap = await condOrchestrator.assemble(
      conversationId: 'c-conflict',
      policy: policy,
      globalSettings: global,
      currentInput: '我叫什么名字？顺便核对我的职业、所在地以及回答简短还是详细偏好',
      effectiveInputWindow: 32000,
      availableRemainingTokens: 16000,
      now: DateTime(2026, 12, 18, 12, 10),
    );
    final selectedIds = {
      for (final t in conflictSnap.diagnostics.selectedTraces) t.candidateId,
    };
    expect(selectedIds, contains('memory:${lockedName.id}'));
    expect(selectedIds, isNot(contains('memory:${pinnedExplicitName.id}')));
    expect(selectedIds, contains('memory:${explicitOccupation.id}'));
    expect(
      selectedIds,
      isNot(contains('memory:${confirmedToolOccupation.id}')),
    );
    expect(selectedIds, contains('memory:${newerConfirmedLoc.id}'));
    expect(selectedIds, isNot(contains('memory:${olderConfirmedLoc.id}')));
    expect(selectedIds, contains('memory:${confirmedVerbosity.id}'));
    expect(
      selectedIds,
      isNot(contains('memory:${inferredPinnedVerbosity.id}')),
    );

    void expectConflictWinner(
      ContextAssemblyDiagnostics diag, {
      required String loserId,
      required String winnerId,
    }) {
      final trace = diag.traces.firstWhere(
        (t) =>
            t.candidateId == loserId && t.status == ContextTraceStatus.conflict,
      );
      expect(trace.selected, isFalse);
      expect(trace.winnerId, winnerId);
    }

    expectConflictWinner(
      conflictSnap.diagnostics,
      loserId: 'memory:${pinnedExplicitName.id}',
      winnerId: 'memory:${lockedName.id}',
    );
    expectConflictWinner(
      conflictSnap.diagnostics,
      loserId: 'memory:${confirmedToolOccupation.id}',
      winnerId: 'memory:${explicitOccupation.id}',
    );
    expectConflictWinner(
      conflictSnap.diagnostics,
      loserId: 'memory:${olderConfirmedLoc.id}',
      winnerId: 'memory:${newerConfirmedLoc.id}',
    );
    expectConflictWinner(
      conflictSnap.diagnostics,
      loserId: 'memory:${inferredPinnedVerbosity.id}',
      winnerId: 'memory:${confirmedVerbosity.id}',
    );

    // 3. 编排层独立消歧验证：直接向 ContextOrchestrator 注入未经来源层消歧的多条件共存与冲突候选。
    final directOrchestrator = ContextOrchestrator(
      sources: [
        _StaticCandidatesSource(ContextSourceKind.longTermMemory, [
          const ContextCandidate(
            id: 'memory:orch-concise',
            sourceKind: ContextSourceKind.longTermMemory,
            bucket: ContextBudgetBucket.longTermMemory,
            title: '全局记忆（偏好）',
            content: '- [全局·偏好习惯·#orch-concise·v1] 通常喜欢简短回答',
            relevance: 0.90,
            version: 'v1',
            selectionReason: '直接候选',
            estimatedTokens: 20,
            memoryEntryId: 'orch-concise',
            memoryScopeType: MemoryScopeType.global,
            memorySourcePriority: 500,
            isUserConfirmed: true,
          ),
          const ContextCandidate(
            id: 'memory:orch-review',
            sourceKind: ContextSourceKind.longTermMemory,
            bucket: ContextBudgetBucket.longTermMemory,
            title: '全局记忆（偏好）',
            content: '- [全局·偏好习惯·#orch-review·v1] 架构评审时要详细展开',
            relevance: 0.88,
            version: 'v1',
            selectionReason: '直接候选',
            estimatedTokens: 20,
            memoryEntryId: 'orch-review',
            memoryScopeType: MemoryScopeType.global,
            memorySourcePriority: 500,
            isUserConfirmed: true,
          ),
          const ContextCandidate(
            id: 'memory:orch-pinned-loser',
            sourceKind: ContextSourceKind.longTermMemory,
            bucket: ContextBudgetBucket.longTermMemory,
            title: '全局记忆（长期事实）',
            content: '- [全局·长期事实·置顶·#orch-pinned-loser·v2] 称呼：旧名',
            relevance: 0.99,
            priority: 95,
            version: 'v2',
            selectionReason: '置顶候选',
            estimatedTokens: 16,
            memoryEntryId: 'orch-pinned-loser',
            memoryTopic: '称呼',
            memoryScopeType: MemoryScopeType.global,
            memorySourcePriority: 500,
            isLocked: false,
            isUserConfirmed: true,
          ),
          const ContextCandidate(
            id: 'memory:orch-locked-winner',
            sourceKind: ContextSourceKind.longTermMemory,
            bucket: ContextBudgetBucket.longTermMemory,
            title: '全局记忆（长期事实）',
            content: '- [全局·长期事实·锁定·#orch-locked-winner·v1] 称呼：锁定名',
            relevance: 0.70,
            priority: 60,
            version: 'v1',
            selectionReason: '锁定候选',
            estimatedTokens: 16,
            memoryEntryId: 'orch-locked-winner',
            memoryTopic: '称呼',
            memoryScopeType: MemoryScopeType.global,
            memorySourcePriority: 600,
            isLocked: true,
            isUserConfirmed: true,
          ),
        ]),
      ],
    );
    final orchSnap = await directOrchestrator.assemble(
      conversationId: 'c-orch-direct',
      policy: policy,
      globalSettings: global,
      currentInput: '架构评审',
      effectiveInputWindow: 32000,
      availableRemainingTokens: 16000,
    );
    final orchSelected = {
      for (final t in orchSnap.diagnostics.selectedTraces) t.candidateId,
    };
    expect(orchSelected, contains('memory:orch-concise'));
    expect(orchSelected, contains('memory:orch-review'));
    expect(orchSelected, contains('memory:orch-locked-winner'));
    expect(orchSelected, isNot(contains('memory:orch-pinned-loser')));
    expectConflictWinner(
      orchSnap.diagnostics,
      loserId: 'memory:orch-pinned-loser',
      winnerId: 'memory:orch-locked-winner',
    );
  });

  test('纯闲聊节流：「你好」「好的」「1+1」跳过详细检索并记 notSearched，按开关保留轻量核心信息', () async {
    await memories.add(
      content: '称呼：小林',
      topic: '称呼',
      category: MemoryCategory.fact,
      sourceType: MemorySourceType.userExplicit,
    );
    // 额外写入 5 条核心置顶约束（总计 6 条核心记忆），验证纯闲聊仅保留最多 4 条轻量核心信息。
    for (var i = 1; i <= 5; i++) {
      await memories.add(
        content: '核心约束 #$i：保持清晰克制',
        category: MemoryCategory.preference,
        pinned: true,
        sourceType: MemorySourceType.userExplicit,
      );
    }
    await memories.add(
      content: '详细历史笔记：关于你好与 1+1 的测试讨论记录',
      category: MemoryCategory.other,
      sourceType: MemorySourceType.modelInferred,
    );

    const global = GlobalPersonalizationSettings();
    final enabledPolicy = resolveEffectiveContextPolicy(
      global: global,
      assistantPolicy: const AssistantContextPolicy(),
    );
    final orchestrator = ContextOrchestrator(
      sources: [
        UserProfileAndSummarySource(memories),
        LongTermMemorySource(memories),
      ],
    );

    for (final input in const ['你好', '好的', '1+1']) {
      final plan = buildContextQueryPlan(currentInput: input);
      expect(plan.isPureChitChat, isTrue, reason: '输入「$input」应判定为纯闲聊');

      final snap = await orchestrator.assemble(
        conversationId: 'c-chitchat',
        policy: enabledPolicy,
        globalSettings: global,
        currentInput: input,
        effectiveInputWindow: 32000,
        availableRemainingTokens: 16000,
        now: DateTime(2026, 12, 18, 12, 0),
      );
      expect(snap.diagnostics.isPureChitChat, isTrue);
      // 详细记忆来源跳过检索，明确记为 notSearched，且不产出入选详细记忆。
      expect(
        snap.diagnostics.selectedTraces.where(
          (t) => t.sourceKind == ContextSourceKind.longTermMemory,
        ),
        isEmpty,
      );
      expect(
        snap.diagnostics.traces.any(
          (t) =>
              t.sourceKind == ContextSourceKind.longTermMemory &&
              t.status == ContextTraceStatus.notSearched,
        ),
        isTrue,
      );
      // 开关允许时仍保留轻量核心信息（最多 4 条条目，且不夹带未搜索的详细记忆正文）。
      expect(snap.dynamicMessage, isNotNull);
      final text = (snap.dynamicMessage!.parts.single as ResolvedText).text;
      expect(text, contains('小林'));
      expect(text, isNot(contains('关于你好与 1+1 的测试讨论记录')));
      final bulletCount = RegExp(
        r'^- \[',
        multiLine: true,
      ).allMatches(text).length;
      expect(bulletCount, lessThanOrEqualTo(4));
    }

    // 停用个性化开关时，纯闲聊同样不注入核心信息。
    final disabledPolicy = resolveEffectiveContextPolicy(
      global: const GlobalPersonalizationSettings(
        personalizationEnabled: false,
      ),
      assistantPolicy: const AssistantContextPolicy(),
    );
    final offSnap = await orchestrator.assemble(
      conversationId: 'c-chitchat-off',
      policy: disabledPolicy,
      globalSettings: const GlobalPersonalizationSettings(
        personalizationEnabled: false,
      ),
      currentInput: '你好',
      effectiveInputWindow: 32000,
      availableRemainingTokens: 16000,
      now: DateTime(2026, 12, 18, 12, 0),
    );
    expect(offSnap.dynamicMessage, isNull);
  });

  test(
    'HostEnvironmentSource 仅在 userProfileEnabled 为真时应用个人常用时区覆盖，停用或遗忘后立即停止',
    () async {
      final tzEntry = await memories.add(
        content: '常用时区：Asia/Tokyo',
        topic: '常用时区',
        legacyProfileField: 'timezone',
        category: MemoryCategory.fact,
        sourceType: MemorySourceType.userExplicit,
        locked: true,
      );
      final migratedGlobal = GlobalPersonalizationSettings(
        profileMigratedToMemory: true,
        // 故意保留不同旧值，验证迁移后绝不从旧 UserProfile 回填。
        profile: const UserProfile(timezone: 'Europe/London'),
        profileCompatEntryIds: {'timezone': tzEntry.id},
      );
      final source = HostEnvironmentSource(memories: memories);

      Future<String> gatherHostText(EffectiveContextPolicy policy) async {
        final items = await source.gather(
          ContextGatherRequest(
            conversationId: 'c-tz',
            policy: policy,
            globalSettings: migratedGlobal,
            queryText: '现在几点？',
            retrievalQuery: '现在几点',
            entities: const {},
            isOrdinaryQa: false,
            explicitRecallCue: false,
            mentionsEnvironment: true,
            now: DateTime(2026, 12, 18, 10, 30),
          ),
        );
        expect(items, hasLength(1));
        return items.single.content;
      }

      // 1. userProfileEnabled == true 时应用受控时区记忆覆盖。
      final enabledPolicy = resolveEffectiveContextPolicy(
        global: migratedGlobal,
      );
      expect(enabledPolicy.userProfileEnabled, isTrue);
      final enabledText = await gatherHostText(enabledPolicy);
      expect(enabledText, contains('用户常用时区：Asia/Tokyo'));
      expect(enabledText, isNot(contains('Europe/London')));

      // 2. userProfileEnabled == false（会话禁用个人资料）时立即停止覆盖，仅保留设备本地时区。
      final profileOffPolicy = resolveEffectiveContextPolicy(
        global: migratedGlobal,
        sessionPolicy: const SessionContextPolicy(disableUserProfile: true),
      );
      expect(profileOffPolicy.userProfileEnabled, isFalse);
      expect(profileOffPolicy.environmentContextEnabled, isTrue);
      final profileOffText = await gatherHostText(profileOffPolicy);
      expect(profileOffText, contains('当前设备日期：2026-12-18'));
      expect(profileOffText, isNot(contains('用户常用时区')));
      expect(profileOffText, isNot(contains('Asia/Tokyo')));
      expect(profileOffText, isNot(contains('Europe/London')));

      // 3. 停用该时区记忆后，即使 userProfileEnabled == true 也立即停止覆盖。
      await memories.update(tzEntry.id, enabled: false);
      final afterDisableText = await gatherHostText(enabledPolicy);
      expect(afterDisableText, isNot(contains('用户常用时区')));
      expect(afterDisableText, isNot(contains('Asia/Tokyo')));
      expect(afterDisableText, isNot(contains('Europe/London')));

      // 4. 恢复启用后再遗忘删除，立即停止覆盖且绝不回读旧 profile。
      await memories.update(tzEntry.id, enabled: true);
      expect(
        await gatherHostText(enabledPolicy),
        contains('用户常用时区：Asia/Tokyo'),
      );
      await memories.delete(tzEntry.id, suppress: true);
      final afterForgetText = await gatherHostText(enabledPolicy);
      expect(afterForgetText, isNot(contains('用户常用时区')));
      expect(afterForgetText, isNot(contains('Asia/Tokyo')));
      expect(afterForgetText, isNot(contains('Europe/London')));
    },
  );

  test(
    'ChatContextCoordinator 在 assistant == null 时因权限收紧重建提示词不重复拼接内置行为模板',
    () async {
      final personalization = PersonalizationRepository(db);
      final assistants = AssistantRepository(db);
      final runs = AgentRunRepository(db);
      final summaries = AgentContextRepository(db);
      final requests = ModelRequestRepository(db);
      final keys = SecureKeyStorage(FakeSecureStorage());

      final profile = ProviderProfile(
        id: 'p-no-assistant',
        name: 'Test',
        protocol: ApiProtocol.openaiCompletions,
        baseUrl: 'https://example.com/v1',
        defaultModel: 'm-test',
        models: const [ProfileModel(id: 'm-test', enabled: true)],
        createdAt: DateTime(2026, 12, 18),
      );
      final selection = ChatModelSelection(
        profile: profile,
        model: 'm-test',
        supportsReasoning: false,
        supportsImages: false,
        supportsTools: false,
        effort: ReasoningEffort.off,
      );
      final dummyProvider = _TestSummaryProvider((_) async => '');
      final coordinator = ChatContextCoordinator(
        conversations: conversations,
        runs: runs,
        summaries: summaries,
        requests: requests,
        keys: keys,
        buildProvider: (_, _) => dummyProvider,
        personalization: personalization,
        assistants: assistants,
        memories: memories,
      );

      int countOccurrences(String haystack, String needle) =>
          RegExp(RegExp.escape(needle)).allMatches(haystack).length;

      for (final (mode, fallbackText) in const [
        (ConversationMode.agent, '无助手额外回退规范_AGENT'),
        (ConversationMode.chat, ''),
      ]) {
        const initialGlobal = GlobalPersonalizationSettings(
          personalizationEnabled: true,
          memoryEnabled: true,
          preferences: UserPreferences(
            customInstructions: '绝密个人指令_NO_ASSISTANT',
          ),
        );
        await personalization.save(initialGlobal);
        final initialPolicy = resolveEffectiveContextPolicy(
          global: initialGlobal,
          legacyAssistantMemoryScope: MemoryScope.assistantAndGlobal,
        );
        final initialPrompt = PromptAssembler.assemble(
          conversationMode: mode,
          assistant: null,
          globalSettings: initialGlobal,
          policy: initialPolicy,
          fallbackSystemPrompt: fallbackText,
        ).text;
        expect(initialPrompt, contains('绝密个人指令_NO_ASSISTANT'));

        final conv = await conversations.createConversation(
          title: '无助手权限收紧-${mode.name}',
        );
        final u1 = ChatMessage(
          id: 'na-u1-${mode.name}',
          conversationId: conv.id,
          role: ChatRole.user,
          status: MessageStatus.completed,
          parts: const [TextPart(text: '帮我看下下一步计划')],
          createdAt: DateTime(2026, 12, 18, 12, 0),
        );
        await conversations.appendMessage(u1);

        final run = AgentRun(
          id: 'run-na-${mode.name}',
          conversationId: conv.id,
          assistantId: null,
          inputMessageId: u1.id,
          createdAt: DateTime(2026, 12, 18, 12, 0),
          status: RunStatus.running,
          configuration: RunConfiguration(
            connection: const RunConnection(
              profileId: 'p-no-assistant',
              protocol: 'openaiCompletions',
              baseUrl: 'https://example.com/v1',
              requiresKey: false,
            ),
            modelSelection: const ModelSelection(
              profileId: 'p-no-assistant',
              modelId: 'm-test',
              maxOutputTokens: 512,
            ),
            conversationMode: mode,
            systemPrompt: initialPrompt,
            memoryScope: MemoryScope.assistantAndGlobal,
            effectiveContextPolicy: initialPolicy,
            contextWindow: 16000,
            catalogMaxOutputTokens: 512,
          ),
        );
        await runs.create(run);

        // 运行中收紧个性化权限，触发无助手分支的稳定前缀重建。
        await personalization.save(
          const GlobalPersonalizationSettings(
            personalizationEnabled: false,
            memoryEnabled: false,
            preferences: UserPreferences(
              customInstructions: '绝密个人指令_NO_ASSISTANT',
            ),
          ),
        );

        final resolved = await coordinator.resolve(
          messages: (await conversations.getThread(conv.id))!.branch,
          attachments: const {},
          selection: selection,
          registry: ToolRegistry(const []),
        );
        final built = await coordinator.buildForRun(
          run: run,
          selection: selection,
          registry: ToolRegistry(const []),
          tools: const [],
          provider: dummyProvider,
          messages: resolved,
          attachments: const {},
          cancellation: RunCancellation(),
        );
        final rebuiltPrompt = built.preparedRequest!.systemPrompt;
        expect(rebuiltPrompt, isNot(contains('绝密个人指令_NO_ASSISTANT')));
        expect(
          countOccurrences(
            rebuiltPrompt,
            BuiltinBehaviorTemplates.sharedDialoguePrompt,
          ),
          1,
          reason: '${mode.name} 模式下共享行为模板不得重复拼接',
        );
        expect(
          countOccurrences(
            rebuiltPrompt,
            BuiltinBehaviorTemplates.modePromptFor(mode),
          ),
          1,
          reason: '${mode.name} 模式下当前模式行为模板不得重复拼接',
        );
        if (fallbackText.isNotEmpty) {
          expect(countOccurrences(rebuiltPrompt, fallbackText), 1);
        }
      }
    },
  );

  test('个人摘要失效后本地增量回退保持偏好不缺席、三层按来源 ID 仅出现一次，更正遗忘撤权后旧值立即消失', () async {
    final now = DateTime(2026, 12, 18, 12, 0);
    final pref = await memories.add(
      content: '平时回答简短，架构评审时讲详细些',
      topic: '回复风格',
      category: MemoryCategory.preference,
      sourceType: MemorySourceType.userExplicit,
    );
    final projectPref = await memories.add(
      content: '在 Phase 项目中优先保持 Riverpod 3 注解写法',
      scopeType: MemoryScopeType.project,
      ownerId: 'proj-phase',
      topic: '工程规范',
      category: MemoryCategory.project,
      sourceType: MemorySourceType.userExplicit,
    );

    // 先落库一份结构化全局摘要，再新增一条无关记忆使其 valid=false。
    final savedBefore = await memories.saveSummary(
      scopeType: MemoryScopeType.global,
      content: '- [回复风格·架构评审] 平时回答简短，架构评审时讲详细些',
      sourceEntries: [pref],
      structuredItems: [
        MemorySummaryItem(
          id: 'ai-style-item',
          topic: '回复风格',
          condition: '架构评审',
          text: '平时回答简短，架构评审时讲详细些',
          sourceEntryIds: [pref.id],
          sourceRevisions: {pref.id: pref.revision},
        ),
      ],
      sourceModel: 'consolidation-model',
    );
    expect(savedBefore.valid, isTrue);

    final unrelated = await memories.add(
      content: '上周五买了新的咖啡豆，味道偏酸',
      topic: '日常记录',
      category: MemoryCategory.experience,
      sourceType: MemorySourceType.userExplicit,
    );
    // 写入无关记忆使数据库中的摘要失效，且不开启后台整理也不手动重建。
    final storedAfterWrite = await memories.getStoredSummary(
      scopeType: MemoryScopeType.global,
    );
    expect(storedAfterWrite, isNotNull);
    expect(storedAfterWrite!.valid, isFalse);

    final globalOffDreaming = GlobalPersonalizationSettings(
      dreaming: const DreamingConfig(updateMode: MemoryUpdateMode.explicitOnly),
    );
    final policy = resolveEffectiveContextPolicy(
      global: globalOffDreaming,
      assistantPolicy: const AssistantContextPolicy(),
      hasProject: false,
    );
    final orchestrator = ContextOrchestrator(
      sources: [
        UserProfileAndSummarySource(memories),
        LongTermMemorySource(memories),
      ],
    );

    // 新开对话说「帮我审一下这个方案」：无需重建，偏好仍通过本地增量回退注入，且三层间仅出现一次。
    final snap = await orchestrator.assemble(
      conversationId: 'c-review-new',
      policy: policy,
      globalSettings: globalOffDreaming,
      currentInput: '帮我审一下这个架构评审方案',
      effectiveInputWindow: 128000,
      availableRemainingTokens: 100000,
      executionIntent: RetrievalExecutionIntent.preview,
      now: now,
    );
    expect(snap.dynamicMessage, isNotNull);
    final text = (snap.dynamicMessage!.parts.single as ResolvedText).text;
    expect(text, contains('架构评审时讲详细些'));
    expect(
      '架构评审时讲详细些'.allMatches(text).length,
      1,
      reason: '同一条偏好跨核心信息、摘要与详细记忆只应注入一次',
    );
    // 项目偏好绝不提升到无项目的全局摘要中。
    expect(text, isNot(contains(projectPref.content)));

    // 预览与装配不得写库修改已保存摘要状态。
    final storedAfterPreview = await memories.getStoredSummary(
      scopeType: MemoryScopeType.global,
    );
    expect(storedAfterPreview!.valid, isFalse);
    expect(storedAfterPreview.version, savedBefore.version);

    // 调试轨迹清楚标明摘要为本地增量回退，且记录来源 ID 与跨层去重胜出者。
    final summaryTrace = snap.diagnostics.traces.firstWhere(
      (t) => t.candidateId == 'summary:global:global',
    );
    expect(summaryTrace.selected, isTrue);
    expect(summaryTrace.metadata['summaryOrigin'], 'localIncrementalFallback');
    expect(summaryTrace.metadata['summarySourceLabel'], '本地增量回退');
    expect(summaryTrace.metadata['reusedItemCount'], 1);
    expect(summaryTrace.metadata['patchedItemCount'], 0);
    expect(summaryTrace.metadata['sourceEntryIds'], [pref.id]);
    expect(text, isNot(contains(unrelated.content)));

    final dedupMemoryTrace = snap.diagnostics.traces
        .where(
          (t) =>
              t.candidateId == 'memory:${pref.id}' &&
              t.status == ContextTraceStatus.deduplicated,
        )
        .firstOrNull;
    if (dedupMemoryTrace != null) {
      expect(dedupMemoryTrace.winnerId, 'summary:global:global');
    }

    // 更正偏好后旧值立即消失、新值生效。
    await memories.update(
      pref.id,
      content: '平时保持简短，架构评审时只给核心风险清单',
      actor: 'user',
    );
    final updatedSnap = await orchestrator.assemble(
      conversationId: 'c-review-updated',
      policy: policy,
      globalSettings: globalOffDreaming,
      currentInput: '帮我审一下这个方案',
      effectiveInputWindow: 128000,
      availableRemainingTokens: 100000,
      now: now,
    );
    final updatedText =
        (updatedSnap.dynamicMessage!.parts.single as ResolvedText).text;
    expect(updatedText, contains('架构评审时只给核心风险清单'));
    expect(updatedText, isNot(contains('架构评审时讲详细些')));

    // 删除/遗忘后旧值彻底消失。
    await memories.delete(pref.id, actor: 'user');
    final deletedSnap = await orchestrator.assemble(
      conversationId: 'c-review-deleted',
      policy: policy,
      globalSettings: globalOffDreaming,
      currentInput: '帮我审一下这个方案',
      effectiveInputWindow: 128000,
      availableRemainingTokens: 100000,
      now: now,
    );
    final deletedText = deletedSnap.dynamicMessage == null
        ? ''
        : (deletedSnap.dynamicMessage!.parts.single as ResolvedText).text;
    expect(deletedText, isNot(contains('核心风险清单')));

    // 关闭主动注入开关时，绝不走本地回退绕过限制。
    final noProactiveGlobal = globalOffDreaming.copyWith(
      proactiveInjectionEnabled: false,
    );
    final noProactivePolicy = resolveEffectiveContextPolicy(
      global: noProactiveGlobal,
      assistantPolicy: const AssistantContextPolicy(),
    );
    final noProactiveSnap = await orchestrator.assemble(
      conversationId: 'c-no-proactive',
      policy: noProactivePolicy,
      globalSettings: noProactiveGlobal,
      currentInput: '帮我审一下这个方案',
      effectiveInputWindow: 128000,
      availableRemainingTokens: 100000,
      now: now,
    );
    expect(noProactiveSnap.dynamicMessage, isNull);
  });
}
