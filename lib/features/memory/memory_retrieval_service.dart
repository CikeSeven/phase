import 'dart:math' as math;

import 'package:drift/drift.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../data/datasources/local/conversation_search_fts.dart';
import '../../data/datasources/local/memory_search_fts.dart';
import '../../data/models/memory_entry.dart';
import '../../data/models/memory_vector_codec.dart';
import '../../data/models/personalization.dart';
import '../../data/repositories/memory_governance.dart';
import '../../data/repositories/memory_repository.dart';
import 'memory_embedding_service.dart';

export 'memory_embedding_service.dart'
    show MemoryVectorFallbackReason, RetrievalExecutionIntent;

part 'memory_retrieval_service.g.dart';

/// 实际参与本次长期记忆相关性打分的检索路径（仅实际有同空间有效向量参与余弦打分才可标为混合）。
enum MemoryRetrievalScoringPath { hybridVectorFts, ftsAndLexical }

/// 被过滤或未入选本次检索的候选记忆诊断记录（不含原文，绝不暴露未授权条目正文）。
class MemoryFilteredCandidate {
  const MemoryFilteredCandidate({
    required this.id,
    required this.scopeType,
    this.ownerId,
    required this.score,
    required this.reasonCode,
    required this.reason,
    this.authorized = true,
  });

  final String id;
  final MemoryScopeType scopeType;
  final String? ownerId;
  final double score;

  /// `'belowThreshold' | 'suppressed' | 'scopeMismatch' | 'expired' | 'disabled'`
  final String reasonCode;
  final String reason;
  final bool authorized;
}

/// 统一长期记忆检索结果：同时服务于主动上下文注入、`read_memory` 工具与调试面板诊断。
class MemoryRetrievalResult {
  const MemoryRetrievalResult({
    required this.hits,
    required this.scoringPath,
    required this.vectorFallbackReason,
    this.filtered = const [],
    this.vectorLatencyMs,
    this.usedVectorCache = false,
    this.activeEmbeddingModelKey,
  });

  final List<ScoredMemoryHit> hits;
  final MemoryRetrievalScoringPath scoringPath;
  final MemoryVectorFallbackReason vectorFallbackReason;
  final List<MemoryFilteredCandidate> filtered;
  final int? vectorLatencyMs;
  final bool usedVectorCache;
  final String? activeEmbeddingModelKey;
}

/// 统一长期记忆检索服务：权限与遗忘抑制优先过滤，并行执行本地 FTS5/词元与受控同空间向量检索。
///
/// 职责边界：
/// - 输入：原始本地查询、剥离环境/项目提示后的最小远端查询、作用域、生效策略、全局设置与执行意图；
/// - 输出：[MemoryRetrievalResult]（含排序命中、真实评分路径、降级原因、向量耗时、缓存标记与脱敏过滤候选）；
/// - 副作用：仅在 `actualSend` / `toolCall` 且通过向量服务全部授权与同空间预检查时委托 [embeddingService] 发起远端查询；
///   `preview` / `measureOnly` 严格只读，零出站、零写库。
class MemoryRetrievalService {
  const MemoryRetrievalService({required this.memories, this.embeddingService});

  final MemoryRepository memories;
  final MemoryEmbeddingService? embeddingService;

  static const Duration defaultActualSendVectorTimeout = Duration(
    milliseconds: 450,
  );
  static const Duration defaultToolCallVectorTimeout = Duration(
    milliseconds: 2500,
  );
  static const double pureSemanticMatchThreshold = 0.45;
  static const int _maxTrackedBelowThreshold = 128;

