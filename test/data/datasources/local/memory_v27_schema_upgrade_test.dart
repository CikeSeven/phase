import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/conversation_search_fts.dart';
import 'package:phase/data/datasources/local/database_key.dart';
import 'package:phase/data/datasources/local/memory_v27_schema_upgrade.dart';
import 'package:phase/data/models/memory_consolidation.dart';
import 'package:phase/data/models/memory_entry.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/personalization.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/memory_governance.dart';
import 'package:phase/data/repositories/memory_repository.dart';
import 'package:phase/data/repositories/personalization_repository.dart';
import 'package:sqlite3/sqlite3.dart' as raw;

const _hexKey =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

/// 将全新创建的加密库降级为真实 v26 表结构与索引（保留完整 v26 列定义与约束）。
void _downgradeEncryptedDbToV26(String path) {
  final fixture = raw.sqlite3.open(path)..execute(sqliteKeyPragma(_hexKey));
  try {
    fixture.execute('PRAGMA foreign_keys = OFF');
    for (final index in const [
      'uq_memory_summaries_scope_key',
      'idx_memory_change_logs_memory_rev',
      'idx_memory_change_logs_operation',
      'idx_memory_change_logs_batch',
      'idx_messages_was_temporary',
    ]) {
      fixture.execute('DROP INDEX IF EXISTS $index');
    }
    fixture.execute('DROP TABLE IF EXISTS conversation_digests');

    for (final col in const [
      'locked',
      'topic',
      'legacy_profile_field',
      'legacy_confirmation_unknown',
      'embedding_blob',
      'embedding_model_key',
      'embedding_dim',
      'embedding_content_hash',
      'embedding_updated_at',
    ]) {
      fixture.execute('ALTER TABLE memory_entries DROP COLUMN $col');
    }
    for (final col in const [
      'batch_id',
      'operation_id',
      'before_snapshot_json',
      'after_snapshot_json',
      'suppression_id',
      'undo_expires_at',
      'undone_at',
    ]) {
      fixture.execute('ALTER TABLE memory_change_logs DROP COLUMN $col');
    }
    for (final col in const ['scope_key', 'structured_items_json']) {
      fixture.execute('ALTER TABLE memory_summaries DROP COLUMN $col');
    }
    for (final col in const [
      'assistant_visibility_restricted',
      'digest_source_version',
    ]) {
      fixture.execute('ALTER TABLE conversations DROP COLUMN $col');
    }
    fixture.execute('ALTER TABLE messages DROP COLUMN was_temporary');
    fixture.execute(
      'ALTER TABLE queued_chat_messages DROP COLUMN was_temporary',
    );
    fixture.execute('ALTER TABLE model_requests DROP COLUMN timing_json');

    fixture.execute('PRAGMA user_version = 26');
    fixture.execute('PRAGMA foreign_keys = ON');
  } finally {
    fixture.close();
  }
}

Future<Set<String>> _userTables(AppDatabase db) async {
  final rows = await db
      .customSelect(
        "SELECT name FROM sqlite_master WHERE type = 'table' "
        "AND name NOT LIKE 'sqlite_%' "
        "AND name NOT LIKE '%_fts%'",
      )
      .get();
  return {for (final row in rows) row.read<String>('name')};
}

Future<Map<String, ({String type, int notnull, int pk})>> _tableSchema(
  AppDatabase db,
  String table,
) async {
  final rows = await db.customSelect('PRAGMA table_info("$table")').get();
  return {
    for (final row in rows)
      row.read<String>('name'): (
        type: row.read<String>('type').toUpperCase(),
        notnull: row.read<int>('notnull'),
        pk: row.read<int>('pk'),
      ),
  };
}

Future<Set<String>> _namedIndexes(AppDatabase db) async {
  final rows = await db
      .customSelect(
        "SELECT name FROM sqlite_master WHERE type = 'index' "
        "AND name NOT LIKE 'sqlite_autoindex_%'",
      )
      .get();
  return {for (final row in rows) row.read<String>('name')};
}

/// 在已降级为真实 v26 的加密库中写入单测所需的全局配置与基础业务数据。
Future<void> _createBaseV26Database(
  String path, {
  required Map<String, dynamic> globalConfigJson,
  void Function(raw.Database rawDb, int epochSec)? seedExtraV26,
}) async {
  final bootstrap = openAppDatabase(
    path: path,
    hexKey: _hexKey,
    background: false,
  );
  // 触发建表与 beforeOpen，确保基础加密表结构完整。
  await bootstrap.customSelect('SELECT 1').get();
  await bootstrap.close();

  _downgradeEncryptedDbToV26(path);

  final epochSec = DateTime(2026, 12, 1, 10).millisecondsSinceEpoch ~/ 1000;
  final rawDb = raw.sqlite3.open(path)..execute(sqliteKeyPragma(_hexKey));
  try {
    rawDb.execute('PRAGMA foreign_keys = ON');
    rawDb.execute(
      'INSERT OR REPLACE INTO personalization_configs (id, payload_json, updated_at) '
      'VALUES (?, ?, ?)',
      ['global', jsonEncode(globalConfigJson), epochSec],
    );
    seedExtraV26?.call(rawDb, epochSec);
    rawDb.execute('PRAGMA user_version = 26');
  } finally {
    rawDb.close();
  }
}

