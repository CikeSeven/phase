import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';

import '../datasources/local/app_database.dart';
import '../datasources/local/conversation_search_fts.dart';
import '../datasources/local/memory_search_fts.dart';
import '../models/assistant.dart';
import '../models/chat_message.dart';
import '../models/context_summary.dart';
import '../models/conversation.dart';
import '../models/memory_entry.dart';
import '../models/message_part.dart';
import '../models/personalization.dart';
import '../models/tool_call_record.dart';
import '../models/tool_source.dart';
import 'agent_context_repository.dart';
import 'row_mappers.dart';

/// 快速检查是否存在除当前会话之外的其他非临时会话，避免单会话或全新安装时向模型注入无意义的跨会话工具定义。
Future<bool> hasOtherRecallableConversation(
  AppDatabase db, {
  String? excludeConversationId,
}) async {
  final rows = await db
      .customSelect(
        'SELECT 1 AS hit FROM conversations '
        'WHERE is_temporary = 0 '
        '${excludeConversationId == null ? '' : 'AND id != ? '} '
        'LIMIT 1',
        variables: [
          if (excludeConversationId != null)
            Variable.withString(excludeConversationId),
        ],
        readsFrom: {db.conversations},
      )
      .get();
  return rows.isNotEmpty;
}

/// 跨会话授权检索命中项（供 `search_history` 与主动感知近期会话检索使用）。
class CrossConversationSearchHit {
  const CrossConversationSearchHit({
    required this.conversationId,
    required this.conversationTitle,
    required this.messageId,
    required this.role,
    required this.snippet,
    required this.createdAt,
    this.assistantId,
    this.projectId,
    this.rank = 0.0,
  });

  final String conversationId;
  final String conversationTitle;
  final String? assistantId;
  final String? projectId;
  final String messageId;
  final ChatRole role;
  final String snippet;
  final DateTime createdAt;
  final double rank;
}

/// 近期其他授权会话的精简摘要（供主动上下文感知使用，不注入完整对话正文）。
class RecentConversationDigest {
  const RecentConversationDigest({
    required this.conversation,
    required this.summaryText,
    required this.messageCount,
    required this.updatedAt,
    this.matchedScore = 0.0,
  });

  final Conversation conversation;
  final String summaryText;
  final int messageCount;
  final DateTime updatedAt;
  final double matchedScore;
}

/// 跨会话历史访问的统一实时权限校验（同时用于检索过滤与 `read_conversation` 回读复核）。
///
/// 职责边界：
/// - 输入：目标会话、当前调用会话 ID/助手 ID/项目 ID 与冻结/实时授权范围；
/// - 输出：是否允许读取该会话；
/// - 副作用：仅只读查询数据库以校验目标会话关联助手的隔离策略。
Future<bool> isConversationAuthorizedForRecall(
  AppDatabase db, {
  required Conversation target,
  required String currentConversationId,
  required String? currentAssistantId,
  required String? currentProjectId,
  required MemoryAccessScope accessScope,
  bool requireCrossConversationSearch = false,
  int? lookbackDays,
  DateTime? now,
  Map<String, Assistant>? assistantCache,
}) async {
  if (target.id == currentConversationId) return false;
  if (target.isTemporary) return false;
  if (lookbackDays != null && lookbackDays > 0) {
    final cutoff = (now ?? DateTime.now()).subtract(
      Duration(days: lookbackDays),
    );
    if (target.updatedAt.isBefore(cutoff)) return false;
  }
  final targetSession = target.sessionContextPolicy;
  if (targetSession != null &&
      (targetSession.personalizationDisabled ||
          targetSession.disableConversationRecall)) {
    return false;
  }

  // 项目边界：绝不把其他项目的私有会话泄漏到当前会话或非项目会话。
  if (target.projectId != null && target.projectId != currentProjectId) {
    return false;
  }

  // 助手边界：不同助手之间受当前作用域和目标助手隐私策略双重约束。
  final targetAssistantId = target.assistantId;
  if (targetAssistantId != null && targetAssistantId != currentAssistantId) {
    if (!accessScope.allowsGlobal) return false;
    Assistant? targetAssistant = assistantCache?[targetAssistantId];
    if (targetAssistant == null) {
      final row = await (db.select(
        db.assistants,
      )..where((t) => t.id.equals(targetAssistantId))).getSingleOrNull();
      if (row != null) {
        targetAssistant = assistantFromRow(row);
        assistantCache?[targetAssistantId] = targetAssistant;
      }
    }
    if (targetAssistant != null) {
      final policy = targetAssistant.resolvedContextPolicy;
      if (policy.personalizationEnabled == false) return false;
      if (requireCrossConversationSearch &&
          policy.crossConversationSearchEnabled == false) {
        return false;
      }
      if (!requireCrossConversationSearch &&
          policy.recentConversationsEnabled == false) {
        return false;
      }
      // 目标助手若明确设为私有或关闭记忆，则不允许跨助手回读其会话。
      final targetScope = policy.memoryReadScope;
      if (targetScope == MemoryAccessScope.none ||
          targetScope == MemoryAccessScope.assistantOnly) {
        return false;
      }
      if (targetAssistant.contextPolicy == null &&
          (targetAssistant.memoryScope == MemoryScope.disabled ||
              targetAssistant.memoryScope == MemoryScope.assistant)) {
        return false;
      }
    }
  }
  return true;
}

