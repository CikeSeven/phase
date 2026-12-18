import 'dart:convert';
import 'dart:io';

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
}
