import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../core/error/failure.dart';
import '../../core/utils/id.dart';
import '../datasources/local/app_database.dart';
import '../datasources/local/conversation_search_fts.dart';
import '../datasources/local/memory_search_fts.dart';
import '../models/memory_consolidation.dart';
import '../models/memory_entry.dart';
import '../models/memory_vector_codec.dart';
import '../models/personalization.dart';

part 'memory_repository.g.dart';

/// 带相关性得分的长期记忆检索结果（供主动上下文感知与工具展示排序）。
class ScoredMemoryHit {
  const ScoredMemoryHit({
    required this.entry,
    required this.score,
    required this.matchedByFts,
    this.lexicalScore = 0.0,
    this.semanticScore,
  });

  final MemoryEntry entry;
  final double score;
  final bool matchedByFts;
  final double lexicalScore;
  final double? semanticScore;
}

/// 长期记忆核心仓储：权限优先检索、乐观锁事务修改、FTS5 同步维护与派生摘要/任务失效。
///
/// 职责边界：
/// - 输入：记忆条目的读写请求、作用域授权边界、版本号与检索查询；
/// - 输出：类型化的 [MemoryEntry] 列表、带分数检索结果与冲突匹配；
/// - 副作用：在同一事务内维护 `memory_entries`、`memory_search_fts`、`memory_summaries`、`memory_change_logs` 与待审批整理任务失效。
class MemoryRepository {
  MemoryRepository(this.db);
  final AppDatabase db;

  /// 默认撤销快照保留时长（30 天）；超期后仅销毁可恢复快照，保留审计元数据。
  static const defaultUndoRetention = Duration(days: 30);

  /// 加密库内最多保留的带可恢复快照日志条数；超限时自动裁剪最旧快照，保留审计元数据。
  static const maxRetainedUndoSnapshots = 500;

  static const _globalPersonalizationConfigId = 'global';
  static const _suppressedHistoryPlaceholder = '已遗忘（历史摘要已清除）';

  Stream<List<MemoryEntry>> watch() async* {
    try {
      yield* (db.select(db.memoryEntries)..orderBy([
            (t) => OrderingTerm.desc(t.pinned),
            (t) => OrderingTerm.desc(t.updatedAt),
          ]))
          .watch()
          .map((rows) => rows.map(memoryEntryFromRow).toList());
    } on Failure {
      rethrow;
    } on Exception catch (e) {
      throw StorageFailure('读取记忆失败', cause: e);
    }
  }

