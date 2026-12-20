import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/error/failure.dart';
import 'package:phase/core/error/provider_error.dart';
import 'package:phase/core/utils/id.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/assistant.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/context_summary.dart';
import 'package:phase/data/models/memory_consolidation.dart';
import 'package:phase/data/models/memory_entry.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/model_catalog.dart';
import 'package:phase/data/models/model_request_record.dart';
import 'package:phase/data/models/model_routing.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/personalization.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/provider_gateway.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/reasoning_effort.dart';
import 'package:phase/data/models/token_usage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/repositories/agent_context_repository.dart';
import 'package:phase/data/repositories/agent_run_repository.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/memory_consolidation_repository.dart';
import 'package:phase/data/repositories/memory_governance.dart';
import 'package:phase/data/repositories/memory_repository.dart';
import 'package:phase/data/repositories/memory_summary_resolver.dart';
import 'package:phase/data/repositories/model_request_repository.dart';
import 'package:phase/data/repositories/personalization_repository.dart';
import 'package:phase/data/repositories/project_repository.dart';
import 'package:phase/data/repositories/provider_credential_resolver.dart';
import 'package:phase/data/repositories/provider_profile_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/memory/dreaming/dreaming_scheduler.dart';
import 'package:phase/features/memory/dreaming/memory_consolidator.dart';
import 'package:phase/providers/ai_provider.dart';

import '../../support/fake_secure_storage.dart';

class _ScriptedProvider implements AiProvider {
  _ScriptedProvider(this.onRequest, {this.complete = true});

  final Future<String> Function(ChatRequest request) onRequest;
  final bool complete;
  final List<ChatRequest> requests = [];

  @override
  ApiProtocol get protocol => ApiProtocol.openaiCompletions;

  @override
  Future<List<ProfileModel>> listModels() async => const [];

  @override
  Stream<ChatChunk> streamChat(ChatRequest request) async* {
    requests.add(request);
    final payload = await onRequest(request);
    yield TextDelta(partId: 't1', text: payload);
    yield const UsageChunk(
      usage: TokenUsage(promptTokens: 320, outputTokens: 120, totalTokens: 440),
    );
    yield const ResponseModel('dream-mini');
    yield ResponseEnd(complete: complete);
  }
}

class _HookedCredentialResolver extends ProviderCredentialResolver {
  _HookedCredentialResolver(super.keys, this.onResolve);

  final Future<void> Function(ProviderProfile profile) onResolve;

  @override
  Future<ProviderRuntimeCredentials> resolve(
    ProviderProfile profile, {
    Set<String> excludeApiKeyIds = const {},
    bool advanceRotation = true,
  }) async {
    await onResolve(profile);
    return super.resolve(
      profile,
      excludeApiKeyIds: excludeApiKeyIds,
      advanceRotation: advanceRotation,
    );
  }
}

class _OwnershipLosingConsolidationRepo extends MemoryConsolidationRepository {
  _OwnershipLosingConsolidationRepo(super.db);

  bool loseOwnershipOnCommit = false;

  @override
  Future<bool> updateRunningJobIfOwned(
    MemoryConsolidationJob job, {
    required String claimToken,
  }) async {
    if (loseOwnershipOnCommit && job.status != ConsolidationJobStatus.running) {
      return false;
    }
    return super.updateRunningJobIfOwned(job, claimToken: claimToken);
  }
}

