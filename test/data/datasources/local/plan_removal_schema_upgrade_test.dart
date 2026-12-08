import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/database_key.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/permission_mode.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/repositories/agent_run_repository.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/tool_call_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:sqlite3/sqlite3.dart' as raw;

const _key = '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

void main() {
  for (final background in [false, true]) {
    test('schema 16 → 17 移除计划模式与计划表，保留业务记录并按原执行档恢复会话 ($background)', () async {
      final directory = Directory.systemTemp.createTempSync(
        'phase_plan_removal_upgrade',
      );
      addTearDown(() => directory.deleteSync(recursive: true));
      final path = '${directory.path}/phase.sqlite';

      var db = openAppDatabase(path: path, hexKey: _key, background: false);
      final conversations = ConversationRepository(
        db,
        workspaces: WorkspaceRepository(db, directory),
      );
      final planFullConv = await conversations.createConversation(
        title: '计划-回放行',
      );
      final planBasicConv = await conversations.createConversation(
        title: '计划-回审批',
      );
      final runs = AgentRunRepository(db);
      const baseConfig = RunConfiguration(
        connection: RunConnection(
          profileId: 'p',
          protocol: 'openaiCompletions',
          baseUrl: 'https://example.com',
          requiresKey: false,
        ),
        modelSelection: ModelSelection(profileId: 'p', modelId: 'm'),
        systemPrompt: 'preserved',
      );
      await runs.create(
        AgentRun(
          id: 'completed-plan-run',
          conversationId: planFullConv.id,
          inputMessageId: 'input-1',
          createdAt: DateTime(2026),
          status: RunStatus.completed,
          finishReason: RunFinishReason.completed,
          configuration: baseConfig,
        ),
      );
      await runs.create(
        AgentRun(
          id: 'unfinished-plan-run',
          conversationId: planBasicConv.id,
          inputMessageId: 'input-2',
          createdAt: DateTime(2026),
          status: RunStatus.running,
          configuration: baseConfig,
        ),
      );
      await ToolCallRepository(db).create(
        ToolCallRecord(
          id: 'pending-plan-call',
          runId: 'unfinished-plan-run',
          assistantMessageId: 'msg-2',
          toolName: 'submit_plan',
          arguments: const {
            'title': '旧计划',
            'steps': ['步骤 1'],
          },
          channel: ExecutionChannel.app,
          defaultPolicy: ToolPolicy.allow,
          status: ToolCallStatus.prepared,
          createdAt: DateTime(2026),
        ),
      );
      await db.close();

      // 重建 schema 16 的计划表、last_execution_mode 列与 plan 运行记录。
      final fixture = raw.sqlite3.open(path)..execute(sqliteKeyPragma(_key));
      fixture.execute(
        "ALTER TABLE conversations ADD COLUMN last_execution_mode TEXT NOT NULL DEFAULT 'basic'",
      );
      fixture.execute(
        'CREATE TABLE agent_plans ('
        'id TEXT NOT NULL, revision INTEGER NOT NULL, '
        'conversation_id TEXT NOT NULL REFERENCES conversations (id) ON DELETE CASCADE, '
        'source_run_id TEXT NOT NULL, source_message_id TEXT NOT NULL, '
        'title TEXT NOT NULL, steps_json TEXT NOT NULL, status TEXT NOT NULL, '
        'execution_run_id TEXT NULL, created_at INTEGER NOT NULL, '
        'PRIMARY KEY (id, revision))',
      );
      fixture.execute(
        'CREATE INDEX idx_plans_conversation ON agent_plans (conversation_id, created_at DESC)',
      );
      fixture.execute(
        "UPDATE conversations SET permission_mode = 'plan', last_execution_mode = 'fullAccess' WHERE id = ?",
        [planFullConv.id],
      );
      fixture.execute(
        "UPDATE conversations SET permission_mode = 'plan', last_execution_mode = 'basic' WHERE id = ?",
        [planBasicConv.id],
      );
      final planJson = jsonEncode({
        ...baseConfig.toJson(),
        'mode': 'plan',
        'planExecutionMode': 'fullAccess',
      });
      fixture.execute(
        'UPDATE agent_runs SET configuration_json = ? WHERE id IN (?, ?)',
        [planJson, 'completed-plan-run', 'unfinished-plan-run'],
      );
      fixture.execute(
        "INSERT INTO agent_plans VALUES ('p1', 1, ?, 'completed-plan-run', 'msg-1', '旧计划', '[\"步骤\"]', 'draft', NULL, 1700000000)",
        [planFullConv.id],
      );
      fixture.execute('PRAGMA user_version = 16');
      fixture.close();

      for (var reopen = 0; reopen < 2; reopen++) {
        db = openAppDatabase(path: path, hexKey: _key, background: background);
        try {
          expect(
            (await db.customSelect('PRAGMA user_version').getSingle())
                .data
                .values
                .single,
            db.schemaVersion,
          );
          final tables = {
            for (final row
                in await db
                    .customSelect(
                      "SELECT name FROM sqlite_master WHERE type = 'table'",
                    )
                    .get())
              row.read<String>('name'),
          };
          expect(tables, isNot(contains('agent_plans')));
          final convCols = {
            for (final row
                in await db
                    .customSelect('PRAGMA table_info("conversations")')
                    .get())
              row.read<String>('name'),
          };
          expect(convCols, isNot(contains('last_execution_mode')));

          final repo = ConversationRepository(
            db,
            workspaces: WorkspaceRepository(db, directory),
          );
          expect(
            (await repo.getThread(planFullConv.id))!
                .conversation
                .permissions
                .mode,
            PermissionMode.fullAccess,
          );
          expect(
            (await repo.getThread(planBasicConv.id))!
                .conversation
                .permissions
                .mode,
            PermissionMode.basic,
          );

          final runRepo = AgentRunRepository(db);
          final completed = (await runRepo.getById('completed-plan-run'))!;
          expect(completed.status, RunStatus.completed);
          expect(completed.configuration.mode, PermissionMode.basic);

          final unfinished = (await runRepo.getById('unfinished-plan-run'))!;
          expect(unfinished.status, RunStatus.stopped);
          expect(unfinished.finishReason, RunFinishReason.cancelled);

          final call = await ToolCallRepository(db)
              .getById('pending-plan-call');
          expect(call.status, ToolCallStatus.cancelled);

          expect(
            (await db.customSelect('PRAGMA quick_check').getSingle())
                .data
                .values
                .single,
            'ok',
          );
          expect(
            await db.customSelect('PRAGMA foreign_key_check').get(),
            isEmpty,
          );
        } finally {
          await db.close();
        }
      }
    });
  }
}
