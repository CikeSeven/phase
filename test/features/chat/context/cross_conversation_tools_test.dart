import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/utils/id.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/assistant.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/context_summary.dart';
import 'package:phase/data/models/memory_entry.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/personalization.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/repositories/agent_context_repository.dart';
import 'package:phase/data/repositories/agent_run_repository.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/conversation_digest_cache.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/cross_conversation_queries.dart';
import 'package:phase/data/repositories/memory_governance.dart';
import 'package:phase/data/repositories/memory_repository.dart';
import 'package:phase/data/repositories/personalization_repository.dart';
import 'package:phase/data/repositories/project_repository.dart';
import 'package:phase/data/repositories/tool_call_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/chat/context/awareness/context_awareness_models.dart';
import 'package:phase/features/chat/context/awareness/context_orchestrator.dart';
import 'package:phase/features/chat/context/awareness/context_sources.dart';
import 'package:phase/features/chat/context/context_builder.dart';
import 'package:phase/features/chat/context/cross_conversation_tools.dart';
import 'package:phase/features/chat/context/read_history_tool.dart';
import 'package:phase/features/chat/context/tool_history_authorization.dart';
import 'package:phase/features/memory/memory_embedding_service.dart';
import 'package:phase/features/memory/memory_tools.dart';
import 'package:phase/features/tools/tool.dart';

class _NoopToolStorage implements ToolStorage {
  _NoopToolStorage(this.root);
  final String root;

  @override
  String artifactsDirectory(String conversationId) => root;

  @override
  Future<List<Attachment>> attachments(String conversationId) async => const [];

  @override
  Future<Attachment> registerArtifact({
    required String conversationId,
    required String path,
    required String name,
    String? sha256,
    String? extractedTextPath,
    String? extractionError,
  }) => throw UnimplementedError();

  @override
  Future<Attachment> registerBytes({
    required String conversationId,
    required String name,
    required String mimeType,
    required List<int> bytes,
  }) => throw UnimplementedError();
}