/// 在授权的其他非临时会话中执行中文 FTS5 全文检索（排除当前会话、临时会话、未授权助手/项目及已删除来源）。
Future<List<CrossConversationSearchHit>> searchAuthorizedConversations(
  AppDatabase db,
  String rawQuery, {
  required String currentConversationId,
  required String? currentAssistantId,
  required String? currentProjectId,
  required MemoryAccessScope accessScope,
  int lookbackDays = 30,
  int limit = 10,
  bool useRelaxedFallback = true,
  DateTime? now,
}) async {
  final trimmed = rawQuery.trim();
  if (trimmed.isEmpty || limit <= 0) return const [];

  final current = now ?? DateTime.now();
  final cutoff = lookbackDays > 0
      ? current.subtract(Duration(days: lookbackDays))
      : null;

  final assistantCache = <String, Assistant>{};
  final authorizedConvs = await _loadAuthorizedConversations(
    db,
    currentConversationId: currentConversationId,
    currentAssistantId: currentAssistantId,
    currentProjectId: currentProjectId,
    accessScope: accessScope,
    requireCrossConversationSearch: true,
    cutoff: cutoff,
    assistantCache: assistantCache,
    maxAuthorized: null,
  );
  if (authorizedConvs.isEmpty) return const [];

  final convById = {for (final c in authorizedConvs) c.id: c};
  final authorizedIds = convById.keys.toList();
  final hits = <CrossConversationSearchHit>[];
  final seenMessageIds = <String>{};

  Future<void> runFts(String? matchExpr, {required double penalty}) async {
    if (matchExpr == null || matchExpr.isEmpty) return;
    // 分块传入授权会话 ID，在 SQL 排名与 LIMIT 前先限定授权会话与当前活跃分支，避免未授权或旧分支消息挤占限额。
    const chunkSize = 400;
    final perChunkLimit = limit * 2;
    for (var offset = 0; offset < authorizedIds.length; offset += chunkSize) {
      final chunk = authorizedIds.sublist(
        offset,
        offset + chunkSize > authorizedIds.length
            ? authorizedIds.length
            : offset + chunkSize,
      );
      final placeholders = List.filled(chunk.length, '?').join(', ');
      try {
        final rows = await db
            .customSelect(
              'WITH RECURSIVE active_branch(id, conversation_id, parent_id, depth) AS ('
              '  SELECT m.id, m.conversation_id, m.parent_id, 0 '
              '  FROM conversations c '
              '  JOIN messages m ON m.id = c.current_message_id '
              '  WHERE c.id IN ($placeholders) '
              '  UNION ALL '
              '  SELECT p.id, p.conversation_id, p.parent_id, ab.depth + 1 '
              '  FROM messages p '
              '  JOIN active_branch ab ON p.id = ab.parent_id '
              '  WHERE ab.depth < 10000'
              ') '
              'SELECT '
              '  m.id AS message_id, '
              '  m.conversation_id AS conversation_id, '
              '  m.role AS message_role, '
              '  m.parts_json AS parts_json, '
              '  m.created_at AS message_created_at, '
              '  bm25(message_search_fts) AS rank '
              'FROM message_search_fts '
              'JOIN active_branch ab ON ab.id = message_search_fts.message_id '
              'JOIN messages m ON m.id = ab.id '
              'WHERE message_search_fts MATCH ? '
              "  AND m.status = 'completed' "
              '  AND m.was_temporary = 0 '
              "  AND m.role IN ('user', 'assistant') "
              'ORDER BY rank ASC, m.created_at DESC '
              'LIMIT ?',
              variables: [
                for (final id in chunk) Variable.withString(id),
                Variable.withString(matchExpr),
                Variable.withInt(perChunkLimit),
              ],
            )
            .get();
        for (final row in rows) {
          final convId = row.read<String>('conversation_id');
          final conv = convById[convId];
          if (conv == null) continue;
          final msgId = row.read<String>('message_id');
          if (!seenMessageIds.add(msgId)) continue;
          final roleName = row.read<String>('message_role');
          final role =
              ChatRole.values.where((r) => r.name == roleName).firstOrNull ??
              ChatRole.assistant;
          final partsJson = row.read<String>('parts_json');
          final plainText = _extractPlainText(partsJson, role);
          if (plainText.isEmpty) continue;
          hits.add(
            CrossConversationSearchHit(
              conversationId: conv.id,
              conversationTitle: conv.title,
              assistantId: conv.assistantId,
              projectId: conv.projectId,
              messageId: msgId,
              role: role,
              snippet: buildSearchSnippet(plainText, trimmed, maxChars: 180),
              createdAt: row.read<DateTime>('message_created_at'),
              rank: row.read<double>('rank') + penalty,
            ),
          );
        }
      } on Exception {
        // 检索语法异常时静默降级，不阻塞调用方。
      }
    }
  }

  await runFts(buildFtsMatchQuery(trimmed), penalty: 0.0);
  if (useRelaxedFallback && hits.length < limit) {
    await runFts(buildRelaxedFtsMatchQuery(trimmed), penalty: 1.0);
  }

  // 同时检查会话标题匹配，避免仅标题含项目名/主题词时遗漏（锚点仍限定在当前活跃分支）。
  if (hits.length < limit) {
    final queryTokens = extractSemanticTokens(trimmed);
    for (final conv in authorizedConvs) {
      if (hits.any((h) => h.conversationId == conv.id)) continue;
      final titleSim = lexicalSemanticSimilarity(trimmed, conv.title);
      final titleContains = conv.title.toLowerCase().contains(
        trimmed.toLowerCase(),
      );
      if (!titleContains && (queryTokens.isEmpty || titleSim < 0.30)) continue;
      final latestMsg = await _latestVisibleMessageOnActiveBranch(db, conv);
      if (latestMsg == null) continue;
      if (!seenMessageIds.add(latestMsg.id)) continue;
      hits.add(
        CrossConversationSearchHit(
          conversationId: conv.id,
          conversationTitle: conv.title,
          assistantId: conv.assistantId,
          projectId: conv.projectId,
          messageId: latestMsg.id,
          role: latestMsg.role,
          snippet: buildSearchSnippet(
            latestMsg.text.isEmpty ? conv.title : latestMsg.text,
            trimmed,
            maxChars: 160,
          ),
          createdAt: latestMsg.createdAt,
          rank: titleContains ? -1.0 : 0.5,
        ),
      );
    }
  }

  hits.sort((a, b) {
    final diff = a.rank.compareTo(b.rank);
    if (diff.abs() > 1e-6) return diff;
    return b.createdAt.compareTo(a.createdAt);
  });
  return hits.take(limit).toList();
}

