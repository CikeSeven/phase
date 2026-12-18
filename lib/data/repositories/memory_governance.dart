import 'dart:convert';
import 'dart:math' as math;

import 'package:drift/drift.dart';

import '../../core/error/failure.dart';
import '../../core/utils/id.dart';
import '../datasources/local/app_database.dart';
import '../datasources/local/memory_search_fts.dart';
import '../models/memory_entry.dart';
import 'memory_repository.dart';

/// 记忆导入结果统计。
class MemoryImportResult {
  const MemoryImportResult({
    required this.importedCount,
    required this.skippedCount,
    this.skippedSuppressedCount = 0,
    this.importedSuppressionsCount = 0,
    this.skippedSuppressionsCount = 0,
    this.errors = const [],
  });

  final int importedCount;
  final int skippedCount;
  final int skippedSuppressedCount;
  final int importedSuppressionsCount;
  final int skippedSuppressionsCount;
  final List<String> errors;
}

/// 单次记忆操作撤销结果。
class UndoOperationResult {
  const UndoOperationResult({
    required this.operationId,
    required this.undone,
    this.reason,
    this.affectedMemoryIds = const [],
    this.restoredRevisionById = const {},
    this.removedSuppressionId,
  });

  final String operationId;
  final bool undone;
  final String? reason;
  final List<String> affectedMemoryIds;
  final Map<String, int> restoredRevisionById;
  final String? removedSuppressionId;
}

/// 批量记忆操作撤销结果。
class UndoBatchResult {
  const UndoBatchResult({required this.batchId, required this.results});

  final String batchId;
  final List<UndoOperationResult> results;

  int get undoneCount => results.where((r) => r.undone).length;
  int get skippedCount => results.where((r) => !r.undone).length;
  bool get allUndone => results.isNotEmpty && skippedCount == 0;
}

/// 「关于你」单条底层事实编辑指令（用于单来源行内改写或多来源勾选提交）。
class AboutYouEntryEdit {
  const AboutYouEntryEdit({
    required this.memoryId,
    required this.expectedRevision,
    this.content,
    this.topic,
    this.locked,
    this.pinned,
    this.delete = false,
    this.suppress = false,
    this.suppressionTopic,
  });

  final String memoryId;
  final int expectedRevision;
  final String? content;
  final String? topic;
  final bool? locked;
  final bool? pinned;
  final bool delete;
  final bool suppress;
  final String? suppressionTopic;
}

/// 「关于你」原子编辑提交结果。
class AboutYouEditResult {
  const AboutYouEditResult({
    required this.batchId,
    required this.updatedEntries,
    required this.deletedIds,
    required this.rebuiltScopeKeys,
  });

  final String batchId;
  final List<MemoryEntry> updatedEntries;
  final List<String> deletedIds;
  final Set<String> rebuiltScopeKeys;
}

/// 长期记忆治理能力扩展：派生摘要校验/重建、遗忘抑制、精准撤销、快照清理、「关于你」原子编辑与 JSON 导入导出。
///
/// 职责边界：
/// - 输入：作用域、记忆条目清单、操作/批次 ID、遗忘抑制参数或导入 JSON；
/// - 输出：经来源版本校验的 [MemorySummary]、[MemorySuppression]、[MemoryChangeLog]、撤销/编辑与导入导出结果；
/// - 副作用：读写 `memory_summaries`、`memory_suppressions`、`memory_change_logs` 与 `memory_entries`。
extension MemoryGovernanceX on MemoryRepository {
  // --- 派生综合摘要（按 scope_key 唯一存储、可重建、带来源 ID 与版本校验，不作为第二事实库） ---

