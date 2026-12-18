import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../../data/models/assistant.dart';
import '../../../../data/models/chat_message.dart';
import '../../../../data/models/chat_request.dart';
import '../../../../data/models/conversation_mode.dart';
import '../../../../data/models/personalization.dart';
import '../../../../data/models/workspace.dart';
import '../../../memory/memory_retrieval_service.dart';
import '../context_builder.dart';
import 'context_awareness_models.dart';
import 'context_query_builder.dart';
import 'context_sources.dart';
import 'memory_disambiguator.dart';

part 'context_orchestrator.g.dart';

/// 主动上下文编排器：权限先过滤 → 并发有超时采集 → 统一消歧去重 → 动态预算分桶与借用 → 版本化临时快照装配。
///
/// 职责边界：
/// - 输入：冻结授权策略、全局配置、助手、项目、当前用户输入、近期消息、执行意图及有效窗口与剩余空间；
/// - 输出：[ContextAssemblySnapshot]（稳定前缀 + 单条临时动态快照 + 脱敏诊断记录）；
/// - 副作用：仅按 [RetrievalExecutionIntent] 只读调用各 [ContextSource]，单来源超时或异常时降级回退，不阻塞主聊天。
class ContextOrchestrator {
  const ContextOrchestrator({
    required this.sources,
    this.sourceTimeout = const Duration(milliseconds: 600),
  });

  final List<ContextSource> sources;
  final Duration sourceTimeout;

