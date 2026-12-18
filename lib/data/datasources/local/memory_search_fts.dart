import 'dart:math' as math;

import 'package:drift/drift.dart';

import 'app_database.dart';
import 'conversation_search_fts.dart';

/// 长期记忆 FTS5 中文全文检索与混合相似度基础设施。
///
/// 职责边界：
/// - 输入：`AppDatabase` 实例、记忆条目文本内容、查询词与可选语义向量；
/// - 输出：`memory_search_fts` 虚表及映射表的创建/维护/回填，FTS5 BM25 检索，以及 CJK 词元与语义混合打分；
/// - 副作用：在 `memory_search_fts` 与 `memory_search_fts_index` 上执行增量写入、删除或全量回填。
///
/// 复用 [normalizeTextForFts] 的 CJK 单字间隔 + `unicode61` 索引策略，支持 1/2/N 字中文词与英文前缀匹配。

/// 幂等创建长期记忆 FTS5 虚表与 `memory_id -> fts_rowid` 辅助映射表。
Future<void> ensureMemorySearchFtsTables(AppDatabase db) async {
  await db.customStatement('''
    CREATE VIRTUAL TABLE IF NOT EXISTS memory_search_fts USING fts5(
      body,
      memory_id UNINDEXED,
      tokenize = 'unicode61 remove_diacritics 2'
    )
  ''');
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS memory_search_fts_index (
      memory_id TEXT PRIMARY KEY,
      fts_rowid INTEGER NOT NULL
    )
  ''');
}

/// 增量写入或更新单条记忆的 FTS5 索引（应与记忆变更在同一事务内执行）。
Future<void> upsertMemorySearchFts(
  AppDatabase db, {
  required String memoryId,
  required String content,
  required bool enabled,
  String topic = '',
}) async {
  await deleteMemorySearchFts(db, memoryId);
  if (!enabled) return;
  final combined = topic.trim().isEmpty ? content : '${topic.trim()} $content';
  final normalized = normalizeTextForFts(combined);
  if (normalized.isEmpty) return;

  final rowid = await db.customInsert(
    'INSERT INTO memory_search_fts (body, memory_id) VALUES (?, ?)',
    variables: [Variable.withString(normalized), Variable.withString(memoryId)],
  );
  await db.customStatement(
    'INSERT OR REPLACE INTO memory_search_fts_index (memory_id, fts_rowid) '
    'VALUES (?, ?)',
    [memoryId, rowid],
  );
}

/// 删除单条记忆对应的 FTS5 索引条目。
Future<void> deleteMemorySearchFts(AppDatabase db, String memoryId) async {
  final existing = await db
      .customSelect(
        'SELECT fts_rowid FROM memory_search_fts_index WHERE memory_id = ?',
        variables: [Variable.withString(memoryId)],
      )
      .getSingleOrNull();
  if (existing != null) {
    final rowid = existing.read<int>('fts_rowid');
    await db.customStatement('DELETE FROM memory_search_fts WHERE rowid = ?', [
      rowid,
    ]);
    await db.customStatement(
      'DELETE FROM memory_search_fts_index WHERE memory_id = ?',
      [memoryId],
    );
  }
}

/// 全量重建/回填现有长期记忆的 FTS5 索引（供 schema 升级调用）。
Future<void> backfillMemorySearchFts(AppDatabase db) async {
  await db.customStatement('DELETE FROM memory_search_fts');
  await db.customStatement('DELETE FROM memory_search_fts_index');

  final cols = {
    for (final row
        in await db.customSelect('PRAGMA table_info("memory_entries")').get())
      row.read<String>('name'),
  };
  final hasTopic = cols.contains('topic');
  final sql = hasTopic
      ? 'SELECT id, content, topic, enabled FROM memory_entries WHERE enabled = 1'
      : 'SELECT id, content, enabled FROM memory_entries WHERE enabled = 1';
  final rows = await db.customSelect(sql).get();
  for (final row in rows) {
    await upsertMemorySearchFts(
      db,
      memoryId: row.read<String>('id'),
      content: row.read<String>('content'),
      topic: hasTopic ? (row.readNullable<String>('topic') ?? '') : '',
      enabled: true,
    );
  }
}

/// 构造面向自然语言检索的宽松 FTS5 `OR` 表达式（支持中文长句中命中部分关键词与英文前缀）。
///
/// 相比精确 `AND` 表达式，主动上下文感知从自然语言问题抽词时应召回命中任意核心词或中文二元词组的条目，
/// 再结合 BM25 与词元覆盖度统一重排。
String? buildRelaxedFtsMatchQuery(String rawQuery, {int maxClauses = 16}) {
  final terms = extractSearchHighlightTerms(rawQuery);
  if (terms.isEmpty) return null;
  final clauses = <String>[];
  final seen = <String>{};

  void addClause(String clause) {
    if (clauses.length >= maxClauses) return;
    if (seen.add(clause)) clauses.add(clause);
  }

  for (final term in terms) {
    if (clauses.length >= maxClauses) break;
    final runes = term.runes.toList(growable: false);
    if (runes.isEmpty) continue;
    final isCjk = _isCjk(runes.first);
    if (isCjk) {
      if (runes.length <= 4) {
        final spaced = [for (final r in runes) String.fromCharCode(r)]
            .join(' ');
        addClause('"${spaced.replaceAll('"', '""')}"');
      }
      // 对中文长片段切分相邻二元词组，使自然语言问句可命中记忆中的子短语。
      if (runes.length >= 2) {
        for (
          var i = 0;
          i < runes.length - 1 && clauses.length < maxClauses;
          i++
        ) {
          final pair =
              '${String.fromCharCode(runes[i])} ${String.fromCharCode(runes[i + 1])}';
          addClause('"${pair.replaceAll('"', '""')}"');
        }
      }
    } else if (term.length >= 2) {
      addClause('"${term.replaceAll('"', '""')}"*');
    }
  }
  return clauses.isEmpty ? null : clauses.join(' OR ');
}

/// 从文本提取中英文检索特征集合（英文/数字词元 + 中文二元词组与短词），用于去重、冲突检测与本地语义相似度。
Set<String> extractSemanticTokens(String raw) {
  final trimmed = raw.trim().toLowerCase();
  if (trimmed.isEmpty) return const {};
  final tokens = <String>{};
  for (final term in extractSearchHighlightTerms(trimmed)) {
    final lower = term.toLowerCase();
    final runes = lower.runes.toList(growable: false);
    if (runes.isEmpty) continue;
    if (_isCjk(runes.first)) {
      if (runes.length == 1) {
        tokens.add(lower);
      } else {
        for (var i = 0; i < runes.length - 1; i++) {
          tokens.add(
            String.fromCharCode(runes[i]) + String.fromCharCode(runes[i + 1]),
          );
        }
        if (runes.length <= 4) tokens.add(lower);
      }
    } else if (lower.length >= 2) {
      tokens.add(lower);
    }
  }
  return tokens;
}

/// 基于中文二元词组与英文词元的局部语义相似度（Dice / Cosine 混合，返回 0.0–1.0）。
double lexicalSemanticSimilarity(String a, String b) {
  final ta = extractSemanticTokens(a);
  final tb = extractSemanticTokens(b);
  if (ta.isEmpty || tb.isEmpty) return 0.0;
  var intersection = 0;
  for (final token in ta) {
    if (tb.contains(token)) intersection++;
  }
  if (intersection == 0) return 0.0;
  return intersection / math.sqrt(ta.length * tb.length);
}

/// 稠密向量的余弦相似度（用于可选语义向量混合检索；维数不匹配或零向量返回 null）。
double? cosineSimilarity(List<double>? a, List<double>? b) {
  if (a == null || b == null || a.isEmpty || a.length != b.length) return null;
  var dot = 0.0;
  var normA = 0.0;
  var normB = 0.0;
  for (var i = 0; i < a.length; i++) {
    final va = a[i];
    final vb = b[i];
    if (!va.isFinite || !vb.isFinite) return null;
    dot += va * vb;
    normA += va * va;
    normB += vb * vb;
  }
  if (normA <= 0 || normB <= 0) return null;
  return (dot / (math.sqrt(normA) * math.sqrt(normB))).clamp(-1.0, 1.0);
}

bool _isCjk(int rune) =>
    (rune >= 0x3400 && rune <= 0x4DBF) ||
    (rune >= 0x4E00 && rune <= 0x9FFF) ||
    (rune >= 0xF900 && rune <= 0xFAFF) ||
    (rune >= 0x3040 && rune <= 0x309F) ||
    (rune >= 0x30A0 && rune <= 0x30FF) ||
    (rune >= 0xAC00 && rune <= 0xD7AF) ||
    (rune >= 0x20000 && rune <= 0x2EBEF);
