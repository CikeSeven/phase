import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/conversation_branch.dart';
import 'package:phase/data/models/conversation_mode.dart';
import 'package:phase/data/models/mcp_server_profile.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/permission_mode.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/reasoning_effort.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_discovery_strategy.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/models/tool_source.dart';
import 'package:phase/data/models/writing_block.dart';
import 'package:phase/data/repositories/agent_context_repository.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/mcp_server_repository.dart';
import 'package:phase/data/repositories/model_request_repository.dart';
import 'package:phase/data/repositories/queued_message_repository.dart';
import 'package:phase/data/repositories/writing_block_repository.dart';
import 'package:phase/features/chat/chat_message_queue.dart';
import 'package:phase/features/chat/chat_model_selection.dart';
import 'package:phase/features/chat/chat_operation.dart';
import 'package:phase/features/chat/chat_providers.dart';
import 'package:phase/features/chat/context/compaction_coordinator.dart';
import 'package:phase/features/chat/context/request_debug_snapshot.dart';
import 'package:phase/features/chat/streaming_tool_call.dart';
import 'package:phase/features/chat/turn_choreography.dart';
import 'package:phase/features/mcp/mcp_connections.dart';
import 'package:phase/features/mcp/mcp_proxy_tools.dart';
import 'package:phase/features/mcp/mcp_runtime.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/tools/tool_catalog_search.dart';
import 'package:phase/features/tools/tool_search_tool.dart';
import 'package:phase/features/writing_block/writing_block_session.dart';
import 'package:phase/providers/openai_completions/openai_completions_provider.dart';

import '../tools/tool_loop_harness.dart';

