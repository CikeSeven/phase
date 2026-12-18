import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/utils/id.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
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
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/token_usage.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/memory_consolidation_repository.dart';
import 'package:phase/data/repositories/memory_governance.dart';
import 'package:phase/data/repositories/memory_repository.dart';
import 'package:phase/data/repositories/model_request_repository.dart';
import 'package:phase/data/repositories/personalization_repository.dart';
import 'package:phase/data/repositories/provider_profile_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/memory/dreaming/dreaming_scheduler.dart';
import 'package:phase/features/memory/dreaming/memory_consolidator.dart';
import 'package:phase/providers/ai_provider.dart';

import '../../support/fake_secure_storage.dart';

class _ScriptedProvider implements AiProvider {
  _ScriptedProvider(this.onRequest);

  final Future<String> Function(ChatRequest request) onRequest;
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
    yield const ResponseEnd();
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
}
