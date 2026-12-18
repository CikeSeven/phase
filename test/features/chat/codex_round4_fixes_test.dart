import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/conversation_branch.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/permission_mode.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/models/tool_source.dart';
import 'package:phase/data/repositories/agent_context_repository.dart';
import 'package:phase/data/repositories/model_request_repository.dart';
import 'package:phase/data/repositories/queued_message_repository.dart';
import 'package:phase/data/repositories/writing_block_repository.dart';
import 'package:phase/features/chat/active_conversation.dart';
import 'package:phase/features/chat/chat_message_queue.dart';
import 'package:phase/features/chat/context/compaction_coordinator.dart';
import 'package:phase/features/chat/context/context_budget_governance.dart';
import 'package:phase/features/chat/context/request_debug_snapshot.dart';
import 'package:phase/features/mcp/mcp_tool.dart';
import 'package:phase/features/tools/http_tool.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/tools/tool_executor.dart';
import 'package:phase/features/tools/tool_search_tool.dart';
import 'package:phase/features/writing_block/writing_block_parser.dart';

import '../tools/tool_loop_harness.dart';

void main() {
  test('send 在异步初始化期间切换会话时拒绝将草稿写入新会话', () async {
    final harness = await ToolLoopHarness.create();
    final conversations = await harness.conversations();
    final convA = await conversations.createConversation(title: '会话A');
    final convB = await conversations.createConversation(title: '会话B');

    // 先选中会话 A，发起带预期会话 ID 的发送，同时在事件循环切到同为根分支的会话 B
    await harness.controller().openConversation(convA.id);
    harness.provider.turns.add(textTurn('不应到达会话B'));

    final sendFuture = harness.controller().send(
      '带冻结草稿的润色消息',
      expectedConversationId: convA.id,
      expectedBranchId: kRootBranchId,
    );
    // 在 send() 等待异步初始化时立即切换当前会话到 convB
    harness.container.read(activeConversationProvider.notifier).open(convB.id);

    await expectLater(sendFuture, throwsA(isA<OperationFailure>()));

    final threadB = await conversations.getThread(convB.id);
    expect(threadB?.messages, isEmpty);
  });

  test('RequestRedactor 对四协议序列化工具结果中的 JSON 凭据与截断文本执行脱敏', () {
    final payload = RequestRedactor.redactPayload({
      'messages': [
        {
          'role': 'tool',
          'tool_call_id': 'c1',
          'content': jsonEncode({
            'user': 'alice',
            'access_token': 'opaque-mcp-token-value-999',
            'nested': {'refresh_token': 'opaque-refresh-888', 'ok': true},
          }),
        },
        {
          'role': 'tool',
          'tool_call_id': 'c2',
          'content': '{"access_token":"truncated-opaque-secret',
        },
        {
          'role': 'user',
          'content': [
            {
              'type': 'tool_result',
              'tool_use_id': 'c3',
              'content': 'ok=true\nclient_secret=plain-secret-777\nname=demo',
            },
          ],
        },
      ],
      'input': [
        {
          'type': 'function_call_output',
          'call_id': 'c4',
          'output': jsonEncode({'api_key': 'raw-key-666', 'status': 'ok'}),
        },
      ],
      'contents': [
        {
          'role': 'user',
          'parts': [
            {
              'functionResponse': {
                'name': 'mcp_call',
                'response': {
                  'result': jsonEncode({
                    'cookie': 'session=super-secret-cookie',
                    'count': 3,
                  }),
                },
              },
            },
          ],
        },
      ],
    });

    final text = jsonEncode(payload);
    expect(text, isNot(contains('opaque-mcp-token-value-999')));
    expect(text, isNot(contains('opaque-refresh-888')));
    expect(text, isNot(contains('truncated-opaque-secret')));
    expect(text, isNot(contains('plain-secret-777')));
    expect(text, isNot(contains('raw-key-666')));
    expect(text, isNot(contains('super-secret-cookie')));
    expect(text, contains('alice'));
    expect(text, contains('demo'));
    expect(text, contains('[REDACTED_TOOL_OUTPUT]'));
  });

  test('临时会话执行上下文压缩摘要时不将 contextSnapshot 落盘到 model_requests', () async {
    final harness = await ToolLoopHarness.create();
    final conversations = await harness.conversations();
    final tempConv = await conversations.createConversation(
      title: '临时隐私会话',
      isTemporary: true,
    );
    final summaries = await harness.container.read(
      agentContextRepositoryProvider.future,
    );
    final requests = await harness.container.read(
      modelRequestRepositoryProvider.future,
    );
    harness.provider.turns.add(textTurn('压缩后的简短摘要'));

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
    final messages = [
      const ResolvedMessage(
        role: ChatRole.user,
        sourceMessageId: 'u1',
        parts: [ResolvedText('旧问题一：请分析这段代码')],
      ),
      const ResolvedMessage(
        role: ChatRole.assistant,
        sourceMessageId: 'a1',
        parts: [ResolvedText('旧回答一：已完成第一轮代码结构与依赖分析')],
      ),
      const ResolvedMessage(
        role: ChatRole.user,
        sourceMessageId: 'u2',
        parts: [ResolvedText('旧问题二：继续看下性能瓶颈')],
      ),
      const ResolvedMessage(
        role: ChatRole.assistant,
        sourceMessageId: 'a2',
        parts: [ResolvedText('旧回答二：已经定位到两个热点函数')],
      ),
      const ResolvedMessage(
        role: ChatRole.user,
        sourceMessageId: 'u3',
        parts: [ResolvedText('当前最新问题')],
      ),
    ];

    await coordinator.build(
      conversationId: tempConv.id,
      runId: null,
      branchHeadId: 'u3',
      profile: profile,
      provider: harness.provider,
      request: ChatRequest(
        modelId: 'gpt-4.1',
        messages: messages,
        systemPrompt: 'system',
        tools: const [],
      ),
      cancellation: RunCancellation(),
      protectedIds: const {'u3'},
      canReadHistory: true,
      contextWindow: 128000,
      force: true,
      isTemporarySession: true,
    );

    final recorded = await requests.list(tempConv.id);
    expect(recorded, isNotEmpty);
    expect(recorded.single.contextSnapshot, isEmpty);
  });

  test('从子分支上的共享祖先消息分叉新会话时保留当前活跃子分支的文案块手改稿', () async {
    final harness = await ToolLoopHarness.create();
    final conversations = await harness.conversations();
    final writingRepo = await harness.container.read(
      writingBlockRepositoryProvider.future,
    );

    final conv = await conversations.createConversation(title: '分叉保留草稿');
    final u1 = ChatMessage(
      id: 'u1',
      conversationId: conv.id,
      role: ChatRole.user,
      parts: const [TextPart(text: '起草公告')],
      createdAt: DateTime(2026, 6, 1, 10, 0),
    );
    await conversations.appendMessage(u1);
    final a1 = ChatMessage(
      id: 'a1',
      conversationId: conv.id,
      parentId: u1.id,
      role: ChatRole.assistant,
      parts: const [
        WritingBlockPart(
          draftId: 'ann',
          blockId: 'b1',
          title: '版本公告',
          content: '祖先初稿',
        ),
      ],
      createdAt: DateTime(2026, 6, 1, 10, 1),
    );
    await conversations.appendMessage(a1);

    // 创建两条兄弟消息产生子分支 branchB，并在子分支上修改共享祖先消息 a1 中的文案块
    await conversations.appendMessage(
      ChatMessage(
        id: 'u2-root',
        conversationId: conv.id,
        parentId: a1.id,
        role: ChatRole.user,
        parts: const [TextPart(text: '分支1追问')],
        createdAt: DateTime(2026, 6, 1, 10, 2),
      ),
    );
    await conversations.appendMessage(
      ChatMessage(
        id: 'u2-branch-b',
        conversationId: conv.id,
        parentId: a1.id,
        role: ChatRole.user,
        parts: const [TextPart(text: '分支2追问')],
        createdAt: DateTime(2026, 6, 1, 10, 3),
      ),
    );
    final threadOnB = (await conversations.getThread(conv.id))!;
    final branchBId = threadOnB.activeBranchId;
    expect(branchBId, isNot(kRootBranchId));

    await writingRepo.saveLocalDraft(
      conversationId: conv.id,
      branchId: branchBId,
      messageId: a1.id,
      blockId: 'b1',
      draftId: 'ann',
      originalContent: '祖先初稿',
      localDraftText: '子分支B独有的手改稿',
    );

    // 在活跃子分支 B 上从共享祖先消息 a1 分叉出新会话
    final forked = await conversations.forkConversation(
      conv.id,
      untilMessageId: a1.id,
    );
    final forkedThread = (await conversations.getThread(forked.id))!;
    final forkedAssistant = forkedThread.messages.last;
    final forkedRecord = await writingRepo.getByBlock(
      conversationId: forked.id,
      branchId: kRootBranchId,
      messageId: forkedAssistant.id,
      blockId: 'b1',
    );
    expect(forkedRecord, isNotNull);
    expect(forkedRecord!.localDraftText, '子分支B独有的手改稿');
  });

  test(
    'consumeAndPersistMessageTx 在并发切换分支导致 currentMessageId 变化时拒绝落库并保留队列项',
    () async {
      final harness = await ToolLoopHarness.create();
      final conversations = await harness.conversations();
      final queueRepo = await harness.container.read(
        queuedMessageRepositoryProvider.future,
      );

      final conv = await conversations.createConversation(title: '事务分支校验');
      final u1 = ChatMessage(
        id: 'm-u1',
        conversationId: conv.id,
        role: ChatRole.user,
        parts: const [TextPart(text: '问题')],
        createdAt: DateTime(2026, 6, 1, 10, 0),
      );
      await conversations.appendMessage(u1);
      final a1 = ChatMessage(
        id: 'm-a1',
        conversationId: conv.id,
        parentId: u1.id,
        role: ChatRole.assistant,
        parts: const [TextPart(text: '分支1回答')],
        createdAt: DateTime(2026, 6, 1, 10, 1),
      );
      await conversations.appendMessage(a1);
      // 生成兄弟分支（会话 currentMessageId 自动移至 m-a2）
      final a2 = ChatMessage(
        id: 'm-a2',
        conversationId: conv.id,
        parentId: u1.id,
        role: ChatRole.assistant,
        parts: const [TextPart(text: '分支2回答')],
        createdAt: DateTime(2026, 6, 1, 10, 2),
      );
      await conversations.appendMessage(a2);

      final queuedOnRoot = QueuedChatMessage(
        id: 'q-stale-parent',
        conversationId: conv.id,
        branchId: kRootBranchId,
        text: '属于旧分支的排队消息',
        createdAt: DateTime(2026, 6, 1, 10, 3),
      );
      await queueRepo.upsert(queuedOnRoot);

      // 传入旧分支末尾 m-a1（其自身 branchId 仍是 root），但会话 currentMessageId 已切到 m-a2
      await expectLater(
        queueRepo.consumeAndPersistMessageTx(
          queued: queuedOnRoot,
          parentId: a1.id,
          parts: const [TextPart(text: '属于旧分支的排队消息')],
        ),
        throwsA(isA<OperationFailure>()),
      );

      final thread = (await conversations.getThread(conv.id))!;
      expect(thread.currentMessageId, a2.id);
      final remaining = await queueRepo.loadAllForRestartRecovery();
      expect(
        remaining[conv.id]?.queuedMessages.any((e) => e.id == queuedOnRoot.id),
        isTrue,
      );
    },
  );

  test('已消费的重复队列条目在恢复出队时直接跳过且不重新放回队首或卡死后续队列', () async {
    final harness = await ToolLoopHarness.create();
    final conversations = await harness.conversations();
    final queueRepo = await harness.container.read(
      queuedMessageRepositoryProvider.future,
    );

    final conv = await conversations.createConversation(title: '防重出队');
    await harness.controller().openConversation(conv.id);
    final existing = ChatMessage(
      id: 'q-already-sent',
      conversationId: conv.id,
      role: ChatRole.user,
      parts: const [TextPart(text: '已发送过的消息')],
      createdAt: DateTime(2026, 6, 1, 10, 0),
    );
    await conversations.appendMessage(existing);
    final reply = ChatMessage(
      id: 'a-existing',
      conversationId: conv.id,
      parentId: existing.id,
      role: ChatRole.assistant,
      parts: const [TextPart(text: '已有回答')],
      createdAt: DateTime(2026, 6, 1, 10, 1),
    );
    await conversations.appendMessage(reply);

    // 先通过持久化写入 + 队列状态恢复模拟滞后快照把已消费的 q-already-sent 放回队头，后接真正待发的 q-real
    final dupItem = QueuedChatMessage(
      id: 'q-already-sent',
      conversationId: conv.id,
      branchId: kRootBranchId,
      text: '已发送过的消息',
      createdAt: DateTime(2026, 6, 1, 10, 0),
    );
    final realItem = QueuedChatMessage(
      id: 'q-real',
      conversationId: conv.id,
      branchId: kRootBranchId,
      text: '真正待发的新消息',
      createdAt: DateTime(2026, 6, 1, 10, 2),
    );
    await queueRepo.upsert(dupItem);
    await queueRepo.upsert(realItem);

    harness.provider.turns.add(textTurn('新消息回答'));
    harness.controller().restoreQueuedMessage(dupItem, index: 0);
    harness.controller().restoreQueuedMessage(realItem, index: 1);

    await harness.waitUntil(
      () =>
          harness.provider.requests.length == 1 &&
          !harness.state().isConversationRunning(conv.id) &&
          harness.state().messageQueue.isEmpty,
    );

    expect(harness.state().messageQueue.paused, isFalse);
    final thread = (await conversations.getThread(conv.id))!;
    expect(thread.messages.where((m) => m.id == 'q-already-sent').length, 1);
    expect(thread.messages.where((m) => m.id == 'q-real').length, 1);
    expect(harness.provider.requests, hasLength(1));
  });

  test('ToolSearchTool 与 McpSearchTool 的 describeAction 容忍错误字段类型，validateArguments 精准拒绝', () {
    final toolSearch = ToolSearchTool(
      loadAuthorizedBuiltIns: () => const [],
      loadExposedBuiltInNames: () => const {},
    );
    final malformedArgs = const <String, dynamic>{
      'query': 123,
      'tool': true,
      'server': ['bad'],
      'category': 456,
      'limit': '8',
      'offset': -1,
      'includeSchema': 'true',
      'activate': 1,
    };

    expect(toolSearch.describeAction(malformedArgs), isNotEmpty);
    expect(
      toolSearch.validateArguments(const {'query': 123}),
      contains('query'),
    );
    expect(
      toolSearch.validateArguments(const {'limit': '8'}),
      contains('limit'),
    );
    expect(
      toolSearch.validateArguments(const {'offset': -1}),
      contains('offset'),
    );
    expect(
      toolSearch.validateArguments(const {'includeSchema': 'yes'}),
      contains('includeSchema'),
    );
    expect(
      toolSearch.validateArguments(const {'activate': 1}),
      contains('activate'),
    );
    expect(
      toolSearch.validateArguments(const {
        'query': 'browser',
        'limit': 5,
        'offset': 0,
        'includeSchema': true,
        'activate': false,
      }),
      isNull,
    );
  });

  test('WritingBlockParser 扫描闭合标签时跳过围栏代码块与行内代码中的示例 </phase-draft>', () {
    const raw = '''
下面是一份协议说明草稿：

<phase-draft id="spec" title="文案块写法说明" kind="doc">
先看围栏示例：

```xml
<phase-draft id="demo" title="示例">
示例正文
</phase-draft>
```

行内示例：`</phase-draft>` 也不会提前结束。

这是真正的结尾段。
</phase-draft>

外层收尾说明。''';

    final parts = WritingBlockParser.splitAssistantParts(
      raw,
      basePartId: 'm-fence',
      generativeUiEnabled: true,
      writingBlockEnabled: true,
    );

    final blocks = parts.whereType<WritingBlockPart>().toList();
    expect(blocks, hasLength(1));
    final draft = blocks.single;
    expect(draft.status, WritingBlockStatus.ready);
    expect(draft.content, contains('```xml'));
    expect(draft.content, contains('示例正文\n</phase-draft>\n```'));
    expect(draft.content, contains('`</phase-draft>`'));
    expect(draft.content, contains('这是真正的结尾段。'));

    final outerTexts = parts.whereType<TextPart>().map((p) => p.text).join();
    expect(outerTexts, contains('外层收尾说明。'));
    expect(outerTexts, isNot(contains('</phase-draft>')));
  });

  test('ToolExecutor 严格区分派发前取消（明确取消）与派发后取消（结果不明）', () async {
    final harness = await ToolLoopHarness.create();
    final conversations = await harness.conversations();
    final runs = await harness.runs();
    final conv = await conversations.createConversation(title: '派发边界取消');
    final uMsg = ChatMessage(
      id: 'u-cancel',
      conversationId: conv.id,
      role: ChatRole.user,
      parts: const [TextPart(text: '执行远端操作')],
      createdAt: DateTime(2026, 6, 1, 10, 0),
    );
    await conversations.appendMessage(uMsg);
    final aMsg = ChatMessage(
      id: 'a-1',
      conversationId: conv.id,
      parentId: uMsg.id,
      role: ChatRole.assistant,
      parts: const [TextPart(text: '')],
      createdAt: DateTime(2026, 6, 1, 10, 1),
    );
    await conversations.appendMessage(aMsg);
    await runs.create(
      AgentRun(
        id: 'run-cancel',
        conversationId: conv.id,
        inputMessageId: uMsg.id,
        createdAt: DateTime(2026, 6, 1, 10, 0),
        configuration: const RunConfiguration(
          connection: RunConnection(
            profileId: 'p1',
            protocol: 'openaiCompletions',
            baseUrl: 'https://api.example.com',
            requiresKey: false,
          ),
          modelSelection: ModelSelection(profileId: 'p1', modelId: 'gpt-4.1'),
          systemPrompt: '',
        ),
      ),
    );
    final toolCalls = await harness.toolCalls();

    // 1. MCP 工具在建连/读凭据阶段（未调用 markExternalActionDispatched）取消 → confirmed
    final preDispatchTool = McpTool(
      definition: ToolSnapshot(
        name: 'mcp_srv_write',
        description: '写远端状态',
        inputSchema: const {
          'type': 'object',
          'properties': <String, dynamic>{},
        },
        source: const ToolSource(
          kind: ToolSourceKind.mcp,
          id: 'srv-1',
          originalName: 'write',
          definitionRevision: 'rev-1',
        ),
      ),
      serverName: 'Srv',
      invoke: (_, cancellation, _) async {
        // 模拟在建连前被取消（尚未发出 RPC）
        throw const ToolCancelled();
      },
    );

    // 2. HttpRequestTool POST 在发出真实 HTTP 后等待响应期间取消 → uncertain
    final postDispatchHttp = HttpRequestTool(
      fetch: (req) async {
        throw const HttpFetchException('cancelled', '请求已取消');
      },
    );

    final executor = ToolExecutor(
      permissionMode: PermissionMode.fullAccess,
      registry: ToolRegistry([preDispatchTool, postDispatchHttp]),
      toolCalls: toolCalls,
      onConfirmationRequired: (_) async => ToolDecision.approved,
    );

    final enabledTools = {preDispatchTool.name, postDispatchHttp.name};
    final toolPolicies = {
      preDispatchTool.name: ToolPolicy.allow,
      postDispatchHttp.name: ToolPolicy.allow,
    };

    final preOutcome = await executor.execute(
      ToolExecutionRequest(
        runId: 'run-cancel',
        assistantMessageId: 'a-1',
        toolName: preDispatchTool.name,
        arguments: const {},
        channel: ExecutionChannel.app,
        conversationId: conv.id,
        attachments: const [],
        storage: _NoopStorage(),
        enabledTools: enabledTools,
        toolPolicies: toolPolicies,
        providerCallId: 'call-pre',
      ),
      RunCancellation(),
    );
    final savedPre = await toolCalls.getById(preOutcome.record.id);
    expect(savedPre.status, ToolCallStatus.cancelled);
    expect(savedPre.executionCertainty, ToolExecutionCertainty.confirmed);
    expect(savedPre.hasUncertainOutcome, isFalse);

    final postOutcome = await executor.execute(
      ToolExecutionRequest(
        runId: 'run-cancel',
        assistantMessageId: 'a-1',
        toolName: postDispatchHttp.name,
        arguments: const {
          'url': 'https://api.example.com/orders',
          'method': 'POST',
        },
        channel: ExecutionChannel.app,
        conversationId: conv.id,
        attachments: const [],
        storage: _NoopStorage(),
        enabledTools: enabledTools,
        toolPolicies: toolPolicies,
        providerCallId: 'call-post',
      ),
      RunCancellation(),
    );
    final savedPost = await toolCalls.getById(postOutcome.record.id);
    expect(savedPost.status, ToolCallStatus.cancelled);
    expect(savedPost.executionCertainty, ToolExecutionCertainty.uncertain);
    expect(savedPost.hasUncertainOutcome, isTrue);
  });

  test('ContextBudgetGovernance 裁剪超限上下文时完整保留 memory_delta 增量声明', () {
    final longSnapshot = '旧长期记忆快照内容_${'甲' * 600}';
    final longDelta =
        '<phase_runtime_context section="memory_delta">\n'
        '${List.generate(18, (i) => '- 记忆 #m$i 已更新（v2），请以最新工具结果为准。').join('\n')}\n'
        '- 记忆 #m-final-deleted 已删除，请勿继续沿用轮初快照中的旧内容。\n'
        '</phase_runtime_context>';
    expect(longDelta.length, greaterThan(480));

    final result = ContextBudgetGovernance.applyOverflowTrimming(
      messages: [
        ResolvedMessage(
          role: ChatRole.user,
          isDynamicContext: true,
          runtimeContextSections: const {'personalization_snapshot'},
          parts: [ResolvedText(longSnapshot)],
        ),
        ResolvedMessage(
          role: ChatRole.user,
          isDynamicContext: true,
          runtimeContextSections: const {'memory_delta'},
          parts: [ResolvedText(longDelta)],
        ),
        const ResolvedMessage(
          role: ChatRole.user,
          sourceMessageId: 'u-latest',
          parts: [ResolvedText('继续执行')],
        ),
      ],
      fixedPrefixTokens: 100,
      inputBudget: 250,
      protectedMessageIds: const {'u-latest'},
    );

    final snapshotText = (result.messages[0].parts.single as ResolvedText).text;
    final deltaText = (result.messages[1].parts.single as ResolvedText).text;
    expect(snapshotText, contains('已按上下文预算收缩低优先级记忆'));
    expect(deltaText, equals(longDelta));
    expect(deltaText, contains('#m-final-deleted 已删除'));
  });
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
