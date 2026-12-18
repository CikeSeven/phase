import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/utils/id.dart';
import '../../models/memory_consolidation.dart';
import '../../models/memory_entry.dart';
import '../../models/memory_vector_codec.dart';
import '../../models/personalization.dart';
import '../../models/tool_policy.dart';
import 'app_database.dart';
import 'conversation_search_fts.dart';
import 'memory_search_fts.dart';

/// Schema 26 → 27 保数据幂等升级：
/// - 扩展 `memory_entries`（`locked`、`topic`、`legacy_profile_field`、`legacy_confirmation_unknown`、
///   小端 Float32 `embedding_blob` 及向量空间/指纹元数据）；
/// - 扩展 `memory_change_logs`（`batch_id`、`operation_id`、前后快照、`suppression_id`、`undo_expires_at`、`undone_at`）；
/// - 扩展 `memory_summaries`（规范化唯一 `scope_key` 与结构化要点 `structured_items_json`），
///   先校验去重再建 `uq_memory_summaries_scope_key`；
/// - 扩展 `conversations`（`assistant_visibility_restricted`、`digest_source_version`）与
///   `messages`/`queued_chat_messages`（`was_temporary`）；
/// - 新建 `conversation_digests` 近期会话概览缓存表；
/// - 在同一事务内幂等迁移旧 `UserProfile`、v26 后台/主会话权限与来源不明旧确认标记，不发网络请求、不扩权。
Future<void> upgradeMemoryV27Schema(AppDatabase db, Migrator migrator) async {
  Future<Set<String>> tableColumns(String table) async => {
    for (final row
        in await db.customSelect('PRAGMA table_info("$table")').get())
      row.read<String>('name'),
  };

  // 1. 扩展 memory_entries
  final memoryCols = await tableColumns('memory_entries');
  if (!memoryCols.contains('locked')) {
    await migrator.addColumn(db.memoryEntries, db.memoryEntries.locked);
  }
  if (!memoryCols.contains('topic')) {
    await migrator.addColumn(db.memoryEntries, db.memoryEntries.topic);
  }
  if (!memoryCols.contains('legacy_profile_field')) {
    await migrator.addColumn(
      db.memoryEntries,
      db.memoryEntries.legacyProfileField,
    );
  }
  if (!memoryCols.contains('legacy_confirmation_unknown')) {
    await migrator.addColumn(
      db.memoryEntries,
      db.memoryEntries.legacyConfirmationUnknown,
    );
  }
  if (!memoryCols.contains('embedding_blob')) {
    await migrator.addColumn(db.memoryEntries, db.memoryEntries.embeddingBlob);
  }
  if (!memoryCols.contains('embedding_model_key')) {
    await migrator.addColumn(
      db.memoryEntries,
      db.memoryEntries.embeddingModelKey,
    );
  }
  if (!memoryCols.contains('embedding_dim')) {
    await migrator.addColumn(db.memoryEntries, db.memoryEntries.embeddingDim);
  }
  if (!memoryCols.contains('embedding_content_hash')) {
    await migrator.addColumn(
      db.memoryEntries,
      db.memoryEntries.embeddingContentHash,
    );
  }
  if (!memoryCols.contains('embedding_updated_at')) {
    await migrator.addColumn(
      db.memoryEntries,
      db.memoryEntries.embeddingUpdatedAt,
    );
  }

  // 2. 扩展 memory_change_logs
  final logCols = await tableColumns('memory_change_logs');
  if (!logCols.contains('batch_id')) {
    await migrator.addColumn(db.memoryChangeLogs, db.memoryChangeLogs.batchId);
  }
  if (!logCols.contains('operation_id')) {
    await migrator.addColumn(
      db.memoryChangeLogs,
      db.memoryChangeLogs.operationId,
    );
  }
  if (!logCols.contains('before_snapshot_json')) {
    await migrator.addColumn(
      db.memoryChangeLogs,
      db.memoryChangeLogs.beforeSnapshotJson,
    );
  }
  if (!logCols.contains('after_snapshot_json')) {
    await migrator.addColumn(
      db.memoryChangeLogs,
      db.memoryChangeLogs.afterSnapshotJson,
    );
  }
  if (!logCols.contains('suppression_id')) {
    await migrator.addColumn(
      db.memoryChangeLogs,
      db.memoryChangeLogs.suppressionId,
    );
  }
  if (!logCols.contains('undo_expires_at')) {
    await migrator.addColumn(
      db.memoryChangeLogs,
      db.memoryChangeLogs.undoExpiresAt,
    );
  }
  if (!logCols.contains('undone_at')) {
    await migrator.addColumn(db.memoryChangeLogs, db.memoryChangeLogs.undoneAt);
  }

  // 3. 扩展 memory_summaries
  final summaryCols = await tableColumns('memory_summaries');
  if (!summaryCols.contains('scope_key')) {
    await migrator.addColumn(db.memorySummaries, db.memorySummaries.scopeKey);
  }
  if (!summaryCols.contains('structured_items_json')) {
    await migrator.addColumn(
      db.memorySummaries,
      db.memorySummaries.structuredItemsJson,
    );
  }

  // 4. 扩展 conversations / messages / queued_chat_messages
  final convCols = await tableColumns('conversations');
  if (!convCols.contains('assistant_visibility_restricted')) {
    await migrator.addColumn(
      db.conversations,
      db.conversations.assistantVisibilityRestricted,
    );
  }
  if (!convCols.contains('digest_source_version')) {
    await migrator.addColumn(
      db.conversations,
      db.conversations.digestSourceVersion,
    );
  }

  final msgCols = await tableColumns('messages');
  if (!msgCols.contains('was_temporary')) {
    await migrator.addColumn(db.messages, db.messages.wasTemporary);
  }

  final queuedCols = await tableColumns('queued_chat_messages');
  if (!queuedCols.contains('was_temporary')) {
    await migrator.addColumn(
      db.queuedChatMessages,
      db.queuedChatMessages.wasTemporary,
    );
  }

  // 5. 新建 conversation_digests 表（幂等）
  final existingTables = {
    for (final row
        in await db
            .customSelect("SELECT name FROM sqlite_master WHERE type = 'table'")
            .get())
      row.read<String>('name'),
  };
  if (!existingTables.contains('conversation_digests')) {
    await migrator.createTable(db.conversationDigests);
  }

  // 6. 回填并去重 memory_summaries.scope_key，确认无空键与重复后建唯一索引
  await _backfillAndDeduplicateMemorySummaries(db);

  // 7. 标记升级时仍为临时模式的会话消息与队列，清除不可复用索引与在途整理
  await _markCurrentTemporaryConversations(db);

  // 8. 校验并按需转换可核验的旧 embedding_json → embedding_blob，其余按缺失处理
  await _migrateVerifiableLegacyEmbeddings(db);

  // 9. 审计旧版 modelExplicitTool 确认时间戳（无审批证据则标 legacy_confirmation_unknown）
  await _auditLegacyToolConfirmations(db);

  // 10. 同一事务内幂等迁移全局配置（旧 UserProfile + 权限拆解）与助手覆盖
  await _migratePersonalizationAndAssistantPolicies(db);

  // 11. 建索引并同步 FTS5（包含已迁移的档案条目与 topic）
  await db.customStatement(
    'CREATE UNIQUE INDEX IF NOT EXISTS uq_memory_summaries_scope_key '
    'ON memory_summaries (scope_key)',
  );
  await db.customStatement(
    'CREATE INDEX IF NOT EXISTS idx_memory_change_logs_memory_rev '
    'ON memory_change_logs (memory_id, new_revision)',
  );
  await db.customStatement(
    'CREATE INDEX IF NOT EXISTS idx_memory_change_logs_operation '
    'ON memory_change_logs (operation_id)',
  );
  await db.customStatement(
    'CREATE INDEX IF NOT EXISTS idx_memory_change_logs_batch '
    'ON memory_change_logs (batch_id)',
  );
  await db.customStatement(
    'CREATE INDEX IF NOT EXISTS idx_messages_was_temporary '
    'ON messages (conversation_id, was_temporary)',
  );
  await ensureMemorySearchFtsTables(db);
  await backfillMemorySearchFts(db);
}