  Future<ContextAssemblySnapshot> assemble({
    required String conversationId,
    required EffectiveContextPolicy policy,
    required GlobalPersonalizationSettings globalSettings,
    required String currentInput,
    required int effectiveInputWindow,
    required int availableRemainingTokens,
    Assistant? assistant,
    String? projectId,
    String? projectName,
    WorkspaceSnapshot? workspace,
    List<ChatMessage> recentMessages = const [],
    ConversationMode conversationMode = ConversationMode.agent,
    RetrievalExecutionIntent executionIntent =
        RetrievalExecutionIntent.actualSend,
    String? precomputedStablePrompt,
    String fallbackSystemPrompt = '',
    DateTime? now,
  }) async {
    final stopwatch = Stopwatch()..start();
    final current = now ?? DateTime.now();
    final isReadOnlyIntent =
        executionIntent == RetrievalExecutionIntent.preview ||
        executionIntent == RetrievalExecutionIntent.measureOnly;

    final stableSystemPrompt =
        precomputedStablePrompt ??
        buildStablePersonalizationPrefix(
          assistant: assistant,
          globalSettings: globalSettings,
          policy: policy,
          conversationMode: conversationMode,
          fallbackSystemPrompt: fallbackSystemPrompt,
        );

    final queryPlan = buildContextQueryPlan(
      currentInput: currentInput,
      recentMessages: recentMessages,
      projectName: projectName,
    );

    final totalBudget = policy.budgetConfig.resolveBudget(
      effectiveInputWindow: effectiveInputWindow,
      availableRemainingTokens: availableRemainingTokens,
      assistantOverrideTokens: policy.assistantBudgetOverrideTokens,
    );

    if (totalBudget <= 0) {
      stopwatch.stop();
      return ContextAssemblySnapshot(
        stableSystemPrompt: stableSystemPrompt,
        diagnostics: ContextAssemblyDiagnostics(
          assembledAt: current,
          snapshotVersion: 'empty',
          authorizationFingerprint: policy.authorizationFingerprint,
          isTemporarySession: policy.isTemporarySession,
          personalizationEnabled: policy.personalizationEnabled,
          isOrdinaryQa: queryPlan.isOrdinaryQa,
          isSelfInfoQuery: queryPlan.isSelfInfoQuery,
          isPureChitChat: queryPlan.isPureChitChat,
          explicitRecallCue: queryPlan.explicitRecallCue,
          executionIntent: executionIntent.name,
          isLocalEstimate: isReadOnlyIntent,
          budget: ContextBudgetAllocation(
            effectiveInputWindow: effectiveInputWindow,
            availableRemainingTokens: availableRemainingTokens,
            totalBudgetTokens: 0,
            usedTokens: 0,
            bucketBudgets: const {},
            bucketUsed: const {},
            borrowedTokens: 0,
          ),
          traces: const [],
          sourceErrors: const {},
          durationMs: stopwatch.elapsedMilliseconds,
        ),
      );
    }

    final useAutoSoftCaps =
        policy.budgetConfig.autoBudget &&
        policy.assistantBudgetOverrideTokens == null;
    final bucketBudgets = _computeBucketBudgets(
      totalBudget,
      policy.budgetConfig,
      useAutoSoftCaps: useAutoSoftCaps,
    );

    // 超时截止点必须基于真实系统时钟，以便各来源的内部向量等待预算与外层 `.timeout` 精确对齐。
    final deadline = DateTime.now().add(sourceTimeout);
    final gatherRequest = ContextGatherRequest(
      conversationId: conversationId,
      policy: policy,
      globalSettings: globalSettings,
      assistant: assistant,
      projectId: projectId,
      projectName: projectName,
      workspace: workspace,
      recentMessages: recentMessages,
      queryText: queryPlan.queryText,
      retrievalQuery: queryPlan.retrievalQuery,
      minimalUserQuery: queryPlan.minimalUserQuery,
      entities: queryPlan.entities,
      isOrdinaryQa: queryPlan.isOrdinaryQa,
      isSelfInfoQuery: queryPlan.isSelfInfoQuery,
      isPureChitChat: queryPlan.isPureChitChat,
      explicitRecallCue: queryPlan.explicitRecallCue,
      hasTopicShift: queryPlan.hasTopicShift,
      mentionsEnvironment: queryPlan.mentionsEnvironment,
      executionIntent: executionIntent,
      bucketBudgets: bucketBudgets,
      deadline: deadline,
      now: current,
    );

    // 1. 权限优先过滤（未启用来源只记策略原因绝不读库）+ 并发限时采集，单来源超时或出错不影响其他来源和主聊天。
    final rawCandidates = <ContextCandidate>[];
    final earlyTraces = <ContextTraceItem>[];
    final sourceErrors = <ContextSourceKind, String>{};
    String? retrievalPath;
    String? vectorFallbackReason;
    var cacheHits = 0;
    var isLocalEstimate = isReadOnlyIntent;

    final futures = <Future<void>>[];
    for (final source in sources) {
      if (!source.isEnabled(policy)) {
        earlyTraces.add(
          ContextTraceItem(
            candidateId: 'source:${source.kind.name}',
            sourceKind: source.kind,
            bucket: _bucketForSource(source.kind),
            title: source.kind.label,
            version: 'disabled',
            estimatedTokens: 0,
            relevance: 0.0,
            selected: false,
            status: ContextTraceStatus.disabled,
            reason: _disabledReason(source.kind, policy),
          ),
        );
        continue;
      }
      futures.add(() async {
        try {
          final result = await source
              .gatherDetailed(gatherRequest)
              .timeout(sourceTimeout);
          rawCandidates.addAll(result.candidates);
          earlyTraces.addAll(result.earlyTraces);
          cacheHits += result.cacheHits;
          if (result.isLocalEstimate) isLocalEstimate = true;
          if (result.retrievalPath != null) {
            retrievalPath = result.retrievalPath;
          }
          if (result.vectorFallbackReason != null) {
            vectorFallbackReason = result.vectorFallbackReason;
          }
        } on TimeoutException {
          sourceErrors[source.kind] = '检索超时已跳过';
          earlyTraces.add(
            ContextTraceItem(
              candidateId: 'source:${source.kind.name}:timeout',
              sourceKind: source.kind,
              bucket: _bucketForSource(source.kind),
              title: source.kind.label,
              version: 'timeout',
              estimatedTokens: 0,
              relevance: 0.0,
              selected: false,
              status: ContextTraceStatus.timeout,
              reason: '来源采集超时（>${sourceTimeout.inMilliseconds}ms），已跳过',
            ),
          );
        } on Object catch (error) {
          sourceErrors[source.kind] = '检索降级（${error.runtimeType}）';
          earlyTraces.add(
            ContextTraceItem(
              candidateId: 'source:${source.kind.name}:error',
              sourceKind: source.kind,
              bucket: _bucketForSource(source.kind),
              title: source.kind.label,
              version: 'error',
              estimatedTokens: 0,
              relevance: 0.0,
              selected: false,
              status: ContextTraceStatus.disabled,
              reason: '来源采集异常已降级（${error.runtimeType}）',
            ),
          );
        }
      }());
    }
    await Future.wait(futures);

    // 2. 排序与统一去重/消歧（同 ID/完全等价去重 + 同适用范围单值冲突裁决，保留不同条件偏好共存）。
    rawCandidates.sort(_compareCandidates);
    final disambiguated = MemoryDisambiguator.disambiguateCandidates(
      rawCandidates,
    );
    final deduped = [...disambiguated.kept]..sort(_compareCandidates);
    final skippedTraces = <ContextTraceItem>[...disambiguated.droppedTraces];

    // 3. 动态预算分桶与跨层来源 ID 去重：
    // 先决策核心信息与个人摘要（profileAndSummary），再处理详细记忆等其他桶；
    // 已被完整入选的核心信息或摘要覆盖的记忆 ID 直接去重，若摘要超预算未入选或被截断则允许详细记忆补位。
    final bucketUsed = {for (final b in ContextBudgetBucket.values) b: 0};
    final selected = <ContextCandidate>[];
    final overflow = <ContextCandidate>[];
    final selectedTraces = <ContextTraceItem>[];
    final coveredMemoryWinners = <String, String>{};

    var totalUsed = 0;

    void registerCoveredSources(
      ContextCandidate candidate, {
      required bool truncated,
    }) {
      if (truncated) return;
      if (candidate.sourceKind != ContextSourceKind.userProfileAndSummary &&
          candidate.sourceKind != ContextSourceKind.longTermMemory) {
        return;
      }
      for (final sourceId in candidate.effectiveSourceEntryIds) {
        coveredMemoryWinners.putIfAbsent(sourceId, () => candidate.id);
      }
    }

    String? findCrossLayerWinner(ContextCandidate candidate) {
      if (candidate.sourceKind != ContextSourceKind.longTermMemory) return null;
      final entryId = candidate.memoryEntryId;
      if (entryId == null || entryId.isEmpty) return null;
      return coveredMemoryWinners[entryId];
    }

    final orderedForBucketing = <ContextCandidate>[
      for (final c in deduped)
        if (c.bucket == ContextBudgetBucket.profileAndSummary) c,
      for (final c in deduped)
        if (c.bucket != ContextBudgetBucket.profileAndSummary) c,
    ];

    // 第一轮：在各自桶软配额内优先纳入高相关候选，并在入桶前按已入选来源 ID 跨层去重。
    for (final candidate in orderedForBucketing) {
      final crossWinner = findCrossLayerWinner(candidate);
      if (crossWinner != null) {
        skippedTraces.add(
          _trace(
            candidate,
            selected: false,
            status: ContextTraceStatus.deduplicated,
            winnerId: crossWinner,
            reason: '来源已包含在已入选的核心信息或个人摘要中，避免跨层重复注入',
          ),
        );
        continue;
      }
      final bucketCap = bucketBudgets[candidate.bucket] ?? 0;
      final usedInBucket = bucketUsed[candidate.bucket] ?? 0;
      final tokens = math.max(1, candidate.estimatedTokens);
      if (usedInBucket + tokens <= bucketCap &&
          totalUsed + tokens <= totalBudget) {
        selected.add(candidate);
        registerCoveredSources(candidate, truncated: false);
        bucketUsed[candidate.bucket] = usedInBucket + tokens;
        totalUsed += tokens;
        selectedTraces.add(
          _trace(
            candidate,
            selected: true,
            status: ContextTraceStatus.selected,
            reason: candidate.selectionReason,
          ),
        );
      } else {
        overflow.add(candidate);
      }
    }

    // 第二轮：将未用完的跨桶剩余空间按顺序借用给其余候选（仍先判定核心/摘要再判其他桶并执行跨层去重）。
    // 自动预算模式下仍遵守各桶 128K 档软上限，避免大窗口下单一桶无限借用导致 Token 失控。
    var borrowedTokens = 0;
    for (final candidate in overflow) {
      final crossWinner = findCrossLayerWinner(candidate);
      if (crossWinner != null) {
        skippedTraces.add(
          _trace(
            candidate,
            selected: false,
            status: ContextTraceStatus.deduplicated,
            winnerId: crossWinner,
            reason: '来源已包含在已入选的核心信息或个人摘要中，避免跨层重复注入',
          ),
        );
        continue;
      }
      final globalRemaining = totalBudget - totalUsed;
      final bucketAutoCap = useAutoSoftCaps
          ? _autoBucketSoftCap(candidate.bucket)
          : null;
      final bucketCapRemaining = bucketAutoCap == null
          ? globalRemaining
          : math.max(0, bucketAutoCap - (bucketUsed[candidate.bucket] ?? 0));
      final remaining = math.min(globalRemaining, bucketCapRemaining);
      if (remaining <= 0) {
        skippedTraces.add(
          _trace(
            candidate,
            selected: false,
            status: ContextTraceStatus.budgetTrimmed,
            reason: bucketCapRemaining <= 0 && globalRemaining > 0
                ? '超出当前分桶自动预算软上限'
                : '超出本轮个性化上下文预算',
          ),
        );
        continue;
      }
      final tokens = math.max(1, candidate.estimatedTokens);
      if (tokens <= remaining) {
        selected.add(candidate);
        registerCoveredSources(candidate, truncated: false);
        bucketUsed[candidate.bucket] =
            (bucketUsed[candidate.bucket] ?? 0) + tokens;
        totalUsed += tokens;
        borrowedTokens += tokens;
        selectedTraces.add(
          _trace(
            candidate,
            selected: true,
            status: ContextTraceStatus.selected,
            reason: '${candidate.selectionReason}（借用跨桶余量）',
          ),
        );
      } else if (remaining >= 96 && candidate.relevance >= 0.45) {
        // 单条高相关候选超过剩余预算时按剩余预算截断，避免整段丢失。
        final clipped = _clipToTokenBudget(candidate.content, remaining);
        final clippedTokens = math.max(1, ContextBudget.estimateText(clipped));
        if (clipped.isNotEmpty && clippedTokens <= remaining) {
          final trimmed = candidate.copyWith(
            content: clipped,
            estimatedTokens: clippedTokens,
          );
          selected.add(trimmed);
          registerCoveredSources(trimmed, truncated: true);
          bucketUsed[candidate.bucket] =
              (bucketUsed[candidate.bucket] ?? 0) + clippedTokens;
          totalUsed += clippedTokens;
          borrowedTokens += clippedTokens;
          selectedTraces.add(
            _trace(
              trimmed,
              selected: true,
              status: ContextTraceStatus.selected,
              truncated: true,
              reason: '${candidate.selectionReason}（按剩余预算截断）',
            ),
          );
        } else {
          skippedTraces.add(
            _trace(
              candidate,
              selected: false,
              status: ContextTraceStatus.budgetTrimmed,
              reason: '超出剩余预算已裁减',
            ),
          );
        }
      } else {
        skippedTraces.add(
          _trace(
            candidate,
            selected: false,
            status: ContextTraceStatus.budgetTrimmed,
            reason: '相关度较低且超出剩余预算',
          ),
        );
      }
    }

    // 4. 组装单条版本化临时动态快照消息（作为低权限参考资料以 user 角色投影，不提升为 system/developer 指令）。
    final dynamicText = _renderDynamicSnapshot(selected);
    final snapshotVersion = _computeSnapshotVersion(
      policy.authorizationFingerprint,
      selected,
    );
    final dynamicMessage = dynamicText.isEmpty
        ? null
        : ResolvedMessage(
            role: ChatRole.user,
            runtimeContextSections: const {'personalization_snapshot'},
            isDynamicContext: true,
            snapshotVersion: snapshotVersion,
            parts: [
              ResolvedText(
                '<phase_reference_context section="personalization_snapshot" version="$snapshotVersion">\n'
                '$dynamicText\n'
                '</phase_reference_context>',
              ),
            ],
          );

    stopwatch.stop();
    return ContextAssemblySnapshot(
      stableSystemPrompt: stableSystemPrompt,
      dynamicMessage: dynamicMessage,
      diagnostics: ContextAssemblyDiagnostics(
        assembledAt: current,
        snapshotVersion: snapshotVersion,
        authorizationFingerprint: policy.authorizationFingerprint,
        isTemporarySession: policy.isTemporarySession,
        personalizationEnabled: policy.personalizationEnabled,
        isOrdinaryQa: queryPlan.isOrdinaryQa,
        isSelfInfoQuery: queryPlan.isSelfInfoQuery,
        isPureChitChat: queryPlan.isPureChitChat,
        explicitRecallCue: queryPlan.explicitRecallCue,
        snapshotReused: false,
        executionIntent: executionIntent.name,
        isLocalEstimate: isLocalEstimate,
        retrievalPath: retrievalPath,
        vectorFallbackReason: vectorFallbackReason,
        cacheHits: cacheHits,
        budget: ContextBudgetAllocation(
          effectiveInputWindow: effectiveInputWindow,
          availableRemainingTokens: availableRemainingTokens,
          totalBudgetTokens: totalBudget,
          usedTokens: totalUsed,
          bucketBudgets: bucketBudgets,
          bucketUsed: bucketUsed,
          borrowedTokens: borrowedTokens,
        ),
        traces: [...selectedTraces, ...skippedTraces, ...earlyTraces],
        sourceErrors: sourceErrors,
        durationMs: stopwatch.elapsedMilliseconds,
      ),
    );
  }