void main() {
  test('RequestRedactor 完整遮蔽纯文本工具回执中的 Authorization Bearer/Basic 凭据', () {
    final payload = RequestRedactor.redactPayload({
      'messages': [
        {
          'role': 'tool',
          'tool_call_id': 'c1',
          'content':
              'HTTP 200\n'
              'Authorization: Bearer opaque_mcp_bearer_token_987654321\n'
              'Proxy-Authorization: Basic dXNlcjpzdXBlcnNlY3JldA==\n'
              'X-Note: safe-value',
        },
      ],
    });
    final serialized = jsonEncode(payload);
    expect(serialized, isNot(contains('opaque_mcp_bearer_token_987654321')));
    expect(serialized, isNot(contains('dXNlcjpzdXBlcnNlY3JldA==')));
    expect(serialized, contains('safe-value'));
  });

  test('consumeAndPersistMessageTx 在 parentId 已有兄弟消息时分配新分支并写入血缘表', () async {
    final harness = await ToolLoopHarness.create();
    final conversations = await harness.conversations();
    final queueRepo = await harness.container.read(
      queuedMessageRepositoryProvider.future,
    );

    final conv = await conversations.createConversation(title: 'Steer 分叉');
    final u1 = ChatMessage(
      id: 'm-u1',
      conversationId: conv.id,
      role: ChatRole.user,
      parts: const [TextPart(text: '初始问题')],
      createdAt: DateTime(2026, 6, 1, 10, 0),
    );
    await conversations.appendMessage(u1);
    final a1 = ChatMessage(
      id: 'm-a1',
      conversationId: conv.id,
      parentId: u1.id,
      role: ChatRole.assistant,
      parts: const [TextPart(text: '旧回答')],
      createdAt: DateTime(2026, 6, 1, 10, 1),
    );
    await conversations.appendMessage(a1);

    // 模拟重生成将 currentMessageId 回退到已有子消息的 u1，再先消费一条 Steer
    await conversations.setCurrentMessage(conv.id, u1.id);
    final steer = QueuedChatMessage(
      id: 'q-steer-fork',
      conversationId: conv.id,
      branchId: kRootBranchId,
      text: '换个角度回答',
      kind: QueuedMessageKind.steering,
      createdAt: DateTime(2026, 6, 1, 10, 2),
    );
    await queueRepo.upsert(steer);
    final consumed = await queueRepo.consumeAndPersistMessageTx(
      queued: steer,
      parentId: u1.id,
      parts: const [TextPart(text: '换个角度回答')],
    );

    expect(consumed.inserted, isTrue);
    expect(consumed.message.branchId, isNot(kRootBranchId));
    final branches = await conversations.listBranches(conv.id);
    expect(
      branches.any(
        (b) =>
            b.id == consumed.message.branchId &&
            b.parentBranchId == kRootBranchId &&
            b.forkAfterMessageId == u1.id &&
            b.rootMessageId == steer.id,
      ),
      isTrue,
    );
  });

  test('TurnChoreography 对 tool_search 与 mcp_search 查阅行（含流式）统一脱敏 URL 凭据', () {
    const rawEndpoint =
        'https://bob:secretpass@mcp.internal.test/sse?api_key=k999#frag';
    final record = ToolCallRecord(
      id: 'tc-inspect-1',
      runId: 'run-1',
      assistantMessageId: 'a-1',
      toolName: 'tool_search',
      arguments: const {
        'query': 'lookup $rawEndpoint',
        'description': '检索 $rawEndpoint',
      },
      channel: ExecutionChannel.app,
      defaultPolicy: ToolPolicy.allow,
      status: ToolCallStatus.succeeded,
      createdAt: DateTime(2026, 6, 1),
    );
    final assistantMsg = ChatMessage(
      id: 'a-1',
      conversationId: 'c1',
      role: ChatRole.assistant,
      status: MessageStatus.streaming,
      parts: const [
        ToolCallPart(toolCallId: 'tc-inspect-1'),
        ToolCallPart(toolCallId: 'tc-stream-1'),
      ],
      createdAt: DateTime(2026, 6, 1),
    );

    final compiled = compileTurnChoreography(
      message: assistantMsg,
      isRunning: true,
      isError: false,
      showEndActions: false,
      records: {'tc-inspect-1': record},
      streamingCalls: {
        'tc-stream-1': StreamingToolCall(
          id: 'tc-stream-1',
          partId: 'part-stream-1',
          toolName: 'mcp_search',
          startedAt: DateTime(2026, 6, 1),
          target: rawEndpoint,
          description: '流式查询 $rawEndpoint',
        ),
      },
    );

    final allLabels = [
      for (final row in compiled.steps)
        if (row is ClusterChoreographyRow)
          for (final item in row.items) '${item.label} ${item.shortTarget}',
    ].join('\n');

    expect(allLabels, isNotEmpty);
    expect(allLabels, isNot(contains('secretpass')));
    expect(allLabels, isNot(contains('bob:')));
    expect(allLabels, isNot(contains('api_key=k999')));
    expect(allLabels, isNot(contains('#frag')));
    expect(allLabels, contains('https://mcp.internal.test/sse'));
  });

  test('WritingBlockSessionController 严格按 draftId 匹配润色回复，同名或无标题不串稿', () async {
    final harness = await ToolLoopHarness.create();
    final conversations = await harness.conversations();
    final writingRepo = await harness.container.read(
      writingBlockRepositoryProvider.future,
    );
    final conv = await conversations.createConversation(title: 'draftId 严格匹配');
    final a1 = ChatMessage(
      id: 'a1',
      conversationId: conv.id,
      role: ChatRole.assistant,
      parts: const [
        WritingBlockPart(
          draftId: 'draft-target',
          blockId: 'b1',
          title: '',
          content: '原草稿正文',
        ),
      ],
      createdAt: DateTime(2026, 6, 1),
    );
    await conversations.appendMessage(a1);
    await writingRepo.saveLocalDraft(
      conversationId: conv.id,
      branchId: kRootBranchId,
      messageId: a1.id,
      blockId: 'b1',
      draftId: 'draft-target',
      originalContent: '原草稿正文',
      localDraftText: '原草稿正文',
    );

    final snapshot = FrozenWritingDraftSnapshot.freeze(
      target: WritingBlockTargetRef(
        conversationId: conv.id,
        branchId: kRootBranchId,
        messageId: a1.id,
        blockId: 'b1',
        draftId: 'draft-target',
        title: '',
        selectedVersionId: 'v1',
      ),
      baseVersionId: 'v1',
      content: '原草稿正文',
    );

    final session = harness.container.read(
      writingBlockSessionControllerProvider.notifier,
    );
    // 不同 draftId 且同样无标题的无关草稿绝不能写入 draft-target
    await session.reconcileIncomingDraft(
      conversationId: conv.id,
      incomingPart: const WritingBlockPart(
        draftId: 'draft-unrelated',
        blockId: 'b2',
        title: '',
        content: '无关草稿内容',
      ),
      snapshotOverride: snapshot,
    );
    final afterMismatch = await writingRepo.getByBlock(
      conversationId: conv.id,
      branchId: kRootBranchId,
      messageId: a1.id,
      blockId: 'b1',
    );
    expect(afterMismatch!.versions, hasLength(1));

    // 匹配相同 draftId 才新增版本
    await session.reconcileIncomingDraft(
      conversationId: conv.id,
      incomingPart: const WritingBlockPart(
        draftId: 'draft-target',
        blockId: 'b3',
        title: '',
        content: '正确的润色新版',
      ),
      snapshotOverride: snapshot,
    );
    final afterMatch = await writingRepo.getByBlock(
      conversationId: conv.id,
      branchId: kRootBranchId,
      messageId: a1.id,
      blockId: 'b1',
    );
    expect(afterMatch!.versions, hasLength(2));
    expect(afterMatch.versions.last.content, '正确的润色新版');
  });

  test('ToolSearchTool 与 McpSearchTool 在 MCP 服务被禁用或解绑后实时剔除该服务工具', () async {
    final harness = await ToolLoopHarness.create();
    final mcpRepo = await harness.container.read(
      mcpServerRepositoryProvider.future,
    );
    final assistantRepo = await harness.container.read(
      assistantRepositoryProvider.future,
    );
    final assistant = await assistantRepo.ensureDefault();
    final now = DateTime(2026, 6, 1);

    final profile = McpServerProfile(
      id: 'srv-revoke',
      name: 'RevokableSrv',
      transport: McpTransport.streamableHttp,
      endpoint: 'https://mcp.example.test',
      definitionRevision: 'rev-1',
      enabled: true,
      createdAt: now,
      updatedAt: now,
    );
    await mcpRepo.save(profile);
    await assistantRepo.save(assistant.copyWith(mcpServerIds: {profile.id}));

    final entry = McpServerEntry(
      profile: profile,
      tools: [
        ToolSnapshot(
          name: mcpToolName(profile.id, 'secret_op'),
          description: '远端敏感查询',
          inputSchema: const {'type': 'object', 'properties': {}},
          source: ToolSource(
            kind: ToolSourceKind.mcp,
            id: profile.id,
            originalName: 'secret_op',
            definitionRevision: 'rev-1',
          ),
        ),
      ],
    );
    final runtime = McpRunRuntime(
      run: AgentRun(
        id: 'run-revoke',
        conversationId: 'conv-revoke',
        assistantId: assistant.id,
        inputMessageId: 'u1',
        createdAt: now,
        configuration: const RunConfiguration(
          connection: RunConnection(
            profileId: 'p1',
            protocol: 'openaiCompletions',
            baseUrl: 'https://api.example.com',
            requiresKey: false,
          ),
          modelSelection: ModelSelection(profileId: 'p1', modelId: 'm1'),
          systemPrompt: '',
        ),
      ),
      repository: mcpRepo,
      assistants: assistantRepo,
      connections: harness.container.read(mcpConnectionsProvider),
      initialEntries: [entry],
    );
    final toolSearch = ToolSearchTool(
      loadAuthorizedBuiltIns: () => const [],
      loadExposedBuiltInNames: () => const {},
      loadMcpRuntime: () => runtime,
      isMcpProxied: () => true,
    );
    final mcpSearch = McpSearchTool(runtime);
    final ctx = ToolContext(
      conversationId: 'conv-revoke',
      runId: 'run-revoke',
      toolCallId: 'tc-1',
      storage: _NoopStorage(),
      attachments: const [],
    );

    // 撤权前可见
    final before = jsonDecode(
      (await toolSearch.execute(
        {'query': 'secret_op'},
        ctx,
        RunCancellation(),
      )).content,
    ) as Map<String, dynamic>;
    expect(before['totalMatches'], 1);

    // 运行中解绑助手对该 MCP 服务的授权（未重载 runtime._entries）→ 实时不可发现
    await assistantRepo.save(assistant.copyWith(mcpServerIds: const {}));
    final afterUnbind = jsonDecode(
      (await toolSearch.execute(
        {'query': 'secret_op'},
        ctx,
        RunCancellation(),
      )).content,
    ) as Map<String, dynamic>;
    expect(afterUnbind['totalMatches'], 0);

    final afterUnbindMcp = jsonDecode(
      (await mcpSearch.execute(
        {'query': 'secret_op'},
        ctx,
        RunCancellation(),
      )).content,
    ) as Map<String, dynamic>;
    expect(afterUnbindMcp['totalMatches'], 0);
  });

  test(
    'ToolCatalogSearchEngine 限制超大首条摘要体积，并随 propertyPath 携带传递本地 \$defs 依赖',
    () {
      // 1. 首条摘要描述 + 大量参数名超过 80 KiB 回执预算时，自动收缩为有界摘要且保持翻页游标
      final hugeEntry = ToolCatalogEntry(
        sourceKind: 'mcp',
        sourceId: 'srv-1',
        sourceName: 'Srv',
        toolName: 'alpha_huge_summary',
        description: '超长说明_${'文' * 30000}',
        inputSchema: {
          'type': 'object',
          'properties': {
            for (var i = 0; i < 60; i++) 'param_$i': {'type': 'string'},
          },
        },
        definitionRevision: 'rev-1',
      );
      final secondEntry = ToolCatalogEntry(
        sourceKind: 'mcp',
        sourceId: 'srv-1',
        sourceName: 'Srv',
        toolName: 'beta_normal',
        description: '普通工具',
        inputSchema: const {'type': 'object', 'properties': {}},
        definitionRevision: 'rev-1',
      );

      final summaryRes = ToolCatalogSearchEngine.search(
        entries: [hugeEntry, secondEntry],
        includeSchema: false,
        wrapperOverheadBytes: 512,
      );
      expect(summaryRes.isError, isFalse);
      expect(summaryRes.items, isNotEmpty);
      expect(summaryRes.items.first['summaryBounded'], isTrue);
      expect(summaryRes.items.first['paramNamesTruncated'], isTrue);
      expect(
        utf8.encode(jsonEncode(summaryRes.items)).length,
        lessThan(ToolCatalogSearchEngine.maxResultPayloadBytes - 512),
      );

      // 2. propertyPath 展开含嵌套 $ref 的属性时，自动携带全部传递依赖的本地 $defs
      final refEntry = ToolCatalogEntry(
        sourceKind: 'mcp',
        sourceId: 'srv-1',
        sourceName: 'Srv',
        toolName: 'query_records',
        description: '复杂查询',
        inputSchema: const {
          'type': 'object',
          r'$defs': {
            'FilterGroup': {
              'type': 'object',
              'properties': {
                'logic': {
                  'type': 'string',
                  'enum': ['AND', 'OR'],
                },
                'rules': {
                  'type': 'array',
                  'items': {r'$ref': r'#/$defs/FilterRule'},
                },
              },
              'required': ['rules'],
            },
            'FilterRule': {
              'type': 'object',
              'properties': {
                'field': {'type': 'string'},
                'value': {'type': 'string'},
              },
            },
            'UnusedDef': {'type': 'string'},
          },
          'properties': {
            'filter': {r'$ref': r'#/$defs/FilterGroup'},
          },
          'required': ['filter'],
        },
        definitionRevision: 'rev-2',
      );

      final scopedRes = ToolCatalogSearchEngine.search(
        entries: [refEntry],
        exactTool: 'query_records',
        propertyPath: 'filter',
      );
      expect(scopedRes.isError, isFalse);
      final item = scopedRes.items.single;
      expect(item['schemaStatus'], 'scoped_property');
      final propSchema = item['propertySchema'] as Map<String, dynamic>;
      final defs = propSchema[r'$defs'] as Map<String, dynamic>;
      expect(defs.containsKey('FilterGroup'), isTrue);
      expect(defs.containsKey('FilterRule'), isTrue);
      expect(defs.containsKey('UnusedDef'), isFalse);
    },
  );

  test(
    'ChatRunFactory.create 冻结传入的 conversationMode，并在真实运行与预览中推导一致的 T2 场景晋升',
    () async {
      final harness = await ToolLoopHarness.create(
        toolDiscoveryStrategy: ToolDiscoveryStrategy.hybrid,
      );
      final conversations = await harness.conversations();
      final conv = await conversations.createConversation(
        title: '模式冻结与晋升',
        conversationMode: ConversationMode.chat,
      );
      final u1 = ChatMessage(
        id: 'u-mem',
        conversationId: conv.id,
        role: ChatRole.user,
        parts: const [TextPart(text: '帮我更新一下记忆里的写作偏好')],
        createdAt: DateTime(2026, 6, 1),
      );
      await conversations.appendMessage(u1);

      // 模拟用户已把 DB 中的模式切换为 agent，但本轮发送冻结的是 chat 模式
      await conversations.setConversationMode(conv.id, ConversationMode.agent);

      final factory = await harness.container.read(
        chatRunFactoryProvider.future,
      );
      final selection = ChatModelSelection(
        profile: harness.profile,
        model: 'model-a',
        effort: ReasoningEffort.off,
        supportsTools: true,
        supportsImages: false,
        supportsReasoning: false,
      );
      final op = ChatOperation();
      final prepared = await factory.create(
        conversationId: conv.id,
        inputMessageId: u1.id,
        selection: selection,
        assistant: null,
        mode: PermissionMode.basic,
        conversationMode: ConversationMode.chat,
        operation: op,
      );
      addTearDown(() => prepared.close(op));

      expect(
        prepared.run.configuration.conversationMode,
        ConversationMode.chat,
      );
      // 真实运行推导了 memoryManagementCue，在混合模式下直接晋升 update_memory / delete_memory 到暴露集合
      expect(
        prepared.run.configuration.exposedTools,
        containsAll(['update_memory', 'delete_memory']),
      );

      // 只读预览在同一会话上同样推导出相同的 T2 晋升结果
      final thread = (await conversations.getThread(conv.id))!;
      final preview = await factory.preview(
        thread: thread,
        selection: selection,
        assistant: null,
      );
      expect(
        preview.configuration.exposedTools,
        containsAll(['update_memory', 'delete_memory']),
      );
    },
  );

  test(
    'CompactionCoordinator 在只读预览 measureOnly 中同样执行纯内存确定性裁剪且不发起摘要请求',
    () async {
      final harness = await ToolLoopHarness.create();
      final conversations = await harness.conversations();
      final conv = await conversations.createConversation(title: '预览裁剪一致性');
      final summaries = await harness.container.read(
        agentContextRepositoryProvider.future,
      );
      final requests = await harness.container.read(
        modelRequestRepositoryProvider.future,
      );

      final coordinator = CompactionCoordinator(
        summaries: summaries,
        requests: requests,
      );
      final profile = ProviderProfile(
        id: 'p1',
        name: 'OpenAI',
        protocol: ApiProtocol.openaiCompletions,
        baseUrl: 'https://api.example.com/v1',
        createdAt: DateTime(2026, 6, 1),
      );
      // 构造一个包含大段旧文案块的历史窗口，在 9000 token 窗口（inputBudget≈3904）下触发纯内存裁剪
      final hugeDraft =
          '<phase-draft id="old" title="旧草稿">${'正' * 6000}</phase-draft>';
      final messages = [
        const ResolvedMessage(
          role: ChatRole.user,
          sourceMessageId: 'u1',
          parts: [ResolvedText('起草长文')],
        ),
        ResolvedMessage(
          role: ChatRole.assistant,
          sourceMessageId: 'a1',
          parts: [ResolvedText(hugeDraft)],
        ),
        const ResolvedMessage(
          role: ChatRole.user,
          sourceMessageId: 'u2',
          parts: [ResolvedText('再聊聊别的')],
        ),
        const ResolvedMessage(
          role: ChatRole.assistant,
          sourceMessageId: 'a2',
          parts: [ResolvedText('好的，请问需要什么帮助？')],
        ),
        const ResolvedMessage(
          role: ChatRole.user,
          sourceMessageId: 'u3',
          parts: [ResolvedText('继续')],
        ),
      ];

      final build = await coordinator.build(
        conversationId: conv.id,
        runId: null,
        branchHeadId: 'u3',
        profile: profile,
        provider: harness.provider,
        request: ChatRequest(
          modelId: 'gpt-4.1',
          messages: messages,
          systemPrompt: 'sys',
          tools: const [],
        ),
        cancellation: RunCancellation(),
        protectedIds: const {'u3'},
        canReadHistory: false,
        contextWindow: 9000,
        measureOnly: true,
      );

      expect(harness.provider.requests, isEmpty);
      expect(await requests.list(conv.id), isEmpty);
      // 预览请求已经过确定性裁剪，旧文案块已被折叠而非原样保留 6000 字
      final assistantPartText =
          (build.messages[1].parts.single as ResolvedText).text;
      expect(assistantPartText, contains('"trimmed":true'));
    },
  );

  test(
    'OpenAiCompletionsProvider 跨新建实例复用 stream_options.include_usage 降级缓存',
    () async {
      OpenAiCompletionsProvider.clearStreamIncludeUsageCache();
      addTearDown(OpenAiCompletionsProvider.clearStreamIncludeUsageCache);

      final profile = ProviderProfile(
        id: 'p-compat-cache',
        name: 'CompatEndpoint',
        protocol: ApiProtocol.openaiCompletions,
        baseUrl: 'https://compat.example.test/v1',
        createdAt: DateTime(2026, 6, 1),
      );
      final capturedBodies = <Map<String, dynamic>>[];

      Dio buildFakeDio() {
        final dio = Dio(BaseOptions(baseUrl: profile.baseUrl));
        dio.httpClientAdapter = _CompatRejectAdapter(capturedBodies);
        return dio;
      }

      final req = ChatRequest(
        modelId: 'legacy-model',
        systemPrompt: 'sys',
        messages: const [
          ResolvedMessage(role: ChatRole.user, parts: [ResolvedText('hi')]),
        ],
        tools: const [],
      );

      // 第 1 个实例（子轮 1）：首次带 stream_options 被拒后降级成功（发 2 次 HTTP）
      final p1 = OpenAiCompletionsProvider(
        profile: profile,
        apiKey: 'k',
        dio: buildFakeDio(),
      );
      await p1.streamChat(req).toList();
      p1.close();
      expect(capturedBodies, hasLength(2));
      expect(capturedBodies[0].containsKey('stream_options'), isTrue);
      expect(capturedBodies[1].containsKey('stream_options'), isFalse);

      // 第 2 个全新实例（子轮 2）：直接跳过 stream_options，零额外 400 失败（仅发 1 次 HTTP）
      final p2 = OpenAiCompletionsProvider(
        profile: profile,
        apiKey: 'k',
        dio: buildFakeDio(),
      );
      await p2.streamChat(req).toList();
      p2.close();
      expect(capturedBodies, hasLength(3));
      expect(capturedBodies[2].containsKey('stream_options'), isFalse);
    },
  );

  test('enqueueMessage 在确认入队返回前已提交 SQLite 持久化', () async {
    final harness = await ToolLoopHarness.create();
    final conversations = await harness.conversations();
    final queueRepo = await harness.container.read(
      queuedMessageRepositoryProvider.future,
    );
    final conv = await conversations.createConversation(title: '持久化确认入队');

    // 先开启一个正在流式占用的请求，避免入队后立刻出队消费
    harness.provider.turns.add(textTurn('first'));
    final item = await harness.controller().enqueueMessage(
      conversationId: conv.id,
      text: '必须已落盘的排队消息',
    );
    expect(item, isNotNull);

    // 紧接 enqueueMessage 返回即可在 SQLite 查到（或已被原子消费落盘，不会丢失）
    final persisted = await queueRepo.loadAllForRestartRecovery();
    final thread = await conversations.getThread(conv.id);
    final inQueue =
        persisted[conv.id]?.queuedMessages.any((e) => e.id == item!.id) ??
        false;
    final inMessages = thread?.messages.any((m) => m.id == item!.id) ?? false;
    expect(inQueue || inMessages, isTrue);
  });
}

class _CompatRejectAdapter implements HttpClientAdapter {
  _CompatRejectAdapter(this.capturedBodies);

  final List<Map<String, dynamic>> capturedBodies;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final body = Map<String, dynamic>.from(options.data as Map);
    capturedBodies.add(body);
    if (body.containsKey('stream_options')) {
      return ResponseBody.fromString(
        jsonEncode({
          'error': {
            'message': 'Unknown parameter: stream_options.include_usage',
          },
        }),
        400,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    }
    const sse =
        'data: {"id":"1","choices":[{"delta":{"content":"ok"},"finish_reason":"stop"}]}\n\n'
        'data: [DONE]\n\n';
    return ResponseBody.fromString(
      sse,
      200,
      headers: {
        Headers.contentTypeHeader: ['text/event-stream'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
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
