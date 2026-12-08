import 'dart:convert';

import 'package:drift/drift.dart';

import '../datasources/local/app_database.dart';
import '../datasources/local/conversation_search_fts.dart';
import '../models/chat_message.dart';
import '../models/conversation_search_result.dart';
import '../models/message_part.dart';
import 'row_mappers.dart';

/// 会话全文搜索执行器（标题匹配 + SQLite FTS5 消息正文 BM25 检索，按会话聚合排序）。
///
/// 输入：[AppDatabase]、原始搜索词 [rawQuery] 及可选范围限定（[projectId] / [standaloneOnly]）。
/// 输出：按相关性与活跃时间排序的 [ConversationSearchHit] 列表。
/// 副作用：仅只读查询数据库。
Future<List<ConversationSearchHit>> executeConversationSearch(
  AppDatabase db,
  String rawQuery, {
  String? projectId,
  bool standaloneOnly = false,
  int limit = 40,
}) async {
  final trimmed = rawQuery.trim();
  if (trimmed.isEmpty || limit <= 0) return const [];

  final scopeSql = projectId != null
      ? 'AND c.project_id = ?'
      : standaloneOnly
      ? 'AND c.project_id IS NULL'
      : '';
  final scopeVars = <Variable<Object>>[
    if (projectId != null) Variable.withString(projectId),
  ];

  // 1. 会话标题命中（支持多空格分词，全部命中才匹配）。
  final titleTokens = trimmed
      .split(RegExp(r'\s+'))
      .where((token) => token.isNotEmpty)
      .take(8)
      .toList();
  final titleMatchedIds = <String>{};
  if (titleTokens.isNotEmpty) {
    final likeClauses = [
      for (var i = 0; i < titleTokens.length; i++)
        "LOWER(c.title) LIKE ? ESCAPE '\\'",
    ].join(' AND ');
    final titleRows = await db
        .customSelect(
          'SELECT c.id FROM conversations c '
          'WHERE $likeClauses $scopeSql '
          'ORDER BY c.pinned DESC, c.updated_at DESC '
          'LIMIT ?',
          variables: [
            for (final token in titleTokens)
              Variable.withString('%${escapeSqlLike(token.toLowerCase())}%'),
            ...scopeVars,
            Variable.withInt(limit),
          ],
        )
        .get();
    for (final row in titleRows) {
      titleMatchedIds.add(row.read<String>('id'));
    }
  }

  // 2. 消息正文 FTS5 倒排检索（经 CJK 单字间隔 + unicode61 索引与 BM25 排序）。
  final ftsQuery = buildFtsMatchQuery(trimmed);
  final bodyHitsByConv = <String, _RawBodyHit>{};
  if (ftsQuery != null) {
    final ftsRows = await db
        .customSelect(
          'SELECT '
          '  m.id AS message_id, '
          '  m.conversation_id AS conversation_id, '
          '  m.role AS message_role, '
          '  m.parts_json AS parts_json, '
          '  m.created_at AS message_created_at, '
          '  bm25(message_search_fts) AS rank '
          'FROM message_search_fts '
          'JOIN messages m ON m.id = message_search_fts.message_id '
          'JOIN conversations c ON c.id = m.conversation_id '
          'WHERE message_search_fts MATCH ? '
          '$scopeSql '
          'ORDER BY rank ASC, m.created_at DESC '
          'LIMIT ?',
          variables: [
            Variable.withString(ftsQuery),
            ...scopeVars,
            Variable.withInt(limit * 6),
          ],
        )
        .get();

    for (final row in ftsRows) {
      final convId = row.read<String>('conversation_id');
      final existing = bodyHitsByConv[convId];
      if (existing != null) {
        existing.matchCount++;
        continue;
      }
      final roleName = row.read<String>('message_role');
      final role = ChatRole.values.where((r) => r.name == roleName).firstOrNull;
      final partsJson = row.read<String>('parts_json');
      var plainText = '';
      try {
        final parts = decodeMessageParts(jsonDecode(partsJson));
        plainText = extractIndexableMessageText(
          role: role ?? ChatRole.assistant,
          status: MessageStatus.completed,
          parts: parts,
        );
      } on Object {
        plainText = '';
      }
      bodyHitsByConv[convId] = _RawBodyHit(
        messageId: row.read<String>('message_id'),
        role: role,
        snippet: buildSearchSnippet(plainText, trimmed),
        matchedAt: row.read<DateTime>('message_created_at'),
        rank: row.read<double>('rank'),
      );
    }
  }

  final allConvIds = <String>{...titleMatchedIds, ...bodyHitsByConv.keys};
  if (allConvIds.isEmpty) return const [];

  // 3. 批量加载命中的会话与项目名（复用 Drift 类型化映射，避免手写列解码漂移）。
  final convRows = await (db.select(
    db.conversations,
  )..where((t) => t.id.isIn(allConvIds))).get();
  final projectIds = {
    for (final row in convRows)
      if (row.projectId != null) row.projectId!,
  };
  final projectNames = <String, String>{};
  if (projectIds.isNotEmpty) {
    final projRows = await (db.select(
      db.projects,
    )..where((t) => t.id.isIn(projectIds))).get();
    for (final proj in projRows) {
      projectNames[proj.id] = proj.name;
    }
  }

  final hits = <_RankedHit>[];
  for (final row in convRows) {
    final conv = conversationFromRow(row);
    final titleMatched = titleMatchedIds.contains(conv.id);
    final body = bodyHitsByConv[conv.id];
    final hit = ConversationSearchHit(
      conversation: conv,
      projectName: conv.projectId == null ? null : projectNames[conv.projectId],
      titleMatched: titleMatched,
      matchedMessageId: body?.messageId,
      matchedMessageRole: body?.role,
      snippet: body?.snippet,
      matchCount: body?.matchCount ?? 0,
      matchedAt: body?.matchedAt ?? conv.updatedAt,
    );
    final bucket = titleMatched && body != null
        ? 0
        : titleMatched
        ? 1
        : 2;
    hits.add(_RankedHit(hit: hit, bucket: bucket, rank: body?.rank ?? 0));
  }

  hits.sort((a, b) {
    final byBucket = a.bucket.compareTo(b.bucket);
    if (byBucket != 0) return byBucket;
    if (a.bucket == 1) {
      // 纯标题命中沿用侧栏排序：置顶优先，其次更新时间倒序。
      if (a.hit.conversation.pinned != b.hit.conversation.pinned) {
        return a.hit.conversation.pinned ? -1 : 1;
      }
      return b.hit.conversation.updatedAt.compareTo(
        a.hit.conversation.updatedAt,
      );
    }
    // FTS5 正文命中按 BM25 相关性（数值越小越相关），相近时按匹配时间倒序。
    final rankDiff = a.rank - b.rank;
    if (rankDiff.abs() > 1e-6) return rankDiff < 0 ? -1 : 1;
    return b.hit.matchedAt.compareTo(a.hit.matchedAt);
  });

  return [for (final item in hits.take(limit)) item.hit];
}

class _RawBodyHit {
  _RawBodyHit({
    required this.messageId,
    required this.role,
    required this.snippet,
    required this.matchedAt,
    required this.rank,
  });

  final String messageId;
  final ChatRole? role;
  final String snippet;
  final DateTime matchedAt;
  final double rank;
  int matchCount = 1;
}

class _RankedHit {
  const _RankedHit({
    required this.hit,
    required this.bucket,
    required this.rank,
  });

  final ConversationSearchHit hit;
  final int bucket;
  final double rank;
}