  Stream<List<MemorySummary>> watchSummaries() async* {
    try {
      yield* (db.select(db.memorySummaries)
            ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)]))
          .watch()
          .map((rows) => rows.map(_summaryFromRow).toList());
    } on Failure {
      rethrow;
    } on Exception catch (e) {
      throw StorageFailure('读取记忆摘要失败', cause: e);
    }
  }

  Future<List<MemorySummary>> listSummaries() async {
    try {
      final rows = await (db.select(
        db.memorySummaries,
      )..orderBy([(t) => OrderingTerm.desc(t.updatedAt)])).get();
      return rows.map(_summaryFromRow).toList();
    } on Failure {
      rethrow;
    } on Exception catch (e) {
      throw StorageFailure('读取记忆摘要失败', cause: e);
    }
  }

  /// 读取指定作用域的有效派生摘要；若任一源条目或结构化要点来源已删除、停用、过期或版本不匹配，则同步标为失效并返回 null。
  Future<MemorySummary?> getValidSummary({
    required MemoryScopeType scopeType,
    String? ownerId,
    DateTime? now,
  }) async {
    try {
      if (scopeType != MemoryScopeType.global &&
          (ownerId == null || ownerId.trim().isEmpty)) {
        return null;
      }
      final scopeKey = memorySummaryScopeKey(scopeType, ownerId);
      final row = await (db.select(
        db.memorySummaries,
      )..where((t) => t.scopeKey.equals(scopeKey))).getSingleOrNull();
      if (row == null) return null;
      final summary = _summaryFromRow(row);
      if (!summary.valid || summary.content.trim().isEmpty) return null;
      if (summary.sourceEntryIds.isEmpty) {
        await invalidateSummariesTx(scopeType, ownerId);
        return null;
      }

      final current = now ?? DateTime.now();
      final sourceRows = await (db.select(
        db.memoryEntries,
      )..where((t) => t.id.isIn(summary.sourceEntryIds))).get();
      if (sourceRows.length != summary.sourceEntryIds.toSet().length) {
        await invalidateSummariesTx(scopeType, ownerId);
        return null;
      }
      final entryById = <String, MemoryEntry>{};
      for (final entryRow in sourceRows) {
        final entry = memoryEntryFromRow(entryRow);
        if (!entry.enabled || entry.isExpiredAt(current)) {
          await invalidateSummariesTx(scopeType, ownerId);
          return null;
        }
        final expectedRev = summary.sourceRevisions[entry.id];
        if (expectedRev != null && entry.revision != expectedRev) {
          await invalidateSummariesTx(scopeType, ownerId);
          return null;
        }
        entryById[entry.id] = entry;
      }
      for (final item in summary.structuredItems) {
        for (final sourceId in item.sourceEntryIds) {
          final entry = entryById[sourceId];
          if (entry == null) {
            await invalidateSummariesTx(scopeType, ownerId);
            return null;
          }
          final itemRev = item.sourceRevisions[sourceId];
          if (itemRev != null && entry.revision != itemRev) {
            await invalidateSummariesTx(scopeType, ownerId);
            return null;
          }
        }
      }
      return summary;
    } on Failure {
      rethrow;
    } on Exception catch (e) {
      throw StorageFailure('校验记忆摘要失败', cause: e);
    }
  }

  /// 保存经过校验的派生摘要（按 `scope_key` 覆盖同作用域旧摘要、写入结构化要点并递增版本号）。
  Future<MemorySummary> saveSummary({
    required MemoryScopeType scopeType,
    String? ownerId,
    required String content,
    required List<MemoryEntry> sourceEntries,
    List<MemorySummaryItem> structuredItems = const [],
    String? sourceModel,
  }) async {
    try {
      final normalizedOwner = scopeType == MemoryScopeType.global
          ? null
          : ownerId?.trim();
      if (scopeType != MemoryScopeType.global &&
          (normalizedOwner == null || normalizedOwner.isEmpty)) {
        throw OperationFailure('${scopeType.label}作用域摘要必须指定所有者 ID');
      }
      final scopeKey = memorySummaryScopeKey(scopeType, normalizedOwner);
      return await db.transaction(() async {
        final existing = await (db.select(
          db.memorySummaries,
        )..where((t) => t.scopeKey.equals(scopeKey))).getSingleOrNull();
        final id = existing?.id ?? generateId();
        final nextVersion = (existing?.version ?? 0) + 1;
        final now = DateTime.now();
        final ids = [for (final e in sourceEntries) e.id];
        final revisions = {for (final e in sourceEntries) e.id: e.revision};
        final trimmed = content.trim();
        final itemsJson = structuredItems.isEmpty
            ? null
            : jsonEncode([for (final item in structuredItems) item.toJson()]);
        await db
            .into(db.memorySummaries)
            .insertOnConflictUpdate(
              MemorySummariesCompanion(
                id: Value(id),
                scopeType: Value(scopeType.name),
                ownerId: Value(normalizedOwner),
                scopeKey: Value(scopeKey),
                content: Value(trimmed),
                structuredItemsJson: Value(itemsJson),
                sourceEntryIdsJson: Value(jsonEncode(ids)),
                sourceRevisionsJson: Value(jsonEncode(revisions)),
                version: Value(nextVersion),
                valid: Value(trimmed.isNotEmpty && ids.isNotEmpty),
                sourceModel: Value(sourceModel),
                updatedAt: Value(now),
              ),
            );
        return MemorySummary(
          id: id,
          scopeType: scopeType,
          ownerId: normalizedOwner,
          scopeKey: scopeKey,
          content: trimmed,
          structuredItems: List.unmodifiable(structuredItems),
          sourceEntryIds: ids,
          sourceRevisions: revisions,
          version: nextVersion,
          valid: trimmed.isNotEmpty && ids.isNotEmpty,
          sourceModel: sourceModel,
          updatedAt: now,
        );
      });
    } on Failure {
      rethrow;
    } on Exception catch (e) {
      throw StorageFailure('保存记忆摘要失败', cause: e);
    }
  }

  /// 基于当前作用域内所有有效、未过期条目即时重建结构化确定性派生摘要（无需模型调用）。
  ///
  /// 优先保留 `locked`、`pinned`、`isUserConfirmed` 等稳定核心偏好，避免无关新条目挤出关键事实；
  /// 按主题分组渲染简洁文本并输出带来源 ID 与版本的 [MemorySummaryItem] 清单。
  Future<MemorySummary?> rebuildDeterministicSummary({
    required MemoryScopeType scopeType,
    String? ownerId,
    int maxEntries = 12,
    int maxCharacters = 1200,
    DateTime? now,
  }) async {
    try {
      final normalizedOwner = scopeType == MemoryScopeType.global
          ? null
          : ownerId?.trim();
      if (scopeType != MemoryScopeType.global &&
          (normalizedOwner == null || normalizedOwner.isEmpty)) {
        return null;
      }
      final current = now ?? DateTime.now();
      final rows =
          await (db.select(db.memoryEntries)..where(
                (t) =>
                    t.scopeType.equals(scopeType.name) &
                    (normalizedOwner == null
                        ? t.ownerId.isNull()
                        : t.ownerId.equals(normalizedOwner)) &
                    t.enabled.equals(true),
              ))
              .get();
      final active = [
        for (final row in rows)
          if (!memoryEntryFromRow(row).isExpiredAt(current))
            memoryEntryFromRow(row),
      ];
      if (active.isEmpty) {
        await invalidateSummariesTx(scopeType, normalizedOwner);
        return null;
      }

      active.sort(_compareSummaryPriority);

      final picked = <MemoryEntry>[];
      final items = <MemorySummaryItem>[];
      var estimatedChars = 0;
      for (final entry in active.take(maxEntries)) {
        final topicLabel = _resolvedSummaryTopic(entry);
        final single = entry.content.replaceAll(RegExp(r'\s+'), ' ').trim();
        final lineLen = topicLabel.length + single.length + 6;
        if (estimatedChars + lineLen > maxCharacters && picked.isNotEmpty) {
          break;
        }
        picked.add(entry);
        items.add(
          MemorySummaryItem(
            id: entry.id,
            topic: topicLabel,
            text: single,
            sourceEntryIds: [entry.id],
            sourceRevisions: {entry.id: entry.revision},
          ),
        );
        estimatedChars += lineLen;
      }

      // 按主题分组渲染，同时保持每主题首次出现顺序与稳定优先级一致。
      final grouped = <String, List<MemorySummaryItem>>{};
      for (final item in items) {
        grouped.putIfAbsent(item.topic, () => []).add(item);
      }
      final renderedLines = <String>[];
      var usedChars = 0;
      for (final entry in grouped.entries) {
        final topic = entry.key;
        final groupItems = entry.value;
        final line = groupItems.length == 1
            ? '- [$topic] ${groupItems.first.text}'
            : '- [$topic] ${groupItems.map((e) => e.text).join('；')}';
        if (usedChars + line.length + 1 > maxCharacters &&
            renderedLines.isNotEmpty) {
          break;
        }
        renderedLines.add(line);
        usedChars += line.length + 1;
      }

      return await saveSummary(
        scopeType: scopeType,
        ownerId: normalizedOwner,
        content: renderedLines.join('\n'),
        sourceEntries: picked,
        structuredItems: items,
        sourceModel: 'local-deterministic',
      );
    } on Failure {
      rethrow;
    } on Exception catch (e) {
      throw StorageFailure('重建记忆摘要失败', cause: e);
    }
  }

  // --- 遗忘抑制记录 ---

  Stream<List<MemorySuppression>> watchSuppressions() async* {
    try {
      yield* (db.select(db.memorySuppressions)
            ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]))
          .watch()
          .map((rows) => rows.map(_suppressionFromRow).toList());
    } on Failure {
      rethrow;
    } on Exception catch (e) {
      throw StorageFailure('读取遗忘抑制记录失败', cause: e);
    }
  }

  Future<List<MemorySuppression>> listSuppressions({
    MemoryScopeType? scopeType,
    String? ownerId,
  }) async {
    try {
      final query = db.select(db.memorySuppressions)
        ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]);
      if (scopeType != null) {
        query.where(
          (t) =>
              t.scopeType.equals(scopeType.name) &
              (ownerId == null
                  ? t.ownerId.isNull()
                  : t.ownerId.equals(ownerId)),
        );
      }
      return (await query.get()).map(_suppressionFromRow).toList();
    } on Failure {
      rethrow;
    } on Exception catch (e) {
      throw StorageFailure('读取遗忘抑制记录失败', cause: e);
    }
  }

  Future<MemorySuppression> addSuppression({
    required MemoryScopeType scopeType,
    String? ownerId,
    required String content,
    String? topicLabel,
    List<String> sourceMessageIds = const [],
  }) async {
    try {
      return await db.transaction(
        () => insertSuppressionTx(
          scopeType: scopeType,
          ownerId: ownerId,
          content: content,
          topicLabel: topicLabel,
          sourceMessageIds: sourceMessageIds,
        ),
      );
    } on Failure {
      rethrow;
    } on Exception catch (e) {
      throw StorageFailure('写入遗忘抑制记录失败', cause: e);
    }
  }

  Future<void> deleteSuppression(String id) async {
    try {
      await (db.delete(
        db.memorySuppressions,
      )..where((t) => t.id.equals(id))).go();
    } on Failure {
      rethrow;
    } on Exception catch (e) {
      throw StorageFailure('删除遗忘抑制记录失败', cause: e);
    }
  }

  /// 检查候选记忆内容或来源是否命中遗忘抑制记录（命中同作用域或全局抑制均拦截重建）。
  Future<MemorySuppression?> findMatchingSuppression({
    required String content,
    required MemoryScopeType scopeType,
    String? ownerId,
    Iterable<String> sourceMessageIds = const [],
  }) async {
    try {
      return await findMatchingSuppressionTx(
        content: content,
        scopeType: scopeType,
        ownerId: ownerId,
        sourceMessageIds: sourceMessageIds,
      );
    } on Failure {
      rethrow;
    } on Exception catch (e) {
      throw StorageFailure('检查遗忘抑制失败', cause: e);
    }
  }

  // --- 变更审计日志、精准撤销与快照清理 ---

  Stream<List<MemoryChangeLog>> watchChangeLogs({
    String? memoryId,
    int limit = 100,
  }) async* {
    try {
      final query = db.select(db.memoryChangeLogs)
        ..orderBy([
          (t) => OrderingTerm.desc(t.createdAt),
          (t) => OrderingTerm.desc(t.newRevision),
          (t) => OrderingTerm.desc(t.id),
        ])
        ..limit(limit);
      if (memoryId != null) {
        query.where((t) => t.memoryId.equals(memoryId));
      }
      yield* query.watch().map((rows) => rows.map(_changeLogFromRow).toList());
    } on Failure {
      rethrow;
    } on Exception catch (e) {
      throw StorageFailure('读取记忆变更记录失败', cause: e);
    }
  }

  Future<List<MemoryChangeLog>> listChangeLogs({
    String? memoryId,
    int limit = 100,
  }) async {
    try {
      final query = db.select(db.memoryChangeLogs)
        ..orderBy([
          (t) => OrderingTerm.desc(t.createdAt),
          (t) => OrderingTerm.desc(t.newRevision),
          (t) => OrderingTerm.desc(t.id),
        ])
        ..limit(limit);
      if (memoryId != null) {
        query.where((t) => t.memoryId.equals(memoryId));
      }
      return (await query.get()).map(_changeLogFromRow).toList();
    } on Failure {
      rethrow;
    } on Exception catch (e) {
      throw StorageFailure('读取记忆变更记录失败', cause: e);
    }
  }

  /// 按日志 ID 查找所属 `operationId` 并执行操作级精准撤销。
  Future<UndoOperationResult> undoChangeLog(
    String logId, {
    bool Function(MemoryScopeType scopeType, String? ownerId)? canModifyScope,
    String actor = 'user',
    DateTime? now,
  }) async {
    try {
      final row = await (db.select(
        db.memoryChangeLogs,
      )..where((t) => t.id.equals(logId))).getSingleOrNull();
      if (row == null) {
        return const UndoOperationResult(
          operationId: '',
          undone: false,
          reason: '未找到对应的变更记录',
        );
      }
      final opId = row.operationId;
      if (opId == null || opId.isEmpty) {
        return const UndoOperationResult(
          operationId: '',
          undone: false,
          reason: '旧版记录缺少操作快照，仅供查看',
        );
      }
      return await undoOperation(
        opId,
        canModifyScope: canModifyScope,
        actor: actor,
        now: now,
      );
    } on Failure {
      rethrow;
    } on Exception catch (e) {
      throw StorageFailure('撤销记忆变更失败', cause: e);
    }
  }

  /// 精准撤销单次业务操作（含合并等触及多条 ID 的复合操作）：
  /// 校验未撤销、未过期、有快照、权限合法，且所有主次条目版本均未被后续修改或复用。
  Future<UndoOperationResult> undoOperation(
    String operationId, {
    bool Function(MemoryScopeType scopeType, String? ownerId)? canModifyScope,
    String actor = 'user',
    DateTime? now,
  }) async {
    try {
      final current = now ?? DateTime.now();
      return await db.transaction(() async {
        final rows =
            await (db.select(db.memoryChangeLogs)
                  ..where((t) => t.operationId.equals(operationId))
                  ..orderBy([
                    (t) => OrderingTerm.asc(t.createdAt),
                    (t) => OrderingTerm.asc(t.id),
                  ]))
                .get();
        if (rows.isEmpty) {
          return UndoOperationResult(
            operationId: operationId,
            undone: false,
            reason: '未找到对应操作记录',
          );
        }
        final logs = [for (final r in rows) _changeLogFromRow(r)];
        final chain = [
          _UndoOperationGroup(operationId: operationId, logs: logs),
        ];
        final outcome = await _undoOperationChainTx(
          chain,
          canModifyScope: canModifyScope,
          actor: actor,
          now: current,
        );
        return outcome.single;
      });
    } on Failure {
      rethrow;
    } on Exception catch (e) {
      throw StorageFailure('撤销记忆操作失败', cause: e);
    }
  }

  /// 按时间逆序批量撤销同一 `batchId` 下的操作：
  /// 涉及同一条目的连续操作先按连通链合并校验，互不相关的操作互不影响、可分别成功。
  Future<UndoBatchResult> undoBatch(
    String batchId, {
    bool Function(MemoryScopeType scopeType, String? ownerId)? canModifyScope,
    String actor = 'user',
    DateTime? now,
  }) async {
    try {
      final current = now ?? DateTime.now();
      final rows =
          await (db.select(db.memoryChangeLogs)
                ..where((t) => t.batchId.equals(batchId))
                ..orderBy([
                  (t) => OrderingTerm.desc(t.createdAt),
                  (t) => OrderingTerm.desc(t.newRevision),
                  (t) => OrderingTerm.desc(t.id),
                ]))
              .get();
      if (rows.isEmpty) {
        return UndoBatchResult(batchId: batchId, results: const []);
      }

      // 按 operationId 聚合，过滤不可撤销类型（undo / purge），并按最新→最旧排序。
      final byOp = <String, List<MemoryChangeLog>>{};
      for (final row in rows) {
        final log = _changeLogFromRow(row);
        if (log.action == 'undo' || log.action == 'purge') continue;
        final opId = log.operationId;
        if (opId == null || opId.isEmpty) continue;
        byOp.putIfAbsent(opId, () => []).add(log);
      }
      if (byOp.isEmpty) {
        return UndoBatchResult(batchId: batchId, results: const []);
      }

      final groups = [
        for (final entry in byOp.entries)
          _UndoOperationGroup(operationId: entry.key, logs: entry.value),
      ]..sort(_compareUndoGroupsDesc);

      // 按共享 memoryId 划分连通分量，使同一条目的连续变更作为一个原子链合并校验，互不相关操作独立成组。
      final components = _partitionConnectedUndoGroups(groups);
      final results = <UndoOperationResult>[];
      for (final component in components) {
        component.sort(_compareUndoGroupsDesc);
        final componentResults = await db.transaction(
          () => _undoOperationChainTx(
            component,
            canModifyScope: canModifyScope,
            actor: actor,
            now: current,
          ),
        );
        results.addAll(componentResults);
      }
      return UndoBatchResult(batchId: batchId, results: results);
    } on Failure {
      rethrow;
    } on Exception catch (e) {
      throw StorageFailure('批量撤销记忆变更失败', cause: e);
    }
  }

  /// 彻底清除可恢复快照（保留不含原文的审计元数据与遗忘抑制记录）。
  Future<int> purgeUndoSnapshots({
    String? memoryId,
    String? logId,
    bool expiredOnly = false,
    String actor = 'user',
    DateTime? now,
  }) async {
    try {
      final current = now ?? DateTime.now();
      return await db.transaction(() async {
        final scrubbed = !expiredOnly && (memoryId != null || logId != null);
        final cleared = await clearChangeLogSnapshotsTx(
          memoryId: memoryId,
          logId: logId,
          expiredOnly: expiredOnly,
          scrubSummary: scrubbed,
          replacementSummary: scrubbed ? '已彻底清除可恢复快照' : null,
          now: current,
        );
        if (!expiredOnly && cleared > 0) {
          await recordChangeLogTx(
            memoryId: memoryId ?? '_all_',
            action: 'purge',
            actor: actor,
            scopeType: MemoryScopeType.global,
            summary: '已彻底清除 $cleared 条可恢复快照',
            createdAt: current,
          );
        }
        return cleared;
      });
    } on Failure {
      rethrow;
    } on Exception catch (e) {
      throw StorageFailure('彻底清除记忆快照失败', cause: e);
    }
  }

  /// 面向「关于你」单来源/多来源要点的原子编辑提交：
  /// 一次性校验全部选中条目版本后应用正文、锁定或删除，未选条目保持不变，并仅重建受影响作用域摘要。
  Future<AboutYouEditResult> applyAboutYouEdits(
    List<AboutYouEntryEdit> edits, {
    String actor = 'user',
    DateTime? now,
  }) async {
    try {
      if (edits.isEmpty) {
        return const AboutYouEditResult(
          batchId: '',
          updatedEntries: [],
          deletedIds: [],
          rebuiltScopeKeys: {},
        );
      }
      final seenIds = <String>{};
      for (final edit in edits) {
        if (!seenIds.add(edit.memoryId)) {
          throw OperationFailure('重复选择了同一记忆条目 ${edit.memoryId}');
        }
      }

      final current = now ?? DateTime.now();
      final batchId = generateId();
      final updatedEntries = <MemoryEntry>[];
      final deletedIds = <String>[];
      final affectedScopes = <(MemoryScopeType, String?)>{};

      await db.transaction(() async {
        // 第一阶段：原子校验所有选中条目的存在性与当前版本，任一冲突整批拒绝。
        final snapshotById = <String, MemoryEntry>{};
        for (final edit in edits) {
          final row = await (db.select(
            db.memoryEntries,
          )..where((t) => t.id.equals(edit.memoryId))).getSingleOrNull();
          if (row == null) {
            throw OperationFailure('所选记忆 ${edit.memoryId} 已被删除，请刷新后重试');
          }
          final existing = memoryEntryFromRow(row);
          if (existing.revision != edit.expectedRevision) {
            throw OperationFailure(
              '记忆版本已更新（当前 v${existing.revision}，请求 v${edit.expectedRevision}），请刷新差异后再提交',
            );
          }
          snapshotById[edit.memoryId] = existing;
        }

        // 第二阶段：在同事务内逐项提交选中修改，未选条目保持原状。
        for (final edit in edits) {
          final existing = snapshotById[edit.memoryId]!;
          affectedScopes.add((existing.scopeType, existing.ownerId));
          if (edit.delete) {
            await deleteEntryTx(
              edit.memoryId,
              expectedRevision: edit.expectedRevision,
              expectedScopeType: existing.scopeType,
              expectedOwnerId: existing.ownerId,
              suppress: edit.suppress,
              suppressionTopic: edit.suppressionTopic,
              batchId: batchId,
              actor: actor,
              now: current,
            );
            deletedIds.add(edit.memoryId);
          } else {
            final editingContent =
                edit.content != null &&
                edit.content!.trim() != existing.content;
            final updated = await updateEntryTx(
              edit.memoryId,
              content: edit.content,
              topic: edit.topic,
              locked: edit.locked,
              pinned: edit.pinned,
              sourceType: editingContent ? MemorySourceType.userEdited : null,
              confirmedAt: editingContent ? current : null,
              expectedRevision: edit.expectedRevision,
              expectedScopeType: existing.scopeType,
              expectedOwnerId: existing.ownerId,
              batchId: batchId,
              actor: actor,
              now: current,
            );
            updatedEntries.add(updated);
          }
        }
      });

      // 仅重建受影响作用域的派生摘要，不触碰无关作用域。
      final rebuiltKeys = <String>{};
      for (final scope in affectedScopes) {
        await rebuildDeterministicSummary(
          scopeType: scope.$1,
          ownerId: scope.$2,
          now: current,
        );
        if (scope.$1 == MemoryScopeType.global ||
            (scope.$2 != null && scope.$2!.trim().isNotEmpty)) {
          rebuiltKeys.add(memorySummaryScopeKey(scope.$1, scope.$2));
        }
      }
      return AboutYouEditResult(
        batchId: batchId,
        updatedEntries: updatedEntries,
        deletedIds: deletedIds,
        rebuiltScopeKeys: rebuiltKeys,
      );
    } on Failure {
      rethrow;
    } on Exception catch (e) {
      throw StorageFailure('保存「关于你」修改失败', cause: e);
    }
  }

  Future<List<UndoOperationResult>> _undoOperationChainTx(
    List<_UndoOperationGroup> descGroups, {
    required bool Function(MemoryScopeType scopeType, String? ownerId)?
    canModifyScope,
    required String actor,
    required DateTime now,
  }) async {
    List<UndoOperationResult> skipAll(String reason) => [
      for (final g in descGroups)
        UndoOperationResult(
          operationId: g.operationId,
          undone: false,
          reason: reason,
          affectedMemoryIds: g.memoryIds.toList(),
        ),
    ];

    // 1. 校验每条日志的可撤销基础条件、快照完整性与作用域权限。
    final allLogIds = <String>{};
    final allMemoryIds = <String>{};
    for (final group in descGroups) {
      for (final log in group.logs) {
        allLogIds.add(log.id);
        allMemoryIds.add(log.memoryId);
        if (log.action == 'undo' || log.action == 'purge') {
          return skipAll('该变更记录不可撤销');
        }
        if (log.isUndone) {
          return skipAll('该操作已撤销，无法重复撤销');
        }
        if (log.undoExpiresAt != null && !log.undoExpiresAt!.isAfter(now)) {
          return skipAll('撤销期限已过');
        }
        if (!log.hasSnapshot) {
          return skipAll('缺少可恢复快照');
        }
        if (!_isScopeValidAndAuthorized(
          log.scopeType,
          log.ownerId,
          canModifyScope,
        )) {
          return skipAll('当前权限不允许撤销该作用域的变更');
        }
        for (final snap in [log.beforeSnapshot, log.afterSnapshot]) {
          if (snap == null) continue;
          final snapScope = MemoryScopeType.fromName(
            snap['scopeType'] as String?,
          );
          final snapOwner = snapScope == MemoryScopeType.global
              ? null
              : (snap['ownerId'] as String?)?.trim();
          if (!_isScopeValidAndAuthorized(
            snapScope,
            snapOwner,
            canModifyScope,
          )) {
            return skipAll('当前权限不允许撤销该作用域的变更');
          }
        }
      }
    }

    // 2. 加载涉及的全部记忆当前行状态，按逆序模拟版本链校验。
    final existingRows = await (db.select(
      db.memoryEntries,
    )..where((t) => t.id.isIn(allMemoryIds.toList()))).get();
    final initialById = <String, MemoryEntry?>{
      for (final id in allMemoryIds) id: null,
      for (final row in existingRows) row.id: memoryEntryFromRow(row),
    };
    final trackedById = <String, _UndoTrackedEntry>{
      for (final id in allMemoryIds)
        id: _UndoTrackedEntry(
          exists: initialById[id] != null,
          revision: initialById[id]?.revision,
          entry: initialById[id],
        ),
    };
    final representativeLogById = <String, MemoryChangeLog>{};

    for (final group in descGroups) {
      for (final log in group.logs) {
        representativeLogById.putIfAbsent(log.memoryId, () => log);
        final tracked = trackedById[log.memoryId]!;
        final hasBefore = log.beforeSnapshot != null;
        final hasAfter = log.afterSnapshot != null;

        if (!hasBefore && hasAfter) {
          // 撤销新增（create / import）：当前必须存活且版本完全匹配。
          if (!tracked.exists ||
              log.newRevision == null ||
              tracked.revision != log.newRevision) {
            return skipAll('目标记忆已被后续修改或删除，已跳过撤销');
          }
          tracked
            ..exists = false
            ..revision = null
            ..entry = null;
        } else if (hasBefore && hasAfter) {
          // 撤销修改/替换/合并主项/状态变更：当前必须存活且版本完全匹配。
          if (!tracked.exists ||
              log.newRevision == null ||
              tracked.revision != log.newRevision) {
            return skipAll('目标记忆已被后续修改，已跳过撤销');
          }
          final prev = MemoryEntry.fromSnapshotJson(log.beforeSnapshot!);
          tracked
            ..exists = true
            ..revision = log.previousRevision ?? prev.revision
            ..entry = prev;
        } else if (hasBefore && !hasAfter) {
          // 撤销删除/遗忘/合并次级被吸收项：当前必须缺失且该删除日志为该 ID 最近一次非撤销变更。
          if (tracked.exists) {
            return skipAll('目标记忆 ID 已被复用或重新创建，无法恢复');
          }
          if (!tracked.verifiedDeleteLatest) {
            final hasNewer = await _hasNewerLogForMemoryTx(
              memoryId: log.memoryId,
              deleteLog: log,
              excludedLogIds: allLogIds,
            );
            if (hasNewer) {
              return skipAll('目标记忆在删除后已有更新记录，无法恢复');
            }
            tracked.verifiedDeleteLatest = true;
          }
          final prev = MemoryEntry.fromSnapshotJson(log.beforeSnapshot!);
          tracked
            ..exists = true
            ..revision = log.previousRevision ?? prev.revision
            ..entry = prev;
        } else {
          return skipAll('缺少可恢复快照');
        }
      }
    }

    // 3. 校验全部通过：一次性将每个触及 ID 落到最终回退状态并分配严格递增的 revision。
    final restoredRevs = <String, int>{};
    for (final id in allMemoryIds) {
      final initial = initialById[id];
      final target = trackedById[id]!;
      final repLog = representativeLogById[id]!;
      final maxRev = await _maxRevisionForMemoryTx(id);
      final nextRev = maxRev + 1;

      if (!target.exists) {
        if (initial != null) {
          final deleted =
              await (db.delete(db.memoryEntries)..where(
                    (t) =>
                        t.id.equals(id) & t.revision.equals(initial.revision),
                  ))
                  .go();
          if (deleted == 0) {
            throw const OperationFailure('撤销期间记忆发生并发变更，请重试');
          }
          await deleteMemorySearchFts(db, id);
          await invalidateSummariesTx(initial.scopeType, initial.ownerId);
          await invalidatePendingConsolidationOpsTx(id);
          if (initial.legacyProfileField != null) {
            await syncLegacyProfileCompatTx(
              initial.legacyProfileField!,
              entryId: id,
              removeMapping: true,
              now: now,
            );
          }
        }
        await recordChangeLogTx(
          memoryId: id,
          action: 'undo',
          actor: actor,
          scopeType: initial?.scopeType ?? repLog.scopeType,
          ownerId: initial?.ownerId ?? repLog.ownerId,
          previousRevision: initial?.revision ?? repLog.newRevision,
          newRevision: nextRev,
          batchId: repLog.batchId,
          operationId: generateId(),
          summary: '已撤销：${repLog.actionLabel}',
          createdAt: now,
        );
        restoredRevs[id] = nextRev;
      } else {
        final restored = target.entry!.copyWith(
          revision: nextRev,
          clearEmbedding: true,
          updatedAt: now,
        );
        if (initial != null) {
          final updated =
              await (db.update(db.memoryEntries)..where(
                    (t) =>
                        t.id.equals(id) & t.revision.equals(initial.revision),
                  ))
                  .write(entryCompanion(restored));
          if (updated == 0) {
            throw const OperationFailure('撤销期间记忆发生并发变更，请重试');
          }
          if (initial.scopeType != restored.scopeType ||
              initial.ownerId != restored.ownerId) {
            await invalidateSummariesTx(initial.scopeType, initial.ownerId);
          }
        } else {
          await db.into(db.memoryEntries).insert(entryCompanion(restored));
        }
        await upsertMemorySearchFts(
          db,
          memoryId: restored.id,
          content: restored.content,
          topic: restored.topic,
          enabled: restored.enabled,
        );
        await invalidateSummariesTx(restored.scopeType, restored.ownerId);
        await invalidatePendingConsolidationOpsTx(restored.id);
        if (restored.legacyProfileField != null) {
          await syncLegacyProfileCompatTx(
            restored.legacyProfileField!,
            entryId: restored.id,
            removeMapping: !restored.enabled,
            now: now,
          );
        }
        await recordChangeLogTx(
          memoryId: restored.id,
          action: 'undo',
          actor: actor,
          scopeType: restored.scopeType,
          ownerId: restored.ownerId,
          previousRevision: initial?.revision ?? repLog.newRevision,
          newRevision: nextRev,
          batchId: repLog.batchId,
          operationId: generateId(),
          summary: '已撤销：${repLog.actionLabel}',
          createdAt: now,
        );
        restoredRevs[id] = nextRev;
      }
    }

    // 4. 标记本组内所有原操作日志为已撤销。
    await (db.update(db.memoryChangeLogs)..where((t) => t.id.isIn(allLogIds)))
        .write(MemoryChangeLogsCompanion(undoneAt: Value(now)));

    // 5. 仅解除归本次撤销操作创建且不再被其他有效日志引用的遗忘抑制记录。
    final removedByOp = <String, String>{};
    for (final group in descGroups) {
      for (final log in group.logs) {
        final sid = log.suppressionId;
        if (sid == null || sid.isEmpty) continue;
        if (log.beforeSnapshot?['_suppressionCreatedByOp'] == false) continue;
        final otherRefs =
            await (db.select(db.memoryChangeLogs)..where(
                  (t) =>
                      t.suppressionId.equals(sid) &
                      t.undoneAt.isNull() &
                      t.id.isNotIn(allLogIds),
                ))
                .get();
        if (otherRefs.isNotEmpty) continue;
        final deleted = await (db.delete(
          db.memorySuppressions,
        )..where((t) => t.id.equals(sid))).go();
        if (deleted > 0) {
          removedByOp[group.operationId] = sid;
        }
      }
    }

    return [
      for (final group in descGroups)
        UndoOperationResult(
          operationId: group.operationId,
          undone: true,
          affectedMemoryIds: group.memoryIds.toList(),
          restoredRevisionById: {
            for (final id in group.memoryIds)
              if (restoredRevs.containsKey(id)) id: restoredRevs[id]!,
          },
          removedSuppressionId: removedByOp[group.operationId],
        ),
    ];
  }

  Future<bool> _hasNewerLogForMemoryTx({
    required String memoryId,
    required MemoryChangeLog deleteLog,
    required Set<String> excludedLogIds,
  }) async {
    final rows =
        await (db.select(db.memoryChangeLogs)..where(
              (t) => t.memoryId.equals(memoryId) & t.action.isNotValue('purge'),
            ))
            .get();
    final deleteRev = deleteLog.newRevision;
    for (final row in rows) {
      if (excludedLogIds.contains(row.id) || row.id == deleteLog.id) continue;
      if (deleteRev != null) {
        if ((row.newRevision != null && row.newRevision! > deleteRev) ||
            (row.previousRevision != null &&
                row.previousRevision! >= deleteRev)) {
          return true;
        }
      } else if (row.createdAt.isAfter(deleteLog.createdAt)) {
        return true;
      }
    }
    return false;
  }

  Future<int> _maxRevisionForMemoryTx(String memoryId) async {
    var maxRev = 0;
    final entryRow = await (db.select(
      db.memoryEntries,
    )..where((t) => t.id.equals(memoryId))).getSingleOrNull();
    if (entryRow != null) {
      maxRev = math.max(maxRev, entryRow.revision);
    }
    final logRow = await db
        .customSelect(
          'SELECT '
          'COALESCE(MAX(new_revision), 0) AS max_new, '
          'COALESCE(MAX(previous_revision), 0) AS max_prev '
          'FROM memory_change_logs '
          'WHERE memory_id = ?',
          variables: [Variable.withString(memoryId)],
        )
        .getSingleOrNull();
    if (logRow != null) {
      maxRev = math.max(maxRev, logRow.read<int>('max_new'));
      maxRev = math.max(maxRev, logRow.read<int>('max_prev'));
    }
    return maxRev;
  }

  // --- 版本化 JSON 导入导出（绝不导出撤销快照或向量） ---

  Future<String> exportMemoriesJson() async {
    final entries = await listAll();
    final suppressions = await listSuppressions();
    final payload = {
      'schema': 'phase.memories.v1',
      'exportedAt': DateTime.now().toIso8601String(),
      'entries': [
        for (final e in entries)
          {
            'id': e.id,
            'scopeType': e.scopeType.name,
            if (e.ownerId != null) 'ownerId': e.ownerId,
            'category': e.category.name,
            'sourceType': e.sourceType.name,
            'content': e.content,
            'enabled': e.enabled,
            'pinned': e.pinned,
            'locked': e.locked,
            if (e.topic.isNotEmpty) 'topic': e.topic,
            'revision': e.revision,
            if (e.expiresAt != null)
              'expiresAt': e.expiresAt!.toIso8601String(),
            'sources': [for (final s in e.effectiveSources) s.toJson()],
            'createdAt': e.createdAt.toIso8601String(),
            'updatedAt': e.updatedAt.toIso8601String(),
          },
      ],
      'suppressions': [
        for (final s in suppressions)
          {
            'scopeType': s.scopeType.name,
            if (s.ownerId != null) 'ownerId': s.ownerId,
            'fingerprint': s.fingerprint,
            'topicLabel': s.topicLabel,
            'keywords': s.keywords,
            'sourceMessageIds': s.sourceMessageIds,
          },
      ],
    };
    return const JsonEncoder.withIndent('  ').convert(payload);
  }

  Future<MemoryImportResult> importMemoriesJson(
    String raw, {
    bool skipDuplicates = true,
    bool respectSuppressions = true,
  }) async {
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      throw const OperationFailure('导入内容不是合法的 JSON 格式');
    }
    final List<dynamic> rawEntries;
    final List<dynamic> rawSuppressions;
    if (decoded is Map<String, dynamic> && decoded['entries'] is List) {
      rawEntries = decoded['entries'] as List;
      rawSuppressions = decoded['suppressions'] is List
          ? decoded['suppressions'] as List
          : const [];
    } else if (decoded is List) {
      rawEntries = decoded;
      rawSuppressions = const [];
    } else {
      throw const OperationFailure('导入 JSON 缺少 entries 列表');
    }

    var imported = 0;
    var skipped = 0;
    var skippedSuppressed = 0;
    var importedSuppressions = 0;
    var skippedSuppressions = 0;
    final errors = <String>[];

    for (var i = 0; i < rawEntries.length; i++) {
      final item = rawEntries[i];
      if (item is! Map) {
        errors.add('第 ${i + 1} 条不是对象，已跳过');
        continue;
      }
      final map = Map<String, dynamic>.from(item);
      final rawContent = map['content'];
      final content = rawContent is String ? rawContent.trim() : '';
      if (content.isEmpty || content.length > 2000) {
        errors.add('第 ${i + 1} 条内容为空或超出 2000 字');
        continue;
      }
      final scopeType = _parseStrictImportScopeType(map);
      if (scopeType == null) {
        errors.add('第 ${i + 1} 条包含未知作用域 scopeType，已跳过');
        continue;
      }
      final rawOwner = map['ownerId'];
      final ownerId = scopeType == MemoryScopeType.global
          ? null
          : (rawOwner is String ? rawOwner.trim() : null);
      if (scopeType != MemoryScopeType.global &&
          (ownerId == null || ownerId.isEmpty)) {
        errors.add('第 ${i + 1} 条缺少作用域归属 ID');
        continue;
      }
      final rawSources = map['sources'];
      if (rawSources != null && rawSources is! List) {
        errors.add('第 ${i + 1} 条的 sources 格式无效，已跳过');
        continue;
      }
      final sources = <MemorySourceRef>[
        for (final s in rawSources as List? ?? const [])
          if (s is Map) MemorySourceRef.fromJson(Map<String, dynamic>.from(s)),
      ];
      if (respectSuppressions) {
        final suppressed = await findMatchingSuppression(
          content: content,
          scopeType: scopeType,
          ownerId: ownerId,
          sourceMessageIds: [
            for (final s in sources)
              if (s.messageId != null) s.messageId!,
          ],
        );
        if (suppressed != null) {
          skipped++;
          skippedSuppressed++;
          continue;
        }
      }
      if (skipDuplicates) {
        final conflicts = await findConflicts(
          content: content,
          scopeType: scopeType,
          ownerId: ownerId,
          threshold: 0.98,
        );
        if (conflicts.any((c) => c.isExactDuplicate)) {
          skipped++;
          continue;
        }
      }
      try {
        await add(
          content: content,
          scopeType: scopeType,
          ownerId: ownerId,
          assistantId: scopeType == MemoryScopeType.assistant ? ownerId : null,
          category: MemoryCategory.fromName(
            map['category'] is String ? map['category'] as String : null,
          ),
          // 导入默认 sourceType=imported 且不自动标人工确认（confirmedAt 保持 null）。
          sourceType: MemorySourceType.imported,
          sources: sources,
          enabled: map['enabled'] is bool ? map['enabled'] as bool : true,
          pinned: map['pinned'] is bool ? map['pinned'] as bool : false,
          locked: map['locked'] is bool ? map['locked'] as bool : false,
          topic: map['topic'] is String ? (map['topic'] as String).trim() : '',
          expiresAt: map['expiresAt'] is String
              ? DateTime.tryParse(map['expiresAt'] as String)
              : null,
          checkSuppression: respectSuppressions,
          actor: 'import',
        );
        imported++;
      } on OperationFailure {
        if (respectSuppressions) {
          skipped++;
          skippedSuppressed++;
        } else {
          rethrow;
        }
      }
    }

    if (rawSuppressions.isNotEmpty) {
      final existingSuppressions = await listSuppressions();
      final seenKeys = {
        for (final s in existingSuppressions)
          '${s.scopeType.name}|${s.ownerId ?? ''}|${s.fingerprint}',
      };
      final now = DateTime.now();
      for (var i = 0; i < rawSuppressions.length; i++) {
        final item = rawSuppressions[i];
        if (item is! Map) {
          errors.add('第 ${i + 1} 条遗忘抑制不是对象，已跳过');
          continue;
        }
        final map = Map<String, dynamic>.from(item);
        final scopeType = _parseStrictImportScopeType(map);
        if (scopeType == null) {
          errors.add('第 ${i + 1} 条遗忘抑制包含未知作用域 scopeType，已跳过');
          continue;
        }
        final rawOwner = map['ownerId'];
        final ownerId = scopeType == MemoryScopeType.global
            ? null
            : (rawOwner is String ? rawOwner.trim() : null);
        if (scopeType != MemoryScopeType.global &&
            (ownerId == null || ownerId.isEmpty)) {
          errors.add('第 ${i + 1} 条遗忘抑制缺少作用域归属 ID');
          continue;
        }
        final topicLabel = (map['topicLabel'] is String
            ? (map['topicLabel'] as String).trim()
            : '');
        final rawFingerprint = map['fingerprint'] is String
            ? (map['fingerprint'] as String).trim()
            : '';
        final fingerprint = rawFingerprint.isNotEmpty
            ? rawFingerprint
            : (topicLabel.isNotEmpty
                  ? suppressionFingerprintFor(topicLabel)
                  : '');
        if (fingerprint.isEmpty) {
          errors.add('第 ${i + 1} 条遗忘抑制缺少指纹与主题标签');
          continue;
        }
        final dedupKey = '${scopeType.name}|${ownerId ?? ''}|$fingerprint';
        if (skipDuplicates && seenKeys.contains(dedupKey)) {
          skippedSuppressions++;
          continue;
        }
        final rawKeywords = map['keywords'];
        if (rawKeywords != null && rawKeywords is! List) {
          errors.add('第 ${i + 1} 条遗忘抑制的 keywords 格式无效，已跳过');
          continue;
        }
        final rawSourceMessageIds = map['sourceMessageIds'];
        if (rawSourceMessageIds != null && rawSourceMessageIds is! List) {
          errors.add('第 ${i + 1} 条遗忘抑制的 sourceMessageIds 格式无效，已跳过');
          continue;
        }
        final keywords = {
          for (final k in rawKeywords as List? ?? const [])
            if (k is String && k.trim().isNotEmpty) k.trim(),
        }.take(12).toList();
        final sourceMessageIds = {
          for (final id in rawSourceMessageIds as List? ?? const [])
            if (id is String && id.trim().isNotEmpty) id.trim(),
        }.toList();
        await db
            .into(db.memorySuppressions)
            .insert(
              MemorySuppressionsCompanion.insert(
                id: generateId(),
                scopeType: scopeType.name,
                ownerId: Value(ownerId),
                fingerprint: fingerprint,
                topicLabel: topicLabel.isEmpty ? '已导入抑制主题' : topicLabel,
                keywordsJson: Value(jsonEncode(keywords)),
                sourceMessageIdsJson: Value(jsonEncode(sourceMessageIds)),
                createdAt: now,
              ),
            );
        seenKeys.add(dedupKey);
        importedSuppressions++;
      }
    }

    return MemoryImportResult(
      importedCount: imported,
      skippedCount: skipped,
      skippedSuppressedCount: skippedSuppressed,
      importedSuppressionsCount: importedSuppressions,
      skippedSuppressionsCount: skippedSuppressions,
      errors: errors,
    );
  }
}

