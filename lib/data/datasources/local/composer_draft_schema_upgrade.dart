import 'dart:convert';

import 'package:drift/drift.dart';

import '../../models/model_selection.dart';
import 'app_database.dart';

/// Schema 25 → 26 保数据升级：
/// - 新增 `composer_drafts`（聊天输入栏未发送草稿表，按会话槽位隔离并随加密库持久化）；
/// - 为旧库中尚未固化模型选择（`selection_json IS NULL`）且不依赖助手默认模型的已有会话，
///   按其最近一次顶层运行记录回填 `selection_json`，避免在其他会话切换模型后串改旧会话模型。
Future<void> upgradeComposerDraftSchema(
  AppDatabase db,
  Migrator migrator,
) async {
  final existingTables = {
    for (final row
        in await db
            .customSelect("SELECT name FROM sqlite_master WHERE type = 'table'")
            .get())
      row.read<String>('name'),
  };
  if (!existingTables.contains('composer_drafts')) {
    await migrator.createTable(db.composerDrafts);
  }
  await _backfillLegacyConversationModelSelections(db);
}

Future<void> _backfillLegacyConversationModelSelections(AppDatabase db) async {
  final conversations = await (db.select(
    db.conversations,
  )..where((t) => t.selectionJson.isNull())).get();
  if (conversations.isEmpty) return;

  final assistantsWithDefault = <String>{
    for (final row in await db.select(db.assistants).get())
      if (row.defaultSelectionJson != null &&
          row.defaultSelectionJson!.trim().isNotEmpty)
        row.id,
  };
  final existingProfileIds = <String>{
    for (final row in await db.select(db.providerProfiles).get()) row.id,
  };
  if (existingProfileIds.isEmpty) return;

  final topLevelRuns =
      await (db.select(db.agentRuns)
            ..where((t) => t.parentRunId.isNull())
            ..orderBy([
              (t) => OrderingTerm.desc(t.createdAt),
              (t) => OrderingTerm.desc(t.id),
            ]))
          .get();
  final latestSelectionByConversation = <String, ModelSelection>{};
  for (final run in topLevelRuns) {
    if (latestSelectionByConversation.containsKey(run.conversationId)) {
      continue;
    }
    final parsed = _extractRunModelSelection(run.configurationJson);
    if (parsed == null || !existingProfileIds.contains(parsed.profileId)) {
      continue;
    }
    latestSelectionByConversation[run.conversationId] = parsed;
  }
  if (latestSelectionByConversation.isEmpty) return;

  for (final conv in conversations) {
    // 绑定了自带默认模型助手的会话继续沿用助手默认值，不提前固化覆盖。
    if (conv.assistantId != null &&
        assistantsWithDefault.contains(conv.assistantId)) {
      continue;
    }
    final selection = latestSelectionByConversation[conv.id];
    if (selection == null) continue;
    await (db.update(
      db.conversations,
    )..where((t) => t.id.equals(conv.id) & t.selectionJson.isNull())).write(
      ConversationsCompanion(
        selectionJson: Value(jsonEncode(selection.toJson())),
      ),
    );
  }
}

ModelSelection? _extractRunModelSelection(String configurationJson) {
  try {
    final decoded = jsonDecode(configurationJson);
    if (decoded is! Map<String, dynamic>) return null;
    final raw = decoded['modelSelection'];
    if (raw is! Map<String, dynamic>) return null;
    final parsed = ModelSelection.fromJson(raw);
    if (parsed.profileId.isEmpty || parsed.modelId.isEmpty) return null;
    // 只回填会话级模型身份与推理等级，不把某次运行快照里的采样参数固死到会话覆盖。
    return ModelSelection(
      profileId: parsed.profileId,
      modelId: parsed.modelId,
      reasoningEffort: parsed.reasoningEffort,
    );
  } on Object {
    return null;
  }
}