Future<void> _backfillAndDeduplicateMemorySummaries(AppDatabase db) async {
  // 先移除异常摘要：助手/项目作用域缺少所有者时严禁归入全局。
  await db.customStatement(
    "DELETE FROM memory_summaries "
    "WHERE scope_type IN ('assistant', 'project') "
    "AND (owner_id IS NULL OR TRIM(owner_id) = '')",
  );

  // 规范化 global 行的 owner_id 为 NULL 并回填 scope_key。
  final summaryRows = await db
      .customSelect(
        'SELECT id, scope_type, owner_id, content, source_entry_ids_json, '
        'source_revisions_json, version, valid, updated_at '
        'FROM memory_summaries',
      )
      .get();
  if (summaryRows.isEmpty) return;

  final entryRows = await db
      .customSelect(
        'SELECT id, revision, enabled, expires_at FROM memory_entries',
      )
      .get();
  final nowMs = DateTime.now().millisecondsSinceEpoch;
  final entryMeta = <String, ({int revision, bool active})>{};
  for (final row in entryRows) {
    final id = row.read<String>('id');
    final rev = row.read<int>('revision');
    final enabled = _readBool(row, 'enabled');
    final expiresRaw = row.data['expires_at'];
    final expiresMs = _readEpochMs(expiresRaw);
    final notExpired = expiresMs == null || expiresMs > nowMs;
    entryMeta[id] = (revision: rev, active: enabled && notExpired);
  }

  final grouped =
      <
        String,
        List<
          ({
            String id,
            String scopeType,
            String? normalizedOwner,
            String scopeKey,
            bool isValidCandidate,
            int version,
            int updatedAtMs,
          })
        >
      >{};

  for (final row in summaryRows) {
    final id = row.read<String>('id');
    final scopeType = MemoryScopeType.fromName(row.read<String>('scope_type'));
    final rawOwner = row.readNullable<String>('owner_id')?.trim();
    final normalizedOwner = scopeType == MemoryScopeType.global
        ? null
        : rawOwner;
    if (scopeType != MemoryScopeType.global &&
        (normalizedOwner == null || normalizedOwner.isEmpty)) {
      await db.customStatement('DELETE FROM memory_summaries WHERE id = ?', [
        id,
      ]);
      continue;
    }
    final key = memorySummaryScopeKey(scopeType, normalizedOwner);
    final validFlag = _readBool(row, 'valid');
    final content = (row.readNullable<String>('content') ?? '').trim();
    final sourceIds = _decodeIdList(
      row.readNullable<String>('source_entry_ids_json') ?? '[]',
    );
    final sourceRevs = _decodeRevMap(
      row.readNullable<String>('source_revisions_json') ?? '{}',
    );
    var sourcesValid = validFlag && content.isNotEmpty && sourceIds.isNotEmpty;
    if (sourcesValid) {
      for (final sourceId in sourceIds) {
        final meta = entryMeta[sourceId];
        if (meta == null || !meta.active) {
          sourcesValid = false;
          break;
        }
        final expectedRev = sourceRevs[sourceId];
        if (expectedRev != null && meta.revision != expectedRev) {
          sourcesValid = false;
          break;
        }
      }
    }
    grouped.putIfAbsent(key, () => []).add((
      id: id,
      scopeType: scopeType.name,
      normalizedOwner: normalizedOwner,
      scopeKey: key,
      isValidCandidate: sourcesValid,
      version: row.read<int>('version'),
      updatedAtMs: _readEpochMs(row.data['updated_at']) ?? 0,
    ));
  }

  for (final group in grouped.values) {
    group.sort((a, b) {
      if (a.isValidCandidate != b.isValidCandidate) {
        return a.isValidCandidate ? -1 : 1;
      }
      final verDiff = b.version.compareTo(a.version);
      if (verDiff != 0) return verDiff;
      final updDiff = b.updatedAtMs.compareTo(a.updatedAtMs);
      if (updDiff != 0) return updDiff;
      return b.id.compareTo(a.id);
    });
    final winner = group.first;
    if (!winner.isValidCandidate) {
      // 无有效来源摘要时移除全部失效副本，待后续从已提交条目重建。
      for (final item in group) {
        await db.customStatement('DELETE FROM memory_summaries WHERE id = ?', [
          item.id,
        ]);
      }
      continue;
    }
    for (var i = 1; i < group.length; i++) {
      await db.customStatement('DELETE FROM memory_summaries WHERE id = ?', [
        group[i].id,
      ]);
    }
    await db.customStatement(
      'UPDATE memory_summaries '
      'SET scope_type = ?, owner_id = ?, scope_key = ? '
      'WHERE id = ?',
      [winner.scopeType, winner.normalizedOwner, winner.scopeKey, winner.id],
    );
  }
}

