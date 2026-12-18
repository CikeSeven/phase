import 'dart:convert';
import 'dart:ui';

import 'package:drift/drift.dart' show Value, Variable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/chat_mode_schema_upgrade.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/conversation_branch.dart';
import 'package:phase/data/models/mcp_server_profile.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_source.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/mcp_server_repository.dart';
import 'package:phase/data/repositories/queued_message_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/data/repositories/writing_block_repository.dart';
import 'package:phase/features/chat/chat_message_queue.dart';
import 'package:phase/features/chat/context/context_budget_governance.dart';
import 'package:phase/features/chat/context/request_debug_snapshot.dart';
import 'package:phase/features/chat/context/request_debug_store.dart';
import 'package:phase/features/mcp/mcp_connections.dart';
import 'package:phase/features/mcp/mcp_proxy_tools.dart';
import 'package:phase/features/mcp/mcp_runtime.dart';
import 'package:phase/features/tools/tool_search_tool.dart';
import 'package:phase/providers/request_dispatch_observer.dart';

import '../../support/fake_secure_storage.dart';
import '../../support/test_database.dart';

void main() {
  test('旧库升级回填已有兄弟分叉的持久 branch_id 与 conversation_branches 血缘', () async {
    final fixture = createTestDatabase(name: 'schema_upgrade_regression');
    final db = fixture.database;
    addTearDown(() async {
      await db.close();
      fixture.directory.deleteSync(recursive: true);
    });

    final now = DateTime(2026, 12, 18, 10, 0);
    await db
        .into(db.conversations)
        .insert(
          ConversationsCompanion.insert(
            id: 'c-legacy',
            title: '旧会话',
            createdAt: now,
            updatedAt: now,
          ),
        );
    for (final row in [
      MessagesCompanion.insert(
        id: 'u1',
        conversationId: 'c-legacy',
        role: ChatRole.user,
        status: MessageStatus.completed,
        partsJson: Value(jsonEncode([const TextPart(text: '问').toJson()])),
        createdAt: now,
      ),
      MessagesCompanion.insert(
        id: 'a1',
        conversationId: 'c-legacy',
        parentId: const Value('u1'),
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        partsJson: Value(jsonEncode([const TextPart(text: '主干').toJson()])),
        createdAt: now.add(const Duration(seconds: 1)),
      ),
      MessagesCompanion.insert(
        id: 'a2',
        conversationId: 'c-legacy',
        parentId: const Value('u1'),
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        partsJson: Value(jsonEncode([const TextPart(text: '兄弟').toJson()])),
        createdAt: now.add(const Duration(seconds: 2)),
      ),
    ]) {
      await db.into(db.messages).insert(row);
    }

    await upgradeChatModeSchema(db, db.createMigrator());

    final msgs = await db.select(db.messages).get();
    final byId = {for (final m in msgs) m.id: m};
    expect(byId['u1']!.branchId, kRootBranchId);
    expect(byId['a1']!.branchId, kRootBranchId);
    expect(byId['a2']!.branchId, isNot(kRootBranchId));
    final branches = await db.select(db.conversationBranches).get();
    expect(branches, hasLength(1));
    expect(branches.first.id, byId['a2']!.branchId);
    expect(branches.first.forkAfterMessageId, 'u1');
  });

  test('从祖先分叉会话继承当前活跃子分支的 Copy-on-Write 文案草稿', () async {
    final fixture = createTestDatabase(name: 'fork_cow_regression');
    final db = fixture.database;
    final convRepo = ConversationRepository(
      db,
      workspaces: WorkspaceRepository(db, fixture.directory),
    );
    final wbRepo = WritingBlockRepository(db);
    addTearDown(() async {
      await db.close();
      fixture.directory.deleteSync(recursive: true);
    });

    final conv = await convRepo.createConversation(title: '原会话');
    final u1 = await convRepo.appendMessage(
      ChatMessage(
        id: 'u1',
        conversationId: conv.id,
        role: ChatRole.user,
        parts: const [TextPart(text: '写一封邮件')],
        createdAt: DateTime(2026, 12, 18, 10, 0),
      ),
    );
    final a1 = await convRepo.appendMessage(
      ChatMessage(
        id: 'a1',
        conversationId: conv.id,
        parentId: u1.id,
        role: ChatRole.assistant,
        parts: const [
          WritingBlockPart(
            blockId: 'blk-1',
            draftId: 'draft-1',
            title: '邮件',
            content: '初稿',
          ),
        ],
        createdAt: DateTime(2026, 12, 18, 10, 1),
      ),
    );
    await wbRepo.saveLocalDraft(
      conversationId: conv.id,
      branchId: a1.branchId,
      messageId: a1.id,
      blockId: 'blk-1',
      draftId: 'draft-1',
      originalContent: '初稿',
      localDraftText: '根分支手改',
    );
    // 在 a1 之后制造子分支并覆写 a1 上的文案块
    final u2Root = await convRepo.appendMessage(
      ChatMessage(
        id: 'u2-root',
        conversationId: conv.id,
        parentId: a1.id,
        role: ChatRole.user,
        parts: const [TextPart(text: '根分支追问')],
        createdAt: DateTime(2026, 12, 18, 10, 2),
      ),
    );
    expect(u2Root.branchId, kRootBranchId);
    final u2b = await convRepo.appendMessage(
      ChatMessage(
        id: 'u2-b',
        conversationId: conv.id,
        parentId: a1.id,
        role: ChatRole.user,
        parts: const [TextPart(text: '子分支追问')],
        createdAt: DateTime(2026, 12, 18, 10, 3),
      ),
    );
    expect(u2b.branchId, isNot(kRootBranchId));
    final a2b = await convRepo.appendMessage(
      ChatMessage(
        id: 'a2-b',
        conversationId: conv.id,
        parentId: u2b.id,
        role: ChatRole.assistant,
        parts: const [TextPart(text: '子分支回复')],
        createdAt: DateTime(2026, 12, 18, 10, 4),
      ),
    );
    await wbRepo.saveLocalDraft(
      conversationId: conv.id,
      branchId: u2b.branchId,
      messageId: a1.id,
      blockId: 'blk-1',
      draftId: 'draft-1',
      originalContent: '初稿',
      localDraftText: '子分支手改',
    );

    final forked = await convRepo.forkConversation(
      conv.id,
      untilMessageId: a2b.id,
    );
    final forkedThread = await convRepo.getThread(forked.id);
    expect(forkedThread, isNotNull);
    final forkedA1 = forkedThread!.branch.firstWhere(
      (m) => m.role == ChatRole.assistant,
    );
    final inherited = await wbRepo.getByBlock(
      conversationId: forked.id,
      branchId: forkedThread.activeBranchId,
      messageId: forkedA1.id,
      blockId: 'blk-1',
    );
    expect(inherited?.localDraftText, '子分支手改');
  });

  test('RequestRedactor 脱敏自定义 Header、运行时密钥与 URL 凭据；后台暂停正文抓取', () {
    final headers = RequestRedactor.redactHeaders(
      {'X-Custom-Auth': 'plain-value', 'X-Safe': 'ok'},
      secretHeaderNames: const {'X-Custom-Auth'},
    );
    expect(headers['X-Custom-Auth'], '[REDACTED]');
    expect(headers['X-Safe'], 'ok');

    final uri = RequestRedactor.redactUri(
      Uri.parse('https://alice:pw123@api.example.com/v1?key=secret-k&q=hi'),
    );
    expect(uri.toString(), isNot(contains('alice')));
    expect(uri.toString(), isNot(contains('pw123')));
    expect(uri.toString(), isNot(contains('secret-k')));

    final payload = RequestRedactor.redactPayload(
      {
        'messages': [
          {'role': 'user', 'content': 'token is custom-runtime-secret'},
        ],
      },
      extraSecrets: const ['custom-runtime-secret'],
    );
    expect(jsonEncode(payload), isNot(contains('custom-runtime-secret')));

    final container = ProviderContainer();
    addTearDown(container.dispose);
    final store = container.read(requestDebugStoreProvider.notifier);
    store.setBodyCaptureEnabled(true);
    store.onAppLifecycleChanged(AppLifecycleState.paused);
    store.recordDispatched(
      requestId: 'req-bg',
      conversationId: 'c1',
      modelId: 'gpt-4o',
      isTemporarySession: false,
      event: DispatchedRequestEvent(
        protocol: ApiProtocol.openaiCompletions,
        uri: Uri.parse('https://api.example.com/v1/chat/completions'),
        headers: const {'Authorization': 'Bearer sk-1234567890123456'},
        payload: const {'model': 'gpt-4o'},
        dispatchedAt: DateTime(2026, 12, 18),
      ),
      breakdown: const ContextTokenBreakdown(behaviorPromptTokens: 10),
    );
    expect(
      container.read(requestDebugStoreProvider).payloadsFor('c1'),
      isEmpty,
    );
  });

  test(
    'QueuedMessageRepository.consumeAndPersistMessageTx 同步写入 FTS 且幂等防重',
    () async {
      final fixture = createTestDatabase(name: 'queue_consume_fts_regression');
      final db = fixture.database;
      final convRepo = ConversationRepository(
        db,
        workspaces: WorkspaceRepository(db, fixture.directory),
      );
      final queueRepo = QueuedMessageRepository(db);
      addTearDown(() async {
        await db.close();
        fixture.directory.deleteSync(recursive: true);
      });

      final conv = await convRepo.createConversation(title: '队列测试');
      final item = QueuedChatMessage(
        id: 'q-fts-1',
        conversationId: conv.id,
        branchId: kRootBranchId,
        text: '独特队列关键词xyz',
        createdAt: DateTime(2026, 12, 18, 12, 0),
      );
      await queueRepo.upsert(item);

      final first = await queueRepo.consumeAndPersistMessageTx(
        queued: item,
        parentId: null,
        parts: const [TextPart(text: '独特队列关键词xyz')],
      );
      expect(first.inserted, isTrue);

      final second = await queueRepo.consumeAndPersistMessageTx(
        queued: item,
        parentId: null,
        parts: const [TextPart(text: '独特队列关键词xyz')],
      );
      expect(second.inserted, isFalse);

      final ftsRows = await db
          .customSelect(
            'SELECT message_id FROM message_search_fts_index WHERE message_id = ?',
            variables: [Variable.withString('q-fts-1')],
          )
          .get();
      expect(
        ftsRows.map((r) => r.read<String>('message_id')),
        contains('q-fts-1'),
      );
    },
  );

  test(
    'McpCallTool 支持 nullable required 参数与 ToolCallRecord 不可逆外部工具识别',
    () async {
      final fixture = createTestDatabase(name: 'mcp_nullable_regression');
      final db = fixture.database;
      addTearDown(() async {
        await db.close();
        fixture.directory.deleteSync(recursive: true);
      });

      final server = McpServerProfile(
        id: 'srv-1',
        name: 'demo',
        transport: McpTransport.streamableHttp,
        endpoint: 'https://mcp.example.com',
        enabled: true,
        definitionRevision: 'rev-srv',
        createdAt: DateTime(2026, 12, 18),
        updatedAt: DateTime(2026, 12, 18),
      );
      final snap = ToolSnapshot(
        name: 'demo__create',
        description: 'create',
        inputSchema: const {
          'type': 'object',
          'required': ['cursor', 'note'],
          'properties': {
            'cursor': {
              'type': ['string', 'null'],
            },
            'note': {'type': 'string', 'nullable': true},
          },
        },
        source: const ToolSource(
          kind: ToolSourceKind.mcp,
          id: 'srv-1',
          originalName: 'create',
          definitionRevision: 'rev-1',
        ),
      );
      final runtime = McpRunRuntime(
        run: AgentRun(
          id: 'r1',
          conversationId: 'c1',
          inputMessageId: 'm1',
          configuration: RunConfiguration(
            connection: const RunConnection(
              profileId: 'p',
              protocol: 'openaiCompletions',
              baseUrl: 'https://example.test',
              requiresKey: false,
            ),
            modelSelection: const ModelSelection(profileId: 'p', modelId: 'm'),
            systemPrompt: '',
            toolSnapshots: [snap],
            mcpServers: [server],
          ),
          createdAt: DateTime(2026, 12, 18),
        ),
        repository: McpServerRepository(
          db,
          SecureKeyStorage(FakeSecureStorage()),
        ),
        assistants: AssistantRepository(db),
        connections: McpConnections(),
        initialEntries: [
          McpServerEntry(profile: server, tools: [snap]),
        ],
      );
      addTearDown(runtime.close);

      final callTool = McpCallTool(runtime);
      expect(
        callTool.validateArguments({
          'server': 'demo',
          'tool': 'create',
          'arguments': {'cursor': null, 'note': null},
        }),
        isNull,
      );

      final searchTool = ToolSearchTool(
        loadAuthorizedBuiltIns: () => const [],
        loadExposedBuiltInNames: () => const {},
        onActivateBuiltIns: (_) {},
        loadMcpRuntime: () => runtime,
        isMcpProxied: () => false,
      );
      expect(searchTool.name, ToolSearchTool.toolName);

      expect(
        ToolCallRecord.isIrreversibleExternalTool('shell', const {
          'command': 'ls',
        }, isRemoteSshWorkspace: true),
        isTrue,
      );
      expect(
        ToolCallRecord.isIrreversibleExternalTool('input_text', const {
          'text': 'hi',
        }),
        isTrue,
      );
    },
  );
}
