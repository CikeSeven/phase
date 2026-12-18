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
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/cross_conversation_queries.dart';
import 'package:phase/data/repositories/personalization_repository.dart';
import 'package:phase/data/repositories/project_repository.dart';
import 'package:phase/data/repositories/tool_call_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/chat/context/context_builder.dart';
import 'package:phase/features/chat/context/cross_conversation_tools.dart';
import 'package:phase/features/chat/context/read_history_tool.dart';
import 'package:phase/features/chat/context/tool_history_authorization.dart';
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
  }) async {
    final msg = await conversations.appendMessage(
      ChatMessage(
        id: generateId(),
        conversationId: conversationId,
        parentId: parentId,
        role: role,
        status: MessageStatus.completed,
        parts: [TextPart(text: text)],
        createdAt: DateTime.now(),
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
}
