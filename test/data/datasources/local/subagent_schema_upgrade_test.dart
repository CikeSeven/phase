import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/attachment_storage.dart';
import 'package:phase/data/datasources/local/database_key.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/repositories/agent_run_repository.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/tool_call_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite3;

void main() {
  const dbKey =
      '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('phase_subagent_schema_');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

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

  for (final background in [true, false]) {
    test(
      'Drift v19 升级至 v20 补齐子运行列与索引并保留既有数据 (background=$background)',
      () async {
        final dbPath = p.join(tempDir.path, 'legacy_v19_$background.sqlite');

        // 先以当前完整结构建库并写入一条父运行，再回退 agent_runs 表到真实 v19 结构。
        final seedDb = openAppDatabase(
          path: dbPath,
          hexKey: dbKey,
          background: false,
        );
        final convRepo = ConversationRepository(
          seedDb,
          workspaces: WorkspaceRepository(seedDb, tempDir),
          attachments: AttachmentStorage(
            Directory(p.join(tempDir.path, 'att_seed_$background')),
          ),
        );
        final seedRuns = AgentRunRepository(seedDb);
        final conv = await convRepo.createConversation(title: '旧会话');
        await convRepo.appendMessage(
          ChatMessage(
            id: 'msg-1',
            conversationId: conv.id,
            role: ChatRole.user,
            status: MessageStatus.completed,
            parts: const [TextPart(text: '旧消息')],
            createdAt: DateTime(2026, 12, 8),
          ),
        );
        await seedRuns.create(
          AgentRun(
            id: 'run-legacy',
            conversationId: conv.id,
            inputMessageId: 'msg-1',
            status: RunStatus.completed,
            configuration: sampleConfig(),
            createdAt: DateTime(2026, 12, 8),
          ),
        );
        await seedDb.close();

        final raw = sqlite3.sqlite3.open(dbPath)
          ..execute(sqliteKeyPragma(dbKey));
        raw.execute('PRAGMA foreign_keys = OFF;');
        raw.execute('''
        CREATE TABLE agent_runs_v19 (
          id TEXT NOT NULL PRIMARY KEY,
          conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
          assistant_id TEXT,
          input_message_id TEXT NOT NULL,
          current_message_id TEXT,
          active_tool_call_id TEXT,
          configuration_json TEXT NOT NULL,
          status TEXT NOT NULL,
          finish_reason TEXT,
          turn_count INTEGER NOT NULL DEFAULT 0,
          model_attempt_count INTEGER NOT NULL DEFAULT 0,
          max_turns INTEGER NOT NULL,
          created_at INTEGER NOT NULL,
          finished_at INTEGER
        );
      ''');
        raw.execute('''
        INSERT INTO agent_runs_v19 (
          id, conversation_id, assistant_id, input_message_id, current_message_id,
          active_tool_call_id, configuration_json, status, finish_reason,
          turn_count, model_attempt_count, max_turns, created_at, finished_at
        )
        SELECT id, conversation_id, assistant_id, input_message_id, current_message_id,
               active_tool_call_id, configuration_json, status, finish_reason,
               turn_count, model_attempt_count, max_turns, created_at, finished_at
        FROM agent_runs;
      ''');
        raw.execute('DROP TABLE agent_runs;');
        raw.execute('ALTER TABLE agent_runs_v19 RENAME TO agent_runs;');
        raw.execute('DROP INDEX IF EXISTS idx_agent_runs_parent;');
        raw.execute('DROP INDEX IF EXISTS idx_agent_runs_parent_call;');
        raw.execute('PRAGMA user_version = 19;');
        raw.close();

        final db = openAppDatabase(
          path: dbPath,
          hexKey: dbKey,
          background: background,
        );
        addTearDown(db.close);

        final runRepo = AgentRunRepository(db);
        final legacy = await runRepo.getById('run-legacy');
        expect(legacy, isNotNull);
        expect(legacy!.parentRunId, isNull);
        expect(legacy.agentId, isNull);
        expect(legacy.parentToolCallId, isNull);

        expect(
          (await db.customSelect('PRAGMA user_version').getSingle()).read<int>(
            'user_version',
          ),
          db.schemaVersion,
        );

        // 写入 v20 子运行记录并验证查询与索引生效。
        await runRepo.create(
          AgentRun(
            id: 'run-child',
            conversationId: conv.id,
            inputMessageId: 'subagent/run-child/input',
            parentRunId: 'run-legacy',
            agentId: 'explore',
            parentToolCallId: 'tc-delegate-1',
            configuration: sampleConfig(),
            createdAt: DateTime(2026, 12, 8, 12),
          ),
        );
        final children = await runRepo.listChildren('run-legacy');
        expect(children.map((r) => r.id), ['run-child']);
        expect(children.single.isChildRun, isTrue);
        expect(children.single.agentId, 'explore');
        expect(children.single.parentToolCallId, 'tc-delegate-1');
      },
    );
  }

  test('recover 自动收口未完成子运行且不暴露于顶层中断恢复列表；stopRecovered 级联收口子运行', () async {
    final db = openAppDatabase(
      path: p.join(tempDir.path, 'recover.sqlite'),
      hexKey: dbKey,
    );
    addTearDown(db.close);

    final convRepo = ConversationRepository(
      db,
      workspaces: WorkspaceRepository(db, tempDir),
      attachments: AttachmentStorage(Directory(p.join(tempDir.path, 'att'))),
    );
    final runRepo = AgentRunRepository(db);

    final conv = await convRepo.createConversation(title: '带子任务的会话');
    await convRepo.appendMessage(
      ChatMessage(
        id: 'msg-user',
        conversationId: conv.id,
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '帮我分析项目')],
        createdAt: DateTime(2026, 12, 8, 10),
      ),
    );

    final parent = AgentRun(
      id: 'run-parent',
      conversationId: conv.id,
      inputMessageId: 'msg-user',
      status: RunStatus.running,
      configuration: sampleConfig(),
      createdAt: DateTime(2026, 12, 8, 10),
    );
    final child = AgentRun(
      id: 'run-child',
      conversationId: conv.id,
      inputMessageId: 'subagent/run-child/input',
      parentRunId: 'run-parent',
      agentId: 'explore',
      parentToolCallId: 'tc-parent-1',
      status: RunStatus.running,
      configuration: sampleConfig(),
      createdAt: DateTime(2026, 12, 8, 10, 1),
    );
    await runRepo.create(parent);
    await runRepo.create(child);

    final recovered = await runRepo.recover();
    // 顶层恢复列表只包含父运行，不把子运行误列为独立可恢复会话任务。
    expect(recovered.map((r) => r.run.id), ['run-parent']);

    final settledChild = await runRepo.getById('run-child');
    expect(settledChild?.status, RunStatus.stopped);
    expect(settledChild?.finishReason, RunFinishReason.cancelled);

    // 再新增一个活跃子运行验证 stopRecovered 级联停止。
    await runRepo.create(
      AgentRun(
        id: 'run-child-2',
        conversationId: conv.id,
        inputMessageId: 'subagent/run-child-2/input',
        parentRunId: 'run-parent',
        agentId: 'worker',
        parentToolCallId: 'tc-parent-2',
        status: RunStatus.running,
        configuration: sampleConfig(),
        createdAt: DateTime(2026, 12, 8, 10, 2),
      ),
    );
    await runRepo.stopRecovered('run-parent');
    expect((await runRepo.getById('run-parent'))?.status, RunStatus.stopped);
    expect((await runRepo.getById('run-child-2'))?.status, RunStatus.stopped);
  });

  test('duplicateConversation 正确复制含子运行与合成工具调用记录的会话', () async {
    final db = openAppDatabase(
      path: p.join(tempDir.path, 'dup.sqlite'),
      hexKey: dbKey,
    );
    addTearDown(db.close);

    final convRepo = ConversationRepository(
      db,
      workspaces: WorkspaceRepository(db, tempDir),
      attachments: AttachmentStorage(Directory(p.join(tempDir.path, 'att2'))),
    );
    final runRepo = AgentRunRepository(db);
    final callRepo = ToolCallRepository(db);

    final conv = await convRepo.createConversation(title: '原始会话');
    await convRepo.appendMessage(
      ChatMessage(
        id: 'u1',
        conversationId: conv.id,
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '委派子任务')],
        createdAt: DateTime(2026, 12, 8, 10),
      ),
    );
    await convRepo.appendMessage(
      ChatMessage(
        id: 'a1',
        conversationId: conv.id,
        parentId: 'u1',
        runId: 'run-p',
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        parts: const [ToolCallPart(toolCallId: 'tc-delegate')],
        createdAt: DateTime(2026, 12, 8, 10, 1),
      ),
    );

    await runRepo.create(
      AgentRun(
        id: 'run-p',
        conversationId: conv.id,
        inputMessageId: 'u1',
        currentMessageId: 'a1',
        status: RunStatus.completed,
        configuration: sampleConfig(),
        createdAt: DateTime(2026, 12, 8, 10),
      ),
    );
    await callRepo.create(
      ToolCallRecord(
        id: 'tc-delegate',
        runId: 'run-p',
        assistantMessageId: 'a1',
        toolName: 'delegate_task',
        arguments: const {'description': '调研', 'task': '检查目录'},
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.allow,
        status: ToolCallStatus.succeeded,
        result: '{"status":"completed","summary":"ok"}',
        createdAt: DateTime(2026, 12, 8, 10, 1),
      ),
    );

    await runRepo.create(
      AgentRun(
        id: 'run-c',
        conversationId: conv.id,
        inputMessageId: 'subagent/run-c/input',
        parentRunId: 'run-p',
        agentId: 'explore',
        parentToolCallId: 'tc-delegate',
        status: RunStatus.completed,
        configuration: sampleConfig(),
        createdAt: DateTime(2026, 12, 8, 10, 1),
      ),
    );
    await callRepo.create(
      ToolCallRecord(
        id: 'tc-child-read',
        runId: 'run-c',
        assistantMessageId: 'subagent/run-c/turn/1',
        toolName: 'read_file',
        arguments: const {'path': 'pubspec.yaml'},
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.allow,
        status: ToolCallStatus.succeeded,
        result: 'name: phase',
        createdAt: DateTime(2026, 12, 8, 10, 1),
      ),
    );

    final copied = await convRepo.duplicateConversation(conv.id);
    final copiedRuns = await runRepo.listByConversation(copied.id);
    expect(copiedRuns.length, 2);

    final copiedParent = copiedRuns.firstWhere((r) => !r.isChildRun);
    final copiedChild = copiedRuns.firstWhere((r) => r.isChildRun);
    expect(copiedParent.id, isNot('run-p'));
    expect(copiedChild.id, isNot('run-c'));
    expect(copiedChild.parentRunId, copiedParent.id);
    expect(copiedChild.agentId, 'explore');
    expect(copiedChild.parentToolCallId, isNot('tc-delegate'));
    expect(copiedChild.parentToolCallId, isNotNull);

    final copiedChildCalls = await callRepo.getByRun(copiedChild.id);
    expect(copiedChildCalls.length, 1);
    expect(copiedChildCalls.single.toolName, 'read_file');
  });
}
