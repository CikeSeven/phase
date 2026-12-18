import 'dart:convert';

import 'package:drift/drift.dart';

import 'app_database.dart';

/// Schema v28 → v29 保数据升级：
/// 1. 为 `memory_consolidation_checkpoints` 补齐持久化待整理水位、到期时间与失败重试冷却列；
/// 2. 保留旧用户已保存的 `recall.recentConversationLimit`（v28 默认 10，显式值原样保留），
///    让新配置使用默认的 40 候选上限（手动上限 100）。
Future<void> upgradeMemoryV29Schema(AppDatabase db, Migrator migrator) async {
  final checkpointCols = {
    for (final row
        in await db
            .customSelect(
              'PRAGMA table_info("memory_consolidation_checkpoints")',
            )
            .get())
      row.read<String>('name'),
  };
  if (!checkpointCols.contains('pending_last_message_id')) {
    await migrator.addColumn(
      db.memoryConsolidationCheckpoints,
      db.memoryConsolidationCheckpoints.pendingLastMessageId,
    );
  }
  if (!checkpointCols.contains('pending_message_count')) {
    await migrator.addColumn(
      db.memoryConsolidationCheckpoints,
      db.memoryConsolidationCheckpoints.pendingMessageCount,
    );
  }
  if (!checkpointCols.contains('due_at')) {
    await migrator.addColumn(
      db.memoryConsolidationCheckpoints,
      db.memoryConsolidationCheckpoints.dueAt,
    );
  }
  if (!checkpointCols.contains('last_activity_at')) {
    await migrator.addColumn(
      db.memoryConsolidationCheckpoints,
      db.memoryConsolidationCheckpoints.lastActivityAt,
    );
  }
  if (!checkpointCols.contains('failed_batch_hash')) {
    await migrator.addColumn(
      db.memoryConsolidationCheckpoints,
      db.memoryConsolidationCheckpoints.failedBatchHash,
    );
  }
  if (!checkpointCols.contains('consecutive_failures')) {
    await migrator.addColumn(
      db.memoryConsolidationCheckpoints,
      db.memoryConsolidationCheckpoints.consecutiveFailures,
    );
  }
  if (!checkpointCols.contains('next_retry_at')) {
    await migrator.addColumn(
      db.memoryConsolidationCheckpoints,
      db.memoryConsolidationCheckpoints.nextRetryAt,
    );
  }
  if (!checkpointCols.contains('last_failure_reason')) {
    await migrator.addColumn(
      db.memoryConsolidationCheckpoints,
      db.memoryConsolidationCheckpoints.lastFailureReason,
    );
  }

  // 保留旧用户在 v28 之前的近期会话条数配置（未显式写入时固化为旧默认值 10，已有显式值原样保留）。
  final configRows = await db
      .customSelect(
        "SELECT id, payload_json, updated_at FROM personalization_configs WHERE id = 'global'",
      )
      .get();
  if (configRows.isNotEmpty) {
    final row = configRows.first;
    final rawPayload = row.read<String>('payload_json');
    Map<String, dynamic>? decoded;
    try {
      final parsed = jsonDecode(rawPayload);
      if (parsed is Map) decoded = Map<String, dynamic>.from(parsed);
    } on FormatException {
      decoded = null;
    }
    if (decoded != null) {
      final rawRecall = decoded['recall'] is Map
          ? Map<String, dynamic>.from(decoded['recall'] as Map)
          : <String, dynamic>{};
      if (!rawRecall.containsKey('recentConversationLimit')) {
        rawRecall['recentConversationLimit'] = 10;
        decoded['recall'] = rawRecall;
        await db
            .into(db.personalizationConfigs)
            .insertOnConflictUpdate(
              PersonalizationConfigsCompanion(
                id: const Value('global'),
                payloadJson: Value(jsonEncode(decoded)),
                updatedAt: Value(DateTime.now()),
              ),
            );
      }
    }
  }
}
