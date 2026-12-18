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
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/chat/chat_model_selection.dart';
import 'package:phase/features/chat/context/awareness/context_awareness_models.dart';
import 'package:phase/features/chat/context/awareness/context_orchestrator.dart';
import 'package:phase/features/chat/context/awareness/context_sources.dart';
import 'package:phase/features/chat/context/awareness/ui_perception_port.dart';
import 'package:phase/features/chat/context/chat_context_coordinator.dart';
import 'package:phase/features/chat/context/context_builder.dart';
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
}