  static ContextBudgetBucket _bucketForSource(ContextSourceKind kind) =>
      switch (kind) {
        ContextSourceKind.userProfileAndSummary =>
          ContextBudgetBucket.profileAndSummary,
        ContextSourceKind.longTermMemory => ContextBudgetBucket.longTermMemory,
        ContextSourceKind.recentConversations ||
        ContextSourceKind.crossConversationHistory =>
          ContextBudgetBucket.recentConversations,
        _ => ContextBudgetBucket.projectAndEnvironment,
      };

  static String _disabledReason(
    ContextSourceKind kind,
    EffectiveContextPolicy policy,
  ) {
    if (policy.isTemporarySession &&
        (kind == ContextSourceKind.userProfileAndSummary ||
            kind == ContextSourceKind.longTermMemory ||
            kind == ContextSourceKind.recentConversations)) {
      return '临时会话已禁用个性化与历史上下文';
    }
    if (!policy.personalizationEnabled &&
        (kind == ContextSourceKind.userProfileAndSummary ||
            kind == ContextSourceKind.longTermMemory ||
            kind == ContextSourceKind.recentConversations)) {
      return '当前已暂停个性化';
    }
    return switch (kind) {
      ContextSourceKind.userProfileAndSummary => '个人资料与记忆读取均未启用',
      ContextSourceKind.longTermMemory =>
        !policy.canReadMemory ? '当前记忆读取范围为关闭' : '主动注入未启用',
      ContextSourceKind.recentConversations => '近期会话概览开关已关闭',
      ContextSourceKind.projectContext => '当前未关联项目或项目资料感知已关闭',
      ContextSourceKind.hostEnvironment => '设备环境感知已关闭',
      ContextSourceKind.generativeUiState => '界面状态感知已关闭',
      _ => '当前策略未启用该来源',
    };
  }

