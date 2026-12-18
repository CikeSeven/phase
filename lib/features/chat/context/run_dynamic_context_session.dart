import '../../../data/models/chat_message.dart';
import '../../../data/models/chat_request.dart';
import '../../memory/memory_tools.dart';
import 'awareness/context_awareness_models.dart';
import 'prompt_assembly.dart';

/// 单次运行（多步工具循环）内共享的动态上下文会话状态。
///
/// 职责边界：
/// - 在同一轮多步工具循环内冻结 `personalization_snapshot` 与其锚定位置，守住四协议前缀缓存；
/// - 收集同轮记忆工具写操作事件（`write_memory` / `update_memory` / `delete_memory`），
///   对命中冻结快照或摘要区的变更以尾部 `<phase_runtime_context section="memory_delta">` 增量覆写；
/// - 遇到权限收紧、临时会话切换、摘要压缩代次变更或剩余预算不足时，立即失效并重新装配。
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

  final List<MemoryMutationEvent> _memoryMutations = [];

  bool get hasFrozenSnapshot => frozenAuthFingerprint != null;

  bool get hasPendingMemoryMutations => _memoryMutations.isNotEmpty;

  void recordMemoryMutation(MemoryMutationEvent event) {
    _memoryMutations.add(event);
  }

  /// 检查当前冻结快照是否仍可安全复用；不满足则由调用方重新装配。
  bool canReuse({
    required String authorizationFingerprint,
    required bool isTemporarySession,
    required String? activeSummaryId,
    required int availableRemainingTokens,
  }) {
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
    _memoryMutations.clear();
  }

  /// 构造尾部增量记忆声明，消除轮初冻结快照与同轮最新记忆工具结果之间的冲突，同时保住前缀缓存。
  ResolvedMessage? buildMemoryDeltaMessage() {
    if (_memoryMutations.isEmpty) return null;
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
