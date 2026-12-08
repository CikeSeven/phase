import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/error/failure.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/attachment_storage.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/model_request_record.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/repositories/agent_run_repository.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/model_request_repository.dart';
import 'package:phase/data/repositories/project_repository.dart';
import 'package:phase/data/repositories/tool_call_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';

void main() {
  const dbKey =
      '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

  late Directory tempDir;
  late AppDatabase db;
  late AttachmentStorage storage;
  late WorkspaceRepository workspaces;
  late ConversationRepository repository;
  late AgentRunRepository runs;
  late ToolCallRepository calls;
  late ModelRequestRepository requests;

  RunConfiguration sampleConfig() => const RunConfiguration(
    connection: RunConnection(
      profileId: 'p1',
      protocol: 'openaiCompletions',
      baseUrl: 'https://api.example.com/v1',
      requiresKey: false,
    ),
    modelSelection: ModelSelection(profileId: 'p1', modelId: 'gpt-4.1-mini'),
    systemPrompt: '',
  );

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('phase_fork_');
    db = openAppDatabase(
      path: p.join(tempDir.path, 'fork.sqlite'),
      hexKey: dbKey,
    );
    storage = AttachmentStorage(Directory(p.join(tempDir.path, 'attachments')));
    workspaces = WorkspaceRepository(db, tempDir);
    repository = ConversationRepository(
      db,
      workspaces: workspaces,
      attachments: storage,
    );
    runs = AgentRunRepository(db);
    calls = ToolCallRepository(db);
    requests = ModelRequestRepository(db);
  });

  tearDown(() async {
    await db.close();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('forkConversationTitle 自动递增编号且不叠加嵌套后缀', () {
    expect(
      ConversationRepository.forkConversationTitle('研究计划', const {'研究计划'}),
      '研究计划（分支 1）',
    );
    expect(
      ConversationRepository.forkConversationTitle('研究计划（分支 1）', const {
        '研究计划',
        '研究计划（分支 1）',
      }),
      '研究计划（分支 2）',
    );
    expect(
      ConversationRepository.forkConversationTitle('研究计划（分支 3）', const {
        '研究计划（分支 1）',
        '研究计划（分支 3）',
      }),
      '研究计划（分支 4）',
    );
    expect(
      ConversationRepository.forkConversationTitle('   ', const {}),
      '新会话（分支 1）',
    );
  });

  test('从早期 AI 消息 Fork 仅复制该线性前缀、引用附件并同步 FTS5，原会话不受影响', () async {
    final source = await repository.createConversation(title: '架构讨论');

    final earlyAtt = (await storage.save(
      name: 'early.txt',
      mimeType: 'text/plain',
      kind: AttachmentKind.text,
      bytes: utf8.encode('early-content'),
    )).withConversation(source.id);
    await repository.saveAttachment(earlyAtt);

    final laterAtt = (await storage.save(
      name: 'later.txt',
      mimeType: 'text/plain',
      kind: AttachmentKind.text,
      bytes: utf8.encode('later-content'),
    )).withConversation(source.id);
    await repository.saveAttachment(laterAtt);

    final t0 = DateTime(2026, 12, 8, 10);
    await repository.appendMessage(
      ChatMessage(
        id: 'u1',
        conversationId: source.id,
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: [
          const TextPart(text: '第一轮问题'),
          DocumentPart(attachmentId: earlyAtt.id),
        ],
        createdAt: t0,
      ),
    );
    // U1 的另一个同级分支，Fork 到 a1 时不应被带入。
    await repository.appendMessage(
      ChatMessage(
        id: 'a1-alt',
        conversationId: source.id,
        parentId: 'u1',
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '废弃分支回答')],
        createdAt: t0.add(const Duration(seconds: 5)),
      ),
    );
    await repository.appendMessage(
      ChatMessage(
        id: 'a1',
        conversationId: source.id,
        parentId: 'u1',
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '第一轮采纳回答AlphaUnique')],
        createdAt: t0.add(const Duration(seconds: 10)),
      ),
    );
    await repository.appendMessage(
      ChatMessage(
        id: 'u2',
        conversationId: source.id,
        parentId: 'a1',
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: [
          const TextPart(text: '第二轮后续问题BetaOnly'),
          DocumentPart(attachmentId: laterAtt.id),
        ],
        createdAt: t0.add(const Duration(seconds: 20)),
      ),
    );
    await repository.appendMessage(
      ChatMessage(
        id: 'a2',
        conversationId: source.id,
        parentId: 'u2',
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '第二轮回答')],
        createdAt: t0.add(const Duration(seconds: 30)),
      ),
    );

    final forked = await repository.forkConversation(
      source.id,
      untilMessageId: 'a1',
    );
    expect(forked.title, '架构讨论（分支 1）');
    expect(forked.id, isNot(source.id));

    final forkedThread = (await repository.getThread(forked.id))!;
    expect(forkedThread.messages, hasLength(2));
    expect(forkedThread.branch, hasLength(2));
    expect(forkedThread.branch.first.text, '第一轮问题');
    expect(forkedThread.branch.last.text, '第一轮采纳回答AlphaUnique');
    expect(forkedThread.currentMessageId, forkedThread.branch.last.id);

    // 仅复制第一轮引用的 early.txt，未复制第二轮的 later.txt。
    final forkedAtts = await repository.attachmentsFor(forked.id);
    expect(forkedAtts, hasLength(1));
    expect(forkedAtts.single.name, 'early.txt');
    expect(forkedAtts.single.localPath, isNot(earlyAtt.localPath));
    expect(
      await File(forkedAtts.single.localPath).readAsString(),
      'early-content',
    );
    final docPart = forkedThread.branch.first.parts
        .whereType<DocumentPart>()
        .single;
    expect(docPart.attachmentId, forkedAtts.single.id);

    // 原会话数据完全不变。
    final origAfter = (await repository.getThread(source.id))!;
    expect(origAfter.messages, hasLength(5));
    expect(origAfter.currentMessageId, 'a2');

    // Fork 后的新会话立即被 FTS5 索引，且不包含第二轮关键词。
    final alphaHits = await repository.searchConversations('AlphaUnique');
    expect(
      alphaHits.map((h) => h.conversation.id),
      containsAll([source.id, forked.id]),
    );
    final betaHits = await repository.searchConversations('BetaOnly');
    expect(betaHits.map((h) => h.conversation.id), [source.id]);

    // 再次从新会话 Fork，编号自动递增为（分支 2）而非（分支 1）（分支 1）。
    final forkedAgain = await repository.forkConversation(
      forked.id,
      untilMessageId: forkedThread.branch.last.id,
    );
    expect(forkedAgain.title, '架构讨论（分支 2）');
  });

  test('多轮工具调用 + 子代理 Fork 完整保留关联运行、工具记录与非摘要请求，并拒绝未闭合工具调用', () async {
    final source = await repository.createConversation(title: '工具排查');
    final t0 = DateTime(2026, 12, 8, 12);

    await repository.appendMessage(
      ChatMessage(
        id: 'u1',
        conversationId: source.id,
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '检查代码库')],
        createdAt: t0,
      ),
    );
    await repository.appendMessage(
      ChatMessage(
        id: 'a1-call',
        conversationId: source.id,
        parentId: 'u1',
        runId: 'run-1',
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        parts: const [ToolCallPart(toolCallId: 'tc-delegate')],
        createdAt: t0.add(const Duration(seconds: 1)),
      ),
    );
    await repository.appendMessage(
      ChatMessage(
        id: 't1-res',
        conversationId: source.id,
        parentId: 'a1-call',
        runId: 'run-1',
        role: ChatRole.tool,
        status: MessageStatus.completed,
        parts: const [ToolResultPart(toolCallId: 'tc-delegate')],
        createdAt: t0.add(const Duration(seconds: 2)),
      ),
    );
    await repository.appendMessage(
      ChatMessage(
        id: 'a1-final',
        conversationId: source.id,
        parentId: 't1-res',
        runId: 'run-1',
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '排查完成')],
        createdAt: t0.add(const Duration(seconds: 3)),
      ),
    );

    await runs.create(
      AgentRun(
        id: 'run-1',
        conversationId: source.id,
        inputMessageId: 'u1',
        currentMessageId: 'a1-final',
        status: RunStatus.completed,
        configuration: sampleConfig(),
        createdAt: t0,
      ),
    );
    await calls.create(
      ToolCallRecord(
        id: 'tc-delegate',
        runId: 'run-1',
        assistantMessageId: 'a1-call',
        toolName: 'delegate_task',
        arguments: const {'task': 'scan'},
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.allow,
        status: ToolCallStatus.succeeded,
        result: '{"status":"completed"}',
        createdAt: t0.add(const Duration(seconds: 1)),
      ),
    );
    await runs.create(
      AgentRun(
        id: 'run-child',
        conversationId: source.id,
        inputMessageId: 'subagent/run-child/input',
        parentRunId: 'run-1',
        agentId: 'explore',
        parentToolCallId: 'tc-delegate',
        status: RunStatus.completed,
        configuration: sampleConfig(),
        createdAt: t0.add(const Duration(seconds: 1)),
      ),
    );
    await calls.create(
      ToolCallRecord(
        id: 'tc-child',
        runId: 'run-child',
        assistantMessageId: 'subagent/run-child/turn/1',
        toolName: 'read_file',
        arguments: const {'path': 'README.md'},
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.allow,
        status: ToolCallStatus.succeeded,
        result: 'ok',
        createdAt: t0.add(const Duration(seconds: 1)),
      ),
    );
    await requests.prepare(
      ModelRequestRecord(
        id: 'req-chat',
        conversationId: source.id,
        runId: 'run-1',
        purpose: ModelRequestPurpose.chat,
        profileId: 'p1',
        protocol: 'openaiCompletions',
        requestedModelId: 'gpt-4.1-mini',
        assistantMessageId: 'a1-final',
        status: ModelRequestStatus.completed,
        createdAt: t0.add(const Duration(seconds: 1)),
      ),
    );
    await requests.prepare(
      ModelRequestRecord(
        id: 'req-summary',
        conversationId: source.id,
        runId: 'run-1',
        purpose: ModelRequestPurpose.contextSummary,
        profileId: 'p1',
        protocol: 'openaiCompletions',
        requestedModelId: 'gpt-4.1-mini',
        status: ModelRequestStatus.completed,
        createdAt: t0.add(const Duration(seconds: 4)),
      ),
    );

    // 尝试截断在半截工具调用处（a1-call，尚未闭合 t1-res）必须拒绝。
    await expectLater(
      repository.forkConversation(source.id, untilMessageId: 'a1-call'),
      throwsA(isA<OperationFailure>()),
    );
    // 尝试从用户消息 Fork 必须拒绝。
    await expectLater(
      repository.forkConversation(source.id, untilMessageId: 'u1'),
      throwsA(isA<OperationFailure>()),
    );

    // 截断在完整尾消息 a1-final 处成功，并完整拷贝父子 run、工具调用，跳过 summary 请求。
    final forked = await repository.forkConversation(
      source.id,
      untilMessageId: 'a1-final',
    );
    final forkedRuns = await runs.listByConversation(forked.id);
    expect(forkedRuns, hasLength(2));
    final copiedParent = forkedRuns.singleWhere((r) => !r.isChildRun);
    final copiedChild = forkedRuns.singleWhere((r) => r.isChildRun);
    expect(copiedChild.parentRunId, copiedParent.id);
    expect(copiedChild.parentToolCallId, isNotNull);
    expect(copiedChild.parentToolCallId, isNot('tc-delegate'));

    final copiedChildCalls = await calls.getByRun(copiedChild.id);
    expect(copiedChildCalls, hasLength(1));
    expect(copiedChildCalls.single.toolName, 'read_file');

    final copiedRequests = await (db.select(
      db.modelRequests,
    )..where((t) => t.conversationId.equals(forked.id))).get();
    expect(copiedRequests, hasLength(1));
    expect(copiedRequests.single.purpose, ModelRequestPurpose.chat.name);
  });

  test('运行中会话拒绝 Fork；项目内会话 Fork 保留项目归属并复用项目工作区', () async {
    final projectRepo = ProjectRepository(db, workspaces);
    final project = await projectRepo.create('核心工程');

    final conv = await repository.createProjectConversation(
      project.id,
      title: '项目对话',
    );
    await repository.appendMessage(
      ChatMessage(
        id: 'pu1',
        conversationId: conv.id,
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '项目提问')],
        createdAt: DateTime(2026, 12, 8, 10),
      ),
    );
    await repository.appendMessage(
      ChatMessage(
        id: 'pa1',
        conversationId: conv.id,
        parentId: 'pu1',
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '项目回答')],
        createdAt: DateTime(2026, 12, 8, 10, 1),
      ),
    );

    // 挂入活跃运行后拒绝 Fork。
    await runs.create(
      AgentRun(
        id: 'run-active',
        conversationId: conv.id,
        inputMessageId: 'pu1',
        status: RunStatus.running,
        configuration: sampleConfig(),
        createdAt: DateTime(2026, 12, 8, 10),
      ),
    );
    await expectLater(
      repository.forkConversation(conv.id, untilMessageId: 'pa1'),
      throwsA(isA<OperationFailure>()),
    );

    await runs.finish(
      'run-active',
      status: RunStatus.completed,
      finishReason: RunFinishReason.completed,
    );

    final forked = await repository.forkConversation(
      conv.id,
      untilMessageId: 'pa1',
    );
    expect(forked.projectId, project.id);
    expect(forked.workspaceId, project.workspaceId);
    expect(forked.title, '项目对话（分支 1）');
  });
}
