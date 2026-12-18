import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../../data/datasources/local/memory_search_fts.dart';
import '../../../../data/models/assistant.dart';
import '../../../../data/models/chat_message.dart';
import '../../../../data/models/chat_request.dart';
import '../../../../data/models/conversation_mode.dart';
import '../../../../data/models/personalization.dart';
import '../../../../data/models/workspace.dart';
import '../context_builder.dart';
import 'context_awareness_models.dart';
import 'context_query_builder.dart';
import 'context_sources.dart';

part 'context_orchestrator.g.dart';

/// 主动上下文编排器：权限先过滤 → 并发有超时采集 → 去重 → 动态预算分桶与借用 → 版本化临时快照装配。
///
/// 职责边界：
/// - 输入：冻结授权策略、全局配置、助手、项目、当前用户输入、近期消息及有效窗口与剩余空间；
/// - 输出：[ContextAssemblySnapshot]（稳定前缀 + 单条临时动态快照 + 脱敏诊断记录）；
/// - 副作用：仅只读调用各 [ContextSource]，单来源超时或异常时降级回退，不阻塞主聊天。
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
    String? precomputedStablePrompt,
    String fallbackSystemPrompt = '',
    DateTime? now,
  }) async {
    final stopwatch = Stopwatch()..start();
    final current = now ?? DateTime.now();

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
          explicitRecallCue: queryPlan.explicitRecallCue,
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
      entities: queryPlan.entities,
      isOrdinaryQa: queryPlan.isOrdinaryQa,
      explicitRecallCue: queryPlan.explicitRecallCue,
      now: current,
    );

    // 1. 权限优先过滤 + 并发限时采集，单来源超时或出错不影响其他来源和主聊天。
    final rawCandidates = <ContextCandidate>[];
    final sourceErrors = <ContextSourceKind, String>{};

    final futures = <Future<void>>[];
    for (final source in sources) {
      if (!source.isEnabled(policy)) continue;
      futures.add(() async {
        try {
          final items = await source
              .gather(gatherRequest)
              .timeout(sourceTimeout);
          rawCandidates.addAll(items);
        } on TimeoutException {
          sourceErrors[source.kind] = '检索超时已跳过';
        } on Object catch (error) {
          sourceErrors[source.kind] = '检索降级（${error.runtimeType}）';
        }
      }());
    }
    await Future.wait(futures);

    // 2. 排序与去重（同 ID 去重 + 高度语义重复去重）。
    rawCandidates.sort(_compareCandidates);
    final deduped = <ContextCandidate>[];
    final seenIds = <String>{};
    final skippedTraces = <ContextTraceItem>[];

    for (final candidate in rawCandidates) {
      if (candidate.content.trim().isEmpty) continue;
      if (!seenIds.add(candidate.id)) {
        skippedTraces.add(
          _trace(candidate, selected: false, reason: '重复来源已去重'),
        );
        continue;
      }
      final duplicateOf = deduped.where(
        (existing) =>
            existing.sourceKind == candidate.sourceKind &&
            lexicalSemanticSimilarity(existing.content, candidate.content) >=
                0.85,
      );
      if (duplicateOf.isNotEmpty) {
        skippedTraces.add(
          _trace(candidate, selected: false, reason: '与更高相关候选内容重复'),
        );
        continue;
      }
      deduped.add(candidate);
    }

    // 3. 动态预算分桶（25% / 40% / 20% / 15%）与两轮跨桶余额借用。
    final bucketBudgets = _computeBucketBudgets(
      totalBudget,
      policy.budgetConfig,
    );
    final bucketUsed = {for (final b in ContextBudgetBucket.values) b: 0};
    final selected = <ContextCandidate>[];
    final overflow = <ContextCandidate>[];
    final selectedTraces = <ContextTraceItem>[];

    var totalUsed = 0;

    // 第一轮：在各自桶软配额内优先纳入高相关候选。
    for (final candidate in deduped) {
      final bucketCap = bucketBudgets[candidate.bucket] ?? 0;
      final usedInBucket = bucketUsed[candidate.bucket] ?? 0;
      final tokens = math.max(1, candidate.estimatedTokens);
      if (usedInBucket + tokens <= bucketCap &&
          totalUsed + tokens <= totalBudget) {
        selected.add(candidate);
        bucketUsed[candidate.bucket] = usedInBucket + tokens;
        totalUsed += tokens;
        selectedTraces.add(
          _trace(candidate, selected: true, reason: candidate.selectionReason),
        );
      } else {
        overflow.add(candidate);
      }
    }

    // 第二轮：将未用完的跨桶剩余空间按全局相关度顺序借用给其余候选（不强制填满）。
    var borrowedTokens = 0;
    for (final candidate in overflow) {
      final remaining = totalBudget - totalUsed;
      if (remaining <= 0) {
        skippedTraces.add(
          _trace(candidate, selected: false, reason: '超出本轮个性化上下文预算'),
        );
        continue;
      }
      final tokens = math.max(1, candidate.estimatedTokens);
      if (tokens <= remaining) {
        selected.add(candidate);
        bucketUsed[candidate.bucket] =
            (bucketUsed[candidate.bucket] ?? 0) + tokens;
        totalUsed += tokens;
        borrowedTokens += tokens;
        selectedTraces.add(
          _trace(
            candidate,
            selected: true,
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
          bucketUsed[candidate.bucket] =
              (bucketUsed[candidate.bucket] ?? 0) + clippedTokens;
          totalUsed += clippedTokens;
          borrowedTokens += clippedTokens;
          selectedTraces.add(
            _trace(
              trimmed,
              selected: true,
              truncated: true,
              reason: '${candidate.selectionReason}（按剩余预算截断）',
            ),
          );
        } else {
          skippedTraces.add(
            _trace(candidate, selected: false, reason: '超出剩余预算已裁减'),
          );
        }
      } else {
        skippedTraces.add(
          _trace(candidate, selected: false, reason: '相关度较低且超出剩余预算'),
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
        explicitRecallCue: queryPlan.explicitRecallCue,
        budget: ContextBudgetAllocation(
          effectiveInputWindow: effectiveInputWindow,
          availableRemainingTokens: availableRemainingTokens,
          totalBudgetTokens: totalBudget,
          usedTokens: totalUsed,
          bucketBudgets: bucketBudgets,
          bucketUsed: bucketUsed,
          borrowedTokens: borrowedTokens,
        ),
        traces: [...selectedTraces, ...skippedTraces],
        sourceErrors: sourceErrors,
        durationMs: stopwatch.elapsedMilliseconds,
      ),
    );
  }

  static int _compareCandidates(ContextCandidate a, ContextCandidate b) {
    final scoreDiff = (b.relevance + b.priority * 0.002).compareTo(
      a.relevance + a.priority * 0.002,
    );
    if (scoreDiff != 0) return scoreDiff;
    return a.id.compareTo(b.id);
  }

  static Map<ContextBudgetBucket, int> _computeBucketBudgets(
    int totalBudget,
    PersonalizationBudgetConfig config,
  ) {
    final weightSum =
        config.profileAndSummaryWeight +
        config.longTermMemoryWeight +
        config.recentConversationsWeight +
        config.projectAndEnvironmentWeight;
    final norm = weightSum <= 0 ? 1.0 : weightSum;
    return {
      ContextBudgetBucket.profileAndSummary:
          (totalBudget * (config.profileAndSummaryWeight / norm)).floor(),
      ContextBudgetBucket.longTermMemory:
          (totalBudget * (config.longTermMemoryWeight / norm)).floor(),
      ContextBudgetBucket.recentConversations:
          (totalBudget * (config.recentConversationsWeight / norm)).floor(),
      ContextBudgetBucket.projectAndEnvironment:
          (totalBudget * (config.projectAndEnvironmentWeight / norm)).floor(),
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
      sections.add('[${kind.label}]\n$body');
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
    required String reason,
    bool truncated = false,
  }) => ContextTraceItem(
    candidateId: candidate.id,
    sourceKind: candidate.sourceKind,
    bucket: candidate.bucket,
    title: candidate.title,
    version: candidate.version,
    estimatedTokens: candidate.estimatedTokens,
    relevance: candidate.relevance,
    selected: selected,
    truncated: truncated,
    reason: reason,
  );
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