  Future<MemoryEntry?> getById(String id) => _guard(() async {
    final row = await (db.select(
      db.memoryEntries,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    return row == null ? null : memoryEntryFromRow(row);
  });

  Future<List<MemoryEntry>> listAll() => _guard(() async {
    final rows =
        await (db.select(db.memoryEntries)..orderBy([
              (t) => OrderingTerm.desc(t.pinned),
              (t) => OrderingTerm.desc(t.updatedAt),
            ]))
            .get();
    return rows.map(memoryEntryFromRow).toList();
  });

  /// 仅返回指定授权作用域内、已启用且未过期的记忆条目。
  Future<List<MemoryEntry>> listAuthorized({
    required MemoryAccessScope scope,
    String? assistantId,
    String? projectId,
    MemoryCategory? category,
    bool includeExpired = false,
    DateTime? now,
  }) => _guard(() async {
    if (scope == MemoryAccessScope.none) return const [];
    final rows = await _queryAuthorizedRows(
      scope: scope,
      assistantId: assistantId,
      projectId: projectId,
      category: category,
    );
    final current = now ?? DateTime.now();
    return [
      for (final row in rows)
        if (includeExpired || !memoryEntryFromRow(row).isExpiredAt(current))
          memoryEntryFromRow(row),
    ];
  });

  /// 按旧版档案兼容映射读取当前仍有效且仍归属对应字段的全局记忆条目（绝不放宽至普通全局搜索）。
  Future<Map<String, MemoryEntry>> listLegacyProfileCompatEntries(
    Map<String, String> compatIds, {
    DateTime? now,
  }) => _guard(() async {
    final normalized = <String, String>{
      for (final entry in compatIds.entries)
        if (entry.key.trim().isNotEmpty && entry.value.trim().isNotEmpty)
          entry.key.trim(): entry.value.trim(),
    };
    if (normalized.isEmpty) return const {};
    final rows =
        await (db.select(db.memoryEntries)..where(
              (t) =>
                  t.id.isIn(normalized.values.toSet().toList()) &
                  t.enabled.equals(true),
            ))
            .get();
    final byId = {for (final row in rows) row.id: memoryEntryFromRow(row)};
    final current = now ?? DateTime.now();
    final result = <String, MemoryEntry>{};
    for (final pair in normalized.entries) {
      final entry = byId[pair.value];
      if (entry == null ||
          !entry.enabled ||
          entry.isExpiredAt(current) ||
          entry.scopeType != MemoryScopeType.global ||
          entry.legacyProfileField != pair.key) {
        continue;
      }
      result[pair.key] = entry;
    }
    return result;
  });

  /// 条件写回异步生成的稠密向量：事务内复核 ID、版本、正文指纹、启用态与有效期；
  /// 仅更新向量列并清空兼容 `embedding_json`，绝不修改业务版本、确认态、摘要或变更日志。
  Future<bool> updateEmbeddingIfFresh({
    required String id,
    required int expectedRevision,
    required String expectedContentHash,
    required List<double> vector,
    required String modelKey,
    DateTime? updatedAt,
    DateTime? now,
  }) => _guard(() async {
    final trimmedModelKey = modelKey.trim();
    final trimmedHash = expectedContentHash.trim();
    if (trimmedModelKey.isEmpty || trimmedHash.isEmpty) return false;
    final blob = encodeFloat32VectorBlob(vector);
    if (blob == null) return false;
    return db.transaction(() async {
      final row = await (db.select(
        db.memoryEntries,
      )..where((t) => t.id.equals(id))).getSingleOrNull();
      if (row == null) return false;
      final existing = memoryEntryFromRow(row);
      final current = now ?? DateTime.now();
      if (existing.revision != expectedRevision ||
          !existing.enabled ||
          existing.isExpiredAt(current) ||
          existing.canonicalEmbeddingContentHash != trimmedHash) {
        return false;
      }
      final affected =
          await (db.update(db.memoryEntries)..where(
                (t) =>
                    t.id.equals(id) &
                    t.revision.equals(expectedRevision) &
                    t.enabled.equals(true),
              ))
              .write(
                MemoryEntriesCompanion(
                  embeddingBlob: Value(blob),
                  embeddingJson: const Value(null),
                  embeddingModelKey: Value(trimmedModelKey),
                  embeddingDim: Value(vector.length),
                  embeddingContentHash: Value(trimmedHash),
                  embeddingUpdatedAt: Value(updatedAt ?? current),
                ),
              );
      return affected == 1;
    });
  });

  Future<MemoryEntry> add({
    required String content,
    String? assistantId,
    String? sourceRunId,
    String? sourceMessageId,
    String? sourceConversationId,
    MemoryScopeType? scopeType,
    String? ownerId,
    MemoryCategory category = MemoryCategory.fact,
    MemorySourceType? sourceType,
    List<MemorySourceRef> sources = const [],
    bool enabled = true,
    bool pinned = false,
    bool locked = false,
    String topic = '',
    String? legacyProfileField,
    DateTime? expiresAt,
    DateTime? confirmedAt,
    List<double>? embedding,
    String? embeddingModelKey,
    int? embeddingDim,
    String? embeddingContentHash,
    DateTime? embeddingUpdatedAt,
    bool checkSuppression = false,
    bool clearMatchingSuppression = false,
    String? operationId,
    String? batchId,
    DateTime? undoExpiresAt,
    String actor = 'user',
  }) => _guard(() async {
    _validate(content);
    final resolved = _resolveScopeAndOwner(
      scopeType: scopeType,
      ownerId: ownerId,
      assistantId: assistantId,
    );
    final now = DateTime.now();
    final trimmed = content.trim();
    final trimmedTopic = topic.trim();
    final resolvedSourceType =
        sourceType ??
        (sourceMessageId != null
            ? MemorySourceType.modelExplicitTool
            : MemorySourceType.userEdited);
    final mergedSources = _normalizeSources(
      sources,
      conversationId: sourceConversationId,
      messageId: sourceMessageId,
      runId: sourceRunId,
      recordedAt: now,
    );
    // 确认仅属于当前事实版本：只有显式传入 confirmedAt 或用户直接录入/手改才写入确认时间。
    final effectiveConfirmedAt =
        confirmedAt ?? (resolvedSourceType.isUserOrigin ? now : null);
    final canonicalHash = computeMemoryEmbeddingContentHash(
      content: trimmed,
      topic: trimmedTopic,
    );
    final incomingVector = _resolveMatchingVector(
      embedding: embedding,
      modelKey: embeddingModelKey,
      dim: embeddingDim,
      contentHash: embeddingContentHash,
      expectedContentHash: canonicalHash,
      updatedAt: embeddingUpdatedAt ?? now,
    );
    final entry = MemoryEntry(
      id: generateId(),
      content: trimmed,
      assistantId: resolved.assistantId,
      scopeType: resolved.scopeType,
      ownerId: resolved.ownerId,
      category: category,
      sourceType: resolvedSourceType,
      sourceMessageId:
          sourceMessageId ??
          mergedSources
              .where((s) => s.messageId != null)
              .firstOrNull
              ?.messageId,
      sourceRunId:
          sourceRunId ??
          mergedSources.where((s) => s.runId != null).firstOrNull?.runId,
      sources: mergedSources,
      revision: 1,
      pinned: pinned,
      locked: locked,
      topic: trimmedTopic,
      legacyProfileField: legacyProfileField,
      legacyConfirmationUnknown: false,
      expiresAt: expiresAt,
      confirmedAt: effectiveConfirmedAt,
      embedding: incomingVector?.vector,
      embeddingModelKey: incomingVector?.modelKey,
      embeddingDim: incomingVector?.dim,
      embeddingContentHash: incomingVector?.contentHash,
      embeddingUpdatedAt: incomingVector?.updatedAt,
      enabled: enabled,
      createdAt: now,
      updatedAt: now,
    );
    final opId = operationId ?? generateId();
    final effectiveUndoExpiresAt =
        undoExpiresAt ?? now.add(defaultUndoRetention);
    await db.transaction(() async {
      if (checkSuppression || clearMatchingSuppression) {
        await _enforceSuppressionGateTx(
          content: trimmed,
          scopeType: resolved.scopeType,
          ownerId: resolved.ownerId,
          sourceMessageIds: [
            for (final s in mergedSources)
              if (s.messageId != null) s.messageId!,
          ],
          clearMatchingSuppression: clearMatchingSuppression,
        );
      }
      await db.into(db.memoryEntries).insert(entryCompanion(entry));
      await upsertMemorySearchFts(
        db,
        memoryId: entry.id,
        content: entry.content,
        topic: entry.topic,
        enabled: entry.enabled,
      );
      await invalidateSummariesTx(resolved.scopeType, resolved.ownerId);
      await recordChangeLogTx(
        memoryId: entry.id,
        action: actor == 'import' ? 'import' : 'create',
        actor: actor,
        scopeType: resolved.scopeType,
        ownerId: resolved.ownerId,
        newRevision: 1,
        batchId: batchId,
        operationId: opId,
        afterSnapshot: entry.toSnapshotJson(),
        undoExpiresAt: effectiveUndoExpiresAt,
        summary: _truncateSummary(trimmed),
        createdAt: now,
      );
    });
    return entry;
  });

  /// UPDATE 而不是 upsert：被删除的条目不会被迟到编辑重新创建，并可选强制乐观锁版本号、锁定与抑制校验。
  Future<MemoryEntry> update(
    String id, {
    String? content,
    bool? enabled,
    MemoryCategory? category,
    bool? pinned,
    bool? locked,
    String? topic,
    DateTime? expiresAt,
    bool clearExpiresAt = false,
    List<MemorySourceRef>? appendSources,
    MemorySourceType? sourceType,
    DateTime? confirmedAt,
    bool clearConfirmedAt = false,
    List<double>? embedding,
    String? embeddingModelKey,
    int? embeddingDim,
    String? embeddingContentHash,
    DateTime? embeddingUpdatedAt,
    int? expectedRevision,
    MemoryScopeType? expectedScopeType,
    String? expectedOwnerId,
    bool respectLock = false,
    bool checkSuppression = false,
    bool clearMatchingSuppression = false,
    String? excludeConsolidationJobId,
    String? excludeConsolidationOpId,
    String? operationId,
    String? batchId,
    DateTime? undoExpiresAt,
    String actor = 'user',
    String action = 'update',
  }) => _guard(() async {
    if (content != null) _validate(content);
    return db.transaction(
      () => updateEntryTx(
        id,
        content: content,
        enabled: enabled,
        category: category,
        pinned: pinned,
        locked: locked,
        topic: topic,
        expiresAt: expiresAt,
        clearExpiresAt: clearExpiresAt,
        appendSources: appendSources,
        sourceType: sourceType,
        confirmedAt: confirmedAt,
        clearConfirmedAt: clearConfirmedAt,
        embedding: embedding,
        embeddingModelKey: embeddingModelKey,
        embeddingDim: embeddingDim,
        embeddingContentHash: embeddingContentHash,
        embeddingUpdatedAt: embeddingUpdatedAt,
        expectedRevision: expectedRevision,
        expectedScopeType: expectedScopeType,
        expectedOwnerId: expectedOwnerId,
        respectLock: respectLock,
        checkSuppression: checkSuppression,
        clearMatchingSuppression: clearMatchingSuppression,
        excludeConsolidationJobId: excludeConsolidationJobId,
        excludeConsolidationOpId: excludeConsolidationOpId,
        operationId: operationId,
        batchId: batchId,
        undoExpiresAt: undoExpiresAt,
        actor: actor,
        action: action,
      ),
    );
  });

  /// 事务内更新单条记忆的核心原语（供 [update] 与多来源批量提交共用）。
  Future<MemoryEntry> updateEntryTx(
    String id, {
    String? content,
    bool? enabled,
    MemoryCategory? category,
    bool? pinned,
    bool? locked,
    String? topic,
    DateTime? expiresAt,
    bool clearExpiresAt = false,
    List<MemorySourceRef>? appendSources,
    MemorySourceType? sourceType,
    DateTime? confirmedAt,
    bool clearConfirmedAt = false,
    List<double>? embedding,
    String? embeddingModelKey,
    int? embeddingDim,
    String? embeddingContentHash,
    DateTime? embeddingUpdatedAt,
    int? expectedRevision,
    MemoryScopeType? expectedScopeType,
    String? expectedOwnerId,
    bool respectLock = false,
    bool checkSuppression = false,
    bool clearMatchingSuppression = false,
    String? excludeConsolidationJobId,
    String? excludeConsolidationOpId,
    String? operationId,
    String? batchId,
    DateTime? undoExpiresAt,
    String actor = 'user',
    String action = 'update',
    DateTime? now,
  }) async {
    if (content != null) _validate(content);
    final row = await (db.select(
      db.memoryEntries,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row == null) throw const OperationFailure('记忆已删除');
    final existing = memoryEntryFromRow(row);
    _assertRevisionAndScope(
      existing,
      expectedRevision: expectedRevision,
      expectedScopeType: expectedScopeType,
      expectedOwnerId: expectedOwnerId,
    );
    if (respectLock && existing.locked) {
      throw const OperationFailure('该记忆已锁定，后台无法修改');
    }

    final current = now ?? DateTime.now();
    final nextContent = content?.trim() ?? existing.content;
    final nextTopic = topic?.trim() ?? existing.topic;
    final contentChanged = content != null && nextContent != existing.content;
    final topicChanged = topic != null && nextTopic != existing.topic;
    final nextEnabled = enabled ?? existing.enabled;
    final nextCategory = category ?? existing.category;
    final nextPinned = pinned ?? existing.pinned;
    final nextLocked = locked ?? existing.locked;
    final nextExpiresAt = clearExpiresAt
        ? null
        : (expiresAt ?? existing.expiresAt);
    final nextSourceType = sourceType ?? existing.sourceType;
    final nextSources = appendSources == null || appendSources.isEmpty
        ? existing.sources
        : _mergeSourceLists(existing.sources, appendSources);

    // 修改正文或重新启用时在写入事务内复查遗忘抑制，命中且未获明确解除时拒绝写入。
    if ((checkSuppression || clearMatchingSuppression) &&
        (contentChanged || (nextEnabled && !existing.enabled))) {
      await _enforceSuppressionGateTx(
        content: nextContent,
        scopeType: existing.scopeType,
        ownerId: existing.ownerId,
        sourceMessageIds: [
          for (final s in nextSources)
            if (s.messageId != null) s.messageId!,
        ],
        clearMatchingSuppression: clearMatchingSuppression,
      );
    }

    // 确认仅属于当前事实版本：
    // - 仅改元数据保留原 confirmedAt 与 legacyConfirmationUnknown（除非显式覆盖或清除）；
    // - 改动正文清除 legacyConfirmationUnknown，并仅在显式传入 confirmedAt 或用户源人工编辑时写入确认时间。
    final bool nextLegacyUnknown;
    final DateTime? nextConfirmedAt;
    if (!contentChanged) {
      if (clearConfirmedAt) {
        nextConfirmedAt = null;
        nextLegacyUnknown = false;
      } else if (confirmedAt != null) {
        nextConfirmedAt = confirmedAt;
        nextLegacyUnknown = false;
      } else {
        nextConfirmedAt = existing.confirmedAt;
        nextLegacyUnknown = existing.legacyConfirmationUnknown;
      }
    } else {
      nextLegacyUnknown = false;
      if (clearConfirmedAt) {
        nextConfirmedAt = null;
      } else if (confirmedAt != null) {
        nextConfirmedAt = confirmedAt;
      } else if (actor == 'user' && nextSourceType.isUserOrigin) {
        nextConfirmedAt = current;
      } else {
        nextConfirmedAt = null;
      }
    }

    final embeddingInputChanged = contentChanged || topicChanged;
    final nextCanonicalHash = computeMemoryEmbeddingContentHash(
      content: nextContent,
      topic: nextTopic,
    );
    final incomingVector = _resolveMatchingVector(
      embedding: embedding,
      modelKey: embeddingModelKey,
      dim: embeddingDim,
      contentHash: embeddingContentHash,
      expectedContentHash: nextCanonicalHash,
      updatedAt: embeddingUpdatedAt ?? current,
    );
    final shouldReplaceVector = incomingVector != null;
    final shouldClearVector = !shouldReplaceVector && embeddingInputChanged;

    final nextRevision = existing.revision + 1;
    final companion = MemoryEntriesCompanion(
      content: Value(nextContent),
      enabled: Value(nextEnabled),
      category: Value(nextCategory.name),
      pinned: Value(nextPinned),
      locked: Value(nextLocked),
      topic: Value(nextTopic),
      legacyConfirmationUnknown: Value(nextLegacyUnknown),
      expiresAt: Value(nextExpiresAt),
      sourceType: Value(nextSourceType.name),
      confirmedAt: Value(nextConfirmedAt),
      sourcesJson: Value(jsonEncode([for (final s in nextSources) s.toJson()])),
      embeddingJson: shouldReplaceVector || shouldClearVector
          ? const Value(null)
          : const Value.absent(),
      embeddingBlob: shouldReplaceVector
          ? Value(incomingVector.blob)
          : (shouldClearVector ? const Value(null) : const Value.absent()),
      embeddingModelKey: shouldReplaceVector
          ? Value(incomingVector.modelKey)
          : (shouldClearVector ? const Value(null) : const Value.absent()),
      embeddingDim: shouldReplaceVector
          ? Value(incomingVector.dim)
          : (shouldClearVector ? const Value(null) : const Value.absent()),
      embeddingContentHash: shouldReplaceVector
          ? Value(incomingVector.contentHash)
          : (shouldClearVector ? const Value(null) : const Value.absent()),
      embeddingUpdatedAt: shouldReplaceVector
          ? Value(incomingVector.updatedAt)
          : (shouldClearVector ? const Value(null) : const Value.absent()),
      revision: Value(nextRevision),
      updatedAt: Value(current),
    );

    final count =
        await (db.update(db.memoryEntries)..where(
              (t) => t.id.equals(id) & t.revision.equals(existing.revision),
            ))
            .write(companion);
    if (count == 0) {
      throw const OperationFailure('记忆已删除或版本已变化，请重新读取');
    }

    await upsertMemorySearchFts(
      db,
      memoryId: id,
      content: nextContent,
      topic: nextTopic,
      enabled: nextEnabled,
    );
    await invalidateSummariesTx(existing.scopeType, existing.ownerId);
    if (contentChanged ||
        nextEnabled != existing.enabled ||
        nextLocked != existing.locked) {
      await invalidatePendingConsolidationOpsTx(
        id,
        excludeJobId: excludeConsolidationJobId,
        excludeOpId: excludeConsolidationOpId,
      );
    }
    if (existing.legacyProfileField != null &&
        (contentChanged || nextEnabled != existing.enabled)) {
      await syncLegacyProfileCompatTx(
        existing.legacyProfileField!,
        entryId: id,
        removeMapping: !nextEnabled,
        now: current,
      );
    }

    final updatedEntry = existing.copyWith(
      content: nextContent,
      enabled: nextEnabled,
      category: nextCategory,
      pinned: nextPinned,
      locked: nextLocked,
      topic: nextTopic,
      legacyConfirmationUnknown: nextLegacyUnknown,
      expiresAt: nextExpiresAt,
      clearExpiresAt: clearExpiresAt,
      sourceType: nextSourceType,
      confirmedAt: nextConfirmedAt,
      clearConfirmedAt: nextConfirmedAt == null,
      sources: nextSources,
      embedding: shouldReplaceVector ? incomingVector.vector : null,
      clearEmbedding: shouldClearVector,
      embeddingModelKey: shouldReplaceVector ? incomingVector.modelKey : null,
      embeddingDim: shouldReplaceVector ? incomingVector.dim : null,
      embeddingContentHash: shouldReplaceVector
          ? incomingVector.contentHash
          : null,
      embeddingUpdatedAt: shouldReplaceVector ? incomingVector.updatedAt : null,
      revision: nextRevision,
      updatedAt: current,
    );

    final resolvedAction = _resolveUpdateAction(
      requestedAction: action,
      contentChanged: contentChanged,
      topicChanged: topicChanged,
      existing: existing,
      enabled: enabled,
      pinned: pinned,
      locked: locked,
    );
    final opId = operationId ?? generateId();
    final effectiveUndoExpiresAt =
        undoExpiresAt ?? current.add(defaultUndoRetention);
    await recordChangeLogTx(
      memoryId: id,
      action: resolvedAction,
      actor: actor,
      scopeType: existing.scopeType,
      ownerId: existing.ownerId,
      previousRevision: existing.revision,
      newRevision: nextRevision,
      batchId: batchId,
      operationId: opId,
      beforeSnapshot: existing.toSnapshotJson(),
      afterSnapshot: updatedEntry.toSnapshotJson(),
      undoExpiresAt: effectiveUndoExpiresAt,
      summary: _truncateSummary(nextContent),
      createdAt: current,
    );
    return updatedEntry;
  }

  /// 替换既有记忆内容（显式纠正优先于旧推断），保留来源并递增版本。
  Future<MemoryEntry> replace(
    String id, {
    required String content,
    required int expectedRevision,
    MemoryCategory? category,
    bool? pinned,
    bool? locked,
    String? topic,
    DateTime? expiresAt,
    bool clearExpiresAt = false,
    List<MemorySourceRef>? appendSources,
    MemorySourceType? sourceType,
    DateTime? confirmedAt,
    bool clearConfirmedAt = false,
    MemoryScopeType? expectedScopeType,
    String? expectedOwnerId,
    bool respectLock = false,
    bool checkSuppression = false,
    bool clearMatchingSuppression = false,
    String? excludeConsolidationJobId,
    String? excludeConsolidationOpId,
    String? operationId,
    String? batchId,
    DateTime? undoExpiresAt,
    String actor = 'mainModel',
  }) => update(
    id,
    content: content,
    category: category,
    pinned: pinned,
    locked: locked,
    topic: topic,
    expiresAt: expiresAt,
    clearExpiresAt: clearExpiresAt,
    appendSources: appendSources,
    sourceType: sourceType,
    confirmedAt: confirmedAt,
    clearConfirmedAt: clearConfirmedAt,
    expectedRevision: expectedRevision,
    expectedScopeType: expectedScopeType,
    expectedOwnerId: expectedOwnerId,
    respectLock: respectLock,
    checkSuppression: checkSuppression,
    clearMatchingSuppression: clearMatchingSuppression,
    excludeConsolidationJobId: excludeConsolidationJobId,
    excludeConsolidationOpId: excludeConsolidationOpId,
    operationId: operationId,
    batchId: batchId,
    undoExpiresAt: undoExpiresAt,
    actor: actor,
    action: 'replace',
  );

  /// 将多条同作用域记忆合并入目标条目（保留全部来源，删除被吸收条目，原子更新索引、摘要与同操作撤销日志）。
  Future<MemoryEntry> merge({
    required String targetId,
    required List<String> mergeIds,
    required String mergedContent,
    int? expectedTargetRevision,
    Map<String, int> expectedMergeRevisions = const {},
    MemoryCategory? category,
    bool? enabled,
    bool? pinned,
    bool? locked,
    String? topic,
    DateTime? expiresAt,
    bool clearExpiresAt = false,
    List<MemorySourceRef> extraSources = const [],
    MemorySourceType? sourceType,
    DateTime? confirmedAt,
    bool clearConfirmedAt = false,
    MemoryScopeType? expectedScopeType,
    String? expectedOwnerId,
    bool respectLock = false,
    bool checkSuppression = false,
    bool clearMatchingSuppression = false,
    String? excludeConsolidationJobId,
    String? excludeConsolidationOpId,
    String? operationId,
    String? batchId,
    DateTime? undoExpiresAt,
    String actor = 'mainModel',
  }) => _guard(() async {
    _validate(mergedContent);
    final secondaryIds = mergeIds.where((id) => id != targetId).toSet();
    return db.transaction(() async {
      final targetRow = await (db.select(
        db.memoryEntries,
      )..where((t) => t.id.equals(targetId))).getSingleOrNull();
      if (targetRow == null) throw const OperationFailure('目标记忆已删除');
      final target = memoryEntryFromRow(targetRow);
      _assertRevisionAndScope(
        target,
        expectedRevision: expectedTargetRevision,
        expectedScopeType: expectedScopeType,
        expectedOwnerId: expectedOwnerId,
      );
      if (respectLock && target.locked) {
        throw const OperationFailure('目标记忆已锁定，后台无法合并');
      }

      // 先完整读取并校验所有次级条目（版本、作用域、锁定），防止半途失败。
      final secondaries = <MemoryEntry>[];
      for (final otherId in secondaryIds) {
        final otherRow = await (db.select(
          db.memoryEntries,
        )..where((t) => t.id.equals(otherId))).getSingleOrNull();
        if (otherRow == null) {
          if (expectedMergeRevisions.containsKey(otherId)) {
            throw OperationFailure('待合并记忆 $otherId 已删除');
          }
          continue;
        }
        final other = memoryEntryFromRow(otherRow);
        _assertRevisionAndScope(
          other,
          expectedRevision: expectedMergeRevisions[otherId],
          expectedScopeType: target.scopeType,
          expectedOwnerId: target.ownerId,
        );
        if (respectLock && other.locked) {
          throw OperationFailure('待合并记忆 $otherId 已锁定，后台无法合并');
        }
        secondaries.add(other);
      }

      var combinedSources = _mergeSourceLists(
        target.effectiveSources,
        extraSources,
      );
      var anyPinned = pinned ?? target.pinned;
      var anyLocked = locked ?? target.locked;
      for (final other in secondaries) {
        combinedSources = _mergeSourceLists(
          combinedSources,
          other.effectiveSources,
        );
        if (other.pinned) anyPinned = true;
        if (locked == null && other.locked) anyLocked = true;
      }

      final now = DateTime.now();
      final trimmed = mergedContent.trim();
      final nextTopic = topic?.trim() ?? target.topic;
      if (checkSuppression || clearMatchingSuppression) {
        await _enforceSuppressionGateTx(
          content: trimmed,
          scopeType: target.scopeType,
          ownerId: target.ownerId,
          sourceMessageIds: [
            for (final s in combinedSources)
              if (s.messageId != null) s.messageId!,
          ],
          clearMatchingSuppression: clearMatchingSuppression,
        );
      }

      final opId = operationId ?? generateId();
      final effectiveUndoExpiresAt =
          undoExpiresAt ?? now.add(defaultUndoRetention);

      for (final other in secondaries) {
        final deleted =
            await (db.delete(db.memoryEntries)..where(
                  (t) =>
                      t.id.equals(other.id) & t.revision.equals(other.revision),
                ))
                .go();
        if (deleted == 0) {
          throw OperationFailure('待合并记忆 ${other.id} 发生并发修改');
        }
        await deleteMemorySearchFts(db, other.id);
        await invalidatePendingConsolidationOpsTx(
          other.id,
          excludeJobId: excludeConsolidationJobId,
          excludeOpId: excludeConsolidationOpId,
        );
        if (other.legacyProfileField != null) {
          await syncLegacyProfileCompatTx(
            other.legacyProfileField!,
            entryId: other.id,
            removeMapping: true,
            now: now,
          );
        }
        await recordChangeLogTx(
          memoryId: other.id,
          action: 'delete',
          actor: actor,
          scopeType: other.scopeType,
          ownerId: other.ownerId,
          previousRevision: other.revision,
          newRevision: other.revision + 1,
          batchId: batchId,
          operationId: opId,
          beforeSnapshot: other.toSnapshotJson(),
          undoExpiresAt: effectiveUndoExpiresAt,
          summary: _truncateSummary(other.content),
          createdAt: now,
        );
      }

      final nextRevision = target.revision + 1;
      final nextCategory = category ?? target.category;
      final nextEnabled = enabled ?? target.enabled;
      final nextSourceType = sourceType ?? target.sourceType;
      final nextExpiresAt = clearExpiresAt
          ? null
          : (expiresAt ?? target.expiresAt);
      // 合并产出新正文时清除旧不明标记，仅在显式传入 confirmedAt 或用户直接合并时写入确认时间，不沿用旧确认时间。
      final nextConfirmedAt = clearConfirmedAt
          ? null
          : (confirmedAt ?? (actor == 'user' ? now : null));

      final updated =
          await (db.update(db.memoryEntries)..where(
                (t) =>
                    t.id.equals(targetId) & t.revision.equals(target.revision),
              ))
              .write(
                MemoryEntriesCompanion(
                  content: Value(trimmed),
                  enabled: Value(nextEnabled),
                  category: Value(nextCategory.name),
                  sourceType: Value(nextSourceType.name),
                  pinned: Value(anyPinned),
                  locked: Value(anyLocked),
                  topic: Value(nextTopic),
                  legacyConfirmationUnknown: const Value(false),
                  expiresAt: Value(nextExpiresAt),
                  confirmedAt: Value(nextConfirmedAt),
                  sourcesJson: Value(
                    jsonEncode([for (final s in combinedSources) s.toJson()]),
                  ),
                  embeddingBlob: const Value(null),
                  embeddingJson: const Value(null),
                  embeddingModelKey: const Value(null),
                  embeddingDim: const Value(null),
                  embeddingContentHash: const Value(null),
                  embeddingUpdatedAt: const Value(null),
                  revision: Value(nextRevision),
                  updatedAt: Value(now),
                ),
              );
      if (updated == 0) {
        throw const OperationFailure('目标记忆发生并发修改，请重试');
      }
      await upsertMemorySearchFts(
        db,
        memoryId: targetId,
        content: trimmed,
        topic: nextTopic,
        enabled: nextEnabled,
      );
      await invalidateSummariesTx(target.scopeType, target.ownerId);
      await invalidatePendingConsolidationOpsTx(
        targetId,
        excludeJobId: excludeConsolidationJobId,
        excludeOpId: excludeConsolidationOpId,
      );
      if (target.legacyProfileField != null) {
        await syncLegacyProfileCompatTx(
          target.legacyProfileField!,
          entryId: targetId,
          removeMapping: !nextEnabled,
          now: now,
        );
      }

      final updatedTarget = target.copyWith(
        content: trimmed,
        enabled: nextEnabled,
        category: nextCategory,
        sourceType: nextSourceType,
        pinned: anyPinned,
        locked: anyLocked,
        topic: nextTopic,
        legacyConfirmationUnknown: false,
        expiresAt: nextExpiresAt,
        clearExpiresAt: clearExpiresAt,
        confirmedAt: nextConfirmedAt,
        clearConfirmedAt: nextConfirmedAt == null,
        sources: combinedSources,
        clearEmbedding: true,
        revision: nextRevision,
        updatedAt: now,
      );
      final afterSnap = <String, dynamic>{
        ...updatedTarget.toSnapshotJson(),
        if (secondaries.isNotEmpty)
          'mergedSecondaryIds': [for (final s in secondaries) s.id],
      };
      await recordChangeLogTx(
        memoryId: targetId,
        action: 'merge',
        actor: actor,
        scopeType: target.scopeType,
        ownerId: target.ownerId,
        previousRevision: target.revision,
        newRevision: nextRevision,
        batchId: batchId,
        operationId: opId,
        beforeSnapshot: target.toSnapshotJson(),
        afterSnapshot: afterSnap,
        undoExpiresAt: effectiveUndoExpiresAt,
        summary: _truncateSummary(trimmed),
        createdAt: now,
      );
      return updatedTarget;
    });
  });

  /// 删除记忆条目：同步清理 FTS5 索引、失效摘要与待审批整理候选、同步旧档案兼容状态，并可选写入最小化遗忘抑制记录。
  Future<void> delete(
    String id, {
    int? expectedRevision,
    MemoryScopeType? expectedScopeType,
    String? expectedOwnerId,
    bool suppress = false,
    String? suppressionTopic,
    bool respectLock = false,
    String? operationId,
    String? batchId,
    DateTime? undoExpiresAt,
    String actor = 'user',
  }) => _guard(() async {
    await db.transaction(
      () => deleteEntryTx(
        id,
        expectedRevision: expectedRevision,
        expectedScopeType: expectedScopeType,
        expectedOwnerId: expectedOwnerId,
        suppress: suppress,
        suppressionTopic: suppressionTopic,
        respectLock: respectLock,
        operationId: operationId,
        batchId: batchId,
        undoExpiresAt: undoExpiresAt,
        actor: actor,
      ),
    );
  });

  /// 事务内删除单条记忆的核心原语（供 [delete] 与多来源批量提交共用）。
  Future<MemoryEntry?> deleteEntryTx(
    String id, {
    int? expectedRevision,
    MemoryScopeType? expectedScopeType,
    String? expectedOwnerId,
    bool suppress = false,
    String? suppressionTopic,
    bool respectLock = false,
    String? operationId,
    String? batchId,
    DateTime? undoExpiresAt,
    String actor = 'user',
    DateTime? now,
  }) async {
    final row = await (db.select(
      db.memoryEntries,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row == null) {
      if (expectedRevision != null) {
        throw const OperationFailure('记忆已删除');
      }
      return null;
    }
    final existing = memoryEntryFromRow(row);
    _assertRevisionAndScope(
      existing,
      expectedRevision: expectedRevision,
      expectedScopeType: expectedScopeType,
      expectedOwnerId: expectedOwnerId,
    );
    if (respectLock && existing.locked) {
      throw const OperationFailure('该记忆已锁定，后台无法删除');
    }
    final deleted =
        await (db.delete(db.memoryEntries)..where(
              (t) => t.id.equals(id) & t.revision.equals(existing.revision),
            ))
            .go();
    if (deleted == 0) {
      throw const OperationFailure('记忆已删除或发生并发修改');
    }
    final current = now ?? DateTime.now();
    await deleteMemorySearchFts(db, id);
    await invalidateSummariesTx(existing.scopeType, existing.ownerId);
    await invalidatePendingConsolidationOpsTx(id);
    if (existing.legacyProfileField != null) {
      await syncLegacyProfileCompatTx(
        existing.legacyProfileField!,
        entryId: id,
        removeMapping: true,
        now: current,
      );
    }

    String? suppressionId;
    var suppressionCreatedByOp = true;
    String logSummary = _truncateSummary(existing.content);
    if (suppress) {
      // 遗忘时立即清除该条目过往变更日志中的历史快照与旧正文摘要，只保留审计元数据与当前删除记录。
      await clearChangeLogSnapshotsTx(
        memoryId: id,
        scrubSummary: true,
        replacementSummary: _suppressedHistoryPlaceholder,
      );
      final upserted = await upsertSuppressionTx(
        scopeType: existing.scopeType,
        ownerId: existing.ownerId,
        content: existing.content,
        topicLabel: suppressionTopic,
        sourceMessageIds: [
          for (final s in existing.effectiveSources)
            if (s.messageId != null) s.messageId!,
        ],
        createdAt: current,
      );
      suppressionId = upserted.suppression.id;
      suppressionCreatedByOp = upserted.created;
      logSummary = upserted.suppression.topicLabel;
    }

    final opId = operationId ?? generateId();
    final effectiveUndoExpiresAt =
        undoExpiresAt ?? current.add(defaultUndoRetention);
    final beforeSnap = existing.toSnapshotJson();
    if (suppress && !suppressionCreatedByOp) {
      beforeSnap['_suppressionCreatedByOp'] = false;
    }
    await recordChangeLogTx(
      memoryId: id,
      action: suppress ? 'suppress' : 'delete',
      actor: actor,
      scopeType: existing.scopeType,
      ownerId: existing.ownerId,
      previousRevision: existing.revision,
      newRevision: existing.revision + 1,
      batchId: batchId,
      operationId: opId,
      beforeSnapshot: beforeSnap,
      suppressionId: suppressionId,
      undoExpiresAt: effectiveUndoExpiresAt,
      summary: logSummary,
      createdAt: current,
    );
    return existing;
  }

  /// 写入前重复与冲突检测（仅在同作用域有效条目内比对；同空间向量校验通过时才纳入语义余弦）。
  Future<List<MemoryConflictMatch>> findConflicts({
    required String content,
    required MemoryScopeType scopeType,
    String? ownerId,
    double threshold = 0.45,
    List<double>? embedding,
    String? expectedEmbeddingModelKey,
    int? expectedEmbeddingDim,
  }) => _guard(() async {
    final normalizedInput = _normalizeForDedup(content);
    if (normalizedInput.isEmpty) return const [];
    final rows =
        await (db.select(db.memoryEntries)..where(
              (t) =>
                  t.scopeType.equals(scopeType.name) &
                  (ownerId == null
                      ? t.ownerId.isNull()
                      : t.ownerId.equals(ownerId)) &
                  t.enabled.equals(true),
            ))
            .get();
    final resolvedDim = expectedEmbeddingDim ?? embedding?.length;
    final canUseVector =
        embedding != null &&
        expectedEmbeddingModelKey != null &&
        expectedEmbeddingModelKey.isNotEmpty &&
        resolvedDim != null &&
        resolvedDim > 0 &&
        isValidDenseVector(embedding, expectedDim: resolvedDim);
    final matches = <MemoryConflictMatch>[];
    final now = DateTime.now();
    for (final row in rows) {
      final entry = memoryEntryFromRow(row);
      if (entry.isExpiredAt(now)) continue;
      final normalizedExisting = _normalizeForDedup(entry.content);
      final exact = normalizedExisting == normalizedInput;
      var sim = exact ? 1.0 : lexicalSemanticSimilarity(content, entry.content);
      if (!exact &&
          canUseVector &&
          entry.hasValidEmbeddingFor(
            modelKey: expectedEmbeddingModelKey,
            dim: resolvedDim,
          )) {
        final cos = validatedCosineSimilarity(embedding, entry.embedding);
        if (cos != null && cos > sim) sim = cos;
      }
      if (exact || sim >= threshold) {
        matches.add(
          MemoryConflictMatch(
            entry: entry,
            similarity: sim,
            isExactDuplicate: exact,
          ),
        );
      }
    }
    matches.sort((a, b) => b.similarity.compareTo(a.similarity));
    return matches;
  });

  /// 兼容旧接口：简单作用域参数映射后复用权限优先 + 中文 FTS5 混合检索。
  Future<List<MemoryEntry>> search(
    String query, {
    required String? assistantId,
    required MemoryScope scope,
    String? projectId,
    int maxCharacters = 4000,
    int maxResults = 20,
  }) async {
    final hits = await searchScored(
      query,
      scope: MemoryAccessScope.fromLegacy(scope),
      assistantId: assistantId,
      projectId: projectId,
      maxCharacters: maxCharacters,
      maxResults: maxResults,
    );
    return [for (final hit in hits) hit.entry];
  }

  /// 权限优先 + 中文 FTS5 + 词元/同空间向量混合检索与排序。
  Future<List<ScoredMemoryHit>> searchScored(
    String query, {
    required MemoryAccessScope scope,
    String? assistantId,
    String? projectId,
    MemoryCategory? category,
    bool includeExpired = false,
    bool useSemanticHybrid = true,
    List<double>? queryEmbedding,
    String? expectedEmbeddingModelKey,
    int? expectedEmbeddingDim,
    int maxCharacters = 4000,
    int maxResults = 20,
    double minScore = 0.0,
    DateTime? now,
  }) => _guard(() async {
    if (scope == MemoryAccessScope.none ||
        maxCharacters <= 0 ||
        maxResults <= 0) {
      return const [];
    }
    final current = now ?? DateTime.now();
    final rows = await _queryAuthorizedRows(
      scope: scope,
      assistantId: assistantId,
      projectId: projectId,
      category: category,
    );
    final entries = <MemoryEntry>[
      for (final row in rows)
        if (includeExpired || !memoryEntryFromRow(row).isExpiredAt(current))
          memoryEntryFromRow(row),
    ];
    if (entries.isEmpty) return const [];

    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      entries.sort((a, b) => _compareDefaultOrder(a, b));
      final picked = <ScoredMemoryHit>[];
      var used = 0;
      for (final entry in entries) {
        final size = memoryText(entry).length;
        if (used + size > maxCharacters) continue;
        picked.add(
          ScoredMemoryHit(
            entry: entry,
            score: entry.pinned ? 1.0 : 0.8,
            matchedByFts: false,
          ),
        );
        used += size;
        if (picked.length >= maxResults) break;
      }
      return picked;
    }

    final authorizedIds = {for (final e in entries) e.id};
    final ftsRanks = await _queryFtsRanks(trimmed, authorizedIds);
    final lowerTerms = extractNaturalQueryTerms(trimmed)
        .map((t) => t.toLowerCase())
        .toList();
    final lowerFull = trimmed.toLowerCase();
    final resolvedDim = expectedEmbeddingDim ?? queryEmbedding?.length;
    final canUseVector =
        useSemanticHybrid &&
        queryEmbedding != null &&
        expectedEmbeddingModelKey != null &&
        expectedEmbeddingModelKey.isNotEmpty &&
        resolvedDim != null &&
        resolvedDim > 0 &&
        isValidDenseVector(queryEmbedding, expectedDim: resolvedDim);

    final scored = <ScoredMemoryHit>[];
    for (final entry in entries) {
      final ftsRank = ftsRanks[entry.id];
      final ftsScore = ftsRank == null
          ? 0.0
          : 1.0 / (1.0 + _bm25Penalty(ftsRank));
      final searchable = entry.topic.trim().isEmpty
          ? entry.content
          : '${entry.topic} ${entry.content}';
      final lexical = lexicalSemanticSimilarity(trimmed, searchable);
      final lowerContent = searchable.toLowerCase();
      final exactContains = lowerContent.contains(lowerFull);
      final termHits = lowerTerms.isEmpty
          ? 0
          : lowerTerms.where((t) => lowerContent.contains(t)).length;
      final termCoverage = lowerTerms.isEmpty
          ? 0.0
          : termHits / lowerTerms.length;
      final semantic =
          canUseVector &&
              entry.hasValidEmbeddingFor(
                modelKey: expectedEmbeddingModelKey,
                dim: resolvedDim,
              )
          ? validatedCosineSimilarity(queryEmbedding, entry.embedding)
          : null;

      final matched =
          ftsRank != null ||
          exactContains ||
          termHits > 0 ||
          lexical >= 0.18 ||
          (semantic != null && semantic >= 0.45);
      if (!matched) continue;

      final baseScore = math.max(
        ftsScore * 0.65 +
            termCoverage * 0.25 +
            lexical * 0.25 +
            (semantic != null && semantic > 0 ? semantic * 0.25 : 0.0),
        (exactContains ? 0.72 : 0.0) +
            termCoverage * 0.35 +
            lexical * 0.30 +
            (semantic != null && semantic > 0 ? semantic * 0.65 : 0.0),
      );
      final ageDays = current.difference(entry.updatedAt).inDays.abs();
      final recencyBoost = 0.05 * math.exp(-ageDays / 60.0);
      final pinBoost = entry.pinned ? 0.12 : 0.0;
      final confirmedBoost = entry.isUserConfirmed ? 0.06 : 0.0;
      final totalScore = baseScore + recencyBoost + pinBoost + confirmedBoost;
      if (totalScore < minScore) continue;
      scored.add(
        ScoredMemoryHit(
          entry: entry,
          score: totalScore,
          matchedByFts: ftsRank != null,
          lexicalScore: lexical,
          semanticScore: semantic,
        ),
      );
    }

    scored.sort((a, b) {
      final diff = b.score.compareTo(a.score);
      if (diff != 0) return diff;
      return _compareDefaultOrder(a.entry, b.entry);
    });

    final result = <ScoredMemoryHit>[];
    var used = 0;
    for (final hit in scored) {
      final size = memoryText(hit.entry).length;
      if (used + size > maxCharacters) continue;
      result.add(hit);
      used += size;
      if (result.length >= maxResults) break;
    }
    return result;
  });

  // --- 供 MemoryGovernanceX 共享的事务内原语 ---

  Future<void> invalidateSummariesTx(
    MemoryScopeType scopeType,
    String? ownerId,
  ) async {
    if (scopeType != MemoryScopeType.global &&
        (ownerId == null || ownerId.trim().isEmpty)) {
      return;
    }
    final scopeKey = memorySummaryScopeKey(scopeType, ownerId);
    await (db.update(
      db.memorySummaries,
    )..where((t) => t.scopeKey.equals(scopeKey))).write(
      MemorySummariesCompanion(
        valid: const Value(false),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }

  Future<void> recordChangeLogTx({
    required String memoryId,
    required String action,
    required String actor,
    required MemoryScopeType scopeType,
    String? ownerId,
    int? previousRevision,
    int? newRevision,
    String? batchId,
    String? operationId,
    Map<String, dynamic>? beforeSnapshot,
    Map<String, dynamic>? afterSnapshot,
    String? suppressionId,
    DateTime? undoExpiresAt,
    DateTime? undoneAt,
    required String summary,
    DateTime? createdAt,
  }) async {
    final timestamp = createdAt ?? DateTime.now();
    final hasSnapshot = beforeSnapshot != null || afterSnapshot != null;
    final effectiveExpiry = hasSnapshot
        ? (undoExpiresAt ?? timestamp.add(defaultUndoRetention))
        : undoExpiresAt;
    await db
        .into(db.memoryChangeLogs)
        .insert(
          MemoryChangeLogsCompanion.insert(
            id: generateId(),
            memoryId: memoryId,
            action: action,
            actor: actor,
            scopeType: scopeType.name,
            ownerId: Value(ownerId),
            previousRevision: Value(previousRevision),
            newRevision: Value(newRevision),
            batchId: Value(batchId),
            operationId: Value(operationId),
            beforeSnapshotJson: Value(
              beforeSnapshot == null ? null : jsonEncode(beforeSnapshot),
            ),
            afterSnapshotJson: Value(
              afterSnapshot == null ? null : jsonEncode(afterSnapshot),
            ),
            suppressionId: Value(suppressionId),
            undoExpiresAt: Value(effectiveExpiry),
            undoneAt: Value(undoneAt),
            summary: summary,
            createdAt: timestamp,
          ),
        );
    if (hasSnapshot) {
      await _pruneExcessUndoSnapshotsTx(timestamp);
    }
  }

  /// 按需清理指定记忆、指定日志、到期或全部历史可恢复快照（仅清空快照正文，保留审计元数据）。
  Future<int> clearChangeLogSnapshotsTx({
    String? memoryId,
    String? logId,
    bool expiredOnly = false,
    bool scrubSummary = false,
    String? replacementSummary,
    DateTime? now,
  }) async {
    final current = now ?? DateTime.now();
    final query = db.update(db.memoryChangeLogs)
      ..where((t) {
        Expression<bool> expr = scrubSummary
            ? const Constant(true)
            : (t.beforeSnapshotJson.isNotNull() |
                  t.afterSnapshotJson.isNotNull());
        if (memoryId != null) {
          expr = expr & t.memoryId.equals(memoryId);
        }
        if (logId != null) {
          expr = expr & t.id.equals(logId);
        }
        if (expiredOnly) {
          expr =
              expr &
              t.undoExpiresAt.isNotNull() &
              t.undoExpiresAt.isSmallerOrEqualValue(current);
        }
        return expr;
      });
    return query.write(
      MemoryChangeLogsCompanion(
        beforeSnapshotJson: const Value(null),
        afterSnapshotJson: const Value(null),
        summary: scrubSummary && replacementSummary != null
            ? Value(replacementSummary)
            : const Value.absent(),
      ),
    );
  }

  Future<void> _pruneExcessUndoSnapshotsTx(DateTime now) async {
    // 先回收已过期快照，再按条数上限裁剪最旧快照（仅保留审计元数据）。
    await clearChangeLogSnapshotsTx(expiredOnly: true, now: now);
    final activeRows =
        await (db.select(db.memoryChangeLogs)
              ..where(
                (t) =>
                    t.beforeSnapshotJson.isNotNull() |
                    t.afterSnapshotJson.isNotNull(),
              )
              ..orderBy([
                (t) => OrderingTerm.desc(t.createdAt),
                (t) => OrderingTerm.desc(t.id),
              ]))
            .get();
    if (activeRows.length <= maxRetainedUndoSnapshots) return;
    final overflowIds = [
      for (final row in activeRows.skip(maxRetainedUndoSnapshots)) row.id,
    ];
    await (db.update(
      db.memoryChangeLogs,
    )..where((t) => t.id.isIn(overflowIds))).write(
      const MemoryChangeLogsCompanion(
        beforeSnapshotJson: Value(null),
        afterSnapshotJson: Value(null),
      ),
    );
  }

  /// 事务内按 `(scopeType, ownerId, fingerprint)` 去重写入遗忘抑制，已存在时合并来源消息并返回现有记录。
  Future<({MemorySuppression suppression, bool created})> upsertSuppressionTx({
    required MemoryScopeType scopeType,
    String? ownerId,
    required String content,
    String? topicLabel,
    List<String> sourceMessageIds = const [],
    DateTime? createdAt,
  }) async {
    final now = createdAt ?? DateTime.now();
    final normalizedOwner = scopeType == MemoryScopeType.global
        ? null
        : ownerId;
    final fingerprint = suppressionFingerprintFor(content);
    final keywords = extractSemanticTokens(content).take(12).toList();
    final label = (topicLabel?.trim().isNotEmpty ?? false)
        ? topicLabel!.trim()
        : _truncateSummary(content.trim(), maxLength: 36);
    final uniqueMsgIds = {
      for (final id in sourceMessageIds)
        if (id.trim().isNotEmpty) id.trim(),
    }.toList();

    final existingRow =
        await (db.select(db.memorySuppressions)
              ..where(
                (t) =>
                    t.scopeType.equals(scopeType.name) &
                    (normalizedOwner == null
                        ? t.ownerId.isNull()
                        : t.ownerId.equals(normalizedOwner)) &
                    t.fingerprint.equals(fingerprint),
              )
              ..limit(1))
            .getSingleOrNull();
    if (existingRow != null) {
      final existing = _suppressionFromRowInternal(existingRow);
      final mergedMsgIds = {
        ...existing.sourceMessageIds,
        ...uniqueMsgIds,
      }.toList();
      final mergedKeywords = {
        ...existing.keywords,
        ...keywords,
      }.take(12).toList();
      final nextLabel = (topicLabel?.trim().isNotEmpty ?? false)
          ? topicLabel!.trim()
          : existing.topicLabel;
      await (db.update(
        db.memorySuppressions,
      )..where((t) => t.id.equals(existing.id))).write(
        MemorySuppressionsCompanion(
          topicLabel: Value(nextLabel),
          keywordsJson: Value(jsonEncode(mergedKeywords)),
          sourceMessageIdsJson: Value(jsonEncode(mergedMsgIds)),
        ),
      );
      return (
        suppression: MemorySuppression(
          id: existing.id,
          scopeType: existing.scopeType,
          ownerId: existing.ownerId,
          fingerprint: existing.fingerprint,
          topicLabel: nextLabel,
          keywords: mergedKeywords,
          sourceMessageIds: mergedMsgIds,
          createdAt: existing.createdAt,
        ),
        created: false,
      );
    }

    final suppression = MemorySuppression(
      id: generateId(),
      scopeType: scopeType,
      ownerId: normalizedOwner,
      fingerprint: fingerprint,
      topicLabel: label,
      keywords: keywords,
      sourceMessageIds: uniqueMsgIds,
      createdAt: now,
    );
    await db
        .into(db.memorySuppressions)
        .insert(
          MemorySuppressionsCompanion.insert(
            id: suppression.id,
            scopeType: suppression.scopeType.name,
            ownerId: Value(suppression.ownerId),
            fingerprint: suppression.fingerprint,
            topicLabel: suppression.topicLabel,
            keywordsJson: Value(jsonEncode(suppression.keywords)),
            sourceMessageIdsJson: Value(
              jsonEncode(suppression.sourceMessageIds),
            ),
            createdAt: suppression.createdAt,
          ),
        );
    return (suppression: suppression, created: true);
  }

  Future<MemorySuppression> insertSuppressionTx({
    required MemoryScopeType scopeType,
    String? ownerId,
    required String content,
    String? topicLabel,
    List<String> sourceMessageIds = const [],
    DateTime? createdAt,
  }) async => (await upsertSuppressionTx(
    scopeType: scopeType,
    ownerId: ownerId,
    content: content,
    topicLabel: topicLabel,
    sourceMessageIds: sourceMessageIds,
    createdAt: createdAt,
  )).suppression;

  /// 事务内检索所有命中的遗忘抑制记录（全局抑制或同作用域抑制均纳入匹配）。
  Future<List<MemorySuppression>> findMatchingSuppressionsTx({
    required String content,
    required MemoryScopeType scopeType,
    String? ownerId,
    Iterable<String> sourceMessageIds = const [],
  }) async {
    final rows = await (db.select(
      db.memorySuppressions,
    )..orderBy([(t) => OrderingTerm.desc(t.createdAt)])).get();
    if (rows.isEmpty) return const [];
    final normalizedOwner = scopeType == MemoryScopeType.global
        ? null
        : ownerId;
    final candidateFingerprint = suppressionFingerprintFor(content);
    final candidateTokens = extractSemanticTokens(content);
    final candidateSources = {
      for (final id in sourceMessageIds)
        if (id.trim().isNotEmpty) id.trim(),
    };

    final matched = <MemorySuppression>[];
    for (final row in rows) {
      final item = _suppressionFromRowInternal(row);
      final scopeMatches =
          item.scopeType == MemoryScopeType.global ||
          (item.scopeType == scopeType && item.ownerId == normalizedOwner);
      if (!scopeMatches) continue;
      if (item.fingerprint == candidateFingerprint) {
        matched.add(item);
        continue;
      }
      final overlap = _suppressionTokenOverlap(
        candidateTokens,
        item.keywords.toSet(),
      );
      final hasSourceOverlap =
          candidateSources.isNotEmpty &&
          item.sourceMessageIds.any(candidateSources.contains);
      if (hasSourceOverlap && (overlap >= 0.25 || item.keywords.isEmpty)) {
        matched.add(item);
        continue;
      }
      if (overlap >= 0.55) {
        matched.add(item);
      }
    }
    return matched;
  }

  Future<MemorySuppression?> findMatchingSuppressionTx({
    required String content,
    required MemoryScopeType scopeType,
    String? ownerId,
    Iterable<String> sourceMessageIds = const [],
  }) async {
    final matches = await findMatchingSuppressionsTx(
      content: content,
      scopeType: scopeType,
      ownerId: ownerId,
      sourceMessageIds: sourceMessageIds,
    );
    return matches.firstOrNull;
  }

  Future<void> _enforceSuppressionGateTx({
    required String content,
    required MemoryScopeType scopeType,
    String? ownerId,
    required Iterable<String> sourceMessageIds,
    required bool clearMatchingSuppression,
  }) async {
    final matches = await findMatchingSuppressionsTx(
      content: content,
      scopeType: scopeType,
      ownerId: ownerId,
      sourceMessageIds: sourceMessageIds,
    );
    if (matches.isEmpty) return;
    if (!clearMatchingSuppression) {
      throw const OperationFailure('该内容已被设为不再记住，未写入长期记忆');
    }
    final ids = [for (final item in matches) item.id];
    await (db.delete(db.memorySuppressions)..where((t) => t.id.isIn(ids))).go();
  }

  /// 同步维护旧版 `UserProfile` 兼容映射：删除/停用/更新时移除或保留映射，并确保旧 `profile` 对应字段始终清空、绝不回填旧值。
  Future<void> syncLegacyProfileCompatTx(
    String field, {
    required String entryId,
    required bool removeMapping,
    DateTime? now,
  }) async {
    final row =
        await (db.select(db.personalizationConfigs)
              ..where((t) => t.id.equals(_globalPersonalizationConfigId)))
            .getSingleOrNull();
    if (row == null || row.payloadJson.trim().isEmpty) return;
    Map<String, dynamic> decoded;
    try {
      final raw = jsonDecode(row.payloadJson);
      if (raw is! Map<String, dynamic>) return;
      decoded = Map<String, dynamic>.from(raw);
    } on FormatException {
      return;
    }

    var changed = false;
    final profileRaw = decoded['profile'];
    if (profileRaw is Map) {
      final profileMap = Map<String, dynamic>.from(profileRaw);
      final currentVal = profileMap[field];
      if (currentVal is String && currentVal.isNotEmpty) {
        profileMap[field] = '';
        decoded['profile'] = profileMap;
        changed = true;
      }
    }

    final compatRaw = decoded['profileCompatEntryIds'];
    final compatMap = compatRaw is Map
        ? {
            for (final e in compatRaw.entries)
              if (e.key is String && e.value is String)
                e.key as String: e.value as String,
          }
        : <String, String>{};
    if (removeMapping) {
      if (compatMap[field] == entryId) {
        compatMap.remove(field);
        changed = true;
      }
    } else if (compatMap[field] != entryId) {
      compatMap[field] = entryId;
      changed = true;
    }

    if (!changed) return;
    if (compatMap.isEmpty) {
      decoded.remove('profileCompatEntryIds');
    } else {
      decoded['profileCompatEntryIds'] = compatMap;
    }
    final timestamp = now ?? DateTime.now();
    await db
        .into(db.personalizationConfigs)
        .insertOnConflictUpdate(
          PersonalizationConfigsCompanion(
            id: const Value(_globalPersonalizationConfigId),
            payloadJson: Value(jsonEncode(decoded)),
            updatedAt: Value(timestamp),
          ),
        );
  }

  Future<void> invalidatePendingConsolidationOpsTx(
    String memoryId, {
    String? excludeJobId,
    String? excludeOpId,
  }) async {
    final rows =
        await (db.select(db.memoryConsolidationJobs)..where(
              (t) =>
                  t.status.equals(ConsolidationJobStatus.awaitingApproval.name),
            ))
            .get();
    for (final row in rows) {
      final ops = decodeCandidateOps(row.candidateOpsJson);
      var changed = false;
      final nextOps = <ConsolidationCandidateOp>[];
      for (final op in ops) {
        final isCurrentApprovedOp =
            excludeJobId != null &&
            excludeOpId != null &&
            row.id == excludeJobId &&
            op.id == excludeOpId;
        if (!isCurrentApprovedOp &&
            op.approved == null &&
            (op.targetId == memoryId || op.targetIds.contains(memoryId))) {
          changed = true;
          nextOps.add(op.copyWith(approved: false));
        } else {
          nextOps.add(op);
        }
      }
      if (!changed) continue;
      final stillPending = nextOps.any((op) => op.approved == null);
      await (db.update(
        db.memoryConsolidationJobs,
      )..where((t) => t.id.equals(row.id))).write(
        MemoryConsolidationJobsCompanion(
          candidateOpsJson: Value(encodeCandidateOps(nextOps)),
          status: Value(
            stillPending
                ? ConsolidationJobStatus.awaitingApproval.name
                : ConsolidationJobStatus.cancelled.name,
          ),
          finishedAt: Value(stillPending ? null : DateTime.now()),
        ),
      );
    }
  }

  Future<List<MemoryEntryRow>> _queryAuthorizedRows({
    required MemoryAccessScope scope,
    String? assistantId,
    String? projectId,
    MemoryCategory? category,
  }) async {
    final query = db.select(db.memoryEntries)
      ..where((t) {
        Expression<bool> scopeExpr = const Constant(false);
        if (scope.allowsAssistant && assistantId != null) {
          scopeExpr =
              scopeExpr |
              (t.scopeType.equals(MemoryScopeType.assistant.name) &
                  t.ownerId.equals(assistantId));
        }
        if (scope.allowsGlobal) {
          scopeExpr =
              scopeExpr | t.scopeType.equals(MemoryScopeType.global.name);
        }
        if (scope.allowsProject && projectId != null) {
          scopeExpr =
              scopeExpr |
              (t.scopeType.equals(MemoryScopeType.project.name) &
                  t.ownerId.equals(projectId));
        }
        var expr = t.enabled.equals(true) & scopeExpr;
        if (category != null) {
          expr = expr & t.category.equals(category.name);
        }
        return expr;
      })
      ..orderBy([
        (t) => OrderingTerm.desc(t.pinned),
        (t) => OrderingTerm.desc(t.updatedAt),
      ]);
    return query.get();
  }

  Future<Map<String, double>> _queryFtsRanks(
    String rawQuery,
    Set<String> authorizedIds,
  ) async {
    if (authorizedIds.isEmpty) return const {};
    final ranks = <String, double>{};
    Future<void> run(String? matchExpr, {required double penaltyOffset}) async {
      if (matchExpr == null || matchExpr.isEmpty) return;
      try {
        final rows = await db
            .customSelect(
              'SELECT memory_id, bm25(memory_search_fts) AS rank '
              'FROM memory_search_fts '
              'WHERE memory_search_fts MATCH ? '
              'ORDER BY rank ASC LIMIT 80',
              variables: [Variable.withString(matchExpr)],
            )
            .get();
        for (final row in rows) {
          final id = row.read<String>('memory_id');
          if (!authorizedIds.contains(id)) continue;
          final rank = row.read<double>('rank') + penaltyOffset;
          if (!ranks.containsKey(id) || rank < ranks[id]!) {
            ranks[id] = rank;
          }
        }
      } on Exception {
        // 特殊标点或极端表达式导致 FTS 语法失败时降级到词元相似度检索，不阻断对话。
      }
    }

    await run(buildFtsMatchQuery(rawQuery), penaltyOffset: 0.0);
    if (ranks.length < 6) {
      await run(buildRelaxedFtsMatchQuery(rawQuery), penaltyOffset: 0.8);
    }
    return ranks;
  }

  static double _bm25Penalty(double bm25Rank) {
    // SQLite FTS5 bm25 越小（越负）相关性越高；将负值映射到较小惩罚。
    if (bm25Rank <= -4.0) return 0.05;
    if (bm25Rank < 0) return 0.15 + (bm25Rank + 4.0) * 0.05;
    return 0.40 + math.min(2.0, bm25Rank * 0.25);
  }

  static int _compareDefaultOrder(MemoryEntry a, MemoryEntry b) {
    if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
    if (a.isUserConfirmed != b.isUserConfirmed) {
      return a.isUserConfirmed ? -1 : 1;
    }
    return b.updatedAt.compareTo(a.updatedAt);
  }

  void _validate(String content) {
    if (content.trim().isEmpty || content.length > 2000) {
      throw const OperationFailure('记忆需要 1–2000 字的内容');
    }
  }

  void _assertRevisionAndScope(
    MemoryEntry existing, {
    int? expectedRevision,
    MemoryScopeType? expectedScopeType,
    String? expectedOwnerId,
  }) {
    if (expectedRevision != null && existing.revision != expectedRevision) {
      throw OperationFailure(
        '记忆版本已更新（当前 v${existing.revision}，请求 v$expectedRevision），请重新读取后再操作',
      );
    }
    if (expectedScopeType != null &&
        (existing.scopeType != expectedScopeType ||
            existing.ownerId != expectedOwnerId)) {
      throw const OperationFailure('目标记忆不在当前授权作用域内');
    }
  }

  ({MemoryScopeType scopeType, String? ownerId, String? assistantId})
  _resolveScopeAndOwner({
    MemoryScopeType? scopeType,
    String? ownerId,
    String? assistantId,
  }) {
    final resolvedScope =
        scopeType ??
        (assistantId == null
            ? MemoryScopeType.global
            : MemoryScopeType.assistant);
    return switch (resolvedScope) {
      MemoryScopeType.global => (
        scopeType: MemoryScopeType.global,
        ownerId: null,
        assistantId: null,
      ),
      MemoryScopeType.assistant => () {
        final resolvedOwner = ownerId ?? assistantId;
        if (resolvedOwner == null || resolvedOwner.isEmpty) {
          throw const OperationFailure('助手记忆需要指定助手 ID');
        }
        return (
          scopeType: MemoryScopeType.assistant,
          ownerId: resolvedOwner,
          assistantId: resolvedOwner,
        );
      }(),
      MemoryScopeType.project => () {
        if (ownerId == null || ownerId.isEmpty) {
          throw const OperationFailure('项目记忆需要指定项目 ID');
        }
        return (
          scopeType: MemoryScopeType.project,
          ownerId: ownerId,
          assistantId: null,
        );
      }(),
    };
  }

  MemoryEntriesCompanion entryCompanion(MemoryEntry entry) {
    final validVector = _resolveMatchingVector(
      embedding: entry.embedding,
      modelKey: entry.embeddingModelKey,
      dim: entry.embeddingDim,
      contentHash: entry.embeddingContentHash,
      expectedContentHash: entry.canonicalEmbeddingContentHash,
      updatedAt: entry.embeddingUpdatedAt ?? entry.updatedAt,
    );
    return MemoryEntriesCompanion(
      id: Value(entry.id),
      assistantId: Value(entry.assistantId),
      scopeType: Value(entry.scopeType.name),
      ownerId: Value(entry.ownerId),
      category: Value(entry.category.name),
      sourceType: Value(entry.sourceType.name),
      sourceMessageId: Value(entry.sourceMessageId),
      sourceRunId: Value(entry.sourceRunId),
      sourcesJson: Value(
        jsonEncode([for (final s in entry.sources) s.toJson()]),
      ),
      revision: Value(entry.revision),
      pinned: Value(entry.pinned),
      locked: Value(entry.locked),
      topic: Value(entry.topic),
      legacyProfileField: Value(entry.legacyProfileField),
      legacyConfirmationUnknown: Value(entry.legacyConfirmationUnknown),
      expiresAt: Value(entry.expiresAt),
      confirmedAt: Value(entry.confirmedAt),
      embeddingJson: const Value(null),
      embeddingBlob: Value(validVector?.blob),
      embeddingModelKey: Value(validVector?.modelKey),
      embeddingDim: Value(validVector?.dim),
      embeddingContentHash: Value(validVector?.contentHash),
      embeddingUpdatedAt: Value(validVector?.updatedAt),
      content: Value(entry.content),
      enabled: Value(entry.enabled),
      createdAt: Value(entry.createdAt),
      updatedAt: Value(entry.updatedAt),
    );
  }

  Future<T> _guard<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on Failure {
      rethrow;
    } on Exception catch (e) {
      throw StorageFailure('读写记忆失败', cause: e);
    }
  }
}

typedef _ValidatedVectorWrite = ({
  List<double> vector,
  Uint8List blob,
  String modelKey,
  int dim,
  String contentHash,
  DateTime updatedAt,
});

_ValidatedVectorWrite? _resolveMatchingVector({
  required List<double>? embedding,
  required String? modelKey,
  required int? dim,
  required String? contentHash,
  required String expectedContentHash,
  required DateTime updatedAt,
}) {
  if (embedding == null) return null;
  final trimmedModelKey = modelKey?.trim() ?? '';
  if (trimmedModelKey.isEmpty) return null;
  if (dim != null && dim != embedding.length) return null;
  if (contentHash != null &&
      contentHash.trim().isNotEmpty &&
      contentHash.trim() != expectedContentHash) {
    return null;
  }
  final blob = encodeFloat32VectorBlob(embedding);
  if (blob == null) return null;
  return (
    vector: embedding,
    blob: blob,
    modelKey: trimmedModelKey,
    dim: embedding.length,
    contentHash: expectedContentHash,
    updatedAt: updatedAt,
  );
}

String _resolveUpdateAction({
  required String requestedAction,
  required bool contentChanged,
  required bool topicChanged,
  required MemoryEntry existing,
  required bool? enabled,
  required bool? pinned,
  required bool? locked,
}) {
  if (requestedAction != 'update') return requestedAction;
  if (contentChanged || topicChanged) return 'update';
  if (enabled != null && enabled != existing.enabled) {
    return enabled ? 'enable' : 'disable';
  }
  if (locked != null && locked != existing.locked) {
    return locked ? 'lock' : 'unlock';
  }
  if (pinned != null && pinned != existing.pinned) {
    return pinned ? 'pin' : 'unpin';
  }
  return 'update';
}

MemoryEntry memoryEntryFromRow(MemoryEntryRow r) {
  final scopeType = MemoryScopeType.fromName(r.scopeType);
  final ownerId =
      r.ownerId ??
      (scopeType == MemoryScopeType.assistant ? r.assistantId : null);
  final decodedEmbedding = decodeFloat32VectorBlob(
    r.embeddingBlob,
    expectedDim: r.embeddingDim,
  );
  final hasBlobVector = decodedEmbedding != null;
  return MemoryEntry(
    id: r.id,
    content: r.content,
    assistantId: scopeType == MemoryScopeType.assistant ? ownerId : null,
    scopeType: scopeType,
    ownerId: ownerId,
    category: MemoryCategory.fromName(r.category),
    sourceType: MemorySourceType.fromName(r.sourceType),
    sourceMessageId: r.sourceMessageId,
    sourceRunId: r.sourceRunId,
    sources: _decodeSources(r.sourcesJson),
    revision: r.revision,
    pinned: r.pinned,
    locked: r.locked,
    topic: r.topic,
    legacyProfileField: r.legacyProfileField,
    legacyConfirmationUnknown: r.legacyConfirmationUnknown,
    expiresAt: r.expiresAt,
    confirmedAt: r.confirmedAt,
    embedding: decodedEmbedding,
    embeddingModelKey: hasBlobVector ? r.embeddingModelKey : null,
    embeddingDim: hasBlobVector
        ? (r.embeddingDim ?? decodedEmbedding.length)
        : null,
    embeddingContentHash: hasBlobVector ? r.embeddingContentHash : null,
    embeddingUpdatedAt: hasBlobVector ? r.embeddingUpdatedAt : null,
    enabled: r.enabled,
    createdAt: r.createdAt,
    updatedAt: r.updatedAt,
  );
}

MemorySuppression _suppressionFromRowInternal(MemorySuppressionRow r) {
  List<String> decodeList(String raw) {
    if (raw.isEmpty || raw == '[]') return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return [
          for (final item in decoded)
            if (item is String) item,
        ];
      }
    } on FormatException {
      return const [];
    }
    return const [];
  }

  return MemorySuppression(
    id: r.id,
    scopeType: MemoryScopeType.fromName(r.scopeType),
    ownerId: r.ownerId,
    fingerprint: r.fingerprint,
    topicLabel: r.topicLabel,
    keywords: decodeList(r.keywordsJson),
    sourceMessageIds: decodeList(r.sourceMessageIdsJson),
    createdAt: r.createdAt,
  );
}

double _suppressionTokenOverlap(Set<String> a, Set<String> b) {
  if (a.isEmpty || b.isEmpty) return 0.0;
  var common = 0;
  for (final t in a) {
    if (b.contains(t)) common++;
  }
  final denom = a.length < b.length ? a.length : b.length;
  return denom == 0 ? 0.0 : common / denom;
}

List<MemorySourceRef> _decodeSources(String raw) {
  if (raw.isEmpty || raw == '[]') return const [];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return const [];
    return [
      for (final item in decoded)
        if (item is Map<String, dynamic>) MemorySourceRef.fromJson(item),
    ];
  } on FormatException {
    return const [];
  }
}

List<MemorySourceRef> _normalizeSources(
  List<MemorySourceRef> sources, {
  String? conversationId,
  String? messageId,
  String? runId,
  DateTime? recordedAt,
}) {
  final list = [...sources];
  if ((conversationId != null || messageId != null || runId != null) &&
      !list.any(
        (s) =>
            s.conversationId == conversationId &&
            s.messageId == messageId &&
            s.runId == runId,
      )) {
    list.add(
      MemorySourceRef(
        conversationId: conversationId,
        messageId: messageId,
        runId: runId,
        recordedAt: recordedAt,
      ),
    );
  }
  return list;
}

List<MemorySourceRef> _mergeSourceLists(
  List<MemorySourceRef> existing,
  List<MemorySourceRef> incoming,
) {
  final merged = <MemorySourceRef>[...existing];
  for (final ref in incoming) {
    if (!merged.contains(ref)) merged.add(ref);
  }
  return merged;
}

String _normalizeForDedup(String raw) =>
    raw.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

String _truncateSummary(String text, {int maxLength = 80}) {
  final singleLine = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  final runes = singleLine.runes.toList();
  if (runes.length <= maxLength) return singleLine;
  return '${String.fromCharCodes(runes.take(maxLength))}…';
}

/// 生成最小化遗忘抑制指纹（避免直接明文复制敏感正文）。
String suppressionFingerprintFor(String content) {
  final normalized = _normalizeForDedup(content);
  return sha256.convert(utf8.encode(normalized)).toString().substring(0, 24);
}

String memoryText(MemoryEntry e) {
  final scopeLabel = switch (e.scopeType) {
    MemoryScopeType.global => '全局',
    MemoryScopeType.assistant => e.ownerId ?? e.assistantId ?? '助手',
    MemoryScopeType.project => '项目:${e.ownerId ?? ''}',
  };
  final flags = <String>[
    if (e.locked) '已锁定',
    if (e.pinned) '置顶',
    if (e.topic.isNotEmpty) '主题:${e.topic}',
    if (e.category != MemoryCategory.fact) e.category.label,
  ];
  final extra = flags.isEmpty ? '' : '；${flags.join('/')}';
  return '[记忆 ${e.id} v${e.revision}；范围 $scopeLabel$extra；'
      '来源消息 ${e.sourceMessageId ?? '用户编辑'}；运行 ${e.sourceRunId ?? '无'}]\n${e.content}\n';
}

@Riverpod(keepAlive: true)
Future<MemoryRepository> memoryRepository(Ref ref) async =>
    MemoryRepository(await ref.watch(appDatabaseProvider.future));

@riverpod
Stream<List<MemoryEntry>> memories(Ref ref) async* {
  yield* (await ref.watch(memoryRepositoryProvider.future)).watch();
}
