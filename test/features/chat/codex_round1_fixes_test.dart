import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value, Variable;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/error/failure.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/context_policy.dart';
import 'package:phase/data/models/mcp_server_profile.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/model_catalog.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/models/tool_source.dart';
import 'package:phase/data/models/writing_block.dart';
import 'package:phase/data/repositories/agent_context_repository.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/mcp_server_repository.dart';
import 'package:phase/data/repositories/model_request_repository.dart';
import 'package:phase/data/repositories/queued_message_repository.dart';
import 'package:phase/features/chat/chat_message_queue.dart';
import 'package:phase/features/chat/context/compaction_coordinator.dart';
import 'package:phase/features/chat/context/context_budget_governance.dart';
import 'package:phase/features/chat/context/context_builder.dart';
import 'package:phase/features/chat/context/request_debug_store.dart';
import 'package:phase/features/mcp/mcp_connections.dart';
import 'package:phase/features/mcp/mcp_proxy_tools.dart';
import 'package:phase/features/mcp/mcp_runtime.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/tools/tool_mcp_proxy_panel.dart';
import 'package:phase/features/tools/tool_search_tool.dart';
import 'package:phase/features/writing_block/writing_block_session.dart';
import 'package:phase/providers/ai_provider.dart';
import 'package:phase/providers/request_dispatch_observer.dart';

import '../tools/tool_loop_harness.dart';

