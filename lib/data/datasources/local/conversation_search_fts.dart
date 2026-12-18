import 'dart:convert';
import 'dart:math' as math;

import 'package:drift/drift.dart';

import '../../models/chat_message.dart';
import '../../models/message_part.dart';
import 'app_database.dart';

/// 加密库会话消息 FTS5 全文搜索基础设施。
///
/// 职责边界：
/// - 输入：`AppDatabase` 实例、持久化 `ChatMessage` 文本内容与用户搜索关键词；
/// - 输出：CJK 单字间隔 + `unicode61` 倒排索引建表/回填/增量维护，以及安全 FTS5 `MATCH` 查询与原文摘要裁剪；
/// - 副作用：在 `message_search_fts` 虚表与 `message_search_fts_index` 映射表上执行读写与删除。
///
/// 设计说明：
/// SQLite 内置 `unicode61` 不切分连续汉字，而内置 `trigram` 无法匹配 1–2 字中文词（如“分支”“路由”）。
/// 本模块在写入 FTS5 `body` 列时对 CJK 字符前后插入空格、保留 ASCII 词元完整，并在查询时将连续 CJK
/// 片段转为精确短语（`"分 支"`）、将英文/数字词元转为前缀匹配（`"sqlite"*`），从而无需第三方原生分词
/// 插件即可在 Android `sqlite3mc` 与桌面测试环境中统一实现 1/2/N 字中文与英文前缀 BM25 检索。

const int _maxIndexedChars = 20000;
const int _maxFtsTerms = 12;

