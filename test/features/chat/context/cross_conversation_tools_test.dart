import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/utils/id.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/assistant.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/context_summary.dart';
import 'package:phase/data/models/memory_entry.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/personalization.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/repositories/agent_context_repository.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/cross_conversation_queries.dart';
import 'package:phase/data/repositories/personalization_repository.dart';
import 'package:phase/data/repositories/project_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/chat/context/cross_conversation_tools.dart';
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

    // 保存一条针对当前分支且 completed + applied 的有效摘要后，优先采信该摘要。
    await summaryRepo.save(
      ContextSummary(
        id: 'sum-valid',
        conversationId: branchedConv.id,
        runId: 'run-valid',
        branchEndId: activeBranchLeaf,
        coveredMessageIds: [rootId, activeBranchLeaf],
        fingerprint: 'fp-valid',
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
}