/// 读取近期其他授权会话的精简摘要，并按与当前查询的相关度打分排序。
Future<List<RecentConversationDigest>> listRecentAuthorizedDigests(
  AppDatabase db, {
  required String currentConversationId,
  required String? currentAssistantId,
  required String? currentProjectId,
  required MemoryAccessScope accessScope,
  String query = '',
  int limit = 5,
  int lookbackDays = 30,
  DateTime? now,
}) async {
  if (limit <= 0) return const [];
  final current = now ?? DateTime.now();
  final cutoff = lookbackDays > 0
      ? current.subtract(Duration(days: lookbackDays))
      : null;

  final assistantCache = <String, Assistant>{};
  final authorizedConvs = await _loadAuthorizedConversations(
    db,
    currentConversationId: currentConversationId,
    currentAssistantId: currentAssistantId,
    currentProjectId: currentProjectId,
    accessScope: accessScope,
    requireCrossConversationSearch: false,
    cutoff: cutoff,
    assistantCache: assistantCache,
    maxAuthorized: 24,
    requireNonEmptyBranch: true,
  );
  if (authorizedConvs.isEmpty) return const [];

  final digests = <RecentConversationDigest>[];
  final trimmedQuery = query.trim();
  final contextRepo = AgentContextRepository(db);

  // 仅检查最近活跃的前 24 个授权会话，保持低延迟不阻塞主对话。
  for (final conv in authorizedConvs.take(24)) {
    final branchRows = await _loadActiveBranchRows(db, conv);
    if (branchRows.isEmpty) continue;

    // 仅采信状态完成、已采用、覆盖集合匹配活跃分支、内容指纹一致且所涵盖工具来源仍获实时授权的会话摘要。
    final summaries = await contextRepo.list(conv.id);
    final activeSummary = await _findValidActiveBranchSummary(
      db,
      summaries: summaries,
      branchRows: branchRows,
      currentConversationId: currentConversationId,
      currentAssistantId: currentAssistantId,
      currentProjectId: currentProjectId,
      accessScope: accessScope,
      lookbackDays: lookbackDays > 0 ? lookbackDays : null,
      now: current,
      assistantCache: assistantCache,
    );

    final visibleRows = [
      for (final r in branchRows)
        if (!r.wasTemporary &&
            r.status == MessageStatus.completed &&
            (r.role == ChatRole.user || r.role == ChatRole.assistant))
          r,
    ];
    if (visibleRows.isEmpty && activeSummary == null) continue;

    final snippets = <String>[];
    if (activeSummary != null) {
      snippets.add(_compactLine(activeSummary.text, 240));
    } else {
      final tail = visibleRows.length <= 6
          ? visibleRows
          : visibleRows.sublist(visibleRows.length - 6);
      for (final row in tail) {
        final text = _extractPlainText(row.partsJson, row.role);
        if (text.isEmpty) continue;
        final speaker = row.role == ChatRole.user ? '用户' : '助手';
        snippets.add('$speaker：${_compactLine(text, 100)}');
        if (snippets.length >= 3) break;
      }
    }
    if (snippets.isEmpty) continue;
    final summaryText = snippets.join(' / ');
    final score = trimmedQuery.isEmpty
        ? 0.25
        : _digestRelevance(
            query: trimmedQuery,
            title: conv.title,
            summaryText: summaryText,
            sameProject:
                currentProjectId != null && conv.projectId == currentProjectId,
          );
    digests.add(
      RecentConversationDigest(
        conversation: conv,
        summaryText: summaryText,
        messageCount: visibleRows.length,
        updatedAt: conv.updatedAt,
        matchedScore: score,
      ),
    );
  }

  digests.sort((a, b) {
    final diff = b.matchedScore.compareTo(a.matchedScore);
    if (diff.abs() > 1e-6) return diff;
    return b.updatedAt.compareTo(a.updatedAt);
  });
  return digests.take(limit).toList();
}

