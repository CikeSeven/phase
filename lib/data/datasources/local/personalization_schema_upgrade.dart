import 'package:drift/drift.dart';

import 'app_database.dart';
import 'memory_search_fts.dart';

/// Schema 22 → 23 保数据升级：
/// - 扩展 `assistants`（头像、简介、身份、人格、风格覆盖、精细上下文策略）；
/// - 扩展 `conversations`（临时会话标记、会话级临时上下文收紧策略）；
/// - 扩展 `projects`（项目描述与项目级上下文指令）；
/// - 扩展 `memory_entries`（显式作用域、归属 ID、分类、来源类型、多来源、版本号、置顶、有效期、确认时间、可选向量）；
/// - 新增 `personalization_configs`、`memory_summaries`、`memory_suppressions`、
///   `memory_change_logs`、`memory_consolidation_checkpoints`、`memory_consolidation_jobs`；
/// - 建表并回填长期记忆 CJK FTS5 索引；
/// - 保留已有助手的旧版 `memory_scope` 权限边界，不默认扩大任何访问范围。
Future<void> upgradePersonalizationSchema(
  AppDatabase db,
  Migrator migrator,
) async {
  Future<Set<String>> tableColumns(String table) async => {
    for (final row
        in await db.customSelect('PRAGMA table_info("$table")').get())
      row.read<String>('name'),
  };

  // 1. Assistants
  final assistantCols = await tableColumns('assistants');
  if (!assistantCols.contains('avatar')) {
    await migrator.addColumn(db.assistants, db.assistants.avatar);
  }
  if (!assistantCols.contains('bio')) {
    await migrator.addColumn(db.assistants, db.assistants.bio);
  }
  if (!assistantCols.contains('identity')) {
    await migrator.addColumn(db.assistants, db.assistants.identity);
  }
  if (!assistantCols.contains('persona')) {
    await migrator.addColumn(db.assistants, db.assistants.persona);
  }
  if (!assistantCols.contains('style_override')) {
    await migrator.addColumn(db.assistants, db.assistants.styleOverride);
  }
  if (!assistantCols.contains('context_policy_json')) {
    await migrator.addColumn(db.assistants, db.assistants.contextPolicyJson);
  }

  // 2. Conversations
  final conversationCols = await tableColumns('conversations');
  if (!conversationCols.contains('is_temporary')) {
    await migrator.addColumn(db.conversations, db.conversations.isTemporary);
  }
  if (!conversationCols.contains('session_context_policy_json')) {
    await migrator.addColumn(
      db.conversations,
      db.conversations.sessionContextPolicyJson,
    );
  }

  // 3. Projects
  final projectCols = await tableColumns('projects');
  if (!projectCols.contains('description')) {
    await migrator.addColumn(db.projects, db.projects.description);
  }
  if (!projectCols.contains('instructions')) {
    await migrator.addColumn(db.projects, db.projects.instructions);
  }

  // 4. MemoryEntries
  final memoryCols = await tableColumns('memory_entries');
  if (!memoryCols.contains('scope_type')) {
    await migrator.addColumn(db.memoryEntries, db.memoryEntries.scopeType);
  }
  if (!memoryCols.contains('owner_id')) {
    await migrator.addColumn(db.memoryEntries, db.memoryEntries.ownerId);
  }
  if (!memoryCols.contains('category')) {
    await migrator.addColumn(db.memoryEntries, db.memoryEntries.category);
  }
  if (!memoryCols.contains('source_type')) {
    await migrator.addColumn(db.memoryEntries, db.memoryEntries.sourceType);
  }
  if (!memoryCols.contains('sources_json')) {
    await migrator.addColumn(db.memoryEntries, db.memoryEntries.sourcesJson);
  }
  if (!memoryCols.contains('revision')) {
    await migrator.addColumn(db.memoryEntries, db.memoryEntries.revision);
  }
  if (!memoryCols.contains('pinned')) {
    await migrator.addColumn(db.memoryEntries, db.memoryEntries.pinned);
  }
  if (!memoryCols.contains('expires_at')) {
    await migrator.addColumn(db.memoryEntries, db.memoryEntries.expiresAt);
  }
  if (!memoryCols.contains('confirmed_at')) {
    await migrator.addColumn(db.memoryEntries, db.memoryEntries.confirmedAt);
  }
  if (!memoryCols.contains('embedding_json')) {
    await migrator.addColumn(db.memoryEntries, db.memoryEntries.embeddingJson);
  }

  // 回填旧记忆条目的显式作用域、归属 ID、来源类型与多来源列表，不扩大既有作用域。
  await db.customStatement(
    'UPDATE memory_entries '
    "SET scope_type = CASE WHEN assistant_id IS NULL THEN 'global' ELSE 'assistant' END, "
    'owner_id = assistant_id, '
    "source_type = CASE WHEN source_message_id IS NOT NULL THEN 'modelExplicitTool' ELSE 'userEdited' END, "
    'confirmed_at = COALESCE(confirmed_at, created_at) '
    'WHERE owner_id IS NULL AND assistant_id IS NOT NULL '
    "OR (scope_type = 'global' AND assistant_id IS NOT NULL)",
  );
  await db.customStatement(
    'UPDATE memory_entries '
    "SET source_type = 'modelExplicitTool' "
    "WHERE source_message_id IS NOT NULL AND source_type = 'userEdited'",
  );
  await db.customStatement(
    'UPDATE memory_entries '
    'SET confirmed_at = created_at '
    "WHERE confirmed_at IS NULL AND source_type IN ('userExplicit', 'userEdited', 'modelExplicitTool')",
  );

  // 5. 新增持久化表（幂等创建）。
  final existingTables = {
    for (final row
        in await db
            .customSelect("SELECT name FROM sqlite_master WHERE type = 'table'")
            .get())
      row.read<String>('name'),
  };
  if (!existingTables.contains('personalization_configs')) {
    await migrator.createTable(db.personalizationConfigs);
  }
  if (!existingTables.contains('memory_summaries')) {
    await migrator.createTable(db.memorySummaries);
  }
  if (!existingTables.contains('memory_suppressions')) {
    await migrator.createTable(db.memorySuppressions);
  }
  if (!existingTables.contains('memory_change_logs')) {
    await migrator.createTable(db.memoryChangeLogs);
  }
  if (!existingTables.contains('memory_consolidation_checkpoints')) {
    await migrator.createTable(db.memoryConsolidationCheckpoints);
  }
  if (!existingTables.contains('memory_consolidation_jobs')) {
    await migrator.createTable(db.memoryConsolidationJobs);
  }

  // 6. 建表并回填长期记忆 FTS5 索引。
  await ensureMemorySearchFtsTables(db);
  await backfillMemorySearchFts(db);
}