Future<void> _markCurrentTemporaryConversations(AppDatabase db) async {
  final tempConvs = await db
      .customSelect('SELECT id FROM conversations WHERE is_temporary = 1')
      .get();
  if (tempConvs.isEmpty) return;

  final nowEpoch = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  for (final row in tempConvs) {
    final convId = row.read<String>('id');
    await db.customStatement(
      'UPDATE messages SET was_temporary = 1 WHERE conversation_id = ?',
      [convId],
    );
    await db.customStatement(
      'UPDATE queued_chat_messages SET was_temporary = 1 WHERE conversation_id = ?',
      [convId],
    );
    await deleteConversationSearchFts(db, convId);
    await db.customStatement(
      'DELETE FROM conversation_digests WHERE conversation_id = ?',
      [convId],
    );
    await db.customStatement(
      "UPDATE memory_consolidation_jobs "
      "SET status = ?, finished_at = COALESCE(finished_at, ?) "
      "WHERE conversation_id = ? AND status IN (?, ?, ?)",
      [
        ConsolidationJobStatus.cancelled.name,
        nowEpoch,
        convId,
        ConsolidationJobStatus.queued.name,
        ConsolidationJobStatus.running.name,
        ConsolidationJobStatus.awaitingApproval.name,
      ],
    );
  }
}

