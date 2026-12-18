import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/models/assistant.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/memory_entry.dart';
import 'package:phase/data/models/openai_compat.dart';
import 'package:phase/data/models/personalization.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/memory_governance.dart';
import 'package:phase/data/repositories/memory_repository.dart';
import 'package:phase/data/repositories/project_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/chat/context/awareness/context_awareness_models.dart';
import 'package:phase/features/chat/context/awareness/context_orchestrator.dart';
import 'package:phase/features/chat/context/awareness/context_sources.dart';
import 'package:phase/features/chat/context/awareness/ui_perception_port.dart';
import 'package:phase/providers/anthropic_messages/anthropic_decoder.dart';
import 'package:phase/providers/google_generative_ai/google_decoder.dart';
import 'package:phase/providers/openai_completions/openai_completions_provider.dart';
import 'package:phase/providers/openai_responses/responses_decoder.dart';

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
}
