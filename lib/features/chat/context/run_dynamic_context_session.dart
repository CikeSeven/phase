import '../../../data/models/chat_message.dart';
import '../../../data/models/chat_request.dart';
import '../../memory/memory_tools.dart';
import 'awareness/context_awareness_models.dart';
import 'prompt_assembly.dart';

/// 单次运行（多步工具循环）内共享的动态上下文会话状态。
///
/// 职责边界：
/// - 在同一轮多步工具循环内冻结 `personalization_snapshot` 与其锚定位置，守住四协议前缀缓存；
/// - 收集同轮记忆工具写操作事件：普通新增/更新以尾部 `<phase_runtime_context section="memory_delta">` 增量覆写；
///   删除/遗忘、外部撤权、锁定变化或来源失效优先于快照复用，立即清空旧快照与排队增量并要求下一次请求重建；
/// - Steer 插话发生目标或话题切换时调用 [invalidateForTopicShift]，重锚定最新用户消息并重新检索背景。
class RunDynamicContextSession {
  ResolvedMessage? frozenDynamicMessage;
  ContextAssemblyDiagnostics? frozenDiagnostics;
  AssembledSystemPrompt? frozenAssembledPrompt;
  String? frozenStableSystemPrompt;
  String? frozenAuthFingerprint;
  bool? frozenIsTemporary;
  String? frozenActiveSummaryId;
  String? anchorUserMessageId;
  int frozenSnapshotTokens = 0;

  bool _requiresRebuild = false;
  String? _rebuildReason;

  final List<MemoryMutationEvent> _memoryMutations = [];

  bool get hasFrozenSnapshot => frozenAuthFingerprint != null;

  bool get hasPendingMemoryMutations => _memoryMutations.isNotEmpty;

  bool get requiresRebuild => _requiresRebuild;

  String? get rebuildReason => _rebuildReason;

  /// 记录同轮记忆写操作：普通新增/更新走尾部增量，删除/遗忘直接失效快照并清空旧增量要求重建。
  void recordMemoryMutation(MemoryMutationEvent event) {
    if (event.action == MemoryMutationAction.delete) {
      markRequiresRebuild('memory_deleted');
      return;
    }
    _memoryMutations.add(event);
  }

  /// Steer 插话发生目标/话题切换时主动失效冻结快照与锚点，让下一次模型请求重锚定并重检背景。
  void invalidateForTopicShift() {
    markRequiresRebuild('topic_shift');
  }

  /// 删除、撤权、锁定变化或来源失效时强制下次重建受影响快照，清除旧条目、旧引用与排队增量。
  void markRequiresRebuild(String reason) {
    invalidate();
    _requiresRebuild = true;
    _rebuildReason = reason;
  }

  /// 检查当前冻结快照是否仍可安全复用；不满足则由调用方重新装配。
  bool canReuse({
    required String authorizationFingerprint,
    required bool isTemporarySession,
    required String? activeSummaryId,
    required int availableRemainingTokens,
  }) {
    if (_requiresRebuild) return false;
    if (!hasFrozenSnapshot) return false;
    if (frozenAuthFingerprint != authorizationFingerprint) return false;
    if (frozenIsTemporary != isTemporarySession) return false;
    if (frozenActiveSummaryId != activeSummaryId) return false;
    // 剩余预算不足以容纳冻结快照本身时，必须触发预算降级重算。
    if (frozenSnapshotTokens > 0 &&
        availableRemainingTokens < frozenSnapshotTokens) {
      return false;
    }
    return true;
  }

  /// 基于冻结诊断构造「复用快照」诊断视图，供调试面板区分首次装配与同轮复用。
  ContextAssemblyDiagnostics? buildReusedDiagnostics({DateTime? now}) {
    final base = frozenDiagnostics;
    if (base == null) return null;
    final reusedTraces = [
      for (final trace in base.traces)
        if (trace.selected)
          trace.copyWith(status: ContextTraceStatus.snapshotReused)
        else
          trace,
    ];
    return base.copyWith(
      assembledAt: now ?? DateTime.now(),
      snapshotReused: true,
      durationMs: 0,
      traces: reusedTraces,
    );
  }

