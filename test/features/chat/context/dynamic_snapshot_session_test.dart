import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/features/chat/context/awareness/context_awareness_models.dart';
import 'package:phase/features/chat/context/awareness/context_orchestrator.dart';
import 'package:phase/features/chat/context/run_dynamic_context_session.dart';
import 'package:phase/features/memory/memory_tools.dart';

ContextAssemblyDiagnostics _diag(List<String> selectedIds) =>
    ContextAssemblyDiagnostics(
      assembledAt: DateTime(2026, 12, 18),
      snapshotVersion: 'snap-v1',
      authorizationFingerprint: 'auth-1',
      isTemporarySession: false,
      personalizationEnabled: true,
      isOrdinaryQa: false,
      explicitRecallCue: false,
      budget: ContextBudgetAllocation.empty,
      traces: [
        for (final id in selectedIds)
          ContextTraceItem(
            candidateId: id,
            sourceKind: ContextSourceKind.longTermMemory,
            bucket: ContextBudgetBucket.longTermMemory,
            title: id,
            version: '1',
            estimatedTokens: 30,
            relevance: 0.9,
            selected: true,
            reason: '命中',
          ),
      ],
      sourceErrors: const {},
      durationMs: 2,
    );

void main() {
  group('RunDynamicContextSession 冻结与增量失效机制', () {
    test('同轮多步工具循环内授权、摘要与预算稳定时复用冻结快照，且 Steer 不移动快照锚点', () {
      final session = RunDynamicContextSession();
      final frozenMsg = const ResolvedMessage(
        role: ChatRole.user,
        runtimeContextSections: {'personalization_snapshot'},
        isDynamicContext: true,
        snapshotVersion: 'snap-v1',
        parts: [
          ResolvedText(
            '<phase_reference_context>old</phase_reference_context>',
          ),
        ],
      );
      session.freeze(
        dynamicMessage: frozenMsg,
        diagnostics: _diag(['memory:m1']),
        assembledPrompt: null,
        stableSystemPrompt: 'stable',
        authorizationFingerprint: 'auth-1',
        isTemporarySession: false,
        activeSummaryId: 'sum-1',
        anchorUserMessageId: 'u0',
        snapshotTokens: 120,
      );

      expect(
        session.canReuse(
          authorizationFingerprint: 'auth-1',
          isTemporarySession: false,
          activeSummaryId: 'sum-1',
          availableRemainingTokens: 500,
        ),
        isTrue,
      );

      // 收到同轮 Steer 消息 u1 后，冻结快照仍锚定在 u0 之前，前缀保持不变
      final attached = attachDynamicContextSnapshot(
        const [
          ResolvedMessage(
            sourceMessageId: 'u0',
            role: ChatRole.user,
            parts: [ResolvedText('帮我审查 PR')],
          ),
          ResolvedMessage(
            sourceMessageId: 'a0',
            role: ChatRole.assistant,
            parts: [ResolvedText('先看改动')],
          ),
          ResolvedMessage(
            sourceMessageId: 'u1',
            role: ChatRole.user,
            parts: [ResolvedText('重点看上下文开销')],
          ),
        ],
        session.frozenDynamicMessage,
        anchorUserMessageId: session.anchorUserMessageId,
      );
      expect(attached, hasLength(4));
      expect(attached[0].isDynamicContext, isTrue);
      expect(attached[1].sourceMessageId, 'u0');
      expect(attached[3].sourceMessageId, 'u1');
    });

    test('同轮记忆更新或删除命中冻结条目时追加尾部 memory_delta，不改写轮初快照', () {
      final session = RunDynamicContextSession();
      session.freeze(
        dynamicMessage: const ResolvedMessage(
          role: ChatRole.user,
          runtimeContextSections: {'personalization_snapshot'},
          isDynamicContext: true,
          parts: [ResolvedText('frozen')],
        ),
        diagnostics: _diag(['memory:m1']),
        assembledPrompt: null,
        stableSystemPrompt: 'stable',
        authorizationFingerprint: 'auth-1',
        isTemporarySession: false,
        activeSummaryId: null,
        anchorUserMessageId: 'u0',
        snapshotTokens: 80,
      );

      session.recordMemoryMutation(
        const MemoryMutationEvent(
          action: MemoryMutationAction.update,
          memoryId: 'm1',
          newRevision: 2,
        ),
      );
      session.recordMemoryMutation(
        const MemoryMutationEvent(
          action: MemoryMutationAction.delete,
          memoryId: 'm2',
        ),
      );
      final delta = session.buildMemoryDeltaMessage();
      expect(delta, isNotNull);
      expect(delta!.runtimeContextSections, {'memory_delta'});
      final text = (delta.parts.single as ResolvedText).text;
      expect(text, contains('记忆 #m1 已更新（v2）'));
      expect(text, contains('记忆 #m2 已删除'));

      final attached = attachDynamicContextSnapshot(
        const [
          ResolvedMessage(
            sourceMessageId: 'u0',
            role: ChatRole.user,
            parts: [ResolvedText('更新我的偏好')],
          ),
        ],
        session.frozenDynamicMessage,
        anchorUserMessageId: session.anchorUserMessageId,
        trailingDeltaMessage: delta,
      );
      expect(attached.first.runtimeContextSections, {
        'personalization_snapshot',
      });
      expect(attached.last.runtimeContextSections, {'memory_delta'});
    });

    test('授权变化、临时会话切换、摘要代次变更或剩余预算不足时必须失效重算', () {
      final session = RunDynamicContextSession();
      session.freeze(
        dynamicMessage: null,
        diagnostics: _diag(['memory:m1']),
        assembledPrompt: null,
        stableSystemPrompt: 'stable',
        authorizationFingerprint: 'auth-1',
        isTemporarySession: false,
        activeSummaryId: 'sum-1',
        anchorUserMessageId: 'u0',
        snapshotTokens: 200,
      );

      expect(
        session.canReuse(
          authorizationFingerprint: 'auth-2',
          isTemporarySession: false,
          activeSummaryId: 'sum-1',
          availableRemainingTokens: 1000,
        ),
        isFalse,
      );
      expect(
        session.canReuse(
          authorizationFingerprint: 'auth-1',
          isTemporarySession: true,
          activeSummaryId: 'sum-1',
          availableRemainingTokens: 1000,
        ),
        isFalse,
      );
      expect(
        session.canReuse(
          authorizationFingerprint: 'auth-1',
          isTemporarySession: false,
          activeSummaryId: 'sum-2',
          availableRemainingTokens: 1000,
        ),
        isFalse,
      );
      expect(
        session.canReuse(
          authorizationFingerprint: 'auth-1',
          isTemporarySession: false,
          activeSummaryId: 'sum-1',
          availableRemainingTokens: 150,
        ),
        isFalse,
      );
    });
  });
}
