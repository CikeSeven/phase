import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/error/provider_error.dart';
import 'package:phase/core/utils/id.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/assistant.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/memory_consolidation.dart';
import 'package:phase/data/models/memory_entry.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/model_request_record.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/personalization.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/provider_gateway.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/token_usage.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/repositories/agent_run_repository.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/memory_consolidation_repository.dart';
import 'package:phase/data/repositories/memory_governance.dart';
import 'package:phase/data/repositories/memory_repository.dart';
import 'package:phase/data/repositories/model_request_repository.dart';
import 'package:phase/data/repositories/personalization_repository.dart';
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

  MemoryConsolidator makeConsolidator(AiProvider provider) =>
      MemoryConsolidator(
        conversations: conversations,
        assistants: assistants,
        memories: memories,
        personalization: personalization,
        consolidation: consolidation,
        requests: requests,
        profiles: profiles,
        keys: keys,
        buildProvider: (_, _) => provider,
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
  }) async {
    final conv = await conversations.createConversation(
      title: isTemporary ? '临时讨论' : '常规技术讨论',
      assistantId: 'a1',
      isTemporary: isTemporary,
      modelSelectionOverride: const ModelSelection(
        profileId: 'p-main',
        modelId: 'chat-main',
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

  test(
    '已取消后重开自动整理不复活迟到提交，审批前复核来源分支，approvalRequired 遵循 allow 且按执行日计费',
    () async {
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
        (await memories.listAll()).where(
          (m) => m.content.contains('已取消任务的迟到记忆'),
        ),
        isEmpty,
      );

      // 2. approvalRequired + allow：普通新建自动提交，修改用户已确认条目仍进入待审批。
      await personalization.save(
        const GlobalPersonalizationSettings(
          memoryWriteApproval: ToolPolicy.allow,
          dreaming: DreamingConfig(
            enabled: true,
            messageThreshold: 2,
            writePolicy: DreamingWritePolicy.approvalRequired,
          ),
        ),
      );
      final confirmedEntry = await memories.add(
        content: '用户确认的核心习惯：提交前跑完整检查',
        sourceType: MemorySourceType.userEdited,
        confirmedAt: DateTime.now(),
      );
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
              'content': 'approvalRequired 在 allow 策略下自动提交的新记忆',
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
      expect(
        (await memories.listAll()).any(
          (m) => m.content == 'approvalRequired 在 allow 策略下自动提交的新记忆',
        ),
        isTrue,
      );
      expect(policyResult.pendingOps, hasLength(1));
      expect(policyResult.pendingOps.single.targetId, confirmedEntry.id);

      // 3. 候选生成后用户切换到兄弟分支，approveCandidateOp 必须拒绝已失效候选并标记为未通过。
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

      final pendingOpId = policyResult.pendingOps.single.id;
      final approvedStale = await policyConsolidator.approveCandidateOp(
        policyJob.id,
        pendingOpId,
      );
      expect(approvedStale, isFalse);
      expect(
        (await memories.getById(confirmedEntry.id))?.content,
        '用户确认的核心习惯：提交前跑完整检查',
      );
      final refreshedPolicyJob = (await consolidation.getJob(policyJob.id))!;
      expect(refreshedPolicyJob.pendingOps, isEmpty);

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
    },
  );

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
}