void main() {
  test('RequestRedactor 与 RequestDebugStore 按实际凭据头名与密文脱敏，且后台暂停采集', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final store = container.read(requestDebugStoreProvider.notifier);
    store.setBodyCaptureEnabled(true);

    final event = DispatchedRequestEvent(
      protocol: ApiProtocol.openaiCompletions,
      uri: Uri.parse('https://gw.example.com/v1/chat?custom=my-secret-val-999'),
      headers: const {
        'Content-Type': 'application/json',
        'X-Custom-Tenant-Auth': 'plain-value-without-token-keyword',
        'X-Echo-Header': 'prefix my-secret-val-999 suffix',
      },
      payload: const {
        'model': 'm1',
        'messages': [
          {'role': 'user', 'content': 'echo my-secret-val-999'},
        ],
      },
      dispatchedAt: DateTime(2026, 12, 18, 12),
    );
    const breakdown = ContextTokenBreakdown(
      behaviorPromptTokens: 10,
      historyAndSummaryTokens: 20,
      outputAndReasoningReserveTokens: 100,
    );

    store.recordDispatched(
      requestId: 'req-1',
      conversationId: 'c1',
      modelId: 'm1',
      isTemporarySession: false,
      event: event,
      breakdown: breakdown,
      secretHeaderNames: const {'X-Custom-Tenant-Auth'},
      extraSecrets: const ['my-secret-val-999'],
    );

    final payload1 = container
        .read(requestDebugStoreProvider)
        .payloadsFor('c1')
        .where((p) => p.requestId == 'req-1')
        .firstOrNull;
    expect(payload1, isNotNull);
    expect(payload1!.redactedHeaders['X-Custom-Tenant-Auth'], '[REDACTED]');
    expect(
      payload1.redactedHeaders['X-Echo-Header'],
      'prefix [REDACTED] suffix',
    );
    expect(payload1.uri, isNot(contains('my-secret-val-999')));
    expect(
      jsonEncode(payload1.redactedPayload),
      isNot(contains('my-secret-val-999')),
    );

    // 应用切至后台：立即清零缓存，且后台继续发包不重新写入内存正文缓存
    store.onAppLifecycleChanged(AppLifecycleState.paused);
    expect(
      container.read(requestDebugStoreProvider).payloadsFor('c1'),
      isEmpty,
    );

    store.recordDispatched(
      requestId: 'req-2',
      conversationId: 'c1',
      modelId: 'm1',
      isTemporarySession: false,
      event: event,
      breakdown: breakdown,
      secretHeaderNames: const {'X-Custom-Tenant-Auth'},
      extraSecrets: const ['my-secret-val-999'],
    );
    expect(
      container.read(requestDebugStoreProvider).payloadsFor('c1'),
      isEmpty,
    );

    // 回到前台后恢复按开关采集
    store.onAppLifecycleChanged(AppLifecycleState.resumed);
    store.recordDispatched(
      requestId: 'req-3',
      conversationId: 'c1',
      modelId: 'm1',
      isTemporarySession: false,
      event: event,
      breakdown: breakdown,
      secretHeaderNames: const {'X-Custom-Tenant-Auth'},
      extraSecrets: const ['my-secret-val-999'],
    );
    expect(
      container
          .read(requestDebugStoreProvider)
          .payloadsFor('c1')
          .any((p) => p.requestId == 'req-3'),
      isTrue,
    );
  });

  test(
    'QueuedMessageRepository.consumeAndPersistMessageTx 同步写入 FTS 且拦截跨分支投递',
    () async {
      final tempDir = Directory.systemTemp.createTempSync('phase_q_fts');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final db = openAppDatabase(
        path: p.join(tempDir.path, 'phase.sqlite'),
        hexKey:
            'a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f90',
        background: false,
      );
      addTearDown(db.close);

      final now = DateTime(2026, 12, 18, 12);
      await db
          .into(db.conversations)
          .insert(
            ConversationsCompanion.insert(
              id: 'conv-1',
              title: '测试会话',
              currentMessageId: const Value('msg-parent'),
              createdAt: now,
              updatedAt: now,
            ),
          );
      await db
          .into(db.messages)
          .insert(
            MessagesCompanion.insert(
              id: 'msg-parent',
              conversationId: 'conv-1',
              role: ChatRole.assistant,
              status: MessageStatus.completed,
              partsJson: Value(
                jsonEncode([const TextPart(text: '初始回答').toJson()]),
              ),
              createdAt: now,
            ),
          );

      final repo = QueuedMessageRepository(db);
      final goodItem = QueuedChatMessage(
        id: 'q-good',
        conversationId: 'conv-1',
        branchId: '',
        text: '独特检索关键词QuantumPhase',
        createdAt: now,
      );
      await repo.upsert(goodItem);

      final consumed = await repo.consumeAndPersistMessageTx(
        queued: goodItem,
        parentId: 'msg-parent',
        parts: const [TextPart(text: '独特检索关键词QuantumPhase')],
      );
      expect(consumed.inserted, isTrue);

      final ftsRows = await db
          .customSelect(
            "SELECT message_id FROM message_search_fts WHERE message_search_fts MATCH 'QuantumPhase'",
            variables: const <Variable>[],
          )
          .get();
      expect(ftsRows.map((r) => r.read<String>('message_id')), ['q-good']);

      // 分支不匹配时在事务边界显式拦截，不落库也不删除待发队列条目
      final wrongBranchItem = QueuedChatMessage(
        id: 'q-wrong',
        conversationId: 'conv-1',
        branchId: 'branch-other',
        text: '不该跨分支发出',
        createdAt: now,
      );
      await repo.upsert(wrongBranchItem);
      await expectLater(
        repo.consumeAndPersistMessageTx(
          queued: wrongBranchItem,
          parentId: 'msg-parent',
          parts: const [TextPart(text: '不该跨分支发出')],
        ),
        throwsA(isA<OperationFailure>()),
      );
      final stillQueued = await repo.loadAllForRestartRecovery();
      expect(
        stillQueued['conv-1']?.queuedMessages.any((e) => e.id == 'q-wrong'),
        isTrue,
      );
    },
  );

  test('WritingBlock 持久化快照 meta 往返保留完整目标，供独立按轮对账', () {
    final snapshot = FrozenWritingDraftSnapshot.freeze(
      target: const WritingBlockTargetRef(
        conversationId: 'conv-1',
        branchId: 'branch-a',
        messageId: 'msg-draft-1',
        blockId: 'wb-1',
        draftId: 'release-notes',
        title: '发布说明',
        selectedVersionId: 'v2',
      ),
      baseVersionId: 'v2',
      content: '正文内容 v2',
    );
    final part = WritingBlockSessionController.buildSnapshotEventPart(snapshot);
    final roundTripped = UiEventPart.fromJson(part.toJson());
    final userMsg = ChatMessage(
      id: 'user-polish-1',
      conversationId: 'conv-1',
      role: ChatRole.user,
      status: MessageStatus.completed,
      parts: [
        const TextPart(text: '润色一下'),
        roundTripped,
      ],
      createdAt: DateTime(2026, 12, 18),
    );
    final extracted = WritingBlockSessionController.extractSnapshotFromMessage(
      userMsg,
    );
    expect(extracted, isNotNull);
    expect(extracted!.target.messageId, 'msg-draft-1');
    expect(extracted.target.branchId, 'branch-a');
    expect(extracted.target.blockId, 'wb-1');
    expect(extracted.baseVersionId, 'v2');
    expect(extracted.frozenContent, '正文内容 v2');
  });

  test('McpCallTool 遇到非字符串 server/tool 入参安全校验，不抛 TypeError', () async {
    final h = await ToolLoopHarness.create();
    final run = await _seedRun(h);
    final entry = _sampleMcpEntry();
    final runtime = McpRunRuntime(
      run: run,
      repository: await h.container.read(mcpServerRepositoryProvider.future),
      assistants: await h.container.read(assistantRepositoryProvider.future),
      connections: h.container.read(mcpConnectionsProvider),
      initialEntries: [entry],
    );
    final callTool = McpCallTool(runtime);
    expect(
      callTool.resolveTarget({
        'server': 123,
        'tool': {'x': 1},
      }),
      isNull,
    );
    expect(
      callTool.validateArguments({
        'server': 123,
        'tool': {'x': 1},
      }),
      contains('字符串'),
    );
    expect(
      callTool.effectiveSourceFor({
        'server': 123,
        'tool': ['bad'],
      }).originalName,
      callTool.source.originalName,
    );
  });

  test(
    'ContextBuilder.fingerprint 保持既有 v2 工具回执指纹稳定（不含衍生 terminalCategory）',
    () {
      const builder = ContextBuilder();
      const msg = ResolvedMessage(
        sourceMessageId: 'tool-1',
        role: ChatRole.tool,
        parts: [
          ResolvedToolResult(
            callId: 'c1',
            recordId: 'r1',
            status: 'succeeded',
            closed: true,
            content: 'ok',
            isError: false,
          ),
        ],
      );
      final evidence = messageEvidence(msg);
      final part = (evidence['parts'] as List).single as Map<String, dynamic>;
      expect(part.containsKey('terminalCategory'), isFalse);
      expect(builder.fingerprint([msg]), isNotEmpty);
    },
  );

  test('CompactionCoordinator.build 在摘要前应用阶梯裁剪，动态记忆收缩后可免调摘要模型', () async {
    final tempDir = Directory.systemTemp.createTempSync('phase_trim_wire');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final db = openAppDatabase(
      path: p.join(tempDir.path, 'phase.sqlite'),
      hexKey:
          'a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f90',
      background: false,
    );
    addTearDown(db.close);

    final coordinator = CompactionCoordinator(
      summaries: AgentContextRepository(db),
      requests: ModelRequestRepository(db),
    );
    var summaryModelCalls = 0;
    final provider = _CountingProvider(() => summaryModelCalls++);
    final profile = ProviderProfile(
      id: 'p1',
      name: '测试',
      presetId: 'custom',
      baseUrl: 'https://example.com/v1',
      protocol: ApiProtocol.openaiCompletions,
      models: const [ProfileModel(id: 'm1', contextWindow: 8000)],
      defaultModel: 'm1',
      createdAt: DateTime(2026),
    );
    final bulkyDynamic = ResolvedMessage(
      role: ChatRole.system,
      isDynamicContext: true,
      parts: [
        ResolvedText(
          '<dynamic_context>\n${'memory fact line ' * 1200}\n</dynamic_context>',
        ),
      ],
    );
    final request = ChatRequest(
      modelId: 'm1',
      systemPrompt: '基础提示',
      messages: [
        bulkyDynamic,
        const ResolvedMessage(
          sourceMessageId: 'u1',
          role: ChatRole.user,
          parts: [ResolvedText('今天天气怎么样')],
        ),
      ],
    );
    final result = await coordinator.build(
      conversationId: 'c1',
      runId: 'r1',
      branchHeadId: 'u1',
      profile: profile,
      provider: provider,
      request: request,
      protectedIds: const {'u1'},
      canReadHistory: true,
      contextWindow: 6000,
      windowSource: ContextWindowSource.user,
      policy: const ContextPolicy(trigger: 0.7, target: 0.5, margin: 500),
      cancellation: RunCancellation(),
    );
    expect(summaryModelCalls, 0);
    expect(result.measurement!.estimatedInputTokens, lessThan(4000));
  });

  test('ToolSearchTool 在 MCP 非代理（直连）模式下返回真实直连工具名与 already_active', () async {
    final h = await ToolLoopHarness.create();
    final run = await _seedRun(h);
    final entry = _sampleMcpEntry();
    final mcpRepo = await h.container.read(mcpServerRepositoryProvider.future);
    await mcpRepo.save(entry.profile);
    final assistantRepo = await h.container.read(
      assistantRepositoryProvider.future,
    );
    if (run.assistantId != null) {
      final assistant = await assistantRepo.getById(run.assistantId!);
      if (assistant != null) {
        await assistantRepo.save(
          assistant.copyWith(mcpServerIds: {entry.profile.id}),
        );
      }
    }
    final runtime = McpRunRuntime(
      run: run,
      repository: mcpRepo,
      assistants: assistantRepo,
      connections: h.container.read(mcpConnectionsProvider),
      initialEntries: [entry],
    );

    final searchTool = ToolSearchTool(
      loadAuthorizedBuiltIns: () => const [],
      loadExposedBuiltInNames: () => const {},
      loadMcpRuntime: () => runtime,
      isMcpProxied: () => false,
    );
    final outcome = await searchTool.execute(
      {'query': 'search_docs'},
      ToolContext(
        conversationId: 'c1',
        runId: 'r1',
        toolCallId: 'tc1',
        storage: _NoopStorage(),
        attachments: const [],
      ),
      RunCancellation(),
    );
    expect(outcome.ok, isTrue);
    final decoded = jsonDecode(outcome.content) as Map<String, dynamic>;
    final item = (decoded['tools'] as List).single as Map<String, dynamic>;
    expect(item['activationMode'], 'already_active');
    expect(item['toolName'], runtime.tools().single.name);
  });

  test(
    'ChatController.regenerate(targetMessageId) 从指定历史消息的原用户输入重新生成',
    () async {
      final h = await ToolLoopHarness.create();
      h.provider.turns.addAll([
        textTurn('第一轮回答'),
        textTurn('第二轮无关话题回答'),
        textTurn('第一轮重新生成的新回答'),
      ]);
      await h.controller().send('第一轮问题');
      final firstAnswerId = (await h.branch()).last.id;
      await h.controller().send('第二轮无关话题');

      await h.controller().regenerate(targetMessageId: firstAnswerId);
      final branch = await h.branch();
      expect(branch.where((m) => m.role == ChatRole.user).map((m) => m.text), [
        '第一轮问题',
      ]);
      expect(branch.last.text, '第一轮重新生成的新回答');
    },
  );

  testWidgets('工具发现结果行在 320dp 窄屏与 2x 字号下长服务名+状态胶囊无溢出', (tester) async {
    final resultJson = jsonEncode({
      'category': 'all',
      'totalMatches': 1,
      'offset': 0,
      'hasMore': false,
      'tools': [
        {
          'sourceKind': 'mcp',
          'sourceId': 'srv-1',
          'sourceName': 'super-long-enterprise-mcp-gateway-server-name',
          'toolName': 'fetch_remote_resource_metadata',
          'activationMode': 'mcp_proxy',
          'description': '获取远端资源元数据',
          'paramNames': <String>[],
          'requiredParams': <String>[],
        },
      ],
    });
    final record = ToolCallRecord(
      id: 'tc-narrow',
      runId: 'run-1',
      assistantMessageId: 'msg-1',
      toolName: ToolSearchTool.toolName,
      arguments: const {'query': 'fetch'},
      channel: ExecutionChannel.app,
      defaultPolicy: ToolPolicy.allow,
      status: ToolCallStatus.succeeded,
      result: resultJson,
      createdAt: DateTime(2026, 12, 18),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 640),
            textScaler: TextScaler.linear(2.0),
          ),
          child: Scaffold(
            body: SizedBox(
              width: 300,
              child: ToolMcpSearchPanel(record: record, output: resultJson),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}

Future<AgentRun> _seedRun(ToolLoopHarness h) async {
  h.provider.turns.add(textTurn('ok'));
  await h.controller().send('init');
  return h.latestRun();
}

McpServerEntry _sampleMcpEntry() {
  final now = DateTime(2026, 12, 18);
  final profile = McpServerProfile(
    id: 'srv-docs',
    name: 'Docs',
    transport: McpTransport.streamableHttp,
    endpoint: 'https://mcp.example.test',
    definitionRevision: 'rev-srv-1',
    createdAt: now,
    updatedAt: now,
  );
  const source = ToolSource(
    kind: ToolSourceKind.mcp,
    id: 'srv-docs',
    originalName: 'search_docs',
    definitionRevision: 'rev-1',
  );
  return McpServerEntry(
    profile: profile,
    tools: [
      ToolSnapshot(
        name: mcpToolName('srv-docs', 'search_docs'),
        description: '搜索文档',
        inputSchema: const {
          'type': 'object',
          'properties': <String, dynamic>{},
        },
        source: source,
      ),
    ],
  );
}

class _CountingProvider implements AiProvider {
  _CountingProvider(this.onCall);
  final VoidCallback onCall;

  @override
  ApiProtocol get protocol => ApiProtocol.openaiCompletions;

  @override
  Future<List<ProfileModel>> listModels() async => const [];

  @override
  Stream<ChatChunk> streamChat(ChatRequest request) {
    onCall();
    return textTurn('摘要');
  }
}

class _NoopStorage implements ToolStorage {
  @override
  Future<List<Attachment>> attachments(String conversationId) async => const [];

  @override
  String artifactsDirectory(String conversationId) => '';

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
