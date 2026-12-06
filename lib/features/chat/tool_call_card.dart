import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../data/models/attachment.dart';
import '../../../data/models/tool_call_record.dart';
import '../../../data/repositories/plan_repository.dart';
import '../../../data/repositories/tool_call_repository.dart';
import '../tools/resolved_tool_card.dart';
import '../tools/tool_card.dart';
import 'planning/plan_card.dart';
import 'qiaoyue_thread_rail.dart';
import 'tool_artifact_viewer.dart';

part 'tool_call_card.g.dart';

/// 一条工具记录的流：卡片跟随记录状态更新。
@riverpod
Stream<ToolCallRecord> toolCallRecord(Ref ref, String toolCallId) async* {
  final repository = await ref.watch(toolCallRepositoryProvider.future);
  yield* repository.watchById(toolCallId);
}

/// 聊天流里的工具卡片：按 [toolCallId] 读取记录并按实时状态挂载到巧月丝线轨道。
class ToolCallCard extends ConsumerWidget {
  const ToolCallCard({
    required this.toolCallId,
    this.attachments = const {},
    this.conversationId,
    this.grouped = false,
    this.showThreadRail = false,
    this.topLine = QiaoyueLineTone.thread,
    this.bottomLine = QiaoyueLineTone.thread,
    this.activeTurn = false,
    super.key,
  });

  final String toolCallId;
  final String? conversationId;
  final bool grouped;
  final bool showThreadRail;
  final QiaoyueLineTone topLine;
  final QiaoyueLineTone bottomLine;
  final bool activeTurn;
  final Map<String, Attachment> attachments;

  static QiaoyueKnotKind _knotFor(ToolCallStatus status, bool activeTurn) =>
      switch (status) {
        ToolCallStatus.awaitingConfirmation => QiaoyueKnotKind.toolConfirming,
        ToolCallStatus.executing ||
        ToolCallStatus.prepared => QiaoyueKnotKind.toolRunning,
        ToolCallStatus.failed => QiaoyueKnotKind.toolFailed,
        ToolCallStatus.rejected ||
        ToolCallStatus.cancelled => QiaoyueKnotKind.toolMuted,
        ToolCallStatus.succeeded =>
          activeTurn
              ? QiaoyueKnotKind.toolDoneActive
              : QiaoyueKnotKind.toolDone,
      };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repository = ref.watch(toolCallRepositoryProvider).value;
    final cached = repository == null
        ? null
        : ToolCallRepository.peekCached(repository, toolCallId);
    final record =
        cached ?? ref.watch(toolCallRecordProvider(toolCallId)).value;
    if (record == null) return const SizedBox.shrink();

    Widget card;
    var isElevated = ToolCard.isElevatedStatus(record.status);
    if (record.toolName == 'submit_plan' &&
        record.status == ToolCallStatus.succeeded &&
        conversationId != null) {
      final plans = ref.watch(conversationPlansProvider(conversationId!));
      final plan = plans.value
          ?.where((p) => p.sourceRunId == record.runId)
          .firstOrNull;
      if (plan != null) {
        card = PlanCard(plan: plan, grouped: grouped);
        isElevated = true;
      } else {
        card = _buildResolved(context, record);
      }
    } else {
      card = _buildResolved(context, record);
    }

    if (!showThreadRail) return card;

    final isLive =
        record.status == ToolCallStatus.executing ||
        record.status == ToolCallStatus.prepared ||
        record.status == ToolCallStatus.awaitingConfirmation;
    final effectiveTop = isLive ? QiaoyueLineTone.accent : topLine;
    final effectiveBottom = switch (record.status) {
      ToolCallStatus.awaitingConfirmation => QiaoyueLineTone.none,
      ToolCallStatus.failed =>
        bottomLine == QiaoyueLineTone.none
            ? QiaoyueLineTone.none
            : QiaoyueLineTone.dashed,
      _ => bottomLine,
    };

    return QiaoyueThreadRow(
      topLine: effectiveTop,
      bottomLine: effectiveBottom,
      knot: _knotFor(record.status, activeTurn),
      knotY: isElevated ? 23 : 18,
      animateEntrance: activeTurn,
      child: card,
    );
  }

  Widget _buildResolved(BuildContext context, ToolCallRecord record) =>
      ResolvedToolCard(
        record: record,
        grouped: grouped,
        artifacts: [
          for (final id in record.artifacts)
            if (attachments[id] != null) attachments[id]!,
        ],
        onOpenArtifact: (attachment) => showToolArtifact(context, attachment),
        onOpenImage: (attachment, tag) =>
            showToolArtifact(context, attachment, heroTag: tag),
      );
}