  static int _compareCandidates(ContextCandidate a, ContextCandidate b) {
    final scoreDiff = (b.relevance + b.priority * 0.002).compareTo(
      a.relevance + a.priority * 0.002,
    );
    if (scoreDiff != 0) return scoreDiff;
    return a.id.compareTo(b.id);
  }

  static int? _autoBucketSoftCap(ContextBudgetBucket bucket) =>
      switch (bucket) {
        ContextBudgetBucket.profileAndSummary => 3000,
        ContextBudgetBucket.longTermMemory => 2000,
        ContextBudgetBucket.recentConversations => 4000,
        ContextBudgetBucket.projectAndEnvironment => null,
      };

  static Map<ContextBudgetBucket, int> _computeBucketBudgets(
    int totalBudget,
    PersonalizationBudgetConfig config, {
    bool useAutoSoftCaps = false,
  }) {
    final weightSum =
        config.profileAndSummaryWeight +
        config.longTermMemoryWeight +
        config.recentConversationsWeight +
        config.projectAndEnvironmentWeight;
    final norm = weightSum <= 0 ? 1.0 : weightSum;
    int capFor(ContextBudgetBucket bucket, double weight) {
      final raw = (totalBudget * (weight / norm)).floor();
      final autoCap = useAutoSoftCaps ? _autoBucketSoftCap(bucket) : null;
      return autoCap != null ? math.min(raw, autoCap) : raw;
    }

    return {
      ContextBudgetBucket.profileAndSummary: capFor(
        ContextBudgetBucket.profileAndSummary,
        config.profileAndSummaryWeight,
      ),
      ContextBudgetBucket.longTermMemory: capFor(
        ContextBudgetBucket.longTermMemory,
        config.longTermMemoryWeight,
      ),
      ContextBudgetBucket.recentConversations: capFor(
        ContextBudgetBucket.recentConversations,
        config.recentConversationsWeight,
      ),
      ContextBudgetBucket.projectAndEnvironment: capFor(
        ContextBudgetBucket.projectAndEnvironment,
        config.projectAndEnvironmentWeight,
      ),
    };
  }