Future<void> _migrateVerifiableLegacyEmbeddings(AppDatabase db) async {
  final rows = await db
      .customSelect(
        'SELECT id, content, topic, embedding_json, embedding_blob, '
        'embedding_model_key, embedding_dim, embedding_content_hash '
        'FROM memory_entries '
        'WHERE embedding_json IS NOT NULL AND embedding_blob IS NULL',
      )
      .get();
  if (rows.isEmpty) return;

  for (final row in rows) {
    final id = row.read<String>('id');
    final content = row.read<String>('content');
    final topic = row.readNullable<String>('topic') ?? '';
    final modelKey = row.readNullable<String>('embedding_model_key')?.trim();
    final dim = row.readNullable<int>('embedding_dim');
    final contentHash = row
        .readNullable<String>('embedding_content_hash')
        ?.trim();
    final expectedHash = computeMemoryEmbeddingContentHash(
      content: content,
      topic: topic,
    );
    if (modelKey != null &&
        modelKey.isNotEmpty &&
        dim != null &&
        dim > 0 &&
        contentHash == expectedHash) {
      final decoded = decodeLegacyEmbeddingJson(
        row.readNullable<String>('embedding_json'),
        expectedDim: dim,
      );
      final blob = encodeFloat32VectorBlob(decoded);
      if (blob != null) {
        await (db.update(
          db.memoryEntries,
        )..where((t) => t.id.equals(id))).write(
          MemoryEntriesCompanion(
            embeddingBlob: Value(blob),
            embeddingDim: Value(decoded!.length),
          ),
        );
        continue;
      }
    }
    // 模型键、维度或正文指纹不可核验时，按缺失处理并清空部分元数据，防止旧向量误用。
    await (db.update(db.memoryEntries)..where((t) => t.id.equals(id))).write(
      const MemoryEntriesCompanion(
        embeddingBlob: Value(null),
        embeddingModelKey: Value(null),
        embeddingDim: Value(null),
        embeddingContentHash: Value(null),
        embeddingUpdatedAt: Value(null),
      ),
    );
  }
}

