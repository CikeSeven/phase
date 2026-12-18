import 'package:drift/drift.dart';

import 'app_database.dart';

/// Schema 24 → 25 保数据升级：
/// - `conversations` 新增 `conversation_mode`（历史旧会话默认回填 `agent` 保留既有行为）；
/// - `messages` 新增 `branch_id`（既有消息归属根分支 `''`，与历史 `generated_ui_states` 零成本对齐）；
/// - `assistants` 新增 `behavior_template_config_json`（可空，默认继承内置模板）与 `writing_block_enabled`（默认启用）；
/// - 新增 `conversation_branches`（持久化分支血缘表，杜绝 `branchScopeKey` 漂移）；
/// - 新增 `writing_block_states`（原生可编辑文案块草稿、版本链与并发冲突记录）；
/// - 新增 `queued_chat_messages`（Steer / Queue 持久化队列，支持重启安全挂起恢复与幂等防重）。
Future<void> upgradeChatModeSchema(AppDatabase db, Migrator migrator) async {
  Future<Set<String>> tableColumns(String table) async => {
    for (final row
        in await db.customSelect('PRAGMA table_info("$table")').get())
      row.read<String>('name'),
  };

  // 1. Conversations
  final convCols = await tableColumns('conversations');
  if (!convCols.contains('conversation_mode')) {
    await migrator.addColumn(
      db.conversations,
      db.conversations.conversationMode,
    );
  }

  // 2. Messages
  final msgCols = await tableColumns('messages');
  if (!msgCols.contains('branch_id')) {
    await migrator.addColumn(db.messages, db.messages.branchId);
  }

  // 3. Assistants
  final assistantCols = await tableColumns('assistants');
  if (!assistantCols.contains('behavior_template_config_json')) {
    await migrator.addColumn(
      db.assistants,
      db.assistants.behaviorTemplateConfigJson,
    );
  }
  if (!assistantCols.contains('writing_block_enabled')) {
    await migrator.addColumn(db.assistants, db.assistants.writingBlockEnabled);
  }

  // 4. 新增持久化表（幂等创建）。
  final existingTables = {
    for (final row
        in await db
            .customSelect("SELECT name FROM sqlite_master WHERE type = 'table'")
            .get())
      row.read<String>('name'),
  };
  if (!existingTables.contains('conversation_branches')) {
    await migrator.createTable(db.conversationBranches);
  }
  if (!existingTables.contains('writing_block_states')) {
    await migrator.createTable(db.writingBlockStates);
  }
  if (!existingTables.contains('queued_chat_messages')) {
    await migrator.createTable(db.queuedChatMessages);
  }
}
