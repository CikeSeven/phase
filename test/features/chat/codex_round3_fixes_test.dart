import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/command_task.dart';
import 'package:phase/data/models/conversation_branch.dart';
import 'package:phase/data/models/conversation_mode.dart';
import 'package:phase/data/models/mcp_server_profile.dart';
import 'package:phase/data/models/memory_entry.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/permission_mode.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_discovery_strategy.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/models/tool_source.dart';
import 'package:phase/data/models/workspace.dart';
import 'package:phase/data/models/writing_block.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/command_task_repository.dart';
import 'package:phase/data/repositories/mcp_server_repository.dart';
import 'package:phase/data/repositories/writing_block_repository.dart';
import 'package:phase/features/chat/chat_providers.dart';
import 'package:phase/features/chat/context/context_budget_governance.dart';
import 'package:phase/features/chat/context/history_resolver.dart';
import 'package:phase/features/chat/context/request_debug_snapshot.dart';
import 'package:phase/features/chat/context/request_debug_store.dart';
import 'package:phase/features/chat/qiaoyue_thread_rail.dart';
import 'package:phase/features/mcp/mcp_connections.dart';
import 'package:phase/features/mcp/mcp_proxy_tools.dart';
import 'package:phase/features/mcp/mcp_runtime.dart';
import 'package:phase/features/tasks/command_task_controller.dart';
import 'package:phase/features/tools/extension_tool_presentation.dart';
import 'package:phase/features/tools/mcp_tool_presentation.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/tools/tool_result_projection.dart';
import 'package:phase/features/tools/tool_search_tool.dart';
import 'package:phase/features/writing_block/writing_block_chat_scope.dart';
import 'package:phase/features/writing_block/writing_block_session.dart';
import 'package:phase/providers/ai_provider.dart';
import 'package:phase/providers/request_dispatch_observer.dart';

import '../tools/tool_loop_harness.dart';