Future<void> _auditLegacyToolConfirmations(AppDatabase db) async {
  final toolEntries = await db
      .customSelect(
        'SELECT id, content, revision, source_run_id, source_message_id, '
        'sources_json, confirmed_at, legacy_confirmation_unknown '
        'FROM memory_entries '
        "WHERE source_type = 'modelExplicitTool' "
        'AND legacy_confirmation_unknown = 0',
      )
      .get();
  if (toolEntries.isEmpty) return;

  final approvedCalls = await db
      .customSelect(
        'SELECT run_id, assistant_message_id, tool_name, arguments_json '
        'FROM tool_calls '
        "WHERE tool_name IN ('write_memory', 'update_memory') "
        "AND status IN ('succeeded', 'completed') "
        "AND decision IN ('approved', 'approvedForRun', 'allowOnce', 'allowForRun')",
      )
      .get();

  final approvedByRun =
      <
        String,
        List<({String? messageId, String? targetId, String? content})>
      >{};
  for (final call in approvedCalls) {
    final runId = call.read<String>('run_id');
    final msgId = call.readNullable<String>('assistant_message_id');
    final args = _tryDecodeMap(call.readNullable<String>('arguments_json'));
    final content = (args?['content'] as String?)?.trim();
    final targetId = (args?['id'] as String?) ?? (args?['targetId'] as String?);
    approvedByRun.putIfAbsent(runId, () => []).add((
      messageId: msgId,
      targetId: targetId,
      content: content,
    ));
  }

  for (final row in toolEntries) {
    final id = row.read<String>('id');
    final content = row.read<String>('content').trim();
    final revision = row.read<int>('revision');
    final runIds = <String>{
      if (row.readNullable<String>('source_run_id') != null)
        row.readNullable<String>('source_run_id')!,
    };
    final msgIds = <String>{
      if (row.readNullable<String>('source_message_id') != null)
        row.readNullable<String>('source_message_id')!,
    };
    final sourcesRaw = row.readNullable<String>('sources_json');
    if (sourcesRaw != null && sourcesRaw.isNotEmpty) {
      try {
        final list = jsonDecode(sourcesRaw);
        if (list is List) {
          for (final item in list) {
            if (item is Map) {
              if (item['runId'] is String) runIds.add(item['runId'] as String);
              if (item['messageId'] is String) {
                msgIds.add(item['messageId'] as String);
              }
            }
          }
        }
      } on Object {
        // 忽略损坏来源
      }
    }

    var hasApprovedMatch = false;
    for (final runId in runIds) {
      final candidates = approvedByRun[runId];
      if (candidates == null) continue;
      for (final call in candidates) {
        final matchesContent = call.content != null && call.content == content;
        final matchesTarget = call.targetId == id;
        final matchesMsg =
            msgIds.isEmpty ||
            call.messageId == null ||
            msgIds.contains(call.messageId);
        if (matchesContent && matchesMsg && (revision == 1 || matchesTarget)) {
          hasApprovedMatch = true;
          break;
        }
      }
      if (hasApprovedMatch) break;
    }

    if (!hasApprovedMatch) {
      // 保留原 confirmed_at 时间戳并标 legacy_confirmation_unknown = true（不计作人工确认，后台仍保护旧事实）。
      await (db.update(db.memoryEntries)..where((t) => t.id.equals(id))).write(
        const MemoryEntriesCompanion(legacyConfirmationUnknown: Value(true)),
      );
    }
  }
}

const _legacyProfileFieldSpecs = <({String field, String topic, bool pinned})>[
  (field: 'nickname', topic: '称呼', pinned: true),
  (field: 'occupation', topic: '职业', pinned: false),
  (field: 'location', topic: '所在地', pinned: false),
  (field: 'timezone', topic: '常用时区', pinned: false),
  (field: 'aboutUser', topic: '关于你', pinned: true),
  (field: 'notes', topic: '补充资料', pinned: false),
];

