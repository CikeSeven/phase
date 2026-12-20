import 'dart:convert';
import 'dart:math' as math;

import 'package:drift/drift.dart';

import '../../features/chat/context/context_builder.dart';
import '../datasources/local/app_database.dart';
import '../datasources/local/conversation_search_fts.dart';
import '../datasources/local/memory_search_fts.dart';
import '../models/assistant.dart';
import '../models/chat_message.dart';
import '../models/conversation.dart';
import '../models/memory_entry.dart';
import '../models/message_part.dart';
import '../models/personalization.dart';
import 'conversation_digest_cache.dart';
import 'row_mappers.dart';

/// 跨会话授权检索、近期会话概览排序与预算裁剪查询。
///
/// 职责边界：
/// - 输入：`AppDatabase`、当前会话/助手/项目身份、授权范围与可选查询/预算/遗忘抑制参数；
/// - 输出：实时权限核验结果、跨会话 FTS 检索命中项与按相关度/近况/预算裁剪后的 [RecentConversationDigest]；
/// - 副作用：仅在 `listRecentAuthorizedDigests(allowWriteCache: true)` 时经 [ConversationDigestCache]
///   条件回填 `conversation_digests`，其余均为只读查询。

/// 检查是否存在除当前会话之外且当前上下文有权回读的至少一个非空历史会话，
/// 避免单会话、仅有未授权会话或仅有空/全临时消息会话时向模型误注跨会话工具。
Future<bool> hasOtherRecallableConversation(
  AppDatabase db, {
  String? excludeConversationId,
  String? currentAssistantId,
  String? currentProjectId,
  MemoryAccessScope accessScope = MemoryAccessScope.assistantProjectAndGlobal,
  bool allowCrossAssistant = true,
  bool currentConversationPrivacyEnabled = false,
  bool requireCrossConversationSearch = true,
  int? lookbackDays,
  DateTime? now,
}) async {
  final cutoff = lookbackDays != null && lookbackDays > 0
      ? (now ?? DateTime.now()).subtract(Duration(days: lookbackDays))
      : null;
  final assistantCache = <String, Assistant>{};
  final strictSameAssistantOnly = await _resolveCallerConversationPrivacy(
    db,
    currentAssistantId: currentAssistantId,
    frozenConversationPrivacyEnabled: currentConversationPrivacyEnabled,
    assistantCache: assistantCache,
  );
  final effectiveAllowCrossAssistant =
      !strictSameAssistantOnly &&
      allowCrossAssistant &&
      accessScope != MemoryAccessScope.assistantOnly;

  SimpleSelectStatement<$ConversationsTable, ConversationRow> buildQuery() =>
      _buildAuthorizedCandidateQuery(
        db,
        currentConversationId: excludeConversationId ?? '',
        currentAssistantId: currentAssistantId,
        currentProjectId: currentProjectId,
        effectiveAllowCrossAssistant: effectiveAllowCrossAssistant,
        strictSameAssistantOnly: strictSameAssistantOnly,
        cutoff: cutoff,
        requireNonEmptyBranch: true,
      );

  const batchSize = 80;
  var offset = 0;
  while (true) {
    final rows = await (buildQuery()..limit(batchSize, offset: offset)).get();
    if (rows.isEmpty) return false;
    for (final row in rows) {
      final conv = conversationFromRow(row);
      final allowed = await isConversationAuthorizedForRecall(
        db,
        target: conv,
        currentConversationId: excludeConversationId ?? '',
        currentAssistantId: currentAssistantId,
        currentProjectId: currentProjectId,
        accessScope: accessScope,
        allowCrossAssistant: allowCrossAssistant,
        currentConversationPrivacyEnabled: strictSameAssistantOnly,
        requireCrossConversationSearch: requireCrossConversationSearch,
        assistantCache: assistantCache,
      );
      if (!allowed) continue;
      if (await _hasVisibleActiveBranchMessage(db, conv)) {
        return true;
      }
    }
    if (rows.length < batchSize) return false;
    offset += rows.length;
  }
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
    this.summaryExcerpt,
    this.tailVerbatimLines = const [],
    this.coveredUntilLabel,
    this.anchorMessageId,
    this.usedSummary = false,
    this.usedCache = false,
    this.hasPostSummarySupplement = false,
  });

  final Conversation conversation;
  final String summaryText;
  final int messageCount;
  final DateTime updatedAt;
  final double matchedScore;
  final String? summaryExcerpt;
  final List<String> tailVerbatimLines;
  final String? coveredUntilLabel;
  final String? anchorMessageId;
  final bool usedSummary;
  final bool usedCache;
  final bool hasPostSummarySupplement;
}