  static String _renderDynamicSnapshot(List<ContextCandidate> selected) {
    if (selected.isEmpty) return '';
    final bySource = <ContextSourceKind, List<ContextCandidate>>{};
    for (final item in selected) {
      (bySource[item.sourceKind] ??= []).add(item);
    }
    const orderedKinds = [
      ContextSourceKind.userProfileAndSummary,
      ContextSourceKind.longTermMemory,
      ContextSourceKind.projectContext,
      ContextSourceKind.recentConversations,
      ContextSourceKind.generativeUiState,
      ContextSourceKind.hostEnvironment,
    ];
    final sections = <String>[];
    for (final kind in orderedKinds) {
      final items = bySource[kind];
      if (items == null || items.isEmpty) continue;
      final body = [for (final item in items) item.content.trim()].join('\n');
      if (kind == ContextSourceKind.recentConversations) {
        sections.add(
          '[${kind.label}]\n'
          '（以下历史会话片段仅作背景参考，当前对话明确要求优先；仅需核对原话时再回读历史。）\n'
          '$body',
        );
      } else {
        sections.add('[${kind.label}]\n$body');
      }
    }
    return sections.join('\n\n');
  }

  static String _computeSnapshotVersion(
    String authFingerprint,
    List<ContextCandidate> selected,
  ) {
    final keys = [
      authFingerprint,
      for (final c in selected) '${c.id}@${c.version}',
    ]..sort();
    return sha256
        .convert(utf8.encode(keys.join('|')))
        .toString()
        .substring(0, 12);
  }