class _UndoOperationGroup {
  _UndoOperationGroup({required this.operationId, required this.logs})
    : memoryIds = {for (final l in logs) l.memoryId},
      latestCreatedAt = logs
          .map((l) => l.createdAt)
          .reduce((a, b) => a.isAfter(b) ? a : b),
      maxNewRevision = logs.fold<int>(
        0,
        (acc, l) => math.max(acc, l.newRevision ?? 0),
      );

  final String operationId;
  final List<MemoryChangeLog> logs;
  final Set<String> memoryIds;
  final DateTime latestCreatedAt;
  final int maxNewRevision;
}

class _UndoTrackedEntry {
  _UndoTrackedEntry({
    required this.exists,
    required this.revision,
    required this.entry,
  });

  bool exists;
  int? revision;
  MemoryEntry? entry;
  bool verifiedDeleteLatest = false;
}

int _compareUndoGroupsDesc(_UndoOperationGroup a, _UndoOperationGroup b) {
  final sharedIds = a.memoryIds.intersection(b.memoryIds);
  if (sharedIds.isNotEmpty) {
    final revA = a.logs
        .where((l) => sharedIds.contains(l.memoryId))
        .fold<int>(0, (acc, l) => math.max(acc, l.newRevision ?? 0));
    final revB = b.logs
        .where((l) => sharedIds.contains(l.memoryId))
        .fold<int>(0, (acc, l) => math.max(acc, l.newRevision ?? 0));
    final revDiff = revB.compareTo(revA);
    if (revDiff != 0) return revDiff;
  }
  final timeDiff = b.latestCreatedAt.compareTo(a.latestCreatedAt);
  if (timeDiff != 0) return timeDiff;
  final maxRevDiff = b.maxNewRevision.compareTo(a.maxNewRevision);
  if (maxRevDiff != 0) return maxRevDiff;
  return b.operationId.compareTo(a.operationId);
}

