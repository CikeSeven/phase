import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/attachment_storage.dart';
import 'package:phase/data/datasources/local/chat_mode_schema_upgrade.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/conversation_mode.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/models/writing_block.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/queued_message_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/chat/chat_message_queue.dart';
import 'package:phase/features/chat/context/context_builder.dart';
import 'package:phase/features/chat/context/request_debug_snapshot.dart';
import 'package:phase/features/tools/extension_tool_presentation.dart';
import 'package:phase/features/tools/mcp_tool_presentation.dart';
import 'package:phase/features/tools/tool_catalog_search.dart';
import 'package:phase/features/writing_block/writing_block_session.dart';

void main() {
  const dbKey =
      'a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f90';

  test('RequestRedactor 移除无查询参数 URL 的 userInfo，并递归脱敏 JSON 字符串 arguments', () {
    final cleanUri = RequestRedactor.redactUri(
      Uri.parse('https://alice:top-secret@api.example.com/v1/chat'),
    );
    expect(cleanUri.userInfo, isEmpty);
    expect(cleanUri.toString(), 'https://api.example.com/v1/chat');

    final inlineClean = RequestRedactor.redactString(
      'endpoint is https://bob:pw123456@gw.internal/hook',
    );
    expect(inlineClean, isNot(contains('bob')));
    expect(inlineClean, isNot(contains('pw123456')));

    final payload = RequestRedactor.redactPayload({
      'messages': [
        {
          'role': 'assistant',
          'tool_calls': [
            {
              'function': {
                'name': 'login',
                'arguments': jsonEncode({
                  'username': 'alice',
                  'password': 'plain-password-without-prefix',
                  'url': 'https://u:p@host.test/api?token=abc',
                }),
              },
            },
            {
              'function': {
                'name': 'partial',
                'arguments': '{"password":"truncated-secret',
              },
            },
          ],
        },
      ],
    });
    final serialized = jsonEncode(payload);
    expect(serialized, isNot(contains('plain-password-without-prefix')));
    expect(serialized, isNot(contains('truncated-secret')));
    expect(serialized, isNot(contains('u:p@')));
    expect(serialized, isNot(contains('token=abc')));
    expect(serialized, contains('alice'));
  });

  test('tool_search 展示摘要、展开卡片与纯文本投影脱敏查询词和工具描述中的 URL 凭据', () {
    final resultJson = jsonEncode({
      'totalMatches': 1,
      'hasMore': false,
      'tools': [
        {
          'sourceKind': 'mcp',
          'sourceId': 'srv-1',
          'sourceName': 'Remote',
          'toolName': 'sync',
          'description':
              '连接 https://user:secret@remote.test/hook?api_key=xyz987 同步数据',
        },
      ],
    });
    final record = ToolCallRecord(
      id: 'tc-1',
      runId: 'run-1',
      assistantMessageId: 'msg-1',
      toolName: 'tool_search',
      arguments: const {
        'query': 'https://admin:pass@my.host/path?token=my_secret_tok',
      },
      channel: ExecutionChannel.app,
      defaultPolicy: ToolPolicy.allow,
      status: ToolCallStatus.succeeded,
      result: resultJson,
      createdAt: DateTime(2026, 12, 18),
    );
    final detail = extensionToolDetail(record);
    expect(detail, isNot(contains('admin:pass')));
    expect(detail, isNot(contains('my_secret_tok')));

    final view = McpSearchViewData.fromRecord(record);
    expect(view.query, isNot(contains('admin:pass')));
    expect(view.query, isNot(contains('my_secret_tok')));
    expect(view.tools.single.description, isNot(contains('user:secret')));
    expect(view.tools.single.description, isNot(contains('xyz987')));

    final plain = presentMcpSearchText(
      jsonDecode(resultJson) as Map<String, dynamic>,
      unified: true,
    );
    expect(plain, isNot(contains('user:secret')));
    expect(plain, isNot(contains('xyz987')));
  });

  test('ToolCatalogSearchEngine.propertyPath 按包装后累计字节严守剩余预算上限', () {
    Map<String, dynamic> propSchema(String tag) => {
      'type': 'object',
      'properties': {
        'payload': {'type': 'string', 'description': '$tag ${'x' * 4500}'},
      },
    };
    final entries = [
      ToolCatalogEntry(
        sourceKind: 'mcp',
        sourceId: 's1',
        sourceName: 'Srv',
        domain: 'mcp',
        toolName: 'tool_a',
        description: '工具 A',
        inputSchema: propSchema('A'),
        definitionRevision: 'r1',
        activationMode: 'mcp_proxy',
      ),
      ToolCatalogEntry(
        sourceKind: 'mcp',
        sourceId: 's1',
        sourceName: 'Srv',
        domain: 'mcp',
        toolName: 'tool_b',
        description: '工具 B',
        inputSchema: propSchema('B'),
        definitionRevision: 'r2',
        activationMode: 'mcp_proxy',
      ),
    ];

    // 剩余预算 8 KiB：单条 ~4.8 KiB 可放入，但两条 ~9.6 KiB 必须分页而非一起返回
    final paged = ToolCatalogSearchEngine.search(
      entries: entries,
      query: 'tool',
      propertyPath: 'payload',
      remainingContextBudgetBytes: 8 * 1024,
    );
    expect(paged.isError, isFalse);
    expect(paged.items, hasLength(1));
    expect(paged.hasMore, isTrue);
    expect(paged.nextOffset, 1);

    // 剩余预算仅 2 KiB：首条包装后放不下时直接报 schemaExceedsContextBudget
    final tooTight = ToolCatalogSearchEngine.search(
      entries: entries,
      query: 'tool',
      propertyPath: 'payload',
      remainingContextBudgetBytes: 2 * 1024,
    );
    expect(tooTight.isError, isTrue);
    expect(tooTight.errorCode, 'schemaExceedsContextBudget');
  });

  test('复制与分叉会话保留 Agent 对话模式，并重映射 UiEventPart.meta 中的冻结草稿引用', () async {
    final tempDir = Directory.systemTemp.createTempSync('phase_copy_remap');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final db = openAppDatabase(
      path: p.join(tempDir.path, 'phase.sqlite'),
      hexKey: dbKey,
      background: false,
    );
    addTearDown(db.close);
    final workspaces = WorkspaceRepository(db, tempDir);
    final attachments = AttachmentStorage(Directory(p.join(tempDir.path, 'a')));
    final repo = ConversationRepository(
      db,
      workspaces: workspaces,
      attachments: attachments,
    );

    final conv = await repo.createConversation(
      title: '原 Agent 会话',
      conversationMode: ConversationMode.agent,
    );
    final draftMsg = ChatMessage(
      id: 'm-draft',
      conversationId: conv.id,
      role: ChatRole.assistant,
      status: MessageStatus.completed,
      parts: const [
        WritingBlockPart(
          draftId: 'd1',
          blockId: 'b1',
          title: '草稿',
          content: '初稿',
        ),
      ],
      createdAt: DateTime(2026, 12, 18, 10),
    );
    await repo.appendMessage(draftMsg);

    final snapshot = FrozenWritingDraftSnapshot.freeze(
      target: WritingBlockTargetRef(
        conversationId: conv.id,
        branchId: '',
        messageId: draftMsg.id,
        blockId: 'b1',
        draftId: 'd1',
        title: '草稿',
        selectedVersionId: 'v1',
      ),
      baseVersionId: 'v1',
      content: '初稿手改',
    );
    final polishReq = ChatMessage(
      id: 'm-polish',
      conversationId: conv.id,
      parentId: draftMsg.id,
      role: ChatRole.user,
      status: MessageStatus.completed,
      parts: [
        const TextPart(text: '润色'),
        WritingBlockSessionController.buildSnapshotEventPart(snapshot),
      ],
      createdAt: DateTime(2026, 12, 18, 10, 1),
    );
    await repo.appendMessage(polishReq);
    final polishReply = ChatMessage(
      id: 'm-polish-reply',
      conversationId: conv.id,
      parentId: polishReq.id,
      role: ChatRole.assistant,
      status: MessageStatus.completed,
      parts: const [TextPart(text: '已润色完成')],
      createdAt: DateTime(2026, 12, 18, 10, 2),
    );
    await repo.appendMessage(polishReply);

    final forked = await repo.forkConversation(
      conv.id,
      untilMessageId: polishReply.id,
    );
    expect(forked.conversationMode, ConversationMode.agent);

    final forkedThread = (await repo.getThread(forked.id))!;
    final copiedDraft = forkedThread.branch[0];
    final copiedPolish = forkedThread.branch[1];
    final extracted = WritingBlockSessionController.extractSnapshotFromMessage(
      copiedPolish,
    );
    expect(extracted, isNotNull);
    expect(extracted!.target.conversationId, forked.id);
    expect(extracted.target.messageId, copiedDraft.id);
    expect(extracted.target.messageId, isNot(draftMsg.id));
  });

  test('升级迁移为既有兄弟分叉消息树回填独立持久 branch_id 与血缘记录', () async {
    final tempDir = Directory.systemTemp.createTempSync('phase_legacy_fork');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final db = openAppDatabase(
      path: p.join(tempDir.path, 'phase.sqlite'),
      hexKey: dbKey,
      background: false,
    );
    addTearDown(db.close);

    final t0 = DateTime(2026, 12, 18, 9);
    await db
        .into(db.conversations)
        .insert(
          ConversationsCompanion.insert(
            id: 'c-legacy',
            title: '旧分叉会话',
            createdAt: t0,
            updatedAt: t0,
          ),
        );
    // 模拟 v24 升上来的两条兄弟分支（branch_id 初始全为空字符串 ''）
    for (final row in [
      MessagesCompanion.insert(
        id: 'm-root',
        conversationId: 'c-legacy',
        role: ChatRole.user,
        status: MessageStatus.completed,
        partsJson: const Value('[]'),
        createdAt: t0,
      ),
      MessagesCompanion.insert(
        id: 'm-a1',
        conversationId: 'c-legacy',
        parentId: const Value('m-root'),
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        partsJson: const Value('[]'),
        createdAt: t0.add(const Duration(seconds: 1)),
      ),
      MessagesCompanion.insert(
        id: 'm-b1',
        conversationId: 'c-legacy',
        parentId: const Value('m-root'),
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        partsJson: const Value('[]'),
        createdAt: t0.add(const Duration(seconds: 2)),
      ),
      MessagesCompanion.insert(
        id: 'm-b2',
        conversationId: 'c-legacy',
        parentId: const Value('m-b1'),
        role: ChatRole.user,
        status: MessageStatus.completed,
        partsJson: const Value('[]'),
        createdAt: t0.add(const Duration(seconds: 3)),
      ),
    ]) {
      await db.into(db.messages).insert(row);
    }

    await upgradeChatModeSchema(db, db.createMigrator());

    final msgs = {
      for (final m in await db.select(db.messages).get()) m.id: m.branchId,
    };
    expect(msgs['m-root'], '');
    expect(msgs['m-a1'], '');
    expect(msgs['m-b1'], isNotEmpty);
    expect(msgs['m-b2'], msgs['m-b1']);

    final branches = await db.select(db.conversationBranches).get();
    expect(branches, hasLength(1));
    expect(branches.single.id, msgs['m-b1']);
    expect(branches.single.forkAfterMessageId, 'm-root');
  });

  test('QueuedMessageRepository.syncConversation 保留在途消费条目不被并发同步误删', () async {
    final tempDir = Directory.systemTemp.createTempSync('phase_q_preserve');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final db = openAppDatabase(
      path: p.join(tempDir.path, 'phase.sqlite'),
      hexKey: dbKey,
      background: false,
    );
    addTearDown(db.close);

    final now = DateTime(2026, 12, 18, 12);
    await db
        .into(db.conversations)
        .insert(
          ConversationsCompanion.insert(
            id: 'c1',
            title: '队列测试',
            createdAt: now,
            updatedAt: now,
          ),
        );

    final repo = QueuedMessageRepository(db);
    final inFlight = QueuedChatMessage(
      id: 'q-inflight',
      conversationId: 'c1',
      branchId: '',
      text: '在途插话',
      createdAt: now,
      kind: QueuedMessageKind.steering,
    );
    final nextQueued = QueuedChatMessage(
      id: 'q-second',
      conversationId: 'c1',
      branchId: '',
      text: '新排队',
      createdAt: now.add(const Duration(seconds: 1)),
    );
    await repo.upsert(inFlight);

    // 内存队列已取走 q-inflight 并新增 q-second，同步时传入 preserveIds 保护 q-inflight
    await repo.syncConversation(
      'c1',
      ConversationMessageQueueState(queuedMessages: [nextQueued]),
      preserveIds: {'q-inflight'},
    );
    final rows = await db.select(db.queuedChatMessages).get();
    expect(rows.map((r) => r.id).toSet(), {'q-inflight', 'q-second'});
  });

  test('远程 SSH shell 判定为不可逆外部工具，且压缩证据保留 unknownOutcome 终态分类', () {
    expect(
      ToolCallRecord.isIrreversibleExternalTool('shell', const {
        'command': 'rm -rf /tmp/x',
      }, isRemoteSshWorkspace: false),
      isFalse,
    );
    expect(
      ToolCallRecord.isIrreversibleExternalTool('shell', const {
        'command': 'systemctl restart app',
      }, isRemoteSshWorkspace: true),
      isTrue,
    );

    const uncertainCancelled = ResolvedToolResult(
      callId: 'c1',
      recordId: 'r1',
      status: 'cancelled',
      closed: true,
      content: '已发出但结果不明',
      isError: true,
      isUncertainOutcome: true,
    );
    expect(toolResultTerminalCategory(uncertainCancelled), 'unknownOutcome');
  });
}