  void freeze({
    required ResolvedMessage? dynamicMessage,
    required ContextAssemblyDiagnostics diagnostics,
    required AssembledSystemPrompt? assembledPrompt,
    required String stableSystemPrompt,
    required String authorizationFingerprint,
    required bool isTemporarySession,
    required String? activeSummaryId,
    required String? anchorUserMessageId,
    required int snapshotTokens,
  }) {
    frozenDynamicMessage = dynamicMessage;
    frozenDiagnostics = diagnostics;
    frozenAssembledPrompt = assembledPrompt;
    frozenStableSystemPrompt = stableSystemPrompt;
    frozenAuthFingerprint = authorizationFingerprint;
    frozenIsTemporary = isTemporarySession;
    frozenActiveSummaryId = activeSummaryId;
    this.anchorUserMessageId = anchorUserMessageId;
    frozenSnapshotTokens = snapshotTokens;
    _requiresRebuild = false;
    _rebuildReason = null;
    _memoryMutations.clear();
  }

  void invalidate() {
    frozenDynamicMessage = null;
    frozenDiagnostics = null;
    frozenAssembledPrompt = null;
    frozenStableSystemPrompt = null;
    frozenAuthFingerprint = null;
    frozenIsTemporary = null;
    frozenActiveSummaryId = null;
    anchorUserMessageId = null;
    frozenSnapshotTokens = 0;
    _requiresRebuild = false;
    _rebuildReason = null;
    _memoryMutations.clear();
  }

  /// 构造尾部增量记忆声明，消除轮初冻结快照与同轮最新记忆工具结果之间的冲突，同时保住前缀缓存。
  ResolvedMessage? buildMemoryDeltaMessage() {
    if (_requiresRebuild || _memoryMutations.isEmpty) return null;
    final selectedTraces =
        frozenDiagnostics?.selectedTraces ?? const <ContextTraceItem>[];
    final selectedIds = {for (final trace in selectedTraces) trace.candidateId};
    final hasMemoryOrProfileSummary = selectedTraces.any(
      (trace) =>
          trace.sourceKind == ContextSourceKind.longTermMemory ||
          trace.sourceKind == ContextSourceKind.userProfileAndSummary,
    );

    final lines = <String>[];
    final seen = <String>{};
    for (final event in _memoryMutations) {
      final hitsSelected = event.affectedIds.any(
        (id) =>
            selectedIds.contains(id) ||
            selectedIds.contains('memory:$id') ||
            selectedIds.any((cid) => cid.endsWith(':$id')),
      );
      // 仅新增且未命中既有快照条目时，最新工具结果本身已在尾部，无需重复占上下文。
      if (event.action == MemoryMutationAction.create && !hitsSelected) {
        continue;
      }
      if (!hitsSelected && !hasMemoryOrProfileSummary) {
        continue;
      }
      final key =
          '${event.action.name}:${event.memoryId}:${event.newRevision ?? 0}';
      if (!seen.add(key)) continue;
      final line = switch (event.action) {
        MemoryMutationAction.delete =>
          '- 记忆 #${event.memoryId} 已删除，请勿继续沿用轮初快照中的旧内容。',
        MemoryMutationAction.update ||
        MemoryMutationAction.replace ||
        MemoryMutationAction.merge =>
          '- 记忆 #${event.memoryId} 已更新${event.newRevision != null ? '（v${event.newRevision}）' : ''}，请以最新工具结果为准，勿沿用轮初快照旧内容。',
        MemoryMutationAction.create => '- 已新增记忆 #${event.memoryId}，请以最新工具结果为准。',
      };
      lines.add(line);
      for (final mergedId in event.mergedIds) {
        final mergedKey = 'merged:$mergedId';
        if (seen.add(mergedKey)) {
          lines.add('- 记忆 #$mergedId 已合并归档，请勿继续沿用轮初快照中的旧内容。');
        }
      }
    }
    if (lines.isEmpty) return null;
    return ResolvedMessage(
      role: ChatRole.user,
      runtimeContextSections: const {'memory_delta'},
      isDynamicContext: true,
      parts: [
        ResolvedText(
          '<phase_runtime_context section="memory_delta">\n'
          '本轮运行中以下长期记忆已发生变化，请以最新工具结果为准：\n'
          '${lines.join('\n')}\n'
          '</phase_runtime_context>',
        ),
      ],
    );
  }
}