List<List<_UndoOperationGroup>> _partitionConnectedUndoGroups(
  List<_UndoOperationGroup> groups,
) {
  final visited = List<bool>.filled(groups.length, false);
  final components = <List<_UndoOperationGroup>>[];
  for (var i = 0; i < groups.length; i++) {
    if (visited[i]) continue;
    final comp = <_UndoOperationGroup>[];
    final queue = <int>[i];
    visited[i] = true;
    while (queue.isNotEmpty) {
      final idx = queue.removeLast();
      final current = groups[idx];
      comp.add(current);
      for (var j = 0; j < groups.length; j++) {
        if (visited[j]) continue;
        if (current.memoryIds.any(groups[j].memoryIds.contains)) {
          visited[j] = true;
          queue.add(j);
        }
      }
    }
    components.add(comp);
  }
  return components;
}

bool _isScopeValidAndAuthorized(
  MemoryScopeType scopeType,
  String? ownerId,
  bool Function(MemoryScopeType scopeType, String? ownerId)? canModifyScope,
) {
  final normalizedOwner = scopeType == MemoryScopeType.global
      ? null
      : ownerId?.trim();
  if (scopeType != MemoryScopeType.global &&
      (normalizedOwner == null || normalizedOwner.isEmpty)) {
    return false;
  }
  if (canModifyScope != null && !canModifyScope(scopeType, normalizedOwner)) {
    return false;
  }
  return true;
}