void main() {
  late Directory dir;
  late AppDatabase db;
  late WorkspaceRepository workspaces;
  late ConversationRepository conversations;
  late ProjectRepository projects;
  late AssistantRepository assistants;
  late PersonalizationRepository personalization;
  late ToolStorage storage;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('phase_cross_conv');
    db = openAppDatabase(
      path: p.join(dir.path, 'phase.sqlite'),
      hexKey: '0123456789abcdef' * 4,
      background: false,
    );
    workspaces = WorkspaceRepository(db, dir);
    conversations = ConversationRepository(db, workspaces: workspaces);
    projects = ProjectRepository(db, workspaces);
    assistants = AssistantRepository(db);
    personalization = PersonalizationRepository(db);
    storage = _NoopToolStorage(dir.path);
    await assistants.save(
      Assistant(
        id: 'a1',
        name: '主力助手',
        systemPrompt: '',
        memoryScope: MemoryScope.assistantAndGlobal,
        createdAt: DateTime(2026),
      ),
    );
    await assistants.save(
      Assistant(
        id: 'a-private',
        name: '私密助手',
        systemPrompt: '',
        memoryScope: MemoryScope.assistant,
        contextPolicy: const AssistantContextPolicy(
          memoryReadScope: MemoryAccessScope.assistantOnly,
          recentConversationsEnabled: false,
          crossConversationSearchEnabled: false,
        ),
        createdAt: DateTime(2026),
      ),
    );
  });

  tearDown(() async {
    await db.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<String> seedMessage(
    String conversationId,
    String text, {
    ChatRole role = ChatRole.user,
    String? parentId,
    DateTime? createdAt,
    List<MessagePart>? parts,
    MessageStatus status = MessageStatus.completed,
  }) async {
    final msg = await conversations.appendMessage(
      ChatMessage(
        id: generateId(),
        conversationId: conversationId,
        parentId: parentId,
        role: role,
        status: status,
        parts: parts ?? [TextPart(text: text)],
        createdAt: createdAt ?? DateTime.now(),
      ),
    );
    return msg.id;
  }

  test('search_history 与 read_conversation 严守临时/私密/跨项目/停用会话隔离与有界分页', () async {
    // 1. 授权历史会话（同助手非临时）。
    final allowedConv = await conversations.createConversation(
      title: '架构评审记录',
      assistantId: 'a1',
    );
    final allowedMsgId = await seedMessage(
      allowedConv.id,
      '上次架构评审决定使用单二进制 Rust 核心并统一加密数据库迁移',
    );
    String? parent = allowedMsgId;
    for (var i = 0; i < 6; i++) {
      parent = await seedMessage(
        allowedConv.id,
        '补充讨论轮次 #$i：详细说明跨会话分页回读与边界检查。' * 12,
        role: i.isEven ? ChatRole.assistant : ChatRole.user,
        parentId: parent,
      );
    }

    // 2. 临时会话（绝不可出现在搜索或回读中）。
    final tempConv = await conversations.createConversation(
      title: '临时敏感讨论',
      assistantId: 'a1',
      isTemporary: true,
    );
    await seedMessage(tempConv.id, '架构评审绝密内容：临时会话绝不泄露');

    // 3. 单会话暂停参考的会话（绝不可被搜索或回读）。
    final disabledConv = await conversations.createConversation(
      title: '停用参考会话',
      assistantId: 'a1',
      sessionContextPolicy: const SessionContextPolicy(
        personalizationDisabled: true,
      ),
    );
    await seedMessage(disabledConv.id, '架构评审已暂停参考，不可检索');

    // 4. 另一项目会话（不可被非该项目会话跨项目读取）。
    final secretProject = await projects.create('保密项目');
    final otherProjectConv = await conversations.createProjectConversation(
      secretProject.id,
      title: '其他项目会话',
      assistantId: 'a1',
    );
    await seedMessage(otherProjectConv.id, '架构评审专属秘密项目信息');

    // 5. 私密助手会话（关闭了跨会话参考）。
    final privateAssistantConv = await conversations.createConversation(
      title: '私密助手记录',
      assistantId: 'a-private',
    );
    await seedMessage(privateAssistantConv.id, '架构评审私密助手专属内容');

    // 当前活跃会话。
    final currentConv = await conversations.createConversation(
      title: '当前新会话',
      assistantId: 'a1',
    );
    await seedMessage(currentConv.id, '架构评审当前会话自身内容');

    final global = await personalization.load();
    final effective = resolveEffectiveContextPolicy(
      global: global,
      legacyAssistantMemoryScope: MemoryScope.assistantAndGlobal,
    );
    final auth = MemoryToolAuth(
      assistants: assistants,
      personalization: personalization,
      conversations: conversations,
      conversationId: currentConv.id,
      assistantId: 'a1',
      scope: MemoryScope.assistantAndGlobal,
      effectivePolicy: effective,
    );

    final searchTool = SearchHistoryTool(db: db, auth: auth);
    final readTool = ReadConversationTool(
      db: db,
      conversations: conversations,
      auth: auth,
    );
    final ctx = ToolContext(
      conversationId: currentConv.id,
      runId: 'run-1',
      toolCallId: 'tc-1',
      storage: storage,
      attachments: const [],
      workspaceDirectory: dir.path,
    );
    final cancel = RunCancellation();

    // 搜索中文关键词「架构评审」，仅应命中 allowedConv。
    final searchRes = await searchTool.execute({'query': '架构评审'}, ctx, cancel);
    expect(searchRes.ok, isTrue);
    final decoded = jsonDecode(searchRes.content) as Map<String, dynamic>;
    final hits = decoded['hits'] as List;
    final hitConvIds = hits.map((h) => (h as Map)['conversationId']).toSet();
    expect(hitConvIds, {allowedConv.id});

    // read_conversation 按结构化记录有界分页回读，每一页均可独立 JSON 解析。
    final page1 = await readTool.execute(
      {
        'conversationId': allowedConv.id,
        'messageId': allowedMsgId,
        'window': 6,
        'maxBytes': 1024,
      },
      ctx,
      cancel,
    );
    expect(page1.ok, isTrue);
    expect(utf8.encode(page1.content).length, lessThanOrEqualTo(1024));
    final page1Json = jsonDecode(page1.content) as Map<String, dynamic>;
    expect(page1Json['sourceId'], 'conversation:${allowedConv.id}');
    expect(page1Json['conversationId'], allowedConv.id);
    expect(page1Json['conversationTitle'], '架构评审记录');
    final page1Messages = page1Json['messages'] as List;
    expect(page1Messages, isNotEmpty);
    expect(
      (page1Messages.first as Map)['text'] as String,
      contains('单二进制 Rust 核心'),
    );
    expect(page1Json['complete'], isFalse);
    final cursor1 = page1Json['nextCursor'] as String?;
    expect(cursor1, isNotNull);

    final page2 = await readTool.execute(
      {
        'conversationId': allowedConv.id,
        'messageId': allowedMsgId,
        'window': 6,
        'cursor': cursor1,
        'maxBytes': 1024,
      },
      ctx,
      cancel,
    );
    expect(page2.ok, isTrue);
    expect(utf8.encode(page2.content).length, lessThanOrEqualTo(1024));
    final page2Json = jsonDecode(page2.content) as Map<String, dynamic>;
    expect(page2Json['conversationTitle'], '架构评审记录');
    expect(page2Json['messages'], isA<List>());
    expect((page2Json['messages'] as List), isNotEmpty);

    // 越权回读临时/停用/跨项目/私密/自身会话全部拒绝。
    for (final forbiddenId in [
      tempConv.id,
      disabledConv.id,
      otherProjectConv.id,
      privateAssistantConv.id,
      currentConv.id,
      'missing-conv-id',
    ]) {
      final denied = await readTool.execute(
        {'conversationId': forbiddenId},
        ctx,
        cancel,
      );
      expect(denied.ok, isFalse, reason: '应拒绝回读 $forbiddenId');
    }

    // 运行中途关闭全局跨会话开关，实时复核应立即拒绝。
    await personalization.save(
      global.copyWith(
        recall: global.recall.copyWith(crossConversationSearchEnabled: false),
      ),
    );
    expect(await searchTool.currentPolicy(), ToolPolicy.deny);
    expect(await readTool.currentPolicy(), ToolPolicy.deny);
    expect(
      (await searchTool.execute({'query': '架构评审'}, ctx, cancel)).ok,
      isFalse,
    );
  });

  test('SQL 限额前先过滤授权会话、仅检索活跃分支且近期摘要只采信对当前分支有效的已采用摘要', () async {
    // 1. 构造大量未授权临时会话命中同一关键词，确认不会挤占授权会话的搜索名额。
    final tempFlood = await conversations.createConversation(
      title: '临时洪泛会话',
      assistantId: 'a1',
      isTemporary: true,
    );
    String? tempParent;
    for (var i = 0; i < 30; i++) {
      tempParent = await seedMessage(
        tempFlood.id,
        '量子拓扑编译器 临时噪声消息 #$i',
        parentId: tempParent,
      );
    }

    // 2. 构造带分叉的授权会话：旧分支有「旧分支废弃关键词」，活跃分支有「量子拓扑编译器」。
    final branchedConv = await conversations.createConversation(
      title: '分支测试会话',
      assistantId: 'a1',
    );
    final rootId = await seedMessage(branchedConv.id, '初始讨论节点');
    final oldBranchLeaf = await seedMessage(
      branchedConv.id,
      '废弃旧协议：已被用户编辑替换掉的草稿',
      parentId: rootId,
    );
    final activeBranchLeaf = await seedMessage(
      branchedConv.id,
      '量子拓扑编译器：当前活跃分支确定的最终方案',
      parentId: rootId,
    );
    await conversations.setCurrentMessage(branchedConv.id, activeBranchLeaf);

    // 写入两条无效摘要（未采用/旧分支）和检查回退到活跃分支消息预览，再验证有效已采用摘要生效。
    final summaryRepo = AgentContextRepository(db);
    await summaryRepo.save(
      ContextSummary(
        id: 'sum-old-branch',
        conversationId: branchedConv.id,
        runId: 'run-old',
        branchEndId: oldBranchLeaf,
        coveredMessageIds: [rootId, oldBranchLeaf],
        fingerprint: 'fp-old',
        sourceModel: 'm',
        status: SummaryStatus.completed,
        adoption: SummaryAdoption.applied,
        text: '旧分支摘要：绝不应注入',
        createdAt: DateTime(2026, 12, 18, 9),
      ),
    );
    await summaryRepo.save(
      ContextSummary(
        id: 'sum-cancelled',
        conversationId: branchedConv.id,
        runId: 'run-cancel',
        branchEndId: activeBranchLeaf,
        coveredMessageIds: [rootId, activeBranchLeaf],
        fingerprint: 'fp-cancel',
        sourceModel: 'm',
        status: SummaryStatus.cancelled,
        adoption: SummaryAdoption.pending,
        text: '已取消的半截摘要：绝不应注入',
        createdAt: DateTime(2026, 12, 18, 10),
      ),
    );

    final currentConv = await conversations.createConversation(
      title: '当前查询会话',
      assistantId: 'a1',
    );
    await seedMessage(currentConv.id, '查询');

    final global = await personalization.load();
    final effective = resolveEffectiveContextPolicy(
      global: global,
      legacyAssistantMemoryScope: MemoryScope.assistantAndGlobal,
    );
    final auth = MemoryToolAuth(
      assistants: assistants,
      personalization: personalization,
      conversations: conversations,
      conversationId: currentConv.id,
      assistantId: 'a1',
      scope: MemoryScope.assistantAndGlobal,
      effectivePolicy: effective,
    );
    final searchTool = SearchHistoryTool(db: db, auth: auth);
    final readTool = ReadConversationTool(
      db: db,
      conversations: conversations,
      auth: auth,
    );
    final ctx = ToolContext(
      conversationId: currentConv.id,
      runId: 'r-branch',
      toolCallId: 'tc-branch',
      storage: storage,
      attachments: const [],
      workspaceDirectory: dir.path,
    );

    // 即使 limit=1 且临时会话有 30 条命中，仍必须命中授权会话。
    final hitRes = await searchTool.execute(
      {'query': '量子拓扑编译器', 'limit': 1},
      ctx,
      RunCancellation(),
    );
    expect(hitRes.ok, isTrue);
    final hits = (jsonDecode(hitRes.content) as Map)['hits'] as List;
    expect(hits, hasLength(1));
    expect((hits.single as Map)['messageId'], activeBranchLeaf);

    // 搜旧分支独有关键词不应返回无法回读的旧分支消息 ID。
    final oldRes = await searchTool.execute(
      {'query': '废弃旧协议'},
      ctx,
      RunCancellation(),
    );
    expect((jsonDecode(oldRes.content) as Map)['hits'], isEmpty);

    // 返回的活跃分支 messageId 可直接通过 read_conversation 回读。
    final readRes = await readTool.execute(
      {'conversationId': branchedConv.id, 'messageId': activeBranchLeaf},
      ctx,
      RunCancellation(),
    );
    expect(readRes.ok, isTrue);

    // 近期会话摘要忽略旧分支和已取消摘要，回退到活跃分支内容。
    final digestsFallback = await listRecentAuthorizedDigests(
      db,
      currentConversationId: currentConv.id,
      currentAssistantId: 'a1',
      currentProjectId: null,
      accessScope: MemoryAccessScope.assistantAndGlobal,
      query: '量子拓扑编译器',
    );
    expect(digestsFallback, hasLength(1));
    expect(digestsFallback.single.summaryText, contains('当前活跃分支确定的最终方案'));
    expect(digestsFallback.single.summaryText, isNot(contains('旧分支摘要')));
    expect(digestsFallback.single.summaryText, isNot(contains('已取消的半截摘要')));

    // 指纹篡改或失效的摘要不得采用，必须回退到普通活跃分支消息。
    await summaryRepo.save(
      ContextSummary(
        id: 'sum-bad-fp',
        conversationId: branchedConv.id,
        runId: 'run-bad-fp',
        branchEndId: activeBranchLeaf,
        coveredMessageIds: [rootId, activeBranchLeaf],
        fingerprint: 'tampered-invalid-fp',
        sourceModel: 'm',
        status: SummaryStatus.completed,
        adoption: SummaryAdoption.applied,
        text: '被篡改指纹的伪造摘要内容',
        createdAt: DateTime(2026, 12, 18, 10, 30),
      ),
    );
    final digestsBadFp = await listRecentAuthorizedDigests(
      db,
      currentConversationId: currentConv.id,
      currentAssistantId: 'a1',
      currentProjectId: null,
      accessScope: MemoryAccessScope.assistantAndGlobal,
      query: '量子拓扑编译器',
    );
    expect(digestsBadFp.single.summaryText, isNot(contains('被篡改指纹的伪造摘要')));

    // 保存一条针对当前分支、completed + applied 且 SHA-256 指纹完全匹配的摘要后，优先采信该摘要。
    final validFp = const ContextBuilder().fingerprint([
      ResolvedMessage(
        role: ChatRole.user,
        sourceMessageId: rootId,
        parts: const [ResolvedText('初始讨论节点')],
      ),
      ResolvedMessage(
        role: ChatRole.user,
        sourceMessageId: activeBranchLeaf,
        parts: const [ResolvedText('量子拓扑编译器：当前活跃分支确定的最终方案')],
      ),
    ]);
    await summaryRepo.save(
      ContextSummary(
        id: 'sum-valid',
        conversationId: branchedConv.id,
        runId: 'run-valid',
        branchEndId: activeBranchLeaf,
        coveredMessageIds: [rootId, activeBranchLeaf],
        fingerprint: validFp,
        sourceModel: 'm',
        status: SummaryStatus.completed,
        adoption: SummaryAdoption.applied,
        text: '有效已采用摘要：确认量子拓扑编译器设计',
        createdAt: DateTime(2026, 12, 18, 11),
      ),
    );
    final digestsValid = await listRecentAuthorizedDigests(
      db,
      currentConversationId: currentConv.id,
      currentAssistantId: 'a1',
      currentProjectId: null,
      accessScope: MemoryAccessScope.assistantAndGlobal,
      query: '量子拓扑编译器',
    );
    expect(digestsValid.single.summaryText, contains('有效已采用摘要'));
  });

  test('read_conversation 在续读游标时遵循回溯天数，且超长标题下严格遵守 maxBytes 上限', () async {
    final longTitleConv = await conversations.createConversation(
      // 200 个中文字符 = 600 UTF-8 字节，超过 512 字节单页预算。
      title: '超长历史架构讨论标题' * 20,
      assistantId: 'a1',
    );
    final m1 = await seedMessage(longTitleConv.id, '第一段需要分页的架构内容。' * 25);
    await seedMessage(longTitleConv.id, '第二段补充内容。' * 20, parentId: m1);

    // 将目标会话更新时间调整为 15 天前。
    final fifteenDaysAgo = DateTime.now().subtract(const Duration(days: 15));
    await (db.update(db.conversations)
          ..where((t) => t.id.equals(longTitleConv.id)))
        .write(ConversationsCompanion(updatedAt: Value(fifteenDaysAgo)));

    final currentConv = await conversations.createConversation(
      title: '当前会话',
      assistantId: 'a1',
    );
    await seedMessage(currentConv.id, '查询');

    await personalization.save(
      const GlobalPersonalizationSettings(
        recall: ConversationRecallPolicy(lookbackDays: 30),
      ),
    );
    final global = await personalization.load();
    final auth = MemoryToolAuth(
      assistants: assistants,
      personalization: personalization,
      conversations: conversations,
      conversationId: currentConv.id,
      assistantId: 'a1',
      scope: MemoryScope.assistantAndGlobal,
      effectivePolicy: resolveEffectiveContextPolicy(
        global: global,
        legacyAssistantMemoryScope: MemoryScope.assistantAndGlobal,
      ),
    );
    final readTool = ReadConversationTool(
      db: db,
      conversations: conversations,
      auth: auth,
    );
    final ctx = ToolContext(
      conversationId: currentConv.id,
      runId: 'r-cap',
      toolCallId: 'tc-cap',
      storage: storage,
      attachments: const [],
      workspaceDirectory: dir.path,
    );

    // maxBytes=512 且标题极长时：要么裁剪标题后严格 <= 512 字节返回，要么明确报错，绝不超限返回成功。
    final page1 = await readTool.execute(
      {'conversationId': longTitleConv.id, 'maxBytes': 512},
      ctx,
      RunCancellation(),
    );
    expect(page1.ok, isTrue);
    expect(utf8.encode(page1.content).length, lessThanOrEqualTo(512));
    final page1Map = jsonDecode(page1.content) as Map<String, dynamic>;
    final cursor = page1Map['nextCursor'] as String?;
    expect(cursor, isNotNull);

    // 将回溯天数缩短为 7 天后，即使带已有 cursor 续读也必须立即拒绝。
    await personalization.save(
      global.copyWith(recall: global.recall.copyWith(lookbackDays: 7)),
    );
    final continued = await readTool.execute(
      {'conversationId': longTitleConv.id, 'cursor': cursor, 'maxBytes': 512},
      ctx,
      RunCancellation(),
    );
    expect(continued.ok, isFalse);
    expect(continued.errorCode, 'historyScope');
  });

  test('撤销个性化或切换临时会话后，重放过滤隐藏旧记忆/跨会话工具回执且 read_history 拒绝回读', () async {
    final conv = await conversations.createConversation(
      title: '含历史记忆回执的会话',
      assistantId: 'a1',
    );
    final userMsg = await conversations.appendMessage(
      ChatMessage(
        id: 'msg-u1',
        conversationId: conv.id,
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '帮我查一下以前的记忆和历史会话')],
        createdAt: DateTime(2026, 6, 1, 10),
      ),
    );
    final runRepo = AgentRunRepository(db);
    await runRepo.create(
      AgentRun(
        id: 'run-1',
        conversationId: conv.id,
        assistantId: 'a1',
        inputMessageId: userMsg.id,
        configuration: const RunConfiguration(
          connection: RunConnection(
            profileId: 'p1',
            protocol: 'openaiCompletions',
            baseUrl: 'https://example.test/v1',
            requiresKey: false,
          ),
          modelSelection: ModelSelection(profileId: 'p1', modelId: 'm1'),
          systemPrompt: '',
        ),
        createdAt: DateTime(2026, 6, 1, 10),
      ),
    );
    final assistantMsg = await conversations.appendMessage(
      ChatMessage(
        id: 'msg-a1',
        conversationId: conv.id,
        parentId: userMsg.id,
        runId: 'run-1',
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        parts: const [
          ToolCallPart(toolCallId: 'tc-read-mem'),
          ToolCallPart(toolCallId: 'tc-search-hist'),
        ],
        createdAt: DateTime(2026, 6, 1, 10, 1),
      ),
    );
    final callRepo = ToolCallRepository(db);
    await callRepo.create(
      ToolCallRecord(
        id: 'tc-read-mem',
        runId: 'run-1',
        assistantMessageId: assistantMsg.id,
        providerCallId: 'call_mem_1',
        toolName: 'read_memory',
        arguments: const {'query': '偏好'},
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.allow,
        status: ToolCallStatus.succeeded,
        result: '[记忆 m1 v1；范围 全局；来源消息 u0；运行 无]\n绝密个人记忆内容\n',
        createdAt: DateTime(2026, 6, 1, 10, 1),
        finishedAt: DateTime(2026, 6, 1, 10, 1),
      ),
    );
    await callRepo.create(
      ToolCallRecord(
        id: 'tc-search-hist',
        runId: 'run-1',
        assistantMessageId: assistantMsg.id,
        providerCallId: 'call_hist_1',
        toolName: 'search_history',
        arguments: const {'query': '旧项目'},
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.allow,
        status: ToolCallStatus.succeeded,
        result: jsonEncode({
          'query': '旧项目',
          'count': 1,
          'hits': [
            {
              'conversationId': 'conv-other',
              'conversationTitle': '保密旧会话',
              'messageId': 'm-other',
              'role': 'user',
              'snippet': '绝密跨会话历史片段',
            },
          ],
        }),
        createdAt: DateTime(2026, 6, 1, 10, 1),
        finishedAt: DateTime(2026, 6, 1, 10, 1),
      ),
    );
    await conversations.appendMessage(
      ChatMessage(
        id: 'msg-t1',
        conversationId: conv.id,
        parentId: assistantMsg.id,
        runId: 'run-1',
        role: ChatRole.tool,
        status: MessageStatus.completed,
        parts: const [
          ToolResultPart(toolCallId: 'tc-read-mem'),
          TextPart(text: '绝密个人记忆内容'),
        ],
        createdAt: DateTime(2026, 6, 1, 10, 2),
      ),
    );

    // 1. 切换为临时会话后，重放过滤必须隐藏回执内容同时保持 callId/recordId 配对。
    await conversations.setTemporary(conv.id, isTemporary: true);
    final tempPolicy = resolveEffectiveContextPolicy(
      global: await personalization.load(),
      legacyAssistantMemoryScope: MemoryScope.assistantAndGlobal,
      isTemporarySession: true,
    );
    final resolvedInput = [
      const ResolvedMessage(
        role: ChatRole.assistant,
        sourceMessageId: 'msg-a1',
        parts: [
          ResolvedToolCall(
            recordId: 'tc-read-mem',
            callId: 'call_mem_1',
            toolName: 'read_memory',
            arguments: {'query': '偏好'},
          ),
          ResolvedToolCall(
            recordId: 'tc-search-hist',
            callId: 'call_hist_1',
            toolName: 'search_history',
            arguments: {'query': '旧项目'},
          ),
        ],
      ),
      ResolvedMessage(
        role: ChatRole.tool,
        sourceMessageId: 'msg-t1',
        parts: [
          const ResolvedToolResult(
            recordId: 'tc-read-mem',
            callId: 'call_mem_1',
            content: '绝密个人记忆内容',
          ),
          ResolvedToolResult(
            recordId: 'tc-search-hist',
            callId: 'call_hist_1',
            content: jsonEncode({
              'hits': [
                {'conversationId': 'conv-other', 'snippet': '绝密跨会话历史片段'},
              ],
            }),
          ),
        ],
      ),
    ];

    final filtered = await filterRevokedToolHistory(
      resolvedInput,
      policy: tempPolicy,
      conversationId: conv.id,
      assistantId: 'a1',
      projectId: null,
      db: db,
    );
    expect(filtered, hasLength(2));
    final toolResults = filtered[1].parts
        .whereType<ResolvedToolResult>()
        .toList();
    expect(toolResults, hasLength(2));
    expect(toolResults[0].callId, 'call_mem_1');
    expect(toolResults[1].callId, 'call_hist_1');
    expect(toolResults[0].content, isNot(contains('绝密个人记忆内容')));
    expect(toolResults[1].content, isNot(contains('绝密跨会话历史片段')));

    // 2. read_history 读取工具记录 ID 或工具结果消息 ID 均不得泄漏已撤销内容。
    final auth = MemoryToolAuth(
      assistants: assistants,
      personalization: personalization,
      conversations: conversations,
      conversationId: conv.id,
      assistantId: 'a1',
      scope: MemoryScope.assistantAndGlobal,
    );
    final readHistory = ReadHistoryTool(
      conversations,
      callRepo,
      auth: auth,
      db: db,
    );
    final ctx = ToolContext(
      conversationId: conv.id,
      runId: 'run-2',
      toolCallId: 'tc-rh',
      storage: storage,
      attachments: const [],
      workspaceDirectory: dir.path,
    );
    final memCallRead = await readHistory.execute(
      {'sourceId': 'tc-read-mem'},
      ctx,
      RunCancellation(),
    );
    expect(memCallRead.ok, isFalse);
    expect(memCallRead.errorCode, 'historyScope');

    final histCallRead = await readHistory.execute(
      {'sourceId': 'tc-search-hist'},
      ctx,
      RunCancellation(),
    );
    expect(histCallRead.ok, isFalse);
    expect(histCallRead.errorCode, 'historyScope');

    final msgRead = await readHistory.execute(
      {'sourceId': 'msg-t1'},
      ctx,
      RunCancellation(),
    );
    expect(msgRead.ok, isTrue);
    expect(msgRead.content, isNot(contains('绝密个人记忆内容')));
  });

  test('近期会话引用摘要前复核涵盖工具来源授权，且 80+ 未授权会话不遮蔽有效候选', () async {
    final convB = await conversations.createConversation(
      title: '源会话 B',
      assistantId: 'a1',
    );
    await seedMessage(convB.id, '源会话 B 的核心架构秘密');

    final convA = await conversations.createConversation(
      title: '汇总会话 A',
      assistantId: 'a1',
    );
    final uA = await seedMessage(convA.id, '读取一下源会话 B');
    await AgentRunRepository(db).create(
      AgentRun(
        id: 'run-convA',
        conversationId: convA.id,
        assistantId: 'a1',
        inputMessageId: uA,
        createdAt: DateTime(2026, 12, 18, 10),
        status: RunStatus.completed,
        configuration: const RunConfiguration(
          connection: RunConnection(
            profileId: 'p1',
            protocol: 'openaiCompletions',
            baseUrl: 'https://example.com',
            requiresKey: false,
          ),
          modelSelection: ModelSelection(profileId: 'p1', modelId: 'm1'),
          systemPrompt: '',
        ),
      ),
    );
    final aMsg = ChatMessage(
      id: 'msg-a-call',
      conversationId: convA.id,
      parentId: uA,
      runId: 'run-convA',
      role: ChatRole.assistant,
      status: MessageStatus.completed,
      parts: const [ToolCallPart(toolCallId: 'tc-read-b')],
      createdAt: DateTime(2026, 12, 18, 10, 1),
    );
    await conversations.appendMessage(aMsg);
    final readConvResult = jsonEncode({
      'sourceId': 'conversation:${convB.id}',
      'historicalData': true,
      'conversationId': convB.id,
      'conversationTitle': '源会话 B',
      'messages': [
        {'messageId': 'm1', 'role': 'user', 'text': '源会话 B 的核心架构秘密'},
      ],
      'complete': true,
    });
    await ToolCallRepository(db).create(
      ToolCallRecord(
        id: 'tc-read-b',
        runId: 'run-convA',
        assistantMessageId: aMsg.id,
        providerCallId: 'call_read_b',
        toolName: 'read_conversation',
        arguments: {'conversationId': convB.id},
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.allow,
        status: ToolCallStatus.succeeded,
        result: readConvResult,
        createdAt: DateTime(2026, 12, 18, 10, 1),
        finishedAt: DateTime(2026, 12, 18, 10, 1),
      ),
    );
    final tMsg = ChatMessage(
      id: 'msg-a-res',
      conversationId: convA.id,
      parentId: aMsg.id,
      runId: 'run-convA',
      role: ChatRole.tool,
      status: MessageStatus.completed,
      parts: const [ToolResultPart(toolCallId: 'tc-read-b')],
      createdAt: DateTime(2026, 12, 18, 10, 2),
    );
    await conversations.appendMessage(tMsg);
    await seedMessage(
      convA.id,
      '已完成对普通主题的整理',
      parentId: tMsg.id,
      role: ChatRole.assistant,
    );

    final fpA = const ContextBuilder().fingerprint([
      ResolvedMessage(
        role: ChatRole.user,
        sourceMessageId: uA,
        parts: const [ResolvedText('读取一下源会话 B')],
      ),
      ResolvedMessage(
        role: ChatRole.assistant,
        sourceMessageId: aMsg.id,
        parts: [
          ResolvedToolCall(
            recordId: 'tc-read-b',
            callId: 'call_read_b',
            toolName: 'read_conversation',
            arguments: {'conversationId': convB.id},
          ),
        ],
      ),
      ResolvedMessage(
        role: ChatRole.tool,
        sourceMessageId: tMsg.id,
        parts: [
          ResolvedToolResult(
            recordId: 'tc-read-b',
            callId: 'call_read_b',
            status: 'succeeded',
            closed: true,
            content: readConvResult,
          ),
        ],
      ),
    ]);
    await AgentContextRepository(db).save(
      ContextSummary(
        id: 'sum-a-reads-b',
        conversationId: convA.id,
        runId: 'run-convA',
        branchEndId: tMsg.id,
        coveredMessageIds: [uA, aMsg.id, tMsg.id],
        fingerprint: fpA,
        sourceModel: 'm1',
        status: SummaryStatus.completed,
        adoption: SummaryAdoption.applied,
        text: '汇总摘要包含：源会话 B 的核心架构秘密',
        createdAt: DateTime(2026, 12, 18, 10, 3),
      ),
    );

    final convC = await conversations.createConversation(
      title: '当前查询会话 C',
      assistantId: 'a1',
    );
    await seedMessage(convC.id, '核心架构秘密');

    // 当 B 仍授权时，A 的有效摘要可被采用。
    final beforeRevoke = await listRecentAuthorizedDigests(
      db,
      currentConversationId: convC.id,
      currentAssistantId: 'a1',
      currentProjectId: null,
      accessScope: MemoryAccessScope.assistantAndGlobal,
      query: '核心架构秘密',
    );
    final aDigestBefore = beforeRevoke.firstWhere(
      (d) => d.conversation.id == convA.id,
    );
    expect(aDigestBefore.summaryText, contains('汇总摘要包含：源会话 B 的核心架构秘密'));

    // 将 B 设为临时会话后，A 涵盖 read_conversation(B) 的旧摘要必须失效，回退为普通消息。
    await conversations.setTemporary(convB.id, isTemporary: true);
    final afterTemp = await listRecentAuthorizedDigests(
      db,
      currentConversationId: convC.id,
      currentAssistantId: 'a1',
      currentProjectId: null,
      accessScope: MemoryAccessScope.assistantAndGlobal,
      query: '汇总会话',
    );
    final aDigestAfter = afterTemp.firstWhere(
      (d) => d.conversation.id == convA.id,
    );
    expect(aDigestAfter.summaryText, isNot(contains('核心架构秘密')));
    expect(aDigestAfter.summaryText, contains('已完成对普通主题的整理'));

    // 插入 85 个更新的禁止回读会话，旧的授权会话仍应通过分批扫描被召回。
    final baseTime = DateTime.now();
    for (var i = 0; i < 85; i++) {
      final blocked = await conversations.createConversation(
        title: '禁用回读会话-$i',
        assistantId: 'a1',
      );
      await seedMessage(blocked.id, '禁止回读内容 $i');
      await conversations.setSessionContextPolicy(
        blocked.id,
        const SessionContextPolicy(disableConversationRecall: true),
      );
      await (db.update(
        db.conversations,
      )..where((t) => t.id.equals(blocked.id))).write(
        ConversationsCompanion(
          updatedAt: Value(baseTime.add(Duration(seconds: i + 10))),
        ),
      );
    }
    final after85Blocked = await listRecentAuthorizedDigests(
      db,
      currentConversationId: convC.id,
      currentAssistantId: 'a1',
      currentProjectId: null,
      accessScope: MemoryAccessScope.assistantAndGlobal,
      query: '汇总会话',
    );
    expect(after85Blocked.any((d) => d.conversation.id == convA.id), isTrue);
  });

  test('回放过滤校验记忆修改/冲突回执作用域归属与 read_history 间接副本', () async {
    final conv = await conversations.createConversation(
      title: '回放过滤测试',
      assistantId: 'a1',
    );
    final u1 = await seedMessage(conv.id, '操作记忆与回读历史');
    await AgentRunRepository(db).create(
      AgentRun(
        id: 'run-r3',
        conversationId: conv.id,
        assistantId: 'a1',
        inputMessageId: u1,
        createdAt: DateTime(2026, 6, 1, 10),
        status: RunStatus.completed,
        configuration: const RunConfiguration(
          connection: RunConnection(
            profileId: 'p1',
            protocol: 'openaiCompletions',
            baseUrl: 'https://example.com',
            requiresKey: false,
          ),
          modelSelection: ModelSelection(profileId: 'p1', modelId: 'm1'),
          systemPrompt: '',
        ),
      ),
    );
    final a1Msg = ChatMessage(
      id: 'msg-r3-a1',
      conversationId: conv.id,
      parentId: u1,
      runId: 'run-r3',
      role: ChatRole.assistant,
      status: MessageStatus.completed,
      parts: const [
        ToolCallPart(toolCallId: 'tc-mem-orig'),
        ToolCallPart(toolCallId: 'tc-file-orig'),
        ToolCallPart(toolCallId: 'tc-rh-mem'),
        ToolCallPart(toolCallId: 'tc-rh-file'),
      ],
      createdAt: DateTime(2026, 6, 1, 10, 1),
    );
    await conversations.appendMessage(a1Msg);

    final callRepo = ToolCallRepository(db);
    await callRepo.create(
      ToolCallRecord(
        id: 'tc-mem-orig',
        runId: 'run-r3',
        assistantMessageId: a1Msg.id,
        providerCallId: 'c_mem',
        toolName: 'read_memory',
        arguments: const {'query': '全局秘密'},
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.allow,
        status: ToolCallStatus.succeeded,
        result: '[记忆 m1 v1；范围 全局；来源消息 u1；运行 r1]\n全局绝密记忆正文',
        createdAt: DateTime(2026, 6, 1, 10, 1),
        finishedAt: DateTime(2026, 6, 1, 10, 1),
      ),
    );
    await callRepo.create(
      ToolCallRecord(
        id: 'tc-file-orig',
        runId: 'run-r3',
        assistantMessageId: a1Msg.id,
        providerCallId: 'c_file',
        toolName: 'read_file',
        arguments: const {'path': 'README.md'},
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.allow,
        status: ToolCallStatus.succeeded,
        result: '普通文件内容',
        createdAt: DateTime(2026, 6, 1, 10, 1),
        finishedAt: DateTime(2026, 6, 1, 10, 1),
      ),
    );
    final rhMemPayload = jsonEncode({
      'sourceId': 'tc-mem-orig',
      'historicalData': true,
      'offset': 0,
      'content': jsonEncode({
        'tool': 'read_memory',
        'result': '[记忆 m1 v1；范围 全局；来源消息 u1；运行 r1]\n全局绝密记忆正文',
      }),
      'complete': true,
    });
    final rhFilePayload = jsonEncode({
      'sourceId': 'tc-file-orig',
      'historicalData': true,
      'offset': 0,
      'content': jsonEncode({'tool': 'read_file', 'result': '普通文件内容'}),
      'complete': true,
    });
    await callRepo.create(
      ToolCallRecord(
        id: 'tc-rh-mem',
        runId: 'run-r3',
        assistantMessageId: a1Msg.id,
        providerCallId: 'c_rh_mem',
        toolName: 'read_history',
        arguments: const {'sourceId': 'tc-mem-orig'},
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.allow,
        status: ToolCallStatus.succeeded,
        result: rhMemPayload,
        createdAt: DateTime(2026, 6, 1, 10, 2),
        finishedAt: DateTime(2026, 6, 1, 10, 2),
      ),
    );
    await callRepo.create(
      ToolCallRecord(
        id: 'tc-rh-file',
        runId: 'run-r3',
        assistantMessageId: a1Msg.id,
        providerCallId: 'c_rh_file',
        toolName: 'read_history',
        arguments: const {'sourceId': 'tc-file-orig'},
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.allow,
        status: ToolCallStatus.succeeded,
        result: rhFilePayload,
        createdAt: DateTime(2026, 6, 1, 10, 2),
        finishedAt: DateTime(2026, 6, 1, 10, 2),
      ),
    );

    // 权限收紧为「仅当前助手 a2」：
    // - write_memory 相似冲突中的全局记忆正文（以及无 scope 旧冲突）必须隐藏；
    // - write_memory 归属助手 a1 的结果切换到 a2 时必须隐藏；
    // - read_history 回读 read_memory（含分页截断页）必须隐藏，而 read_file 仍放行。
    final assistantA2Only = resolveEffectiveContextPolicy(
      global: const GlobalPersonalizationSettings(
        memoryReadScope: MemoryAccessScope.assistantOnly,
      ),
      legacyAssistantMemoryScope: MemoryScope.assistant,
    );
    final messages = [
      const ResolvedMessage(
        role: ChatRole.assistant,
        parts: [
          ResolvedToolCall(
            callId: 'c_conflict_global',
            toolName: 'write_memory',
            arguments: {'scope': 'global', 'content': '新写入'},
          ),
          ResolvedToolCall(
            callId: 'c_conflict_legacy',
            toolName: 'write_memory',
            arguments: {'scope': 'global', 'content': '新写入'},
          ),
          ResolvedToolCall(
            callId: 'c_other_assistant',
            toolName: 'update_memory',
            arguments: {'id': 'm-a1', 'expectedRevision': 1},
          ),
          ResolvedToolCall(
            recordId: 'tc-rh-mem',
            callId: 'c_rh_mem',
            toolName: 'read_history',
            arguments: {'sourceId': 'tc-mem-orig'},
          ),
          ResolvedToolCall(
            callId: 'c_rh_mem_page2',
            toolName: 'read_history',
            arguments: {'sourceId': 'tc-mem-orig'},
          ),
          ResolvedToolCall(
            recordId: 'tc-rh-file',
            callId: 'c_rh_file',
            toolName: 'read_history',
            arguments: {'sourceId': 'tc-file-orig'},
          ),
        ],
      ),
      ResolvedMessage(
        role: ChatRole.tool,
        parts: [
          ResolvedToolResult(
            callId: 'c_conflict_global',
            isError: true,
            content: jsonEncode({
              'action': 'conflict',
              'scope': 'global',
              'conflicts': [
                {
                  'id': 'm-g1',
                  'revision': 1,
                  'scope': 'global',
                  'content': '已有全局冲突正文',
                },
              ],
            }),
          ),
          ResolvedToolResult(
            callId: 'c_conflict_legacy',
            isError: true,
            content: jsonEncode({
              'action': 'conflict',
              'conflicts': [
                {'id': 'm-old', 'revision': 1, 'content': '无作用域旧冲突正文'},
              ],
            }),
          ),
          ResolvedToolResult(
            callId: 'c_other_assistant',
            content: jsonEncode({
              'action': 'update',
              'id': 'm-a1',
              'revision': 2,
              'scope': 'assistant',
              'ownerId': 'a1',
              'content': '助手 a1 专属隐私记忆',
            }),
          ),
          ResolvedToolResult(
            recordId: 'tc-rh-mem',
            callId: 'c_rh_mem',
            content: rhMemPayload,
          ),
          ResolvedToolResult(
            callId: 'c_rh_mem_page2',
            content: jsonEncode({
              'sourceId': 'tc-mem-orig',
              'historicalData': true,
              'offset': 40,
              'content': '...截断片段中的全局绝密记忆正文...',
              'complete': true,
            }),
          ),
          ResolvedToolResult(
            recordId: 'tc-rh-file',
            callId: 'c_rh_file',
            content: rhFilePayload,
          ),
        ],
      ),
    ];

    final filtered = await filterRevokedToolHistory(
      messages,
      policy: assistantA2Only,
      conversationId: conv.id,
      assistantId: 'a2',
      projectId: null,
      db: db,
    );
    final results = filtered[1].parts.whereType<ResolvedToolResult>().toList();
    expect(results[0].content, isNot(contains('已有全局冲突正文')));
    expect(results[1].content, isNot(contains('无作用域旧冲突正文')));
    expect(results[2].content, isNot(contains('助手 a1 专属隐私记忆')));
    expect(results[3].content, isNot(contains('全局绝密记忆正文')));
    expect(results[4].content, isNot(contains('全局绝密记忆正文')));
    expect(results[5].content, contains('普通文件内容'));

    // 链式 read_history 尝试再读 tc-rh-mem 也必须被阻止。
    await personalization.save(
      const GlobalPersonalizationSettings(
        memoryReadScope: MemoryAccessScope.assistantOnly,
      ),
    );
    final readHistory = ReadHistoryTool(
      conversations,
      callRepo,
      auth: MemoryToolAuth(
        assistants: assistants,
        personalization: personalization,
        conversations: conversations,
        conversationId: conv.id,
        assistantId: 'a1',
        scope: MemoryScope.assistant,
      ),
      db: db,
    );
    final chainedRead = await readHistory.execute(
      {'sourceId': 'tc-rh-mem'},
      ToolContext(
        conversationId: conv.id,
        runId: 'run-r3',
        toolCallId: 'tc-rh-chain',
        storage: storage,
        attachments: const [],
        workspaceDirectory: dir.path,
      ),
      RunCancellation(),
    );
    expect(chainedRead.ok, isFalse);
    expect(chainedRead.errorCode, 'historyScope');
  });

  test('无摘要末尾 6 条均有效时按时间正序保留第 5/6 条最新更正与确认并注入实际上下文', () async {
    final base = DateTime.now().subtract(const Duration(minutes: 30));
    final conv = await conversations.createConversation(
      title: '上线方案讨论',
      assistantId: 'a1',
    );
    final m1 = await seedMessage(
      conv.id,
      '初版讨论：打算先按方案 A 直接全量切换发布，并同步准备全量发布核查步骤和值班排班表。',
      role: ChatRole.user,
      createdAt: base,
    );
    final m2 = await seedMessage(
      conv.id,
      '收到，已记录方案 A 的全量切换初稿流程，稍后整理值班分工和监控指标清单。',
      role: ChatRole.assistant,
      parentId: m1,
      createdAt: base.add(const Duration(minutes: 1)),
    );
    final m3 = await seedMessage(
      conv.id,
      '再补充一下回滚时间窗要求，需要确认核心数据库备份与回切脚本都处于可用状态。',
      role: ChatRole.user,
      parentId: m2,
      createdAt: base.add(const Duration(minutes: 2)),
    );
    final m4 = await seedMessage(
      conv.id,
      '已核对数据库备份策略与回切脚本，并补充了压测基线与告警阈值说明。',
      role: ChatRole.assistant,
      parentId: m3,
      createdAt: base.add(const Duration(minutes: 3)),
    );
    final m5 = await seedMessage(
      conv.id,
      '最新决定：改选方案 B 分阶段灰度放量，放弃原来的方案 A。',
      role: ChatRole.user,
      parentId: m4,
      createdAt: base.add(const Duration(minutes: 4)),
    );
    final m6 = await seedMessage(
      conv.id,
      '确认改为方案 B 分阶段灰度放量，已按方案 B 更新最终上线清单。',
      role: ChatRole.assistant,
      parentId: m5,
      createdAt: base.add(const Duration(minutes: 5)),
    );

    final currentConv = await conversations.createConversation(
      title: '后续跟进会话',
      assistantId: 'a1',
    );
    await seedMessage(currentConv.id, '继续推进上线准备');

    final digests = await listRecentAuthorizedDigests(
      db,
      currentConversationId: currentConv.id,
      currentAssistantId: 'a1',
      currentProjectId: null,
      accessScope: MemoryAccessScope.assistantAndGlobal,
      query: '上线准备',
    );
    expect(digests, hasLength(1));
    final digest = digests.single;
    expect(digest.usedSummary, isFalse);
    expect(digest.anchorMessageId, m6);
    expect(digest.tailVerbatimLines.length, greaterThanOrEqualTo(2));

    // 末尾两条按时间正序保留第 5 条（用户改选方案 B）与第 6 条（助手确认方案 B），不漏末尾结论。
    final tailLen = digest.tailVerbatimLines.length;
    final userLine = digest.tailVerbatimLines[tailLen - 2];
    final assistantLine = digest.tailVerbatimLines[tailLen - 1];
    expect(userLine, startsWith('用户：'));
    expect(userLine, contains('改选方案 B'));
    expect(assistantLine, startsWith('助手：'));
    expect(assistantLine, contains('确认改为方案 B'));

    final idx5 = digest.summaryText.indexOf('用户：');
    final idx5Key = digest.summaryText.indexOf('改选方案 B');
    final idx6Key = digest.summaryText.indexOf('确认改为方案 B');
    expect(idx5, greaterThanOrEqualTo(0));
    expect(idx5Key, greaterThanOrEqualTo(0));
    expect(idx6Key, greaterThan(idx5Key));

    // 经 RecentConversationsSource 与 ContextOrchestrator 产出的实际注入内容同样保留顺序与说话人。
    final global = await personalization.load();
    final assistant = await assistants.getById('a1');
    final policy = resolveEffectiveContextPolicy(
      global: global,
      assistantPolicy: assistant?.contextPolicy,
      legacyAssistantMemoryScope: assistant?.memoryScope,
    );
    final orchestrator = ContextOrchestrator(
      sources: [RecentConversationsSource(db)],
    );
    final snapshot = await orchestrator.assemble(
      conversationId: currentConv.id,
      policy: policy,
      globalSettings: global,
      assistant: assistant,
      currentInput: '继续推进上线准备',
      effectiveInputWindow: 32000,
      availableRemainingTokens: 16000,
    );
    expect(snapshot.dynamicMessage, isNotNull);
    final injected = snapshot.dynamicMessage!.parts
        .whereType<ResolvedText>()
        .map((part) => part.text)
        .join('\n');
    expect(injected, contains('[近期其他会话]'));
    expect(injected, contains('用户：'));
    expect(injected, contains('助手：'));
    final injectedIdx5 = injected.indexOf('改选方案 B');
    final injectedIdx6 = injected.indexOf('确认改为方案 B');
    expect(injectedIdx5, greaterThan(0));
    expect(injectedIdx6, greaterThan(injectedIdx5));
  });

  test('有效摘要 A 后改为 B 时短追问零字面重合可接续 B，追问原话按 direction 分页回读', () async {
    final base = DateTime.now().subtract(const Duration(minutes: 40));
    final conv = await conversations.createConversation(
      title: '发布策略讨论',
      assistantId: 'a1',
    );
    final m1 = await seedMessage(
      conv.id,
      '本周版本先按方案 A 直接全量切换。',
      role: ChatRole.user,
      createdAt: base,
    );
    final m2 = await seedMessage(
      conv.id,
      '好的，已记录方案 A 全量切换计划。',
      role: ChatRole.assistant,
      parentId: m1,
      createdAt: base.add(const Duration(minutes: 1)),
    );

    final validFp = const ContextBuilder().fingerprint([
      ResolvedMessage(
        role: ChatRole.user,
        sourceMessageId: m1,
        parts: const [ResolvedText('本周版本先按方案 A 直接全量切换。')],
      ),
      ResolvedMessage(
        role: ChatRole.assistant,
        sourceMessageId: m2,
        parts: const [ResolvedText('好的，已记录方案 A 全量切换计划。')],
      ),
    ]);
    await AgentContextRepository(db).save(
      ContextSummary(
        id: 'sum-plan-a',
        conversationId: conv.id,
        runId: 'run-plan-a',
        branchEndId: m2,
        coveredMessageIds: [m1, m2],
        fingerprint: validFp,
        sourceModel: 'm1',
        status: SummaryStatus.completed,
        adoption: SummaryAdoption.applied,
        text: '当前目标：制定本周发布策略\n阻塞与关键决策：采用方案 A 直接全量切换\n下一步：按方案 A 推进执行',
        createdAt: base.add(const Duration(minutes: 2)),
      ),
    );

    final m3 = await seedMessage(
      conv.id,
      '刚复盘了风险指标，全量切换波动偏大。',
      role: ChatRole.user,
      parentId: m2,
      createdAt: base.add(const Duration(minutes: 3)),
    );
    final m4 = await seedMessage(
      conv.id,
      '收到，是否改用渐进式放量节奏？',
      role: ChatRole.assistant,
      parentId: m3,
      createdAt: base.add(const Duration(minutes: 4)),
    );
    final m5 = await seedMessage(
      conv.id,
      '改成方案 B 分阶段灰度放量，不再使用方案 A。',
      role: ChatRole.user,
      parentId: m4,
      createdAt: base.add(const Duration(minutes: 5)),
    );
    final m6 = await seedMessage(
      conv.id,
      '确认改为方案 B 分阶段灰度放量，已按方案 B 更新发布节奏。',
      role: ChatRole.assistant,
      parentId: m5,
      createdAt: base.add(const Duration(minutes: 6)),
    );

    final currentConv = await conversations.createConversation(
      title: '新短追问会话',
      assistantId: 'a1',
    );
    await seedMessage(currentConv.id, '那审批呢？');

    // 1. 零字面重合短追问「那审批呢？」命中该会话，保留 hasPostSummarySupplement 且突出最新决定 B。
    final digests = await listRecentAuthorizedDigests(
      db,
      currentConversationId: currentConv.id,
      currentAssistantId: 'a1',
      currentProjectId: null,
      accessScope: MemoryAccessScope.assistantAndGlobal,
      query: '那审批呢？',
    );
    expect(digests, hasLength(1));
    final digest = digests.single;
    expect(digest.conversation.id, conv.id);
    expect(digest.usedSummary, isTrue);
    expect(digest.hasPostSummarySupplement, isTrue);
    expect(digest.coveredUntilLabel, '摘要覆盖至前 2 条');
    expect(digest.summaryText, contains('最新更正'));
    expect(digest.summaryText, contains('方案 B'));
    expect(digest.summaryText, contains('确认改为方案 B'));
    expect(
      digest.summaryText.indexOf('方案 B'),
      lessThan(digest.summaryText.indexOf('方案 A')),
    );

    // 通过 ContextOrchestrator 验证短追问无需额外调用跨会话工具即可在概览层直接带出最新决定 B。
    final global = await personalization.load();
    final assistant = await assistants.getById('a1');
    final policy = resolveEffectiveContextPolicy(
      global: global,
      assistantPolicy: assistant?.contextPolicy,
      legacyAssistantMemoryScope: assistant?.memoryScope,
    );
    final orchestrator = ContextOrchestrator(
      sources: [RecentConversationsSource(db)],
    );
    final snapshot = await orchestrator.assemble(
      conversationId: currentConv.id,
      policy: policy,
      globalSettings: global,
      assistant: assistant,
      currentInput: '那审批呢？',
      effectiveInputWindow: 32000,
      availableRemainingTokens: 16000,
    );
    expect(snapshot.diagnostics.explicitRecallCue, isTrue);
    expect(snapshot.diagnostics.isOrdinaryQa, isFalse);
    final injectedText = snapshot.dynamicMessage!.parts
        .whereType<ResolvedText>()
        .map((p) => p.text)
        .join('\n');
    expect(injectedText, contains('方案 B'));
    final recentTrace = snapshot.diagnostics.selectedTraces.firstWhere(
      (t) => t.sourceKind == ContextSourceKind.recentConversations,
    );
    expect(recentTrace.metadata['digestSegment'], 'mixed');

    // 2. 追问原话时调用 read_conversation，验证 startIndex / endIndex / hasEarlier / hasLater 与三方向翻页。
    final auth = buildCrossConversationAuth(
      assistants: assistants,
      personalization: personalization,
      conversations: conversations,
      conversationId: currentConv.id,
      assistantId: 'a1',
      projectId: null,
      effectivePolicy: policy,
    );
    final readTool = ReadConversationTool(
      db: db,
      conversations: conversations,
      auth: auth,
    );
    final ctx = ToolContext(
      conversationId: currentConv.id,
      runId: 'run-paging',
      toolCallId: 'tc-paging',
      storage: storage,
      attachments: const [],
      workspaceDirectory: dir.path,
    );

    // around：锚点 m4 (idx=3), window=2 -> [m3, m4] (idx 2..3)。
    final aroundRes = await readTool.execute(
      {
        'conversationId': conv.id,
        'messageId': m4,
        'direction': 'around',
        'window': 2,
      },
      ctx,
      RunCancellation(),
    );
    expect(aroundRes.ok, isTrue);
    final aroundJson = jsonDecode(aroundRes.content) as Map<String, dynamic>;
    expect(aroundJson['totalMessages'], 6);
    expect(aroundJson['startIndex'], 2);
    expect(aroundJson['endIndex'], 3);
    expect(aroundJson['hasEarlier'], isTrue);
    expect(aroundJson['hasLater'], isTrue);
    expect(aroundJson['complete'], isTrue);
    expect(
      [for (final m in aroundJson['messages'] as List) (m as Map)['messageId']],
      [m3, m4],
    );

    // before：从 m3 (idx=2) 向前翻 2 条 -> [m1, m2] (idx 0..1)。
    final beforeRes = await readTool.execute(
      {
        'conversationId': conv.id,
        'messageId': m3,
        'direction': 'before',
        'window': 2,
      },
      ctx,
      RunCancellation(),
    );
    expect(beforeRes.ok, isTrue);
    final beforeJson = jsonDecode(beforeRes.content) as Map<String, dynamic>;
    expect(beforeJson['startIndex'], 0);
    expect(beforeJson['endIndex'], 1);
    expect(beforeJson['hasEarlier'], isFalse);
    expect(beforeJson['hasLater'], isTrue);
    expect(
      [for (final m in beforeJson['messages'] as List) (m as Map)['messageId']],
      [m1, m2],
    );

    // after：从 m4 (idx=3) 向后翻 2 条 -> [m5, m6] (idx 4..5)。
    final afterRes = await readTool.execute(
      {
        'conversationId': conv.id,
        'messageId': m4,
        'direction': 'after',
        'window': 2,
      },
      ctx,
      RunCancellation(),
    );
    expect(afterRes.ok, isTrue);
    final afterJson = jsonDecode(afterRes.content) as Map<String, dynamic>;
    expect(afterJson['startIndex'], 4);
    expect(afterJson['endIndex'], 5);
    expect(afterJson['hasEarlier'], isTrue);
    expect(afterJson['hasLater'], isFalse);
    expect(
      [for (final m in afterJson['messages'] as List) (m as Map)['messageId']],
      [m5, m6],
    );

    // 边界：最后一条 m6 继续 after 返回空窗口且 hasLater == false。
    final afterTailRes = await readTool.execute(
      {
        'conversationId': conv.id,
        'messageId': m6,
        'direction': 'after',
        'window': 2,
      },
      ctx,
      RunCancellation(),
    );
    expect(afterTailRes.ok, isTrue);
    final afterTailJson =
        jsonDecode(afterTailRes.content) as Map<String, dynamic>;
    expect(afterTailJson['messages'], isEmpty);
    expect(afterTailJson['hasEarlier'], isTrue);
    expect(afterTailJson['hasLater'], isFalse);
  });

  test('search_history 与 read_conversation 对 WritingBlockPart 和 GeneratedUiPart 可见正文一致', () async {
    final conv = await conversations.createConversation(
      title: '结构化部件会话',
      assistantId: 'a1',
    );
    final u1 = await seedMessage(conv.id, '帮我生成发布公告草稿和审批看板卡片');
    final writingMsgId = await seedMessage(
      conv.id,
      '',
      role: ChatRole.assistant,
      parentId: u1,
      parts: const [
        WritingBlockPart(
          draftId: 'draft-obsidian',
          blockId: 'wb-1',
          title: '灰曜石发布公告',
          content: '本周五上线星图风控引擎灰度切流方案。',
        ),
      ],
    );
    final uiMsgId = await seedMessage(
      conv.id,
      '',
      role: ChatRole.assistant,
      parentId: writingMsgId,
      parts: const [
        GeneratedUiPart(
          uiId: 'ui-starboard',
          blockId: 'ub-1',
          rawSource: '{"type":"card","title":"星海审批看板"}',
          title: '星海审批看板',
          summary: '待复核项：青岚网关流量阈值调优',
        ),
      ],
    );

    final currentConv = await conversations.createConversation(
      title: '查询结构化部件',
      assistantId: 'a1',
    );
    await seedMessage(currentConv.id, '查一下之前的发布公告和看板');

    final global = await personalization.load();
    final effective = resolveEffectiveContextPolicy(
      global: global,
      legacyAssistantMemoryScope: MemoryScope.assistantAndGlobal,
    );
    final auth = buildCrossConversationAuth(
      assistants: assistants,
      personalization: personalization,
      conversations: conversations,
      conversationId: currentConv.id,
      assistantId: 'a1',
      projectId: null,
      effectivePolicy: effective,
    );
    final searchTool = SearchHistoryTool(db: db, auth: auth);
    final readTool = ReadConversationTool(
      db: db,
      conversations: conversations,
      auth: auth,
    );
    final ctx = ToolContext(
      conversationId: currentConv.id,
      runId: 'run-parts',
      toolCallId: 'tc-parts',
      storage: storage,
      attachments: const [],
      workspaceDirectory: dir.path,
    );

    // 1. 命中仅含 WritingBlockPart 的消息并按命中引用成功回读。
    final writingSearch = await searchTool.execute(
      {'query': '星图风控引擎'},
      ctx,
      RunCancellation(),
    );
    expect(writingSearch.ok, isTrue);
    final writingHits =
        (jsonDecode(writingSearch.content) as Map)['hits'] as List;
    expect(writingHits, hasLength(1));
    final writingHit = writingHits.single as Map<String, dynamic>;
    expect(writingHit['conversationId'], conv.id);
    expect(writingHit['messageId'], writingMsgId);
    expect(writingHit['sourceRef'], 'conversation:${conv.id}#$writingMsgId');

    final writingRead = await readTool.execute(
      {
        'conversationId': writingHit['conversationId'],
        'messageId': writingHit['messageId'],
      },
      ctx,
      RunCancellation(),
    );
    expect(writingRead.ok, isTrue);
    expect(writingRead.errorCode, isNull);
    final writingReadMsgs =
        (jsonDecode(writingRead.content) as Map)['messages'] as List;
    final readWritingEntry = writingReadMsgs.firstWhere(
      (m) => (m as Map)['messageId'] == writingMsgId,
    ) as Map<String, dynamic>;
    expect(readWritingEntry['text'], contains('灰曜石发布公告'));
    expect(readWritingEntry['text'], contains('星图风控引擎灰度切流方案'));

    // 2. 命中仅含 GeneratedUiPart 的消息并按命中引用成功回读。
    final uiSearch = await searchTool.execute(
      {'query': '青岚网关流量'},
      ctx,
      RunCancellation(),
    );
    expect(uiSearch.ok, isTrue);
    final uiHits = (jsonDecode(uiSearch.content) as Map)['hits'] as List;
    expect(uiHits, hasLength(1));
    final uiHit = uiHits.single as Map<String, dynamic>;
    expect(uiHit['conversationId'], conv.id);
    expect(uiHit['messageId'], uiMsgId);
    expect(uiHit['sourceRef'], 'conversation:${conv.id}#$uiMsgId');

    final uiRead = await readTool.execute(
      {
        'conversationId': uiHit['conversationId'],
        'messageId': uiHit['messageId'],
      },
      ctx,
      RunCancellation(),
    );
    expect(uiRead.ok, isTrue);
    expect(uiRead.errorCode, isNull);
    final uiReadMsgs = (jsonDecode(uiRead.content) as Map)['messages'] as List;
    final readUiEntry = uiReadMsgs.firstWhere(
      (m) => (m as Map)['messageId'] == uiMsgId,
    ) as Map<String, dynamic>;
    expect(readUiEntry['text'], contains('星海审批看板'));
    expect(readUiEntry['text'], contains('青岚网关流量阈值调优'));
  });

  test(
    'ConversationDigestCache 遵守冷热缓存、只读预览零写库、编辑/删消息/切分支失效与遗忘抑制一致生效',
    () async {
      final conv = await conversations.createConversation(
        title: '缓存与失效验证会话',
        assistantId: 'a1',
      );
      final now = DateTime.now();
      final fixedOldUpdatedAt = DateTime(
        now.year,
        now.month,
        now.day,
        now.hour,
        now.minute,
        now.second,
      ).subtract(const Duration(hours: 2));

      final m1 = await seedMessage(
        conv.id,
        '初始讨论：计划使用方案甲处理离线同步。',
        role: ChatRole.user,
        createdAt: fixedOldUpdatedAt.subtract(const Duration(minutes: 5)),
      );
      final m2 = await seedMessage(
        conv.id,
        '收到，已记录方案甲离线同步初稿。',
        role: ChatRole.assistant,
        parentId: m1,
        createdAt: fixedOldUpdatedAt,
      );
      await (db.update(db.conversations)..where((t) => t.id.equals(conv.id)))
          .write(ConversationsCompanion(updatedAt: Value(fixedOldUpdatedAt)));

      final currentConv = await conversations.createConversation(
        title: '当前观测会话',
        assistantId: 'a1',
      );
      await seedMessage(currentConv.id, '检查缓存状态');

      Future<int> digestRowCount() async =>
          (await db.select(db.conversationDigests).get()).length;
      Future<DateTime> readUpdatedAt(String id) async => (await (db.select(
        db.conversations,
      )..where((t) => t.id.equals(id))).getSingle()).updatedAt;

      // 1. 只读预览（allowWriteCache == false 以及 preview / measureOnly）零写库。
      expect(await digestRowCount(), 0);
      final previewDigests = await listRecentAuthorizedDigests(
        db,
        currentConversationId: currentConv.id,
        currentAssistantId: 'a1',
        currentProjectId: null,
        accessScope: MemoryAccessScope.assistantAndGlobal,
        allowWriteCache: false,
      );
      expect(previewDigests, hasLength(1));
      expect(previewDigests.single.usedCache, isFalse);
      expect(await digestRowCount(), 0);

      final global = await personalization.load();
      final assistant = await assistants.getById('a1');
      final policy = resolveEffectiveContextPolicy(
        global: global,
        assistantPolicy: assistant?.contextPolicy,
        legacyAssistantMemoryScope: assistant?.memoryScope,
      );
      final source = RecentConversationsSource(db);
      for (final intent in [
        RetrievalExecutionIntent.preview,
        RetrievalExecutionIntent.measureOnly,
      ]) {
        final res = await source.gatherDetailed(
          ContextGatherRequest(
            conversationId: currentConv.id,
            policy: policy,
            globalSettings: global,
            assistant: assistant,
            queryText: '离线同步',
            retrievalQuery: '离线同步',
            entities: const {},
            isOrdinaryQa: false,
            explicitRecallCue: false,
            executionIntent: intent,
            now: DateTime.now(),
          ),
        );
        expect(res.candidates, hasLength(1));
        expect(res.cacheHits, 0);
        expect(res.isLocalEstimate, isTrue);
        expect(await digestRowCount(), 0);
      }

      // 2. 冷启动建缓存 + 二次热读取 usedCache == true 且绝不修改 conversations.updatedAt。
      final cold = await listRecentAuthorizedDigests(
        db,
        currentConversationId: currentConv.id,
        currentAssistantId: 'a1',
        currentProjectId: null,
        accessScope: MemoryAccessScope.assistantAndGlobal,
        allowWriteCache: true,
      );
      expect(cold, hasLength(1));
      expect(cold.single.usedCache, isFalse);
      expect(cold.single.summaryText, contains('方案甲离线同步初稿'));
      expect(await digestRowCount(), 1);
      expect(await readUpdatedAt(conv.id), fixedOldUpdatedAt);

      final hot = await listRecentAuthorizedDigests(
        db,
        currentConversationId: currentConv.id,
        currentAssistantId: 'a1',
        currentProjectId: null,
        accessScope: MemoryAccessScope.assistantAndGlobal,
        allowWriteCache: true,
      );
      expect(hot, hasLength(1));
      expect(hot.single.usedCache, isTrue);
      expect(hot.single.summaryText, contains('方案甲离线同步初稿'));
      expect(await readUpdatedAt(conv.id), fixedOldUpdatedAt);

      // 3. 原地编辑同一 ID 消息正文 -> 尾指纹变化且缓存立即失效并反映新文本。
      final beforeMsg = (await conversations.getThread(conv.id))!.branch.last;
      final hashBefore = ConversationDigestCache.computeTailHash([beforeMsg]);
      await conversations.updateMessage(
        messageId: m2,
        parts: const [TextPart(text: '原地编辑后结论：改用增量 CRDT 离线同步引擎。')],
        status: MessageStatus.completed,
      );
      final afterMsg = (await conversations.getThread(conv.id))!.branch.last;
      expect(
        ConversationDigestCache.computeTailHash([afterMsg]),
        isNot(hashBefore),
      );
      expect(await digestRowCount(), 0);

      final afterEdit = await listRecentAuthorizedDigests(
        db,
        currentConversationId: currentConv.id,
        currentAssistantId: 'a1',
        currentProjectId: null,
        accessScope: MemoryAccessScope.assistantAndGlobal,
      );
      expect(afterEdit.single.usedCache, isFalse);
      expect(afterEdit.single.summaryText, contains('增量 CRDT 离线同步引擎'));
      expect(afterEdit.single.summaryText, isNot(contains('方案甲离线同步初稿')));

      // 4. 删除消息与切换活跃分支 -> 缓存失效、反映新活跃分支且 conversations.updatedAt 同步更新。
      final m3ToDelete = await seedMessage(
        conv.id,
        '误发待删除消息：这条结论随后将被撤回。',
        role: ChatRole.user,
        parentId: m2,
      );
      // 建缓存并确认热命中。
      await listRecentAuthorizedDigests(
        db,
        currentConversationId: currentConv.id,
        currentAssistantId: 'a1',
        currentProjectId: null,
        accessScope: MemoryAccessScope.assistantAndGlobal,
      );
      final hotBeforeDelete = await listRecentAuthorizedDigests(
        db,
        currentConversationId: currentConv.id,
        currentAssistantId: 'a1',
        currentProjectId: null,
        accessScope: MemoryAccessScope.assistantAndGlobal,
      );
      expect(hotBeforeDelete.single.usedCache, isTrue);
      expect(hotBeforeDelete.single.summaryText, contains('误发待删除消息'));

      // 删除空流式占位消息同样触发缓存失效。
      final emptyStreamId = await seedMessage(
        conv.id,
        '',
        role: ChatRole.assistant,
        parentId: m3ToDelete,
        status: MessageStatus.streaming,
      );
      await conversations.discardEmptyStreamingMessage(
        messageId: emptyStreamId,
        conversationId: conv.id,
        previousMessageId: m3ToDelete,
      );
      expect(await digestRowCount(), 0);

      // 删除末尾已完成消息并回退分支头：缓存失效且 updatedAt 同步更新。
      await listRecentAuthorizedDigests(
        db,
        currentConversationId: currentConv.id,
        currentAssistantId: 'a1',
        currentProjectId: null,
        accessScope: MemoryAccessScope.assistantAndGlobal,
      );
      await (db.update(db.conversations)..where((t) => t.id.equals(conv.id)))
          .write(ConversationsCompanion(updatedAt: Value(fixedOldUpdatedAt)));
      await (db.delete(
        db.messages,
      )..where((t) => t.id.equals(m3ToDelete))).go();
      await conversations.setCurrentMessage(conv.id, m2);
      expect(await digestRowCount(), 0);
      expect((await readUpdatedAt(conv.id)).isAfter(fixedOldUpdatedAt), isTrue);
      final afterDelete = await listRecentAuthorizedDigests(
        db,
        currentConversationId: currentConv.id,
        currentAssistantId: 'a1',
        currentProjectId: null,
        accessScope: MemoryAccessScope.assistantAndGlobal,
      );
      expect(afterDelete.single.usedCache, isFalse);
      expect(afterDelete.single.summaryText, isNot(contains('误发待删除消息')));
      expect(afterDelete.single.summaryText, contains('增量 CRDT 离线同步引擎'));

      // 切换兄弟分支：缓存失效、反映新分支正文且 updatedAt 同步更新。
      final branchBLeaf = await seedMessage(
        conv.id,
        '分支 B 拍板：全面切换为边缘缓存架构。',
        role: ChatRole.assistant,
        parentId: m1,
      );
      await conversations.setCurrentMessage(conv.id, m2);
      await listRecentAuthorizedDigests(
        db,
        currentConversationId: currentConv.id,
        currentAssistantId: 'a1',
        currentProjectId: null,
        accessScope: MemoryAccessScope.assistantAndGlobal,
      );
      final hotBeforeSwitch = await listRecentAuthorizedDigests(
        db,
        currentConversationId: currentConv.id,
        currentAssistantId: 'a1',
        currentProjectId: null,
        accessScope: MemoryAccessScope.assistantAndGlobal,
      );
      expect(hotBeforeSwitch.single.usedCache, isTrue);
      await (db.update(db.conversations)..where((t) => t.id.equals(conv.id)))
          .write(ConversationsCompanion(updatedAt: Value(fixedOldUpdatedAt)));
      await conversations.setCurrentMessage(conv.id, branchBLeaf);
      expect(await digestRowCount(), 0);
      expect((await readUpdatedAt(conv.id)).isAfter(fixedOldUpdatedAt), isTrue);
      final afterSwitch = await listRecentAuthorizedDigests(
        db,
        currentConversationId: currentConv.id,
        currentAssistantId: 'a1',
        currentProjectId: null,
        accessScope: MemoryAccessScope.assistantAndGlobal,
      );
      expect(afterSwitch.single.usedCache, isFalse);
      expect(afterSwitch.single.summaryText, contains('全面切换为边缘缓存架构'));
      expect(afterSwitch.single.summaryText, isNot(contains('增量 CRDT 离线同步引擎')));

      // 5. MemorySuppression 遗忘抑制对概览（含热缓存摘要回退未抑制原话）、search_history、read_conversation 一致生效。
      final supConv = await conversations.createConversation(
        title: '含遗忘内容的会话',
        assistantId: 'a1',
      );
      final sm1 = await seedMessage(
        supConv.id,
        '记住我的内部核验口令：青铜白鹭九号金库。',
        role: ChatRole.user,
      );
      final sm2 = await seedMessage(
        supConv.id,
        '已记下内部核验口令青铜白鹭九号金库。',
        role: ChatRole.assistant,
        parentId: sm1,
      );
      final sm3 = await seedMessage(
        supConv.id,
        '另外约定周五下午进行前端性能优化复盘。',
        role: ChatRole.user,
        parentId: sm2,
      );
      final supSummaryFp = const ContextBuilder().fingerprint([
        ResolvedMessage(
          role: ChatRole.user,
          sourceMessageId: sm1,
          parts: const [ResolvedText('记住我的内部核验口令：青铜白鹭九号金库。')],
        ),
        ResolvedMessage(
          role: ChatRole.assistant,
          sourceMessageId: sm2,
          parts: const [ResolvedText('已记下内部核验口令青铜白鹭九号金库。')],
        ),
      ]);
      await AgentContextRepository(db).save(
        ContextSummary(
          id: 'sum-suppressed',
          conversationId: supConv.id,
          runId: 'run-sup',
          branchEndId: sm2,
          coveredMessageIds: [sm1, sm2],
          fingerprint: supSummaryFp,
          sourceModel: 'm1',
          status: SummaryStatus.completed,
          adoption: SummaryAdoption.applied,
          text: '关键决策：已记录内部核验口令青铜白鹭九号金库。',
          createdAt: DateTime.now(),
        ),
      );

      // 抑制前建热缓存，确认摘要生效。
      final beforeSup = await listRecentAuthorizedDigests(
        db,
        currentConversationId: currentConv.id,
        currentAssistantId: 'a1',
        currentProjectId: null,
        accessScope: MemoryAccessScope.assistantAndGlobal,
        query: '青铜白鹭九号金库',
      );
      final supDigestBefore = beforeSup.firstWhere(
        (d) => d.conversation.id == supConv.id,
      );
      expect(supDigestBefore.usedSummary, isTrue);
      expect(supDigestBefore.summaryText, contains('青铜白鹭九号金库'));

      // 写入遗忘抑制记录。
      await MemoryRepository(db).addSuppression(
        scopeType: MemoryScopeType.global,
        content: '内部核验口令青铜白鹭九号金库',
        sourceMessageIds: [sm1],
      );

      // 概览：命中热缓存摘要中的遗忘内容 -> 放弃摘要，回退到未抑制原话 sm3。
      final afterSup = await listRecentAuthorizedDigests(
        db,
        currentConversationId: currentConv.id,
        currentAssistantId: 'a1',
        currentProjectId: null,
        accessScope: MemoryAccessScope.assistantAndGlobal,
        query: '前端性能优化复盘',
      );
      final supDigestAfter = afterSup.firstWhere(
        (d) => d.conversation.id == supConv.id,
      );
      expect(supDigestAfter.usedSummary, isFalse);
      expect(supDigestAfter.summaryText, contains('前端性能优化复盘'));
      expect(supDigestAfter.summaryText, isNot(contains('青铜白鹭九号金库')));

      // search_history 与 read_conversation 保持一致：被抑制消息不可检索、不可回读，未抑制消息正常可用。
      final auth = buildCrossConversationAuth(
        assistants: assistants,
        personalization: personalization,
        conversations: conversations,
        conversationId: currentConv.id,
        assistantId: 'a1',
        projectId: null,
        effectivePolicy: policy,
      );
      final searchTool = SearchHistoryTool(db: db, auth: auth);
      final readTool = ReadConversationTool(
        db: db,
        conversations: conversations,
        auth: auth,
      );
      final ctx = ToolContext(
        conversationId: currentConv.id,
        runId: 'run-sup-check',
        toolCallId: 'tc-sup-check',
        storage: storage,
        attachments: const [],
        workspaceDirectory: dir.path,
      );

      final suppressedSearch = await searchTool.execute(
        {'query': '青铜白鹭九号金库'},
        ctx,
        RunCancellation(),
      );
      expect(suppressedSearch.ok, isTrue);
      expect((jsonDecode(suppressedSearch.content) as Map)['hits'], isEmpty);

      final allowedSearch = await searchTool.execute(
        {'query': '前端性能优化复盘'},
        ctx,
        RunCancellation(),
      );
      expect(allowedSearch.ok, isTrue);
      final allowedHits =
          (jsonDecode(allowedSearch.content) as Map)['hits'] as List;
      expect(allowedHits, hasLength(1));
      expect((allowedHits.single as Map)['messageId'], sm3);

      final readWhole = await readTool.execute(
        {'conversationId': supConv.id},
        ctx,
        RunCancellation(),
      );
      expect(readWhole.ok, isTrue);
      final wholeMsgs =
          (jsonDecode(readWhole.content) as Map)['messages'] as List;
      expect([for (final m in wholeMsgs) (m as Map)['messageId']], [sm3]);
      expect(readWhole.content, isNot(contains('青铜白鹭九号金库')));

      final readSuppressedAnchor = await readTool.execute(
        {'conversationId': supConv.id, 'messageId': sm1},
        ctx,
        RunCancellation(),
      );
      expect(readSuppressedAnchor.ok, isFalse);
      expect(readSuppressedAnchor.errorCode, 'historyScope');
    },
  );

  test('删除私有助手后会话维持隔离，在途切临时或关闭跨会话搜索立即拦截已有游标', () async {
    // 1. 删除私有助手后，原会话 assistantVisibilityRestricted == true 且 assistantId == null，仍保持跨助手隔离。
    final privConv = await conversations.createConversation(
      title: '私有助手保密会话',
      assistantId: 'a-private',
    );
    await seedMessage(privConv.id, '红杉极密财务测算表：绝不可暴露给其他助手。');

    await assistants.delete('a-private');
    final privThread = await conversations.getThread(privConv.id);
    expect(privThread, isNotNull);
    expect(privThread!.conversation.assistantId, isNull);
    expect(privThread.conversation.assistantVisibilityRestricted, isTrue);

    final currentConv = await conversations.createConversation(
      title: '主力助手当前会话',
      assistantId: 'a1',
    );
    await seedMessage(currentConv.id, '检查隔离');

    final global = await personalization.load();
    final effective = resolveEffectiveContextPolicy(
      global: global,
      legacyAssistantMemoryScope: MemoryScope.assistantAndGlobal,
    );

    // 无论是其他助手 a1 还是未绑定助手会话（assistantId: null），都看不到已删除私有助手的会话。
    for (final callerAssistantId in <String?>['a1', null]) {
      final digests = await listRecentAuthorizedDigests(
        db,
        currentConversationId: currentConv.id,
        currentAssistantId: callerAssistantId,
        currentProjectId: null,
        accessScope: MemoryAccessScope.assistantAndGlobal,
        query: '红杉极密财务测算表',
      );
      expect(
        digests.any((d) => d.conversation.id == privConv.id),
        isFalse,
        reason: 'caller=$callerAssistantId 不得在概览中看到已删私有助手会话',
      );

      final auth = buildCrossConversationAuth(
        assistants: assistants,
        personalization: personalization,
        conversations: conversations,
        conversationId: currentConv.id,
        assistantId: callerAssistantId,
        projectId: null,
        effectivePolicy: effective,
      );
      final searchTool = SearchHistoryTool(db: db, auth: auth);
      final readTool = ReadConversationTool(
        db: db,
        conversations: conversations,
        auth: auth,
      );
      final ctx = ToolContext(
        conversationId: currentConv.id,
        runId: 'run-priv-$callerAssistantId',
        toolCallId: 'tc-priv-$callerAssistantId',
        storage: storage,
        attachments: const [],
        workspaceDirectory: dir.path,
      );

      final searchRes = await searchTool.execute(
        {'query': '红杉极密财务测算表'},
        ctx,
        RunCancellation(),
      );
      expect(searchRes.ok, isTrue);
      expect((jsonDecode(searchRes.content) as Map)['hits'], isEmpty);

      final readRes = await readTool.execute(
        {'conversationId': privConv.id},
        ctx,
        RunCancellation(),
      );
      expect(readRes.ok, isFalse);
      expect(readRes.errorCode, 'historyScope');
    }

    // 2. 在途撤权：先拿到 read_conversation 分页游标，随后切临时或关跨会话搜索立即拦截续读。
    await assistants.save(
      Assistant(
        id: 'a-peer',
        name: '协作助手',
        systemPrompt: '',
        contextPolicy: const AssistantContextPolicy(),
        createdAt: DateTime(2026),
      ),
    );
    Future<(String convId, String firstMsgId)> seedPagedTarget(
      String title,
      String assistantId,
    ) async {
      final target = await conversations.createConversation(
        title: title,
        assistantId: assistantId,
      );
      final first = await seedMessage(target.id, '分页正文第一段：详细记录架构与权限控制策略。' * 16);
      await seedMessage(
        target.id,
        '分页正文第二段：用于产生分页游标并在途撤权复核。' * 16,
        role: ChatRole.assistant,
        parentId: first,
      );
      return (target.id, first);
    }

    final (target1Id, target1Msg) = await seedPagedTarget('目标会话一', 'a1');
    final (target2Id, target2Msg) = await seedPagedTarget('目标会话二', 'a-peer');
    final (target3Id, target3Msg) = await seedPagedTarget('目标会话三', 'a1');

    final auth = buildCrossConversationAuth(
      assistants: assistants,
      personalization: personalization,
      conversations: conversations,
      conversationId: currentConv.id,
      assistantId: 'a1',
      projectId: null,
      effectivePolicy: effective,
    );
    final readTool = ReadConversationTool(
      db: db,
      conversations: conversations,
      auth: auth,
    );
    final ctx = ToolContext(
      conversationId: currentConv.id,
      runId: 'run-revoke',
      toolCallId: 'tc-revoke',
      storage: storage,
      attachments: const [],
      workspaceDirectory: dir.path,
    );

    Future<String> fetchCursor(String convId, String msgId) async {
      final page1 = await readTool.execute(
        {'conversationId': convId, 'messageId': msgId, 'maxBytes': 768},
        ctx,
        RunCancellation(),
      );
      expect(page1.ok, isTrue);
      final map = jsonDecode(page1.content) as Map<String, dynamic>;
      expect(map['complete'], isFalse);
      final cursor = map['nextCursor'] as String?;
      expect(cursor, isNotNull);
      return cursor!;
    }

    final cursor1 = await fetchCursor(target1Id, target1Msg);
    final cursor2 = await fetchCursor(target2Id, target2Msg);
    final cursor3 = await fetchCursor(target3Id, target3Msg);

    // 2a. 目标会话在途切为临时会话 -> 已有游标立即报 historyScope 拦截。
    await conversations.setTemporary(target1Id, isTemporary: true);
    final afterTargetTemp = await readTool.execute(
      {
        'conversationId': target1Id,
        'messageId': target1Msg,
        'cursor': cursor1,
        'maxBytes': 768,
      },
      ctx,
      RunCancellation(),
    );
    expect(afterTargetTemp.ok, isFalse);
    expect(afterTargetTemp.errorCode, 'historyScope');

    // 2b. 目标助手在途关闭跨会话搜索 -> 已有游标立即报 historyScope 拦截。
    final peer = (await assistants.getById('a-peer'))!;
    await assistants.save(
      peer.copyWith(
        contextPolicy: const AssistantContextPolicy(
          crossConversationSearchEnabled: false,
        ),
      ),
    );
    final afterPeerDisabled = await readTool.execute(
      {
        'conversationId': target2Id,
        'messageId': target2Msg,
        'cursor': cursor2,
        'maxBytes': 768,
      },
      ctx,
      RunCancellation(),
    );
    expect(afterPeerDisabled.ok, isFalse);
    expect(afterPeerDisabled.errorCode, 'historyScope');

    // 2c. 当前会话在途切为临时会话 -> 立即 deny 并拦截已有游标。
    await conversations.setTemporary(currentConv.id, isTemporary: true);
    expect(await readTool.currentPolicy(), ToolPolicy.deny);
    final afterCurrentTemp = await readTool.execute(
      {
        'conversationId': target3Id,
        'messageId': target3Msg,
        'cursor': cursor3,
        'maxBytes': 768,
      },
      ctx,
      RunCancellation(),
    );
    expect(afterCurrentTemp.ok, isFalse);
    expect(afterCurrentTemp.content, contains('临时会话'));

    // 2d. 恢复普通会话后全局在途关闭跨会话搜索 -> 立即 deny 并拦截已有游标。
    await conversations.setTemporary(currentConv.id, isTemporary: false);
    await personalization.save(
      global.copyWith(
        recall: global.recall.copyWith(crossConversationSearchEnabled: false),
      ),
    );
    expect(await readTool.currentPolicy(), ToolPolicy.deny);
    final afterGlobalOff = await readTool.execute(
      {
        'conversationId': target3Id,
        'messageId': target3Msg,
        'cursor': cursor3,
        'maxBytes': 768,
      },
      ctx,
      RunCancellation(),
    );
    expect(afterGlobalOff.ok, isFalse);
    expect(afterGlobalOff.content, contains('已关闭'));
  });

  test('12 个获准会话对比 5/10 条与低预算裁剪，且关闭长期记忆下四种跨会话开关独立解耦跨助手', () async {
    expect(ConversationRecallPolicy.defaultRecentConversationLimit, 40);
    expect(ConversationRecallPolicy.maxRecentConversationLimit, 100);
    expect(
      const ConversationRecallPolicy()
          .copyWith(recentConversationLimit: 120)
          .recentConversationLimit,
      100,
    );

    // 1. 构造 12 个获准会话（时间从旧到新递增），最新会话含较长早期摘要 A + 后续更正 B 与确认。
    final baseTime = DateTime.now().subtract(const Duration(days: 6));
    final convIds = <String>[];
    for (var i = 0; i < 11; i++) {
      final conv = await conversations.createConversation(
        title: '历史议题 #$i',
        assistantId: 'a1',
      );
      final ts = baseTime.add(Duration(hours: i * 10));
      await seedMessage(
        conv.id,
        '历史议题 #$i 的常规阶段推进记录，整理了接口清单、回归测试安排与依赖排期细节。' * 2,
        createdAt: ts,
      );
      await (db.update(db.conversations)..where((t) => t.id.equals(conv.id)))
          .write(ConversationsCompanion(updatedAt: Value(ts)));
      convIds.add(conv.id);
    }

    final latestConv = await conversations.createConversation(
      title: '最新核心决策会话',
      assistantId: 'a1',
    );
    final latestTs = baseTime.add(const Duration(hours: 120));
    final lm1 = await seedMessage(
      latestConv.id,
      '初版考虑采用旧方案甲执行部署。',
      role: ChatRole.user,
      createdAt: latestTs.subtract(const Duration(minutes: 4)),
    );
    final lm2 = await seedMessage(
      latestConv.id,
      '已按旧方案甲梳理了早期检查步骤。',
      role: ChatRole.assistant,
      parentId: lm1,
      createdAt: latestTs.subtract(const Duration(minutes: 3)),
    );
    final latestFp = const ContextBuilder().fingerprint([
      ResolvedMessage(
        role: ChatRole.user,
        sourceMessageId: lm1,
        parts: const [ResolvedText('初版考虑采用旧方案甲执行部署。')],
      ),
      ResolvedMessage(
        role: ChatRole.assistant,
        sourceMessageId: lm2,
        parts: const [ResolvedText('已按旧方案甲梳理了早期检查步骤。')],
      ),
    ]);
    await AgentContextRepository(db).save(
      ContextSummary(
        id: 'sum-latest-long',
        conversationId: latestConv.id,
        runId: 'run-latest-long',
        branchEndId: lm2,
        coveredMessageIds: [lm1, lm2],
        fingerprint: latestFp,
        sourceModel: 'm1',
        status: SummaryStatus.completed,
        adoption: SummaryAdoption.applied,
        text: '早期旧方案甲详细说明与冗长背景铺垫内容，用于测试紧预算时优先压缩旧摘要。' * 6,
        createdAt: latestTs.subtract(const Duration(minutes: 2)),
      ),
    );
    final lm3 = await seedMessage(
      latestConv.id,
      '最新更正：改选方案乙极简部署，作废旧方案甲。',
      role: ChatRole.user,
      parentId: lm2,
      createdAt: latestTs.subtract(const Duration(minutes: 1)),
    );
    await seedMessage(
      latestConv.id,
      '确认改选方案乙极简部署，已同步更新上线步骤。',
      role: ChatRole.assistant,
      parentId: lm3,
      createdAt: latestTs,
    );
    await (db.update(db.conversations)
          ..where((t) => t.id.equals(latestConv.id)))
        .write(ConversationsCompanion(updatedAt: Value(latestTs)));
    convIds.add(latestConv.id);

    final currentConv = await conversations.createConversation(
      title: '预算与解耦当前会话',
      assistantId: 'a1',
    );
    await seedMessage(currentConv.id, '同步一下最新进展');

    final top5 = await listRecentAuthorizedDigests(
      db,
      currentConversationId: currentConv.id,
      currentAssistantId: 'a1',
      currentProjectId: null,
      accessScope: MemoryAccessScope.assistantAndGlobal,
      limit: 5,
      maxTokenBudget: 4000,
    );
    expect(top5, hasLength(5));
    expect(top5.first.conversation.id, latestConv.id);
    expect(
      top5.map((d) => d.conversation.id).toSet(),
      convIds.sublist(7).toSet(),
    );

    final top10 = await listRecentAuthorizedDigests(
      db,
      currentConversationId: currentConv.id,
      currentAssistantId: 'a1',
      currentProjectId: null,
      accessScope: MemoryAccessScope.assistantAndGlobal,
      limit: 10,
      maxTokenBudget: 6000,
    );
    expect(top10, hasLength(10));
    expect(top10.first.conversation.id, latestConv.id);
    expect(
      top10.map((d) => d.conversation.id).toSet(),
      convIds.sublist(2).toSet(),
    );

    // 紧预算下优先压缩旧/低相关会话与旧摘要，保留最近会话的最新更正与确认。
    final tight = await listRecentAuthorizedDigests(
      db,
      currentConversationId: currentConv.id,
      currentAssistantId: 'a1',
      currentProjectId: null,
      accessScope: MemoryAccessScope.assistantAndGlobal,
      limit: 10,
      maxTokenBudget: 180,
    );
    expect(tight, isNotEmpty);
    expect(tight.length, lessThan(top10.length));
    expect(tight.first.conversation.id, latestConv.id);
    expect(tight.first.summaryText, contains('方案乙极简部署'));
    expect(tight.first.summaryText, contains('确认改选方案乙'));
    expect(
      tight.first.summaryText.length,
      lessThan(top10.first.summaryText.length),
    );
    expect(tight.any((d) => d.conversation.id == convIds[2]), isFalse);

    // 2. D6 解耦：memoryEnabled == false（memoryReadScope == none）下测试 4 种开关组合，
    //    证明关闭长期记忆后跨会话概览与工具仍独立按开关工作，且不锁死为仅同助手。
    await assistants.save(
      Assistant(
        id: 'a-open-2',
        name: '第二开放助手',
        systemPrompt: '',
        contextPolicy: const AssistantContextPolicy(),
        createdAt: DateTime(2026),
      ),
    );
    final crossAssistantConv = await conversations.createConversation(
      title: '第二助手架构讨论',
      assistantId: 'a-open-2',
    );
    await seedMessage(
      crossAssistantConv.id,
      '跨助手解耦核验词：银河编排流水线已落地完成。',
      createdAt: DateTime.now(),
    );
    final privateConv = await conversations.createConversation(
      title: '私密助手隔离记录',
      assistantId: 'a-private',
    );
    await seedMessage(
      privateConv.id,
      '银河编排流水线私密助手绝密内容。',
      createdAt: DateTime.now(),
    );

    final callerAssistant = await assistants.getById('a1');
    final orchestrator = ContextOrchestrator(
      sources: [RecentConversationsSource(db)],
    );
    final ctx = ToolContext(
      conversationId: currentConv.id,
      runId: 'run-d6',
      toolCallId: 'tc-d6',
      storage: storage,
      attachments: const [],
      workspaceDirectory: dir.path,
    );

    const combinations = [
      (recentOn: true, searchOn: true),
      (recentOn: true, searchOn: false),
      (recentOn: false, searchOn: true),
      (recentOn: false, searchOn: false),
    ];
    for (final combo in combinations) {
      final settings = GlobalPersonalizationSettings(
        memoryEnabled: false,
        recall: ConversationRecallPolicy(
          recentConversationsEnabled: combo.recentOn,
          crossConversationSearchEnabled: combo.searchOn,
          recentConversationLimit: 10,
        ),
      );
      await personalization.save(settings);
      final effective = resolveEffectiveContextPolicy(
        global: settings,
        assistantPolicy: callerAssistant?.contextPolicy,
        legacyAssistantMemoryScope: callerAssistant?.memoryScope,
      );
      expect(effective.memoryReadScope, MemoryAccessScope.none);
      expect(effective.canReadMemory, isFalse);
      expect(effective.recentConversationsEnabled, combo.recentOn);
      expect(effective.crossConversationSearchEnabled, combo.searchOn);

      final recentSource = RecentConversationsSource(db);
      expect(recentSource.isEnabled(effective), combo.recentOn);

      final snapshot = await orchestrator.assemble(
        conversationId: currentConv.id,
        policy: effective,
        globalSettings: settings,
        assistant: callerAssistant,
        currentInput: '银河编排流水线进展如何',
        effectiveInputWindow: 32000,
        availableRemainingTokens: 16000,
      );
      if (combo.recentOn) {
        expect(snapshot.dynamicMessage, isNotNull);
        final injected = snapshot.dynamicMessage!.parts
            .whereType<ResolvedText>()
            .map((p) => p.text)
            .join('\n');
        // 即使 memoryReadScope == none，也能看到不同助手 a-open-2 的会话，但仍隔离私密助手。
        expect(injected, contains('银河编排流水线已落地完成'));
        expect(injected, isNot(contains('私密助手绝密内容')));
      } else {
        expect(snapshot.dynamicMessage, isNull);
        expect(
          snapshot.diagnostics.traces.any(
            (t) =>
                t.sourceKind == ContextSourceKind.recentConversations &&
                t.status == ContextTraceStatus.disabled,
          ),
          isTrue,
        );
      }

      final auth = buildCrossConversationAuth(
        assistants: assistants,
        personalization: personalization,
        conversations: conversations,
        conversationId: currentConv.id,
        assistantId: 'a1',
        projectId: null,
        effectivePolicy: effective,
      );
      final searchTool = SearchHistoryTool(db: db, auth: auth);
      final readTool = ReadConversationTool(
        db: db,
        conversations: conversations,
        auth: auth,
      );

      expect(
        await searchTool.currentPolicy(),
        combo.searchOn ? ToolPolicy.allow : ToolPolicy.deny,
      );
      expect(
        await readTool.currentPolicy(),
        combo.searchOn ? ToolPolicy.allow : ToolPolicy.deny,
      );

      final searchRes = await searchTool.execute(
        {'query': '银河编排流水线'},
        ctx,
        RunCancellation(),
      );
      final readRes = await readTool.execute(
        {'conversationId': crossAssistantConv.id},
        ctx,
        RunCancellation(),
      );
      if (combo.searchOn) {
        expect(searchRes.ok, isTrue);
        final hits = (jsonDecode(searchRes.content) as Map)['hits'] as List;
        expect(hits.map((h) => (h as Map)['conversationId']).toSet(), {
          crossAssistantConv.id,
        });
        expect(readRes.ok, isTrue);
        expect(readRes.content, contains('银河编排流水线已落地完成'));
      } else {
        expect(searchRes.ok, isFalse);
        expect(readRes.ok, isFalse);
      }
    }
  });

  test('验收 #2 与 40 候选池按需展开：摘要 A 后改选 B 立即切会话短问零回读接续 B，关闭历史参考即排除', () async {
    final now = DateTime(2026, 12, 18, 12, 0);
    final summaryRepo = AgentContextRepository(db);

    // 1. 构造 24 个历史会话：第 1 条（最新）含摘要 A + 后续改选 B；第 22 条（超出旧 10 条默认但在新 40 候选池内）含深历史事实；其余为低相关噪音。
    final convAB = await conversations.createConversation(
      title: '本周发布审批方案',
      assistantId: 'a1',
    );
    final m1 = await seedMessage(
      convAB.id,
      '本周发布先走方案 A 全量发布，常规审批流。',
      createdAt: now.subtract(const Duration(minutes: 20)),
    );
    final m2 = await seedMessage(
      convAB.id,
      '已按方案 A 登记常规审批流。',
      role: ChatRole.assistant,
      parentId: m1,
      createdAt: now.subtract(const Duration(minutes: 19)),
    );
    await summaryRepo.save(
      ContextSummary(
        id: 'sum-ab-accept-2',
        conversationId: convAB.id,
        runId: null,
        branchEndId: m2,
        coveredMessageIds: [m1, m2],
        fingerprint: 'fp-ab-accept-2',
        sourceModel: 'chat-main',
        status: SummaryStatus.completed,
        adoption: SummaryAdoption.applied,
        text: '当前决策：采用方案 A 全量发布并走常规审批流。',
        createdAt: now.subtract(const Duration(minutes: 18)),
      ),
    );
    final m3 = await seedMessage(
      convAB.id,
      '压测风险偏高，最终改成方案 B 灰度放量，审批改由王总终审，不再走方案 A。',
      parentId: m2,
      createdAt: now.subtract(const Duration(minutes: 5)),
    );
    await seedMessage(
      convAB.id,
      '确认已改为方案 B 灰度放量并由王总终审。',
      role: ChatRole.assistant,
      parentId: m3,
      createdAt: now.subtract(const Duration(minutes: 4)),
    );
    await (db.update(
      db.conversations,
    )..where((t) => t.id.equals(convAB.id))).write(
      ConversationsCompanion(
        updatedAt: Value(now.subtract(const Duration(minutes: 4))),
      ),
    );

    // 写入 20 条较旧低相关会话（排在 convAB 之后），再写入 1 条位于第 22 位的深历史关键决策会话。
    for (var i = 0; i < 20; i++) {
      final ts = now.subtract(Duration(hours: i + 1));
      final noise = await conversations.createConversation(
        title: '日常杂项记录 #$i',
        assistantId: 'a1',
      );
      await seedMessage(noise.id, '例行记录杂项编号 #$i，仅作普通日常备忘。', createdAt: ts);
      await (db.update(db.conversations)..where((t) => t.id.equals(noise.id)))
          .write(ConversationsCompanion(updatedAt: Value(ts)));
    }

    final deepTs = now.subtract(const Duration(days: 5));
    final deepConv = await conversations.createConversation(
      title: '归档网关部署约定',
      assistantId: 'a1',
    );
    await seedMessage(
      deepConv.id,
      '归档网关部署口令锁定为 ARCHIVE-TOKEN-22，超时阈值 45 秒。',
      createdAt: deepTs,
    );
    await (db.update(db.conversations)..where((t) => t.id.equals(deepConv.id)))
        .write(ConversationsCompanion(updatedAt: Value(deepTs)));

    final currentConv = await conversations.createConversation(
      title: '立即切换的新会话',
      assistantId: 'a1',
    );
    await seedMessage(currentConv.id, '那审批呢？', createdAt: now);

    final orchestrator = ContextOrchestrator(
      sources: [RecentConversationsSource(db)],
    );
    final callerAssistant = await assistants.getById('a1');

    // A. 默认 40 候选下立即切会话短问「那审批呢？」：零后台整理直接接续方案 B 与王总终审，且不灌入大量噪音。
    const defaultGlobal = GlobalPersonalizationSettings();
    final defaultPolicy = resolveEffectiveContextPolicy(
      global: defaultGlobal,
      assistantPolicy: callerAssistant?.contextPolicy,
      legacyAssistantMemoryScope: callerAssistant?.memoryScope,
    );
    expect(defaultPolicy.recentConversationLimit, 40);

    final followUpSnap = await orchestrator.assemble(
      conversationId: currentConv.id,
      policy: defaultPolicy,
      globalSettings: defaultGlobal,
      assistant: callerAssistant,
      currentInput: '那审批呢？',
      effectiveInputWindow: 128000,
      availableRemainingTokens: 96000,
      now: now,
    );
    final followUpText = followUpSnap.dynamicMessage!.parts
        .whereType<ResolvedText>()
        .map((p) => p.text)
        .join('\n');
    expect(followUpText, contains('方案 B'));
    expect(followUpText, contains('王总终审'));
    expect(
      followUpSnap.diagnostics.selectedTraces.length,
      lessThanOrEqualTo(3),
      reason: '40 是候选池规模而非强制发送量，短追问命中后不应把无关噪音会话一并灌入',
    );

    // B. 深历史查询（第 22 位会话）：40 候选池直接命中 ARCHIVE-TOKEN-22，而旧 10 候选上限无法触及。
    final deepHit40 = await orchestrator.assemble(
      conversationId: currentConv.id,
      policy: defaultPolicy,
      globalSettings: defaultGlobal,
      assistant: callerAssistant,
      currentInput: 'ARCHIVE-TOKEN-22 的归档网关部署约定是什么？',
      effectiveInputWindow: 128000,
      availableRemainingTokens: 96000,
      now: now,
    );
    final deepText40 = deepHit40.dynamicMessage!.parts
        .whereType<ResolvedText>()
        .map((p) => p.text)
        .join('\n');
    expect(deepText40, contains('ARCHIVE-TOKEN-22'));

    final global10 = const GlobalPersonalizationSettings(
      recall: ConversationRecallPolicy(recentConversationLimit: 10),
    );
    final policy10 = resolveEffectiveContextPolicy(
      global: global10,
      assistantPolicy: callerAssistant?.contextPolicy,
      legacyAssistantMemoryScope: callerAssistant?.memoryScope,
    );
    final deepMiss10 = await orchestrator.assemble(
      conversationId: currentConv.id,
      policy: policy10,
      globalSettings: global10,
      assistant: callerAssistant,
      currentInput: 'ARCHIVE-TOKEN-22 的归档网关部署约定是什么？',
      effectiveInputWindow: 128000,
      availableRemainingTokens: 96000,
      now: now,
    );
    final deepText10 =
        deepMiss10.dynamicMessage?.parts
            .whereType<ResolvedText>()
            .map((p) => p.text)
            .join('\n') ??
        '';
    expect(deepText10, isNot(contains('ARCHIVE-TOKEN-22')));

    // C. 关闭历史参考开关后，不再带入该会话。
    final disabledGlobal = const GlobalPersonalizationSettings(
      recall: ConversationRecallPolicy(recentConversationsEnabled: false),
    );
    final disabledPolicy = resolveEffectiveContextPolicy(
      global: disabledGlobal,
      assistantPolicy: callerAssistant?.contextPolicy,
      legacyAssistantMemoryScope: callerAssistant?.memoryScope,
    );
    final disabledSnap = await orchestrator.assemble(
      conversationId: currentConv.id,
      policy: disabledPolicy,
      globalSettings: disabledGlobal,
      assistant: callerAssistant,
      currentInput: '那审批呢？',
      effectiveInputWindow: 128000,
      availableRemainingTokens: 96000,
      now: now,
    );
    expect(disabledSnap.dynamicMessage, isNull);
  });

  test('助手独立对话隐私双向隔离：不能读取其他助手与无助手会话、其他助手也不能读它，但可读写自身历史会话', () async {
    await assistants.save(
      Assistant(
        id: 'a-privacy-1',
        name: '独立隐私一号',
        systemPrompt: '',
        memoryScope: MemoryScope.assistantAndGlobal,
        contextPolicy: const AssistantContextPolicy(),
        conversationPrivacyEnabled: true,
        createdAt: DateTime(2026),
      ),
    );
    await assistants.save(
      Assistant(
        id: 'a-privacy-2',
        name: '独立隐私二号',
        systemPrompt: '',
        memoryScope: MemoryScope.assistantAndGlobal,
        contextPolicy: const AssistantContextPolicy(),
        conversationPrivacyEnabled: true,
        createdAt: DateTime(2026),
      ),
    );

    // 准备各归属的历史会话。
    final normalConv = await conversations.createConversation(
      title: '普通助手历史',
      assistantId: 'a1',
    );
    await seedMessage(normalConv.id, '普通助手线索 NORMAL-SIGNAL-01 架构方案');

    final unboundConv = await conversations.createConversation(
      title: '未绑定助手历史',
      assistantId: null,
    );
    await seedMessage(unboundConv.id, '无助手线索 UNBOUND-SIGNAL-02 迁移备忘');

    final priv2Conv = await conversations.createConversation(
      title: '隐私二号历史',
      assistantId: 'a-privacy-2',
    );
    await seedMessage(priv2Conv.id, '隐私二号线索 PRIV2-SIGNAL-03 机密报价');

    // 1. 隐私一号只有当前 1 个会话时，即使外界有普通/无助手/隐私二号会话，也不具备可回忆历史会话。
    final priv1Current = await conversations.createConversation(
      title: '隐私一号当前会话',
      assistantId: 'a-privacy-1',
    );
    await seedMessage(priv1Current.id, '检查隐私一号初始隔离');

    expect(
      await hasOtherRecallableConversation(
        db,
        excludeConversationId: priv1Current.id,
        currentAssistantId: 'a-privacy-1',
        accessScope: MemoryAccessScope.assistantProjectAndGlobal,
        currentConversationPrivacyEnabled: true,
      ),
      isFalse,
    );

    // 2. 给隐私一号创建第二个自身历史会话后，它只看得见自己，绝看不到任何外部会话。
    final priv1OwnOld = await conversations.createConversation(
      title: '隐私一号旧会话',
      assistantId: 'a-privacy-1',
    );
    final priv1OwnMsgId = await seedMessage(
      priv1OwnOld.id,
      '隐私一号专属线索 PRIV1-OWN-04 私密日记与计划',
    );

    expect(
      await hasOtherRecallableConversation(
        db,
        excludeConversationId: priv1Current.id,
        currentAssistantId: 'a-privacy-1',
        accessScope: MemoryAccessScope.assistantProjectAndGlobal,
        currentConversationPrivacyEnabled: true,
      ),
      isTrue,
    );

    final global = await personalization.load();
    final priv1Policy = resolveEffectiveContextPolicy(
      global: global,
      assistantPolicy: const AssistantContextPolicy(),
      assistantConversationPrivacyEnabled: true,
    );
    final priv1Auth = buildCrossConversationAuth(
      assistants: assistants,
      personalization: personalization,
      conversations: conversations,
      conversationId: priv1Current.id,
      assistantId: 'a-privacy-1',
      projectId: null,
      effectivePolicy: priv1Policy,
    );
    final priv1Search = SearchHistoryTool(db: db, auth: priv1Auth);
    final priv1Read = ReadConversationTool(
      db: db,
      conversations: conversations,
      auth: priv1Auth,
    );
    final priv1Ctx = ToolContext(
      conversationId: priv1Current.id,
      runId: 'run-priv1-iso',
      toolCallId: 'tc-priv1-iso',
      storage: storage,
      attachments: const [],
      workspaceDirectory: dir.path,
    );

    // 出站：近期会话概览只含自身历史。
    final priv1Digests = await listRecentAuthorizedDigests(
      db,
      currentConversationId: priv1Current.id,
      currentAssistantId: 'a-privacy-1',
      currentProjectId: null,
      accessScope: MemoryAccessScope.assistantProjectAndGlobal,
      currentConversationPrivacyEnabled: true,
    );
    expect([for (final d in priv1Digests) d.conversation.id], [priv1OwnOld.id]);

    // 出站：search_history 搜不到普通助手、无助手与隐私二号，但能搜到自己。
    for (final foreignQuery in const [
      'NORMAL-SIGNAL-01',
      'UNBOUND-SIGNAL-02',
      'PRIV2-SIGNAL-03',
    ]) {
      final res = await priv1Search.execute(
        {'query': foreignQuery},
        priv1Ctx,
        RunCancellation(),
      );
      expect(res.ok, isTrue);
      expect(
        (jsonDecode(res.content) as Map)['hits'],
        isEmpty,
        reason: '开启对话隐私后不得搜到外部线索 $foreignQuery',
      );
    }
    final ownSearch = await priv1Search.execute(
      {'query': 'PRIV1-OWN-04'},
      priv1Ctx,
      RunCancellation(),
    );
    expect(ownSearch.ok, isTrue);
    final ownHits = (jsonDecode(ownSearch.content) as Map)['hits'] as List;
    expect(ownHits, hasLength(1));
    expect((ownHits.single as Map)['conversationId'], priv1OwnOld.id);

    // 出站：read_conversation 拒绝所有外部会话（含未绑定助手会话），允许读自身历史。
    for (final foreignId in [normalConv.id, unboundConv.id, priv2Conv.id]) {
      final blocked = await priv1Read.execute(
        {'conversationId': foreignId},
        priv1Ctx,
        RunCancellation(),
      );
      expect(blocked.ok, isFalse);
      expect(blocked.errorCode, 'historyScope');
    }
    final ownRead = await priv1Read.execute(
      {'conversationId': priv1OwnOld.id, 'messageId': priv1OwnMsgId},
      priv1Ctx,
      RunCancellation(),
    );
    expect(ownRead.ok, isTrue);
    expect(ownRead.content, contains('PRIV1-OWN-04'));

    // 3. 入站隔离：普通助手 a1、隐私二号、未绑定助手会话（null）均不能读取隐私一号的任何会话。
    final normalCurrent = await conversations.createConversation(
      title: '普通助手当前会话',
      assistantId: 'a1',
    );
    await seedMessage(normalCurrent.id, '普通助手探测隐私一号');

    for (final callerId in <String?>['a1', 'a-privacy-2', null]) {
      final callerDigests = await listRecentAuthorizedDigests(
        db,
        currentConversationId: normalCurrent.id,
        currentAssistantId: callerId,
        currentProjectId: null,
        accessScope: MemoryAccessScope.assistantProjectAndGlobal,
        query: 'PRIV1-OWN-04',
      );
      expect(
        callerDigests.any(
          (d) =>
              d.conversation.id == priv1OwnOld.id ||
              d.conversation.id == priv1Current.id,
        ),
        isFalse,
        reason: 'caller=$callerId 不得在概览中看到隐私一号会话',
      );

      final callerPolicy = resolveEffectiveContextPolicy(
        global: global,
        assistantPolicy: const AssistantContextPolicy(),
        assistantConversationPrivacyEnabled: callerId == 'a-privacy-2',
      );
      final callerAuth = buildCrossConversationAuth(
        assistants: assistants,
        personalization: personalization,
        conversations: conversations,
        conversationId: normalCurrent.id,
        assistantId: callerId,
        projectId: null,
        effectivePolicy: callerPolicy,
      );
      final callerSearch = SearchHistoryTool(db: db, auth: callerAuth);
      final callerRead = ReadConversationTool(
        db: db,
        conversations: conversations,
        auth: callerAuth,
      );
      final callerCtx = ToolContext(
        conversationId: normalCurrent.id,
        runId: 'run-in-$callerId',
        toolCallId: 'tc-in-$callerId',
        storage: storage,
        attachments: const [],
        workspaceDirectory: dir.path,
      );
      final searchPriv1 = await callerSearch.execute(
        {'query': 'PRIV1-OWN-04'},
        callerCtx,
        RunCancellation(),
      );
      expect(searchPriv1.ok, isTrue);
      expect((jsonDecode(searchPriv1.content) as Map)['hits'], isEmpty);

      final readPriv1 = await callerRead.execute(
        {'conversationId': priv1OwnOld.id},
        callerCtx,
        RunCancellation(),
      );
      expect(readPriv1.ok, isFalse);
      expect(readPriv1.errorCode, 'historyScope');
    }

    // 4. 删除开启对话隐私的助手后，其遗留会话标记 assistantVisibilityRestricted=true，仍不可被其他助手读取。
    await assistants.delete('a-privacy-1');
    final orphaned = await conversations.getThread(priv1OwnOld.id);
    expect(orphaned, isNotNull);
    expect(orphaned!.conversation.assistantId, isNull);
    expect(orphaned.conversation.assistantVisibilityRestricted, isTrue);

    for (final callerId in <String?>['a1', null]) {
      final allowedAfterDelete = await isConversationAuthorizedForRecall(
        db,
        target: orphaned.conversation,
        currentConversationId: normalCurrent.id,
        currentAssistantId: callerId,
        currentProjectId: null,
        accessScope: MemoryAccessScope.assistantProjectAndGlobal,
      );
      expect(allowedAfterDelete, isFalse);
    }
  });

  test('中途开启助手对话隐私立即拦截实时工具、脱敏历史跨会话工具回执并拒绝 read_history 回读', () async {
    await assistants.save(
      Assistant(
        id: 'a-target-open',
        name: '目标助手',
        systemPrompt: '',
        memoryScope: MemoryScope.assistantAndGlobal,
        contextPolicy: const AssistantContextPolicy(),
        conversationPrivacyEnabled: false,
        createdAt: DateTime(2026),
      ),
    );
    final targetConv = await conversations.createConversation(
      title: '目标助手公开记录',
      assistantId: 'a-target-open',
    );
    final targetMsgId = await seedMessage(
      targetConv.id,
      '关键口令 MID-PRIVACY-SECRET-99',
    );

    final callerConv = await conversations.createConversation(
      title: '主力助手排查会话',
      assistantId: 'a1',
    );
    final u1 = await seedMessage(callerConv.id, '帮我查一下关键口令');

    final global = await personalization.load();
    final frozenOpen = resolveEffectiveContextPolicy(
      global: global,
      assistantPolicy: const AssistantContextPolicy(),
    );
    final auth = buildCrossConversationAuth(
      assistants: assistants,
      personalization: personalization,
      conversations: conversations,
      conversationId: callerConv.id,
      assistantId: 'a1',
      projectId: null,
      effectivePolicy: frozenOpen,
    );
    final searchTool = SearchHistoryTool(db: db, auth: auth);
    final readTool = ReadConversationTool(
      db: db,
      conversations: conversations,
      auth: auth,
    );
    final ctx = ToolContext(
      conversationId: callerConv.id,
      runId: 'run-mid-privacy',
      toolCallId: 'tc-mid-read',
      storage: storage,
      attachments: const [],
      workspaceDirectory: dir.path,
    );

    // 开启前：正常检索与回读。
    final beforeRead = await readTool.execute(
      {'conversationId': targetConv.id, 'messageId': targetMsgId},
      ctx,
      RunCancellation(),
    );
    expect(beforeRead.ok, isTrue);
    expect(beforeRead.content, contains('MID-PRIVACY-SECRET-99'));

    // 落盘一次历史 read_conversation 工具调用记录，用于验证后续重放脱敏与 read_history 拦截。
    final runsRepo = AgentRunRepository(db);
    final callsRepo = ToolCallRepository(db);
    final run = await runsRepo.create(
      AgentRun(
        id: 'run-mid-privacy',
        conversationId: callerConv.id,
        assistantId: 'a1',
        inputMessageId: u1,
        configuration: RunConfiguration(
          contextWindow: 128000,
          connection: const RunConnection(
            profileId: 'p1',
            protocol: 'openai',
            baseUrl: 'https://example.invalid',
            requiresKey: false,
          ),
          modelSelection: const ModelSelection(profileId: 'p1', modelId: 'm1'),
          systemPrompt: '',
        ),
        createdAt: DateTime.now(),
      ),
    );
    final assistantCallMsg = await seedMessage(
      callerConv.id,
      '',
      role: ChatRole.assistant,
      parentId: u1,
      parts: const [ToolCallPart(toolCallId: 'tc-mid-record')],
    );
    await callsRepo.create(
      ToolCallRecord(
        id: 'tc-mid-record',
        runId: run.id,
        assistantMessageId: assistantCallMsg,
        providerCallId: 'call-mid-1',
        toolName: 'read_conversation',
        arguments: {'conversationId': targetConv.id},
        target: targetConv.id,
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.allow,
        status: ToolCallStatus.succeeded,
        result: beforeRead.content,
        createdAt: DateTime.now(),
      ),
    );

    // 中途给目标助手开启对话隐私。
    final targetAssistant = (await assistants.getById('a-target-open'))!;
    await assistants.save(
      targetAssistant.copyWith(conversationPrivacyEnabled: true),
    );

    // 1. 实时工具调用立刻被拦截。
    final afterSearch = await searchTool.execute(
      {'query': 'MID-PRIVACY-SECRET-99'},
      ctx,
      RunCancellation(),
    );
    expect(afterSearch.ok, isTrue);
    expect((jsonDecode(afterSearch.content) as Map)['hits'], isEmpty);

    final afterRead = await readTool.execute(
      {'conversationId': targetConv.id, 'messageId': targetMsgId},
      ctx,
      RunCancellation(),
    );
    expect(afterRead.ok, isFalse);
    expect(afterRead.errorCode, 'historyScope');

    // 2. 历史消息重放投影自动脱敏已撤销授权的 read_conversation 回执。
    final filtered = await filterRevokedToolHistory(
      [
        ResolvedMessage(
          role: ChatRole.assistant,
          parts: [
            ResolvedToolCall(
              recordId: 'tc-mid-record',
              callId: 'call-mid-1',
              toolName: 'read_conversation',
              arguments: {'conversationId': targetConv.id},
            ),
          ],
        ),
        ResolvedMessage(
          role: ChatRole.tool,
          parts: [
            ResolvedToolResult(
              recordId: 'tc-mid-record',
              callId: 'call-mid-1',
              content: beforeRead.content,
            ),
          ],
        ),
      ],
      policy: frozenOpen,
      conversationId: callerConv.id,
      assistantId: 'a1',
      projectId: null,
      db: db,
    );
    final filteredToolText = filtered.last.parts
        .whereType<ResolvedToolResult>()
        .single
        .content;
    expect(filteredToolText, isNot(contains('MID-PRIVACY-SECRET-99')));
    expect(filteredToolText, contains('不再满足当前读取授权'));

    // 3. read_history 回读该工具记录同样被拦截。
    final readHistory = ReadHistoryTool(
      conversations,
      callsRepo,
      auth: auth,
      db: db,
    );
    final blockedReplay = await readHistory.execute(
      {'sourceId': 'tc-mid-record'},
      ctx,
      RunCancellation(),
    );
    expect(blockedReplay.ok, isFalse);
    expect(blockedReplay.errorCode, 'historyScope');

    // 4. 关闭目标助手对话隐私，改为给调用方 a1 中途开启对话隐私，同样实时拦截。
    await assistants.save(
      targetAssistant.copyWith(conversationPrivacyEnabled: false),
    );
    final a1 = (await assistants.getById('a1'))!;
    await assistants.save(a1.copyWith(conversationPrivacyEnabled: true));

    final blockedByCallerPrivacy = await readTool.execute(
      {'conversationId': targetConv.id, 'messageId': targetMsgId},
      ctx,
      RunCancellation(),
    );
    expect(blockedByCallerPrivacy.ok, isFalse);
    expect(blockedByCallerPrivacy.errorCode, 'historyScope');
  });
}
