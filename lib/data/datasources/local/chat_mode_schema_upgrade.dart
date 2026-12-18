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

  // 5. 为升级前已存在兄弟分叉的消息树回填独立的持久 branch_id 与 conversation_branches 血缘记录，
  // 保持首条主干分支留在根分支 '' 以无缝对齐既有 generated_ui_states。
  await _backfillLegacySiblingBranches(db);
}

Future<void> _backfillLegacySiblingBranches(AppDatabase db) async {
  final branchRows = await db.select(db.conversationBranches).get();
  final existingBranchIds = {for (final b in branchRows) b.id};
  final existingConvBranches = {for (final b in branchRows) b.conversationId};

  final allMessages =
      await (db.select(db.messages)..orderBy([
            (t) => OrderingTerm.asc(t.conversationId),
            (t) => OrderingTerm.asc(t.createdAt),
            (t) => OrderingTerm.asc(t.id),
          ]))
          .get();
  if (allMessages.isEmpty) return;

  final byConversation = <String, List<MessageRow>>{};
  for (final row in allMessages) {
    (byConversation[row.conversationId] ??= []).add(row);
  }

  for (final entry in byConversation.entries) {
    final convId = entry.key;
    final rows = entry.value;
    // 若该会话已存在分支血缘或已有非空 branch_id，视为已迁移完毕，跳过避免改写现网身份。
    if (existingConvBranches.contains(convId) ||
        rows.any((r) => r.branchId.isNotEmpty)) {
      continue;
    }
    final childrenByParent = <String?, List<MessageRow>>{};
    for (final row in rows) {
      (childrenByParent[row.parentId] ??= []).add(row);
    }
    final hasFork = childrenByParent.values.any((list) => list.length > 1);
    if (!hasFork) continue;

    final assignedBranch = <String, String>{};
    final newBranches = <ConversationBranchesCompanion>[];

    void assignSubtree(MessageRow node, String branchId) {
      assignedBranch[node.id] = branchId;
      final children = childrenByParent[node.id];
      if (children == null || children.isEmpty) return;
      // 首个子节点延续父分支；第 2 个起为分叉兄弟分配稳定独立的持久分支 ID。
      assignSubtree(children.first, branchId);
      for (var i = 1; i < children.length; i++) {
        final sibling = children[i];
        final nextBranchId = 'br_legacy_${sibling.id}';
        if (existingBranchIds.add(nextBranchId)) {
          newBranches.add(
            ConversationBranchesCompanion.insert(
              id: nextBranchId,
              conversationId: convId,
              parentBranchId: Value(branchId),
              forkAfterMessageId: Value(node.id),
              rootMessageId: Value(sibling.id),
              createdAt: sibling.createdAt,
            ),
          );
        }
        assignSubtree(sibling, nextBranchId);
      }
    }

    final roots = childrenByParent[null] ?? const <MessageRow>[];
    if (roots.isNotEmpty) {
      assignSubtree(roots.first, '');
      for (var i = 1; i < roots.length; i++) {
        final siblingRoot = roots[i];
        final nextBranchId = 'br_legacy_${siblingRoot.id}';
        if (existingBranchIds.add(nextBranchId)) {
          newBranches.add(
            ConversationBranchesCompanion.insert(
              id: nextBranchId,
              conversationId: convId,
              parentBranchId: const Value(''),
              forkAfterMessageId: const Value(null),
              rootMessageId: Value(siblingRoot.id),
              createdAt: siblingRoot.createdAt,
            ),
          );
        }
        assignSubtree(siblingRoot, nextBranchId);
      }
    }

    if (newBranches.isEmpty) continue;
    await db.transaction(() async {
      for (final branch in newBranches) {
        await db
            .into(db.conversationBranches)
            .insert(branch, mode: InsertMode.insertOrIgnore);
      }
      for (final row in rows) {
        final next = assignedBranch[row.id];
        if (next != null && next != row.branchId) {
          await (db.update(db.messages)..where((t) => t.id.equals(row.id)))
              .write(MessagesCompanion(branchId: Value(next)));
        }
      }
    });
  }
}