String _resolvedSummaryTopic(MemoryEntry entry) {
  final t = entry.topic.trim();
  return t.isNotEmpty ? t : entry.category.label;
}

int _categorySummaryWeight(MemoryCategory category) => switch (category) {
  MemoryCategory.fact => 3,
  MemoryCategory.preference => 3,
  MemoryCategory.project => 2,
  MemoryCategory.assistantKnowledge => 2,
  MemoryCategory.experience => 1,
  MemoryCategory.other => 0,
};

int _compareSummaryPriority(MemoryEntry a, MemoryEntry b) {
  if (a.locked != b.locked) return a.locked ? -1 : 1;
  if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
  if (a.isUserConfirmed != b.isUserConfirmed) {
    return a.isUserConfirmed ? -1 : 1;
  }
  if (a.legacyConfirmationUnknown != b.legacyConfirmationUnknown) {
    return a.legacyConfirmationUnknown ? -1 : 1;
  }
  final catDiff = _categorySummaryWeight(b.category)
      .compareTo(_categorySummaryWeight(a.category));
  if (catDiff != 0) return catDiff;
  return b.updatedAt.compareTo(a.updatedAt);
}

/// 严格校验导入记录中的 `scopeType`：未提供时默认 `global`，显式提供但不在枚举内时返回 null（拒绝静默降级）。
MemoryScopeType? _parseStrictImportScopeType(Map<String, dynamic> map) {
  if (!map.containsKey('scopeType') || map['scopeType'] == null) {
    return MemoryScopeType.global;
  }
  final raw = map['scopeType'];
  if (raw is! String) return null;
  final trimmed = raw.trim();
  for (final value in MemoryScopeType.values) {
    if (value.name == trimmed) return value;
  }
  return null;
}