void main() {
  test(
    'reconcileIncomingDraft 传入新兄弟分支 targetBranchIdOverride 时不覆盖原分支手改稿',
    () async {
      final harness = await ToolLoopHarness.create();

      final conversations = await harness.conversations();
      final conv = await conversations.createConversation(title: '分支润色测试');
      final u1 = ChatMessage(
        id: 'u1',
        conversationId: conv.id,
        role: ChatRole.user,
        branchId: kRootBranchId,
        parts: const [TextPart(text: '写一段通知')],
        createdAt: DateTime(2026, 6, 1, 10, 0),
      );
      await conversations.appendMessage(u1);
      final a1 = ChatMessage(
        id: 'a1',
        conversationId: conv.id,
        parentId: u1.id,
        role: ChatRole.assistant,
        branchId: kRootBranchId,
        parts: const [
          WritingBlockPart(
            draftId: 'notice',
            blockId: 'b1',
            title: '发布通知',
            content: '初稿正文',
          ),
        ],
        createdAt: DateTime(2026, 6, 1, 10, 1),
      );
      await conversations.appendMessage(a1);

      // 原分支（root）上保留用户手改稿
      final writingRepo = await harness.container.read(
        writingBlockRepositoryProvider.future,
      );
      await writingRepo.saveLocalDraft(
        conversationId: conv.id,
        branchId: kRootBranchId,
        messageId: a1.id,
        blockId: 'b1',
        draftId: 'notice',
        originalContent: '初稿正文',
        localDraftText: '原分支重要手改稿',
      );

      // 模拟对同一用户润色消息 u2 产生两个兄弟回复（a2Orig 在 root，a2Regen 自动分配新兄弟分支）
      final u2 = ChatMessage(
        id: 'u2',
        conversationId: conv.id,
        parentId: a1.id,
        role: ChatRole.user,
        parts: const [TextPart(text: '帮我润色一下')],
        createdAt: DateTime(2026, 6, 1, 10, 2),
      );
      await conversations.appendMessage(u2);
      final a2Orig = ChatMessage(
        id: 'a2-orig',
        conversationId: conv.id,
        parentId: u2.id,
        role: ChatRole.assistant,
        parts: const [TextPart(text: '第一版润色')],
        createdAt: DateTime(2026, 6, 1, 10, 3),
      );
      await conversations.appendMessage(a2Orig);
      final a2Regen = ChatMessage(
        id: 'a2-regen',
        conversationId: conv.id,
        parentId: u2.id,
        role: ChatRole.assistant,
        parts: const [TextPart(text: '第二版重新生成')],
        createdAt: DateTime(2026, 6, 1, 10, 4),
      );
      await conversations.appendMessage(a2Regen);
      final threadAfterRegen = (await conversations.getThread(conv.id))!;
      final regenBranchId = threadAfterRegen.activeBranchId;
      expect(regenBranchId, isNot(kRootBranchId));

      final snapshotFromRoot = FrozenWritingDraftSnapshot.freeze(
        target: WritingBlockTargetRef(
          conversationId: conv.id,
          branchId: kRootBranchId,
          messageId: a1.id,
          blockId: 'b1',
          draftId: 'notice',
          title: '发布通知',
          selectedVersionId: 'v1',
        ),
        baseVersionId: 'v1',
        content: '初稿正文',
      );

      final session = harness.container.read(
        writingBlockSessionControllerProvider.notifier,
      );
      await session.reconcileIncomingDraft(
        conversationId: conv.id,
        incomingPart: const WritingBlockPart(
          draftId: 'notice',
          blockId: 'b1',
          title: '发布通知',
          content: '重新生成的新分支润色稿',
        ),
        snapshotOverride: snapshotFromRoot,
        targetBranchIdOverride: regenBranchId,
      );

      final rootRecord = await writingRepo.getByBlock(
        conversationId: conv.id,
        branchId: kRootBranchId,
        messageId: a1.id,
        blockId: 'b1',
      );
      expect(rootRecord, isNotNull);
      expect(rootRecord!.versions, hasLength(1));
      expect(rootRecord.localDraftText, '原分支重要手改稿');
      expect(rootRecord.conflictPendingVersionId, isNull);

      final regenRecord = await writingRepo.getByBlock(
        conversationId: conv.id,
        branchId: regenBranchId,
        messageId: a1.id,
        blockId: 'b1',
      );
      expect(regenRecord, isNotNull);
      expect(regenRecord!.branchId, regenBranchId);
      expect(regenRecord.versions, hasLength(2));
      expect(regenRecord.versions.last.content, '重新生成的新分支润色稿');
    },
  );

  test('队列恢复或引导发送与新一轮并发竞争时不会丢弃待发消息', () async {
    final provider = _ManualProvider();
    final harness = await ToolLoopHarness.create(factory: (_, _) => provider);

    // 1. 发起第 1 轮并保持流式占用
    final firstSend = harness.controller().send('第一轮任务');
    final firstStream = await provider.waitForStream(0);
    final convId = harness.conversationId()!;

    // 2. 运行中排队一条消息，随后手动停止第 1 轮（队列进入 paused 态保留条目）
    await harness.controller().enqueueMessage(
      conversationId: convId,
      text: '排队的重要消息',
    );
    expect(harness.state().messageQueue.queuedMessages, hasLength(1));
    harness.controller().stopConversation(convId);
    if (!firstStream.isClosed) {
      await firstStream.close();
    }
    await firstSend;
    await harness.waitUntil(
      () => !harness.state().isConversationRunning(convId),
    );

    final queuedId = harness.state().messageQueue.queuedMessages.single.id;

    // 3. 并发触发 resumeMessageQueue（异步 _drainQueuedMessage）与新一轮 send
    harness.controller().resumeMessageQueue(convId);
    final secondSend = harness.controller().send('用户刚发的新问题');
    final secondStream = await provider.waitForStream(1);

    // 等待第 2 轮完成，被竞争让路的排队消息绝不丢失，最终仍会被发送
    _emitTextAndClose(secondStream, '回答新问题');
    await secondSend;

    final thirdStream = await provider.waitForStream(2);
    _emitTextAndClose(thirdStream, '回答排队消息');
    await harness.waitUntil(
      () =>
          !harness.state().isConversationRunning(convId) &&
          harness.state().messageQueue.isEmpty,
    );

    final branch = await harness.branch();
    final userTexts = [
      for (final m in branch)
        if (m.role == ChatRole.user) m.text,
    ];
    expect(userTexts, contains('用户刚发的新问题'));
    expect(userTexts, contains('排队的重要消息'));
    expect(queuedId, isNotEmpty);
  });

  test('isIrreversibleExternalTool 按实际注册的 Android 变更类工具名准确判定', () {
    for (final tool in const [
      'open_app',
      'click_node',
      'scroll',
      'input_text',
      'perform_gestures',
      'android_shell',
      'install_packages',
    ]) {
      expect(
        ToolCallRecord.isIrreversibleExternalTool(tool, const {}),
        isTrue,
        reason: '$tool 应标记为不可逆外部动作',
      );
    }

    expect(
      ToolCallRecord.isIrreversibleExternalTool('shizuku_display', const {
        'action': 'tap',
      }),
      isTrue,
    );
    expect(
      ToolCallRecord.isIrreversibleExternalTool('root_display', const {
        'action': 'launch',
      }),
      isTrue,
    );

    for (final readOnly in const [
      'list_apps',
      'inspect_ui',
      'capture_screen',
    ]) {
      expect(
        ToolCallRecord.isIrreversibleExternalTool(readOnly, const {}),
        isFalse,
        reason: '$readOnly 为只读查询，不应标记为不可逆外部动作',
      );
    }
    expect(
      ToolCallRecord.isIrreversibleExternalTool('shizuku_display', const {
        'action': 'capture',
      }),
      isFalse,
    );
    expect(
      ToolCallRecord.isIrreversibleExternalTool('root_display', const {
        'action': 'capture',
      }),
      isFalse,
    );
  });

  test('文档附件抽取正文在发包前原样保留，在脱敏调试视图中替换为占位符不泄露原文', () async {
    final harness = await ToolLoopHarness.create();

    final tempDir = await Directory.systemTemp.createTemp('doc_redact_test_');
    addTearDown(() async => tempDir.delete(recursive: true));
    final docFile = File(p.join(tempDir.path, 'contract.txt'));
    const secretDocumentText = '内部合同机密条款：甲方收款账号 6222000011112222，底价 888 万。';
    await docFile.writeAsString(secretDocumentText);

    final conversations = await harness.conversations();
    final conv = await conversations.createConversation(title: '附件脱敏测试');
    final docAttachment = Attachment(
      id: 'att-doc-1',
      kind: AttachmentKind.text,
      name: 'contract.txt',
      mimeType: 'text/plain',
      size: utf8.encode(secretDocumentText).length,
      localPath: docFile.path,
      extractedTextPath: docFile.path,
      createdAt: DateTime(2026, 6, 1),
    );
    final refAttachment = Attachment(
      id: 'att-ref-1',
      kind: AttachmentKind.file,
      name: 'notes.pdf',
      mimeType: 'application/pdf',
      size: 2048,
      localPath: '/tmp/notes.pdf',
      createdAt: DateTime(2026, 6, 1),
    );
    final userMsg = ChatMessage(
      id: 'u-doc',
      conversationId: conv.id,
      role: ChatRole.user,
      parts: const [
        TextPart(text: '请总结这份文档'),
        DocumentPart(attachmentId: 'att-doc-1'),
        DocumentPart(attachmentId: 'att-ref-1'),
      ],
      createdAt: DateTime(2026, 6, 1),
    );
    await conversations.appendMessage(userMsg);

    final profile = ProviderProfile(
      id: 'p1',
      name: 'OpenAI',
      protocol: ApiProtocol.openaiCompletions,
      baseUrl: 'https://api.openai.com/v1',
      createdAt: DateTime(2026, 6, 1),
    );
    final resolver = HistoryResolver(
      repository: conversations,
      runs: await harness.runs(),
      profile: profile,
      registry: ToolRegistry(const []),
    );

    final resolved = await resolver.resolve(
      [userMsg],
      {docAttachment.id: docAttachment, refAttachment.id: refAttachment},
      currentModelId: 'gpt-4.1',
    );
    final textParts = resolved.single.parts.whereType<ResolvedText>().toList();
    expect(textParts, hasLength(3));
    expect(textParts[0].attachmentName, isNull);
    expect(textParts[1].text, secretDocumentText);
    expect(textParts[1].attachmentName, 'contract.txt');
    expect(textParts[2].attachmentName, isNull);

    final store = harness.container.read(requestDebugStoreProvider.notifier);
    store.setBodyCaptureEnabled(true);
    final rawWirePayload = {
      'model': 'gpt-4.1',
      'messages': [
        {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': '请总结这份文档'},
            {'type': 'text', 'text': secretDocumentText},
          ],
        },
      ],
    };
    store.recordDispatched(
      requestId: 'req-doc-1',
      conversationId: conv.id,
      modelId: 'gpt-4.1',
      isTemporarySession: false,
      event: DispatchedRequestEvent(
        protocol: ApiProtocol.openaiCompletions,
        uri: Uri.parse('https://api.openai.com/v1/chat/completions'),
        headers: const {'Content-Type': 'application/json'},
        payload: rawWirePayload,
        dispatchedAt: DateTime(2026, 6, 1),
      ),
      breakdown: const ContextTokenBreakdown(),
      redactedAttachments: [
        for (final msg in resolved)
          for (final part in msg.parts)
            if (part is ResolvedText && part.attachmentName != null)
              RedactedAttachmentText(
                name: part.attachmentName!,
                content: part.text,
              ),
      ],
    );

    final captured = harness.container
        .read(requestDebugStoreProvider)
        .payloadsFor(conv.id)
        .single;
    final pretty = captured.prettyJson();
    expect(pretty, isNot(contains('6222000011112222')));
    expect(pretty, isNot(contains('内部合同机密条款')));
    expect(pretty, contains('[REDACTED_ATTACHMENT_TEXT:contract.txt:'));
    expect(pretty, contains('请总结这份文档'));
  });

  test(
    '55 KiB 单条超大 Schema 经 tool_search 与 toolResultText 仍保持完整可解析 JSON 与分页游标',
    () async {
      final hugeProperties = <String, dynamic>{
        for (var i = 0; i < 360; i++)
          'field_$i': {
            'type': 'string',
            'description': '详细业务字段说明_${i}_${'x' * 72}',
          },
      };
      final bigTool = _FakeSchemaTool(
        name: 'big_schema_tool',
        description: '55 KiB 单条超大定义工具',
        schema: {
          'type': 'object',
          'properties': hugeProperties,
          'required': ['field_0'],
        },
      );
      final smallTool = _FakeSchemaTool(
        name: 'small_schema_tool',
        description: '后续分页工具',
        schema: const {
          'type': 'object',
          'properties': {
            'id': {'type': 'string'},
          },
        },
      );

      final searchTool = ToolSearchTool(
        loadAuthorizedBuiltIns: () => [bigTool, smallTool],
        loadExposedBuiltInNames: () => const {},
      );
      final outcome = await searchTool.execute(
        const {'includeSchema': true, 'limit': 5, 'offset': 0},
        ToolContext(
          runId: 'run-1',
          conversationId: 'conv-1',
          toolCallId: 'tc-1',
          storage: _NoopStorage(),
          attachments: const [],
          remainingContextBudgetBytes: 400 * 1024,
        ),
        RunCancellation(),
      );
      expect(outcome.ok, isTrue, reason: outcome.content);
      final rawLen = utf8.encode(outcome.content).length;
      expect(rawLen, greaterThan(50 * 1024));
      expect(rawLen, lessThanOrEqualTo(80 * 1024));

      final record = ToolCallRecord(
        id: 'tc-1',
        runId: 'run-1',
        assistantMessageId: 'a-1',
        toolName: ToolSearchTool.toolName,
        arguments: const {'includeSchema': true, 'limit': 5, 'offset': 0},
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.allow,
        status: ToolCallStatus.succeeded,
        result: outcome.content,
        createdAt: DateTime(2026, 6, 1),
      );
      final projected = toolResultText(record);
      expect(projected, isNot(contains('输出预览已截断')));
      final decoded = jsonDecode(projected) as Map<String, dynamic>;
      expect(decoded['hasMore'], isTrue);
      expect(decoded['nextOffset'], 1);
      expect(decoded['oversizedSingleEntry'], isTrue);
      final tools = decoded['tools'] as List;
      expect(tools, hasLength(1));
      final first = tools.single as Map<String, dynamic>;
      expect(first['toolName'], 'big_schema_tool');
      expect((first['inputSchema'] as Map)['properties'], hasLength(360));
    },
  );

  testWidgets('WritingBlockThreadRow 切换兄弟分支时按 branchId 隔离本地编辑器状态', (
    tester,
  ) async {
    const part = WritingBlockPart(
      draftId: 'mail-1',
      blockId: 'b1',
      title: '产品说明',
      content: '默认原文',
    );
    final recordA = WritingBlockStateRecord(
      id: 'c1::branch-a::a1::b1',
      conversationId: 'c1',
      messageId: 'a1',
      branchId: 'branch-a',
      draftId: 'mail-1',
      blockId: 'b1',
      versions: [
        WritingBlockVersion(
          versionId: 'v1',
          source: WritingBlockVersionSource.assistant,
          content: '分支A正文',
          createdAt: DateTime(2026, 6, 1),
        ),
      ],
      activeVersionId: 'v1',
      updatedAt: DateTime(2026, 6, 1),
    );
    final recordB = WritingBlockStateRecord(
      id: 'c1::branch-b::a1::b1',
      conversationId: 'c1',
      messageId: 'a1',
      branchId: 'branch-b',
      draftId: 'mail-1',
      blockId: 'b1',
      versions: [
        WritingBlockVersion(
          versionId: 'v1',
          source: WritingBlockVersionSource.assistant,
          content: '分支B正文',
          createdAt: DateTime(2026, 6, 1),
        ),
      ],
      activeVersionId: 'v1',
      updatedAt: DateTime(2026, 6, 1),
    );

    Widget buildHost(String branchId, WritingBlockStateRecord record) {
      return MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: WritingBlockChatScope(
              conversationId: 'c1',
              branchId: branchId,
              stateRecords: {
                WritingBlockRepository.stateMapKey(
                  messageId: 'a1',
                  blockId: 'b1',
                ): record,
              },
              child: const WritingBlockRailRow(
                part: part,
                conversationId: 'c1',
                messageId: 'a1',
                topLine: QiaoyueLineTone.none,
                bottomLine: QiaoyueLineTone.none,
                animateEntrance: false,
              ),
            ),
          ),
        ),
      );
    }

    await tester.pumpWidget(buildHost('branch-a', recordA));
    await tester.pumpAndSettle();
    expect(find.text('分支A正文'), findsOneWidget);

    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '分支A未提交草稿');
    await tester.pump();
    expect(find.text('分支A未提交草稿'), findsOneWidget);

    // 切换到共享祖先消息的兄弟分支 branch-b，不得残留 branch-a 的编辑控制器文本
    await tester.pumpWidget(buildHost('branch-b', recordB));
    await tester.pumpAndSettle();
    expect(find.text('分支B正文'), findsOneWidget);
    expect(find.text('分支A未提交草稿'), findsNothing);
    expect(find.byType(TextField), findsNothing);
  });

  test('只读预览不触发后台任务 recover()，且已完成且送达的历史任务不晋升 T2 任务工具', () async {
    final harness = await ToolLoopHarness.create();

    final conversations = await harness.conversations();
    final conv = await conversations.createConversation(title: '预览只读与任务晋升');
    final taskRepo = await harness.container.read(
      commandTaskRepositoryProvider.future,
    );
    final workspace = WorkspaceSnapshot(
      id: conv.workspaceId!,
      name: '只读目录',
      rootPath: '/tmp/non-exec',
      environmentRoot: null,
      environmentRevision: null,
    );

    final runningTask = CommandTask(
      id: 'task-running',
      conversationId: conv.id,
      workspace: workspace,
      title: '运行中后台任务',
      command: 'sleep 10',
      cwd: '/tmp/non-exec',
      status: CommandTaskStatus.running,
      createdAt: DateTime(2026, 6, 1),
    );
    await taskRepo.add(runningTask);

    final runtimeFactory = await harness.container.read(
      chatToolRuntimeFactoryProvider.future,
    );

    // 1. allowTaskRecovery == false（只读预览）绝不把 running 改成 interrupted，且识别活跃任务晋升 T2
    final previewCatalog = await runtimeFactory.catalog(
      assistantId: null,
      inputMessageId: 'u1',
      memoryScope: MemoryScope.disabled,
      mode: PermissionMode.basic,
      conversationMode: ConversationMode.agent,
      supportsTools: true,
      supportsImages: false,
      mcpServerIds: const {},
      skillSnapshots: const [],
      workspace: workspace,
      channels: const [],
      conversationId: conv.id,
      discoveryStrategyOverride: ToolDiscoveryStrategy.hybrid,
      allowTaskRecovery: false,
    );
    final persistedAfterPreview = (await taskRepo.list()).single;
    expect(persistedAfterPreview.status, CommandTaskStatus.running);
    expect(
      harness.container.read(commandTaskControllerProvider).initialized,
      isFalse,
    );
    expect(previewCatalog.enabledTools, contains('task_list'));
    expect(previewCatalog.enabledTools, contains('task_output'));

    // 2. 任务已完成且续答已送达（delivered）时，不再为非可执行工作区晋升任务工具
    await taskRepo.save(
      CommandTaskData(
        runningTask.copyWith(
          status: CommandTaskStatus.succeeded,
          completionDelivery: TaskCompletionDelivery.delivered,
        ),
        Uint8List(0),
        Uint8List(0),
      ),
    );
    final deliveredCatalog = await runtimeFactory.catalog(
      assistantId: null,
      inputMessageId: 'u2',
      memoryScope: MemoryScope.disabled,
      mode: PermissionMode.basic,
      conversationMode: ConversationMode.agent,
      supportsTools: true,
      supportsImages: false,
      mcpServerIds: const {},
      skillSnapshots: const [],
      workspace: workspace,
      channels: const [],
      conversationId: conv.id,
      discoveryStrategyOverride: ToolDiscoveryStrategy.hybrid,
      allowTaskRecovery: false,
    );
    expect(deliveredCatalog.enabledTools, isNot(contains('task_list')));
    expect(deliveredCatalog.enabledTools, isNot(contains('task_output')));
    expect(deliveredCatalog.enabledTools, isNot(contains('task_stop')));

    // 3. 任务已完成但续答待送达（pending）时，仍晋升任务工具供续答读取输出
    await taskRepo.save(
      CommandTaskData(
        runningTask.copyWith(
          status: CommandTaskStatus.succeeded,
          completionDelivery: TaskCompletionDelivery.pending,
        ),
        Uint8List(0),
        Uint8List(0),
      ),
    );
    final pendingCatalog = await runtimeFactory.catalog(
      assistantId: null,
      inputMessageId: 'u3',
      memoryScope: MemoryScope.disabled,
      mode: PermissionMode.basic,
      conversationMode: ConversationMode.agent,
      supportsTools: true,
      supportsImages: false,
      mcpServerIds: const {},
      skillSnapshots: const [],
      workspace: workspace,
      channels: const [],
      conversationId: conv.id,
      discoveryStrategyOverride: ToolDiscoveryStrategy.hybrid,
      allowTaskRecovery: false,
    );
    expect(pendingCatalog.enabledTools, contains('task_list'));
    expect(pendingCatalog.enabledTools, contains('task_output'));
  });

  test('McpCallTool 允许必填可空字段显式传 null，仍拦截缺键与非空类型传 null', () async {
    final harness = await ToolLoopHarness.create();

    final profile = McpServerProfile(
      id: 'srv-nullable',
      name: 'NullableServer',
      transport: McpTransport.streamableHttp,
      endpoint: 'https://mcp.example.com',
      definitionRevision: 'rev-1',
      enabled: true,
      createdAt: DateTime(2026, 6, 1),
      updatedAt: DateTime(2026, 6, 1),
    );
    final entry = McpServerEntry(
      profile: profile,
      tools: [
        ToolSnapshot(
          name: 'nullable_op',
          description: 'nullable param op',
          inputSchema: const {
            'type': 'object',
            'required': ['cursor', 'name'],
            'properties': {
              'cursor': {
                'type': ['string', 'null'],
              },
              'name': {'type': 'string'},
              'tag': {'type': 'string', 'nullable': true},
            },
          },
          source: const ToolSource(
            kind: ToolSourceKind.mcp,
            id: 'srv-nullable',
            originalName: 'nullable_op',
            definitionRevision: 'rev-1',
          ),
        ),
      ],
    );
    final runtime = McpRunRuntime(
      run: AgentRun(
        id: 'run-mcp',
        conversationId: 'conv-mcp',
        inputMessageId: 'u-mcp',
        configuration: const RunConfiguration(
          mode: PermissionMode.basic,
          contextWindow: 128000,
          memoryScope: MemoryScope.disabled,
          connection: RunConnection(
            profileId: 'p1',
            protocol: 'openaiCompletions',
            baseUrl: 'https://api.example.com',
            requiresKey: false,
          ),
          modelSelection: ModelSelection(profileId: 'p1', modelId: 'gpt-4.1'),
          systemPrompt: '',
        ),
        createdAt: DateTime(2026, 6, 1),
      ),
      repository: await harness.container.read(
        mcpServerRepositoryProvider.future,
      ),
      assistants: await harness.container.read(
        assistantRepositoryProvider.future,
      ),
      connections: harness.container.read(mcpConnectionsProvider),
      initialEntries: [entry],
    );
    final callTool = McpCallTool(runtime);

    // 必填字段 cursor 显式传 null 且 Schema 允许 ['string', 'null'] → 校验通过
    expect(
      callTool.validateArguments(const {
        'server': 'NullableServer',
        'tool': 'nullable_op',
        'arguments': {'cursor': null, 'name': 'ok', 'tag': null},
      }),
      isNull,
    );

    // 缺少必填键 cursor → 报错
    expect(
      callTool.validateArguments(const {
        'server': 'NullableServer',
        'tool': 'nullable_op',
        'arguments': {'name': 'ok'},
      }),
      contains('cursor'),
    );

    // 非可空类型 name 传 null → 报类型错误
    expect(
      callTool.validateArguments(const {
        'server': 'NullableServer',
        'tool': 'nullable_op',
        'arguments': {'cursor': null, 'name': null},
      }),
      contains('name'),
    );
  });

  test('tool_search 与 mcp_search 卡片对 server/tool/propertyPath/query 全部字段剥离 URL 凭据与查询参数', () {
    const rawEndpoint =
        'https://alice:topsecret@mcp.example.com/sse?env_auth=xyz123&tenant=vip#frag';
    final record = ToolCallRecord(
      id: 'tc-redact-all',
      runId: 'run-1',
      assistantMessageId: 'a-1',
      toolName: 'tool_search',
      arguments: const {
        'query': 'lookup $rawEndpoint',
        'server': rawEndpoint,
        'tool': 'fetch($rawEndpoint)',
        'propertyPath': 'config.$rawEndpoint',
      },
      channel: ExecutionChannel.app,
      defaultPolicy: ToolPolicy.ask,
      status: ToolCallStatus.awaitingConfirmation,
      result: jsonEncode({
        'totalMatches': 1,
        'hasMore': false,
        'servers': [
          {'id': 's1', 'name': rawEndpoint, 'toolCount': 1},
        ],
        'tools': [
          {
            'sourceKind': 'mcp',
            'sourceId': 's1',
            'serverName': rawEndpoint,
            'toolName': 'sync $rawEndpoint',
            'description': '同步到 $rawEndpoint',
            'schemaStatus': 'scoped_property',
            'propertyPath': 'auth.$rawEndpoint',
          },
        ],
      }),
      createdAt: DateTime(2026, 6, 1),
    );

    final view = McpSearchViewData.fromRecord(record);
    final detail = extensionToolDetail(record) ?? '';
    final plain = presentMcpSearchText(
      jsonDecode(record.result!) as Map<String, dynamic>,
      unified: true,
    );
    final allTexts = [
      view.query ?? '',
      view.serverFilter ?? '',
      view.exactTool ?? '',
      view.propertyPath ?? '',
      view.servers.single.name,
      view.tools.single.serverName,
      view.tools.single.toolName,
      view.tools.single.description,
      view.tools.single.schemaTag ?? '',
      detail,
      plain,
    ].join('\n');

    expect(allTexts, isNot(contains('topsecret')));
    expect(allTexts, isNot(contains('alice:')));
    expect(allTexts, isNot(contains('env_auth=xyz123')));
    expect(allTexts, isNot(contains('tenant=vip')));
    expect(allTexts, isNot(contains('#frag')));
    expect(allTexts, contains('https://mcp.example.com/sse'));
  });
}

