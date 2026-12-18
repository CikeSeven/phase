import 'dart:io';

import 'package:drift/drift.dart' show Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/conversation_search_fts.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/assistant.dart';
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
import 'package:phase/data/models/token_usage.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/cross_conversation_queries.dart';
import 'package:phase/data/repositories/memory_consolidation_repository.dart';
import 'package:phase/data/repositories/memory_repository.dart';
import 'package:phase/data/repositories/model_request_repository.dart';
import 'package:phase/data/repositories/personalization_repository.dart';
import 'package:phase/data/repositories/provider_profile_repository.dart';
import 'package:phase/data/repositories/queued_message_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/chat/chat_message_queue.dart';
import 'package:phase/features/chat/chat_model_selection.dart';
import 'package:phase/features/chat/conversation_title_generator.dart';
import 'package:phase/features/memory/dreaming/memory_consolidator.dart';
import 'package:phase/providers/ai_provider.dart';

import '../../support/fake_secure_storage.dart';

const _hexKey =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

class _RecordingAiProvider implements AiProvider {
  _RecordingAiProvider(this._responseText);

  final String _responseText;
  final List<ChatRequest> requests = [];

  @override
  ApiProtocol get protocol => ApiProtocol.openaiCompletions;

  @override
  Future<List<ProfileModel>> listModels() async => const [];

  @override
  Stream<ChatChunk> streamChat(ChatRequest request) async* {
    requests.add(request);
    yield const PartStart(partId: 't1', kind: PartKind.text);
    yield TextDelta(partId: 't1', text: _responseText);
    yield PartEnd(
      partId: 't1',
      part: TextPart(text: _responseText, partId: 't1'),
    );
    yield const UsageChunk(
      usage: TokenUsage(promptTokens: 200, outputTokens: 40, totalTokens: 240),
    );
    yield const ResponseModel('mini-model');
    yield const ResponseEnd(complete: true);
  }
}

String _flattenRequestPayload(ChatRequest request) {
  final out = StringBuffer(request.systemPrompt);
  for (final msg in request.messages) {
    for (final part in msg.parts) {
      if (part is ResolvedText) {
        out
          ..write('\n')
          ..write(part.text);
      }
    }
  }
  return out.toString();
}

Future<Set<String>> _indexedMessageIds(AppDatabase db) async {
  final ftsRows = await db
      .customSelect('SELECT message_id FROM message_search_fts')
      .get();
  final mapRows = await db
      .customSelect('SELECT message_id FROM message_search_fts_index')
      .get();
  final ftsIds = {for (final r in ftsRows) r.read<String>('message_id')};
  final mapIds = {for (final r in mapRows) r.read<String>('message_id')};
  expect(ftsIds, mapIds, reason: 'FTS 虚表与辅助映射表应保持一致');
  return ftsIds;
}

Future<bool> _ftsContainsToken(AppDatabase db, String token) async {
  final expr = buildFtsMatchQuery(token);
  if (expr == null) return false;
  final rows = await db
      .customSelect(
        'SELECT message_id FROM message_search_fts WHERE message_search_fts MATCH ?',
        variables: [Variable.withString(expr)],
      )
      .get();
  return rows.isNotEmpty;
}