  static String _clipToTokenBudget(String text, int tokenBudget) {
    if (tokenBudget <= 0) return '';
    if (ContextBudget.estimateText(text) <= tokenBudget) return text;
    final runes = text.runes.toList(growable: false);
    var low = 0;
    var high = runes.length;
    while (low < high) {
      final mid = (low + high + 1) ~/ 2;
      final candidate = '${String.fromCharCodes(runes.take(mid))}…';
      if (ContextBudget.estimateText(candidate) <= tokenBudget) {
        low = mid;
      } else {
        high = mid - 1;
      }
    }
    return low <= 0 ? '' : '${String.fromCharCodes(runes.take(low))}…';
  }

  static ContextTraceItem _trace(
    ContextCandidate candidate, {
    required bool selected,
    required ContextTraceStatus status,
    required String reason,
    bool truncated = false,
    String? winnerId,
  }) {
    final effectiveSourceIds = candidate.effectiveSourceEntryIds;
    final metadata = <String, dynamic>{
      ...candidate.traceMetadata,
      if (candidate.digestSegment != null)
        'digestSegment': candidate.digestSegment!,
      if (candidate.coverageLabel != null)
        'coverageLabel': candidate.coverageLabel!,
      if (candidate.sourceRef != null) 'sourceRef': candidate.sourceRef!,
      if (candidate.usedCache) 'usedCache': true,
      if (candidate.memoryScopeType != null)
        'scope': candidate.memoryScopeType!.name,
      if (candidate.memoryCondition != null)
        'condition': candidate.memoryCondition!,
      if (candidate.isLocked) 'locked': true,
      if (effectiveSourceIds.isNotEmpty)
        'sourceEntryIds': effectiveSourceIds.toList(growable: false),
    };
    return ContextTraceItem(
      candidateId: candidate.id,
      sourceKind: candidate.sourceKind,
      bucket: candidate.bucket,
      title: candidate.title,
      version: candidate.version,
      estimatedTokens: candidate.estimatedTokens,
      relevance: candidate.relevance,
      selected: selected,
      status: status,
      truncated: truncated,
      winnerId: winnerId,
      reason: reason,
      metadata: metadata,
    );
  }
}