  Future<MemoryRetrievalResult> search({
    required String query,
    String? minimalVectorQuery,
    required MemoryAccessScope scope,
    required EffectiveContextPolicy policy,
    required GlobalPersonalizationSettings globalSettings,
    String? assistantId,
    String? projectId,
    MemoryCategory? category,
    int maxCharacters = 4000,
    int maxResults = 20,
    double minScore = 0.0,
    RetrievalExecutionIntent intent = RetrievalExecutionIntent.actualSend,
    Duration? vectorTimeout,
    DateTime? now,
  }) async {
    final current = now ?? DateTime.now();
    final effectiveScope = MemoryAccessScope.restrict(
      scope,
      policy.memoryReadScope,
    );
    final vectorDisabledBySetting =
        !policy.personalizationEnabled ||
        policy.isTemporarySession ||
        !policy.semanticHybridEnabled ||
        !globalSettings.personalizationEnabled ||
        !globalSettings.memoryEnabled ||
        !globalSettings.semanticHybridEnabled;

    if (!policy.personalizationEnabled ||
        policy.isTemporarySession ||
        !policy.canReadMemory ||
        effectiveScope == MemoryAccessScope.none ||
        maxCharacters <= 0 ||
        maxResults <= 0) {
      return MemoryRetrievalResult(
        hits: const [],
        scoringPath: MemoryRetrievalScoringPath.ftsAndLexical,
        vectorFallbackReason: vectorDisabledBySetting
            ? MemoryVectorFallbackReason.disabledBySetting
            : (embeddingService == null
                  ? MemoryVectorFallbackReason.unconfigured
                  : MemoryVectorFallbackReason.unauthorized),
      );
    }

    // 1. 权限优先加载：仅读取当前授权作用域内的启用条目，随后剥离已过期条目与命中遗忘抑制的条目。
    final authorizedWithExpired = await memories.listAuthorized(
      scope: effectiveScope,
      assistantId: assistantId,
      projectId: projectId,
      category: category,
      includeExpired: true,
      now: current,
    );

    final filtered = <MemoryFilteredCandidate>[];
    final activeEntries = <MemoryEntry>[];
    for (final entry in authorizedWithExpired) {
      if (entry.isExpiredAt(current)) {
        filtered.add(
          MemoryFilteredCandidate(
            id: entry.id,
            scopeType: entry.scopeType,
            ownerId: entry.ownerId,
            score: 0.0,
            reasonCode: 'expired',
            reason: '记忆已超过有效期',
            authorized: true,
          ),
        );
        continue;
      }
      activeEntries.add(entry);
    }

    final suppressions = activeEntries.isEmpty
        ? const <MemorySuppression>[]
        : await memories.listSuppressions();
    final eligibleEntries = <MemoryEntry>[];
    for (final entry in activeEntries) {
      final matchedSuppression = _matchSuppressionForEntry(entry, suppressions);
      if (matchedSuppression != null) {
        filtered.add(
          MemoryFilteredCandidate(
            id: entry.id,
            scopeType: entry.scopeType,
            ownerId: entry.ownerId,
            score: 0.0,
            reasonCode: 'suppressed',
            reason: '命中遗忘抑制记录（${matchedSuppression.topicLabel}）',
            authorized: true,
          ),
        );
        continue;
      }
      eligibleEntries.add(entry);
    }

    if (eligibleEntries.isEmpty) {
      return MemoryRetrievalResult(
        hits: const [],
        scoringPath: MemoryRetrievalScoringPath.ftsAndLexical,
        vectorFallbackReason: vectorDisabledBySetting
            ? MemoryVectorFallbackReason.disabledBySetting
            : (embeddingService == null
                  ? MemoryVectorFallbackReason.unconfigured
                  : MemoryVectorFallbackReason.noIndexedEntries),
        filtered: List.unmodifiable(filtered),
      );
    }

    final localQuery = query.trim();
    if (localQuery.isEmpty) {
      eligibleEntries.sort(_compareDefaultOrder);
      final picked = <ScoredMemoryHit>[];
      var used = 0;
      for (final entry in eligibleEntries) {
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
      return MemoryRetrievalResult(
        hits: picked,
        scoringPath: MemoryRetrievalScoringPath.ftsAndLexical,
        vectorFallbackReason: vectorDisabledBySetting
            ? MemoryVectorFallbackReason.disabledBySetting
            : (embeddingService == null
                  ? MemoryVectorFallbackReason.unconfigured
                  : MemoryVectorFallbackReason.none),
        filtered: List.unmodifiable(filtered),
      );
    }

    final naturalTerms = extractNaturalQueryTerms(localQuery);
    final lowerTerms =
        (naturalTerms.isNotEmpty
                ? naturalTerms
                : extractSearchHighlightTerms(localQuery))
            .map((t) => t.toLowerCase())
            .toList(growable: false);
    final authorizedIds = {for (final e in eligibleEntries) e.id};

    // 2. 并行执行本地 FTS5 索引检索与获准的向量查询分支（远端只发送剥离提示后的最小查询文本）。
    final vectorQuery = (minimalVectorQuery ?? localQuery).trim();
    final effectiveScopes = _effectiveReadScopes(
      scope: effectiveScope,
      assistantId: assistantId,
      projectId: projectId,
    );
    final effectiveTimeout =
        vectorTimeout ??
        (intent == RetrievalExecutionIntent.toolCall
            ? defaultToolCallVectorTimeout
            : defaultActualSendVectorTimeout);

    final ftsFuture = _queryFtsRanks(localQuery, naturalTerms, authorizedIds);
    final Future<QueryEmbeddingResult> vectorFuture;
    if (vectorDisabledBySetting) {
      vectorFuture = Future.value(
        const QueryEmbeddingResult(
          fallbackReason: MemoryVectorFallbackReason.disabledBySetting,
        ),
      );
    } else if (embeddingService == null) {
      vectorFuture = Future.value(
        const QueryEmbeddingResult(
          fallbackReason: MemoryVectorFallbackReason.unconfigured,
        ),
      );
    } else if (vectorQuery.isEmpty) {
      vectorFuture = Future.value(
        const QueryEmbeddingResult(
          fallbackReason: MemoryVectorFallbackReason.disabledBySetting,
        ),
      );
    } else {
      vectorFuture = embeddingService!
          .embedQueryForSearch(
            minimalQuery: vectorQuery,
            policy: policy,
            globalSettings: globalSettings,
            authorizedScopes: effectiveScopes,
            accessScope: effectiveScope,
            assistantId: assistantId,
            projectId: projectId,
            candidateEntries: eligibleEntries,
            intent: intent,
            timeout: effectiveTimeout,
            now: current,
          )
          .catchError(
            (_) => const QueryEmbeddingResult(
              fallbackReason: MemoryVectorFallbackReason.requestFailed,
            ),
          );
    }

    final (ftsRanks, vectorResult) = await (ftsFuture, vectorFuture).wait;

    final queryVec = vectorResult.isUsable ? vectorResult.vector : null;
    final activeModelKey = vectorResult.modelKey;
    final expectedDim = vectorResult.dimension ?? queryVec?.length;
    final canScoreVector =
        queryVec != null &&
        activeModelKey != null &&
        activeModelKey.isNotEmpty &&
        expectedDim != null &&
        expectedDim > 0 &&
        isValidDenseVector(queryVec, expectedDim: expectedDim);

    // 3. 统一打分：结合 FTS5 BM25、自然词元覆盖、二元词元相似度与严格同空间余弦相似度。
    final lowerFull = localQuery.toLowerCase();
    final scored = <ScoredMemoryHit>[];
    final belowThreshold = <MemoryFilteredCandidate>[];
    var vectorScoredCount = 0;

    for (final entry in eligibleEntries) {
      final ftsRank = ftsRanks[entry.id];
      final ftsScore = ftsRank == null
          ? 0.0
          : 1.0 / (1.0 + _bm25Penalty(ftsRank));
      final searchable = entry.topic.trim().isEmpty
          ? entry.content
          : '${entry.topic} ${entry.content}';
      final lexical = lexicalSemanticSimilarity(localQuery, searchable);
      final lowerContent = searchable.toLowerCase();
      final exactContains = lowerContent.contains(lowerFull);
      final termHits = lowerTerms.isEmpty
          ? 0
          : lowerTerms.where((t) => lowerContent.contains(t)).length;
      final termCoverage = lowerTerms.isEmpty
          ? 0.0
          : termHits / lowerTerms.length;

      final double? semantic;
      if (canScoreVector &&
          entry.hasValidEmbeddingFor(
            modelKey: activeModelKey,
            dim: expectedDim,
          )) {
        semantic = validatedCosineSimilarity(queryVec, entry.embedding);
        if (semantic != null) vectorScoredCount++;
      } else {
        semantic = null;
      }

      // 纯语义命中（无共同关键词）只要同空间余弦达到阈值也可进入候选。
      final matched =
          ftsRank != null ||
          exactContains ||
          termHits > 0 ||
          lexical >= 0.18 ||
          (semantic != null && semantic >= pureSemanticMatchThreshold);

      final positiveSemantic = semantic != null && semantic > 0
          ? semantic
          : 0.0;
      final baseScore = math.max(
        ftsScore * 0.65 +
            termCoverage * 0.20 +
            lexical * 0.20 +
            positiveSemantic * 0.25,
        (exactContains ? 0.72 : 0.0) +
            termCoverage * 0.35 +
            lexical * 0.30 +
            positiveSemantic * 0.65,
      );
      final ageDays = current.difference(entry.updatedAt).inDays.abs();
      final recencyBoost = 0.05 * math.exp(-ageDays / 60.0);
      final pinBoost = entry.pinned ? 0.12 : 0.0;
      final confirmedBoost = entry.isUserConfirmed ? 0.06 : 0.0;
      final totalScore = baseScore + recencyBoost + pinBoost + confirmedBoost;

      if (!matched) {
        belowThreshold.add(
          MemoryFilteredCandidate(
            id: entry.id,
            scopeType: entry.scopeType,
            ownerId: entry.ownerId,
            score: baseScore,
            reasonCode: 'belowThreshold',
            reason: '与当前查询词元及语义相关度不足',
            authorized: true,
          ),
        );
        continue;
      }

      if (totalScore < minScore) {
        belowThreshold.add(
          MemoryFilteredCandidate(
            id: entry.id,
            scopeType: entry.scopeType,
            ownerId: entry.ownerId,
            score: totalScore,
            reasonCode: 'belowThreshold',
            reason:
                '综合相关度（${totalScore.toStringAsFixed(2)}）低于门槛（${minScore.toStringAsFixed(2)}）',
            authorized: true,
          ),
        );
        continue;
      }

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

    final picked = <ScoredMemoryHit>[];
    var used = 0;
    for (final hit in scored) {
      final size = memoryText(hit.entry).length;
      if (used + size > maxCharacters) continue;
      picked.add(hit);
      used += size;
      if (picked.length >= maxResults) break;
    }

    belowThreshold.sort((a, b) => b.score.compareTo(a.score));
    filtered.addAll(belowThreshold.take(_maxTrackedBelowThreshold));

    // 仅当本次确实有至少一条同空间有效向量参与了余弦打分，才标记 hybridVectorFts。
    final usedHybrid = vectorScoredCount > 0;
    final scoringPath = usedHybrid
        ? MemoryRetrievalScoringPath.hybridVectorFts
        : MemoryRetrievalScoringPath.ftsAndLexical;
    final fallbackReason = usedHybrid
        ? MemoryVectorFallbackReason.none
        : (canScoreVector
              ? MemoryVectorFallbackReason.noIndexedEntries
              : vectorResult.fallbackReason);

    return MemoryRetrievalResult(
      hits: picked,
      scoringPath: scoringPath,
      vectorFallbackReason: fallbackReason,
      filtered: List.unmodifiable(filtered),
      vectorLatencyMs: vectorResult.latencyMs,
      usedVectorCache: usedHybrid && vectorResult.fromCache,
      activeEmbeddingModelKey: activeModelKey,
    );
  }

  Future<Map<String, double>> _queryFtsRanks(
    String rawQuery,
    List<String> naturalTerms,
    Set<String> authorizedIds,
  ) async {
    if (authorizedIds.isEmpty) return const {};
    final ranks = <String, double>{};

    Future<void> run(String? matchExpr, {required double penaltyOffset}) async {
      if (matchExpr == null || matchExpr.isEmpty) return;
      try {
        final rows = await memories.db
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
        // 特殊标点或极端表达式导致 FTS 语法失败时降级到词元/向量评分，不阻断检索。
      }
    }

    await run(buildFtsMatchQuery(rawQuery), penaltyOffset: 0.0);
    if (ranks.length < 6) {
      await run(_buildNaturalTermsFtsQuery(naturalTerms), penaltyOffset: 0.6);
    }
    if (ranks.length < 6) {
      await run(buildRelaxedFtsMatchQuery(rawQuery), penaltyOffset: 0.9);
    }
    return ranks;
  }

  static String? _buildNaturalTermsFtsQuery(
    List<String> naturalTerms, {
    int maxClauses = 16,
  }) {
    if (naturalTerms.isEmpty) return null;
    final clauses = <String>[];
    final seen = <String>{};
    for (final term in naturalTerms) {
      if (clauses.length >= maxClauses) break;
      final normalized = normalizeTextForFts(term);
      if (normalized.isEmpty) continue;
      final escaped = normalized.replaceAll('"', '""');
      final clause = normalized.contains(' ') ? '"$escaped"' : '"$escaped"*';
      if (seen.add(clause)) {
        clauses.add(clause);
      }
    }
    return clauses.isEmpty ? null : clauses.join(' OR ');
  }

  static MemorySuppression? _matchSuppressionForEntry(
    MemoryEntry entry,
    List<MemorySuppression> suppressions,
  ) {
    if (suppressions.isEmpty) return null;
    final entryOwner = entry.scopeType == MemoryScopeType.global
        ? null
        : entry.ownerId;
    final entryFingerprint = suppressionFingerprintFor(entry.content);
    final entryTokens = extractSemanticTokens(entry.content);
    final entrySourceMsgIds = {
      for (final s in entry.effectiveSources)
        if (s.messageId != null && s.messageId!.trim().isNotEmpty)
          s.messageId!.trim(),
    };

    for (final item in suppressions) {
      final scopeMatches =
          item.scopeType == MemoryScopeType.global ||
          (item.scopeType == entry.scopeType && item.ownerId == entryOwner);
      if (!scopeMatches) continue;
      if (item.fingerprint == entryFingerprint) return item;
      final overlap = _tokenOverlap(entryTokens, item.keywords.toSet());
      final hasSourceOverlap =
          entrySourceMsgIds.isNotEmpty &&
          item.sourceMessageIds.any(entrySourceMsgIds.contains);
      if (hasSourceOverlap && (overlap >= 0.25 || item.keywords.isEmpty)) {
        return item;
      }
      if (overlap >= 0.55) {
        return item;
      }
    }
    return null;
  }

  static double _tokenOverlap(Set<String> a, Set<String> b) {
    if (a.isEmpty || b.isEmpty) return 0.0;
    var common = 0;
    for (final t in a) {
      if (b.contains(t)) common++;
    }
    final denom = a.length < b.length ? a.length : b.length;
    return denom == 0 ? 0.0 : common / denom;
  }

  static Set<MemoryScopeType> _effectiveReadScopes({
    required MemoryAccessScope scope,
    required String? assistantId,
    required String? projectId,
  }) => {
    if (scope.allowsGlobal) MemoryScopeType.global,
    if (scope.allowsAssistant &&
        assistantId != null &&
        assistantId.trim().isNotEmpty)
      MemoryScopeType.assistant,
    if (scope.allowsProject && projectId != null && projectId.trim().isNotEmpty)
      MemoryScopeType.project,
  };

  static double _bm25Penalty(double bm25Rank) {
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
}

@Riverpod(keepAlive: true, dependencies: [memoryEmbeddingService])
Future<MemoryRetrievalService> memoryRetrievalService(Ref ref) async =>
    MemoryRetrievalService(
      memories: await ref.watch(memoryRepositoryProvider.future),
      embeddingService: await ref.watch(memoryEmbeddingServiceProvider.future),
    );