void main() {
  for (final background in [false, true]) {
    test(
      'schema 26 → 27 加密迁移：失败回滚重试、严格幂等、摘要去重、旧档案/向量与临时会话迁移，且表结构与新建库一致 ($background)',
      () async {
        final dir = Directory.systemTemp.createTempSync(
          'phase_v27_upgrade_${background ? 'bg' : 'fg'}',
        );
        final freshDir = Directory.systemTemp.createTempSync(
          'phase_v27_fresh_${background ? 'bg' : 'fg'}',
        );
        addTearDown(() {
          dir.deleteSync(recursive: true);
          freshDir.deleteSync(recursive: true);
        });
        final path = '${dir.path}/phase.sqlite';
        final freshPath = '${freshDir.path}/phase.sqlite';

        final legacyProfilePayload = <String, dynamic>{
          'personalizationEnabled': true,
          'memoryEnabled': true,
          'memoryReadScope': MemoryAccessScope.assistantProjectAndGlobal.name,
          'memoryWriteScope': MemoryAccessScope.assistantProjectAndGlobal.name,
          'memoryWriteApproval': ToolPolicy.allow.name,
          'proactiveInjectionEnabled': true,
          'profile': {
            'nickname': '小林',
            'occupation': '移动端架构师',
            'location': '杭州',
            'timezone': 'Asia/Shanghai',
            'aboutUser': '偏好先给结论再展开关键权衡',
            'notes': '日常使用 Flutter 与 Rust',
          },
          'dreaming': {
            'enabled': true,
            'writePolicy': DreamingWritePolicy.autoWrite.name,
            'allowCrossProvider': false,
            'messageThreshold': 20,
            'idleMinutes': 10,
            'dailyCostLimitUsd': 0.50,
          },
        };

        await _createBaseV26Database(
          path,
          globalConfigJson: legacyProfilePayload,
          seedExtraV26: (rawDb, epochSec) {
            // 1. 同名助手与项目 ID（shared-id 同时存在于 assistant 与 project 作用域）
            rawDb.execute(
              'INSERT INTO workspaces (id, name, environment_id, kind, deleting, created_at) '
              "VALUES ('ws-shared', '共享项目工作区', 'ubuntu', 'project', 0, ?)",
              [epochSec],
            );
            rawDb.execute(
              'INSERT INTO projects (id, name, description, instructions, workspace_id, created_at) '
              "VALUES ('shared-id', '同名项目', '项目描述', '', 'ws-shared', ?)",
              [epochSec],
            );
            rawDb.execute(
              'INSERT INTO assistants (id, name, system_prompt, memory_scope, context_policy_json, created_at) '
              "VALUES ('shared-id', '同名助手', '', 'assistantAndGlobal', '{}', ?)",
              [epochSec],
            );

            // 旧权限助手矩阵：ask / deny / legacy disabled(NULL context_policy) / inherit({})
            rawDb.execute(
              'INSERT INTO assistants (id, name, system_prompt, memory_scope, context_policy_json, created_at) '
              "VALUES ('a-ask', '需确认助手', '', 'assistantAndGlobal', ?, ?)",
              [
                jsonEncode({'memoryWriteApproval': 'ask'}),
                epochSec,
              ],
            );
            rawDb.execute(
              'INSERT INTO assistants (id, name, system_prompt, memory_scope, context_policy_json, created_at) '
              "VALUES ('a-deny', '禁写助手', '', 'assistantAndGlobal', ?, ?)",
              [
                jsonEncode({'memoryWriteApproval': 'deny'}),
                epochSec,
              ],
            );
            rawDb.execute(
              'INSERT INTO assistants (id, name, system_prompt, memory_scope, context_policy_json, created_at) '
              "VALUES ('a-legacy-disabled', '旧版禁用助手', '', 'disabled', NULL, ?)",
              [epochSec],
            );
            rawDb.execute(
              'INSERT INTO assistants (id, name, system_prompt, memory_scope, context_policy_json, created_at) '
              "VALUES ('a-inherit', '继承全局助手', '', 'assistantAndGlobal', '{}', ?)",
              [epochSec],
            );

            // 2. 记忆条目：全局/助手/项目与不可核验旧向量
            rawDb.execute(
              'INSERT INTO memory_entries '
              '(id, assistant_id, scope_type, owner_id, category, source_type, sources_json, '
              'revision, pinned, confirmed_at, content, enabled, created_at, updated_at) '
              "VALUES ('mem-global-src', NULL, 'global', NULL, 'fact', 'userExplicit', '[]', "
              "1, 0, ?, '全局基础记忆：代码库使用 monorepo', 1, ?, ?)",
              [epochSec, epochSec, epochSec],
            );
            rawDb.execute(
              'INSERT INTO memory_entries '
              '(id, assistant_id, scope_type, owner_id, category, source_type, sources_json, '
              'revision, pinned, confirmed_at, content, enabled, created_at, updated_at) '
              "VALUES ('mem-assistant-shared', 'shared-id', 'assistant', 'shared-id', 'assistantKnowledge', 'userEdited', '[]', "
              "1, 0, ?, '助手 shared-id 专属记忆：用苏格拉底式反问', 1, ?, ?)",
              [epochSec, epochSec, epochSec],
            );
            rawDb.execute(
              'INSERT INTO memory_entries '
              '(id, assistant_id, scope_type, owner_id, category, source_type, sources_json, '
              'revision, pinned, confirmed_at, content, enabled, created_at, updated_at) '
              "VALUES ('mem-project-shared', NULL, 'project', 'shared-id', 'project', 'userEdited', '[]', "
              "1, 0, ?, '项目 shared-id 知识：发布前必须跑 SQLCipher 迁移测试', 1, ?, ?)",
              [epochSec, epochSec, epochSec],
            );

            // 不可核验旧 embedding_json（无模型键/维度/指纹元数据）
            rawDb.execute(
              'INSERT INTO memory_entries '
              '(id, assistant_id, scope_type, owner_id, category, source_type, sources_json, '
              'revision, pinned, embedding_json, content, enabled, created_at, updated_at) '
              "VALUES ('mem-legacy-vec', NULL, 'global', NULL, 'fact', 'userEdited', '[]', "
              "1, 0, '[0.6, 0.8, 0.0]', '旧版不可核验向量测试事实', 1, ?, ?)",
              [epochSec, epochSec],
            );

            // 会话骨架（承载临时会话与普通对照组测试）
            rawDb.execute(
              'INSERT INTO conversations '
              '(id, assistant_id, title, permission_mode, conversation_mode, pinned, is_temporary, created_at, updated_at) '
              "VALUES ('conv-normal-v26', 'a-inherit', '普通历史会话', 'basic', 'agent', 0, 0, ?, ?)",
              [epochSec, epochSec],
            );
            rawDb.execute(
              'INSERT INTO conversations '
              '(id, assistant_id, title, permission_mode, conversation_mode, pinned, is_temporary, created_at, updated_at) '
              "VALUES ('conv-temp-v26', 'a-inherit', '新对话', 'basic', 'agent', 0, 1, ?, ?)",
              [epochSec, epochSec],
            );

            // 3. 多条全局空所有者摘要（有效/失效、不同版本）、同名助手/项目摘要、以及异常 assistant/NULL 摘要
            rawDb.execute(
              'INSERT INTO memory_summaries '
              '(id, scope_type, owner_id, content, source_entry_ids_json, source_revisions_json, version, valid, updated_at) '
              "VALUES ('sum-g-invalid-v9', 'global', NULL, '失效高版本全局摘要', '[\"mem-global-src\"]', '{\"mem-global-src\":1}', 9, 0, ?)",
              [epochSec + 100],
            );
            rawDb.execute(
              'INSERT INTO memory_summaries '
              '(id, scope_type, owner_id, content, source_entry_ids_json, source_revisions_json, version, valid, updated_at) '
              "VALUES ('sum-g-valid-v2', 'global', NULL, '旧版本有效全局摘要', '[\"mem-global-src\"]', '{\"mem-global-src\":1}', 2, 1, ?)",
              [epochSec + 10],
            );
            rawDb.execute(
              'INSERT INTO memory_summaries '
              '(id, scope_type, owner_id, content, source_entry_ids_json, source_revisions_json, version, valid, updated_at) '
              "VALUES ('sum-g-valid-v3', 'global', '', '最新版本有效全局摘要', '[\"mem-global-src\"]', '{\"mem-global-src\":1}', 3, 1, ?)",
              [epochSec + 20],
            );
            rawDb.execute(
              'INSERT INTO memory_summaries '
              '(id, scope_type, owner_id, content, source_entry_ids_json, source_revisions_json, version, valid, updated_at) '
              "VALUES ('sum-orphan-assistant', 'assistant', NULL, '异常无所有者助手摘要', '[\"mem-global-src\"]', '{\"mem-global-src\":1}', 99, 1, ?)",
              [epochSec + 500],
            );
            rawDb.execute(
              'INSERT INTO memory_summaries '
              '(id, scope_type, owner_id, content, source_entry_ids_json, source_revisions_json, version, valid, updated_at) '
              "VALUES ('sum-orphan-project', 'project', '  ', '异常空白所有者项目摘要', '[\"mem-global-src\"]', '{\"mem-global-src\":1}', 88, 1, ?)",
              [epochSec + 400],
            );
            rawDb.execute(
              'INSERT INTO memory_summaries '
              '(id, scope_type, owner_id, content, source_entry_ids_json, source_revisions_json, version, valid, updated_at) '
              "VALUES ('sum-assistant-shared', 'assistant', 'shared-id', '助手 shared-id 摘要', '[\"mem-assistant-shared\"]', '{\"mem-assistant-shared\":1}', 1, 1, ?)",
              [epochSec + 30],
            );
            rawDb.execute(
              'INSERT INTO memory_summaries '
              '(id, scope_type, owner_id, content, source_entry_ids_json, source_revisions_json, version, valid, updated_at) '
              "VALUES ('sum-project-shared', 'project', 'shared-id', '项目 shared-id 摘要', '[\"mem-project-shared\"]', '{\"mem-project-shared\":1}', 1, 1, ?)",
              [epochSec + 40],
            );
            rawDb.execute(
              'INSERT INTO memory_summaries '
              '(id, scope_type, owner_id, content, source_entry_ids_json, source_revisions_json, version, valid, updated_at) '
              "VALUES ('sum-stale-only', 'project', 'proj-stale', '引用失效条目的摘要', '[\"missing-entry\"]', '{\"missing-entry\":1}', 4, 1, ?)",
              [epochSec + 50],
            );

            // 4. 当前 is_temporary = 1 的临时会话：消息、排队消息、遗留 FTS 与待整理任务 + 普通会话对照
            final normalParts = encodeMessageParts(const [
              TextPart(text: '普通历史消息内容 NORMAL_V26_TOKEN'),
            ]);
            final tempParts = encodeMessageParts(const [
              TextPart(text: '临时会话遗留机密 TEMP_V26_SECRET'),
            ]);
            rawDb.execute(
              'INSERT INTO messages (id, conversation_id, role, status, parts_json, created_at) '
              "VALUES ('msg-normal-v26', 'conv-normal-v26', 'user', 'completed', ?, ?)",
              [normalParts, epochSec],
            );
            rawDb.execute(
              'INSERT INTO messages (id, conversation_id, role, status, parts_json, created_at) '
              "VALUES ('msg-temp-v26', 'conv-temp-v26', 'user', 'completed', ?, ?)",
              [tempParts, epochSec],
            );
            rawDb.execute(
              'INSERT INTO queued_chat_messages (id, conversation_id, kind, content, created_at) '
              "VALUES ('queued-normal-v26', 'conv-normal-v26', 'queue', '普通待发消息', ?)",
              [epochSec],
            );
            rawDb.execute(
              'INSERT INTO queued_chat_messages (id, conversation_id, kind, content, created_at) '
              "VALUES ('queued-temp-v26', 'conv-temp-v26', 'queue', '临时待发机密消息', ?)",
              [epochSec],
            );
            rawDb.execute(
              'INSERT INTO memory_consolidation_jobs '
              '(id, idempotency_key, conversation_id, source_version_hash, status, created_at) '
              "VALUES ('job-temp-v26', 'idem-temp-v26', 'conv-temp-v26', 'hash-temp', 'queued', ?)",
              [epochSec],
            );

            // 模拟旧版 v26 遗留在 FTS 中的临时消息索引
            rawDb.execute(
              'INSERT INTO message_search_fts (body, message_id, conversation_id) '
              'VALUES (?, ?, ?)',
              [
                normalizeTextForFts('临时会话遗留机密 TEMP_V26_SECRET'),
                'msg-temp-v26',
                'conv-temp-v26',
              ],
            );
            final tempRowId = rawDb.lastInsertRowId;
            rawDb.execute(
              'INSERT INTO message_search_fts_index (message_id, conversation_id, fts_rowid) '
              'VALUES (?, ?, ?)',
              ['msg-temp-v26', 'conv-temp-v26', tempRowId],
            );
            rawDb.execute(
              'INSERT INTO message_search_fts (body, message_id, conversation_id) '
              'VALUES (?, ?, ?)',
              [
                normalizeTextForFts('普通历史消息内容 NORMAL_V26_TOKEN'),
                'msg-normal-v26',
                'conv-normal-v26',
              ],
            );
            final normalRowId = rawDb.lastInsertRowId;
            rawDb.execute(
              'INSERT INTO message_search_fts_index (message_id, conversation_id, fts_rowid) '
              'VALUES (?, ?, ?)',
              ['msg-normal-v26', 'conv-normal-v26', normalRowId],
            );

            // 5. 注入触发器模拟迁移中途（旧档案迁移到最后一个字段 notes 时）意外失败，验证整体事务回滚
            rawDb.execute(
              'CREATE TRIGGER tr_fail_v27_upgrade '
              'BEFORE INSERT ON memory_entries '
              "WHEN NEW.legacy_profile_field = 'notes' "
              'BEGIN '
              "SELECT RAISE(ABORT, 'simulated_v27_upgrade_failure'); "
              'END;',
            );
          },
        );

        // 第一次打开：触发 v26 → 27 升级但在中途失败，必须完整回滚，不留半升级状态。
        final failedDb = openAppDatabase(
          path: path,
          hexKey: _hexKey,
          background: background,
        );
        await expectLater(
          failedDb.customSelect('SELECT 1').get(),
          throwsA(
            predicate<Object>(
              (e) => e.toString().contains('simulated_v27_upgrade_failure'),
            ),
          ),
        );
        await failedDb.close();

        // 验证回滚后仍完整保持 v26 状态，并移除故障触发器以重开升级。
        final afterRollback = raw.sqlite3.open(path)
          ..execute(sqliteKeyPragma(_hexKey));
        try {
          expect(
            afterRollback.select('PRAGMA user_version').single['user_version'],
            26,
          );
          final memCols = {
            for (final row in afterRollback.select(
              'PRAGMA table_info("memory_entries")',
            ))
              row['name'] as String,
          };
          expect(memCols, isNot(contains('locked')));
          expect(
            afterRollback.select(
              "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'conversation_digests'",
            ),
            isEmpty,
          );
          expect(
            afterRollback.select(
              "SELECT id FROM memory_summaries WHERE id = 'sum-orphan-assistant'",
            ),
            hasLength(1),
          );
          final rawCfg = jsonDecode(
            afterRollback
                    .select(
                      "SELECT payload_json FROM personalization_configs WHERE id = 'global'",
                    )
                    .single['payload_json']
                as String,
          ) as Map<String, dynamic>;
          expect((rawCfg['profile'] as Map)['nickname'], '小林');
          afterRollback.execute('DROP TRIGGER tr_fail_v27_upgrade');
        } finally {
          afterRollback.close();
        }

        // 第二次打开：正常完成 v26 → 27 升级并执行全量验收断言。
        late Set<String> upgradedTables;
        late Map<String, Map<String, ({String type, int notnull, int pk})>>
        upgradedSchemas;
        late Set<String> upgradedIndexes;
        var db = openAppDatabase(
          path: path,
          hexKey: _hexKey,
          background: background,
        );
        try {
          final memories = MemoryRepository(db);
          final personalization = PersonalizationRepository(db);
          final assistants = AssistantRepository(db);

          // 1) 版本与完整性检查
          expect(
            (await db.customSelect('PRAGMA user_version').getSingle())
                .read<int>('user_version'),
            db.schemaVersion,
          );
          expect(db.schemaVersion, greaterThanOrEqualTo(28));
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

          // 2) 摘要去重、异常清理与 scope_key 唯一性（含同名 assistant/project shared-id）
          final summaries = await memories.listSummaries();
          final summaryIds = {for (final s in summaries) s.id};
          expect(summaryIds, isNot(contains('sum-orphan-assistant')));
          expect(summaryIds, isNot(contains('sum-orphan-project')));
          expect(summaryIds, isNot(contains('sum-g-invalid-v9')));
          expect(summaryIds, isNot(contains('sum-g-valid-v2')));
          expect(summaryIds, isNot(contains('sum-stale-only')));
          expect(summaryIds, {
            'sum-g-valid-v3',
            'sum-assistant-shared',
            'sum-project-shared',
          });

          final globalSum = await memories.getValidSummary(
            scopeType: MemoryScopeType.global,
          );
          expect(globalSum, isNotNull);
          expect(globalSum!.id, 'sum-g-valid-v3');
          expect(globalSum.ownerId, isNull);
          expect(globalSum.effectiveScopeKey, '["global",null]');

          final assistantSharedSum = await memories.getValidSummary(
            scopeType: MemoryScopeType.assistant,
            ownerId: 'shared-id',
          );
          final projectSharedSum = await memories.getValidSummary(
            scopeType: MemoryScopeType.project,
            ownerId: 'shared-id',
          );
          expect(assistantSharedSum, isNotNull);
          expect(projectSharedSum, isNotNull);
          expect(
            assistantSharedSum!.effectiveScopeKey,
            '["assistant","shared-id"]',
          );
          expect(
            projectSharedSum!.effectiveScopeKey,
            '["project","shared-id"]',
          );
          expect(
            assistantSharedSum.effectiveScopeKey,
            isNot(projectSharedSum.effectiveScopeKey),
          );

          // 唯一索引 uq_memory_summaries_scope_key 强制防重
          await expectLater(
            db.customStatement(
              'INSERT INTO memory_summaries '
              '(id, scope_type, owner_id, scope_key, content, updated_at) '
              "VALUES ('dup-global', 'global', NULL, '[\"global\",null]', '冲突', 1700000000)",
            ),
            throwsA(isA<Exception>()),
          );

          // 3) 旧 UserProfile 迁移：global / userExplicit / locked: true / legacyProfileField != null，仅 nickname/aboutUser 置顶
          final settings = await personalization.load();
          expect(settings.profile.isEmpty, isTrue);
          expect(settings.profileMigratedToMemory, isTrue);
          expect(settings.schemaMigrationVersion, 27);
          expect(settings.profileCompatEntryIds.keys.toSet(), {
            'nickname',
            'occupation',
            'location',
            'timezone',
            'aboutUser',
            'notes',
          });

          final allEntries = await memories.listAll();
          final migratedByField = <String, MemoryEntry>{
            for (final e in allEntries)
              if (e.legacyProfileField != null) e.legacyProfileField!: e,
          };
          expect(migratedByField.keys.toSet(), {
            'nickname',
            'occupation',
            'location',
            'timezone',
            'aboutUser',
            'notes',
          });
          for (final entry in migratedByField.values) {
            expect(entry.scopeType, MemoryScopeType.global);
            expect(entry.ownerId, isNull);
            expect(entry.sourceType, MemorySourceType.userExplicit);
            expect(entry.locked, isTrue);
            expect(entry.confirmedAt, isNotNull);
            expect(entry.isUserConfirmed, isTrue);
            expect(
              entry.pinned,
              entry.legacyProfileField == 'nickname' ||
                  entry.legacyProfileField == 'aboutUser',
              reason: '仅 nickname 与 aboutUser 默认置顶：${entry.legacyProfileField}',
            );
            expect(
              settings.profileCompatEntryIds[entry.legacyProfileField],
              entry.id,
            );
          }
          expect(migratedByField['nickname']!.content, '小林');
          expect(migratedByField['timezone']!.content, 'Asia/Shanghai');

          // 迁移后档案条目已同步进 FTS5 索引
          final profileFtsHits = await memories.searchScored(
            '移动端架构师',
            scope: MemoryAccessScope.assistantProjectAndGlobal,
          );
          expect(
            profileFtsHits.map((h) => h.entry.id),
            contains(migratedByField['occupation']!.id),
          );

          // 4) 不可核验旧 embedding_json 不转为 embedding_blob 且检索/冲突检测均不误用
          final legacyVecRow = await (db.select(
            db.memoryEntries,
          )..where((t) => t.id.equals('mem-legacy-vec'))).getSingle();
          expect(legacyVecRow.embeddingBlob, isNull);
          expect(legacyVecRow.embeddingModelKey, isNull);
          expect(legacyVecRow.embeddingDim, isNull);
          expect(legacyVecRow.embeddingContentHash, isNull);
          final legacyVecEntry = (await memories.getById('mem-legacy-vec'))!;
          expect(legacyVecEntry.embedding, isNull);
          expect(
            legacyVecEntry.hasValidEmbeddingFor(
              modelKey: 'emb:test-space:d3',
              dim: 3,
            ),
            isFalse,
          );
          final vecSearchHits = await memories.searchScored(
            'completelyUnrelatedTokenZZZ',
            scope: MemoryAccessScope.assistantProjectAndGlobal,
            queryEmbedding: const [0.6, 0.8, 0.0],
            expectedEmbeddingModelKey: 'emb:test-space:d3',
            expectedEmbeddingDim: 3,
          );
          expect(
            vecSearchHits.where((h) => h.entry.id == 'mem-legacy-vec'),
            isEmpty,
          );
          final vecConflicts = await memories.findConflicts(
            content: 'completelyUnrelatedConflictZZZ',
            scopeType: MemoryScopeType.global,
            embedding: const [0.6, 0.8, 0.0],
            expectedEmbeddingModelKey: 'emb:test-space:d3',
            expectedEmbeddingDim: 3,
          );
          expect(
            vecConflicts.where((c) => c.entry.id == 'mem-legacy-vec'),
            isEmpty,
          );

          // 5) 当前临时会话的消息、排队消息、FTS 与在途整理任务迁移
          final tempMsgRow = await (db.select(
            db.messages,
          )..where((t) => t.id.equals('msg-temp-v26'))).getSingle();
          final normalMsgRow = await (db.select(
            db.messages,
          )..where((t) => t.id.equals('msg-normal-v26'))).getSingle();
          expect(tempMsgRow.wasTemporary, isTrue);
          expect(normalMsgRow.wasTemporary, isFalse);

          final tempQueuedRow = await (db.select(
            db.queuedChatMessages,
          )..where((t) => t.id.equals('queued-temp-v26'))).getSingle();
          final normalQueuedRow = await (db.select(
            db.queuedChatMessages,
          )..where((t) => t.id.equals('queued-normal-v26'))).getSingle();
          expect(tempQueuedRow.wasTemporary, isTrue);
          expect(normalQueuedRow.wasTemporary, isFalse);

          final tempFtsRows = await db
              .customSelect(
                "SELECT message_id FROM message_search_fts WHERE conversation_id = 'conv-temp-v26'",
              )
              .get();
          expect(tempFtsRows, isEmpty);
          final normalFtsRows = await db
              .customSelect(
                "SELECT message_id FROM message_search_fts WHERE conversation_id = 'conv-normal-v26'",
              )
              .get();
          expect(normalFtsRows, hasLength(1));

          final tempJobRow = await (db.select(
            db.memoryConsolidationJobs,
          )..where((t) => t.id.equals('job-temp-v26'))).getSingle();
          expect(tempJobRow.status, ConsolidationJobStatus.cancelled.name);

          // 7) 旧 v26 权限组合：全局 allow + autoWrite 搭配旧助手 ask / deny / legacy disabled / inherit
          expect(settings.memoryWriteDisabled, isFalse);
          expect(settings.dreaming.updateMode, MemoryUpdateMode.autoUpdate);
          expect(settings.dreaming.migratedFromBlockedAutoWrite, isFalse);
          expect(settings.recall.recentConversationLimit, 5);

          final aAsk = (await assistants.getById('a-ask'))!;
          expect(
            aAsk.contextPolicy?.backgroundUpdateMode,
            MemoryUpdateMode.confirmBeforeUpdate,
          );
          final pAsk = resolveEffectiveContextPolicy(
            global: settings,
            assistantPolicy: aAsk.contextPolicy,
            legacyAssistantMemoryScope: aAsk.memoryScope,
          );
          expect(pAsk.mainSessionWriteApproval, ToolPolicy.ask);
          expect(
            pAsk.backgroundUpdateMode,
            MemoryUpdateMode.confirmBeforeUpdate,
          );
          expect(pAsk.canRunBackgroundConsolidation, isTrue);
          expect(pAsk.canAutoCommitBackground, isFalse);

          final aDeny = (await assistants.getById('a-deny'))!;
          final pDeny = resolveEffectiveContextPolicy(
            global: settings,
            assistantPolicy: aDeny.contextPolicy,
            legacyAssistantMemoryScope: aDeny.memoryScope,
          );
          expect(pDeny.memoryWriteDisabled, isTrue);
          expect(pDeny.backgroundUpdateMode, MemoryUpdateMode.explicitOnly);
          expect(pDeny.canWriteMemoryByTool, isFalse);
          expect(pDeny.canRunBackgroundConsolidation, isFalse);

          final aLegacyDisabled = (await assistants.getById(
            'a-legacy-disabled',
          ))!;
          final pLegacyDisabled = resolveEffectiveContextPolicy(
            global: settings,
            assistantPolicy: aLegacyDisabled.contextPolicy,
            legacyAssistantMemoryScope: aLegacyDisabled.memoryScope,
          );
          expect(pLegacyDisabled.memoryReadScope, MemoryAccessScope.none);
          expect(pLegacyDisabled.memoryWriteScope, MemoryAccessScope.none);
          expect(pLegacyDisabled.memoryWriteDisabled, isTrue);

          final aInherit = (await assistants.getById('a-inherit'))!;
          final pInherit = resolveEffectiveContextPolicy(
            global: settings,
            assistantPolicy: aInherit.contextPolicy,
            legacyAssistantMemoryScope: aInherit.memoryScope,
          );
          expect(pInherit.mainSessionWriteApproval, ToolPolicy.allow);
          expect(pInherit.backgroundUpdateMode, MemoryUpdateMode.autoUpdate);
          expect(pInherit.canAutoCommitBackground, isTrue);

          // 8) 重复运行 upgradeMemoryV27Schema 验证严格幂等
          final entryIdsBeforeRerun = {for (final e in allEntries) e.id};
          final summaryIdsBeforeRerun = {for (final s in summaries) s.id};
          await db.transaction(() => upgradeMemoryV27Schema(db, Migrator(db)));
          final entriesAfterRerun = await memories.listAll();
          final summariesAfterRerun = await memories.listSummaries();
          expect({
            for (final e in entriesAfterRerun) e.id,
          }, entryIdsBeforeRerun);
          expect({
            for (final s in summariesAfterRerun) s.id,
          }, summaryIdsBeforeRerun);

          // 9) 删除/遗忘迁移后的旧档案条目并重启库（及重跑升级）后绝不从旧配置重建
          final nicknameId = migratedByField['nickname']!.id;
          final occupationId = migratedByField['occupation']!.id;
          final locationId = migratedByField['location']!.id;
          await memories.delete(nicknameId, suppress: true);
          await memories.delete(occupationId);
          await memories.update(locationId, enabled: false);

          final settingsAfterForget = await personalization.load();
          expect(
            settingsAfterForget.profileCompatEntryIds.containsKey('nickname'),
            isFalse,
          );
          expect(
            settingsAfterForget.profileCompatEntryIds.containsKey('occupation'),
            isFalse,
          );
          expect(
            settingsAfterForget.profileCompatEntryIds.containsKey('location'),
            isFalse,
          );
          expect(settingsAfterForget.profileCompatEntryIds.keys.toSet(), {
            'timezone',
            'aboutUser',
            'notes',
          });

          // 10) 采集升级库表结构与关键索引快照，关闭后再与全新创建的 v27 加密库比对
          const inspectedTables = [
            'memory_entries',
            'memory_change_logs',
            'memory_summaries',
            'conversations',
            'messages',
            'queued_chat_messages',
            'conversation_digests',
          ];
          upgradedTables = await _userTables(db);
          upgradedSchemas = {
            for (final table in inspectedTables)
              table: await _tableSchema(db, table),
          };
          upgradedIndexes = await _namedIndexes(db);
          expect(
            upgradedIndexes,
            containsAll(const [
              'uq_memory_summaries_scope_key',
              'idx_memory_change_logs_memory_rev',
              'idx_memory_change_logs_operation',
              'idx_memory_change_logs_batch',
              'idx_messages_was_temporary',
            ]),
          );
          final uniqueRows = await db
              .customSelect('PRAGMA index_list("memory_summaries")')
              .get();
          final scopeKeyIndex = uniqueRows.firstWhere(
            (r) => r.read<String>('name') == 'uq_memory_summaries_scope_key',
          );
          expect(scopeKeyIndex.read<int>('unique'), 1);
        } finally {
          await db.close();
        }

        // 与全新创建的 v27 加密库比对表结构与关键索引一致性（串行打开避免并发多库告警）
        final freshDb = openAppDatabase(
          path: freshPath,
          hexKey: _hexKey,
          background: false,
        );
        try {
          await freshDb.customSelect('SELECT 1').get();
          expect(upgradedTables, await _userTables(freshDb));
          for (final entry in upgradedSchemas.entries) {
            expect(
              entry.value,
              await _tableSchema(freshDb, entry.key),
              reason: '表 ${entry.key} 在升级库与新建库上的列结构应一致',
            );
          }
          expect(upgradedIndexes, await _namedIndexes(freshDb));
        } finally {
          await freshDb.close();
        }

        // 重启数据库并再次重跑升级，确认已删除/遗忘的旧档案绝不会从旧配置重建。
        db = openAppDatabase(
          path: path,
          hexKey: _hexKey,
          background: background,
        );
        try {
          await db.transaction(() => upgradeMemoryV27Schema(db, Migrator(db)));
          final memories = MemoryRepository(db);
          final personalization = PersonalizationRepository(db);
          final reloadedSettings = await personalization.load();
          final reloadedAll = await memories.listAll();
          final remainingFields = {
            for (final e in reloadedAll)
              if (e.legacyProfileField != null) e.legacyProfileField!: e,
          };
          expect(remainingFields.containsKey('nickname'), isFalse);
          expect(remainingFields.containsKey('occupation'), isFalse);
          expect(remainingFields['location']?.enabled, isFalse);

          final compatEntries = await memories.listLegacyProfileCompatEntries(
            reloadedSettings.profileCompatEntryIds,
          );
          expect(compatEntries.keys.toSet(), {
            'timezone',
            'aboutUser',
            'notes',
          });
        } finally {
          await db.close();
        }
      },
    );
  }

  test('schema 26 → 27 旧 modelExplicitTool 确认审计：有 tool_calls 显式审批证据保留确认，免审写入标 legacyConfirmationUnknown', () async {
    final dir = Directory.systemTemp.createTempSync('phase_v27_tool_audit');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/tool_audit.sqlite';

    const approvedToolContent = '用户显式审批通过的工具记忆：偏好 Rust 静态检查';
    const unapprovedToolContent = '旧版免审自动写入的工具记忆：周四下午开技术评审';

    await _createBaseV26Database(
      path,
      globalConfigJson: const {'personalizationEnabled': true},
      seedExtraV26: (rawDb, epochSec) {
        rawDb.execute(
          'INSERT INTO conversations '
          '(id, title, permission_mode, conversation_mode, pinned, is_temporary, created_at, updated_at) '
          "VALUES ('conv-audit', '工具审计会话', 'basic', 'agent', 0, 0, ?, ?)",
          [epochSec, epochSec],
        );
        rawDb.execute(
          'INSERT INTO agent_runs '
          '(id, conversation_id, input_message_id, configuration_json, status, max_turns, created_at) '
          "VALUES ('run-approved', 'conv-audit', 'msg-u1', '{}', 'completed', 8, ?)",
          [epochSec],
        );
        rawDb.execute(
          'INSERT INTO agent_runs '
          '(id, conversation_id, input_message_id, configuration_json, status, max_turns, created_at) '
          "VALUES ('run-unapproved', 'conv-audit', 'msg-u2', '{}', 'completed', 8, ?)",
          [epochSec],
        );
        rawDb.execute(
          'INSERT INTO tool_calls '
          '(id, run_id, assistant_message_id, tool_name, arguments_json, channel, default_policy, '
          'status, decision, created_at) '
          "VALUES ('call-approved', 'run-approved', 'msg-approved', 'write_memory', ?, 'app', 'ask', ?, ?, ?)",
          [
            jsonEncode({'content': approvedToolContent}),
            ToolCallStatus.succeeded.name,
            ToolDecision.approved.name,
            epochSec,
          ],
        );
        rawDb.execute(
          'INSERT INTO tool_calls '
          '(id, run_id, assistant_message_id, tool_name, arguments_json, channel, default_policy, '
          'status, decision, created_at) '
          "VALUES ('call-unapproved', 'run-unapproved', 'msg-unapproved', 'write_memory', ?, 'app', 'allow', ?, NULL, ?)",
          [
            jsonEncode({'content': unapprovedToolContent}),
            ToolCallStatus.succeeded.name,
            epochSec,
          ],
        );
        rawDb.execute(
          'INSERT INTO memory_entries '
          '(id, assistant_id, scope_type, owner_id, category, source_type, source_message_id, source_run_id, '
          'sources_json, revision, pinned, confirmed_at, content, enabled, created_at, updated_at) '
          "VALUES ('mem-tool-approved', NULL, 'global', NULL, 'preference', 'modelExplicitTool', "
          "'msg-approved', 'run-approved', '[]', 1, 0, ?, ?, 1, ?, ?)",
          [epochSec, approvedToolContent, epochSec, epochSec],
        );
        rawDb.execute(
          'INSERT INTO memory_entries '
          '(id, assistant_id, scope_type, owner_id, category, source_type, source_message_id, source_run_id, '
          'sources_json, revision, pinned, confirmed_at, content, enabled, created_at, updated_at) '
          "VALUES ('mem-tool-unapproved', NULL, 'global', NULL, 'fact', 'modelExplicitTool', "
          "'msg-unapproved', 'run-unapproved', '[]', 1, 0, ?, ?, 1, ?, ?)",
          [epochSec, unapprovedToolContent, epochSec, epochSec],
        );
      },
    );

    final db = openAppDatabase(path: path, hexKey: _hexKey, background: false);
    try {
      final memories = MemoryRepository(db);
      final approvedEntry = (await memories.getById('mem-tool-approved'))!;
      expect(
        approvedEntry.legacyConfirmationUnknown,
        isFalse,
        reason: '存在 status=succeeded & decision=approved 审批记录的旧工具记忆应保留人工确认',
      );
      expect(approvedEntry.isUserConfirmed, isTrue);
      expect(approvedEntry.isProtectedFromBackgroundOverwrite, isTrue);

      final unapprovedEntry = (await memories.getById('mem-tool-unapproved'))!;
      expect(unapprovedEntry.legacyConfirmationUnknown, isTrue);
      expect(unapprovedEntry.confirmedAt, isNotNull);
      expect(unapprovedEntry.isUserConfirmed, isFalse);
      expect(unapprovedEntry.isProtectedFromBackgroundOverwrite, isTrue);
    } finally {
      await db.close();
    }
  });

  test('schema 26 → 27 权限迁移：全局 ask + autoWrite 映射为 confirmBeforeUpdate 并标记 blockedAutoWrite，全局 deny 保留写禁令', () async {
    final dir = Directory.systemTemp.createTempSync('phase_v27_policy_split');
    addTearDown(() => dir.deleteSync(recursive: true));

    // 场景 A：全局 ask + autoWrite → confirmBeforeUpdate + migratedFromBlockedAutoWrite = true
    final pathAsk = '${dir.path}/ask_autowrite.sqlite';
    await _createBaseV26Database(
      pathAsk,
      globalConfigJson: {
        'personalizationEnabled': true,
        'memoryEnabled': true,
        'memoryWriteApproval': ToolPolicy.ask.name,
        'dreaming': {
          'enabled': true,
          'writePolicy': DreamingWritePolicy.autoWrite.name,
        },
      },
    );
    final dbAsk = openAppDatabase(
      path: pathAsk,
      hexKey: _hexKey,
      background: false,
    );
    try {
      final settings = await PersonalizationRepository(dbAsk).load();
      expect(settings.memoryWriteDisabled, isFalse);
      expect(settings.memoryWriteApproval, ToolPolicy.ask);
      expect(
        settings.dreaming.updateMode,
        MemoryUpdateMode.confirmBeforeUpdate,
      );
      expect(settings.dreaming.enabled, isTrue);
      expect(settings.dreaming.migratedFromBlockedAutoWrite, isTrue);

      final effective = resolveEffectiveContextPolicy(global: settings);
      expect(effective.mainSessionWriteApproval, ToolPolicy.ask);
      expect(
        effective.backgroundUpdateMode,
        MemoryUpdateMode.confirmBeforeUpdate,
      );
      expect(effective.canRunBackgroundConsolidation, isTrue);
      expect(effective.canAutoCommitBackground, isFalse);
    } finally {
      await dbAsk.close();
    }

    // 场景 B：全局 deny + autoWrite → 保留 memoryWriteDisabled = true 与 explicitOnly
    final pathDeny = '${dir.path}/deny_autowrite.sqlite';
    await _createBaseV26Database(
      pathDeny,
      globalConfigJson: {
        'personalizationEnabled': true,
        'memoryEnabled': true,
        'memoryWriteApproval': ToolPolicy.deny.name,
        'dreaming': {
          'enabled': true,
          'writePolicy': DreamingWritePolicy.autoWrite.name,
        },
      },
    );
    final dbDeny = openAppDatabase(
      path: pathDeny,
      hexKey: _hexKey,
      background: false,
    );
    try {
      final settings = await PersonalizationRepository(dbDeny).load();
      expect(settings.memoryWriteDisabled, isTrue);
      expect(settings.memoryWriteApproval, ToolPolicy.deny);
      expect(settings.dreaming.updateMode, MemoryUpdateMode.explicitOnly);
      expect(settings.dreaming.enabled, isFalse);
      expect(settings.dreaming.migratedFromBlockedAutoWrite, isFalse);

      final effective = resolveEffectiveContextPolicy(global: settings);
      expect(effective.memoryWriteDisabled, isTrue);
      expect(effective.canWriteMemoryByTool, isFalse);
      expect(effective.canRunBackgroundConsolidation, isFalse);
      expect(effective.canApproveBackgroundCandidates, isFalse);
    } finally {
      await dbDeny.close();
    }
  });

  test('迁移后旧档案兼容读取边界：覆盖 disableUserProfile、assistantOnly、全局关闭记忆与 userProfileEnabled == false 隔离', () async {
    final dir = Directory.systemTemp.createTempSync('phase_v27_compat_scope');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/compat.sqlite';

    await _createBaseV26Database(
      path,
      globalConfigJson: {
        'personalizationEnabled': true,
        'memoryEnabled': true,
        'memoryReadScope': MemoryAccessScope.assistantProjectAndGlobal.name,
        'memoryWriteScope': MemoryAccessScope.assistantProjectAndGlobal.name,
        'profile': {
          'nickname': '林同学',
          'timezone': 'Asia/Tokyo',
          'aboutUser': '偏爱极简界面',
        },
      },
    );

    final db = openAppDatabase(path: path, hexKey: _hexKey, background: false);
    try {
      final memories = MemoryRepository(db);
      final personalization = PersonalizationRepository(db);
      final settings = await personalization.load();

      // 新增普通全局记忆（不含 legacyProfileField）与助手私有记忆
      final ordinaryGlobal = await memories.add(
        content: '新普通全局记忆：喜欢深烘耶加雪菲手冲',
        scopeType: MemoryScopeType.global,
      );
      final assistantPrivate = await memories.add(
        content: '助手私有记忆：只讨论分布式事务',
        scopeType: MemoryScopeType.assistant,
        ownerId: 'a-only',
        assistantId: 'a-only',
      );

      // 1. assistantOnly：允许旧档案兼容读取，但不开放全局记忆检索，且普通新全局记忆不继承档案豁免
      final assistantOnlyPolicy = resolveEffectiveContextPolicy(
        global: settings,
        assistantPolicy: const AssistantContextPolicy(
          memoryReadScope: MemoryAccessScope.assistantOnly,
        ),
      );
      expect(assistantOnlyPolicy.userProfileEnabled, isTrue);
      expect(
        assistantOnlyPolicy.memoryReadScope,
        MemoryAccessScope.assistantOnly,
      );
      expect(assistantOnlyPolicy.legacyProfileCompatOnly, isTrue);

      final compatWithTamperedOrdinary = await memories
          .listLegacyProfileCompatEntries({
            ...settings.profileCompatEntryIds,
            'notes': ordinaryGlobal.id,
          });
      expect(compatWithTamperedOrdinary.keys.toSet(), {
        'nickname',
        'timezone',
        'aboutUser',
      });
      expect(
        compatWithTamperedOrdinary.values.map((e) => e.id),
        isNot(contains(ordinaryGlobal.id)),
      );

      final searchGlobalUnderAssistantOnly = await memories.searchScored(
        '林同学',
        scope: assistantOnlyPolicy.memoryReadScope,
        assistantId: 'a-only',
      );
      expect(searchGlobalUnderAssistantOnly, isEmpty);
      final searchOrdinaryUnderAssistantOnly = await memories.searchScored(
        '耶加雪菲',
        scope: assistantOnlyPolicy.memoryReadScope,
        assistantId: 'a-only',
      );
      expect(searchOrdinaryUnderAssistantOnly, isEmpty);
      final searchPrivateUnderAssistantOnly = await memories.searchScored(
        '分布式事务',
        scope: assistantOnlyPolicy.memoryReadScope,
        assistantId: 'a-only',
      );
      expect(
        searchPrivateUnderAssistantOnly.map((h) => h.entry.id),
        contains(assistantPrivate.id),
      );

      // 2. 全局关闭记忆（memoryEnabled == false）：不开放全局检索，仅兼容档案通道可见有效旧字段
      final memoryOffPolicy = resolveEffectiveContextPolicy(
        global: settings.copyWith(memoryEnabled: false),
      );
      expect(memoryOffPolicy.userProfileEnabled, isTrue);
      expect(memoryOffPolicy.canReadMemory, isFalse);
      expect(memoryOffPolicy.memoryReadScope, MemoryAccessScope.none);
      expect(memoryOffPolicy.legacyProfileCompatOnly, isTrue);
      expect(
        await memories.searchScored(
          '林同学',
          scope: memoryOffPolicy.memoryReadScope,
        ),
        isEmpty,
      );

      // 遗忘常用时区后，兼容通道同步移除时区覆盖，不得回填旧值
      final timezoneId = settings.profileCompatEntryIds['timezone']!;
      await memories.delete(timezoneId, suppress: true);
      final settingsAfterForgetTz = await personalization.load();
      final compatAfterForgetTz = await memories.listLegacyProfileCompatEntries(
        settingsAfterForgetTz.profileCompatEntryIds,
      );
      expect(compatAfterForgetTz.containsKey('timezone'), isFalse);

      // 3. disableUserProfile / 临时会话 / 全局暂停个性化 → userProfileEnabled == false 彻底隔离
      final disabledProfilePolicy = resolveEffectiveContextPolicy(
        global: settingsAfterForgetTz,
        sessionPolicy: const SessionContextPolicy(disableUserProfile: true),
      );
      expect(disabledProfilePolicy.userProfileEnabled, isFalse);
      expect(disabledProfilePolicy.legacyProfileCompatOnly, isFalse);
      expect(disabledProfilePolicy.restrictionReasons, contains('当前会话已禁用个人资料'));

      final tempPolicy = resolveEffectiveContextPolicy(
        global: settingsAfterForgetTz,
        isTemporarySession: true,
      );
      expect(tempPolicy.userProfileEnabled, isFalse);
      expect(tempPolicy.legacyProfileCompatOnly, isFalse);
      expect(tempPolicy.memoryReadScope, MemoryAccessScope.none);

      final pausedPolicy = resolveEffectiveContextPolicy(
        global: settingsAfterForgetTz.copyWith(personalizationEnabled: false),
      );
      expect(pausedPolicy.userProfileEnabled, isFalse);
      expect(pausedPolicy.legacyProfileCompatOnly, isFalse);
      expect(pausedPolicy.memoryReadScope, MemoryAccessScope.none);
    } finally {
      await db.close();
    }
  });
}