/// 跨会话历史访问的统一实时权限校验（同时用于检索过滤、概览装配与 `read_conversation` 回读复核）。
///
/// 职责边界：
/// - 输入：目标会话、当前调用会话 ID/助手 ID/项目 ID、授权范围与跨助手开关；
/// - 输出：是否允许读取该会话；
/// - 副作用：仅只读查询数据库以校验调用方/目标会话关联助手的隔离策略。
Future<bool> isConversationAuthorizedForRecall(
  AppDatabase db, {
  required Conversation target,
  required String currentConversationId,
  required String? currentAssistantId,
  required String? currentProjectId,
  required MemoryAccessScope accessScope,
  bool allowCrossAssistant = true,
  bool currentConversationPrivacyEnabled = false,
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

  // 已删除私有助手的历史会话保留可见性隔离标记，绝不对其他助手或未绑定助手会话开放。
  if (target.assistantVisibilityRestricted &&
      (target.assistantId == null ||
          target.assistantId != currentAssistantId)) {
    return false;
  }

  // 项目边界：绝不把其他项目的私有会话泄漏到当前会话或非项目会话。
  if (target.projectId != null && target.projectId != currentProjectId) {
    return false;
  }

  // 助手级独立对话隐私（出站隔离）：开启后仅允许读取同一助手的会话，排除其他助手与未绑定助手会话。
  final callerPrivacyIsolated = await _resolveCallerConversationPrivacy(
    db,
    currentAssistantId: currentAssistantId,
    frozenConversationPrivacyEnabled: currentConversationPrivacyEnabled,
    assistantCache: assistantCache,
  );
  if (callerPrivacyIsolated &&
      (currentAssistantId == null ||
          target.assistantId != currentAssistantId)) {
    return false;
  }

  // 助手边界（D6 解耦）：
  // 当 allowCrossAssistant == true 时，不再因调用方关闭长期记忆（accessScope == none）
  // 而连带把跨助手历史回忆锁死为仅同助手；但仍严格执行调用方 assistantOnly 与目标助手隔离策略。
  final targetAssistantId = target.assistantId;
  if (targetAssistantId != null && targetAssistantId != currentAssistantId) {
    final effectiveAllowCrossAssistant =
        allowCrossAssistant && accessScope != MemoryAccessScope.assistantOnly;
    if (!effectiveAllowCrossAssistant) return false;

    if (currentAssistantId != null) {
      final currentAssistant = await _loadAssistant(
        db,
        currentAssistantId,
        assistantCache,
      );
      if (currentAssistant != null &&
          currentAssistant.resolvedContextPolicy.memoryReadScope ==
              MemoryAccessScope.assistantOnly) {
        return false;
      }
    }

    final targetAssistant = await _loadAssistant(
      db,
      targetAssistantId,
      assistantCache,
    );
    if (targetAssistant != null) {
      // 助手级独立对话隐私（入站隔离）：禁止其他助手或未绑定助手会话读取该助手的会话记录。
      if (targetAssistant.conversationPrivacyEnabled) return false;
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

/// 在授权的其他非临时会话中执行中文 FTS5 全文检索（排除当前会话、临时会话、未授权助手/项目、非活跃分支与已遗忘片段）。
Future<List<CrossConversationSearchHit>> searchAuthorizedConversations(
  AppDatabase db,
  String rawQuery, {
  required String currentConversationId,
  required String? currentAssistantId,
  required String? currentProjectId,
  required MemoryAccessScope accessScope,
  bool allowCrossAssistant = true,
  bool currentConversationPrivacyEnabled = false,
  int lookbackDays = 30,
  int limit = 10,
  bool useRelaxedFallback = true,
  DateTime? now,
  List<MemorySuppression> suppressions = const [],
}) async {
  final trimmed = rawQuery.trim();
  if (trimmed.isEmpty || limit <= 0) return const [];

  final current = now ?? DateTime.now();
  final cutoff = lookbackDays > 0
      ? current.subtract(Duration(days: lookbackDays))
      : null;

  final effectiveSuppressions = suppressions.isNotEmpty
      ? suppressions
      : await loadAllMemorySuppressions(db);

  final assistantCache = <String, Assistant>{};
  final authorizedConvs = await _loadAuthorizedConversations(
    db,
    currentConversationId: currentConversationId,
    currentAssistantId: currentAssistantId,
    currentProjectId: currentProjectId,
    accessScope: accessScope,
    allowCrossAssistant: allowCrossAssistant,
    currentConversationPrivacyEnabled: currentConversationPrivacyEnabled,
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
    final perChunkLimit = math.max(limit * 3, 24);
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
              '  WHERE p.conversation_id = ab.conversation_id '
              '    AND p.id != ab.id '
              '    AND ab.depth < 10000'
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
          if (isContentSuppressed(
            text: plainText,
            sourceMessageIds: [msgId],
            suppressions: effectiveSuppressions,
            currentAssistantId: currentAssistantId,
            currentProjectId: currentProjectId,
            targetAssistantId: conv.assistantId,
            targetProjectId: conv.projectId,
          )) {
            continue;
          }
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

  // 同时检查会话标题匹配，避免仅标题含项目名/主题词时遗漏（锚点仍限定在当前活跃分支且避开已遗忘消息）。
  if (hits.length < limit) {
    final queryTokens = extractSemanticTokens(trimmed);
    final naturalTerms = extractNaturalQueryTerms(trimmed);
    for (final conv in authorizedConvs) {
      if (hits.any((h) => h.conversationId == conv.id)) continue;
      final lowerTitle = conv.title.toLowerCase();
      final titleSim = lexicalSemanticSimilarity(trimmed, conv.title);
      final titleContains = lowerTitle.contains(trimmed.toLowerCase());
      final naturalTitleHit = naturalTerms.any(
        (term) => lowerTitle.contains(term.toLowerCase()),
      );
      if (!titleContains &&
          !naturalTitleHit &&
          (queryTokens.isEmpty || titleSim < 0.30)) {
        continue;
      }
      final latestVisible = await _latestVisibleMessageOnActiveBranch(
        db,
        conv,
        suppressions: effectiveSuppressions,
        currentAssistantId: currentAssistantId,
        currentProjectId: currentProjectId,
      );
      if (latestVisible == null) continue;
      if (!seenMessageIds.add(latestVisible.message.id)) continue;
      hits.add(
        CrossConversationSearchHit(
          conversationId: conv.id,
          conversationTitle: conv.title,
          assistantId: conv.assistantId,
          projectId: conv.projectId,
          messageId: latestVisible.message.id,
          role: latestVisible.message.role,
          snippet: buildSearchSnippet(
            latestVisible.text.isEmpty ? conv.title : latestVisible.text,
            trimmed,
            maxChars: 160,
          ),
          createdAt: latestVisible.message.createdAt,
          rank: titleContains ? -1.0 : (naturalTitleHit ? 0.2 : 0.5),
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

/// 读取近期其他授权会话的精简概览，经 [ConversationDigestCache] 两阶段读取/按需懒建，
/// 从最多 [limit] 个获准候选会话中按话题相关性、近期活跃度、更正信号与同项目综合挑选，
/// 并按 [maxTokenBudget] 按需裁剪（不设最低填充量，先压无关旧内容、保留最新决定）。
Future<List<RecentConversationDigest>> listRecentAuthorizedDigests(
  AppDatabase db, {
  required String currentConversationId,
  required String? currentAssistantId,
  required String? currentProjectId,
  required MemoryAccessScope accessScope,
  String query = '',
  int limit = ConversationRecallPolicy.defaultRecentConversationLimit,
  int? maxOutputCount,
  int? recencyFloorCount,
  bool expandRecencyWhenNoTopicMatch = false,
  int lookbackDays = 30,
  DateTime? now,
  DateTime? deadline,
  bool allowCrossAssistant = true,
  bool currentConversationPrivacyEnabled = false,
  bool allowWriteCache = true,
  bool includeLowLexicalRecency = true,
  int maxTokenBudget = 3200,
  List<MemorySuppression> suppressions = const [],
}) async {
  if (limit <= 0 || maxTokenBudget <= 0) return const [];
  final current = now ?? DateTime.now();
  final cutoff = lookbackDays > 0
      ? current.subtract(Duration(days: lookbackDays))
      : null;

  final effectiveSuppressions = suppressions.isNotEmpty
      ? suppressions
      : await loadAllMemorySuppressions(db);

  final assistantCache = <String, Assistant>{};
  final candidateCap = limit.clamp(
    1,
    ConversationRecallPolicy.maxRecentConversationLimit,
  );
  final authorizedConvs = await _loadAuthorizedConversations(
    db,
    currentConversationId: currentConversationId,
    currentAssistantId: currentAssistantId,
    currentProjectId: currentProjectId,
    accessScope: accessScope,
    allowCrossAssistant: allowCrossAssistant,
    currentConversationPrivacyEnabled: currentConversationPrivacyEnabled,
    requireCrossConversationSearch: false,
    cutoff: cutoff,
    assistantCache: assistantCache,
    maxAuthorized: candidateCap,
    requireNonEmptyBranch: true,
  );
  if (authorizedConvs.isEmpty) return const [];

  final trimmedQuery = query.trim();
  // 预排序候选：标题相关 + 同项目 + 近况优先，确保冷启动有界 CTE 懒计算优先命中高价值会话。
  final orderedForCache = [...authorizedConvs]
    ..sort((a, b) {
      final scoreA = _coarseConversationPriority(
        conv: a,
        query: trimmedQuery,
        sameProject:
            currentProjectId != null && a.projectId == currentProjectId,
        now: current,
      );
      final scoreB = _coarseConversationPriority(
        conv: b,
        query: trimmedQuery,
        sameProject:
            currentProjectId != null && b.projectId == currentProjectId,
        now: current,
      );
      final diff = scoreB.compareTo(scoreA);
      if (diff.abs() > 1e-6) return diff;
      return b.updatedAt.compareTo(a.updatedAt);
    });

  final cache = ConversationDigestCache(db);
  final recordsById = await cache.resolveBatch(
    conversations: orderedForCache,
    currentConversationId: currentConversationId,
    currentAssistantId: currentAssistantId,
    currentProjectId: currentProjectId,
    accessScope: accessScope,
    allowCrossAssistant: allowCrossAssistant,
    allowWriteCache: allowWriteCache,
    maxColdComputes: candidateCap > 40 ? 40 : null,
    deadline: deadline,
    now: current,
    suppressions: effectiveSuppressions,
    isConversationAuthorized:
        (target, {required requireCrossConversationSearch}) =>
            isConversationAuthorizedForRecall(
              db,
              target: target,
              currentConversationId: currentConversationId,
              currentAssistantId: currentAssistantId,
              currentProjectId: currentProjectId,
              accessScope: accessScope,
              allowCrossAssistant: allowCrossAssistant,
              currentConversationPrivacyEnabled:
                  currentConversationPrivacyEnabled,
              requireCrossConversationSearch: requireCrossConversationSearch,
              lookbackDays: lookbackDays > 0 ? lookbackDays : null,
              now: current,
              assistantCache: assistantCache,
            ),
  );
  if (recordsById.isEmpty) return const [];

  final scored = <_ScoredDigestRecord>[];

  for (final conv in authorizedConvs) {
    final record = recordsById[conv.id];
    if (record == null || record.isEmpty) continue;
    final fullRendered = _renderDigestRecord(record);
    if (fullRendered.summaryText.isEmpty) continue;
    final breakdown = _digestRelevanceBreakdown(
      query: trimmedQuery,
      title: conv.title,
      summaryText: fullRendered.summaryText,
      sameProject:
          currentProjectId != null && conv.projectId == currentProjectId,
      hasCorrection: record.hasCorrection,
      updatedAt: conv.updatedAt,
      now: current,
      includeLowLexicalRecency: includeLowLexicalRecency,
    );
    scored.add(
      _ScoredDigestRecord(
        record: record,
        rendered: fullRendered,
        score: breakdown.total,
        topicScore: breakdown.topic,
        sameProject:
            currentProjectId != null && conv.projectId == currentProjectId,
      ),
    );
  }

  scored.sort((a, b) {
    final diff = b.score.compareTo(a.score);
    if (diff.abs() > 1e-6) return diff;
    return b.record.conversation.updatedAt.compareTo(
      a.record.conversation.updatedAt,
    );
  });

  // 按需展开：40/100 是候选池规模而非强制发送量；
  // 有具体查询时优先发送话题相关会话，仅保留极少近况保底槽位用于刚切换会话的短追问接续，
  // 避免把无关背景会话成批灌入主模型；仅在无查询词或显式泛延续且无词面命中时按预算展开近况。
  final List<_ScoredDigestRecord> selected;
  if (trimmedQuery.isEmpty) {
    final effectiveMaxOutput = (maxOutputCount ?? candidateCap).clamp(
      1,
      candidateCap,
    );
    selected = scored.take(effectiveMaxOutput).toList(growable: false);
  } else {
    final effectiveMaxOutput = (maxOutputCount ?? math.min(candidateCap, 16))
        .clamp(1, candidateCap);
    final hasAnyTopicMatch = scored.any((item) => item.topicScore >= 0.08);
    final int effectiveRecencyFloor;
    if (!includeLowLexicalRecency) {
      effectiveRecencyFloor = 0;
    } else if (expandRecencyWhenNoTopicMatch && !hasAnyTopicMatch) {
      effectiveRecencyFloor = effectiveMaxOutput;
    } else {
      final baseFloor = (recencyFloorCount ?? 2).clamp(0, effectiveMaxOutput);
      // 已有明确话题命中时收紧无关近况保底（最多保留 1 条最新会话防跨题指代），显著压低无关 Token。
      effectiveRecencyFloor = hasAnyTopicMatch
          ? math.min(baseFloor, 1)
          : baseFloor;
    }
    selected = <_ScoredDigestRecord>[];
    var nonTopicalAdded = 0;
    for (
      var i = 0;
      i < scored.length && selected.length < effectiveMaxOutput;
      i++
    ) {
      final item = scored[i];
      if (item.topicScore >= 0.08) {
        selected.add(item);
      } else if (nonTopicalAdded < effectiveRecencyFloor) {
        selected.add(item);
        nonTopicalAdded++;
      }
    }
  }
  return _applyDigestTokenBudget(selected, maxTokenBudget: maxTokenBudget);
}

// --- 授权候选加载与活跃分支辅助 ---

Future<Assistant?> _loadAssistant(
  AppDatabase db,
  String assistantId,
  Map<String, Assistant>? cache,
) async {
  if (cache != null && cache.containsKey(assistantId)) {
    return cache[assistantId];
  }
  final row = await (db.select(
    db.assistants,
  )..where((t) => t.id.equals(assistantId))).getSingleOrNull();
  if (row == null) return null;
  final assistant = assistantFromRow(row);
  cache?[assistantId] = assistant;
  return assistant;
}

Future<bool> _resolveCallerConversationPrivacy(
  AppDatabase db, {
  required String? currentAssistantId,
  required bool frozenConversationPrivacyEnabled,
  required Map<String, Assistant>? assistantCache,
}) async {
  if (frozenConversationPrivacyEnabled) return true;
  if (currentAssistantId == null) return false;
  final currentAssistant = await _loadAssistant(
    db,
    currentAssistantId,
    assistantCache,
  );
  return currentAssistant?.conversationPrivacyEnabled ?? false;
}

SimpleSelectStatement<$ConversationsTable, ConversationRow>
_buildAuthorizedCandidateQuery(
  AppDatabase db, {
  required String currentConversationId,
  required String? currentAssistantId,
  required String? currentProjectId,
  required bool effectiveAllowCrossAssistant,
  bool strictSameAssistantOnly = false,
  required DateTime? cutoff,
  required bool requireNonEmptyBranch,
}) {
  return db.select(db.conversations)
    ..where((t) {
      Expression<bool> expr = t.isTemporary.equals(false);
      if (currentConversationId.isNotEmpty) {
        expr = expr & t.id.equals(currentConversationId).not();
      }
      if (requireNonEmptyBranch) {
        expr = expr & t.currentMessageId.isNotNull();
      }
      if (cutoff != null) {
        expr = expr & t.updatedAt.isBiggerOrEqualValue(cutoff);
      }
      // 下推已删除私有助手隔离过滤，避免无权会话占用扫描批次。
      expr =
          expr &
          (t.assistantVisibilityRestricted.equals(false) |
              (currentAssistantId == null
                  ? const Constant(false)
                  : t.assistantId.equals(currentAssistantId)));
      if (currentProjectId == null) {
        expr = expr & t.projectId.isNull();
      } else {
        expr =
            expr &
            (t.projectId.equals(currentProjectId) | t.projectId.isNull());
      }
      if (strictSameAssistantOnly) {
        expr =
            expr &
            (currentAssistantId == null
                ? const Constant(false)
                : t.assistantId.equals(currentAssistantId));
      } else if (!effectiveAllowCrossAssistant) {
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

Future<List<Conversation>> _loadAuthorizedConversations(
  AppDatabase db, {
  required String currentConversationId,
  required String? currentAssistantId,
  required String? currentProjectId,
  required MemoryAccessScope accessScope,
  required bool allowCrossAssistant,
  bool currentConversationPrivacyEnabled = false,
  required bool requireCrossConversationSearch,
  required DateTime? cutoff,
  required Map<String, Assistant> assistantCache,
  int? maxAuthorized = 24,
  bool requireNonEmptyBranch = false,
}) async {
  final strictSameAssistantOnly = await _resolveCallerConversationPrivacy(
    db,
    currentAssistantId: currentAssistantId,
    frozenConversationPrivacyEnabled: currentConversationPrivacyEnabled,
    assistantCache: assistantCache,
  );
  final effectiveAllowCrossAssistant =
      !strictSameAssistantOnly &&
      allowCrossAssistant &&
      accessScope != MemoryAccessScope.assistantOnly;

  SimpleSelectStatement<$ConversationsTable, ConversationRow> buildQuery() =>
      _buildAuthorizedCandidateQuery(
        db,
        currentConversationId: currentConversationId,
        currentAssistantId: currentAssistantId,
        currentProjectId: currentProjectId,
        effectiveAllowCrossAssistant: effectiveAllowCrossAssistant,
        strictSameAssistantOnly: strictSameAssistantOnly,
        cutoff: cutoff,
        requireNonEmptyBranch: requireNonEmptyBranch,
      );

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
        allowCrossAssistant: allowCrossAssistant,
        currentConversationPrivacyEnabled: strictSameAssistantOnly,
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
        allowCrossAssistant: allowCrossAssistant,
        currentConversationPrivacyEnabled: strictSameAssistantOnly,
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

Future<bool> _hasVisibleActiveBranchMessage(
  AppDatabase db,
  Conversation conv,
) async {
  final branchRows = await loadActiveBranchRows(
    db,
    conversationId: conv.id,
    headMessageId: conv.currentMessageId,
    maxDepth: 64,
  );
  for (final row in branchRows.reversed) {
    if (row.wasTemporary) continue;
    if (row.status != MessageStatus.completed) continue;
    if (row.role != ChatRole.user && row.role != ChatRole.assistant) continue;
    if (_extractPlainText(row.partsJson, row.role).isNotEmpty) return true;
  }
  return false;
}

Future<({ChatMessage message, String text})?>
_latestVisibleMessageOnActiveBranch(
  AppDatabase db,
  Conversation conv, {
  required List<MemorySuppression> suppressions,
  required String? currentAssistantId,
  required String? currentProjectId,
}) async {
  final branchRows = await loadActiveBranchRows(
    db,
    conversationId: conv.id,
    headMessageId: conv.currentMessageId,
    maxDepth: 128,
  );
  for (final row in branchRows.reversed) {
    if (row.wasTemporary) continue;
    if (row.status != MessageStatus.completed) continue;
    if (row.role != ChatRole.user && row.role != ChatRole.assistant) continue;
    final msg = messageFromRow(row);
    final text = extractIndexableMessageText(
      role: msg.role,
      status: msg.status,
      parts: msg.parts,
    ).trim();
    if (text.isEmpty) continue;
    if (isContentSuppressed(
      text: text,
      sourceMessageIds: [msg.id],
      suppressions: suppressions,
      currentAssistantId: currentAssistantId,
      currentProjectId: currentProjectId,
      targetAssistantId: conv.assistantId,
      targetProjectId: conv.projectId,
    )) {
      continue;
    }
    return (message: msg, text: text);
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

// --- 相关性打分与按 Token 预算裁剪 ---

double _coarseConversationPriority({
  required Conversation conv,
  required String query,
  required bool sameProject,
  required DateTime now,
}) {
  var titleScore = 0.0;
  if (query.isNotEmpty) {
    titleScore = lexicalSemanticSimilarity(query, conv.title) * 0.65;
  }
  final ageHours = math.max(
    0.0,
    now.difference(conv.updatedAt).inMinutes / 60.0,
  );
  final recency = 0.10 + 0.30 * math.exp(-ageHours / 168.0);
  return titleScore + recency + (sameProject ? 0.15 : 0.0);
}

({double total, double topic}) _digestRelevanceBreakdown({
  required String query,
  required String title,
  required String summaryText,
  required bool sameProject,
  required bool hasCorrection,
  required DateTime updatedAt,
  required DateTime now,
  required bool includeLowLexicalRecency,
}) {
  var topicScore = 0.0;
  if (query.isNotEmpty) {
    final combined = '$title $summaryText';
    final sim = lexicalSemanticSimilarity(query, combined);
    final titleSim = lexicalSemanticSimilarity(query, title);
    final terms = extractNaturalQueryTerms(query);
    final lower = combined.toLowerCase();
    final hits = terms.where((t) => lower.contains(t.toLowerCase())).length;
    final coverage = terms.isEmpty ? 0.0 : hits / terms.length;
    topicScore = sim * 0.50 + titleSim * 0.25 + coverage * 0.40;
  }

  final ageHours = math.max(0.0, now.difference(updatedAt).inMinutes / 60.0);
  // 近期活跃时间衰减分（最高 0.38）：即使短追问字面得分为 0，也能按近况与同项目稳步接续；
  // 近期发生过更正（如先选 A 改选 B）的对话轻微加权，避免被旧会话挤掉。
  final recencyScore = 0.10 + 0.28 * math.exp(-ageHours / 168.0);
  final recentCorrectionBoost = hasCorrection && ageHours <= 48 ? 0.06 : 0.0;

  if (query.isEmpty) {
    return (
      total: recencyScore + recentCorrectionBoost + (sameProject ? 0.15 : 0.0),
      topic: 0.0,
    );
  }
  if (!includeLowLexicalRecency) {
    final projectBoost = sameProject && topicScore > 0.02 ? 0.15 : 0.0;
    final recencyTieBreak = topicScore > 0.0 ? recencyScore * 0.15 : 0.0;
    return (
      total: topicScore + projectBoost + recencyTieBreak,
      topic: topicScore,
    );
  }
  return (
    total:
        topicScore +
        recencyScore +
        recentCorrectionBoost +
        (sameProject ? 0.15 : 0.0),
    topic: topicScore,
  );
}

class _RenderedDigest {
  const _RenderedDigest({
    required this.summaryText,
    required this.summaryExcerpt,
    required this.tailVerbatimLines,
    required this.coveredUntilLabel,
    required this.usedSummary,
    required this.hasPostSummarySupplement,
  });

  final String summaryText;
  final String? summaryExcerpt;
  final List<String> tailVerbatimLines;
  final String? coveredUntilLabel;
  final bool usedSummary;
  final bool hasPostSummarySupplement;
}

class _ScoredDigestRecord {
  const _ScoredDigestRecord({
    required this.record,
    required this.rendered,
    required this.score,
    required this.topicScore,
    required this.sameProject,
  });

  final ConversationDigestRecord record;
  final _RenderedDigest rendered;
  final double score;
  final double topicScore;
  final bool sameProject;
}

/// 在给定单条字符预算内组装概览文本：
/// - 有摘要且后续存在更正时，置顶突出最新更正并标明覆盖早期摘要；
/// - 预算紧张时优先压缩旧摘要、保留最新更正与助手确认结果；
/// - 无摘要时按末尾向前优先保留最新用户原话与助手确认，并严格按时间正序呈现。
_RenderedDigest _renderDigestRecord(
  ConversationDigestRecord record, {
  int maxSummaryRunes = 280,
  int maxTailTotalRunes = 420,
  bool allowDropOldSummaryWhenTight = false,
}) {
  final hasSummary =
      record.usedSummary &&
      record.summaryExcerpt != null &&
      record.summaryExcerpt!.trim().isNotEmpty;

  final tailLines = _formatTailEntriesWithinBudget(
    record.tailEntries,
    maxTotalRunes: maxTailTotalRunes,
  );

  if (!hasSummary) {
    return _RenderedDigest(
      summaryText: tailLines.join(' / '),
      summaryExcerpt: null,
      tailVerbatimLines: tailLines,
      coveredUntilLabel: null,
      usedSummary: false,
      hasPostSummarySupplement: false,
    );
  }

  final compactSummary = maxSummaryRunes <= 0
      ? ''
      : extractStructuredSummaryExcerpt(
          record.summaryExcerpt!,
          maxRunes: maxSummaryRunes,
        );
  final coverageLabel = record.coveredUntilLabel;

  if (tailLines.isEmpty) {
    final text = compactSummary.isEmpty
        ? ''
        : (coverageLabel != null
              ? '[$coverageLabel] $compactSummary'
              : compactSummary);
    return _RenderedDigest(
      summaryText: text,
      summaryExcerpt: compactSummary.isEmpty ? null : compactSummary,
      tailVerbatimLines: const [],
      coveredUntilLabel: coverageLabel,
      usedSummary: compactSummary.isNotEmpty,
      hasPostSummarySupplement: false,
    );
  }

  if (allowDropOldSummaryWhenTight && compactSummary.isEmpty) {
    final prefix = record.hasCorrection ? '最新更正（覆盖早期摘要旧决定）：' : '';
    return _RenderedDigest(
      summaryText: '$prefix${tailLines.join(' / ')}',
      summaryExcerpt: null,
      tailVerbatimLines: tailLines,
      coveredUntilLabel: null,
      usedSummary: false,
      hasPostSummarySupplement: false,
    );
  }

  if (record.hasCorrection) {
    final label = coverageLabel ?? '早期摘要';
    final text = compactSummary.isEmpty
        ? '最新更正（覆盖早期摘要旧决定）：${tailLines.join(' / ')}'
        : '最新更正（覆盖早期摘要旧决定）：${tailLines.join(' / ')}；'
              '早期摘要（$label，以最新更正为准）：$compactSummary';
    return _RenderedDigest(
      summaryText: text,
      summaryExcerpt: compactSummary.isEmpty ? null : compactSummary,
      tailVerbatimLines: tailLines,
      coveredUntilLabel: coverageLabel,
      usedSummary: compactSummary.isNotEmpty,
      hasPostSummarySupplement: true,
    );
  }

  final summaryPrefix = coverageLabel != null
      ? '[$coverageLabel] $compactSummary'
      : compactSummary;
  final text = compactSummary.isEmpty
      ? tailLines.join(' / ')
      : '$summaryPrefix；后续补充：${tailLines.join(' / ')}';
  return _RenderedDigest(
    summaryText: text,
    summaryExcerpt: compactSummary.isEmpty ? null : compactSummary,
    tailVerbatimLines: tailLines,
    coveredUntilLabel: coverageLabel,
    usedSummary: compactSummary.isNotEmpty,
    hasPostSummarySupplement: compactSummary.isNotEmpty,
  );
}

/// 按字符预算从末尾向前选取尾消息并恢复时间正序（旧 → 新），
/// 优先确保最新 2 条（用户最新更正/原话 + 助手确认结果）获得充足字符份额且不被挤掉。
List<String> _formatTailEntriesWithinBudget(
  List<DigestTailEntry> entries, {
  required int maxTotalRunes,
}) {
  if (entries.isEmpty || maxTotalRunes <= 12) return const [];
  const minRunesPerLine = 32;
  const separatorRunes = 3; // ' / '

  // 从末尾向前决定保留哪些条目，优先保底最新 2 条及更正消息，再向前补充更早轮次。
  final maxByBudget = math.max(
    1,
    (maxTotalRunes + separatorRunes) ~/ (minRunesPerLine + separatorRunes),
  );
  final keepCount = math.min(entries.length, maxByBudget);

  final pickedIndices = <int>{};
  // 1. 始终优先纳入最新的条目（从末尾向前），确保末尾用户改选与助手确认全部保留。
  final guaranteedTail = math.min(2, keepCount);
  for (var i = entries.length - 1; i >= entries.length - guaranteedTail; i--) {
    pickedIndices.add(i);
  }
  // 2. 剩余名额优先纳入更正消息，再按时间从新到旧补齐。
  for (
    var i = entries.length - 1;
    i >= 0 && pickedIndices.length < keepCount;
    i--
  ) {
    if (entries[i].isCorrection) pickedIndices.add(i);
  }
  for (
    var i = entries.length - 1;
    i >= 0 && pickedIndices.length < keepCount;
    i--
  ) {
    pickedIndices.add(i);
  }

  final orderedIndices = pickedIndices.toList()..sort();
  final chosen = [for (final idx in orderedIndices) entries[idx]];

  // 为每条分配字符预算：最新 2 条与更正条目按权重 2，其余条目按权重 1。
  final totalSep = (chosen.length - 1) * separatorRunes;
  final available = math.max(16, maxTotalRunes - totalSep);
  final weights = <int>[
    for (var i = 0; i < chosen.length; i++)
      (i >= chosen.length - 2 || chosen[i].isCorrection) ? 2 : 1,
  ];

  final lines = <String>[];
  var remaining = available;
  for (var i = 0; i < chosen.length; i++) {
    final entry = chosen[i];
    final prefix = '${entry.speaker}：';
    final prefixRunes = prefix.runes.length;
    final remWeights = weights.sublist(i).fold<int>(0, (acc, w) => acc + w);
    final share = ((remaining * weights[i]) / math.max(1, remWeights)).floor();
    final maxLineRunes = math.max(prefixRunes + 8, math.min(remaining, share));
    final bodyCap = math.max(8, maxLineRunes - prefixRunes);
    final body = compactDigestLine(entry.text, bodyCap);
    final line = '$prefix$body';
    lines.add(line);
    remaining = math.max(0, remaining - line.runes.length);
  }
  return lines;
}

/// 按总 [maxTokenBudget] 裁剪概览集合：低预算时优先压缩低相关会话和旧摘要，保留最近会话的最新更正与结果。
List<RecentConversationDigest> _applyDigestTokenBudget(
  List<_ScoredDigestRecord> items, {
  required int maxTokenBudget,
}) {
  if (items.isEmpty || maxTokenBudget <= 0) return const [];

  int estimateItemTokens(Conversation conv, String summaryText) =>
      ContextBudget.estimateText(conv.title) +
      ContextBudget.estimateText(summaryText) +
      16;

  final fullTotal = items.fold<int>(
    0,
    (acc, item) =>
        acc +
        estimateItemTokens(item.record.conversation, item.rendered.summaryText),
  );
  if (fullTotal <= maxTokenBudget) {
    return [
      for (final item in items)
        _toPublicDigest(item.record, item.rendered, item.score),
    ];
  }

  // 预算紧张：按排名加权分配单会话目标预算（高相关/更近会话权重更高，低相关与旧摘要先压缩）。
  final weights = <int>[
    for (var i = 0; i < items.length; i++) i == 0 ? 3 : (i <= 2 ? 2 : 1),
  ];
  final weightSum = weights.fold<int>(0, (acc, w) => acc + w);

  final result = <RecentConversationDigest>[];
  var usedTokens = 0;

  for (var i = 0; i < items.length; i++) {
    final item = items[i];
    final remainingBudget = maxTokenBudget - usedTokens;
    if (remainingBudget < 32 && result.isNotEmpty) break;

    final headerTokens =
        ContextBudget.estimateText(item.record.conversation.title) + 16;
    final weightedTarget = ((maxTokenBudget * weights[i]) / weightSum).floor();
    final itemTokenCap = math.min(
      remainingBudget,
      math.max(48, weightedTarget),
    );
    final bodyTokenCap = math.max(16, itemTokenCap - headerTokens);

    final compact = _fitRecordToTokenCap(item.record, bodyTokenCap);
    if (compact.summaryText.isEmpty) continue;
    final actualTokens = estimateItemTokens(
      item.record.conversation,
      compact.summaryText,
    );
    if (usedTokens + actualTokens > maxTokenBudget && result.isNotEmpty) {
      // 尝试按剩余精确预算再压一次，容纳不下则停止追加更低相关会话。
      final tightBodyCap = remainingBudget - headerTokens;
      if (tightBodyCap < 18) break;
      final tight = _fitRecordToTokenCap(item.record, tightBodyCap);
      if (tight.summaryText.isEmpty) break;
      final tightTokens = estimateItemTokens(
        item.record.conversation,
        tight.summaryText,
      );
      if (usedTokens + tightTokens > maxTokenBudget) break;
      result.add(_toPublicDigest(item.record, tight, item.score));
      usedTokens += tightTokens;
      break;
    }
    result.add(_toPublicDigest(item.record, compact, item.score));
    usedTokens += actualTokens;
  }

  return result;
}

_RenderedDigest _fitRecordToTokenCap(
  ConversationDigestRecord record,
  int bodyTokenCap,
) {
  // CJK 文本约 1.15 Token/字，ASCII 约 0.4 Token/字；从略宽估算起步，超限时迭代收敛。
  var totalRuneBudget = math.max(24, (bodyTokenCap * 0.95).floor());
  for (var attempt = 0; attempt < 5; attempt++) {
    final _RenderedDigest candidate;
    if (record.usedSummary && record.tailEntries.isNotEmpty) {
      // 同时存在摘要与后续原话：优先保护最新更正与后续原话，先压旧摘要。
      final tailShare = record.hasCorrection
          ? (totalRuneBudget * 0.70).floor()
          : (totalRuneBudget * 0.55).floor();
      final summaryShare = math.max(0, totalRuneBudget - tailShare - 16);
      candidate = _renderDigestRecord(
        record,
        maxSummaryRunes: summaryShare < 28 ? 0 : summaryShare,
        maxTailTotalRunes: math.max(24, tailShare),
        allowDropOldSummaryWhenTight: true,
      );
    } else if (record.usedSummary) {
      candidate = _renderDigestRecord(
        record,
        maxSummaryRunes: math.max(24, totalRuneBudget - 12),
        maxTailTotalRunes: 0,
      );
    } else {
      candidate = _renderDigestRecord(
        record,
        maxSummaryRunes: 0,
        maxTailTotalRunes: math.max(24, totalRuneBudget),
      );
    }
    if (ContextBudget.estimateText(candidate.summaryText) <= bodyTokenCap) {
      return candidate;
    }
    totalRuneBudget = math.max(16, (totalRuneBudget * 0.72).floor());
  }
  return _renderDigestRecord(
    record,
    maxSummaryRunes: record.tailEntries.isNotEmpty ? 0 : totalRuneBudget,
    maxTailTotalRunes: totalRuneBudget,
    allowDropOldSummaryWhenTight: true,
  );
}

RecentConversationDigest _toPublicDigest(
  ConversationDigestRecord record,
  _RenderedDigest rendered,
  double score,
) => RecentConversationDigest(
  conversation: record.conversation,
  summaryText: rendered.summaryText,
  messageCount: record.messageCount,
  updatedAt: record.conversation.updatedAt,
  matchedScore: score,
  summaryExcerpt: rendered.summaryExcerpt,
  tailVerbatimLines: rendered.tailVerbatimLines,
  coveredUntilLabel: rendered.coveredUntilLabel,
  anchorMessageId: record.anchorMessageId,
  usedSummary: rendered.usedSummary,
  usedCache: record.usedCache,
  hasPostSummarySupplement: rendered.hasPostSummarySupplement,
);