/// 将单条临时动态快照插在目标用户消息之前（不修改历史消息顺序，不破坏工具配对与四协议约束）。
///
/// 若提供 [anchorUserMessageId]（同轮多步工具循环内锚定的轮初用户消息），则固定保持在该消息之前，
/// 避免同轮新增 Steer 消息时移动快照位置而击穿前缀缓存；[trailingDeltaMessage] 追加在尾部。
List<ResolvedMessage> attachDynamicContextSnapshot(
  List<ResolvedMessage> messages,
  ResolvedMessage? dynamicMessage, {
  String? anchorUserMessageId,
  ResolvedMessage? trailingDeltaMessage,
}) {
  final stripped = [
    for (final m in messages)
      if (!m.isDynamicContext) m,
  ];
  List<ResolvedMessage> attached;
  if (dynamicMessage == null) {
    attached = stripped;
  } else {
    var insertIndex = -1;
    if (anchorUserMessageId != null && anchorUserMessageId.isNotEmpty) {
      insertIndex = stripped.indexWhere(
        (m) =>
            m.role == ChatRole.user && m.sourceMessageId == anchorUserMessageId,
      );
    }
    if (insertIndex < 0) {
      insertIndex = stripped.lastIndexWhere((m) => m.role == ChatRole.user);
    }
    attached = insertIndex < 0
        ? [...stripped, dynamicMessage]
        : [
            ...stripped.sublist(0, insertIndex),
            dynamicMessage,
            ...stripped.sublist(insertIndex),
          ];
  }
  if (trailingDeltaMessage != null) {
    return [...attached, trailingDeltaMessage];
  }
  return attached;
}

/// 按会话缓存最近一次请求的脱敏上下文装配诊断（供「上下文调试」面板展示，不落日志，带容量上限）。
@Riverpod(keepAlive: true)
class ContextDiagnosticsStore extends _$ContextDiagnosticsStore {
  static const int maxEntries = 24;

  @override
  Map<String, ContextAssemblyDiagnostics> build() => const {};

  void record(String conversationId, ContextAssemblyDiagnostics diagnostics) {
    final next = Map<String, ContextAssemblyDiagnostics>.of(state)
      ..remove(conversationId)
      ..[conversationId] = diagnostics;
    while (next.length > maxEntries) {
      next.remove(next.keys.first);
    }
    state = Map.unmodifiable(next);
  }

  void clear(String conversationId) {
    if (!state.containsKey(conversationId)) return;
    final next = Map<String, ContextAssemblyDiagnostics>.of(state)
      ..remove(conversationId);
    state = Map.unmodifiable(next);
  }

  void clearAll() {
    if (state.isEmpty) return;
    state = const {};
  }
}