/// 幂等创建 FTS5 虚表与 `message_id -> fts_rowid` 辅助映射表。
Future<void> ensureMessageSearchFtsTables(AppDatabase db) async {
  await db.customStatement('''
    CREATE VIRTUAL TABLE IF NOT EXISTS message_search_fts USING fts5(
      body,
      message_id UNINDEXED,
      conversation_id UNINDEXED,
      tokenize = 'unicode61 remove_diacritics 2'
    )
  ''');
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS message_search_fts_index (
      message_id TEXT PRIMARY KEY,
      conversation_id TEXT NOT NULL,
      fts_rowid INTEGER NOT NULL
    )
  ''');
  await db.customStatement(
    'CREATE INDEX IF NOT EXISTS idx_message_search_fts_conversation '
    'ON message_search_fts_index (conversation_id)',
  );
}

/// 从消息部件中抽取可参与全文检索的纯正文，排除非正文角色、流式中间态与内部协议块。
String extractIndexableMessageText({
  required ChatRole role,
  required MessageStatus status,
  required List<MessagePart> parts,
}) {
  if (status == MessageStatus.streaming) return '';
  if (role != ChatRole.user && role != ChatRole.assistant) return '';
  final buffer = StringBuffer();
  for (final part in parts) {
    final String text;
    switch (part) {
      case TextPart():
        text = part.text.trim();
      case GeneratedUiPart():
        text = [
          if (part.title != null && part.title!.trim().isNotEmpty)
            part.title!.trim(),
          if (part.summary.trim().isNotEmpty) part.summary.trim(),
        ].join(' ');
      case WritingBlockPart():
        text = [
          if (part.title.trim().isNotEmpty) part.title.trim(),
          if (part.content.trim().isNotEmpty) part.content.trim(),
        ].join('\n');
      case UiEventPart():
        text = part.summary.trim();
      default:
        continue;
    }
    if (text.isEmpty) continue;
    if (buffer.isNotEmpty) buffer.write('\n');
    buffer.write(text);
    if (buffer.length >= _maxIndexedChars) break;
  }
  if (buffer.isEmpty) return '';
  final raw = buffer.toString();
  final clipped = raw.length <= _maxIndexedChars
      ? raw
      : _clipRunes(raw, _maxIndexedChars);
  return _sanitizeLoneSurrogates(clipped);
}

/// 将原文规范化为供 `unicode61` 索引的文本：CJK 字符两侧加空格，ASCII/数字保持完整词元。
String normalizeTextForFts(String raw) {
  if (raw.isEmpty) return '';
  final sanitized = _sanitizeLoneSurrogates(raw);
  final out = StringBuffer();
  var prevSpace = true;
  for (final rune in sanitized.runes) {
    if (_isWhitespace(rune)) {
      if (!prevSpace) {
        out.writeCharCode(0x20);
        prevSpace = true;
      }
      continue;
    }
    if (_isCjkRune(rune)) {
      if (!prevSpace) out.writeCharCode(0x20);
      out.writeCharCode(rune);
      out.writeCharCode(0x20);
      prevSpace = true;
    } else {
      out.writeCharCode(rune);
      prevSpace = false;
    }
  }
  return out.toString().trim();
}

/// 将用户输入拆分为用于摘要定位与 UI 高亮的原词片段（按空白和 CJK/非 CJK 边界切分）。
List<String> extractSearchHighlightTerms(String rawQuery) {
  final trimmed = _sanitizeLoneSurrogates(rawQuery).trim();
  if (trimmed.isEmpty) return const [];
  final terms = <String>[];
  final seen = <String>{};
  final buffer = StringBuffer();
  int? runKind; // 1 = CJK, 2 = word

  void flush() {
    if (buffer.isEmpty) return;
    final token = buffer.toString();
    buffer.clear();
    runKind = null;
    if (seen.add(token.toLowerCase())) {
      terms.add(token);
    }
  }

  for (final rune in trimmed.runes) {
    if (_isCjkRune(rune)) {
      if (runKind != 1) flush();
      runKind = 1;
      buffer.writeCharCode(rune);
    } else if (_isWordRune(rune)) {
      if (runKind != 2) flush();
      runKind = 2;
      buffer.writeCharCode(rune);
    } else {
      flush();
    }
  }
  flush();
  return terms;
}

/// 构造防注入、零语法错误的 FTS5 `MATCH` 表达式；无有效词元（如纯标点）时返回 null。
String? buildFtsMatchQuery(String rawQuery) {
  final trimmed = _sanitizeLoneSurrogates(rawQuery).trim();
  if (trimmed.isEmpty) return null;
  final clauses = <String>[];
  final buffer = StringBuffer();
  int? runKind; // 1 = CJK, 2 = word

  void flush() {
    if (buffer.isEmpty || clauses.length >= _maxFtsTerms) {
      buffer.clear();
      runKind = null;
      return;
    }
    final token = buffer.toString();
    final kind = runKind;
    buffer.clear();
    runKind = null;
    if (kind == 1) {
      final spaced = [for (final r in token.runes) String.fromCharCode(r)]
          .join(' ');
      clauses.add('"${spaced.replaceAll('"', '""')}"');
    } else if (kind == 2) {
      clauses.add('"${token.replaceAll('"', '""')}"*');
    }
  }

  for (final rune in trimmed.runes) {
    if (_isCjkRune(rune)) {
      if (runKind != 1) flush();
      runKind = 1;
      buffer.writeCharCode(rune);
    } else if (_isWordRune(rune)) {
      if (runKind != 2) flush();
      runKind = 2;
      buffer.writeCharCode(rune);
    } else {
      flush();
    }
  }
  flush();
  return clauses.isEmpty ? null : clauses.join(' AND ');
}

/// 围绕首个命中词裁剪干净的单行/双行预览摘要，避免切碎 UTF-16 代理对。
String buildSearchSnippet(
  String rawText,
  String rawQuery, {
  int maxChars = 96,
}) {
  final clean = _sanitizeLoneSurrogates(rawText)
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (clean.isEmpty) return '';
  final runes = clean.runes.toList(growable: false);
  if (runes.length <= maxChars) return clean;

  final lowerClean = clean.toLowerCase();
  final trimmedQuery = rawQuery.trim().toLowerCase();
  var matchCharIndex = trimmedQuery.isNotEmpty
      ? lowerClean.indexOf(trimmedQuery)
      : -1;
  if (matchCharIndex < 0) {
    for (final term in extractSearchHighlightTerms(rawQuery)) {
      final idx = lowerClean.indexOf(term.toLowerCase());
      if (idx >= 0 && (matchCharIndex < 0 || idx < matchCharIndex)) {
        matchCharIndex = idx;
      }
    }
  }

  var matchRuneIndex = 0;
  if (matchCharIndex > 0) {
    matchRuneIndex = clean.substring(0, matchCharIndex).runes.length;
  }

  final lead = math.min(24, maxChars ~/ 3);
  final start = (matchRuneIndex - lead)
      .clamp(0, math.max(0, runes.length - maxChars))
      .toInt();
  final end = math.min(runes.length, start + maxChars);
  final slice = String.fromCharCodes(runes.sublist(start, end)).trim();
  final prefix = start > 0 ? '…' : '';
  final suffix = end < runes.length ? '…' : '';
  return '$prefix$slice$suffix';
}

/// 增量写入或更新单条消息的 FTS5 索引（应在与消息变更相同的事务内调用）。
Future<void> upsertMessageSearchFts(
  AppDatabase db, {
  required String messageId,
  required String conversationId,
  required ChatRole role,
  required MessageStatus status,
  required List<MessagePart> parts,
}) async {
  final existing = await db
      .customSelect(
        'SELECT fts_rowid FROM message_search_fts_index WHERE message_id = ?',
        variables: [Variable.withString(messageId)],
      )
      .getSingleOrNull();
  if (existing != null) {
    final rowid = existing.read<int>('fts_rowid');
    await db.customStatement('DELETE FROM message_search_fts WHERE rowid = ?', [
      rowid,
    ]);
    await db.customStatement(
      'DELETE FROM message_search_fts_index WHERE message_id = ?',
      [messageId],
    );
  }

  final plainText = extractIndexableMessageText(
    role: role,
    status: status,
    parts: parts,
  );
  if (plainText.isEmpty) return;
  final normalized = normalizeTextForFts(plainText);
  if (normalized.isEmpty) return;

  final rowid = await db.customInsert(
    'INSERT INTO message_search_fts (body, message_id, conversation_id) '
    'VALUES (?, ?, ?)',
    variables: [
      Variable.withString(normalized),
      Variable.withString(messageId),
      Variable.withString(conversationId),
    ],
  );
  await db.customStatement(
    'INSERT OR REPLACE INTO message_search_fts_index '
    '(message_id, conversation_id, fts_rowid) VALUES (?, ?, ?)',
    [messageId, conversationId, rowid],
  );
}

/// 删除整个会话关联的全部 FTS5 索引条目（经辅助表定位 rowid，避免 FTS 全表扫描）。
Future<void> deleteConversationSearchFts(
  AppDatabase db,
  String conversationId,
) async {
  await db.customStatement(
    'DELETE FROM message_search_fts WHERE rowid IN ('
    'SELECT fts_rowid FROM message_search_fts_index WHERE conversation_id = ?'
    ')',
    [conversationId],
  );
  await db.customStatement(
    'DELETE FROM message_search_fts_index WHERE conversation_id = ?',
    [conversationId],
  );
}

/// 全量重建/回填现有历史消息的 FTS5 索引（供 schema 升级 v20 → v21 调用）。
Future<void> backfillMessageSearchFts(AppDatabase db) async {
  await db.customStatement('DELETE FROM message_search_fts');
  await db.customStatement('DELETE FROM message_search_fts_index');

  final rows = await db
      .customSelect(
        'SELECT id, conversation_id, role, status, parts_json '
        'FROM messages '
        "WHERE role IN ('user', 'assistant') AND status != 'streaming'",
      )
      .get();

  for (final row in rows) {
    final messageId = row.read<String>('id');
    final conversationId = row.read<String>('conversation_id');
    final roleName = row.read<String>('role');
    final statusName = row.read<String>('status');
    final partsJson = row.read<String>('parts_json');

    final role = ChatRole.values.where((r) => r.name == roleName).firstOrNull;
    final status = MessageStatus.values
        .where((s) => s.name == statusName)
        .firstOrNull;
    if (role == null || status == null) continue;

    final List<MessagePart> parts;
    try {
      parts = decodeMessageParts(jsonDecode(partsJson));
    } on Object {
      continue;
    }

    await upsertMessageSearchFts(
      db,
      messageId: messageId,
      conversationId: conversationId,
      role: role,
      status: status,
      parts: parts,
    );
  }
}

/// 转义 SQL `LIKE` 通配符（配合 `ESCAPE '\'`）。
String escapeSqlLike(String raw) =>
    raw.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_');

bool _isWhitespace(int rune) =>
    rune == 0x20 ||
    rune == 0x09 ||
    rune == 0x0A ||
    rune == 0x0D ||
    rune == 0x00A0 ||
    rune == 0x3000;

bool _isCjkRune(int rune) =>
    (rune >= 0x3400 && rune <= 0x4DBF) || // CJK Extension A
    (rune >= 0x4E00 && rune <= 0x9FFF) || // CJK Unified Ideographs
    (rune >= 0xF900 && rune <= 0xFAFF) || // CJK Compatibility Ideographs
    (rune >= 0x3040 && rune <= 0x309F) || // Hiragana
    (rune >= 0x30A0 && rune <= 0x30FF) || // Katakana
    (rune >= 0xAC00 && rune <= 0xD7AF) || // Hangul Syllables
    (rune >= 0x20000 && rune <= 0x2EBEF); // CJK Extensions B–F

bool _isWordRune(int rune) =>
    (rune >= 0x30 && rune <= 0x39) || // 0-9
    (rune >= 0x41 && rune <= 0x5A) || // A-Z
    (rune >= 0x61 && rune <= 0x7A) || // a-z
    rune == 0x5F || // _
    (rune >= 0x00C0 && rune <= 0x024F && rune != 0x00D7 && rune != 0x00F7) ||
    (rune >= 0x0400 && rune <= 0x04FF); // Cyrillic

String _clipRunes(String text, int maxRunes) {
  final buffer = StringBuffer();
  var count = 0;
  for (final rune in text.runes) {
    if (count >= maxRunes) break;
    buffer.writeCharCode(rune);
    count++;
  }
  return buffer.toString();
}

String _sanitizeLoneSurrogates(String text) {
  final units = text.codeUnits;
  var hasLone = false;
  for (var i = 0; i < units.length; i++) {
    final u = units[i];
    if (u >= 0xD800 && u <= 0xDBFF) {
      if (i + 1 >= units.length ||
          units[i + 1] < 0xDC00 ||
          units[i + 1] > 0xDFFF) {
        hasLone = true;
        break;
      }
      i++;
    } else if (u >= 0xDC00 && u <= 0xDFFF) {
      hasLone = true;
      break;
    }
  }
  if (!hasLone) return text;
  final out = StringBuffer();
  for (var i = 0; i < units.length; i++) {
    final u = units[i];
    if (u >= 0xD800 && u <= 0xDBFF) {
      if (i + 1 < units.length &&
          units[i + 1] >= 0xDC00 &&
          units[i + 1] <= 0xDFFF) {
        out.writeCharCode(u);
        out.writeCharCode(units[i + 1]);
        i++;
      } else {
        out.writeCharCode(0xFFFD);
      }
    } else if (u >= 0xDC00 && u <= 0xDFFF) {
      out.writeCharCode(0xFFFD);
    } else {
      out.writeCharCode(u);
    }
  }
  return out.toString();
}
