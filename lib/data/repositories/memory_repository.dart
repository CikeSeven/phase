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
    DateTime? expiresAt,
    DateTime? confirmedAt,
    List<double>? embedding,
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
    final effectiveConfirmedAt =
        confirmedAt ?? (resolvedSourceType.isUserOrigin ? now : null);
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
      expiresAt: expiresAt,
      confirmedAt: effectiveConfirmedAt,
      embedding: embedding,
      enabled: enabled,
      createdAt: now,
      updatedAt: now,
    );
    await db.transaction(() async {
      await db.into(db.memoryEntries).insert(_entryCompanion(entry));
      await upsertMemorySearchFts(
        db,
        memoryId: entry.id,
        content: entry.content,
        enabled: entry.enabled,
      );
      await invalidateSummariesTx(resolved.scopeType, resolved.ownerId);
      await recordChangeLogTx(
        memoryId: entry.id,
        action: 'create',
        actor: actor,
        scopeType: resolved.scopeType,
        ownerId: resolved.ownerId,
        newRevision: 1,
        summary: _truncateSummary(trimmed),
        createdAt: now,
      );
    });
    return entry;
  });

  /// UPDATE 而不是 upsert：被删除的条目不会被迟到编辑重新创建，并可选强制乐观锁版本号校验。
  Future<MemoryEntry> update(
    String id, {
    String? content,
    bool? enabled,
    MemoryCategory? category,
    bool? pinned,
    DateTime? expiresAt,
    bool clearExpiresAt = false,
    List<MemorySourceRef>? appendSources,
    MemorySourceType? sourceType,
    DateTime? confirmedAt,
    List<double>? embedding,
    int? expectedRevision,
    MemoryScopeType? expectedScopeType,
    String? expectedOwnerId,
    String actor = 'user',
    String action = 'update',
  }) => _guard(() async {
    if (content != null) _validate(content);
    return db.transaction(() async {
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
      final now = DateTime.now();
      final nextContent = content?.trim() ?? existing.content;
      final nextEnabled = enabled ?? existing.enabled;
      final nextCategory = category ?? existing.category;
      final nextPinned = pinned ?? existing.pinned;
      final nextExpiresAt = clearExpiresAt
          ? null
          : (expiresAt ?? existing.expiresAt);
      final nextSourceType = sourceType ?? existing.sourceType;
      final nextConfirmedAt =
          confirmedAt ?? (actor == 'user' ? now : existing.confirmedAt);
      final nextSources = appendSources == null || appendSources.isEmpty
          ? existing.sources
          : _mergeSourceLists(existing.sources, appendSources);
      final nextRevision = existing.revision + 1;
      final nextEmbedding = embedding ?? existing.embedding;

      final count =
          await (db.update(db.memoryEntries)..where(
                (t) => t.id.equals(id) & t.revision.equals(existing.revision),
              ))
              .write(
                MemoryEntriesCompanion(
                  content: Value(nextContent),
                  enabled: Value(nextEnabled),
                  category: Value(nextCategory.name),
                  pinned: Value(nextPinned),
                  expiresAt: Value(nextExpiresAt),
                  sourceType: Value(nextSourceType.name),
                  confirmedAt: Value(nextConfirmedAt),
                  sourcesJson: Value(
                    jsonEncode([for (final s in nextSources) s.toJson()]),
                  ),
                  embeddingJson: Value(
                    nextEmbedding == null ? null : jsonEncode(nextEmbedding),
                  ),
                  revision: Value(nextRevision),
                  updatedAt: Value(now),
                ),
              );
      if (count == 0) {
        throw const OperationFailure('记忆已删除或版本已变化，请重新读取');
      }
      await upsertMemorySearchFts(
        db,
        memoryId: id,
        content: nextContent,
        enabled: nextEnabled,
      );
      await invalidateSummariesTx(existing.scopeType, existing.ownerId);
      final resolvedAction = action != 'update'
          ? action
          : (enabled != null && enabled != existing.enabled && content == null)
          ? (enabled ? 'enable' : 'disable')
          : (pinned != null && pinned != existing.pinned && content == null)
          ? (pinned ? 'pin' : 'unpin')
          : 'update';
      await recordChangeLogTx(
        memoryId: id,
        action: resolvedAction,
        actor: actor,
        scopeType: existing.scopeType,
        ownerId: existing.ownerId,
        previousRevision: existing.revision,
        newRevision: nextRevision,
        summary: _truncateSummary(nextContent),
        createdAt: now,
      );
      return existing.copyWith(
        content: nextContent,
        enabled: nextEnabled,
        category: nextCategory,
        pinned: nextPinned,
        expiresAt: nextExpiresAt,
        clearExpiresAt: clearExpiresAt,
        sourceType: nextSourceType,
        confirmedAt: nextConfirmedAt,
        sources: nextSources,
        embedding: nextEmbedding,
        revision: nextRevision,
        updatedAt: now,
      );
    });
  });

  /// 替换既有记忆内容（显式纠正优先于旧推断），保留来源并递增版本。
  Future<MemoryEntry> replace(
    String id, {
    required String content,
    required int expectedRevision,
    MemoryCategory? category,
    bool? pinned,
    DateTime? expiresAt,
    bool clearExpiresAt = false,
    List<MemorySourceRef>? appendSources,
    MemorySourceType? sourceType,
    MemoryScopeType? expectedScopeType,
    String? expectedOwnerId,
    String actor = 'mainModel',
  }) => update(
    id,
    content: content,
    category: category,
    pinned: pinned,
    expiresAt: expiresAt,
    clearExpiresAt: clearExpiresAt,
    appendSources: appendSources,
    sourceType: sourceType,
    expectedRevision: expectedRevision,
    expectedScopeType: expectedScopeType,
    expectedOwnerId: expectedOwnerId,
    actor: actor,
    action: 'replace',
  );

  /// 将多条同作用域记忆合并入目标条目（保留全部来源，删除被吸收条目，原子更新索引与摘要）。
  Future<MemoryEntry> merge({
    required String targetId,
    required List<String> mergeIds,
    required String mergedContent,
    int? expectedTargetRevision,
    Map<String, int> expectedMergeRevisions = const {},
    MemoryCategory? category,
    bool? enabled,
    bool? pinned,
    DateTime? expiresAt,
    bool clearExpiresAt = false,
    List<MemorySourceRef> extraSources = const [],
    MemoryScopeType? expectedScopeType,
    String? expectedOwnerId,
    String? excludeConsolidationJobId,
    String? excludeConsolidationOpId,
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
      var combinedSources = _mergeSourceLists(
        target.effectiveSources,
        extraSources,
      );
      var anyPinned = pinned ?? target.pinned;
      DateTime? confirmedAt = target.confirmedAt;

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
        combinedSources = _mergeSourceLists(
          combinedSources,
          other.effectiveSources,
        );
        if (other.pinned) anyPinned = true;
        if (other.confirmedAt != null &&
            (confirmedAt == null || other.confirmedAt!.isAfter(confirmedAt))) {
          confirmedAt = other.confirmedAt;
        }
        final deleted =
            await (db.delete(db.memoryEntries)..where(
                  (t) =>
                      t.id.equals(otherId) & t.revision.equals(other.revision),
                ))
                .go();
        if (deleted == 0) {
          throw OperationFailure('待合并记忆 $otherId 发生并发修改');
        }
        await deleteMemorySearchFts(db, otherId);
        await _invalidatePendingConsolidationOpsTx(
          otherId,
          excludeJobId: excludeConsolidationJobId,
          excludeOpId: excludeConsolidationOpId,
        );
      }

      final now = DateTime.now();
      final trimmed = mergedContent.trim();
      final nextRevision = target.revision + 1;
      final nextCategory = category ?? target.category;
      final nextEnabled = enabled ?? target.enabled;
      final nextExpiresAt = clearExpiresAt
          ? null
          : (expiresAt ?? target.expiresAt);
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
                  pinned: Value(anyPinned),
                  expiresAt: Value(nextExpiresAt),
                  confirmedAt: Value(confirmedAt),
                  sourcesJson: Value(
                    jsonEncode([for (final s in combinedSources) s.toJson()]),
                  ),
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
        enabled: nextEnabled,
      );
      await invalidateSummariesTx(target.scopeType, target.ownerId);
      await recordChangeLogTx(
        memoryId: targetId,
        action: 'merge',
        actor: actor,
        scopeType: target.scopeType,
        ownerId: target.ownerId,
        previousRevision: target.revision,
        newRevision: nextRevision,
        summary: _truncateSummary(trimmed),
        createdAt: now,
      );
      return target.copyWith(
        content: trimmed,
        enabled: nextEnabled,
        category: nextCategory,
        pinned: anyPinned,
        expiresAt: nextExpiresAt,
        clearExpiresAt: clearExpiresAt,
        confirmedAt: confirmedAt,
        sources: combinedSources,
        revision: nextRevision,
        updatedAt: now,
      );
    });
  });

  /// 删除记忆条目：同步清理 FTS5 索引、失效摘要与待审批整理候选，并可选写入最小化遗忘抑制记录。
  Future<void> delete(
    String id, {
    int? expectedRevision,
    MemoryScopeType? expectedScopeType,
    String? expectedOwnerId,
    bool suppress = false,
    String? suppressionTopic,
    String actor = 'user',
  }) => _guard(() async {
    await db.transaction(() async {
      final row = await (db.select(
        db.memoryEntries,
      )..where((t) => t.id.equals(id))).getSingleOrNull();
      if (row == null) {
        if (expectedRevision != null) {
          throw const OperationFailure('记忆已删除');
        }
        return;
      }
      final existing = memoryEntryFromRow(row);
      _assertRevisionAndScope(
        existing,
        expectedRevision: expectedRevision,
        expectedScopeType: expectedScopeType,
        expectedOwnerId: expectedOwnerId,
      );
      final deleted =
          await (db.delete(db.memoryEntries)..where(
                (t) => t.id.equals(id) & t.revision.equals(existing.revision),
              ))
              .go();
      if (deleted == 0) {
        throw const OperationFailure('记忆已删除或发生并发修改');
      }
      await deleteMemorySearchFts(db, id);
      await invalidateSummariesTx(existing.scopeType, existing.ownerId);
      await _invalidatePendingConsolidationOpsTx(id);
      final now = DateTime.now();
      if (suppress) {
        await insertSuppressionTx(
          scopeType: existing.scopeType,
          ownerId: existing.ownerId,
          content: existing.content,
          topicLabel: suppressionTopic,
          sourceMessageIds: [
            for (final s in existing.effectiveSources)
              if (s.messageId != null) s.messageId!,
          ],
          createdAt: now,
        );
      }
      await recordChangeLogTx(
        memoryId: id,
        action: suppress ? 'suppress' : 'delete',
        actor: actor,
        scopeType: existing.scopeType,
        ownerId: existing.ownerId,
        previousRevision: existing.revision,
        summary: _truncateSummary(existing.content),
        createdAt: now,
      );
    });
  });

  /// 写入前重复与冲突检测（仅在同作用域有效条目内比对）。
  Future<List<MemoryConflictMatch>> findConflicts({
    required String content,
    required MemoryScopeType scopeType,
    String? ownerId,
    double threshold = 0.45,
    List<double>? embedding,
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
    final matches = <MemoryConflictMatch>[];
    final now = DateTime.now();
    for (final row in rows) {
      final entry = memoryEntryFromRow(row);
      if (entry.isExpiredAt(now)) continue;
      final normalizedExisting = _normalizeForDedup(entry.content);
      final exact = normalizedExisting == normalizedInput;
      var sim = exact ? 1.0 : lexicalSemanticSimilarity(content, entry.content);
      if (!exact && embedding != null && entry.embedding != null) {
        final cos = cosineSimilarity(embedding, entry.embedding);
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

  /// 权限优先 + 中文 FTS5 + 词元/可选向量混合检索与排序。
  Future<List<ScoredMemoryHit>> searchScored(
    String query, {
    required MemoryAccessScope scope,
    String? assistantId,
    String? projectId,
    MemoryCategory? category,
    bool includeExpired = false,
    bool useSemanticHybrid = true,
    List<double>? queryEmbedding,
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
    final lowerTerms = extractSearchHighlightTerms(trimmed)
        .map((t) => t.toLowerCase())
        .toList();
    final lowerFull = trimmed.toLowerCase();

    final scored = <ScoredMemoryHit>[];
    for (final entry in entries) {
      final ftsRank = ftsRanks[entry.id];
      final ftsScore = ftsRank == null
          ? 0.0
          : 1.0 / (1.0 + _bm25Penalty(ftsRank));
      final lexical = lexicalSemanticSimilarity(trimmed, entry.content);
      final lowerContent = entry.content.toLowerCase();
      final exactContains = lowerContent.contains(lowerFull);
      final termHits = lowerTerms.isEmpty
          ? 0
          : lowerTerms.where((t) => lowerContent.contains(t)).length;
      final termCoverage = lowerTerms.isEmpty
          ? 0.0
          : termHits / lowerTerms.length;
      final semantic = useSemanticHybrid
          ? cosineSimilarity(queryEmbedding, entry.embedding)
          : null;

      final matched =
          ftsRank != null ||
          exactContains ||
          termHits > 0 ||
          lexical >= 0.18 ||
          (semantic != null && semantic >= 0.45);
      if (!matched) continue;

      final baseScore = math.max(
        ftsScore * 0.65 + termCoverage * 0.25 + lexical * 0.25,
        (exactContains ? 0.72 : 0.0) +
            termCoverage * 0.35 +
            lexical * 0.30 +
            (semantic != null && semantic > 0 ? semantic * 0.45 : 0.0),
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
    await (db.update(db.memorySummaries)..where(
          (t) =>
              t.scopeType.equals(scopeType.name) &
              (ownerId == null
                  ? t.ownerId.isNull()
                  : t.ownerId.equals(ownerId)),
        ))
        .write(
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
    required String summary,
    DateTime? createdAt,
  }) async {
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
            summary: summary,
            createdAt: createdAt ?? DateTime.now(),
          ),
        );
  }

  Future<MemorySuppression> insertSuppressionTx({
    required MemoryScopeType scopeType,
    String? ownerId,
    required String content,
    String? topicLabel,
    List<String> sourceMessageIds = const [],
    DateTime? createdAt,
  }) async {
    final now = createdAt ?? DateTime.now();
    final fingerprint = suppressionFingerprintFor(content);
    final keywords = extractSemanticTokens(content).take(12).toList();
    final label = (topicLabel?.trim().isNotEmpty ?? false)
        ? topicLabel!.trim()
        : _truncateSummary(content.trim(), maxLength: 36);
    final uniqueMsgIds = sourceMessageIds.toSet().toList();
    final suppression = MemorySuppression(
      id: generateId(),
      scopeType: scopeType,
      ownerId: ownerId,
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
    return suppression;
  }

  Future<void> _invalidatePendingConsolidationOpsTx(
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

  MemoryEntriesCompanion _entryCompanion(MemoryEntry entry) =>
      MemoryEntriesCompanion(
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
        expiresAt: Value(entry.expiresAt),
        confirmedAt: Value(entry.confirmedAt),
        embeddingJson: Value(
          entry.embedding == null ? null : jsonEncode(entry.embedding),
        ),
        content: Value(entry.content),
        enabled: Value(entry.enabled),
        createdAt: Value(entry.createdAt),
        updatedAt: Value(entry.updatedAt),
      );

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

MemoryEntry memoryEntryFromRow(MemoryEntryRow r) {
  final scopeType = MemoryScopeType.fromName(r.scopeType);
  final ownerId =
      r.ownerId ??
      (scopeType == MemoryScopeType.assistant ? r.assistantId : null);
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
    expiresAt: r.expiresAt,
    confirmedAt: r.confirmedAt,
    embedding: _decodeEmbedding(r.embeddingJson),
    enabled: r.enabled,
    createdAt: r.createdAt,
    updatedAt: r.updatedAt,
  );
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

List<double>? _decodeEmbedding(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return null;
    return [for (final item in decoded) (item as num).toDouble()];
  } on Object {
    return null;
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
    if (e.pinned) '置顶',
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