Future<void> _migratePersonalizationAndAssistantPolicies(AppDatabase db) async {
  final configRow = await (db.select(
    db.personalizationConfigs,
  )..where((t) => t.id.equals('global'))).getSingleOrNull();
  final rawJson = configRow == null
      ? <String, dynamic>{}
      : (_tryDecodeMap(configRow.payloadJson) ?? <String, dynamic>{});

  final alreadyMigratedVersion =
      (rawJson['schemaMigrationVersion'] as num?)?.toInt() ?? 0;
  if (alreadyMigratedVersion >= 27) return;

  final now = DateTime.now();

  // 1. 幂等迁移旧版 UserProfile 到长期记忆单一事实源
  final existingCompat = <String, String>{
    for (final entry
        in (rawJson['profileCompatEntryIds'] as Map? ?? const {}).entries)
      if (entry.key is String &&
          entry.value is String &&
          (entry.value as String).isNotEmpty)
        entry.key as String: entry.value as String,
  };
  final profileAlreadyMigrated =
      rawJson['profileMigratedToMemory'] as bool? ?? false;

  if (!profileAlreadyMigrated) {
    final rawProfileMap = rawJson['profile'] is Map<String, dynamic>
        ? rawJson['profile'] as Map<String, dynamic>
        : const <String, dynamic>{};
    final migratedIds = <String, String>{...existingCompat};

    for (final spec in _legacyProfileFieldSpecs) {
      final rawValue = (rawProfileMap[spec.field] as String?)?.trim() ?? '';
      if (rawValue.isEmpty) continue;

      final existingEntry =
          await (db.select(db.memoryEntries)
                ..where((t) => t.legacyProfileField.equals(spec.field))
                ..limit(1))
              .getSingleOrNull();
      if (existingEntry != null) {
        migratedIds[spec.field] = existingEntry.id;
        continue;
      }

      final entryId = generateId();
      await db
          .into(db.memoryEntries)
          .insert(
            MemoryEntriesCompanion.insert(
              id: entryId,
              assistantId: const Value(null),
              scopeType: Value(MemoryScopeType.global.name),
              ownerId: const Value(null),
              category: Value(MemoryCategory.fact.name),
              sourceType: Value(MemorySourceType.userExplicit.name),
              sourcesJson: const Value('[]'),
              revision: const Value(1),
              pinned: Value(spec.pinned),
              locked: const Value(true),
              topic: Value(spec.topic),
              legacyProfileField: Value(spec.field),
              legacyConfirmationUnknown: const Value(false),
              confirmedAt: Value(now),
              content: rawValue,
              enabled: const Value(true),
              createdAt: now,
              updatedAt: now,
            ),
          );
      migratedIds[spec.field] = entryId;
    }

    // 校验所有已迁移条目均存在后再清空旧 profile 文本并写迁移标记。
    for (final entryId in migratedIds.values) {
      final verified = await (db.select(
        db.memoryEntries,
      )..where((t) => t.id.equals(entryId))).getSingleOrNull();
      if (verified == null) {
        throw StateError('旧档案迁移校验失败：缺少目标条目 $entryId');
      }
    }
    rawJson['profile'] = const UserProfile().toJson();
    rawJson['profileCompatEntryIds'] = migratedIds;
    rawJson['profileMigratedToMemory'] = true;
  }

  // 2. 按 v26 原实际生效权限拆解后台整理与主会话审批
  final rawGlobalApproval = toolPolicyFromName(
    rawJson['memoryWriteApproval'] as String?,
  );
  final rawDreaming = rawJson['dreaming'] is Map<String, dynamic>
      ? Map<String, dynamic>.from(rawJson['dreaming'] as Map<String, dynamic>)
      : <String, dynamic>{};
  final rawDreamingEnabled = rawDreaming['enabled'] as bool? ?? false;
  final rawWritePolicy = DreamingWritePolicy.fromName(
    rawDreaming['writePolicy'] as String?,
  );

  final bool globalWriteDisabled;
  final MemoryUpdateMode globalUpdateMode;
  var migratedFromBlockedAutoWrite = false;
  if (rawGlobalApproval == ToolPolicy.deny) {
    globalWriteDisabled = true;
    globalUpdateMode = MemoryUpdateMode.explicitOnly;
  } else if (!rawDreamingEnabled) {
    globalWriteDisabled = false;
    globalUpdateMode = MemoryUpdateMode.explicitOnly;
  } else if (rawWritePolicy == DreamingWritePolicy.reviewOnly ||
      rawGlobalApproval == ToolPolicy.ask) {
    globalWriteDisabled = false;
    globalUpdateMode = MemoryUpdateMode.confirmBeforeUpdate;
    migratedFromBlockedAutoWrite =
        rawWritePolicy == DreamingWritePolicy.autoWrite;
  } else {
    globalWriteDisabled = false;
    globalUpdateMode = MemoryUpdateMode.autoUpdate;
  }

  rawJson['memoryWriteDisabled'] = globalWriteDisabled;
  rawDreaming['updateMode'] = globalUpdateMode.name;
  rawDreaming['enabled'] = globalUpdateMode != MemoryUpdateMode.explicitOnly;
  if (migratedFromBlockedAutoWrite) {
    rawDreaming['migratedFromBlockedAutoWrite'] = true;
  }
  rawJson['dreaming'] = rawDreaming;

  // 保留升级库旧有近期会话条数上限（v26 默认 5），新配置才使用 10。
  final rawRecall = rawJson['recall'] is Map<String, dynamic>
      ? Map<String, dynamic>.from(rawJson['recall'] as Map<String, dynamic>)
      : <String, dynamic>{};
  rawRecall.putIfAbsent('recentConversationLimit', () => 5);
  rawJson['recall'] = rawRecall;

  rawJson['schemaMigrationVersion'] = 27;

  await db
      .into(db.personalizationConfigs)
      .insertOnConflictUpdate(
        PersonalizationConfigsCompanion(
          id: const Value('global'),
          payloadJson: Value(jsonEncode(rawJson)),
          updatedAt: Value(now),
        ),
      );

  // 3. 迁移已有助手的 context_policy_json，保留原本更严格的写禁令或确认要求
  final assistantRows = await db
      .customSelect(
        'SELECT id, context_policy_json FROM assistants '
        'WHERE context_policy_json IS NOT NULL',
      )
      .get();
  for (final row in assistantRows) {
    final id = row.read<String>('id');
    final policyRaw = row.readNullable<String>('context_policy_json');
    final map = _tryDecodeMap(policyRaw);
    if (map == null || map.isEmpty) continue;
    if (map.containsKey('backgroundUpdateMode') ||
        map.containsKey('memoryWriteDisabled')) {
      continue;
    }

    var changed = false;
    final aApproval = map['memoryWriteApproval'] is String
        ? toolPolicyFromName(map['memoryWriteApproval'] as String)
        : null;
    final aAutoCons = map['autoConsolidationEnabled'] as bool?;

    if (aApproval == ToolPolicy.deny) {
      map['memoryWriteDisabled'] = true;
      map['backgroundUpdateMode'] = MemoryUpdateMode.explicitOnly.name;
      changed = true;
    } else if (aAutoCons == false) {
      map['backgroundUpdateMode'] = MemoryUpdateMode.explicitOnly.name;
      changed = true;
    } else if (aApproval == ToolPolicy.ask) {
      map['backgroundUpdateMode'] = MemoryUpdateMode.confirmBeforeUpdate.name;
      changed = true;
    }

    if (changed) {
      await db.customStatement(
        'UPDATE assistants SET context_policy_json = ? WHERE id = ?',
        [jsonEncode(map), id],
      );
    }
  }
}