void main() {
  late Directory dir;
  late String dbPath;
  late AppDatabase db;
  late WorkspaceRepository workspaces;
  late ConversationRepository conversations;
  late QueuedMessageRepository queuedMessages;
  late AssistantRepository assistants;
  late MemoryRepository memories;
  late PersonalizationRepository personalization;
  late MemoryConsolidationRepository consolidation;
  late ModelRequestRepository requests;
  late ProviderProfileRepository profiles;
  late SecureKeyStorage keys;
  late ProviderProfile primaryProfile;

  void bindRepositories(AppDatabase nextDb) {
    db = nextDb;
    workspaces = WorkspaceRepository(db, dir);
    conversations = ConversationRepository(db, workspaces: workspaces);
    queuedMessages = QueuedMessageRepository(db);
    assistants = AssistantRepository(db);
    memories = MemoryRepository(db);
    personalization = PersonalizationRepository(db);
    consolidation = MemoryConsolidationRepository(db);
    requests = ModelRequestRepository(db);
    profiles = ProviderProfileRepository(db, keys);
  }

  Future<void> simulateRestart() async {
    await db.close();
    final reopened = openAppDatabase(
      path: dbPath,
      hexKey: _hexKey,
      background: false,
    );
    bindRepositories(reopened);
  }

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('phase_temp_isolation');
    dbPath = p.join(dir.path, 'phase.sqlite');
    keys = SecureKeyStorage(FakeSecureStorage({'api_key_p-main': 'sk-test'}));
    bindRepositories(
      openAppDatabase(path: dbPath, hexKey: _hexKey, background: false),
    );

    primaryProfile = ProviderProfile(
      id: 'p-main',
      name: '主服务商',
      protocol: ApiProtocol.openaiCompletions,
      baseUrl: 'https://primary.example/v1',
      requiresKey: false,
      defaultModel: 'mini-model',
      models: const [
        ProfileModel(id: 'mini-model', enabled: true, supportsTools: true),
      ],
      createdAt: DateTime(2026, 12, 1),
    );
    await profiles.saveProfile(primaryProfile);

    await assistants.save(
      Assistant(
        id: 'a-shared',
        name: '通用助手',
        systemPrompt: '',
        memoryScope: MemoryScope.assistantAndGlobal,
        contextPolicy: const AssistantContextPolicy(),
        createdAt: DateTime(2026, 12, 1),
      ),
    );

    await personalization.save(
      const GlobalPersonalizationSettings(
        personalizationEnabled: true,
        memoryEnabled: true,
        memoryReadScope: MemoryAccessScope.assistantProjectAndGlobal,
        memoryWriteScope: MemoryAccessScope.assistantProjectAndGlobal,
        memoryWriteApproval: ToolPolicy.allow,
        dreaming: DreamingConfig(
          updateMode: MemoryUpdateMode.autoUpdate,
          allowCrossProvider: true,
          messageThreshold: 2,
          dailyCostLimitUsd: 2.0,
        ),
      ),
    );
  });

  tearDown(() async {
    await db.close();
    if (dir.existsSync()) {
      dir.deleteSync(recursive: true);
    }
  });

  test('普通 A → 临时 B（含流式完成与队列重启恢复） → 普通 C：重复切换、重启、复制/分叉与全量重建 FTS 后原线程可见 B 且 FTS 永不含 B', () async {
    final baseTime = DateTime(2026, 12, 15, 10, 0);
    final conv = await conversations.createConversation(
      title: '架构评审主线主题',
      assistantId: 'a-shared',
      modelSelectionOverride: const ModelSelection(
        profileId: 'p-main',
        modelId: 'mini-model',
      ),
    );

    // 1. 普通消息 A（用户 + 助手）
    final msgAUser = await conversations.appendMessage(
      ChatMessage(
        id: 'msg-a-user',
        conversationId: conv.id,
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '普通消息 ALPHA_NORM 讨论本地存储选型')],
        createdAt: baseTime,
      ),
    );
    final msgAAssistant = await conversations.appendMessage(
      ChatMessage(
        id: 'msg-a-assistant',
        conversationId: conv.id,
        parentId: msgAUser.id,
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '普通回复 ALPHA_REPLY 决定采用加密 SQLite')],
        createdAt: baseTime.add(const Duration(seconds: 5)),
      ),
    );
    expect(msgAUser.wasTemporary, isFalse);
    expect(msgAAssistant.wasTemporary, isFalse);
    expect(await _ftsContainsToken(db, 'ALPHA_NORM'), isTrue);

    // 2. 切临时模式并写入临时消息 B（含流式开始→完成、入队/插话与重启恢复）
    await conversations.setTemporary(conv.id, isTemporary: true);
    expect(await _ftsContainsToken(db, 'ALPHA_NORM'), isFalse);

    final msgBUser = await conversations.appendMessage(
      ChatMessage(
        id: 'msg-b-user',
        conversationId: conv.id,
        parentId: msgAAssistant.id,
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '临时秘密 BETA_DIRECT_SECRET 银行卡密码 8899')],
        createdAt: baseTime.add(const Duration(seconds: 10)),
      ),
    );
    expect(msgBUser.wasTemporary, isTrue);

    // 流式写入后收口完成，确认流式完成仍保持 wasTemporary == true 且不进 FTS
    final msgBStreaming = await conversations.appendMessage(
      ChatMessage(
        id: 'msg-b-stream-assistant',
        conversationId: conv.id,
        parentId: msgBUser.id,
        role: ChatRole.assistant,
        status: MessageStatus.streaming,
        parts: const [TextPart(text: '')],
        createdAt: baseTime.add(const Duration(seconds: 15)),
      ),
    );
    expect(msgBStreaming.wasTemporary, isTrue);
    await conversations.updateMessage(
      messageId: msgBStreaming.id,
      status: MessageStatus.completed,
      parts: const [TextPart(text: '临时流式回复 BETA_STREAM_SECRET 已记下保密编号')],
    );

    // 在临时模式下写入排队消息与引导插话（即使调用方传 wasTemporary: false 也必须按会话临时态持久化为 true）
    final queuedB = QueuedChatMessage(
      id: 'msg-b-queued',
      conversationId: conv.id,
      text: '临时排队消息 BETA_QUEUE_SECRET 切勿外泄',
      createdAt: baseTime.add(const Duration(seconds: 20)),
      kind: QueuedMessageKind.queue,
      wasTemporary: false,
    );
    final steerB = QueuedChatMessage(
      id: 'msg-b-steer',
      conversationId: conv.id,
      text: '临时插话消息 BETA_STEER_SECRET 隐私补充',
      createdAt: baseTime.add(const Duration(seconds: 21)),
      kind: QueuedMessageKind.steering,
      wasTemporary: false,
    );
    await queuedMessages.upsert(queuedB, position: 0);
    await queuedMessages.upsert(steerB, position: 1);

    // 模拟重启 #1：重新打开加密库并恢复持久化队列
    await simulateRestart();
    final recoveredQueues = await queuedMessages.loadAllForRestartRecovery();
    final convQueue = recoveredQueues[conv.id];
    expect(convQueue, isNotNull);
    expect(convQueue!.paused, isTrue);
    expect(convQueue.pendingSteers, isEmpty);
    expect(convQueue.queuedMessages, hasLength(2));
    for (final item in convQueue.queuedMessages) {
      expect(item.wasTemporary, isTrue, reason: '重启恢复后的临时排队项须保留临时标记');
    }

    // 3. 切回普通模式后消费重启恢复的临时排队消息，再写入普通消息 C
    await conversations.setTemporary(conv.id, isTemporary: false);

    final restoredQueuedB = convQueue.queuedMessages.firstWhere(
      (m) => m.id == queuedB.id,
    );
    final consumed = await queuedMessages.consumeAndPersistMessageTx(
      queued: restoredQueuedB,
      parentId: msgBStreaming.id,
      parts: [TextPart(text: restoredQueuedB.text)],
    );
    expect(consumed.inserted, isTrue);
    expect(
      consumed.message.wasTemporary,
      isTrue,
      reason: '临时模式入队的排队消息切回普通模式后消费落库仍须为 wasTemporary == true',
    );
    // 清理另一条未消费的临时插话队列项
    await queuedMessages.deleteById(steerB.id);

    // 针对临时排队消息生成的助手回复（即使会话已恢复普通模式，沿父消息继承临时标记）
    final msgBQueuedAssistant = await conversations.appendMessage(
      ChatMessage(
        id: 'msg-b-queued-assistant',
        conversationId: conv.id,
        parentId: consumed.message.id,
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '临时队列回复 BETA_QUEUE_REPLY 仅当前可见')],
        createdAt: baseTime.add(const Duration(seconds: 25)),
      ),
    );
    expect(msgBQueuedAssistant.wasTemporary, isTrue);

    // 写入普通消息 C（用户 + 助手）
    final msgCUser = await conversations.appendMessage(
      ChatMessage(
        id: 'msg-c-user',
        conversationId: conv.id,
        parentId: msgBQueuedAssistant.id,
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '普通消息 GAMMA_NORM 确定周五晚发布上线窗口')],
        createdAt: baseTime.add(const Duration(seconds: 30)),
      ),
    );
    final msgCAssistant = await conversations.appendMessage(
      ChatMessage(
        id: 'msg-c-assistant',
        conversationId: conv.id,
        parentId: msgCUser.id,
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '普通回复 GAMMA_REPLY 已确认发布检查清单')],
        createdAt: baseTime.add(const Duration(seconds: 35)),
      ),
    );
    expect(msgCUser.wasTemporary, isFalse);
    expect(msgCAssistant.wasTemporary, isFalse);

    // 4. 重复切换临时模式 + 编辑临时消息 + 模拟重启 #2
    await conversations.setTemporary(conv.id, isTemporary: true);
    await conversations.setTemporary(conv.id, isTemporary: false);
    await conversations.setTemporary(conv.id, isTemporary: true);
    await conversations.setTemporary(conv.id, isTemporary: false);

    // 编辑临时消息后，wasTemporary 不可被清除且绝不入 FTS
    await conversations.updateMessage(
      messageId: msgBUser.id,
      status: MessageStatus.completed,
      parts: const [TextPart(text: '编辑后的临时秘密 BETA_DIRECT_SECRET 银行卡密码 8899')],
    );

    await simulateRestart();

    // 验证原会话聊天线程完整可见 A、B、C，且 B 永久保持 wasTemporary == true
    final thread = (await conversations.getThread(conv.id))!;
    expect(thread.conversation.isTemporary, isFalse);
    expect(thread.branch.map((m) => m.id).toList(), [
      msgAUser.id,
      msgAAssistant.id,
      msgBUser.id,
      msgBStreaming.id,
      queuedB.id,
      msgBQueuedAssistant.id,
      msgCUser.id,
      msgCAssistant.id,
    ]);
    final byId = {for (final m in thread.branch) m.id: m};
    expect(byId[msgAUser.id]!.wasTemporary, isFalse);
    expect(byId[msgAAssistant.id]!.wasTemporary, isFalse);
    expect(byId[msgBUser.id]!.wasTemporary, isTrue);
    expect(byId[msgBStreaming.id]!.wasTemporary, isTrue);
    expect(byId[queuedB.id]!.wasTemporary, isTrue);
    expect(byId[msgBQueuedAssistant.id]!.wasTemporary, isTrue);
    expect(byId[msgCUser.id]!.wasTemporary, isFalse);
    expect(byId[msgCAssistant.id]!.wasTemporary, isFalse);

    // 5. 复制会话与分叉会话，验证 B 在新会话中同样永久保持 wasTemporary == true
    final duplicated = await conversations.duplicateConversation(conv.id);
    final forked = await conversations.forkConversation(
      conv.id,
      untilMessageId: msgCAssistant.id,
    );
    final dupThread = (await conversations.getThread(duplicated.id))!;
    final forkThread = (await conversations.getThread(forked.id))!;

    for (final cloned in [dupThread, forkThread]) {
      expect(cloned.branch, hasLength(8));
      for (final msg in cloned.branch) {
        final isBeta = msg.text.contains('BETA_');
        expect(
          msg.wasTemporary,
          isBeta,
          reason: '复制/分叉会话消息临时标记应与源消息严格一致：${msg.text}',
        );
      }
    }

    // 6. 调用 backfillMessageSearchFts 全量重建索引，验证所有原/复制/分叉会话的 B 均不在 FTS 中
    await backfillMessageSearchFts(db);
    final indexedIds = await _indexedMessageIds(db);
    final allTempMsgIds = <String>{
      for (final t in [thread, dupThread, forkThread])
        for (final m in t.messages)
          if (m.wasTemporary) m.id,
    };
    expect(allTempMsgIds, hasLength(12));
    expect(indexedIds.intersection(allTempMsgIds), isEmpty);
    expect(
      indexedIds,
      containsAll([
        msgAUser.id,
        msgAAssistant.id,
        msgCUser.id,
        msgCAssistant.id,
      ]),
    );

    for (final secretToken in const [
      'BETA_DIRECT_SECRET',
      'BETA_STREAM_SECRET',
      'BETA_QUEUE_SECRET',
      'BETA_QUEUE_REPLY',
    ]) {
      expect(
        await _ftsContainsToken(db, secretToken),
        isFalse,
        reason: 'FTS 重建后绝不可包含临时词元 $secretToken',
      );
    }
    expect(await _ftsContainsToken(db, 'ALPHA_NORM'), isTrue);
    expect(await _ftsContainsToken(db, 'GAMMA_NORM'), isTrue);
  });

  test('跨会话查询 searchAuthorizedConversations 与 listRecentAuthorizedDigests 均永久排除临时消息 B', () async {
    final baseTime = DateTime(2026, 12, 15, 14, 0);
    final conv = await conversations.createConversation(
      title: '跨会话隔离测试主线',
      assistantId: 'a-shared',
    );
    final otherConv = await conversations.createConversation(
      title: '另一会话观察者',
      assistantId: 'a-shared',
    );

    final msgAUser = await conversations.appendMessage(
      ChatMessage(
        id: 'cross-a-user',
        conversationId: conv.id,
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '普通消息 ALPHA_CROSS 讨论缓存策略')],
        createdAt: baseTime,
      ),
    );
    await conversations.setTemporary(conv.id, isTemporary: true);
    final msgBUser = await conversations.appendMessage(
      ChatMessage(
        id: 'cross-b-user',
        conversationId: conv.id,
        parentId: msgAUser.id,
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '临时秘密 BETA_CROSS_SECRET 切勿跨会话可见')],
        createdAt: baseTime.add(const Duration(seconds: 5)),
      ),
    );
    final msgBAssistant = await conversations.appendMessage(
      ChatMessage(
        id: 'cross-b-assistant',
        conversationId: conv.id,
        parentId: msgBUser.id,
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '临时回复 BETA_CROSS_REPLY 严格隔离')],
        createdAt: baseTime.add(const Duration(seconds: 10)),
      ),
    );
    await conversations.setTemporary(conv.id, isTemporary: false);
    final msgCUser = await conversations.appendMessage(
      ChatMessage(
        id: 'cross-c-user',
        conversationId: conv.id,
        parentId: msgBAssistant.id,
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '普通消息 GAMMA_CROSS 确定周一评审')],
        createdAt: baseTime.add(const Duration(seconds: 15)),
      ),
    );
    await conversations.appendMessage(
      ChatMessage(
        id: 'cross-c-assistant',
        conversationId: conv.id,
        parentId: msgCUser.id,
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '普通回复 GAMMA_CROSS_REPLY 周一十点评审')],
        createdAt: baseTime.add(const Duration(seconds: 20)),
      ),
    );

    // 1. searchAuthorizedConversations 正文 FTS 检索：绝不命中临时消息，正常命中普通消息 C
    for (final secretQuery in const ['BETA_CROSS_SECRET', 'BETA_CROSS_REPLY']) {
      final secretHits = await searchAuthorizedConversations(
        db,
        secretQuery,
        currentConversationId: otherConv.id,
        currentAssistantId: 'a-shared',
        currentProjectId: null,
        accessScope: MemoryAccessScope.assistantProjectAndGlobal,
      );
      expect(
        secretHits,
        isEmpty,
        reason: 'searchAuthorizedConversations 绝不可命中临时消息 $secretQuery',
      );
    }

    final normalHits = await searchAuthorizedConversations(
      db,
      'GAMMA_CROSS',
      currentConversationId: otherConv.id,
      currentAssistantId: 'a-shared',
      currentProjectId: null,
      accessScope: MemoryAccessScope.assistantProjectAndGlobal,
    );
    expect(normalHits.map((h) => h.conversationId), contains(conv.id));

    // 2. listRecentAuthorizedDigests 必须排除所有临时消息 B（只含普通消息 A/C）
    final digests = await listRecentAuthorizedDigests(
      db,
      currentConversationId: otherConv.id,
      currentAssistantId: 'a-shared',
      currentProjectId: null,
      accessScope: MemoryAccessScope.assistantProjectAndGlobal,
      limit: 10,
    );
    expect(digests.map((d) => d.conversation.id), contains(conv.id));
    final mainDigest = digests.firstWhere((d) => d.conversation.id == conv.id);
    expect(
      mainDigest.summaryText,
      isNot(contains('BETA_CROSS')),
      reason:
          'listRecentAuthorizedDigests 绝不可包含临时消息 B（实际：${mainDigest.summaryText}）',
    );
    expect(
      mainDigest.summaryText.contains('ALPHA_CROSS') ||
          mainDigest.summaryText.contains('GAMMA_CROSS'),
      isTrue,
    );

    // 3. 标题回退场景：若某会话末尾最后一条恰为临时消息，标题命中也不能把临时正文当 snippet 返回
    final tailTempConv = await conversations.createConversation(
      title: '独特标题锚点OMEGA_TITLE',
      assistantId: 'a-shared',
    );
    final tailNorm = await conversations.appendMessage(
      ChatMessage(
        id: 'tail-norm-1',
        conversationId: tailTempConv.id,
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '普通前文 OMEGA_NORMAL')],
        createdAt: baseTime,
      ),
    );
    await conversations.setTemporary(tailTempConv.id, isTemporary: true);
    await conversations.appendMessage(
      ChatMessage(
        id: 'tail-temp-1',
        conversationId: tailTempConv.id,
        parentId: tailNorm.id,
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '末尾临时隐私 OMEGA_TEMP_LEAK')],
        createdAt: baseTime.add(const Duration(seconds: 5)),
      ),
    );
    await conversations.setTemporary(tailTempConv.id, isTemporary: false);

    final titleHits = await searchAuthorizedConversations(
      db,
      'OMEGA_TITLE',
      currentConversationId: otherConv.id,
      currentAssistantId: 'a-shared',
      currentProjectId: null,
      accessScope: MemoryAccessScope.assistantProjectAndGlobal,
    );
    for (final hit in titleHits) {
      expect(
        hit.snippet,
        isNot(contains('OMEGA_TEMP_LEAK')),
        reason: '标题回退命中绝不可泄漏末尾临时消息正文',
      );
    }
  });

  test('后台 Dreaming 整理增量扫描与入队只含 C，绝不含临时消息 B（含删除检查点与切换分支场景）', () async {
    final provider = _RecordingAiProvider('{"operations":[]}');
    MemoryConsolidator createConsolidator() => MemoryConsolidator(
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

    final baseTime = DateTime(2026, 12, 16, 9, 0);
    final conv = await conversations.createConversation(
      title: '整理边界会话',
      assistantId: 'a-shared',
      modelSelectionOverride: const ModelSelection(
        profileId: 'p-main',
        modelId: 'mini-model',
      ),
    );

    // 1. 普通消息 A
    final msgAUser = await conversations.appendMessage(
      ChatMessage(
        id: 'd-a-user',
        conversationId: conv.id,
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '普通前文 DREAM_ALPHA 喜欢深色主题')],
        createdAt: baseTime,
      ),
    );
    final msgAAssistant = await conversations.appendMessage(
      ChatMessage(
        id: 'd-a-assistant',
        conversationId: conv.id,
        parentId: msgAUser.id,
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '收到 DREAM_ALPHA_REPLY 深色主题偏好')],
        createdAt: baseTime.add(const Duration(seconds: 5)),
      ),
    );

    // 2. 临时消息 B
    await conversations.setTemporary(conv.id, isTemporary: true);
    final msgBUser = await conversations.appendMessage(
      ChatMessage(
        id: 'd-b-user',
        conversationId: conv.id,
        parentId: msgAAssistant.id,
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '临时私密 DREAM_BETA_SECRET 绝不可进整理')],
        createdAt: baseTime.add(const Duration(seconds: 10)),
      ),
    );
    final msgBAssistant = await conversations.appendMessage(
      ChatMessage(
        id: 'd-b-assistant',
        conversationId: conv.id,
        parentId: msgBUser.id,
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '临时私密回复 DREAM_BETA_REPLY')],
        createdAt: baseTime.add(const Duration(seconds: 15)),
      ),
    );

    // 3. 切回普通模式（在 B 处锚定检查点）并写入普通消息 C
    await conversations.setTemporary(conv.id, isTemporary: false);
    final checkpointAfterExit = await consolidation.getCheckpoint(conv.id);
    expect(checkpointAfterExit, isNotNull);
    expect(checkpointAfterExit!.lastMessageId, msgBAssistant.id);

    final msgCUser = await conversations.appendMessage(
      ChatMessage(
        id: 'd-c-user',
        conversationId: conv.id,
        parentId: msgBAssistant.id,
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '普通增量 DREAM_GAMMA 我每天九点站会')],
        createdAt: baseTime.add(const Duration(seconds: 20)),
      ),
    );
    final msgCAssistant = await conversations.appendMessage(
      ChatMessage(
        id: 'd-c-assistant',
        conversationId: conv.id,
        parentId: msgCUser.id,
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '好的 DREAM_GAMMA_REPLY 已记下站会时间')],
        createdAt: baseTime.add(const Duration(seconds: 25)),
      ),
    );

    // 场景 1：正常增量扫描与入队仅含 C（不含 A，更不含 B）
    final consolidator = createConsolidator();
    final job1 = await consolidator.enqueueConversationIfEligible(
      conv.id,
      ignoreThreshold: true,
    );
    expect(job1, isNotNull);
    expect(job1!.messageIds, [msgCUser.id, msgCAssistant.id]);
    await consolidator.drainQueue();
    expect(provider.requests, hasLength(1));
    final payload1 = _flattenRequestPayload(provider.requests.last);
    expect(payload1, contains('DREAM_GAMMA'));
    expect(payload1, isNot(contains('DREAM_BETA_')));

    // 场景 2：删除检查点后新增普通消息 C2，全量扫描分支依然绝不含临时消息 B
    await (db.delete(
      db.memoryConsolidationCheckpoints,
    )..where((t) => t.conversationId.equals(conv.id))).go();
    final msgC2User = await conversations.appendMessage(
      ChatMessage(
        id: 'd-c2-user',
        conversationId: conv.id,
        parentId: msgCAssistant.id,
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '普通补充 DREAM_GAMMA_2 使用 Go 写网关')],
        createdAt: baseTime.add(const Duration(seconds: 30)),
      ),
    );
    final job2 = await consolidator.enqueueConversationIfEligible(
      conv.id,
      ignoreThreshold: true,
    );
    expect(job2, isNotNull);
    expect(
      job2!.messageIds,
      containsAll([
        msgAUser.id,
        msgAAssistant.id,
        msgCUser.id,
        msgCAssistant.id,
        msgC2User.id,
      ]),
    );
    expect(job2.messageIds, isNot(contains(msgBUser.id)));
    expect(job2.messageIds, isNot(contains(msgBAssistant.id)));
    await consolidator.drainQueue();
    expect(provider.requests, hasLength(2));
    final payload2 = _flattenRequestPayload(provider.requests.last);
    expect(payload2, contains('DREAM_GAMMA_2'));
    expect(payload2, isNot(contains('DREAM_BETA_')));

    // 场景 3：从临时消息 B 之后分叉新分支并切换至该分支、删除检查点，依然绝不含 B
    final branchUser = await conversations.appendMessage(
      ChatMessage(
        id: 'd-branch-c3-user',
        conversationId: conv.id,
        parentId: msgBAssistant.id,
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '新分支普通消息 DREAM_BRANCH_C3 改为每周一评审')],
        createdAt: baseTime.add(const Duration(seconds: 35)),
      ),
    );
    final branchAssistant = await conversations.appendMessage(
      ChatMessage(
        id: 'd-branch-c3-assistant',
        conversationId: conv.id,
        parentId: branchUser.id,
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '新分支回复 DREAM_BRANCH_C3_REPLY')],
        createdAt: baseTime.add(const Duration(seconds: 40)),
      ),
    );
    await conversations.setCurrentMessage(conv.id, branchAssistant.id);
    await (db.delete(
      db.memoryConsolidationCheckpoints,
    )..where((t) => t.conversationId.equals(conv.id))).go();

    final job3 = await consolidator.enqueueConversationIfEligible(
      conv.id,
      ignoreThreshold: true,
    );
    expect(job3, isNotNull);
    expect(job3!.messageIds, [
      msgAUser.id,
      msgAAssistant.id,
      branchUser.id,
      branchAssistant.id,
    ]);
    expect(job3.messageIds, isNot(contains(msgBUser.id)));
    expect(job3.messageIds, isNot(contains(msgBAssistant.id)));
    await consolidator.drainQueue();
    expect(provider.requests, hasLength(3));
    final payload3 = _flattenRequestPayload(provider.requests.last);
    expect(payload3, contains('DREAM_BRANCH_C3'));
    expect(payload3, isNot(contains('DREAM_BETA_')));
  });

  test('ConversationTitleGenerator 跳过临时首轮，恢复普通模式后不会把临时内容作为会话标题', () async {
    final provider = _RecordingAiProvider('不该生成的隐私标题');
    final generator = ConversationTitleGenerator(
      conversations: conversations,
      requests: requests,
      keys: keys,
      buildProvider: (_, _) => provider,
    );
    final selection = ChatModelSelection(
      profile: primaryProfile,
      model: 'mini-model',
      supportsReasoning: false,
      supportsImages: false,
      supportsTools: true,
      effort: ReasoningEffort.off,
    );

    AgentRun buildRun(String conversationId, String inputMessageId) => AgentRun(
      id: 'run-$conversationId',
      conversationId: conversationId,
      inputMessageId: inputMessageId,
      configuration: RunConfiguration(
        connection: RunConnection(
          profileId: primaryProfile.id,
          protocol: primaryProfile.protocol.name,
          baseUrl: primaryProfile.baseUrl,
          requiresKey: primaryProfile.requiresKey,
        ),
        modelSelection: const ModelSelection(
          profileId: 'p-main',
          modelId: 'mini-model',
        ),
        systemPrompt: '',
      ),
      status: RunStatus.completed,
      maxTurns: 4,
      createdAt: DateTime(2026, 12, 16, 11, 0),
    );

    // 1. 临时会话首轮：默认标题应为中性标题，临时态与切回普通态后均跳过标题生成
    final tempConv = await conversations.createConversation(isTemporary: true);
    final tempUser = await conversations.appendMessage(
      ChatMessage(
        id: 'title-temp-u1',
        conversationId: tempConv.id,
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '临时首轮机密 TEMP_TITLE_SECRET 账号信息')],
        createdAt: DateTime(2026, 12, 16, 11, 0),
      ),
      updateTitle: true,
    );
    await conversations.appendMessage(
      ChatMessage(
        id: 'title-temp-a1',
        conversationId: tempConv.id,
        parentId: tempUser.id,
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '已收到临时首轮内容')],
        createdAt: DateTime(2026, 12, 16, 11, 0, 5),
      ),
    );
    expect(
      (await conversations.getThread(tempConv.id))!.conversation.title,
      ConversationRepository.neutralTemporaryConversationTitle,
    );

    await generator.generate(
      run: buildRun(tempConv.id, tempUser.id),
      selection: selection,
    );
    expect(provider.requests, isEmpty);
    expect(
      (await conversations.getThread(tempConv.id))!.conversation.title,
      ConversationRepository.neutralTemporaryConversationTitle,
    );

    // 切回普通模式后再次触发，仍因首轮 wasTemporary == true 被跳过
    await conversations.setTemporary(tempConv.id, isTemporary: false);
    await generator.generate(
      run: buildRun(tempConv.id, tempUser.id),
      selection: selection,
    );
    expect(provider.requests, isEmpty);
    expect(
      (await conversations.getThread(tempConv.id))!.conversation.title,
      ConversationRepository.neutralTemporaryConversationTitle,
    );

    // 2. 若旧标题曾泄露临时首轮原文，退出临时模式时应自动净化回中性标题且不再发给模型
    await conversations.renameConversation(
      tempConv.id,
      '临时首轮机密 TEMP_TITLE_SECRET 账号信息',
    );
    await conversations.setTemporary(tempConv.id, isTemporary: true);
    await conversations.setTemporary(tempConv.id, isTemporary: false);
    final sanitizedTitle = (await conversations.getThread(tempConv.id))!
        .conversation
        .title;
    expect(
      sanitizedTitle,
      ConversationRepository.neutralTemporaryConversationTitle,
    );
    expect(sanitizedTitle, isNot(contains('TEMP_TITLE_SECRET')));

    // 3. 对照组：纯普通会话首轮应正常调用模型并写入生成标题
    final normalProvider = _RecordingAiProvider('SQLCipher 迁移总结');
    final normalGenerator = ConversationTitleGenerator(
      conversations: conversations,
      requests: requests,
      keys: keys,
      buildProvider: (_, _) => normalProvider,
    );
    final normalConv = await conversations.createConversation();
    final normalUser = await conversations.appendMessage(
      ChatMessage(
        id: 'title-norm-u1',
        conversationId: normalConv.id,
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '请总结 SQLCipher 升级测试要点')],
        createdAt: DateTime(2026, 12, 16, 12, 0),
      ),
      updateTitle: true,
    );
    await conversations.appendMessage(
      ChatMessage(
        id: 'title-norm-a1',
        conversationId: normalConv.id,
        parentId: normalUser.id,
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '重点核验回滚、幂等与新建库结构一致。')],
        createdAt: DateTime(2026, 12, 16, 12, 0, 5),
      ),
    );
    await normalGenerator.generate(
      run: buildRun(normalConv.id, normalUser.id),
      selection: selection,
    );
    expect(normalProvider.requests, hasLength(1));
    expect(
      (await conversations.getThread(normalConv.id))!.conversation.title,
      'SQLCipher 迁移总结',
    );
  });
}