void main() {
  late Directory dir;
  late AppDatabase db;
  late WorkspaceRepository workspaces;
  late ConversationRepository conversations;
  late AssistantRepository assistants;
  late MemoryRepository memories;
  late PersonalizationRepository personalization;
  late MemoryConsolidationRepository consolidation;
  late ModelRequestRepository requests;
  late ProviderProfileRepository profiles;
  late SecureKeyStorage keys;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('phase_dreaming');
    db = openAppDatabase(
      path: p.join(dir.path, 'phase.sqlite'),
      hexKey: '0123456789abcdef' * 4,
      background: false,
    );
    workspaces = WorkspaceRepository(db, dir);
    conversations = ConversationRepository(db, workspaces: workspaces);
    assistants = AssistantRepository(db);
    memories = MemoryRepository(db);
    personalization = PersonalizationRepository(db);
    consolidation = MemoryConsolidationRepository(db);
    requests = ModelRequestRepository(db);
    keys = SecureKeyStorage(FakeSecureStorage());
    profiles = ProviderProfileRepository(db, keys);

    await profiles.saveProfile(
      ProviderProfile(
        id: 'p-main',
        name: 'Primary Provider',
        protocol: ApiProtocol.openaiCompletions,
        baseUrl: 'https://primary.example/v1',
        requiresKey: false,
        models: const [
          ProfileModel(id: 'chat-main'),
          ProfileModel(id: 'dream-mini'),
        ],
        createdAt: DateTime(2026),
      ),
    );
    await profiles.saveProfile(
      ProviderProfile(
        id: 'p-other',
        name: 'Other Provider',
        protocol: ApiProtocol.openaiCompletions,
        baseUrl: 'https://other.example/v1',
        requiresKey: false,
        models: const [ProfileModel(id: 'other-mini')],
        createdAt: DateTime(2026),
      ),
    );
    await assistants.save(
      Assistant(
        id: 'a1',
        name: '研发助手',
        systemPrompt: '',
        memoryScope: MemoryScope.assistantAndGlobal,
        contextPolicy: const AssistantContextPolicy(
          memoryReadScope: MemoryAccessScope.assistantProjectAndGlobal,
          memoryWriteScope: MemoryAccessScope.assistantProjectAndGlobal,
          memoryWriteApproval: ToolPolicy.allow,
          autoConsolidationEnabled: true,
        ),
        createdAt: DateTime(2026),
      ),
    );
  });

  tearDown(() async {
    await db.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  MemoryConsolidator makeConsolidator(
    AiProvider provider, {
    DateTime Function()? clock,
    SettingsStorage? settings,
    ModelCatalog? catalog,
  }) => MemoryConsolidator(
    conversations: conversations,
    assistants: assistants,
    memories: memories,
    personalization: personalization,
    consolidation: consolidation,
    requests: requests,
    profiles: profiles,
    keys: keys,
    settings: settings,
    loadModelCatalog: catalog == null ? null : () async => catalog,
    buildProvider: (_, _) => provider,
    clock: clock ?? DateTime.now,
  );

  Future<String> appendText(
    String convId,
    String text, {
    ChatRole role = ChatRole.user,
    String? parentId,
  }) async {
    final msg = await conversations.appendMessage(
      ChatMessage(
        id: generateId(),
        conversationId: convId,
        parentId: parentId,
        role: role,
        status: MessageStatus.completed,
        parts: [TextPart(text: text)],
        createdAt: DateTime.now(),
      ),
    );
    return msg.id;
  }

  Future<({String convId, String lastMessageId})> seedConversation({
    required bool isTemporary,
    int messageCount = 6,
    String sourceProfileId = 'p-main',
    String sourceModelId = 'chat-main',
  }) async {
    final conv = await conversations.createConversation(
      title: isTemporary ? '临时讨论' : '常规技术讨论',
      assistantId: 'a1',
      isTemporary: isTemporary,
      modelSelectionOverride: ModelSelection(
        profileId: sourceProfileId,
        modelId: sourceModelId,
      ),
    );
    String? parent;
    for (var i = 0; i < messageCount; i++) {
      parent = await appendText(
        conv.id,
        '对话消息 #$i：决定以后长期使用 Dart + Rust 架构并注重测试。',
        role: i.isEven ? ChatRole.user : ChatRole.assistant,
        parentId: parent,
      );
    }
    return (convId: conv.id, lastMessageId: parent!);
  }

  test('增量检查点、幂等防重复、跳过临时会话、遗忘抑制拦截与独立用量记账', () async {
    await personalization.save(
      const GlobalPersonalizationSettings(
        personalizationEnabled: true,
        memoryEnabled: true,
        memoryWriteApproval: ToolPolicy.allow,
        dreaming: DreamingConfig(
          enabled: true,
          messageThreshold: 5,
          writePolicy: DreamingWritePolicy.autoWrite,
        ),
      ),
    );

    final temp = await seedConversation(isTemporary: true);
    final normal = await seedConversation(isTemporary: false);

    // 预先加入一条遗忘抑制，确保自动整理不会重复重建该主题。
    await memories.addSuppression(
      scopeType: MemoryScopeType.global,
      content: '不要记住用户曾经讨论过的旧测试环境密码',
      topicLabel: '旧测试环境密码',
    );

    final provider = _ScriptedProvider((_) async {
      return jsonEncode({
        'operations': [
          {
            'kind': 'create',
            'scopeType': 'global',
            'category': 'preference',
            'content': '长期使用 Dart + Rust 混合架构并重视自动化迁移测试',
            'reason': '多次明确提及的技术栈偏好',
          },
          {
            'kind': 'create',
            'scopeType': 'global',
            'category': 'fact',
            'content': '不要记住用户曾经讨论过的旧测试环境密码',
            'reason': '应被遗忘抑制拦截',
          },
        ],
      });
    });
    final consolidator = makeConsolidator(provider);

    // 1. 临时会话不可入队。
    expect(
      await consolidator.enqueueConversationIfEligible(
        temp.convId,
        ignoreThreshold: true,
      ),
      isNull,
    );

    // 2. 常规会话入队并按幂等键防重复。
    final job1 = await consolidator.enqueueConversationIfEligible(
      normal.convId,
    );
    expect(job1, isNotNull);
    final dup = await consolidator.enqueueConversationIfEligible(normal.convId);
    expect(dup?.id, job1!.id);

    // 3. 消化队列：自动写入有效记忆、抑制被遗忘主题、记录独立 memoryConsolidation 请求。
    final summary = await consolidator.drainQueue();
    expect(summary.processedJobs, 1);
    expect(summary.committedOps, 1);

    final saved = await memories.listAll();
    expect(saved, hasLength(1));
    expect(saved.single.content, contains('Dart + Rust'));
    expect(saved.single.sourceType, MemorySourceType.consolidated);

    final reqs = await requests.list(normal.convId);
    expect(
      reqs.where((r) => r.purpose == ModelRequestPurpose.memoryConsolidation),
      hasLength(1),
    );

    // 4. 无新消息时检查点生效，不再重复触发。
    expect(
      await consolidator.enqueueConversationIfEligible(
        normal.convId,
        ignoreThreshold: true,
      ),
      isNull,
    );
  });

  test('跨服务商默认拦截、审批队列模式与关闭后迟到提交拦截', () async {
    final seeded = await seedConversation(isTemporary: false);
    final convId = seeded.convId;
    var tailId = seeded.lastMessageId;

    // A. 指定不同服务商但未开启 allowCrossProvider 时必须拦截且不发请求。
    await personalization.save(
      const GlobalPersonalizationSettings(
        memoryWriteApproval: ToolPolicy.ask,
        dreaming: DreamingConfig(
          enabled: true,
          modelSelection: ModelSelection(
            profileId: 'p-other',
            modelId: 'other-mini',
          ),
          allowCrossProvider: false,
          messageThreshold: 5,
          writePolicy: DreamingWritePolicy.reviewOnly,
        ),
      ),
    );
    final blockedProvider = _ScriptedProvider((_) async => '{"operations":[]}');
    final blockedConsolidator = makeConsolidator(blockedProvider);
    final blockedJob = await blockedConsolidator.enqueueConversationIfEligible(
      convId,
      ignoreThreshold: true,
    );
    expect(blockedJob, isNotNull);
    await blockedConsolidator.drainQueue();
    expect(blockedProvider.requests, isEmpty);
    final failedRecord = await consolidation.getJob(blockedJob!.id);
    expect(failedRecord?.status, ConsolidationJobStatus.failed);
    expect(failedRecord?.errorMessage, contains('不同服务商'));

    // B. 开启 allowCrossProvider + reviewOnly → 生成待审批候选，批准后落库。
    await personalization.save(
      const GlobalPersonalizationSettings(
        memoryWriteApproval: ToolPolicy.ask,
        dreaming: DreamingConfig(
          enabled: true,
          modelSelection: ModelSelection(
            profileId: 'p-other',
            modelId: 'other-mini',
          ),
          allowCrossProvider: true,
          messageThreshold: 5,
          writePolicy: DreamingWritePolicy.reviewOnly,
        ),
      ),
    );
    tailId = await appendText(convId, '新增一条用户偏好：使用巧月素绢浅色主题', parentId: tailId);
    final reviewProvider = _ScriptedProvider((_) async {
      return jsonEncode({
        'operations': [
          {
            'kind': 'create',
            'scopeType': 'global',
            'category': 'preference',
            'content': '界面偏好巧月素绢浅色主题',
            'reason': '用户显式提及',
          },
        ],
      });
    });
    final reviewConsolidator = makeConsolidator(reviewProvider);
    final reviewJob = await reviewConsolidator.enqueueConversationIfEligible(
      convId,
      ignoreThreshold: true,
    );
    await reviewConsolidator.drainQueue();
    final awaiting = await consolidation.getJob(reviewJob!.id);
    expect(awaiting?.status, ConsolidationJobStatus.awaitingApproval);
    expect(await memories.listAll(), isEmpty);

    await reviewConsolidator.approveCandidateOp(
      awaiting!.id,
      awaiting.pendingOps.single.id,
    );
    expect((await memories.listAll()).single.content, contains('素绢'));

    // C. 模型响应期间用户关闭自动整理 → 迟到提交必须被拒绝。
    tailId = await appendText(convId, '又补充一条新偏好：默认开启严格分析', parentId: tailId);
    final lateProvider = _ScriptedProvider((_) async {
      final cur = await personalization.load();
      await personalization.save(
        cur.copyWith(dreaming: cur.dreaming.copyWith(enabled: false)),
      );
      return jsonEncode({
        'operations': [
          {
            'kind': 'create',
            'scopeType': 'global',
            'category': 'preference',
            'content': '不应提交的迟到记忆',
          },
        ],
      });
    });
    final lateConsolidator = makeConsolidator(lateProvider);
    final lateJob = await lateConsolidator.enqueueConversationIfEligible(
      convId,
      ignoreThreshold: true,
    );
    await lateConsolidator.drainQueue();
    final lateResult = await consolidation.getJob(lateJob!.id);
    expect(lateResult?.status, ConsolidationJobStatus.cancelled);
    expect(lateResult?.errorMessage, contains('迟到提交'));
    expect(
      (await memories.listAll()).where((m) => m.content.contains('不应提交')),
      isEmpty,
    );
  });

  test('跨服务商禁止回退与多服务商批次保护、只发送可读记忆、以及无效截断回执不推进检查点', () async {
    // 1. 仅允许写全局但关闭读取时，整理提示词不得携带既有记忆正文。
    await memories.add(content: '绝不应泄露给整理模型的既有记忆正文');
    await assistants.save(
      Assistant(
        id: 'a-wo',
        name: '只写整理助手',
        systemPrompt: '',
        memoryScope: MemoryScope.assistantAndGlobal,
        contextPolicy: const AssistantContextPolicy(
          memoryReadScope: MemoryAccessScope.none,
          memoryWriteScope: MemoryAccessScope.assistantAndGlobal,
          memoryWriteApproval: ToolPolicy.allow,
          autoConsolidationEnabled: true,
        ),
        createdAt: DateTime(2026),
      ),
    );
    await personalization.save(
      const GlobalPersonalizationSettings(
        memoryReadScope: MemoryAccessScope.none,
        memoryWriteScope: MemoryAccessScope.assistantAndGlobal,
        memoryWriteApproval: ToolPolicy.allow,
        dreaming: DreamingConfig(
          enabled: true,
          allowCrossProvider: false,
          messageThreshold: 2,
          writePolicy: DreamingWritePolicy.autoWrite,
        ),
      ),
    );

    final conv = await conversations.createConversation(
      title: '只写与截断回执会话',
      assistantId: 'a-wo',
      modelSelectionOverride: const ModelSelection(
        profileId: 'p-main',
        modelId: 'chat-main',
      ),
    );
    final m1 = await appendText(conv.id, '用户消息 1：记住构建规则');
    await appendText(conv.id, '助手回复 1', role: ChatRole.assistant, parentId: m1);

    // 模型返回截断的无效 JSON：应标为 failed 且不推进检查点，并验证未发送不可读记忆。
    final truncatedProvider = _ScriptedProvider((req) async {
      final prompt = (req.messages.single.parts.single as ResolvedText).text;
      expect(prompt, isNot(contains('绝不应泄露给整理模型的既有记忆正文')));
      return '{"operations": [{"kind": "create", "content": "被截断';
    });
    final consolidator = makeConsolidator(truncatedProvider);
    final job = await consolidator.enqueueConversationIfEligible(
      conv.id,
      ignoreThreshold: true,
    );
    expect(job, isNotNull);
    await consolidator.drainQueue();
    final failed = await consolidation.getJob(job!.id);
    expect(failed?.status, ConsolidationJobStatus.failed);
    expect(await consolidation.getCheckpoint(conv.id), isNull);

    // 2. 删除原服务商且未开启跨服务商授权时，不得静默回退到 p-other。
    await profiles.deleteProfile('p-main');
    final fallbackProvider = _ScriptedProvider(
      (_) async => '{"operations":[]}',
    );
    final fallbackConsolidator = makeConsolidator(fallbackProvider);
    final requeued = await fallbackConsolidator.enqueueConversationIfEligible(
      conv.id,
      ignoreThreshold: true,
    );
    expect(requeued, isNotNull);
    expect(requeued!.status, ConsolidationJobStatus.queued);
    await fallbackConsolidator.drainQueue();
    expect(fallbackProvider.requests, isEmpty);
    final blocked = await consolidation.getJob(requeued.id);
    expect(blocked?.status, ConsolidationJobStatus.failed);
    expect(blocked?.errorMessage, contains('回退'));

    // 3. 同一批次消息跨越多个服务商且未开启 allowCrossProvider 时必须拦截。
    await profiles.saveProfile(
      ProviderProfile(
        id: 'p-main',
        name: 'Primary Provider',
        protocol: ApiProtocol.openaiCompletions,
        baseUrl: 'https://primary.example/v1',
        requiresKey: false,
        models: const [ProfileModel(id: 'chat-main')],
        createdAt: DateTime(2026),
      ),
    );
    final mixedConv = await conversations.createConversation(
      title: '跨服务商混合会话',
      assistantId: 'a-wo',
    );
    final u1 = await appendText(mixedConv.id, '问题一');
    final a1Msg = await appendText(
      mixedConv.id,
      '回答一',
      role: ChatRole.assistant,
      parentId: u1,
    );
    final u2 = await appendText(mixedConv.id, '问题二', parentId: a1Msg);
    final a2Msg = await appendText(
      mixedConv.id,
      '回答二',
      role: ChatRole.assistant,
      parentId: u2,
    );
    await requests.prepare(
      ModelRequestRecord(
        id: 'req-1',
        conversationId: mixedConv.id,
        purpose: ModelRequestPurpose.chat,
        status: ModelRequestStatus.completed,
        profileId: 'p-main',
        protocol: ApiProtocol.openaiCompletions.name,
        requestedModelId: 'chat-main',
        assistantMessageId: a1Msg,
        createdAt: DateTime.now(),
      ),
    );
    await requests.prepare(
      ModelRequestRecord(
        id: 'req-2',
        conversationId: mixedConv.id,
        purpose: ModelRequestPurpose.chat,
        status: ModelRequestStatus.completed,
        profileId: 'p-other',
        protocol: ApiProtocol.openaiCompletions.name,
        requestedModelId: 'other-mini',
        assistantMessageId: a2Msg,
        createdAt: DateTime.now(),
      ),
    );
    final mixedProvider = _ScriptedProvider((_) async => '{"operations":[]}');
    final mixedConsolidator = makeConsolidator(mixedProvider);
    final mixedJob = await mixedConsolidator.enqueueConversationIfEligible(
      mixedConv.id,
      ignoreThreshold: true,
    );
    await mixedConsolidator.drainQueue();
    expect(mixedProvider.requests, isEmpty);
    expect(
      (await consolidation.getJob(mixedJob!.id))?.status,
      ConsolidationJobStatus.failed,
    );
  });

  test('原子领取防并发重跑、前台恢复不重置运行中任务、换绑助手停用旧任务且预算失败可重试', () async {
    await personalization.save(
      const GlobalPersonalizationSettings(
        memoryWriteApproval: ToolPolicy.allow,
        dreaming: DreamingConfig(
          enabled: true,
          messageThreshold: 2,
          dailyCostLimitUsd: 0.0001,
          writePolicy: DreamingWritePolicy.autoWrite,
        ),
      ),
    );
    final seeded = await seedConversation(isTemporary: false, messageCount: 4);

    // 先写入一条已耗尽今日预算的旧记录，使本次任务因预算阻塞进入 failed。
    await consolidation.enqueueIfAbsent(
      MemoryConsolidationJob(
        id: 'spent-today',
        idempotencyKey: 'spent-key',
        conversationId: seeded.convId,
        sourceVersionHash: 'vh',
        status: ConsolidationJobStatus.completed,
        estimatedCostUsd: 0.05,
        createdAt: DateTime.now(),
      ),
    );
    final gate = Completer<void>();
    final slowProvider = _ScriptedProvider((_) async {
      await gate.future;
      return '{"operations":[]}';
    });
    final consolidator = makeConsolidator(slowProvider);

    final budgetJob = await consolidator.enqueueConversationIfEligible(
      seeded.convId,
      ignoreThreshold: true,
    );
    await consolidator.drainQueue();
    expect(
      (await consolidation.getJob(budgetJob!.id))?.status,
      ConsolidationJobStatus.failed,
    );

    // 放宽预算后不新增消息也能按同一幂等键重新入队并执行。
    final cur = await personalization.load();
    await personalization.save(
      cur.copyWith(dreaming: cur.dreaming.copyWith(dailyCostLimitUsd: 10.0)),
    );
    final retried = await consolidator.enqueueConversationIfEligible(
      seeded.convId,
      ignoreThreshold: true,
    );
    expect(retried, isNotNull);
    expect(retried!.status, ConsolidationJobStatus.queued);

    // 并发两次 runJob 同一 ID，原子领取保证只调用模型一次；且冷启动后的 resumed 不重置运行中任务。
    final scheduler = DreamingScheduler(
      consolidator: consolidator,
      personalization: personalization,
      consolidation: consolidation,
      conversations: conversations,
    );
    addTearDown(scheduler.dispose);
    // 标记冷启动恢复已完成，再开始并发领取。
    await scheduler.recoverOnStartup();
    final run1 = consolidator.runJob(retried.id);
    final run2 = consolidator.runJob(retried.id);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await scheduler.onAppLifecycleChanged(AppLifecycleState.resumed);
    gate.complete();
    await Future.wait([run1, run2]);
    expect(slowProvider.requests, hasLength(1));

    // 会话换绑助手后，已排队的旧任务应立即取消。
    await assistants.save(
      Assistant(
        id: 'a2-no-dream',
        name: '禁整理助手',
        systemPrompt: '',
        memoryScope: MemoryScope.disabled,
        createdAt: DateTime(2026),
      ),
    );
    await appendText(seeded.convId, '新消息 1', parentId: seeded.lastMessageId);
    final oldJob = await consolidator.enqueueConversationIfEligible(
      seeded.convId,
      ignoreThreshold: true,
    );
    expect(oldJob, isNotNull);
    await conversations.setAssistant(seeded.convId, 'a2-no-dream');
    final afterSwitch = await consolidator.runJob(oldJob!.id);
    expect(afterSwitch?.status, ConsolidationJobStatus.cancelled);
  });

  test('顺序整理 85 条积压消息不跳批、冻结目标与合并版本、已确认合并转审批、批准校验作用域且串行保存审批决定', () async {
    await personalization.save(
      const GlobalPersonalizationSettings(
        memoryWriteApproval: ToolPolicy.allow,
        dreaming: DreamingConfig(
          enabled: true,
          messageThreshold: 80,
          writePolicy: DreamingWritePolicy.autoWrite,
        ),
      ),
    );

    // 1. 85 条消息达到 80 阈值：首次必须可入队且取最老 40 条（m0..m39），绝不跳过。
    final backlog = await seedConversation(
      isTemporary: false,
      messageCount: 85,
    );
    final batch1Provider = _ScriptedProvider((_) async => '{"operations":[]}');
    final batch1Consolidator = makeConsolidator(batch1Provider);
    final job1 = await batch1Consolidator.enqueueConversationIfEligible(
      backlog.convId,
      ignoreThreshold: false,
    );
    expect(job1, isNotNull);
    expect(job1!.messageIds, hasLength(40));
    await batch1Consolidator.drainQueue();
    final cp1 = await consolidation.getCheckpoint(backlog.convId);
    expect(cp1?.lastMessageId, job1.messageIds.last);
    final job2 = await batch1Consolidator.enqueueConversationIfEligible(
      backlog.convId,
      ignoreThreshold: true,
    );
    expect(job2, isNotNull);
    expect(job2!.messageIds, hasLength(40));
    expect(
      job2.messageIds.toSet().intersection(job1.messageIds.toSet()),
      isEmpty,
    );

    // 2. 合并删除用户已确认的次要条目时转待审批；且所有目标版本冻结、并发审批不覆盖彼此、作用域收紧后拒绝提交。
    final unconfirmedPrimary = await memories.add(
      content: '初步推断偏好',
      sourceType: MemorySourceType.consolidated,
    );
    final confirmedSecondary = await memories.add(
      content: '用户确认的架构偏好',
      sourceType: MemorySourceType.userExplicit,
      confirmedAt: DateTime.now(),
    );
    final reviewConv = await seedConversation(
      isTemporary: false,
      messageCount: 4,
    );
    final mergeAndCreateProvider = _ScriptedProvider((_) async {
      return jsonEncode({
        'operations': [
          {
            'kind': 'merge',
            'scopeType': 'global',
            'targetId': unconfirmedPrimary.id,
            'targetIds': [confirmedSecondary.id],
            'content': '合并后的架构偏好',
            'confidence': 0.85,
          },
          {
            'kind': 'create',
            'scopeType': 'global',
            'content': '并发批准测试条目 A',
            'confidence': 0.85,
          },
          {
            'kind': 'create',
            'scopeType': 'assistant',
            'content': '并发批准测试条目 B',
            'confidence': 0.85,
          },
        ],
      });
    });
    // reviewOnly 模式下三条候选全部进入待审批并冻结所有目标 revision。
    await personalization.save(
      const GlobalPersonalizationSettings(
        memoryWriteApproval: ToolPolicy.ask,
        dreaming: DreamingConfig(
          enabled: true,
          messageThreshold: 2,
          writePolicy: DreamingWritePolicy.reviewOnly,
        ),
      ),
    );
    final reviewConsolidator = makeConsolidator(mergeAndCreateProvider);
    final rJob = await reviewConsolidator.enqueueConversationIfEligible(
      reviewConv.convId,
      ignoreThreshold: true,
    );
    await reviewConsolidator.drainQueue();
    final awaiting = (await consolidation.getJob(rJob!.id))!;
    expect(awaiting.status, ConsolidationJobStatus.awaitingApproval);
    final mergeOp = awaiting.candidateOps.firstWhere(
      (o) => o.kind == ConsolidationCandidateOpKind.merge,
    );
    expect(mergeOp.expectedRevision, unconfirmedPrimary.revision);
    expect(
      mergeOp.expectedRevisions[confirmedSecondary.id],
      confirmedSecondary.revision,
    );

    // 审批期间用户修改次要条目后，批准合并必须因版本变化返回 false 且不删除次要条目。
    await memories.update(confirmedSecondary.id, content: '用户刚修改过次要条目');
    expect(
      await reviewConsolidator.approveCandidateOp(awaiting.id, mergeOp.id),
      isFalse,
    );
    expect(await memories.getById(confirmedSecondary.id), isNotNull);

    // 收紧写入范围为 assistantOnly 后，批准 global 候选必须抛出拒绝异常。
    final curSettings = await personalization.load();
    await personalization.save(
      curSettings.copyWith(memoryWriteScope: MemoryAccessScope.assistantOnly),
    );
    final globalCreateOp = awaiting.candidateOps.firstWhere(
      (o) => o.content == '并发批准测试条目 A',
    );
    await expectLater(
      reviewConsolidator.approveCandidateOp(awaiting.id, globalCreateOp.id),
      throwsA(anything),
    );

    // 恢复全局写入后，并发批准剩余两条候选，两者状态均应持久化且互不覆盖。
    await personalization.save(
      curSettings.copyWith(
        memoryWriteScope: MemoryAccessScope.assistantProjectAndGlobal,
      ),
    );
    final assistantCreateOp = awaiting.candidateOps.firstWhere(
      (o) => o.content == '并发批准测试条目 B',
    );
    final results = await Future.wait([
      reviewConsolidator.approveCandidateOp(awaiting.id, globalCreateOp.id),
      reviewConsolidator.approveCandidateOp(awaiting.id, assistantCreateOp.id),
    ]);
    expect(results, [true, true]);
    final finished = (await consolidation.getJob(awaiting.id))!;
    expect(finished.status, ConsolidationJobStatus.completed);
    expect(finished.pendingOps, isEmpty);

    // 自动写入模式下，合并含用户确认次要条目时仍转人工审批而不自动删除。
    await personalization.save(
      const GlobalPersonalizationSettings(
        memoryWriteApproval: ToolPolicy.allow,
        dreaming: DreamingConfig(
          enabled: true,
          messageThreshold: 2,
          writePolicy: DreamingWritePolicy.autoWrite,
        ),
      ),
    );
    final autoConv = await seedConversation(
      isTemporary: false,
      messageCount: 4,
    );
    final autoMergeProvider = _ScriptedProvider((_) async {
      return jsonEncode({
        'operations': [
          {
            'kind': 'merge',
            'scopeType': 'global',
            'targetId': unconfirmedPrimary.id,
            'targetIds': [confirmedSecondary.id],
            'content': '不应自动提交的合并',
            'confidence': 0.85,
          },
        ],
      });
    });
    final autoConsolidator = makeConsolidator(autoMergeProvider);
    final autoJob = await autoConsolidator.enqueueConversationIfEligible(
      autoConv.convId,
      ignoreThreshold: true,
    );
    await autoConsolidator.drainQueue();
    final autoState = (await consolidation.getJob(autoJob!.id))!;
    expect(autoState.status, ConsolidationJobStatus.awaitingApproval);
    expect(await memories.getById(confirmedSecondary.id), isNotNull);
  });

  test('发送前实时复核、AgentRun.inputMessageId 跨商校验、高置信破坏性确认记忆保护与未完成流拒绝提交', () async {
    // 1. 发送前凭据解析期间关闭跨服务商授权，不得调用 streamChat。
    await personalization.save(
      const GlobalPersonalizationSettings(
        memoryWriteApproval: ToolPolicy.allow,
        dreaming: DreamingConfig(
          enabled: true,
          modelSelection: ModelSelection(
            profileId: 'p-other',
            modelId: 'other-mini',
          ),
          allowCrossProvider: true,
          messageThreshold: 2,
          writePolicy: DreamingWritePolicy.autoWrite,
        ),
      ),
    );
    final preSendConv = await seedConversation(
      isTemporary: false,
      messageCount: 4,
    );
    final preSendProvider = _ScriptedProvider((_) async => '{"operations":[]}');
    final hookedResolver = _HookedCredentialResolver(keys, (_) async {
      final cur = await personalization.load();
      await personalization.save(
        cur.copyWith(
          dreaming: cur.dreaming.copyWith(allowCrossProvider: false),
        ),
      );
    });
    final preSendConsolidator = MemoryConsolidator(
      conversations: conversations,
      assistants: assistants,
      memories: memories,
      personalization: personalization,
      consolidation: consolidation,
      requests: requests,
      runs: AgentRunRepository(db),
      profiles: profiles,
      keys: keys,
      credentials: hookedResolver,
      buildProvider: (_, _) => preSendProvider,
    );
    final preSendJob = await preSendConsolidator.enqueueConversationIfEligible(
      preSendConv.convId,
      ignoreThreshold: true,
    );
    await preSendConsolidator.drainQueue();
    expect(preSendProvider.requests, isEmpty);
    expect(
      (await consolidation.getJob(preSendJob!.id))?.status,
      ConsolidationJobStatus.cancelled,
    );

    // 2. 批次末尾用户消息无 runId 但有 AgentRun(inputMessageId -> p-other)，未授权跨商时必须拦截。
    await personalization.save(
      const GlobalPersonalizationSettings(
        memoryWriteApproval: ToolPolicy.allow,
        dreaming: DreamingConfig(
          enabled: true,
          allowCrossProvider: false,
          messageThreshold: 2,
          writePolicy: DreamingWritePolicy.autoWrite,
        ),
      ),
    );
    final runRepo = AgentRunRepository(db);
    final switchConv = await conversations.createConversation(
      title: '切商末尾失败会话',
      assistantId: 'a1',
    );
    final u1 = await appendText(switchConv.id, '第一轮发给 p-main');
    final a1 = await appendText(
      switchConv.id,
      'p-main 回复',
      role: ChatRole.assistant,
      parentId: u1,
    );
    await runRepo.create(
      AgentRun(
        id: 'run-p-main',
        conversationId: switchConv.id,
        assistantId: 'a1',
        inputMessageId: u1,
        configuration: const RunConfiguration(
          connection: RunConnection(
            profileId: 'p-main',
            protocol: 'openaiCompletions',
            baseUrl: 'https://primary.example/v1',
            requiresKey: false,
          ),
          modelSelection: ModelSelection(
            profileId: 'p-main',
            modelId: 'chat-main',
          ),
          systemPrompt: '',
        ),
        createdAt: DateTime(2026, 6, 1, 10),
      ),
    );
    await requests.prepare(
      ModelRequestRecord(
        id: 'req-p-main',
        conversationId: switchConv.id,
        runId: 'run-p-main',
        assistantMessageId: a1,
        purpose: ModelRequestPurpose.chat,
        status: ModelRequestStatus.completed,
        profileId: 'p-main',
        protocol: ApiProtocol.openaiCompletions.name,
        requestedModelId: 'chat-main',
        createdAt: DateTime(2026, 6, 1, 10),
      ),
    );
    final u2 = await appendText(
      switchConv.id,
      '第二轮切到 p-other 后发送的用户消息（回复失败未落库）',
      parentId: a1,
    );
    await runRepo.create(
      AgentRun(
        id: 'run-p-other',
        conversationId: switchConv.id,
        assistantId: 'a1',
        inputMessageId: u2,
        configuration: const RunConfiguration(
          connection: RunConnection(
            profileId: 'p-other',
            protocol: 'openaiCompletions',
            baseUrl: 'https://other.example/v1',
            requiresKey: false,
          ),
          modelSelection: ModelSelection(
            profileId: 'p-other',
            modelId: 'other-mini',
          ),
          systemPrompt: '',
        ),
        createdAt: DateTime(2026, 6, 1, 10, 5),
      ),
    );
    final switchProvider = _ScriptedProvider((_) async => '{"operations":[]}');
    final switchConsolidator = makeConsolidator(switchProvider);
    final switchJob = await switchConsolidator.enqueueConversationIfEligible(
      switchConv.id,
      ignoreThreshold: true,
    );
    await switchConsolidator.drainQueue();
    expect(switchProvider.requests, isEmpty);
    expect(
      (await consolidation.getJob(switchJob!.id))?.status,
      ConsolidationJobStatus.failed,
    );

    // 3. 即使模型自报 confidence=0.99，对用户已确认记忆的 replace/disable/merge 仍须转人工审批。
    final confirmedEntry = await memories.add(
      content: '用户确认的核心规范',
      sourceType: MemorySourceType.userExplicit,
      confirmedAt: DateTime.now(),
    );
    final unconfirmedPrimary = await memories.add(
      content: '待合并草稿',
      sourceType: MemorySourceType.consolidated,
    );
    final confConv = await seedConversation(
      isTemporary: false,
      messageCount: 4,
    );
    final highConfProvider = _ScriptedProvider((_) async {
      return jsonEncode({
        'operations': [
          {
            'kind': 'merge',
            'scopeType': 'global',
            'targetId': unconfirmedPrimary.id,
            'targetIds': [confirmedEntry.id],
            'content': '模型高置信合并结果',
            'confidence': 0.99,
          },
          {
            'kind': 'disable',
            'scopeType': 'global',
            'targetId': confirmedEntry.id,
            'confidence': 1.0,
          },
        ],
      });
    });
    final highConfConsolidator = makeConsolidator(highConfProvider);
    final highConfJob = await highConfConsolidator
        .enqueueConversationIfEligible(confConv.convId, ignoreThreshold: true);
    await highConfConsolidator.drainQueue();
    final highConfState = (await consolidation.getJob(highConfJob!.id))!;
    expect(highConfState.status, ConsolidationJobStatus.awaitingApproval);
    expect(highConfState.pendingOps, hasLength(2));
    expect((await memories.getById(confirmedEntry.id))?.enabled, isTrue);

    // 4. ResponseEnd(complete: false) 即使正文是合法 JSON，也必须视为未完成并保留重试（不推进检查点）。
    final incompleteConv = await seedConversation(
      isTemporary: false,
      messageCount: 4,
    );
    final incompleteProvider = _ScriptedProvider(
      (_) async => jsonEncode({
        'operations': [
          {'kind': 'create', 'scopeType': 'global', 'content': '不应因未完成流落库的记忆'},
        ],
      }),
      complete: false,
    );
    final incompleteConsolidator = makeConsolidator(incompleteProvider);
    final incJob = await incompleteConsolidator.enqueueConversationIfEligible(
      incompleteConv.convId,
      ignoreThreshold: true,
    );
    await incompleteConsolidator.drainQueue();
    expect(
      (await consolidation.getJob(incJob!.id))?.status,
      ConsolidationJobStatus.failed,
    );
    expect(await consolidation.getCheckpoint(incompleteConv.convId), isNull);
    expect(
      (await memories.listAll()).where((m) => m.content.contains('不应因未完成流落库')),
      isEmpty,
    );
  });

  test('同会话串行领取并裁剪重叠消息、批准合并原子提交不自失效、分支切换取消重排、调度器保留唤醒与待审批不截断', () async {
    await personalization.save(
      const GlobalPersonalizationSettings(
        memoryWriteApproval: ToolPolicy.allow,
        dreaming: DreamingConfig(
          enabled: true,
          messageThreshold: 2,
          writePolicy: DreamingWritePolicy.autoWrite,
        ),
      ),
    );

    // 1. 同会话串行领取 + 裁剪已处理重叠消息，避免重复发送与重复累加检查点数量。
    final overlapConv = await seedConversation(
      isTemporary: false,
      messageCount: 4,
    );
    final gate1 = Completer<void>();
    final seenPrompts = <String>[];
    final overlapProvider = _ScriptedProvider((req) async {
      seenPrompts.add((req.messages.single.parts.single as ResolvedText).text);
      if (seenPrompts.length == 1) {
        await gate1.future;
      }
      return '{"operations":[]}';
    });
    final overlapConsolidator = makeConsolidator(overlapProvider);
    final job1 = (await overlapConsolidator.enqueueConversationIfEligible(
      overlapConv.convId,
      ignoreThreshold: true,
    ))!;
    final run1Future = overlapConsolidator.runJob(job1.id);
    await Future<void>.delayed(const Duration(milliseconds: 25));

    // job1 运行期间追加 2 条新消息并入队 job2（此时检查点尚未推进，job2 包含重叠消息）。
    final m5 = await appendText(
      overlapConv.convId,
      '增量新消息五：独立主题A',
      parentId: overlapConv.lastMessageId,
    );
    await appendText(
      overlapConv.convId,
      '增量新消息六：独立主题B',
      role: ChatRole.assistant,
      parentId: m5,
    );
    final job2 = (await overlapConsolidator.enqueueConversationIfEligible(
      overlapConv.convId,
      ignoreThreshold: true,
    ))!;
    expect(job2.id, isNot(job1.id));
    expect(job2.messageIds.length, 6);

    // job1 运行中，同一会话的 job2 不可被并发领取。
    expect(await overlapConsolidator.runJob(job2.id), isNull);

    gate1.complete();
    await run1Future;
    final cpAfter1 = (await consolidation.getCheckpoint(overlapConv.convId))!;
    expect(cpAfter1.messageCount, 4);

    // job1 完成后再执行 job2：应裁掉前 4 条已处理消息，只发送新增的 2 条，且总计 messageCount == 6。
    final res2 = await overlapConsolidator.runJob(job2.id);
    expect(res2?.status, ConsolidationJobStatus.completed);
    expect(seenPrompts, hasLength(2));
    expect(seenPrompts[1], contains('增量新消息五'));
    expect(seenPrompts[1], isNot(contains('对话消息 #0')));
    final cpAfter2 = (await consolidation.getCheckpoint(overlapConv.convId))!;
    expect(cpAfter2.messageCount, 6);

    // 2. 批准含次要条目的待审合并：原子提交合并与审批决定，不自我失效，同时失效其他任务中的冲突候选。
    final mergePrimary = await memories.add(
      content: '待合并主条目',
      sourceType: MemorySourceType.consolidated,
    );
    final mergeSecondary = await memories.add(
      content: '待合并次要条目',
      sourceType: MemorySourceType.userExplicit,
      confirmedAt: DateTime.now(),
    );
    await personalization.save(
      const GlobalPersonalizationSettings(
        memoryWriteApproval: ToolPolicy.ask,
        dreaming: DreamingConfig(
          enabled: true,
          messageThreshold: 2,
          writePolicy: DreamingWritePolicy.reviewOnly,
        ),
      ),
    );
    final mergeConv = await seedConversation(
      isTemporary: false,
      messageCount: 4,
    );
    final mergeProvider = _ScriptedProvider(
      (_) async => jsonEncode({
        'operations': [
          {
            'kind': 'merge',
            'scopeType': 'global',
            'targetId': mergePrimary.id,
            'targetIds': [mergeSecondary.id],
            'content': '原子批准后的合并正文',
            'confidence': 0.9,
          },
        ],
      }),
    );
    final mergeConsolidator = makeConsolidator(mergeProvider);
    final mergeJob = (await mergeConsolidator.enqueueConversationIfEligible(
      mergeConv.convId,
      ignoreThreshold: true,
    ))!;
    await mergeConsolidator.drainQueue();
    final pendingMergeJob = (await consolidation.getJob(mergeJob.id))!;
    expect(pendingMergeJob.status, ConsolidationJobStatus.awaitingApproval);

    // 另存一条引用同一 mergeSecondary 的其他待审批任务，核验它会被正确失效而当前任务标为 approved=true。
    final siblingJob = MemoryConsolidationJob(
      id: 'job-sibling-conflict',
      idempotencyKey: 'sibling-key',
      conversationId: mergeConv.convId,
      sourceVersionHash: 'vh-sib',
      status: ConsolidationJobStatus.awaitingApproval,
      candidateOps: [
        ConsolidationCandidateOp(
          id: 'op-sib',
          kind: ConsolidationCandidateOpKind.update,
          scopeType: MemoryScopeType.global,
          targetId: mergeSecondary.id,
          content: '冲突更新',
        ),
      ],
      createdAt: DateTime.now().subtract(const Duration(minutes: 1)),
    );
    await consolidation.enqueueIfAbsent(siblingJob);

    final mergeOpId = pendingMergeJob.pendingOps.single.id;
    final approvedOk = await mergeConsolidator.approveCandidateOp(
      pendingMergeJob.id,
      mergeOpId,
    );
    expect(approvedOk, isTrue);
    expect(await memories.getById(mergeSecondary.id), isNull);
    expect((await memories.getById(mergePrimary.id))?.content, '原子批准后的合并正文');
    final afterApprove = (await consolidation.getJob(pendingMergeJob.id))!;
    expect(afterApprove.status, ConsolidationJobStatus.completed);
    expect(afterApprove.candidateOps.single.approved, isTrue);
    final afterSibling = (await consolidation.getJob(siblingJob.id))!;
    expect(afterSibling.status, ConsolidationJobStatus.cancelled);
    expect(afterSibling.candidateOps.single.approved, isFalse);

    // 3. 整理期间用户切换活跃分支：不提交旧分支记忆、不推进检查点到旧分支，并重新排队新分支。
    await personalization.save(
      const GlobalPersonalizationSettings(
        memoryWriteApproval: ToolPolicy.allow,
        dreaming: DreamingConfig(
          enabled: true,
          messageThreshold: 2,
          writePolicy: DreamingWritePolicy.autoWrite,
        ),
      ),
    );
    final branchConv = await conversations.createConversation(
      title: '分支变更会话',
      assistantId: 'a1',
      modelSelectionOverride: const ModelSelection(
        profileId: 'p-main',
        modelId: 'chat-main',
      ),
    );
    final rootId = await appendText(branchConv.id, '共同根节点');
    final oldLeaf = await appendText(
      branchConv.id,
      '旧分支内容：随后会被切走',
      role: ChatRole.assistant,
      parentId: rootId,
    );
    final branchProvider = _ScriptedProvider((_) async {
      final newLeaf = await appendText(
        branchConv.id,
        '新分支内容：真正保留的结论',
        role: ChatRole.assistant,
        parentId: rootId,
      );
      await conversations.setCurrentMessage(branchConv.id, newLeaf);
      return jsonEncode({
        'operations': [
          {'kind': 'create', 'scopeType': 'global', 'content': '来自旧分支不应落库的记忆'},
        ],
      });
    });
    final branchConsolidator = makeConsolidator(branchProvider);
    final oldBranchJob = (await branchConsolidator
        .enqueueConversationIfEligible(branchConv.id, ignoreThreshold: true))!;
    await branchConsolidator.runJob(oldBranchJob.id);
    expect(
      (await consolidation.getJob(oldBranchJob.id))?.status,
      ConsolidationJobStatus.cancelled,
    );
    expect(await consolidation.getCheckpoint(branchConv.id), isNull);
    expect(
      (await memories.listAll()).where((m) => m.content.contains('来自旧分支')),
      isEmpty,
    );
    final queuedAfterSwitch = await consolidation.listQueuedJobs(limit: 10);
    expect(
      queuedAfterSwitch.any(
        (j) =>
            j.conversationId == branchConv.id &&
            !j.messageIds.contains(oldLeaf),
      ),
      isTrue,
    );

    // 4. DreamingScheduler 运行期间收到另一会话的唤醒请求不得丢失。
    // 先清空剩余 queued 任务，并用满足最小阈值（5 条）的会话触发实时唤醒。
    await consolidation.cancelPendingJobs(reason: '清理');
    final convA = await seedConversation(isTemporary: false, messageCount: 6);
    final convB = await seedConversation(isTemporary: false, messageCount: 6);
    final gateA = Completer<void>();
    final startedA = Completer<void>();
    final handledCount = <int>[];
    final schedProvider = _ScriptedProvider((req) async {
      handledCount.add(handledCount.length + 1);
      if (handledCount.length == 1) {
        startedA.complete();
        await gateA.future;
      }
      return '{"operations":[]}';
    });
    final schedConsolidator = makeConsolidator(schedProvider);
    final scheduler = DreamingScheduler(
      consolidator: schedConsolidator,
      personalization: personalization,
      consolidation: consolidation,
      conversations: conversations,
    );
    addTearDown(scheduler.dispose);
    await scheduler.notifyTurnCompleted(convA.convId);
    await startedA.future;
    await scheduler.notifyTurnCompleted(convB.convId);
    gateA.complete();
    // 等待两轮队列消费完成。
    for (var i = 0; i < 40 && handledCount.length < 2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(handledCount, hasLength(2));

    // 5. 待审批任务流按状态查询，不因后续新增 35 条已完成任务而被截断。
    final oldPending = MemoryConsolidationJob(
      id: 'old-pending-job',
      idempotencyKey: 'old-pending-key',
      conversationId: convA.convId,
      sourceVersionHash: 'vh-old',
      status: ConsolidationJobStatus.awaitingApproval,
      candidateOps: const [
        ConsolidationCandidateOp(
          id: 'op-old-pending',
          kind: ConsolidationCandidateOpKind.create,
          scopeType: MemoryScopeType.global,
          content: '不应被最近 30 条截断的待审批记忆',
        ),
      ],
      createdAt: DateTime(2026, 1, 1),
    );
    await consolidation.enqueueIfAbsent(oldPending);
    for (var i = 0; i < 35; i++) {
      await consolidation.enqueueIfAbsent(
        MemoryConsolidationJob(
          id: 'recent-done-$i',
          idempotencyKey: 'recent-done-key-$i',
          conversationId: convB.convId,
          sourceVersionHash: 'vh-$i',
          status: ConsolidationJobStatus.completed,
          createdAt: DateTime(2026, 6, 1).add(Duration(minutes: i)),
        ),
      );
    }
    final recent30 = await consolidation.watchRecentJobs(limit: 30).first;
    expect(recent30.any((j) => j.id == oldPending.id), isFalse);
    final awaitingAll = await consolidation.watchAwaitingApprovalJobs().first;
    expect(awaitingAll.any((j) => j.id == oldPending.id), isTrue);
  });

  test('已取消后重开自动整理不复活迟到提交，审批前复核来源分支，confirmBeforeUpdate 独立于 allow、autoUpdate 在 ask 下零审批常规提交且按执行日计费', () async {
    // 1. 请求进行中被取消（关闭自动整理），随后重新开启自动整理：迟到响应不得写库、不得推进检查点、不得覆盖 cancelled。
    await personalization.save(
      const GlobalPersonalizationSettings(
        memoryWriteApproval: ToolPolicy.allow,
        dreaming: DreamingConfig(
          enabled: true,
          messageThreshold: 2,
          writePolicy: DreamingWritePolicy.autoWrite,
        ),
      ),
    );
    final cancelConv = await seedConversation(
      isTemporary: false,
      messageCount: 3,
    );
    final cancelMsgIds = [
      for (final m in (await conversations.getThread(
        cancelConv.convId,
      ))!.branch)
        m.id,
    ];
    final started = Completer<void>();
    final release = Completer<void>();
    final slowProvider = _ScriptedProvider((_) async {
      started.complete();
      await release.future;
      return jsonEncode({
        'operations': [
          {
            'kind': 'create',
            'scopeType': 'global',
            'content': '已取消任务的迟到记忆不应落库',
            'sourceMessageIds': cancelMsgIds,
          },
        ],
      });
    });
    final cancelConsolidator = makeConsolidator(slowProvider);
    final cancelJob = (await cancelConsolidator.enqueueConversationIfEligible(
      cancelConv.convId,
      ignoreThreshold: true,
    ))!;
    final runFuture = cancelConsolidator.runJob(cancelJob.id);
    await started.future;

    // 模拟关闭自动整理触发取消，再迅速重新开启自动整理。
    await personalization.save(
      const GlobalPersonalizationSettings(
        memoryWriteApproval: ToolPolicy.allow,
        dreaming: DreamingConfig(
          enabled: false,
          messageThreshold: 2,
          writePolicy: DreamingWritePolicy.autoWrite,
        ),
      ),
    );
    await consolidation.cancelPendingJobs(reason: '已关闭自动整理');
    await personalization.save(
      const GlobalPersonalizationSettings(
        memoryWriteApproval: ToolPolicy.allow,
        dreaming: DreamingConfig(
          enabled: true,
          messageThreshold: 2,
          writePolicy: DreamingWritePolicy.autoWrite,
        ),
      ),
    );
    release.complete();
    final settledCancelled = await runFuture;
    expect(settledCancelled?.status, ConsolidationJobStatus.cancelled);
    expect(
      (await consolidation.getJob(cancelJob.id))?.status,
      ConsolidationJobStatus.cancelled,
    );
    expect(await consolidation.getCheckpoint(cancelConv.convId), isNull);
    expect(
      (await memories.listAll()).where((m) => m.content.contains('已取消任务的迟到记忆')),
      isEmpty,
    );

    // 2a. v27 中 confirmBeforeUpdate 无论主会话 allow 还是 ask，所有候选均进入待审批，绝不自动提交。
    for (final mainApproval in [ToolPolicy.allow, ToolPolicy.ask]) {
      await personalization.save(
        GlobalPersonalizationSettings(
          memoryWriteApproval: mainApproval,
          dreaming: const DreamingConfig(
            updateMode: MemoryUpdateMode.confirmBeforeUpdate,
            messageThreshold: 2,
            writePolicy: DreamingWritePolicy.approvalRequired,
          ),
        ),
      );
      final confirmConv = await seedConversation(
        isTemporary: false,
        messageCount: 3,
      );
      final confirmMsgIds = [
        for (final m in (await conversations.getThread(
          confirmConv.convId,
        ))!.branch)
          m.id,
      ];
      final marker = 'confirmBeforeUpdate-${mainApproval.name}-不应自动提交';
      final confirmProvider = _ScriptedProvider(
        (_) async => jsonEncode({
          'operations': [
            {
              'kind': 'create',
              'scopeType': 'global',
              'content': marker,
              'sourceMessageIds': [confirmMsgIds.first],
            },
          ],
        }),
      );
      final confirmConsolidator = makeConsolidator(confirmProvider);
      final confirmJob = (await confirmConsolidator
          .enqueueConversationIfEligible(
            confirmConv.convId,
            ignoreThreshold: true,
          ))!;
      final confirmResult = (await confirmConsolidator.runJob(confirmJob.id))!;
      expect(confirmResult.status, ConsolidationJobStatus.awaitingApproval);
      expect(confirmResult.pendingOps, hasLength(1));
      expect(
        (await memories.listAll()).any((m) => m.content == marker),
        isFalse,
      );
    }

    // 2b. updateMode: autoUpdate 搭配主会话 ask：常规整理零审批自动提交，仅受保护条目（locked / isUserConfirmed / legacyConfirmationUnknown）留待处理。
    await personalization.save(
      const GlobalPersonalizationSettings(
        memoryWriteApproval: ToolPolicy.ask,
        dreaming: DreamingConfig(
          updateMode: MemoryUpdateMode.autoUpdate,
          messageThreshold: 2,
        ),
      ),
    );
    final confirmedEntry = await memories.add(
      content: '用户确认的核心习惯：提交前跑完整检查',
      sourceType: MemorySourceType.userEdited,
      confirmedAt: DateTime.now(),
    );
    final lockedEntry = await memories.add(
      content: '锁定保护规范：不可由后台自动改写',
      sourceType: MemorySourceType.consolidated,
      locked: true,
      actor: 'dreaming',
    );
    final legacySeed = await memories.add(
      content: '旧版来源不明保护事实',
      sourceType: MemorySourceType.modelExplicitTool,
      confirmedAt: DateTime(2026, 1, 10),
      actor: 'mainModel',
    );
    await (db.update(
      db.memoryEntries,
    )..where((t) => t.id.equals(legacySeed.id))).write(
      const MemoryEntriesCompanion(legacyConfirmationUnknown: Value(true)),
    );
    final legacyUnknownEntry = (await memories.getById(legacySeed.id))!;
    expect(legacyUnknownEntry.isUserConfirmed, isFalse);
    expect(legacyUnknownEntry.legacyConfirmationUnknown, isTrue);

    final policyConv = await seedConversation(
      isTemporary: false,
      messageCount: 3,
    );
    final policyMsgIds = [
      for (final m in (await conversations.getThread(
        policyConv.convId,
      ))!.branch)
        m.id,
    ];
    final policyProvider = _ScriptedProvider(
      (_) async => jsonEncode({
        'operations': [
          {
            'kind': 'create',
            'scopeType': 'global',
            'content': 'autoUpdate 在 ask 策略下零审批自动提交的新记忆',
            'sourceMessageIds': [policyMsgIds.first],
          },
          {
            'kind': 'replace',
            'scopeType': 'global',
            'targetId': confirmedEntry.id,
            'expectedRevision': confirmedEntry.revision,
            'content': '尝试修改用户已确认记忆',
            'sourceMessageIds': [policyMsgIds.last],
          },
          {
            'kind': 'update',
            'scopeType': 'global',
            'targetId': lockedEntry.id,
            'expectedRevision': lockedEntry.revision,
            'content': '尝试修改锁定记忆',
            'sourceMessageIds': [policyMsgIds.last],
          },
          {
            'kind': 'update',
            'scopeType': 'global',
            'targetId': legacyUnknownEntry.id,
            'expectedRevision': legacyUnknownEntry.revision,
            'content': '尝试修改旧不明来源保护记忆',
            'sourceMessageIds': [policyMsgIds.last],
          },
        ],
      }),
    );
    final policyConsolidator = makeConsolidator(policyProvider);
    final policyJob = (await policyConsolidator.enqueueConversationIfEligible(
      policyConv.convId,
      ignoreThreshold: true,
    ))!;
    final policyResult = (await policyConsolidator.runJob(policyJob.id))!;
    expect(policyResult.status, ConsolidationJobStatus.awaitingApproval);
    final autoCommitted = (await memories.listAll())
        .where((m) => m.content == 'autoUpdate 在 ask 策略下零审批自动提交的新记忆')
        .toList();
    expect(autoCommitted, hasLength(1));
    expect(autoCommitted.single.confirmedAt, isNull);
    expect(autoCommitted.single.isUserConfirmed, isFalse);
    expect(policyResult.pendingOps, hasLength(3));
    expect(policyResult.pendingOps.map((op) => op.targetId).toSet(), {
      confirmedEntry.id,
      lockedEntry.id,
      legacyUnknownEntry.id,
    });

    // 3. 候选生成后用户切换到兄弟分支，approveCandidateOp 必须拒绝已失效候选并标记为 expired。
    await conversations.setCurrentMessage(
      policyConv.convId,
      policyMsgIds.first,
    );
    final altLeaf = await appendText(
      policyConv.convId,
      '改写后的新分支回复',
      role: ChatRole.assistant,
      parentId: policyMsgIds.first,
    );
    await conversations.setCurrentMessage(policyConv.convId, altLeaf);

    for (final op in policyResult.pendingOps) {
      final approvedStale = await policyConsolidator.approveCandidateOp(
        policyJob.id,
        op.id,
      );
      expect(approvedStale, isFalse);
    }
    expect(
      (await memories.getById(confirmedEntry.id))?.content,
      '用户确认的核心习惯：提交前跑完整检查',
    );
    expect(
      (await memories.getById(lockedEntry.id))?.content,
      '锁定保护规范：不可由后台自动改写',
    );
    expect(
      (await memories.getById(legacyUnknownEntry.id))?.content,
      '旧版来源不明保护事实',
    );
    final refreshedPolicyJob = (await consolidation.getJob(policyJob.id))!;
    expect(refreshedPolicyJob.pendingOps, isEmpty);
    expect(
      refreshedPolicyJob.candidateOps
          .where((o) => o.targetId == confirmedEntry.id)
          .single
          .effectiveStatus,
      CandidateOpResolutionStatus.expired,
    );

    // 4. 昨晚入队、今天执行的任务必须计入今日用量；昨天执行、今天审批完成的任务仍归属昨天。
    final today = DateTime(2026, 12, 18, 10, 0);
    final yesterday = DateTime(2026, 12, 17, 23, 30);
    await consolidation.enqueueIfAbsent(
      MemoryConsolidationJob(
        id: 'queued-yesterday-ran-today',
        idempotencyKey: 'qy-rt',
        conversationId: policyConv.convId,
        sourceVersionHash: 'vh-qy-rt',
        status: ConsolidationJobStatus.completed,
        usage: const TokenUsage(promptTokens: 1200, outputTokens: 300),
        estimatedCostUsd: 0.12,
        createdAt: yesterday,
        startedAt: today.subtract(const Duration(minutes: 30)),
        finishedAt: today.subtract(const Duration(minutes: 29)),
      ),
    );
    await consolidation.enqueueIfAbsent(
      MemoryConsolidationJob(
        id: 'ran-yesterday-approved-today',
        idempotencyKey: 'ry-at',
        conversationId: policyConv.convId,
        sourceVersionHash: 'vh-ry-at',
        status: ConsolidationJobStatus.completed,
        usage: const TokenUsage(promptTokens: 5000, outputTokens: 1000),
        estimatedCostUsd: 0.99,
        createdAt: yesterday.subtract(const Duration(hours: 2)),
        startedAt: yesterday,
        finishedAt: today.subtract(const Duration(minutes: 5)),
      ),
    );
    final stats = await consolidation.loadStats(now: today);
    expect(stats.todayPromptTokens, greaterThanOrEqualTo(1200));
    expect(stats.todayPromptTokens, lessThan(5000));
    expect(stats.todayEstimatedCostUsd, greaterThanOrEqualTo(0.12));
    expect(stats.todayEstimatedCostUsd, lessThan(0.99));
  });

  test('ProviderError 与意外异常保留脱敏后的真实失败原因，不再吞成泛化提示', () async {
    final secretProfile = await profiles.createProfile(
      name: '带密钥测试商',
      baseUrl: 'https://api.example.invalid/v1',
      protocol: ApiProtocol.openaiCompletions,
      defaultModel: 'm-err',
      models: const [
        ProfileModel(
          id: 'm-err',
          enabled: true,
          maxOutputTokens: 1024,
          extraBody: {'custom_flag': true},
        ),
      ],
    );
    await keys.write(secretProfile.id, 'sk-super-secret-key-999');
    await personalization.save(
      GlobalPersonalizationSettings(
        memoryWriteApproval: ToolPolicy.allow,
        dreaming: DreamingConfig(
          enabled: true,
          messageThreshold: 2,
          writePolicy: DreamingWritePolicy.autoWrite,
          allowCrossProvider: true,
          modelSelection: ModelSelection(
            profileId: secretProfile.id,
            modelId: 'm-err',
          ),
        ),
      ),
    );

    // 1. streamChat 直接抛出 ProviderError：保留分类提示与脱敏后的上游报错，并透传 extraBody / maxOutputTokens
    final capturedRequests = <ChatRequest>[];
    final conv1 = await seedConversation(isTemporary: false, messageCount: 2);
    final providerErr = _ScriptedProvider((req) async {
      capturedRequests.add(req);
      throw const ProviderError(
        ProviderErrorCategory.invalidRequest,
        'HTTP 400: unsupported parameter reasoning_effort with sk-super-secret-key-999',
      );
    });
    final c1 = makeConsolidator(providerErr);
    final j1 = (await c1.enqueueConversationIfEligible(
      conv1.convId,
      ignoreThreshold: true,
    ))!;
    final r1 = (await c1.runJob(j1.id))!;
    expect(r1.status, ConsolidationJobStatus.failed);
    expect(r1.errorMessage, contains('请求参数不被接受'));
    expect(r1.errorMessage, contains('HTTP 400: unsupported parameter'));
    expect(r1.errorMessage, isNot(contains('sk-super-secret-key-999')));
    expect(r1.errorMessage, isNot('自动整理请求失败'));
    expect(capturedRequests.single.maxOutputTokens, 1024);
    expect(capturedRequests.single.extraBody, const {'custom_flag': true});

    // 2. 非 Failure / 非 ProviderError 异常保留异常类型与脱敏详情
    final conv2 = await seedConversation(isTemporary: false, messageCount: 2);
    final stateErrProvider = _ScriptedProvider((_) async {
      throw StateError('decoder boom with sk-super-secret-key-999');
    });
    final c2 = makeConsolidator(stateErrProvider);
    final j2 = (await c2.enqueueConversationIfEligible(
      conv2.convId,
      ignoreThreshold: true,
    ))!;
    final r2 = (await c2.runJob(j2.id))!;
    expect(r2.status, ConsolidationJobStatus.failed);
    expect(r2.errorMessage, contains('StateError'));
    expect(r2.errorMessage, contains('decoder boom'));
    expect(r2.errorMessage, isNot(contains('sk-super-secret-key-999')));
  });

  test(
    '后台三档模式组合主会话 allow/ask/deny 与独立写禁令 memoryWriteDisabled，并保持助手收紧与旧待审不自提交',
    () async {
      // 1. memoryWriteDisabled: false 时，3 种后台模式 × 3 种主会话审批策略完整矩阵。
      for (final mode in MemoryUpdateMode.values) {
        for (final approval in [
          ToolPolicy.allow,
          ToolPolicy.ask,
          ToolPolicy.deny,
        ]) {
          await personalization.save(
            GlobalPersonalizationSettings(
              memoryWriteDisabled: false,
              memoryWriteApproval: approval,
              dreaming: DreamingConfig(updateMode: mode, messageThreshold: 2),
            ),
          );
          final seeded = await seedConversation(
            isTemporary: false,
            messageCount: 3,
          );
          final content = 'matrix-${mode.name}-${approval.name}';
          final provider = _ScriptedProvider(
            (_) async => jsonEncode({
              'operations': [
                {
                  'kind': 'create',
                  'scopeType': 'global',
                  'content': content,
                  'reason': '矩阵测试',
                },
              ],
            }),
          );
          final consolidator = makeConsolidator(provider);
          final job = await consolidator.enqueueConversationIfEligible(
            seeded.convId,
            ignoreThreshold: true,
          );
          if (mode == MemoryUpdateMode.explicitOnly) {
            expect(job, isNull, reason: 'explicitOnly + $approval 不得触发后台整理');
            expect(provider.requests, isEmpty);
            continue;
          }
          expect(job, isNotNull, reason: '$mode + $approval 应正常入队');
          final res = (await consolidator.runJob(job!.id))!;
          if (mode == MemoryUpdateMode.confirmBeforeUpdate) {
            expect(
              res.status,
              ConsolidationJobStatus.awaitingApproval,
              reason: 'confirmBeforeUpdate + $approval 必须进入待审批',
            );
            expect(res.pendingOps, hasLength(1));
            expect(
              (await memories.listAll()).any((m) => m.content == content),
              isFalse,
            );
          } else {
            expect(
              res.status,
              ConsolidationJobStatus.completed,
              reason: 'autoUpdate + $approval 常规新增应零审批自动提交',
            );
            expect(res.pendingOps, isEmpty);
            final saved = (await memories.listAll()).singleWhere(
              (m) => m.content == content,
            );
            expect(saved.confirmedAt, isNull);
            expect(saved.isUserConfirmed, isFalse);
          }
        }
      }

      // 2. 独立全局写禁令 memoryWriteDisabled: true：无论何种模式与主会话 allow，均不可入队且阻止审批提交。
      final existingPending =
          (await consolidation.listAwaitingApprovalJobs()).first;
      for (final mode in MemoryUpdateMode.values) {
        await personalization.save(
          GlobalPersonalizationSettings(
            memoryWriteDisabled: true,
            memoryWriteApproval: ToolPolicy.allow,
            dreaming: DreamingConfig(updateMode: mode, messageThreshold: 2),
          ),
        );
        final seeded = await seedConversation(
          isTemporary: false,
          messageCount: 3,
        );
        final provider = _ScriptedProvider((_) async => '{"operations":[]}');
        final consolidator = makeConsolidator(provider);
        expect(
          await consolidator.enqueueConversationIfEligible(
            seeded.convId,
            ignoreThreshold: true,
          ),
          isNull,
          reason: 'memoryWriteDisabled=true 时 $mode 必须禁止入队',
        );
        await expectLater(
          consolidator.approveCandidateOp(
            existingPending.id,
            existingPending.pendingOps.first.id,
          ),
          throwsA(isA<OperationFailure>()),
        );
      }

      // 3. 助手级写禁令与旧助手保守继承：全局 allow + autoUpdate 下仍受助手收紧约束，且旧待审不随模式切换自动提交。
      await personalization.save(
        const GlobalPersonalizationSettings(
          memoryWriteDisabled: false,
          memoryWriteApproval: ToolPolicy.allow,
          dreaming: DreamingConfig(
            updateMode: MemoryUpdateMode.autoUpdate,
            messageThreshold: 2,
          ),
        ),
      );
      // 切换为 autoUpdate 后，此前遗留的 awaitingApproval 任务仍保持待审。
      expect(
        (await consolidation.getJob(existingPending.id))?.status,
        ConsolidationJobStatus.awaitingApproval,
      );

      await assistants.save(
        Assistant(
          id: 'a-legacy-ask',
          name: '旧版未迁移策略助手',
          systemPrompt: '',
          memoryScope: MemoryScope.assistantAndGlobal,
          contextPolicy: null,
          createdAt: DateTime(2026),
        ),
      );
      await assistants.save(
        Assistant(
          id: 'a-write-disabled',
          name: '助手级写禁令助手',
          systemPrompt: '',
          memoryScope: MemoryScope.assistantAndGlobal,
          contextPolicy: const AssistantContextPolicy(
            memoryWriteDisabled: true,
            autoConsolidationEnabled: true,
          ),
          createdAt: DateTime(2026),
        ),
      );

      final legacyConv = await conversations.createConversation(
        title: '旧助手会话',
        assistantId: 'a-legacy-ask',
        modelSelectionOverride: const ModelSelection(
          profileId: 'p-main',
          modelId: 'chat-main',
        ),
      );
      final lm1 = await appendText(legacyConv.id, '偏好采用分层架构');
      await appendText(
        legacyConv.id,
        '已记录',
        role: ChatRole.assistant,
        parentId: lm1,
      );
      final legacyProvider = _ScriptedProvider(
        (_) async => jsonEncode({
          'operations': [
            {
              'kind': 'create',
              'scopeType': 'global',
              'content': '旧助手应保持待确认的建议',
            },
          ],
        }),
      );
      final legacyConsolidator = makeConsolidator(legacyProvider);
      final legacyJob = (await legacyConsolidator.enqueueConversationIfEligible(
        legacyConv.id,
        ignoreThreshold: true,
      ))!;
      final legacyResult = (await legacyConsolidator.runJob(legacyJob.id))!;
      expect(legacyResult.status, ConsolidationJobStatus.awaitingApproval);
      expect(
        (await memories.listAll()).any((m) => m.content == '旧助手应保持待确认的建议'),
        isFalse,
      );

      final disabledConv = await conversations.createConversation(
        title: '写禁令助手会话',
        assistantId: 'a-write-disabled',
        modelSelectionOverride: const ModelSelection(
          profileId: 'p-main',
          modelId: 'chat-main',
        ),
      );
      final dm1 = await appendText(disabledConv.id, '禁止写入测试消息');
      await appendText(
        disabledConv.id,
        '回复',
        role: ChatRole.assistant,
        parentId: dm1,
      );
      expect(
        await legacyConsolidator.enqueueConversationIfEligible(
          disabledConv.id,
          ignoreThreshold: true,
        ),
        isNull,
      );

      // 4. 在途旧快照缺少 backgroundUpdateMode 字段时保守映射为 confirmBeforeUpdate，不得自动提权写入。
      final oldSnapConv = await seedConversation(
        isTemporary: false,
        messageCount: 3,
      );
      final oldSnapMsgs = (await conversations.getThread(oldSnapConv.convId))!
          .branch;
      final oldSnapJob = MemoryConsolidationJob(
        id: 'job-v26-snapshot',
        idempotencyKey: 'v26-snapshot-key',
        conversationId: oldSnapConv.convId,
        assistantId: 'a1',
        scopeSnapshot: const {
          'personalizationEnabled': true,
          'isTemporarySession': false,
          'userProfileEnabled': true,
          'userInstructionsEnabled': true,
          'memoryReadScope': 'assistantProjectAndGlobal',
          'memoryWriteScope': 'assistantProjectAndGlobal',
          'memoryWriteApproval': 'allow',
          'proactiveInjectionEnabled': true,
          'autoConsolidationEnabled': true,
        },
        messageIds: [for (final m in oldSnapMsgs) m.id],
        sourceVersionHash: 'legacy-snap-vh',
        status: ConsolidationJobStatus.queued,
        createdAt: DateTime.now(),
      );
      await consolidation.enqueueIfAbsent(oldSnapJob);
      final oldSnapProvider = _ScriptedProvider(
        (_) async => jsonEncode({
          'operations': [
            {
              'kind': 'create',
              'scopeType': 'global',
              'content': '旧快照在途任务不应自动提交的记忆',
            },
          ],
        }),
      );
      final oldSnapResult = (await makeConsolidator(oldSnapProvider)
          .runJob(oldSnapJob.id))!;
      expect(oldSnapResult.status, ConsolidationJobStatus.awaitingApproval);
      expect(
        (await memories.listAll()).any((m) => m.content == '旧快照在途任务不应自动提交的记忆'),
        isFalse,
      );
    },
  );

  test('approveCandidateOp 写入带 confirmedAt 并复查抑制/锁定/版本，清晰区分 expired/invalidated/failed/rejected', () async {
    await personalization.save(
      const GlobalPersonalizationSettings(
        memoryWriteApproval: ToolPolicy.ask,
        dreaming: DreamingConfig(
          updateMode: MemoryUpdateMode.confirmBeforeUpdate,
          messageThreshold: 2,
        ),
      ),
    );

    final lockedTarget = await memories.add(
      content: '已锁定目标条目原文',
      locked: true,
      sourceType: MemorySourceType.userExplicit,
    );
    final versionTarget = await memories.add(
      content: '待校验版本的目标条目',
      sourceType: MemorySourceType.consolidated,
      actor: 'dreaming',
    );
    final conv = await seedConversation(isTemporary: false, messageCount: 3);
    final msgIds = [
      for (final m in (await conversations.getThread(conv.convId))!.branch)
        m.id,
    ];

    final provider = _ScriptedProvider(
      (_) async => jsonEncode({
        'operations': [
          {
            'kind': 'create',
            'scopeType': 'global',
            'topic': '习惯',
            'content': '人工批准后应带确认时间的新记忆',
            'sourceMessageIds': [msgIds.first],
          },
          {
            'kind': 'create',
            'scopeType': 'global',
            'content': '审批前被加入遗忘抑制的主题内容',
            'sourceMessageIds': [msgIds.first],
          },
          {
            'kind': 'update',
            'scopeType': 'global',
            'targetId': lockedTarget.id,
            'expectedRevision': lockedTarget.revision,
            'content': '尝试覆盖已锁定目标',
            'sourceMessageIds': [msgIds.last],
          },
          {
            'kind': 'update',
            'scopeType': 'global',
            'targetId': versionTarget.id,
            'expectedRevision': versionTarget.revision,
            'content': '尝试覆盖已变更版本目标',
            'sourceMessageIds': [msgIds.last],
          },
          {
            'kind': 'create',
            'scopeType': 'global',
            'content': '将被改为超长内容以触发写入失败的候选',
            'sourceMessageIds': [msgIds.first],
          },
          {
            'kind': 'create',
            'scopeType': 'global',
            'content': '用户明确拒绝并抑制的候选内容',
            'sourceMessageIds': [msgIds.last],
          },
        ],
      }),
    );
    final consolidator = makeConsolidator(provider);
    final queued = (await consolidator.enqueueConversationIfEligible(
      conv.convId,
      ignoreThreshold: true,
    ))!;
    final awaiting = (await consolidator.runJob(queued.id))!;
    expect(awaiting.status, ConsolidationJobStatus.awaitingApproval);
    expect(awaiting.pendingOps, hasLength(6));

    final approveOp = awaiting.candidateOps[0];
    final suppressedOp = awaiting.candidateOps[1];
    final lockedOp = awaiting.candidateOps[2];
    final versionOp = awaiting.candidateOps[3];
    final failOp = awaiting.candidateOps[4];
    final rejectOp = awaiting.candidateOps[5];

    // 1. 人工批准写入：必须写入 confirmedAt 并成为 isUserConfirmed == true。
    expect(
      await consolidator.approveCandidateOp(awaiting.id, approveOp.id),
      isTrue,
    );
    final approvedEntry = (await memories.listAll()).singleWhere(
      (m) => m.content == '人工批准后应带确认时间的新记忆',
    );
    expect(approvedEntry.sourceType, MemorySourceType.consolidated);
    expect(approvedEntry.confirmedAt, isNotNull);
    expect(approvedEntry.isUserConfirmed, isTrue);

    // 2. 审批前命中新增遗忘抑制：拒绝写入并标记 invalidated。
    await memories.addSuppression(
      scopeType: MemoryScopeType.global,
      content: '审批前被加入遗忘抑制的主题内容',
      topicLabel: '审批抑制',
    );
    expect(
      await consolidator.approveCandidateOp(awaiting.id, suppressedOp.id),
      isFalse,
    );
    expect(
      (await memories.listAll()).any((m) => m.content == '审批前被加入遗忘抑制的主题内容'),
      isFalse,
    );

    // 3. 目标已锁定：拒绝写入并标记 invalidated。
    expect(
      await consolidator.approveCandidateOp(awaiting.id, lockedOp.id),
      isFalse,
    );
    expect((await memories.getById(lockedTarget.id))!.content, '已锁定目标条目原文');

    // 4. 目标版本已递增（例如元数据置顶变更了 revision）：拒绝写入并标记 expired。
    await memories.update(versionTarget.id, pinned: true);
    expect(
      await consolidator.approveCandidateOp(awaiting.id, versionOp.id),
      isFalse,
    );
    expect((await memories.getById(versionTarget.id))!.content, '待校验版本的目标条目');

    // 5. 提交阶段抛出 Failure（超长正文校验失败）：拒绝写入并标记 failed。
    final currentJob = (await consolidation.getJob(awaiting.id))!;
    await consolidation.updateJob(
      currentJob.copyWith(
        candidateOps: [
          for (final op in currentJob.candidateOps)
            op.id == failOp.id ? op.copyWith(content: '超' * 2005) : op,
        ],
      ),
    );
    expect(
      await consolidator.approveCandidateOp(awaiting.id, failOp.id),
      isFalse,
    );

    // 6. 用户拒绝候选并写入遗忘抑制：标记 rejected 且抑制生效。
    await consolidator.rejectCandidateOp(
      awaiting.id,
      rejectOp.id,
      addSuppression: true,
    );
    expect(
      await memories.findMatchingSuppression(
        content: '用户明确拒绝并抑制的候选内容',
        scopeType: MemoryScopeType.global,
      ),
      isNotNull,
    );

    final settled = (await consolidation.getJob(awaiting.id))!;
    expect(settled.pendingOps, isEmpty);
    final byId = {for (final op in settled.candidateOps) op.id: op};
    expect(
      byId[approveOp.id]!.effectiveStatus,
      CandidateOpResolutionStatus.approved,
    );
    expect(
      byId[suppressedOp.id]!.effectiveStatus,
      CandidateOpResolutionStatus.invalidated,
    );
    expect(byId[suppressedOp.id]!.resolutionDetail, contains('遗忘抑制'));
    expect(
      byId[lockedOp.id]!.effectiveStatus,
      CandidateOpResolutionStatus.invalidated,
    );
    expect(byId[lockedOp.id]!.resolutionDetail, contains('锁定'));
    expect(
      byId[versionOp.id]!.effectiveStatus,
      CandidateOpResolutionStatus.expired,
    );
    expect(byId[versionOp.id]!.resolutionDetail, contains('已过期'));
    expect(
      byId[failOp.id]!.effectiveStatus,
      CandidateOpResolutionStatus.failed,
    );
    expect(byId[failOp.id]!.resolutionDetail, isNotEmpty);
    expect(
      byId[rejectOp.id]!.effectiveStatus,
      CandidateOpResolutionStatus.rejected,
    );

    // 验证单候选任务的终态区分：全拒绝 -> rejected。
    final rejectConv = await seedConversation(
      isTemporary: false,
      messageCount: 3,
    );
    final rejectOnlyConsolidator = makeConsolidator(
      _ScriptedProvider(
        (_) async => jsonEncode({
          'operations': [
            {'kind': 'create', 'scopeType': 'global', 'content': '单条待拒绝建议'},
          ],
        }),
      ),
    );
    final rejectOnlyJob = (await rejectOnlyConsolidator
        .enqueueConversationIfEligible(
          rejectConv.convId,
          ignoreThreshold: true,
        ))!;
    final rejectAwaiting = (await rejectOnlyConsolidator.runJob(
      rejectOnlyJob.id,
    ))!;
    await rejectOnlyConsolidator.rejectCandidateOp(
      rejectAwaiting.id,
      rejectAwaiting.pendingOps.single.id,
    );
    expect(
      (await consolidation.getJob(rejectAwaiting.id))!.status,
      ConsolidationJobStatus.rejected,
    );
  });

  test('并发手改、撤权或任务失去 claimToken 所有权时回滚整笔提交与检查点，绝不覆盖新值', () async {
    await personalization.save(
      const GlobalPersonalizationSettings(
        memoryWriteApproval: ToolPolicy.ask,
        dreaming: DreamingConfig(
          updateMode: MemoryUpdateMode.autoUpdate,
          messageThreshold: 2,
        ),
      ),
    );

    // 1. 整理期间用户并发手改目标条目：带旧版本被拒绝，未带版本因转为已确认也仅留待审批，均绝不覆盖用户新值。
    final entryWithRev = await memories.add(
      content: '旧推断：偏好紧凑布局',
      sourceType: MemorySourceType.consolidated,
      actor: 'dreaming',
    );
    final entryWithoutRev = await memories.add(
      content: '旧推断：偏好默认字号',
      sourceType: MemorySourceType.consolidated,
      actor: 'dreaming',
    );
    final editConv = await seedConversation(
      isTemporary: false,
      messageCount: 3,
    );
    final editProvider = _ScriptedProvider((_) async {
      await memories.update(
        entryWithRev.id,
        content: '用户并发手改：偏好舒展留白布局',
        sourceType: MemorySourceType.userEdited,
        actor: 'user',
      );
      await memories.update(
        entryWithoutRev.id,
        content: '用户并发手改：偏好较大字号',
        sourceType: MemorySourceType.userEdited,
        actor: 'user',
      );
      return jsonEncode({
        'operations': [
          {
            'kind': 'update',
            'scopeType': 'global',
            'targetId': entryWithRev.id,
            'expectedRevision': entryWithRev.revision,
            'content': '后台旧视图覆写布局',
          },
          {
            'kind': 'replace',
            'scopeType': 'global',
            'targetId': entryWithoutRev.id,
            'content': '后台旧视图覆写字号',
          },
        ],
      });
    });
    final editConsolidator = makeConsolidator(editProvider);
    final editJob = (await editConsolidator.enqueueConversationIfEligible(
      editConv.convId,
      ignoreThreshold: true,
    ))!;
    await editConsolidator.runJob(editJob.id);
    expect(
      (await memories.getById(entryWithRev.id))!.content,
      '用户并发手改：偏好舒展留白布局',
    );
    expect(
      (await memories.getById(entryWithoutRev.id))!.content,
      '用户并发手改：偏好较大字号',
    );

    // 2. 模型运行期间撤权（开启 memoryWriteDisabled）：取消任务、不落库且不推进检查点。
    final revokeTarget = await memories.add(
      content: '撤权前原内容',
      sourceType: MemorySourceType.consolidated,
      actor: 'dreaming',
    );
    final revokeConv = await seedConversation(
      isTemporary: false,
      messageCount: 3,
    );
    final revokeProvider = _ScriptedProvider((_) async {
      final cur = await personalization.load();
      await personalization.save(cur.copyWith(memoryWriteDisabled: true));
      return jsonEncode({
        'operations': [
          {'kind': 'create', 'scopeType': 'global', 'content': '撤权后不应写入的新记忆'},
          {
            'kind': 'update',
            'scopeType': 'global',
            'targetId': revokeTarget.id,
            'expectedRevision': revokeTarget.revision,
            'content': '撤权后不应覆盖的更新',
          },
        ],
      });
    });
    final revokeConsolidator = makeConsolidator(revokeProvider);
    final revokeJob = (await revokeConsolidator.enqueueConversationIfEligible(
      revokeConv.convId,
      ignoreThreshold: true,
    ))!;
    final revokeResult = (await revokeConsolidator.runJob(revokeJob.id))!;
    expect(revokeResult.status, ConsolidationJobStatus.cancelled);
    expect((await memories.getById(revokeTarget.id))!.content, '撤权前原内容');
    expect(
      (await memories.listAll()).any((m) => m.content == '撤权后不应写入的新记忆'),
      isFalse,
    );
    expect(await consolidation.getCheckpoint(revokeConv.convId), isNull);

    // 恢复写权限以测试 claimToken 所有权丢失。
    await personalization.save(
      const GlobalPersonalizationSettings(
        memoryWriteDisabled: false,
        memoryWriteApproval: ToolPolicy.ask,
        dreaming: DreamingConfig(
          updateMode: MemoryUpdateMode.autoUpdate,
          messageThreshold: 2,
        ),
      ),
    );

    // 3a. 请求期间另一执行者接管任务改变 claimToken：旧执行者不得写库、不得推进检查点、不得覆盖新 claimToken。
    final takeoverTarget = await memories.add(
      content: '所有权接管前原内容',
      sourceType: MemorySourceType.consolidated,
      actor: 'dreaming',
    );
    final takeoverConv = await seedConversation(
      isTemporary: false,
      messageCount: 3,
    );
    late String takeoverJobId;
    final takeoverProvider = _ScriptedProvider((_) async {
      final current = (await consolidation.getJob(takeoverJobId))!;
      final stolenScope = <String, dynamic>{
        ...current.scopeSnapshot,
        MemoryConsolidationJob.claimTokenKey: 'other-worker-claim-token',
      };
      await (db.update(
        db.memoryConsolidationJobs,
      )..where((t) => t.id.equals(takeoverJobId))).write(
        MemoryConsolidationJobsCompanion(
          scopeSnapshotJson: Value(jsonEncode(stolenScope)),
        ),
      );
      return jsonEncode({
        'operations': [
          {'kind': 'create', 'scopeType': 'global', 'content': '失权执行者不应落库的新记忆'},
          {
            'kind': 'update',
            'scopeType': 'global',
            'targetId': takeoverTarget.id,
            'expectedRevision': takeoverTarget.revision,
            'content': '失权执行者不应覆盖的更新',
          },
        ],
      });
    });
    final takeoverConsolidator = makeConsolidator(takeoverProvider);
    final takeoverJob = (await takeoverConsolidator
        .enqueueConversationIfEligible(
          takeoverConv.convId,
          ignoreThreshold: true,
        ))!;
    takeoverJobId = takeoverJob.id;
    await takeoverConsolidator.runJob(takeoverJob.id);

    final afterTakeover = (await consolidation.getJob(takeoverJob.id))!;
    expect(afterTakeover.status, ConsolidationJobStatus.running);
    expect(afterTakeover.claimToken, 'other-worker-claim-token');
    expect(
      await consolidation.updateRunningJobIfOwned(
        afterTakeover.copyWith(status: ConsolidationJobStatus.completed),
        claimToken: 'stale-wrong-token',
      ),
      isFalse,
    );
    expect((await memories.getById(takeoverTarget.id))!.content, '所有权接管前原内容');
    expect(
      (await memories.listAll()).any((m) => m.content == '失权执行者不应落库的新记忆'),
      isFalse,
    );
    expect(await consolidation.getCheckpoint(takeoverConv.convId), isNull);

    // 3b. 提交事务尾部失去 claimToken 所有权：整笔数据库事务必须回滚全部记忆写入与检查点推进。
    final txRollbackTarget = await memories.add(
      content: '事务回滚测试原内容',
      sourceType: MemorySourceType.consolidated,
      actor: 'dreaming',
    );
    final txConv = await seedConversation(isTemporary: false, messageCount: 3);
    final losingRepo = _OwnershipLosingConsolidationRepo(db)
      ..loseOwnershipOnCommit = true;
    final txProvider = _ScriptedProvider(
      (_) async => jsonEncode({
        'operations': [
          {'kind': 'create', 'scopeType': 'global', 'content': '事务回滚后不应残留的新记忆'},
          {
            'kind': 'update',
            'scopeType': 'global',
            'targetId': txRollbackTarget.id,
            'expectedRevision': txRollbackTarget.revision,
            'content': '事务回滚后不应覆盖的新内容',
          },
        ],
      }),
    );
    final txConsolidator = MemoryConsolidator(
      conversations: conversations,
      assistants: assistants,
      memories: memories,
      personalization: personalization,
      consolidation: losingRepo,
      requests: requests,
      profiles: profiles,
      keys: keys,
      buildProvider: (_, _) => txProvider,
    );
    final txJob = (await txConsolidator.enqueueConversationIfEligible(
      txConv.convId,
      ignoreThreshold: true,
    ))!;
    await txConsolidator.runJob(txJob.id);

    final targetAfterRollback = (await memories.getById(txRollbackTarget.id))!;
    expect(targetAfterRollback.content, '事务回滚测试原内容');
    expect(targetAfterRollback.revision, txRollbackTarget.revision);
    expect(
      (await memories.listAll()).any((m) => m.content == '事务回滚后不应残留的新记忆'),
      isFalse,
    );
    expect(await consolidation.getCheckpoint(txConv.convId), isNull);
  });

  test('同一批次连续失败 3 次后触发冷却窗口且不永久卡死，冷却到期或手动恢复均可重试且不重复写入', () async {
    var fakeNow = DateTime(2026, 12, 18, 12, 0);
    await personalization.save(
      const GlobalPersonalizationSettings(
        memoryWriteApproval: ToolPolicy.ask,
        dreaming: DreamingConfig(
          updateMode: MemoryUpdateMode.autoUpdate,
          messageThreshold: 5,
        ),
      ),
    );
    final seeded = await seedConversation(isTemporary: false, messageCount: 5);
    final failingProvider = _ScriptedProvider((_) async {
      throw const ProviderError(
        ProviderErrorCategory.network,
        'simulated transient upstream timeout',
      );
    });
    final failingConsolidator = makeConsolidator(
      failingProvider,
      clock: () => fakeNow,
    );

    expect(
      MemoryConsolidator.failureBackoffForAttempts(1),
      const Duration(minutes: 2),
    );
    expect(
      MemoryConsolidator.failureBackoffForAttempts(2),
      const Duration(minutes: 8),
    );
    expect(
      MemoryConsolidator.failureBackoffForAttempts(3),
      const Duration(minutes: 30),
    );

    // 第 1 次失败 -> 2 分钟冷却内拒绝自动入队，绝不推进检查点。
    final j1 = (await failingConsolidator.enqueueConversationIfEligible(
      seeded.convId,
      ignoreThreshold: false,
      now: fakeNow,
    ))!;
    final r1 = (await failingConsolidator.runJob(j1.id))!;
    expect(r1.status, ConsolidationJobStatus.failed);
    expect(await consolidation.getCheckpoint(seeded.convId), isNull);
    final s1 = (await consolidation.getScheduleState(seeded.convId))!;
    expect(s1.consecutiveFailures, 1);
    expect(
      await failingConsolidator.enqueueConversationIfEligible(
        seeded.convId,
        respectBackoff: true,
        now: fakeNow.add(const Duration(seconds: 30)),
      ),
      isNull,
    );

    // 第 2 次失败 -> 8 分钟冷却。
    fakeNow = fakeNow.add(const Duration(minutes: 3));
    final j2 = (await failingConsolidator.enqueueConversationIfEligible(
      seeded.convId,
      respectBackoff: true,
      now: fakeNow,
    ))!;
    expect(j2.sourceVersionHash, j1.sourceVersionHash);
    final r2 = (await failingConsolidator.runJob(j2.id))!;
    expect(r2.status, ConsolidationJobStatus.failed);
    expect(
      await failingConsolidator.enqueueConversationIfEligible(
        seeded.convId,
        respectBackoff: true,
        now: fakeNow.add(const Duration(minutes: 3)),
      ),
      isNull,
    );

    // 第 3 次失败 -> 30 分钟冷却，不再永久拉黑！
    fakeNow = fakeNow.add(const Duration(minutes: 9));
    final j3 = (await failingConsolidator.enqueueConversationIfEligible(
      seeded.convId,
      respectBackoff: true,
      now: fakeNow,
    ))!;
    expect(j3.sourceVersionHash, j1.sourceVersionHash);
    final r3 = (await failingConsolidator.runJob(j3.id))!;
    expect(r3.status, ConsolidationJobStatus.failed);
    final s3 = (await consolidation.getScheduleState(seeded.convId))!;
    expect(s3.consecutiveFailures, 3);
    expect(await consolidation.getCheckpoint(seeded.convId), isNull);

    // 冷却窗口内自动入队仍被拦下。
    expect(
      await failingConsolidator.enqueueConversationIfEligible(
        seeded.convId,
        ignoreThreshold: true,
        respectBackoff: true,
        now: fakeNow.add(const Duration(minutes: 10)),
      ),
      isNull,
    );

    // 冷却到期后无需新消息改变哈希即可恢复，网络恢复后成功落库并清零失败状态。
    fakeNow = fakeNow.add(const Duration(minutes: 31));
    final okProvider = _ScriptedProvider(
      (_) async => jsonEncode({
        'operations': [
          {
            'kind': 'create',
            'scopeType': 'global',
            'content': '冷却到期后重试恢复写入的记忆',
          },
        ],
      }),
    );
    final okConsolidator = makeConsolidator(okProvider, clock: () => fakeNow);
    final j4 = await okConsolidator.enqueueConversationIfEligible(
      seeded.convId,
      ignoreThreshold: true,
      respectBackoff: true,
      now: fakeNow,
    );
    expect(j4, isNotNull);
    expect(j4!.sourceVersionHash, j1.sourceVersionHash);
    final r4 = (await okConsolidator.runJob(j4.id))!;
    expect(r4.status, ConsolidationJobStatus.completed);
    final cpAfter = await consolidation.getCheckpoint(seeded.convId);
    expect(cpAfter, isNotNull);
    expect(cpAfter!.consecutiveFailures, 0);
    expect(
      (await memories.listAll())
          .where((m) => m.content == '冷却到期后重试恢复写入的记忆')
          .length,
      1,
    );
  });

  test('个人摘要按主题结构化归纳：锁定条目原文与条件原样保留，新增多条无关记忆后仍保留称呼与核心偏好', () async {
    await personalization.save(
      const GlobalPersonalizationSettings(
        memoryWriteApproval: ToolPolicy.ask,
        dreaming: DreamingConfig(
          updateMode: MemoryUpdateMode.autoUpdate,
          messageThreshold: 2,
        ),
      ),
    );

    const lockedText = '架构评审时必须提供回滚方案与风险清单';
    final lockedEntry = await memories.add(
      content: lockedText,
      topic: '回复规范',
      category: MemoryCategory.preference,
      sourceType: MemorySourceType.userExplicit,
      locked: true,
    );
    final nicknameEntry = await memories.add(
      content: '请称呼我为小林',
      topic: '称呼',
      category: MemoryCategory.fact,
      sourceType: MemorySourceType.userExplicit,
      pinned: true,
    );
    final corePrefEntry = await memories.add(
      content: '日常技术问答保持简洁直截了当',
      topic: '回复偏好',
      category: MemoryCategory.preference,
      sourceType: MemorySourceType.userExplicit,
    );
    // 写入一条助手作用域记忆，核验不会混入全局摘要。
    await memories.add(
      scopeType: MemoryScopeType.assistant,
      ownerId: 'a1',
      assistantId: 'a1',
      content: '仅当前研发助手可见的私有规范',
      topic: '助手私有',
    );

    // 1. 若模型在 rebuildSummary 中试图改写或混写锁定条目，宿主必须拒绝改写并原样保留锁定条目原文。
    final conv1 = await seedConversation(isTemporary: false, messageCount: 2);
    final paraphraseConsolidator = makeConsolidator(
      _ScriptedProvider(
        (_) async => jsonEncode({
          'operations': [
            {
              'kind': 'rebuildSummary',
              'scopeType': 'global',
              'items': [
                {
                  'topic': '回复规范',
                  'text': '回答尽量写详细点即可',
                  'sourceEntryIds': [lockedEntry.id],
                  'sourceRevisions': {lockedEntry.id: lockedEntry.revision},
                },
                {
                  'topic': '称呼',
                  'text': '请称呼我为小林',
                  'sourceEntryIds': [nicknameEntry.id],
                  'sourceRevisions': {nicknameEntry.id: nicknameEntry.revision},
                },
              ],
            },
          ],
        }),
      ),
    );
    final j1 = (await paraphraseConsolidator.enqueueConversationIfEligible(
      conv1.convId,
      ignoreThreshold: true,
    ))!;
    await paraphraseConsolidator.runJob(j1.id);

    final summaryAfterParaphrase = (await memories.getValidSummary(
      scopeType: MemoryScopeType.global,
    ))!;
    expect(summaryAfterParaphrase.content, isNot(contains('回答尽量写详细点即可')));
    final lockedItem1 = summaryAfterParaphrase.structuredItems.singleWhere(
      (i) => i.sourceEntryIds.contains(lockedEntry.id),
    );
    expect(lockedItem1.sourceEntryIds, [lockedEntry.id]);
    expect(lockedItem1.text, lockedText);
    expect(summaryAfterParaphrase.content, contains(lockedText));
    expect(summaryAfterParaphrase.content, isNot(contains('仅当前研发助手可见的私有规范')));

    // 2. 模型提交保留锁定原文与适用条件的 rebuildSummary：原文与 condition 完整保留。
    final conv2 = await seedConversation(isTemporary: false, messageCount: 2);
    final conditionedConsolidator = makeConsolidator(
      _ScriptedProvider(
        (_) async => jsonEncode({
          'operations': [
            {
              'kind': 'rebuildSummary',
              'scopeType': 'global',
              'items': [
                {
                  'topic': '回复规范',
                  'text': lockedText,
                  'condition': '仅架构评审场景',
                  'sourceEntryIds': [lockedEntry.id],
                  'sourceRevisions': {lockedEntry.id: lockedEntry.revision},
                },
                {
                  'topic': '称呼',
                  'text': '请称呼我为小林',
                  'sourceEntryIds': [nicknameEntry.id],
                  'sourceRevisions': {nicknameEntry.id: nicknameEntry.revision},
                },
                {
                  'topic': '回复偏好',
                  'text': '日常技术问答保持简洁直截了当',
                  'condition': '日常常规问答',
                  'sourceEntryIds': [corePrefEntry.id],
                  'sourceRevisions': {corePrefEntry.id: corePrefEntry.revision},
                },
              ],
            },
          ],
        }),
      ),
    );
    final j2 = (await conditionedConsolidator.enqueueConversationIfEligible(
      conv2.convId,
      ignoreThreshold: true,
    ))!;
    await conditionedConsolidator.runJob(j2.id);

    final summaryWithCond = (await memories.getValidSummary(
      scopeType: MemoryScopeType.global,
    ))!;
    final lockedItem2 = summaryWithCond.structuredItems.singleWhere(
      (i) => i.sourceEntryIds.contains(lockedEntry.id),
    );
    expect(lockedItem2.text, lockedText);
    expect(lockedItem2.condition, '仅架构评审场景');
    expect(summaryWithCond.content, contains('条件：仅架构评审场景'));
    final prefItem2 = summaryWithCond.structuredItems.singleWhere(
      (i) => i.sourceEntryIds.contains(corePrefEntry.id),
    );
    expect(prefItem2.condition, '日常常规问答');

    // 3. 新增 25 条更新时间的无关低优先级记忆后再触发整理：预算裁剪下仍完整保留锁定条目、称呼与核心偏好。
    for (var i = 0; i < 25; i++) {
      await memories.add(
        content: '无关一次性事件记录 #$i：某次临时调试命令输出观察',
        topic: '杂项$i',
        category: i.isEven ? MemoryCategory.other : MemoryCategory.experience,
        sourceType: MemorySourceType.consolidated,
        actor: 'dreaming',
      );
    }
    final conv3 = await seedConversation(isTemporary: false, messageCount: 2);
    final floodConsolidator = makeConsolidator(
      _ScriptedProvider(
        (_) async => jsonEncode({
          'operations': [
            {
              'kind': 'create',
              'scopeType': 'global',
              'topic': '杂项追加',
              'category': 'other',
              'content': '第 26 条无关一次性观察记录',
            },
          ],
        }),
      ),
    );
    final j3 = (await floodConsolidator.enqueueConversationIfEligible(
      conv3.convId,
      ignoreThreshold: true,
    ))!;
    await floodConsolidator.runJob(j3.id);

    final finalSummary = (await memories.getValidSummary(
      scopeType: MemoryScopeType.global,
    ))!;
    expect(finalSummary.valid, isTrue);
    expect(
      finalSummary.structuredItems.length,
      lessThanOrEqualTo(MemorySummaryResolver.defaultMaxItems),
    );
    expect(
      finalSummary.sourceEntryIds,
      containsAll([lockedEntry.id, nicknameEntry.id, corePrefEntry.id]),
    );
    final finalLocked = finalSummary.structuredItems.singleWhere(
      (i) => i.sourceEntryIds.contains(lockedEntry.id),
    );
    expect(finalLocked.text, lockedText);
    expect(finalSummary.content, contains(lockedText));
    expect(finalSummary.content, contains('请称呼我为小林'));
    expect(finalSummary.content, contains('日常技术问答保持简洁直截了当'));
    expect(finalSummary.content, isNot(contains('仅当前研发助手可见的私有规范')));
  });

  test('40 / 41 / 80 条积压消息首批连续失败 3 次后，网络恢复可按序全部消化、无遗漏无重复写入', () async {
    await personalization.save(
      const GlobalPersonalizationSettings(
        memoryWriteApproval: ToolPolicy.allow,
        dreaming: DreamingConfig(
          updateMode: MemoryUpdateMode.autoUpdate,
          messageThreshold: 20,
        ),
      ),
    );

    for (final totalCount in const [40, 41, 80]) {
      var fakeNow = DateTime(2026, 12, 18, 14, 0);
      final seeded = await seedConversation(
        isTemporary: false,
        messageCount: totalCount,
      );
      final thread = (await conversations.getThread(seeded.convId))!;
      final allMessageIds = [for (final m in thread.branch) m.id];
      expect(allMessageIds.length, totalCount);

      final failConsolidator = makeConsolidator(
        _ScriptedProvider((_) async {
          throw const ProviderError(
            ProviderErrorCategory.network,
            'upstream outage',
          );
        }),
        clock: () => fakeNow,
      );

      // 模拟首批（前 40 条）连续失败 3 次，验证检查点始终未推进。
      String? firstHash;
      for (var attempt = 1; attempt <= 3; attempt++) {
        final job = (await failConsolidator.enqueueConversationIfEligible(
          seeded.convId,
          ignoreThreshold: false,
          respectBackoff: true,
          now: fakeNow,
        ))!;
        expect(job.messageIds.length, 40);
        firstHash ??= job.sourceVersionHash;
        expect(job.sourceVersionHash, firstHash);
        final res = (await failConsolidator.runJob(job.id))!;
        expect(res.status, ConsolidationJobStatus.failed);
        expect(await consolidation.getCheckpoint(seeded.convId), isNull);
        fakeNow = fakeNow.add(
          MemoryConsolidator.failureBackoffForAttempts(attempt) +
              const Duration(minutes: 1),
        );
      }

      // 模拟网络恢复，按序逐批处理：验证每批不重复、不遗漏，且失败重试不重复写入同一来源记忆。
      final seenMessageIds = <String>[];
      var batchIndex = 0;
      final okConsolidator = makeConsolidator(
        _ScriptedProvider((req) async {
          batchIndex++;
          final payload = jsonDecode(
            (req.messages.single.parts.single as ResolvedText).text,
          ) as Map<String, dynamic>;
          final msgs = payload['incrementalMessages'] as List;
          final ids = [for (final m in msgs) (m as Map)['id'] as String];
          seenMessageIds.addAll(ids);
          return jsonEncode({
            'operations': [
              {
                'kind': 'create',
                'scopeType': 'global',
                'topic': '积压批次_${totalCount}_$batchIndex',
                'content': '积压总量 $totalCount 第 $batchIndex 批结论',
                'sourceMessageIds': [ids.first],
              },
            ],
          });
        }),
        clock: () => fakeNow,
      );

      final summary = await okConsolidator.retryFailedConversation(
        seeded.convId,
        now: fakeNow,
      );
      final expectedBatches = totalCount <= 40 ? 1 : 2;
      expect(summary.processedJobs, expectedBatches);
      expect(summary.skippedOrFailedJobs, 0);
      expect(seenMessageIds, allMessageIds);

      final finalCp = (await consolidation.getCheckpoint(seeded.convId))!;
      expect(finalCp.lastMessageId, allMessageIds.last);
      expect(finalCp.messageCount, totalCount);
      expect(finalCp.consecutiveFailures, 0);
      expect(finalCp.dueAt, isNull);

      // 再次手动重试不应产生任何重复模型调用或重复写入。
      final replay = await okConsolidator.retryFailedConversation(
        seeded.convId,
        now: fakeNow,
      );
      expect(replay.processedJobs, 0);
    }
  });

  test('纯寒暄跳过零调用、杀进程重启补查持久化到期时间、连切 8 会话不即时调用且压缩摘要安全复用', () async {
    var fakeNow = DateTime(2026, 12, 18, 16, 0);
    await personalization.save(
      const GlobalPersonalizationSettings(
        memoryWriteApproval: ToolPolicy.allow,
        dreaming: DreamingConfig(
          updateMode: MemoryUpdateMode.autoUpdate,
          messageThreshold: 20,
          idleMinutes: 10,
        ),
      ),
    );

    var providerCalls = 0;
    final capturedPayloads = <Map<String, dynamic>>[];
    final provider = _ScriptedProvider((req) async {
      providerCalls++;
      final decoded = jsonDecode(
        (req.messages.single.parts.single as ResolvedText).text,
      ) as Map<String, dynamic>;
      capturedPayloads.add(decoded);
      return jsonEncode({'operations': const []});
    });

    final consolidator = makeConsolidator(provider, clock: () => fakeNow);

    // 1. 纯寒暄消息不产生模型调用，检查点正常推进。
    final chitchatConv = await conversations.createConversation(
      title: '寒暄测试',
      assistantId: 'a1',
      modelSelectionOverride: const ModelSelection(
        profileId: 'p-main',
        modelId: 'chat-main',
      ),
    );
    final mHi = await appendText(chitchatConv.id, '你好');
    final mOk = await appendText(
      chitchatConv.id,
      '好的',
      role: ChatRole.assistant,
      parentId: mHi,
    );
    await appendText(chitchatConv.id, '谢谢！', parentId: mOk);
    final chitchatJob = await consolidator.enqueueConversationIfEligible(
      chitchatConv.id,
      ignoreThreshold: true,
      now: fakeNow,
    );
    expect(chitchatJob, isNull);
    expect(providerCalls, 0);
    expect(
      (await consolidation.getCheckpoint(chitchatConv.id))?.messageCount,
      3,
    );

    // 2. 连续切换 8 个短会话：切换本身零模型调用，且短时间切回原会话会重置空闲计时。
    final scheduler1 = DreamingScheduler(
      consolidator: consolidator,
      personalization: personalization,
      consolidation: consolidation,
      conversations: conversations,
      clock: () => fakeNow,
      switchCheckDelay: const Duration(seconds: 90),
    );
    final shortConvIds = <String>[];
    for (var i = 0; i < 8; i++) {
      final c = await seedConversation(isTemporary: false, messageCount: 2);
      shortConvIds.add(c.convId);
    }
    for (var i = 0; i < shortConvIds.length - 1; i++) {
      await scheduler1.notifyConversationSwitched(
        fromConversationId: shortConvIds[i],
        toConversationId: shortConvIds[i + 1],
        now: fakeNow,
      );
    }
    expect(providerCalls, 0, reason: '连续切换 8 个短会话当下不得产生模型调用');

    // 切回第一个会话应重置空闲计时（从 90 秒推回 10 分钟）。
    final beforeReturnDue = (await consolidation.getScheduleState(
      shortConvIds.first,
    ))!.dueAt!;
    await scheduler1.notifyConversationSwitched(
      fromConversationId: shortConvIds.last,
      toConversationId: shortConvIds.first,
      now: fakeNow,
    );
    final afterReturnDue = (await consolidation.getScheduleState(
      shortConvIds.first,
    ))!.dueAt!;
    expect(afterReturnDue.isAfter(beforeReturnDue), isTrue);

    // 3. 空闲到期前模拟杀进程（dispose 调度器销毁全部内存计时器），重启后推进时钟并 recoverOnStartup 自动补处理。
    scheduler1.dispose();
    fakeNow = fakeNow.add(const Duration(minutes: 15));
    final scheduler2 = DreamingScheduler(
      consolidator: makeConsolidator(provider, clock: () => fakeNow),
      personalization: personalization,
      consolidation: consolidation,
      conversations: conversations,
      clock: () => fakeNow,
    );
    addTearDown(scheduler2.dispose);
    await scheduler2.recoverOnStartup();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(providerCalls, greaterThan(0));

    // 4. 主动压缩长对话复用已生成的 ContextSummary（仅发送未覆盖消息 + 摘要）。
    final compConv = await seedConversation(
      isTemporary: false,
      messageCount: 6,
    );
    final compBranch = (await conversations.getThread(compConv.convId))!.branch;
    final summaryRepo = AgentContextRepository(db);
    await summaryRepo.save(
      ContextSummary(
        id: 'sum-comp-1',
        conversationId: compConv.convId,
        runId: null,
        branchEndId: compBranch[3].id,
        coveredMessageIds: [for (var i = 0; i < 4; i++) compBranch[i].id],
        fingerprint: 'fp-comp-1',
        sourceModel: 'chat-main',
        status: SummaryStatus.completed,
        adoption: SummaryAdoption.applied,
        text: '压缩摘要：前 4 条确认了架构与审批偏好。',
        createdAt: fakeNow,
      ),
    );
    capturedPayloads.clear();
    final compJob = (await consolidator.enqueueConversationIfEligible(
      compConv.convId,
      ignoreThreshold: true,
      now: fakeNow,
    ))!;
    final compOutcome = (await consolidator.runJob(compJob.id))!;
    expect(compOutcome.status, ConsolidationJobStatus.completed);
    expect(capturedPayloads, hasLength(1));
    expect(capturedPayloads.single['compactionSummary'], isNotNull);
    final sentUncovered =
        capturedPayloads.single['incrementalMessages'] as List;
    expect(sentUncovered.length, 2, reason: '前 4 条已复用压缩摘要，仅发送后续 2 条新增消息');
  });

  test('后台整理仅发送相关已有记忆与必要前文，过滤临时和已遗忘前文，不再无差别附带前 40 条旧记忆', () async {
    await personalization.save(
      const GlobalPersonalizationSettings(
        dreaming: DreamingConfig(
          updateMode: MemoryUpdateMode.autoUpdate,
          messageThreshold: 2,
          modelSelection: ModelSelection(
            profileId: 'p-main',
            modelId: 'dream-mini',
          ),
        ),
      ),
    );

    // 写入 36 条无关旧记忆 + 2 条锁定记忆 + 2 条与增量高度相关的记忆（共 40 条）。
    for (var i = 0; i < 36; i++) {
      await memories.add(
        content: '无关生活流水备忘 #$i：周末去西湖公园散步喝手冲咖啡',
        topic: '生活流水$i',
        category: MemoryCategory.other,
        sourceType: MemorySourceType.consolidated,
      );
    }
    final lockedEntry = await memories.add(
      content: '绝对禁止自动部署到生产集群',
      topic: '部署红线',
      category: MemoryCategory.preference,
      locked: true,
      sourceType: MemorySourceType.userExplicit,
    );
    final relevantEntry = await memories.add(
      content: '版本灰度发布前需要完成林总双签审批',
      topic: '灰度审批',
      category: MemoryCategory.project,
      sourceType: MemorySourceType.userExplicit,
    );

    // 构造已有检查点（前 4 条已整理，包含 1 条临时消息和 1 条已抑制消息）+ 2 条新增增量消息。
    final conv = await conversations.createConversation(
      title: '灰度审批复盘',
      assistantId: 'a1',
      modelSelectionOverride: const ModelSelection(
        profileId: 'p-main',
        modelId: 'chat-main',
      ),
    );
    final m1 = await appendText(conv.id, '早期背景：我们先讨论了发布排期');
    final m2 = await appendText(
      conv.id,
      '普通前文：灰度放量比例先定在 10%',
      role: ChatRole.assistant,
      parentId: m1,
    );
    await conversations.setTemporary(conv.id, isTemporary: true);
    final m3Temp = await appendText(
      conv.id,
      '临时前文绝密口令 TEMP-PRIOR-999',
      parentId: m2,
    );
    await conversations.setTemporary(conv.id, isTemporary: false);
    final m4Suppressed = await appendText(
      conv.id,
      '已遗忘旧住址朝阳区北苑路88号',
      parentId: m3Temp,
    );
    await memories.addSuppression(
      scopeType: MemoryScopeType.global,
      content: '朝阳区北苑路88号',
      topicLabel: '旧住址',
      sourceMessageIds: [m4Suppressed],
    );
    await consolidation.saveCheckpoint(
      MemoryConsolidationCheckpoint(
        conversationId: conv.id,
        lastMessageId: m4Suppressed,
        messageCount: 4,
        versionHash: 'v-prior',
        updatedAt: DateTime(2026, 12, 18, 9, 0),
      ),
    );

    final m5 = await appendText(
      conv.id,
      '后续灰度审批规则改成由陈工和林总联合复核，保留 10% 起步',
      parentId: m4Suppressed,
    );
    await appendText(
      conv.id,
      '已确认灰度审批由陈工与林总联合复核',
      role: ChatRole.assistant,
      parentId: m5,
    );

    Map<String, dynamic>? captured;
    final provider = _ScriptedProvider((req) async {
      final raw = (req.messages.single.parts.single as ResolvedText).text;
      captured = jsonDecode(raw) as Map<String, dynamic>;
      return '{"operations":[]}';
    });
    final consolidator = makeConsolidator(provider);
    final job = (await consolidator.enqueueConversationIfEligible(
      conv.id,
      ignoreThreshold: true,
    ))!;
    final outcome = (await consolidator.runJob(job.id))!;
    expect(outcome.status, ConsolidationJobStatus.completed);
    expect(captured, isNotNull);

    final sentMemories = (captured!['existingMemories'] as List)
        .cast<Map<String, dynamic>>();
    final sentMemIds = {for (final m in sentMemories) m['id'] as String};
    expect(
      sentMemories.length,
      lessThanOrEqualTo(14),
      reason: '不再盲目发送前 40 条已有记忆，仅按需挑选相关记忆与锁定保护项',
    );
    expect(sentMemIds, contains(lockedEntry.id));
    expect(sentMemIds, contains(relevantEntry.id));

    final priorContext = (captured!['priorContext'] as List)
        .cast<Map<String, dynamic>>();
    expect(priorContext.length, lessThanOrEqualTo(2));
    final priorText = priorContext.map((e) => e['text'] as String).join('\n');
    expect(priorText, contains('灰度放量比例先定在 10%'));
    expect(priorText, isNot(contains('TEMP-PRIOR-999')));
    expect(priorText, isNot(contains('朝阳区北苑路88号')));
  });

  test('同助手同项目同权限同模型短会话合批为单次调用且各会话独立记账推进，不同权限项目助手模型与临时会话绝不混批', () async {
    await personalization.save(
      const GlobalPersonalizationSettings(
        dreaming: DreamingConfig(
          updateMode: MemoryUpdateMode.autoUpdate,
          messageThreshold: 2,
          allowCrossProvider: true,
        ),
      ),
    );

    final projectRepo = ProjectRepository(db, workspaces);
    final projA = await projectRepo.create('合批项目A');
    final projB = await projectRepo.create('隔离项目B');

    await assistants.save(
      Assistant(
        id: 'a2',
        name: '第二研发助手',
        systemPrompt: '',
        memoryScope: MemoryScope.assistantAndGlobal,
        contextPolicy: const AssistantContextPolicy(
          memoryReadScope: MemoryAccessScope.assistantProjectAndGlobal,
          memoryWriteScope: MemoryAccessScope.assistantProjectAndGlobal,
          memoryWriteApproval: ToolPolicy.allow,
          autoConsolidationEnabled: true,
        ),
        createdAt: DateTime(2026),
      ),
    );

    Future<({String convId, String userMsgId})> createShortConv({
      required String title,
      required String assistantId,
      String? projectId,
      String profileId = 'p-main',
      String modelId = 'chat-main',
      SessionContextPolicy? sessionPolicy,
      bool isTemporary = false,
      required String factText,
    }) async {
      final conv = projectId != null
          ? await conversations.createProjectConversation(
              projectId,
              title: title,
              assistantId: assistantId,
              isTemporary: isTemporary,
              modelSelectionOverride: ModelSelection(
                profileId: profileId,
                modelId: modelId,
              ),
              sessionContextPolicy:
                  sessionPolicy ?? const SessionContextPolicy(),
            )
          : await conversations.createConversation(
              title: title,
              assistantId: assistantId,
              isTemporary: isTemporary,
              modelSelectionOverride: ModelSelection(
                profileId: profileId,
                modelId: modelId,
              ),
              sessionContextPolicy:
                  sessionPolicy ?? const SessionContextPolicy(),
            );
      final u = await appendText(conv.id, factText);
      await appendText(
        conv.id,
        '明白，已记录：$factText',
        role: ChatRole.assistant,
        parentId: u,
      );
      return (convId: conv.id, userMsgId: u);
    }

    // 1. 6 个完全满足「助手+项目+权限+模型接收方」四一致的短会话 -> 必须合并为 1 次模型调用。
    final sameGroup = <({String convId, String userMsgId})>[];
    for (var i = 0; i < 6; i++) {
      sameGroup.add(
        await createShortConv(
          title: '同条件短会话-$i',
          assistantId: 'a1',
          projectId: projA.id,
          factText: '用户在项目A固定偏好编号 BATCH-FACT-$i',
        ),
      );
    }

    // 2. 5 个隔离对照会话（不同助手 / 不同项目 / 不同目标模型 / 收紧会话权限 / 临时会话）-> 绝不可混入同批。
    final diffAssistant = await createShortConv(
      title: '不同助手会话',
      assistantId: 'a2',
      projectId: projA.id,
      factText: '助手a2专属技术栈偏好 DIFF-ASSISTANT',
    );
    final diffProject = await createShortConv(
      title: '不同项目会话',
      assistantId: 'a1',
      projectId: projB.id,
      factText: '项目B独立构建规范 DIFF-PROJECT',
    );
    final diffModel = await createShortConv(
      title: '不同模型接收方会话',
      assistantId: 'a1',
      projectId: projA.id,
      profileId: 'p-other',
      modelId: 'other-mini',
      factText: '跨模型路由独立约束 DIFF-MODEL',
    );
    final tighterPolicy = await createShortConv(
      title: '收紧权限会话',
      assistantId: 'a1',
      projectId: projA.id,
      sessionPolicy: const SessionContextPolicy(disableUserProfile: true),
      factText: '收紧会话禁用个人资料 DIFF-POLICY',
    );
    final tempConv = await createShortConv(
      title: '临时隔离会话',
      assistantId: 'a1',
      projectId: projA.id,
      isTemporary: true,
      factText: '临时敏感口令 TEMP-NEVER-BATCH',
    );

    final capturedCalls = <Map<String, dynamic>>[];
    final provider = _ScriptedProvider((req) async {
      final raw = (req.messages.single.parts.single as ResolvedText).text;
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      capturedCalls.add(decoded);

      if (decoded['batchedMode'] == true) {
        final convs = (decoded['conversations'] as List)
            .cast<Map<String, dynamic>>();
        final ops = <Map<String, dynamic>>[];
        for (final c in convs) {
          final cid = c['conversationId'] as String;
          final msgs = (c['incrementalMessages'] as List)
              .cast<Map<String, dynamic>>();
          final firstMsg = msgs.first;
          ops.add({
            'kind': 'create',
            'conversationId': cid,
            'scopeType': 'project',
            'topic': '合批偏好',
            'content': '已整理：${firstMsg['text']}',
            'sourceMessageIds': [firstMsg['id']],
            'reason': '同条件短会话合批提取',
          });
        }
        // 故意追加一条跨会话混合 sourceMessageIds 的恶意/幻觉操作，验证宿主必须拦截丢弃。
        if (convs.length >= 2) {
          final mA =
              ((convs[0]['incrementalMessages'] as List).first as Map)['id'];
          final mB =
              ((convs[1]['incrementalMessages'] as List).first as Map)['id'];
          ops.add({
            'kind': 'create',
            'conversationId': convs[0]['conversationId'],
            'scopeType': 'project',
            'topic': '跨会话串味',
            'content': '非法跨会话混合记忆 CROSS-CONTAMINATION',
            'sourceMessageIds': [mA, mB],
            'reason': '跨会话混写测试',
          });
        }
        return jsonEncode({'operations': ops});
      }

      // 单会话模式响应。
      final msgs = (decoded['incrementalMessages'] as List)
          .cast<Map<String, dynamic>>();
      final firstMsg = msgs.first;
      return jsonEncode({
        'operations': [
          {
            'kind': 'create',
            'scopeType': 'project',
            'topic': '独立会话',
            'content': '独立整理：${firstMsg['text']}',
            'sourceMessageIds': [firstMsg['id']],
            'reason': '独立会话提取',
          },
        ],
      });
    });

    final consolidator = makeConsolidator(provider);
    for (final item in [
      ...sameGroup,
      diffAssistant,
      diffProject,
      diffModel,
      tighterPolicy,
    ]) {
      final job = await consolidator.enqueueConversationIfEligible(
        item.convId,
        ignoreThreshold: true,
      );
      expect(job, isNotNull);
    }
    // 临时会话绝不入队。
    expect(
      await consolidator.enqueueConversationIfEligible(
        tempConv.convId,
        ignoreThreshold: true,
      ),
      isNull,
    );

    final summary = await consolidator.drainQueue(maxJobs: 20);
    expect(summary.processedJobs, 10);
    expect(summary.skippedOrFailedJobs, 0);
    final stats = await consolidation.loadStats();
    expect(stats.completedJobs, 10);
    expect(stats.failedJobs, 0);

    // 10 个有效会话（6 同条件合为 1 次 + 4 隔离会话各自独立 1 次）= 精确 5 次真实模型调用！
    expect(
      capturedCalls.length,
      5,
      reason: '6 个四一致短会话应合为 1 次调用，4 个隔离对照会话各自独立调用，共 5 次',
    );

    // 验证那 1 次合批调用正好只包含 sameGroup 的 6 个会话，不含任何其他隔离会话或临时会话。
    final batchedCall = capturedCalls.singleWhere(
      (c) =>
          c['batchedMode'] == true &&
          ((c['conversations'] as List?)?.length ?? 0) == 6,
    );
    final batchedConvIds = {
      for (final c in (batchedCall['conversations'] as List).cast<Map>())
        c['conversationId'] as String,
    };
    expect(batchedConvIds, {for (final item in sameGroup) item.convId});

    // 验证所有请求中都绝无临时会话内容泄漏。
    final allSentJson = jsonEncode(capturedCalls);
    expect(allSentJson, isNot(contains('TEMP-NEVER-BATCH')));

    // 验证合批 6 会话各自独立写入来源可追溯的记忆、独立推进检查点，且跨会话混写操作被拦截。
    final allMemories = await memories.listAll();
    expect(
      allMemories.any((m) => m.content.contains('CROSS-CONTAMINATION')),
      isFalse,
      reason: '跨会话混用 sourceMessageIds 的候选操作必须被宿主拒绝',
    );
    for (var i = 0; i < sameGroup.length; i++) {
      final item = sameGroup[i];
      final matched = allMemories
          .where((m) => m.content.contains('BATCH-FACT-$i'))
          .toList();
      expect(matched, hasLength(1));
      expect(matched.single.primaryConversationId, item.convId);
      expect(
        matched.single.sources
            .map((s) => s.messageId)
            .whereType<String>()
            .toList(),
        [item.userMsgId],
      );
      final cp = await consolidation.getCheckpoint(item.convId);
      expect(cp, isNotNull);
      expect(cp!.messageCount, 2);
    }
  });

  test(
    '记忆整理遵循模型推理等级范围：GPT 不发 off（自动收敛 low），显式路由思考强度生效且支持关闭的模型跟随仍为 off',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final settings = SettingsStorage(prefs);

      final openAiProfile = await profiles.createProfile(
        name: 'OpenAI 整理测试',
        baseUrl: 'https://api.openai.com/v1',
        protocol: ApiProtocol.openaiResponses,
        defaultModel: 'gpt-5',
        models: const [
          ProfileModel(id: 'gpt-5', enabled: true, supportsReasoning: true),
          ProfileModel(
            id: 'claude-sonnet-4',
            enabled: true,
            supportsReasoning: true,
          ),
        ],
      );
      await keys.write(openAiProfile.id, 'sk-test-gpt');
      await personalization.save(
        const GlobalPersonalizationSettings(
          memoryWriteApproval: ToolPolicy.allow,
          dreaming: DreamingConfig(
            enabled: true,
            messageThreshold: 2,
            writePolicy: DreamingWritePolicy.autoWrite,
            allowCrossProvider: true,
          ),
        ),
      );

      final captured = <ChatRequest>[];
      final provider = _ScriptedProvider((req) async {
        captured.add(req);
        return jsonEncode({'operations': const <Object>[]});
      });

      // 1. 路由配置里绑定 gpt-5 且历史存了 off：按目录自动夹逼为 low，绝不下发 off。
      const catalog = ModelCatalog(
        providers: {
          'openai': {
            'gpt-5': ModelCatalogEntry(
              reasoningEfforts: [
                ReasoningEffort.low,
                ReasoningEffort.medium,
                ReasoningEffort.high,
              ],
            ),
          },
          'anthropic': {
            'claude-sonnet-4': ModelCatalogEntry(
              reasoningEfforts: [
                ReasoningEffort.off,
                ReasoningEffort.low,
                ReasoningEffort.medium,
                ReasoningEffort.high,
                ReasoningEffort.max,
              ],
            ),
          },
        },
      );
      await settings.writeModelRouting(
        ModelRoutingConfig(
          memoryConsolidation: ModelSelection(
            profileId: openAiProfile.id,
            modelId: 'gpt-5',
            reasoningEffort: ReasoningEffort.off,
          ),
          memoryConsolidationMigrated: true,
        ),
      );
      final conv1 = await seedConversation(isTemporary: false, messageCount: 2);
      final c1 = makeConsolidator(
        provider,
        settings: settings,
        catalog: catalog,
      );
      final j1 = (await c1.enqueueConversationIfEligible(
        conv1.convId,
        ignoreThreshold: true,
      ))!;
      final r1 = (await c1.runJob(j1.id))!;
      expect(r1.status, ConsolidationJobStatus.completed);
      expect(captured.last.reasoningEffort, ReasoningEffort.low);
      expect(captured.last.maxOutputTokens, 8192);

      // 2. 路由显式配置记忆整理思考强度为 medium：按 medium 下发并预留充足输出预算。
      await settings.writeModelRouting(
        ModelRoutingConfig(
          memoryConsolidation: ModelSelection(
            profileId: openAiProfile.id,
            modelId: 'gpt-5',
            reasoningEffort: ReasoningEffort.medium,
          ),
          memoryConsolidationMigrated: true,
        ),
      );
      final conv2 = await seedConversation(isTemporary: false, messageCount: 2);
      final j2 = (await c1.enqueueConversationIfEligible(
        conv2.convId,
        ignoreThreshold: true,
      ))!;
      final r2 = (await c1.runJob(j2.id))!;
      expect(r2.status, ConsolidationJobStatus.completed);
      expect(captured.last.reasoningEffort, ReasoningEffort.medium);
      expect(captured.last.maxOutputTokens, 8192);

      // 3. 路由绑定支持关闭思考的 claude-sonnet-4 且设为 off：保持 off 与 4096 输出预算。
      await settings.writeModelRouting(
        ModelRoutingConfig(
          memoryConsolidation: ModelSelection(
            profileId: openAiProfile.id,
            modelId: 'claude-sonnet-4',
            reasoningEffort: ReasoningEffort.off,
          ),
          memoryConsolidationMigrated: true,
        ),
      );
      final conv3 = await seedConversation(isTemporary: false, messageCount: 2);
      final j3 = (await c1.enqueueConversationIfEligible(
        conv3.convId,
        ignoreThreshold: true,
      ))!;
      final r3 = (await c1.runJob(j3.id))!;
      expect(r3.status, ConsolidationJobStatus.completed);
      expect(captured.last.reasoningEffort, ReasoningEffort.off);
      expect(captured.last.maxOutputTokens, 4096);

      // 4. 跟随模式（未单独绑定记忆整理模型）且会话模型为不支持 off 的 gpt-5：自动收敛为 low，绝不下发 off。
      await settings.writeModelRouting(
        const ModelRoutingConfig(memoryConsolidationMigrated: true),
      );
      final conv4 = await seedConversation(
        isTemporary: false,
        messageCount: 2,
        sourceProfileId: openAiProfile.id,
        sourceModelId: 'gpt-5',
      );
      final j4 = (await c1.enqueueConversationIfEligible(
        conv4.convId,
        ignoreThreshold: true,
      ))!;
      final r4 = (await c1.runJob(j4.id))!;
      expect(r4.status, ConsolidationJobStatus.completed);
      expect(captured.last.modelId, 'gpt-5');
      expect(captured.last.reasoningEffort, ReasoningEffort.low);
    },
  );
}
