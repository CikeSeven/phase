import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/assistant.dart';
import 'package:phase/data/models/memory_entry.dart';
import 'package:phase/data/models/personalization.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/memory_governance.dart';
import 'package:phase/data/repositories/memory_repository.dart';
import 'package:phase/data/repositories/personalization_repository.dart';
import 'package:phase/data/repositories/project_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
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
  late MemoryRepository memories;
  late AssistantRepository assistants;
  late PersonalizationRepository personalization;
  late WorkspaceRepository workspaces;
  late ConversationRepository conversations;
  late ProjectRepository projects;
  late ToolStorage storage;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('phase_mem_tools');
    db = openAppDatabase(
      path: p.join(dir.path, 'phase.sqlite'),
      hexKey: '0123456789abcdef' * 4,
      background: false,
    );
    memories = MemoryRepository(db);
    assistants = AssistantRepository(db);
    personalization = PersonalizationRepository(db);
    workspaces = WorkspaceRepository(db, dir);
    conversations = ConversationRepository(db, workspaces: workspaces);
    projects = ProjectRepository(db, workspaces);
    storage = _NoopToolStorage(dir.path);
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
        ),
        createdAt: DateTime(2026),
      ),
    );
  });

  tearDown(() async {
    await db.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  ToolContext toolCtx(String conversationId) => ToolContext(
    conversationId: conversationId,
    runId: 'run-1',
    toolCallId: 'tc-1',
    storage: storage,
    attachments: const [],
    workspaceDirectory: dir.path,
  );

  test(
    'write_memory / read_memory / update_memory / delete_memory 全链路及作用域隔离',
    () async {
      final project = await projects.create('研发项目');
      final conv = await conversations.createProjectConversation(
        project.id,
        title: '测试会话',
        assistantId: 'a1',
      );
      final global = await personalization.load();
      final assistant = (await assistants.getById('a1'))!;
      final effective = resolveEffectiveContextPolicy(
        global: global,
        assistantPolicy: assistant.contextPolicy,
        hasProject: true,
      );

      final auth = MemoryToolAuth(
        assistants: assistants,
        personalization: personalization,
        conversations: conversations,
        conversationId: conv.id,
        assistantId: 'a1',
        projectId: project.id,
        scope: MemoryScope.assistantAndGlobal,
        effectivePolicy: effective,
      );

      final writeTool = MemoryTool(
        repository: memories,
        assistants: assistants,
        personalization: personalization,
        conversations: conversations,
        conversationId: conv.id,
        assistantId: 'a1',
        projectId: project.id,
        scope: MemoryScope.assistantAndGlobal,
        effectivePolicy: effective,
        sourceMessageId: 'msg-1',
        write: true,
      );
      final readTool = MemoryTool(
        repository: memories,
        assistants: assistants,
        personalization: personalization,
        conversations: conversations,
        conversationId: conv.id,
        assistantId: 'a1',
        projectId: project.id,
        scope: MemoryScope.assistantAndGlobal,
        effectivePolicy: effective,
        sourceMessageId: 'msg-1',
        write: false,
      );
      final updateTool = UpdateMemoryTool(
        repository: memories,
        auth: auth,
        sourceMessageId: 'msg-2',
      );
      final deleteTool = DeleteMemoryTool(repository: memories, auth: auth);
      final cancel = RunCancellation();

      // 1. 写入项目记忆。
      final writeRes = await writeTool.execute(
        {
          'content': '本项目接口统一返回 Result 结构，错误使用 Failure 映射',
          'scope': 'project',
          'category': 'project',
          'pinned': true,
        },
        toolCtx(conv.id),
        cancel,
      );
      expect(writeRes.ok, isTrue);
      final written = jsonDecode(writeRes.content) as Map<String, dynamic>;
      final memId = written['id'] as String;
      expect(written['scope'], 'project');
      expect(written['pinned'], isTrue);

      // 2. 写入重复内容自动去重并返回 duplicate。
      final dupRes = await writeTool.execute(
        {'content': '本项目接口统一返回 Result 结构，错误使用 Failure 映射', 'scope': 'project'},
        toolCtx(conv.id),
        cancel,
      );
      expect(dupRes.ok, isTrue);
      expect((jsonDecode(dupRes.content) as Map)['action'], 'duplicate');

      // 3. 写入另一助手的私有记忆，确认 read_memory / update_memory / delete_memory 不可越权访问。
      final foreign = await memories.add(
        scopeType: MemoryScopeType.assistant,
        ownerId: 'a-other',
        assistantId: 'a-other',
        content: '另一助手秘密配置：禁止跨助手读取',
      );

      final readRes = await readTool.execute(
        {'query': 'Failure 映射'},
        toolCtx(conv.id),
        cancel,
      );
      expect(readRes.ok, isTrue);
      expect(readRes.content, contains(memId));
      expect(readRes.content, isNot(contains(foreign.id)));

      final foreignUpdate = await updateTool.execute(
        {'id': foreign.id, 'content': '越权修改'},
        toolCtx(conv.id),
        cancel,
      );
      expect(foreignUpdate.ok, isFalse);

      final foreignDelete = await deleteTool.execute(
        {'id': foreign.id},
        toolCtx(conv.id),
        cancel,
      );
      expect(foreignDelete.ok, isFalse);

      // 4. 更新已授权记忆（含乐观锁版本校验）。
      final badRevUpdate = await updateTool.execute(
        {'id': memId, 'content': '过期版本修改', 'expectedRevision': 99},
        toolCtx(conv.id),
        cancel,
      );
      expect(badRevUpdate.ok, isFalse);

      final okUpdate = await updateTool.execute(
        {
          'id': memId,
          'content': '本项目接口统一返回 Result，异常全部映射为 Failure',
          'expectedRevision': 1,
        },
        toolCtx(conv.id),
        cancel,
      );
      expect(okUpdate.ok, isTrue);
      expect((jsonDecode(okUpdate.content) as Map)['revision'], 2);

      // 5. 删除并加入遗忘抑制。
      final delRes = await deleteTool.execute(
        {'id': memId, 'suppress': true},
        toolCtx(conv.id),
        cancel,
      );
      expect(delRes.ok, isTrue);
      expect(await memories.getById(memId), isNull);
      expect(await memories.listSuppressions(), isNotEmpty);
    },
  );

  test('运行中途切换为临时会话时立即拒绝读写与修改记忆', () async {
    final conv = await conversations.createConversation(
      title: '常规会话',
      assistantId: 'a1',
    );
    final global = await personalization.load();
    final assistant = (await assistants.getById('a1'))!;
    final frozen = resolveEffectiveContextPolicy(
      global: global,
      assistantPolicy: assistant.contextPolicy,
    );
    final auth = MemoryToolAuth(
      assistants: assistants,
      personalization: personalization,
      conversations: conversations,
      conversationId: conv.id,
      assistantId: 'a1',
      scope: MemoryScope.assistantAndGlobal,
      effectivePolicy: frozen,
    );
    final updateTool = UpdateMemoryTool(
      repository: memories,
      auth: auth,
      sourceMessageId: 'msg-x',
    );
    final entry = await memories.add(content: '长期偏好');

    // 切换为临时会话后，即便冻结策略允许，实时复核也立即拦截。
    await conversations.setTemporary(conv.id, isTemporary: true);
    expect(await updateTool.currentPolicy(), ToolPolicy.deny);
    final outcome = await updateTool.execute(
      {'id': entry.id, 'content': '临时会话尝试写回'},
      toolCtx(conv.id),
      RunCancellation(),
    );
    expect(outcome.ok, isFalse);
  });

  test('写入范围宽于读取范围时，write_memory 冲突回执与 update_memory 状态修改不泄漏无权读取的正文', () async {
    await personalization.save(
      const GlobalPersonalizationSettings(
        memoryReadScope: MemoryAccessScope.none,
        memoryWriteScope: MemoryAccessScope.assistantAndGlobal,
        memoryWriteApproval: ToolPolicy.allow,
      ),
    );
    await assistants.save(
      Assistant(
        id: 'a-write-only',
        name: '只写助手',
        systemPrompt: '',
        memoryScope: MemoryScope.assistantAndGlobal,
        contextPolicy: const AssistantContextPolicy(
          memoryReadScope: MemoryAccessScope.none,
          memoryWriteScope: MemoryAccessScope.assistantAndGlobal,
          memoryWriteApproval: ToolPolicy.allow,
        ),
        createdAt: DateTime(2026),
      ),
    );
    final conv = await conversations.createConversation(
      title: '只写会话',
      assistantId: 'a-write-only',
    );
    final existing = await memories.add(
      content: '用户内部偏好：加密存储采用 SQLCipher 方案与独立密钥管理',
    );
    final global = await personalization.load();
    final assistant = (await assistants.getById('a-write-only'))!;
    final effective = resolveEffectiveContextPolicy(
      global: global,
      assistantPolicy: assistant.contextPolicy,
    );
    final auth = MemoryToolAuth(
      assistants: assistants,
      personalization: personalization,
      conversations: conversations,
      conversationId: conv.id,
      assistantId: 'a-write-only',
      scope: MemoryScope.assistantAndGlobal,
      effectivePolicy: effective,
    );
    final writeTool = MemoryTool(
      repository: memories,
      assistants: assistants,
      personalization: personalization,
      conversations: conversations,
      conversationId: conv.id,
      assistantId: 'a-write-only',
      scope: MemoryScope.assistantAndGlobal,
      effectivePolicy: effective,
      sourceMessageId: 'm-1',
      write: true,
    );
    final updateTool = UpdateMemoryTool(
      repository: memories,
      auth: auth,
      sourceMessageId: 'm-2',
    );

    final conflictRes = await writeTool.execute(
      {'content': '用户内部偏好：加密存储采用 SQLCipher 方案与独立密钥体系', 'scope': 'global'},
      toolCtx(conv.id),
      RunCancellation(),
    );
    expect(conflictRes.ok, isFalse);
    final conflictPayload =
        jsonDecode(conflictRes.content) as Map<String, dynamic>;
    final conflictItems = conflictPayload['conflicts'] as List;
    expect(conflictItems, isNotEmpty);
    expect((conflictItems.first as Map).containsKey('content'), isFalse);
    expect(conflictRes.content, isNot(contains('独立密钥管理')));

    final pinRes = await updateTool.execute(
      {'id': existing.id, 'expectedRevision': 1, 'pinned': true},
      toolCtx(conv.id),
      RunCancellation(),
    );
    expect(pinRes.ok, isTrue);
    final pinPayload = jsonDecode(pinRes.content) as Map<String, dynamic>;
    expect(pinPayload['pinned'], isTrue);
    expect(pinPayload.containsKey('content'), isFalse);
    expect(pinRes.content, isNot(contains('独立密钥管理')));
  });

  test('update_memory 合并次要记忆时必须提供全部 expectedMergeRevisions 且校验一致', () async {
    final conv = await conversations.createConversation(
      title: '合并版本校验会话',
      assistantId: 'a1',
    );
    final global = await personalization.load();
    final assistant = (await assistants.getById('a1'))!;
    final effective = resolveEffectiveContextPolicy(
      global: global,
      assistantPolicy: assistant.contextPolicy,
    );
    final auth = MemoryToolAuth(
      assistants: assistants,
      personalization: personalization,
      conversations: conversations,
      conversationId: conv.id,
      assistantId: 'a1',
      scope: MemoryScope.assistantAndGlobal,
      effectivePolicy: effective,
    );
    final updateTool = UpdateMemoryTool(
      repository: memories,
      auth: auth,
      sourceMessageId: 'msg-merge',
    );
    final primary = await memories.add(content: '主记忆条目');
    final secondary = await memories.add(content: '次要记忆条目');

    // 省略 expectedMergeRevisions：参数校验和执行均必须拒绝，且不得删除次要条目。
    expect(
      updateTool.validateArguments({
        'id': primary.id,
        'expectedRevision': primary.revision,
        'content': '合并后的记忆正文',
        'mergeIds': [secondary.id],
      }),
      isNotNull,
    );
    final missingRev = await updateTool.execute(
      {
        'id': primary.id,
        'expectedRevision': primary.revision,
        'content': '合并后的记忆正文',
        'mergeIds': [secondary.id],
      },
      toolCtx(conv.id),
      RunCancellation(),
    );
    expect(missingRev.ok, isFalse);
    expect(await memories.getById(secondary.id), isNotNull);

    // 用户编辑次要条目后，持旧版本号合并必须拒绝并保留次要条目最新内容。
    await memories.update(secondary.id, content: '用户刚更新的次要记忆');
    final staleRev = await updateTool.execute(
      {
        'id': primary.id,
        'expectedRevision': primary.revision,
        'content': '基于旧内容生成的合并正文',
        'mergeIds': [secondary.id],
        'expectedMergeRevisions': {secondary.id: 1},
      },
      toolCtx(conv.id),
      RunCancellation(),
    );
    expect(staleRev.ok, isFalse);
    expect((await memories.getById(secondary.id))?.content, '用户刚更新的次要记忆');

    // 提供最新版本号后合并成功，且同步应用同时提交的 enabled、expiresAt / clearExpiresAt 字段。
    final latestSecondary = (await memories.getById(secondary.id))!;
    final expiryTarget = DateTime.utc(2027, 3, 15, 12, 0);
    final okMerge = await updateTool.execute(
      {
        'id': primary.id,
        'expectedRevision': primary.revision,
        'content': '融合最新次要内容后的合并正文',
        'mergeIds': [secondary.id],
        'expectedMergeRevisions': {secondary.id: latestSecondary.revision},
        'enabled': false,
        'expiresAt': expiryTarget.toIso8601String(),
      },
      toolCtx(conv.id),
      RunCancellation(),
    );
    expect(okMerge.ok, isTrue);
    expect(await memories.getById(secondary.id), isNull);
    final afterMerge = (await memories.getById(primary.id))!;
    expect(afterMerge.content, '融合最新次要内容后的合并正文');
    expect(afterMerge.enabled, isFalse);
    expect(afterMerge.expiresAt?.toUtc(), expiryTarget);

    // 再次合并并传 clearExpiresAt=true 与 enabled=true，应清空有效期并重新启用。
    final third = await memories.add(content: '第三条待吸收记忆');
    final clearMerge = await updateTool.execute(
      {
        'id': primary.id,
        'expectedRevision': afterMerge.revision,
        'content': '融合三条内容后的长期有效记忆',
        'mergeIds': [third.id],
        'expectedMergeRevisions': {third.id: third.revision},
        'enabled': true,
        'clearExpiresAt': true,
      },
      toolCtx(conv.id),
      RunCancellation(),
    );
    expect(clearMerge.ok, isTrue);
    final afterClear = (await memories.getById(primary.id))!;
    expect(afterClear.enabled, isTrue);
    expect(afterClear.expiresAt, isNull);

    // write_memory mode=merge 同样应用 expiresAt，且 describeAction 不暴露原始凭据内容。
    final writeTool = MemoryTool(
      repository: memories,
      assistants: assistants,
      personalization: personalization,
      conversations: conversations,
      conversationId: conv.id,
      assistantId: 'a1',
      scope: MemoryScope.assistantAndGlobal,
      sourceMessageId: 'msg-w-merge',
      write: true,
      effectivePolicy: effective,
    );
    final writeMergeExpiry = DateTime.utc(2027, 6, 1, 8, 30);
    final wMergeRes = await writeTool.execute(
      {
        'scope': 'global',
        'mode': 'merge',
        'targetId': primary.id,
        'expectedRevision': afterClear.revision,
        'content': '通过 write_memory 合并并设置有效期',
        'expiresAt': writeMergeExpiry.toIso8601String(),
      },
      toolCtx(conv.id),
      RunCancellation(),
    );
    expect(wMergeRes.ok, isTrue);
    expect(
      (await memories.getById(primary.id))?.expiresAt?.toUtc(),
      writeMergeExpiry,
    );
    expect(
      writeTool.describeAction({
        'scope': 'global',
        'content': '秘密 https://u:pass@host/x?token=top_secret_999',
      }),
      isNot(contains('top_secret_999')),
    );
    expect(
      updateTool.describeAction({
        'id': primary.id,
        'content': '秘密 Bearer secret_bearer_999',
      }),
      isNot(contains('secret_bearer_999')),
    );
  });
}