MemorySummary _summaryFromRow(MemorySummaryRow r) {
  List<String> ids = const [];
  try {
    final decoded = jsonDecode(r.sourceEntryIdsJson);
    if (decoded is List) {
      ids = [
        for (final item in decoded)
          if (item is String) item,
      ];
    }
  } on FormatException {
    ids = const [];
  }
  Map<String, int> revs = const {};
  try {
    final decoded = jsonDecode(r.sourceRevisionsJson);
    if (decoded is Map) {
      revs = {
        for (final entry in decoded.entries)
          if (entry.key is String && entry.value is num)
            entry.key as String: (entry.value as num).toInt(),
      };
    }
  } on FormatException {
    revs = const {};
  }
  List<MemorySummaryItem> structuredItems = const [];
  final rawStructured = r.structuredItemsJson;
  if (rawStructured != null && rawStructured.trim().isNotEmpty) {
    try {
      final decoded = jsonDecode(rawStructured);
      if (decoded is List) {
        structuredItems = [
          for (final item in decoded)
            if (item is Map)
              MemorySummaryItem.fromJson(Map<String, dynamic>.from(item)),
        ];
      }
    } on FormatException {
      structuredItems = const [];
    }
  }
  return MemorySummary(
    id: r.id,
    scopeType: MemoryScopeType.fromName(r.scopeType),
    ownerId: r.ownerId,
    scopeKey: r.scopeKey.isEmpty ? null : r.scopeKey,
    content: r.content,
    structuredItems: structuredItems,
    sourceEntryIds: ids,
    sourceRevisions: revs,
    version: r.version,
    valid: r.valid,
    sourceModel: r.sourceModel,
    updatedAt: r.updatedAt,
  );
}

MemorySuppression _suppressionFromRow(MemorySuppressionRow r) {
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

Map<String, dynamic>? _decodeSnapshotMap(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  try {
    final decoded = jsonDecode(raw);
    return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
  } on FormatException {
    return null;
  }
}

MemoryChangeLog _changeLogFromRow(MemoryChangeLogRow r) => MemoryChangeLog(
  id: r.id,
  memoryId: r.memoryId,
  action: r.action,
  actor: r.actor,
  scopeType: MemoryScopeType.fromName(r.scopeType),
  ownerId: r.ownerId,
  previousRevision: r.previousRevision,
  newRevision: r.newRevision,
  batchId: r.batchId,
  operationId: r.operationId,
  beforeSnapshot: _decodeSnapshotMap(r.beforeSnapshotJson),
  afterSnapshot: _decodeSnapshotMap(r.afterSnapshotJson),
  suppressionId: r.suppressionId,
  undoExpiresAt: r.undoExpiresAt,
  undoneAt: r.undoneAt,
  summary: r.summary,
  createdAt: r.createdAt,
);
