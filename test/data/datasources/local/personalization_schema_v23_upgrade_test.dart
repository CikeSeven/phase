import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/database_key.dart';
import 'package:phase/data/models/assistant.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/memory_entry.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/personalization.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/memory_repository.dart';
import 'package:phase/data/repositories/personalization_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:sqlite3/sqlite3.dart' as raw;

const _hexKey =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

void main() {
  for (final background in [false, true]) {
    test(
      'schema 23 → 24 加密迁移保留生成式 UI 与老助手记忆边界、回填旧记忆与中文 FTS5 且重复打开幂等 ($background)',
      () async {
        final dir = Directory.systemTemp.createTempSync(
          'phase_v24_upgrade_${background ? 'bg' : 'fg'}',
        );
        addTearDown(() => dir.deleteSync(recursive: true));
        final path = '${dir.path}/phase.sqlite';

        // 1. 先创建最新库写入种子，再降级成真实 v22 结构以模拟老版本用户加密库。
        var db = openAppDatabase(
          path: path,
          hexKey: _hexKey,
          background: false,
        );
        final assistants = AssistantRepository(db);
        final now = DateTime(2026, 6, 1);
        await assistants.save(
          Assistant(
            id: 'a-disabled',
            name: '关闭记忆助手',
            systemPrompt: 'prompt-1',
            memoryScope: MemoryScope.disabled,
            createdAt: now,
          ),
        );
        await assistants.save(
          Assistant(
            id: 'a-private',
            name: '私有记忆助手',
            systemPrompt: 'prompt-2',
            memoryScope: MemoryScope.assistant,
            createdAt: now,
          ),
        );
        await assistants.save(
          Assistant(
            id: 'a-shared',
            name: '共享记忆助手',
            systemPrompt: 'prompt-3',
            memoryScope: MemoryScope.assistantAndGlobal,
            createdAt: now,
          ),
        );
        final memories = MemoryRepository(db);
        final legacyGlobal = await memories.add(content: '老版本全局偏好：回答附带架构决策理由');
        final legacyAssistant = await memories.add(
          assistantId: 'a-private',
          scopeType: MemoryScopeType.assistant,
          ownerId: 'a-private',
          content: '老版本私有记忆：数据库使用加密 SQLite',
        );
        await db.close();

        // 2. 用原始 SQLCipher 连接将表结构回退到真实 v23（含生成式 UI 状态表与助手开关，不含 v24 个性化结构）。
        final fixture = raw.sqlite3.open(path)
          ..execute(sqliteKeyPragma(_hexKey));
        try {
          fixture.execute('PRAGMA foreign_keys = OFF');
          for (final table in [
            'memory_search_fts',
            'personalization_configs',
            'memory_summaries',
            'memory_suppressions',
            'memory_change_logs',
            'memory_consolidation_checkpoints',
            'memory_consolidation_jobs',
          ]) {
            fixture.execute('DROP TABLE IF EXISTS $table');
          }
          fixture.execute(
            'CREATE TABLE assistants_v23 ('
            'id TEXT NOT NULL PRIMARY KEY, '
            'name TEXT NOT NULL, '
            'system_prompt TEXT NOT NULL DEFAULT \'\', '
            'default_selection_json TEXT NULL, '
            'mcp_server_ids_json TEXT NOT NULL DEFAULT \'[]\', '
            'memory_scope TEXT NOT NULL DEFAULT \'disabled\', '
            'skill_ids_json TEXT NOT NULL DEFAULT \'[]\', '
            'generative_ui_enabled INTEGER NOT NULL DEFAULT 1, '
            'created_at INTEGER NOT NULL)',
          );
          fixture.execute(
            'INSERT INTO assistants_v23 '
            'SELECT id, name, system_prompt, default_selection_json, '
            'mcp_server_ids_json, memory_scope, skill_ids_json, '
            'generative_ui_enabled, created_at '
            'FROM assistants',
          );
          fixture.execute('DROP TABLE assistants');
          fixture.execute('ALTER TABLE assistants_v23 RENAME TO assistants');

          fixture.execute(
            'CREATE TABLE memory_entries_v22 ('
            'id TEXT NOT NULL PRIMARY KEY, '
            'assistant_id TEXT NULL, '
            'content TEXT NOT NULL, '
            'source_message_id TEXT NULL, '
            'source_run_id TEXT NULL, '
            'enabled INTEGER NOT NULL DEFAULT 1, '
            'created_at INTEGER NOT NULL, '
            'updated_at INTEGER NOT NULL)',
          );
          fixture.execute(
            'INSERT INTO memory_entries_v22 '
            'SELECT id, assistant_id, content, source_message_id, '
            'source_run_id, enabled, created_at, updated_at '
            'FROM memory_entries',
          );
          fixture.execute('DROP TABLE memory_entries');
          fixture.execute(
            'ALTER TABLE memory_entries_v22 RENAME TO memory_entries',
          );

          fixture.execute(
            'CREATE TABLE conversations_v22 ('
            'project_id TEXT NULL, '
            'workspace_id TEXT NULL, '
            'working_directory TEXT NULL, '
            'id TEXT NOT NULL PRIMARY KEY, '
            'assistant_id TEXT NULL, '
            'title TEXT NOT NULL, '
            'current_message_id TEXT NULL, '
            'selection_json TEXT NULL, '
            'permission_mode TEXT NOT NULL DEFAULT \'basic\', '
            'pinned INTEGER NOT NULL DEFAULT 0, '
            'created_at INTEGER NOT NULL, '
            'updated_at INTEGER NOT NULL)',
          );
          fixture.execute(
            'INSERT INTO conversations_v22 '
            'SELECT project_id, workspace_id, working_directory, id, '
            'assistant_id, title, current_message_id, selection_json, '
            'permission_mode, pinned, created_at, updated_at FROM conversations',
          );
          fixture.execute('DROP TABLE conversations');
          fixture.execute(
            'ALTER TABLE conversations_v22 RENAME TO conversations',
          );

          fixture.execute(
            'CREATE TABLE projects_v22 ('
            'id TEXT NOT NULL PRIMARY KEY, '
            'name TEXT NOT NULL, '
            'workspace_id TEXT NOT NULL UNIQUE, '
            'created_at INTEGER NOT NULL)',
          );
          fixture.execute(
            'INSERT INTO projects_v22 '
            'SELECT id, name, workspace_id, created_at FROM projects',
          );
          fixture.execute('DROP TABLE projects');
          fixture.execute('ALTER TABLE projects_v22 RENAME TO projects');

          fixture.execute('PRAGMA user_version = 23');
          fixture.execute('PRAGMA foreign_keys = ON');
        } finally {
          fixture.close();
        }

        // 3. 重新通过 AppDatabase 打开并触发 v23 → v24 迁移。
        db = openAppDatabase(
          path: path,
          hexKey: _hexKey,
          background: background,
        );
        final upgradedAssistants = AssistantRepository(db);
        final upgradedMemories = MemoryRepository(db);
        final upgradedPersonalization = PersonalizationRepository(db);

        final global = await upgradedPersonalization.load();
        final aDisabled = (await upgradedAssistants.getById('a-disabled'))!;
        final aPrivate = (await upgradedAssistants.getById('a-private'))!;
        final aShared = (await upgradedAssistants.getById('a-shared'))!;

        // 确认旧助手权限边界完整保留且未被默认放大。
        final pDisabled = resolveEffectiveContextPolicy(
          global: global,
          assistantPolicy: aDisabled.contextPolicy,
          legacyAssistantMemoryScope: aDisabled.memoryScope,
        );
        expect(pDisabled.memoryReadScope, MemoryAccessScope.none);
        expect(pDisabled.memoryWriteScope, MemoryAccessScope.none);
        expect(pDisabled.proactiveInjectionEnabled, isFalse);

        final pPrivate = resolveEffectiveContextPolicy(
          global: global,
          assistantPolicy: aPrivate.contextPolicy,
          legacyAssistantMemoryScope: aPrivate.memoryScope,
        );
        expect(pPrivate.memoryReadScope, MemoryAccessScope.assistantOnly);
        expect(pPrivate.memoryWriteScope, MemoryAccessScope.assistantOnly);

        final pShared = resolveEffectiveContextPolicy(
          global: global,
          assistantPolicy: aShared.contextPolicy,
          legacyAssistantMemoryScope: aShared.memoryScope,
        );
        expect(pShared.memoryReadScope, MemoryAccessScope.assistantAndGlobal);
        expect(pShared.memoryWriteScope, MemoryAccessScope.assistantAndGlobal);

        // 确认旧记忆已完成字段回填，且中文 FTS5 可直接命中。
        final reloadedGlobal = (await upgradedMemories.getById(
          legacyGlobal.id,
        ))!;
        expect(reloadedGlobal.scopeType, MemoryScopeType.global);
        expect(reloadedGlobal.ownerId, isNull);
        expect(reloadedGlobal.revision, 1);

        final reloadedPrivate = (await upgradedMemories.getById(
          legacyAssistant.id,
        ))!;
        expect(reloadedPrivate.scopeType, MemoryScopeType.assistant);
        expect(reloadedPrivate.ownerId, 'a-private');

        final ftsHits = await upgradedMemories.searchScored(
          '架构决策',
          scope: MemoryAccessScope.assistantProjectAndGlobal,
          assistantId: 'a-private',
        );
        expect(ftsHits.map((h) => h.entry.id), contains(legacyGlobal.id));
        expect(ftsHits.first.matchedByFts, isTrue);

        // 验证新表存在、生成式 UI 表保留且 user_version 与当前 schemaVersion 一致。
        final versionRow = await db
            .customSelect('PRAGMA user_version')
            .getSingle();
        expect(versionRow.read<int>('user_version'), db.schemaVersion);
        expect(db.schemaVersion, greaterThanOrEqualTo(24));
        expect(aPrivate.generativeUiEnabled, isTrue);

        await db.close();

        // 4. 二次打开应完全幂等。
        db = openAppDatabase(
          path: path,
          hexKey: _hexKey,
          background: background,
        );
        final allAfterReopen = await MemoryRepository(db).listAll();
        expect(allAfterReopen.length, 2);
        await db.close();
      },
    );
  }

  for (final fromVersion in [10, 11]) {
    test('schema $fromVersion → 24 含会话与工作区数据的旧库可直接升级且保留全部业务记录', () async {
      final dir = Directory.systemTemp.createTempSync(
        'phase_v${fromVersion}_to_v24',
      );
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/phase.sqlite';

      var db = openAppDatabase(path: path, hexKey: _hexKey, background: false);
      final workspaces = WorkspaceRepository(db, dir);
      final conversations = ConversationRepository(db, workspaces: workspaces);
      final conv = await conversations.createConversation(
        title: '旧版本会话-$fromVersion',
      );
      await conversations.appendMessage(
        ChatMessage(
          id: 'm-legacy-$fromVersion',
          conversationId: conv.id,
          role: ChatRole.user,
          status: MessageStatus.completed,
          parts: const [TextPart(text: '保留这条老版本会话消息')],
          createdAt: DateTime(2026, 1, 1),
        ),
      );
      await db.close();

      // 构造真实的 v10/v11 表结构（不含 v12+ 的 kind/project_id/working_directory/ssh_profile_id/is_temporary 等列与新表）。
      final fixture = raw.sqlite3.open(path)..execute(sqliteKeyPragma(_hexKey));
      try {
        fixture.execute('PRAGMA foreign_keys = OFF');
        for (final table in [
          'projects',
          'command_tasks',
          'side_ask_threads',
          'side_ask_messages',
          'ssh_profiles',
          'generated_ui_states',
          'message_search_fts',
          'memory_search_fts',
          'personalization_configs',
          'memory_summaries',
          'memory_suppressions',
          'memory_change_logs',
          'memory_consolidation_checkpoints',
          'memory_consolidation_jobs',
        ]) {
          fixture.execute('DROP TABLE IF EXISTS $table');
        }

        fixture.execute(
          'CREATE TABLE workspaces_v11 ('
          'id TEXT NOT NULL PRIMARY KEY, '
          'name TEXT NOT NULL, '
          'environment_id TEXT NOT NULL, '
          'deleting INTEGER NOT NULL DEFAULT 0, '
          'created_at INTEGER NOT NULL)',
        );
        fixture.execute(
          'INSERT INTO workspaces_v11 (id, name, environment_id, deleting, created_at) '
          'VALUES (\'ws-legacy\', \'老工作区\', \'ubuntu\', 0, 1700000000)',
        );
        fixture.execute('DROP TABLE workspaces');
        fixture.execute('ALTER TABLE workspaces_v11 RENAME TO workspaces');

        fixture.execute(
          'CREATE TABLE workspace_copies_v11 ('
          'workspace_id TEXT NOT NULL, '
          'environment TEXT NOT NULL DEFAULT \'ubuntu\', '
          'relative_path TEXT NOT NULL, '
          'source_json TEXT NOT NULL, '
          'PRIMARY KEY (workspace_id, relative_path))',
        );
        fixture.execute('DROP TABLE workspace_copies');
        fixture.execute(
          'ALTER TABLE workspace_copies_v11 RENAME TO workspace_copies',
        );

        fixture.execute(
          'CREATE TABLE conversations_v11 ('
          'workspace_id TEXT NULL, '
          'primary_environment TEXT NOT NULL DEFAULT \'ubuntu\', '
          'id TEXT NOT NULL PRIMARY KEY, '
          'assistant_id TEXT NULL, '
          'title TEXT NOT NULL, '
          'current_message_id TEXT NULL, '
          'selection_json TEXT NULL, '
          'permission_mode TEXT NOT NULL DEFAULT \'basic\', '
          'pinned INTEGER NOT NULL DEFAULT 0, '
          'created_at INTEGER NOT NULL, '
          'updated_at INTEGER NOT NULL)',
        );
        fixture.execute(
          'INSERT INTO conversations_v11 '
          '(workspace_id, primary_environment, id, assistant_id, title, '
          'current_message_id, selection_json, permission_mode, pinned, created_at, updated_at) '
          'SELECT \'ws-legacy\', \'ubuntu\', id, assistant_id, title, '
          'current_message_id, selection_json, permission_mode, pinned, created_at, updated_at '
          'FROM conversations',
        );
        fixture.execute('DROP TABLE conversations');
        fixture.execute(
          'ALTER TABLE conversations_v11 RENAME TO conversations',
        );

        fixture.execute(
          'CREATE TABLE attachments_v11 ('
          'id TEXT NOT NULL PRIMARY KEY, '
          'conversation_id TEXT NULL, '
          'kind TEXT NOT NULL, '
          'name TEXT NOT NULL, '
          'mime_type TEXT NOT NULL, '
          'size INTEGER NOT NULL, '
          'local_path TEXT NOT NULL, '
          'sha256 TEXT NULL, '
          'extracted_text_path TEXT NULL, '
          'extraction_error TEXT NULL, '
          'width INTEGER NULL, '
          'height INTEGER NULL, '
          'created_at INTEGER NOT NULL)',
        );
        fixture.execute('DROP TABLE attachments');
        fixture.execute('ALTER TABLE attachments_v11 RENAME TO attachments');

        fixture.execute('DROP INDEX IF EXISTS idx_agent_runs_parent');
        fixture.execute('DROP INDEX IF EXISTS idx_agent_runs_parent_call');
        fixture.execute('DROP INDEX IF EXISTS idx_workspaces_ssh_profile');
        fixture.execute('DROP INDEX IF EXISTS idx_conversations_project');
        fixture.execute('DROP INDEX IF EXISTS idx_attachments_project');
        fixture.execute('ALTER TABLE tool_calls DROP COLUMN permission_json');
        fixture.execute(
          'ALTER TABLE provider_profiles DROP COLUMN gateway_config_json',
        );
        fixture.execute('ALTER TABLE models DROP COLUMN top_p');
        fixture.execute('ALTER TABLE models DROP COLUMN extra_body_json');
        fixture.execute('ALTER TABLE agent_runs DROP COLUMN parent_run_id');
        fixture.execute('ALTER TABLE agent_runs DROP COLUMN agent_id');
        fixture.execute(
          'ALTER TABLE agent_runs DROP COLUMN parent_tool_call_id',
        );
        fixture.execute('ALTER TABLE mcp_servers DROP COLUMN resources_json');
        fixture.execute(
          'ALTER TABLE mcp_servers DROP COLUMN resource_templates_json',
        );
        fixture.execute('ALTER TABLE mcp_servers DROP COLUMN prompts_json');
        fixture.execute(
          'ALTER TABLE mcp_servers DROP COLUMN capabilities_json',
        );

        final mcpColumn = fromVersion == 10
            ? 'mcp_tool_names_json'
            : 'mcp_server_ids_json';
        fixture.execute(
          'CREATE TABLE assistants_v11 ('
          'id TEXT NOT NULL PRIMARY KEY, '
          'name TEXT NOT NULL, '
          'system_prompt TEXT NOT NULL DEFAULT \'\', '
          'default_selection_json TEXT NULL, '
          '$mcpColumn TEXT NOT NULL DEFAULT \'[]\', '
          'memory_scope TEXT NOT NULL DEFAULT \'disabled\', '
          'skill_ids_json TEXT NOT NULL DEFAULT \'[]\', '
          'created_at INTEGER NOT NULL)',
        );
        fixture.execute('DROP TABLE assistants');
        fixture.execute('ALTER TABLE assistants_v11 RENAME TO assistants');

        fixture.execute(
          'CREATE TABLE memory_entries_v11 ('
          'id TEXT NOT NULL PRIMARY KEY, '
          'assistant_id TEXT NULL, '
          'content TEXT NOT NULL, '
          'source_message_id TEXT NULL, '
          'source_run_id TEXT NULL, '
          'enabled INTEGER NOT NULL DEFAULT 1, '
          'created_at INTEGER NOT NULL, '
          'updated_at INTEGER NOT NULL)',
        );
        fixture.execute('DROP TABLE memory_entries');
        fixture.execute(
          'ALTER TABLE memory_entries_v11 RENAME TO memory_entries',
        );

        fixture.execute('PRAGMA user_version = $fromVersion');
        fixture.execute('PRAGMA foreign_keys = ON');
      } finally {
        fixture.close();
      }

      db = openAppDatabase(path: path, hexKey: _hexKey, background: false);
      try {
        final upgradedConv = (await db.select(db.conversations).get()).single;
        expect(upgradedConv.id, conv.id);
        expect(upgradedConv.title, '旧版本会话-$fromVersion');
        expect(upgradedConv.workspaceId, 'ws-legacy');
        expect(upgradedConv.isTemporary, isFalse);
        expect(upgradedConv.sessionContextPolicyJson, isNull);
        expect(upgradedConv.workingDirectory, isNull);

        final upgradedWs = (await db.select(db.workspaces).get()).single;
        expect(upgradedWs.id, 'ws-legacy');
        expect(upgradedWs.sshProfileId, isNull);

        final msg = (await db.select(db.messages).get()).single;
        expect(msg.id, 'm-legacy-$fromVersion');

        expect(
          (await db.customSelect('PRAGMA user_version').getSingle()).read<int>(
            'user_version',
          ),
          db.schemaVersion,
        );
        expect(
          await db.customSelect('PRAGMA foreign_key_check').get(),
          isEmpty,
        );
        expect(
          (await db.customSelect('PRAGMA quick_check').getSingle())
              .data
              .values
              .single,
          'ok',
        );
      } finally {
        await db.close();
      }
    });
  }
}