Future<List<Conversation>> _loadAuthorizedConversations(
  AppDatabase db, {
  required String currentConversationId,
  required String? currentAssistantId,
  required String? currentProjectId,
  required MemoryAccessScope accessScope,
  required bool requireCrossConversationSearch,
  required DateTime? cutoff,
  required Map<String, Assistant> assistantCache,
  int? maxAuthorized = 24,
  bool requireNonEmptyBranch = false,
}) async {
  SimpleSelectStatement<$ConversationsTable, ConversationRow> buildQuery() {
    return db.select(db.conversations)
      ..where((t) {
        var expr =
            t.id.equals(currentConversationId).not() &
            t.isTemporary.equals(false);
        if (requireNonEmptyBranch) {
          expr = expr & t.currentMessageId.isNotNull();
        }
        if (cutoff != null) {
          expr = expr & t.updatedAt.isBiggerOrEqualValue(cutoff);
        }
        if (currentProjectId == null) {
          expr = expr & t.projectId.isNull();
        } else {
          expr =
              expr &
              (t.projectId.equals(currentProjectId) | t.projectId.isNull());
        }
        // 不允许跨助手访问时，直接下推助手过滤，避免无关助手会话占满扫描批次。
        if (!accessScope.allowsGlobal) {
          expr =
              expr &
              (currentAssistantId == null
                  ? t.assistantId.isNull()
                  : (t.assistantId.isNull() |
                        t.assistantId.equals(currentAssistantId)));
        }
        return expr;
      })
      ..orderBy([
        (t) => OrderingTerm.desc(t.updatedAt),
        (t) => OrderingTerm.desc(t.id),
      ]);
  }

  final result = <Conversation>[];
  if (maxAuthorized == null) {
    final rows = await buildQuery().get();
    for (final row in rows) {
      final conv = conversationFromRow(row);
      final allowed = await isConversationAuthorizedForRecall(
        db,
        target: conv,
        currentConversationId: currentConversationId,
        currentAssistantId: currentAssistantId,
        currentProjectId: currentProjectId,
        accessScope: accessScope,
        requireCrossConversationSearch: requireCrossConversationSearch,
        assistantCache: assistantCache,
      );
      if (allowed) result.add(conv);
    }
    return result;
  }

  // 分批扫描直到收集到足够的授权候选，防止前 80 条未授权会话遮蔽期限内的有效会话。
  const batchSize = 80;
  var offset = 0;
  while (result.length < maxAuthorized) {
    final rows = await (buildQuery()..limit(batchSize, offset: offset)).get();
    if (rows.isEmpty) break;
    for (final row in rows) {
      final conv = conversationFromRow(row);
      final allowed = await isConversationAuthorizedForRecall(
        db,
        target: conv,
        currentConversationId: currentConversationId,
        currentAssistantId: currentAssistantId,
        currentProjectId: currentProjectId,
        accessScope: accessScope,
        requireCrossConversationSearch: requireCrossConversationSearch,
        assistantCache: assistantCache,
      );
      if (allowed) {
        result.add(conv);
        if (result.length >= maxAuthorized) break;
      }
    }
    if (rows.length < batchSize) break;
    offset += rows.length;
  }
  return result;
}

