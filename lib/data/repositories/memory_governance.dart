import 'dart:convert';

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
    this.importedSuppressionsCount = 0,
    this.skippedSuppressionsCount = 0,
    this.errors = const [],
  });

  final int importedCount;
  final int skippedCount;
  final int importedSuppressionsCount;
  final int skippedSuppressionsCount;
  final List<String> errors;
}

/// 长期记忆治理能力扩展：派生摘要校验/重建、遗忘抑制、变更日志与 JSON 导入导出。
///
/// 职责边界：
/// - 输入：作用域、记忆条目清单、遗忘抑制参数或导入 JSON；
/// - 输出：经来源版本校验的 [MemorySummary]、[MemorySuppression]、[MemoryChangeLog] 与导入导出结果；
/// - 副作用：读写 `memory_summaries`、`memory_suppressions`、`memory_change_logs` 与 `memory_entries`。
extension MemoryGovernanceX on MemoryRepository {
  // --- 派生综合摘要（可重建、带来源 ID 与版本校验，不作为第二事实库） ---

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

  /// 读取指定作用域的有效派生摘要；若任一源条目已删除、停用、过期或版本不匹配，则同步标为失效并返回 null。
  Future<MemorySummary?> getValidSummary({
    required MemoryScopeType scopeType,
    String? ownerId,
    DateTime? now,
  }) async {
    try {
      final row =
          await (db.select(db.memorySummaries)..where(
                (t) =>
                    t.scopeType.equals(scopeType.name) &
                    (ownerId == null
                        ? t.ownerId.isNull()
                        : t.ownerId.equals(ownerId)),
              ))
              .getSingleOrNull();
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
      if (sourceRows.length != summary.sourceEntryIds.length) {
        await invalidateSummariesTx(scopeType, ownerId);
        return null;
      }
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
      }
      return summary;
    } on Failure {
      rethrow;
    } on Exception catch (e) {
      throw StorageFailure('校验记忆摘要失败', cause: e);
    }
  }

  /// 保存经过校验的派生摘要（覆盖同作用域旧摘要并递增版本号）。
  Future<MemorySummary> saveSummary({
    required MemoryScopeType scopeType,
    String? ownerId,
    required String content,
    required List<MemoryEntry> sourceEntries,
    String? sourceModel,
  }) async {
    try {
      return await db.transaction(() async {
        final existing =
            await (db.select(db.memorySummaries)..where(
                  (t) =>
                      t.scopeType.equals(scopeType.name) &
                      (ownerId == null
                          ? t.ownerId.isNull()
                          : t.ownerId.equals(ownerId)),
                ))
                .getSingleOrNull();
        final id = existing?.id ?? generateId();
        final nextVersion = (existing?.version ?? 0) + 1;
        final now = DateTime.now();
        final ids = [for (final e in sourceEntries) e.id];
        final revisions = {for (final e in sourceEntries) e.id: e.revision};
        final trimmed = content.trim();
        await db
            .into(db.memorySummaries)
            .insertOnConflictUpdate(
              MemorySummariesCompanion(
                id: Value(id),
                scopeType: Value(scopeType.name),
                ownerId: Value(ownerId),
                content: Value(trimmed),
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
          ownerId: ownerId,
          content: trimmed,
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

  /// 基于当前作用域内所有有效、未过期条目即时重建确定性派生摘要（无需模型调用）。
  Future<MemorySummary?> rebuildDeterministicSummary({
    required MemoryScopeType scopeType,
    String? ownerId,
    int maxEntries = 12,
    int maxCharacters = 1200,
    DateTime? now,
  }) async {
    try {
      final current = now ?? DateTime.now();
      final rows =
          await (db.select(db.memoryEntries)
                ..where(
                  (t) =>
                      t.scopeType.equals(scopeType.name) &
                      (ownerId == null
                          ? t.ownerId.isNull()
                          : t.ownerId.equals(ownerId)) &
                      t.enabled.equals(true),
                )
                ..orderBy([
                  (t) => OrderingTerm.desc(t.pinned),
                  (t) => OrderingTerm.desc(t.updatedAt),
                ]))
              .get();
      final active = [
        for (final row in rows)
          if (!memoryEntryFromRow(row).isExpiredAt(current))
            memoryEntryFromRow(row),
      ];
      if (active.isEmpty) {
        await invalidateSummariesTx(scopeType, ownerId);
        return null;
      }
      final picked = <MemoryEntry>[];
      final buffer = StringBuffer();
      for (final entry in active.take(maxEntries)) {
        final single = entry.content.replaceAll(RegExp(r'\s+'), ' ').trim();
        final line = '- [${entry.category.label}] $single';
        if (buffer.length + line.length + 1 > maxCharacters &&
            picked.isNotEmpty) {
          break;
        }
        if (buffer.isNotEmpty) buffer.writeln();
        buffer.write(line);
        picked.add(entry);
      }
      return await saveSummary(
        scopeType: scopeType,
        ownerId: ownerId,
        content: buffer.toString(),
        sourceEntries: picked,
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

  /// 检查候选记忆内容或来源是否命中遗忘抑制记录（命中同作用域或全局抑制均拦截自动重建）。
  Future<MemorySuppression?> findMatchingSuppression({
    required String content,
    required MemoryScopeType scopeType,
    String? ownerId,
    Iterable<String> sourceMessageIds = const [],
  }) async {
    try {
      final all = await listSuppressions();
      if (all.isEmpty) return null;
      final candidateFingerprint = suppressionFingerprintFor(content);
      final candidateTokens = extractSemanticTokens(content);
      final candidateSources = sourceMessageIds.toSet();

      for (final item in all) {
        final scopeMatches =
            item.scopeType == MemoryScopeType.global ||
            (item.scopeType == scopeType && item.ownerId == ownerId);
        if (!scopeMatches) continue;
        if (item.fingerprint == candidateFingerprint) return item;

        final overlap = _tokenOverlap(candidateTokens, item.keywords.toSet());
        final hasSourceOverlap =
            candidateSources.isNotEmpty &&
            item.sourceMessageIds.any(candidateSources.contains);
        if (hasSourceOverlap && (overlap >= 0.25 || item.keywords.isEmpty)) {
          return item;
        }
        if (overlap >= 0.55) return item;
      }
      return null;
    } on Failure {
      rethrow;
    } on Exception catch (e) {
      throw StorageFailure('检查遗忘抑制失败', cause: e);
    }
  }

  // --- 变更审计日志 ---

  Stream<List<MemoryChangeLog>> watchChangeLogs({
    String? memoryId,
    int limit = 100,
  }) async* {
    try {
      final query = db.select(db.memoryChangeLogs)
        ..orderBy([(t) => OrderingTerm.desc(t.createdAt)])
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
        ..orderBy([(t) => OrderingTerm.desc(t.createdAt)])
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

  // --- 版本化 JSON 导入导出 ---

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
      final rawSources = map['sources'];
      if (rawSources != null && rawSources is! List) {
        errors.add('第 ${i + 1} 条的 sources 格式无效，已跳过');
        continue;
      }
      final sources = <MemorySourceRef>[
        for (final s in rawSources as List? ?? const [])
          if (s is Map) MemorySourceRef.fromJson(Map<String, dynamic>.from(s)),
      ];
      await add(
        content: content,
        scopeType: scopeType,
        ownerId: ownerId,
        assistantId: scopeType == MemoryScopeType.assistant ? ownerId : null,
        category: MemoryCategory.fromName(
          map['category'] is String ? map['category'] as String : null,
        ),
        sourceType: MemorySourceType.imported,
        sources: sources,
        enabled: map['enabled'] is bool ? map['enabled'] as bool : true,
        pinned: map['pinned'] is bool ? map['pinned'] as bool : false,
        expiresAt: map['expiresAt'] is String
            ? DateTime.tryParse(map['expiresAt'] as String)
            : null,
        actor: 'import',
      );
      imported++;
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
      importedSuppressionsCount: importedSuppressions,
      skippedSuppressionsCount: skippedSuppressions,
      errors: errors,
    );
  }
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

double _tokenOverlap(Set<String> a, Set<String> b) {
  if (a.isEmpty || b.isEmpty) return 0.0;
  var common = 0;
  for (final t in a) {
    if (b.contains(t)) common++;
  }
  final denom = a.length < b.length ? a.length : b.length;
  return denom == 0 ? 0.0 : common / denom;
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
  return MemorySummary(
    id: r.id,
    scopeType: MemoryScopeType.fromName(r.scopeType),
    ownerId: r.ownerId,
    content: r.content,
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

MemoryChangeLog _changeLogFromRow(MemoryChangeLogRow r) => MemoryChangeLog(
  id: r.id,
  memoryId: r.memoryId,
  action: r.action,
  actor: r.actor,
  scopeType: MemoryScopeType.fromName(r.scopeType),
  ownerId: r.ownerId,
  previousRevision: r.previousRevision,
  newRevision: r.newRevision,
  summary: r.summary,
  createdAt: r.createdAt,
);