class _ManualProvider implements AiProvider {
  final List<StreamController<ChatChunk>> _streams = [];
  final List<Completer<void>> _waiters = [];

  @override
  ApiProtocol get protocol => ApiProtocol.openaiCompletions;

  @override
  Future<List<ProfileModel>> listModels() async => const [];

  Future<StreamController<ChatChunk>> waitForStream(int index) async {
    while (_streams.length <= index) {
      final waiter = Completer<void>();
      _waiters.add(waiter);
      await waiter.future;
    }
    return _streams[index];
  }

  @override
  Stream<ChatChunk> streamChat(ChatRequest request) {
    final controller = StreamController<ChatChunk>();
    _streams.add(controller);
    for (final waiter in _waiters) {
      if (!waiter.isCompleted) waiter.complete();
    }
    _waiters.clear();
    return controller.stream;
  }
}

void _emitTextAndClose(StreamController<ChatChunk> controller, String text) {
  controller
    ..add(const PartStart(partId: 'text_0', kind: PartKind.text))
    ..add(TextDelta(partId: 'text_0', text: text))
    ..add(
      PartEnd(
        partId: 'text_0',
        part: TextPart(text: text, partId: 'text_0'),
      ),
    )
    ..add(const ResponseEnd())
    ..close();
}

class _FakeSchemaTool extends Tool {
  _FakeSchemaTool({
    required this.name,
    required this.description,
    required this.schema,
  });

  @override
  final String name;

  @override
  final String description;

  final Map<String, dynamic> schema;

  @override
  Map<String, dynamic> get inputSchema => schema;

  @override
  ToolPolicy get defaultPolicy => ToolPolicy.allow;

  @override
  Set<String> get requiredCapabilities => const {};

  @override
  String describeAction(Map<String, dynamic> arguments) => name;

  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) async => const ToolOutcome.success('ok');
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