bool _readBool(QueryRow row, String key) {
  final raw = row.data[key];
  if (raw is bool) return raw;
  if (raw is num) return raw != 0;
  return false;
}

int? _readEpochMs(Object? raw) {
  if (raw == null) return null;
  if (raw is DateTime) return raw.millisecondsSinceEpoch;
  if (raw is num) {
    final v = raw.toInt();
    // Drift 默认按秒存储 DateTime；兼容毫秒值。
    return v.abs() < 100000000000 ? v * 1000 : v;
  }
  if (raw is String) {
    final parsed = DateTime.tryParse(raw);
    return parsed?.millisecondsSinceEpoch;
  }
  return null;
}

Map<String, dynamic>? _tryDecodeMap(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  try {
    final decoded = jsonDecode(raw);
    return decoded is Map<String, dynamic> ? decoded : null;
  } on Object {
    return null;
  }
}

List<String> _decodeIdList(String raw) {
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return const [];
    return [
      for (final item in decoded)
        if (item is String && item.isNotEmpty) item,
    ];
  } on Object {
    return const [];
  }
}

Map<String, int> _decodeRevMap(String raw) {
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return const {};
    return {
      for (final entry in decoded.entries)
        if (entry.key is String && entry.value is num)
          entry.key as String: (entry.value as num).toInt(),
    };
  } on Object {
    return const {};
  }
}