/// 沿 `currentMessageId` 向上回溯当前活跃分支消息（按从根到叶正序返回）。
Future<List<MessageRow>> _loadActiveBranchRows(
  AppDatabase db,
  Conversation conv,
) async {
  final headId = conv.currentMessageId;
  if (headId == null || headId.isEmpty) return const [];
  final rows = await (db.select(
    db.messages,
  )..where((t) => t.conversationId.equals(conv.id))).get();
  if (rows.isEmpty) return const [];
  final byId = {for (final r in rows) r.id: r};
  final reversed = <MessageRow>[];
  final visited = <String>{};
  String? cursor = headId;
  while (cursor != null && visited.add(cursor)) {
    final row = byId[cursor];
    if (row == null) break;
    reversed.add(row);
    cursor = row.parentId;
  }
  return reversed.reversed.toList();
}

const _summaryMemoryToolNames = {
  'read_memory',
  'write_memory',
  'update_memory',
  'delete_memory',
};

const _summaryCrossConvToolNames = {'search_history', 'read_conversation'};

/// 复用与 ContextBuilder 一致的摘要有效性校验：状态完成、已采用、v2、覆盖集合严格位于当前分支、
/// 实时权限投影后的内容 SHA-256 指纹与落库 `summary.fingerprint` 完全匹配，且所含跨会话/记忆来源仍获实时授权。
Future<ContextSummary?> _findValidActiveBranchSummary(
  AppDatabase db, {
  required List<ContextSummary> summaries,
  required List<MessageRow> branchRows,
  required String currentConversationId,
  required String? currentAssistantId,
  required String? currentProjectId,
  required MemoryAccessScope accessScope,
  required int? lookbackDays,
  required DateTime now,
  required Map<String, Assistant> assistantCache,
}) async {
  final appliedCandidates = [
    for (final s in summaries)
      if (s.adoption == SummaryAdoption.applied) s,
  ];
  if (appliedCandidates.isEmpty) return null;

  final branchMessages = [for (final r in branchRows) messageFromRow(r)];
  final branchIds = [for (final m in branchMessages) m.id];
  final branchById = {for (final m in branchMessages) m.id: m};
  final toolCallCache = <String, ToolCallRecord?>{};

  Future<ToolCallRecord?> loadToolCall(String id) async {
    if (toolCallCache.containsKey(id)) return toolCallCache[id];
    final row = await (db.select(
      db.toolCalls,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    final record = row == null ? null : toolCallFromRow(row);
    toolCallCache[id] = record;
    return record;
  }

  Future<bool> isToolRecordStillAuthorized(
    ToolCallRecord record, {
    String? fallbackText,
    required Set<String> visitedSources,
  }) async {
    if (record.source?.kind == ToolSourceKind.mcp) return true;
    final name = record.toolName;
    final content = record.result ?? fallbackText;
    if (_summaryMemoryToolNames.contains(name)) {
      if (accessScope == MemoryAccessScope.none) return false;
      if (content == null || content.isEmpty) return true;
      if (name == 'read_memory') {
        return !_summaryReadMemoryExceedsScope(
          content,
          accessScope,
          assistantId: currentAssistantId,
          projectId: currentProjectId,
        );
      }
      return !_summaryMemoryMutationExceedsScope(
        content,
        accessScope,
        assistantId: currentAssistantId,
        projectId: currentProjectId,
      );
    }
    if (_summaryCrossConvToolNames.contains(name)) {
      final extracted = _extractSummaryReferencedConversations(
        name,
        content ?? '',
        record.arguments,
      );
      if (extracted.unverifiable) return false;
      for (final targetId in extracted.ids) {
        final row = await (db.select(
          db.conversations,
        )..where((t) => t.id.equals(targetId))).getSingleOrNull();
        if (row == null) return false;
        final conv = conversationFromRow(row);
        if (targetId == currentConversationId) {
          if (conv.isTemporary) return false;
          continue;
        }
        final allowed = await isConversationAuthorizedForRecall(
          db,
          target: conv,
          currentConversationId: currentConversationId,
          currentAssistantId: currentAssistantId,
          currentProjectId: currentProjectId,
          accessScope: accessScope,
          requireCrossConversationSearch: false,
          lookbackDays: lookbackDays,
          now: now,
          assistantCache: assistantCache,
        );
        if (!allowed) return false;
      }
      return true;
    }
    if (name == 'read_history') {
      final decoded = _tryDecodeSummaryMap(content);
      if (decoded == null || decoded['historicalData'] != true) return true;
      final sourceId =
          decoded['sourceId'] is String &&
              (decoded['sourceId'] as String).trim().isNotEmpty
          ? (decoded['sourceId'] as String).trim()
          : (record.arguments['sourceId'] is String &&
                    (record.arguments['sourceId'] as String).trim().isNotEmpty
                ? (record.arguments['sourceId'] as String).trim()
                : null);
      if (sourceId == null || !visitedSources.add(sourceId)) return false;
      final underlyingTool = await loadToolCall(sourceId);
      if (underlyingTool != null) {
        return isToolRecordStillAuthorized(
          underlyingTool,
          visitedSources: visitedSources,
        );
      }
      final msgRow = await (db.select(
        db.messages,
      )..where((t) => t.id.equals(sourceId))).getSingleOrNull();
      if (msgRow != null) {
        final msg = messageFromRow(msgRow);
        for (final part in msg.parts.whereType<ToolResultPart>()) {
          final tr = await loadToolCall(part.toolCallId);
          if (tr == null) return false;
          if (!await isToolRecordStillAuthorized(
            tr,
            fallbackText: msg.text,
            visitedSources: visitedSources,
          )) {
            return false;
          }
        }
        return true;
      }
      final inner = decoded['content'] is String
          ? _tryDecodeSummaryMap(decoded['content'] as String)
          : null;
      return inner != null && inner['type'] == 'generated_ui';
    }
    return true;
  }

  Future<String?> computeVerifiedFingerprint(List<String> orderedIds) async {
    final evidence = <Map<String, dynamic>>[];
    for (final id in orderedIds) {
      final msg = branchById[id];
      if (msg == null) return null;
      final interrupted =
          msg.role == ChatRole.assistant &&
          (msg.status == MessageStatus.failed ||
              msg.status == MessageStatus.cancelled);
      final parts = <Map<String, dynamic>>[];
      final runtimeSections = <String>{};
      for (final part in msg.parts) {
        switch (part) {
          case TextPart(:final text):
            if (msg.role != ChatRole.tool && text.isNotEmpty) {
              parts.add({'text': text});
            }
          case RuntimeContextPart(:final section, :final text):
            if (msg.role == ChatRole.system) {
              runtimeSections.add(section);
              parts.add({'text': text});
            }
          case ReasoningPart(:final publicText, :final providerData):
            if (interrupted) break;
            if (publicText.isNotEmpty || providerData != null) {
              parts.add({'reasoning': publicText});
            }
          case ToolCallPart(:final toolCallId):
            final record = await loadToolCall(toolCallId);
            if (record == null || record.providerCallId == null) return null;
            if (!await isToolRecordStillAuthorized(
              record,
              visitedSources: <String>{},
            )) {
              return null;
            }
            parts.add({
              'call': record.providerCallId,
              'sourceId': record.id,
              'tool': record.toolName,
              'arguments': record.arguments,
            });
          case ToolResultPart(:final toolCallId):
            final record = await loadToolCall(toolCallId);
            if (record == null || record.providerCallId == null) return null;
            if (!await isToolRecordStillAuthorized(
              record,
              fallbackText: msg.text.isNotEmpty ? msg.text : null,
              visitedSources: <String>{},
            )) {
              return null;
            }
            final closed = !const {
              ToolCallStatus.prepared,
              ToolCallStatus.awaitingConfirmation,
              ToolCallStatus.executing,
            }.contains(record.status);
            if (!closed || record.status != ToolCallStatus.succeeded) {
              return null;
            }
            final rawContent =
                record.result ??
                (msg.text.isNotEmpty ? msg.text : '工具执行完成，但没有返回内容。');
            parts.add({
              'result': record.providerCallId,
              'sourceId': record.id,
              'status': record.status.name,
              'closed': closed,
              'content': rawContent,
              'isError': false,
              'images': const <String>[],
              'artifacts': record.artifacts,
            });
          case IncompleteToolCallPart():
          case ProviderPart():
            break;
          case ImagePart():
          case DocumentPart():
          case GeneratedUiPart():
          case WritingBlockPart():
          case UiEventPart():
            // 需要文件系统或 UI 投影器的内容无法在本层复算精确指纹，保守回退至普通消息片段。
            return null;
        }
      }
      if (parts.isEmpty) continue;
      evidence.add({
        'messageId': msg.id,
        'role': msg.role.name,
        if (runtimeSections.isNotEmpty)
          'runtimeContextSections': runtimeSections.toList()..sort(),
        'parts': parts,
      });
    }
    return sha256.convert(utf8.encode(jsonEncode(evidence))).toString();
  }

  Future<Set<String>?> validate(
    ContextSummary summary,
    Set<String> visited,
  ) async {
    if (!visited.add(summary.id) ||
        summary.version != 2 ||
        summary.status != SummaryStatus.completed ||
        summary.text.trim().isEmpty ||
        summary.coveredMessageIds.isEmpty ||
        summary.fingerprint.trim().isEmpty) {
      return null;
    }
    final coveredSet = summary.coveredMessageIds.toSet();
    final matchedInOrder = <String>[];
    for (final id in branchIds) {
      if (coveredSet.contains(id)) matchedInOrder.add(id);
    }
    if (matchedInOrder.length != summary.coveredMessageIds.length) {
      return null;
    }
    for (var i = 0; i < matchedInOrder.length; i++) {
      if (matchedInOrder[i] != summary.coveredMessageIds[i]) return null;
      if (branchById[matchedInOrder[i]]?.wasTemporary ?? false) return null;
    }
    final computed = await computeVerifiedFingerprint(matchedInOrder);
    if (computed == null || computed != summary.fingerprint) {
      return null;
    }
    final parentId = summary.parentSummaryId;
    if (parentId != null) {
      ContextSummary? parent;
      for (final candidate in summaries) {
        if (candidate.id == parentId) {
          parent = candidate;
          break;
        }
      }
      if (parent == null) return null;
      final parentIds = await validate(parent, visited);
      if (parentIds == null || parentIds.any(coveredSet.contains)) {
        return null;
      }
      coveredSet.addAll(parentIds);
    }
    return coveredSet;
  }

  for (final summary in appliedCandidates) {
    if (await validate(summary, <String>{}) != null) {
      return summary;
    }
  }
  return null;
}

Map<String, dynamic>? _tryDecodeSummaryMap(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  try {
    final decoded = jsonDecode(raw);
    return decoded is Map<String, dynamic> ? decoded : null;
  } on FormatException {
    return null;
  }
}

bool _summaryScopeOwnerAllowed(
  String? scope,
  String? ownerId,
  MemoryAccessScope allowed, {
  required String? assistantId,
  required String? projectId,
}) => switch (scope) {
  'global' => allowed.allowsGlobal && (ownerId == null || ownerId.isEmpty),
  'assistant' =>
    allowed.allowsAssistant &&
        assistantId != null &&
        ownerId != null &&
        ownerId == assistantId,
  'project' =>
    allowed.allowsProject &&
        projectId != null &&
        ownerId != null &&
        ownerId == projectId,
  _ => false,
};

bool _summaryReadMemoryExceedsScope(
  String raw,
  MemoryAccessScope allowed, {
  required String? assistantId,
  required String? projectId,
}) {
  final headerPattern = RegExp(r'\[记忆 [^\]]+；范围 ([^；\]]+)');
  final matches = headerPattern.allMatches(raw).toList();
  for (final match in matches) {
    final label = match.group(1)?.trim() ?? '';
    if (label == '全局') {
      if (!allowed.allowsGlobal) return true;
    } else if (label.startsWith('项目:')) {
      final owner = label.substring('项目:'.length).trim();
      if (!allowed.allowsProject ||
          owner.isEmpty ||
          projectId == null ||
          owner != projectId) {
        return true;
      }
    } else if (label.isNotEmpty) {
      if (!allowed.allowsAssistant ||
          label == '助手' ||
          assistantId == null ||
          label != assistantId) {
        return true;
      }
    } else {
      return true;
    }
  }
  if (matches.isNotEmpty) return false;
  final decoded = _tryDecodeSummaryMap(raw);
  if (decoded != null) {
    final items = decoded['memories'] ?? decoded['items'];
    if (items is List) {
      for (final item in items) {
        if (item is! Map) return true;
        final scope = (item['scopeType'] ?? item['scope']) as String?;
        final ownerId = (item['ownerId'] ?? item['assistantId']) as String?;
        if (!_summaryScopeOwnerAllowed(
          scope,
          ownerId,
          allowed,
          assistantId: assistantId,
          projectId: projectId,
        )) {
          return true;
        }
      }
      return false;
    }
  }
  return raw.contains('[记忆 ') || raw.startsWith('匹配的记忆');
}

bool _summaryMemoryMutationExceedsScope(
  String raw,
  MemoryAccessScope allowed, {
  required String? assistantId,
  required String? projectId,
}) {
  final decoded = _tryDecodeSummaryMap(raw);
  if (decoded == null) return false;
  final scope = (decoded['scope'] ?? decoded['scopeType']) as String?;
  final ownerId = (decoded['ownerId'] ?? decoded['assistantId']) as String?;
  final conflicts = decoded['conflicts'];
  if (conflicts is List) {
    for (final item in conflicts) {
      if (item is! Map) continue;
      final hasContent =
          item['content'] is String &&
          (item['content'] as String).trim().isNotEmpty;
      final cScope = (item['scope'] ?? item['scopeType'] ?? scope) as String?;
      final cOwner =
          (item['ownerId'] ?? item['assistantId'] ?? ownerId) as String?;
      if ((hasContent || cScope != null) &&
          !_summaryScopeOwnerAllowed(
            cScope,
            cOwner,
            allowed,
            assistantId: assistantId,
            projectId: projectId,
          )) {
        return true;
      }
    }
  }
  final hasTopContent =
      decoded['content'] is String &&
      (decoded['content'] as String).trim().isNotEmpty;
  if ((hasTopContent || scope != null) &&
      !_summaryScopeOwnerAllowed(
        scope,
        ownerId,
        allowed,
        assistantId: assistantId,
        projectId: projectId,
      )) {
    return true;
  }
  return false;
}

({Set<String> ids, bool unverifiable}) _extractSummaryReferencedConversations(
  String toolName,
  String raw,
  Map<String, dynamic> arguments,
) {
  final ids = <String>{};
  final argConv = arguments['conversationId'];
  if (toolName == 'read_conversation' &&
      argConv is String &&
      argConv.trim().isNotEmpty) {
    ids.add(argConv.trim());
  }
  final decoded = _tryDecodeSummaryMap(raw);
  if (decoded == null) return (ids: ids, unverifiable: false);
  if (toolName == 'read_conversation') {
    final direct = decoded['conversationId'];
    if (direct is String && direct.trim().isNotEmpty) {
      ids.add(direct.trim());
    } else if (decoded['content'] is String) {
      final inner = _tryDecodeSummaryMap(decoded['content'] as String);
      final nested = inner?['conversationId'];
      if (nested is String && nested.trim().isNotEmpty) {
        ids.add(nested.trim());
      }
    }
    final hasData =
        decoded['historicalData'] == true ||
        decoded['messages'] is List ||
        decoded['content'] is String;
    return (ids: ids, unverifiable: hasData && ids.isEmpty);
  }
  if (toolName == 'search_history') {
    final hits = decoded['hits'];
    if (hits is List) {
      for (final hit in hits) {
        if (hit is! Map) return (ids: ids, unverifiable: true);
        final cid = hit['conversationId'];
        if (cid is String && cid.trim().isNotEmpty) {
          ids.add(cid.trim());
        } else {
          return (ids: ids, unverifiable: true);
        }
      }
    }
  }
  return (ids: ids, unverifiable: false);
}

Future<ChatMessage?> _latestVisibleMessageOnActiveBranch(
  AppDatabase db,
  Conversation conv,
) async {
  final branchRows = await _loadActiveBranchRows(db, conv);
  for (final row in branchRows.reversed) {
    if (row.wasTemporary) continue;
    if (row.status != MessageStatus.completed) continue;
    if (row.role != ChatRole.user && row.role != ChatRole.assistant) continue;
    final msg = messageFromRow(row);
    if (msg.text.trim().isNotEmpty) return msg;
  }
  return null;
}

String _extractPlainText(String partsJson, ChatRole role) {
  try {
    final parts = decodeMessageParts(jsonDecode(partsJson));
    return extractIndexableMessageText(
      role: role,
      status: MessageStatus.completed,
      parts: parts,
    );
  } on Object {
    return '';
  }
}

double _digestRelevance({
  required String query,
  required String title,
  required String summaryText,
  required bool sameProject,
}) {
  final combined = '$title $summaryText';
  final sim = lexicalSemanticSimilarity(query, combined);
  final titleSim = lexicalSemanticSimilarity(query, title);
  final terms = extractSearchHighlightTerms(query);
  final lower = combined.toLowerCase();
  final hits = terms.where((t) => lower.contains(t.toLowerCase())).length;
  final coverage = terms.isEmpty ? 0.0 : hits / terms.length;
  final projectBoost = sameProject && (sim > 0.05 || coverage > 0) ? 0.12 : 0.0;
  return sim * 0.55 + titleSim * 0.25 + coverage * 0.35 + projectBoost;
}

String _compactLine(String raw, int maxRunes) {
  final single = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
  final runes = single.runes.toList();
  if (runes.length <= maxRunes) return single;
  return '${String.fromCharCodes(runes.take(maxRunes))}…';
}
