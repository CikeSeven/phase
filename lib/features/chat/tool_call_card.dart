import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../data/models/attachment.dart';
import '../../../data/models/tool_call_record.dart';
import '../../../data/repositories/tool_call_repository.dart';
import '../tools/ask_question_tool.dart';
import '../tools/resolved_tool_card.dart';
import '../tools/tool_card.dart';
import '../tools/tool_presentation.dart';
import 'chat_controller.dart';
import 'qiaoyue_thread_rail.dart';
import 'streaming_tool_call.dart';
import 'streaming_tool_card.dart';
import 'tool_artifact_viewer.dart';

part 'tool_call_card.g.dart';

/// 一条工具记录的流：卡片跟随记录状态更新。
@riverpod
Stream<ToolCallRecord> toolCallRecord(Ref ref, String toolCallId) {
  var disposed = false;
  ref.onDispose(() => disposed = true);
  final repoFuture = ref.watch(toolCallRepositoryProvider.future);
  return _watchToolCallRecord(
    repoFuture,
    toolCallId,
    isDisposed: () => disposed,
  );
}

Stream<ToolCallRecord> _watchToolCallRecord(
  Future<ToolCallRepository> repoFuture,
  String toolCallId, {
  required bool Function() isDisposed,
}) async* {
  final repository = await repoFuture;
  if (isDisposed()) return;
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
    this.initialRecord,
    this.initialStreaming,
    this.compactWhileRunning = false,
    this.displayMode = ToolCardDisplayMode.standalone,
    this.pinned = false,
    this.hideKnot = false,
    this.onTogglePinned,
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

  /// 由轮次批量订阅预先提供的记录，避免单卡重复建流。
  final ToolCallRecord? initialRecord;
  final StreamingToolCall? initialStreaming;

  /// 单独一次轻量只读工具在运行中保持紧凑 36dp 单行（对应原型 `readOne`）。
  final bool compactWhileRunning;

  /// 滚动窗口渲染模式；默认 [ToolCardDisplayMode.standalone]。
  final ToolCardDisplayMode displayMode;

  /// 滚动窗口内钉住态：完成态菱形结高亮为茜色。
  final bool pinned;

  /// 收起离场时隐藏原位菱形结，由飞行珠子接替。
  final bool hideKnot;

  final VoidCallback? onTogglePinned;

  static QiaoyueKnotKind _knotFor(
    ToolCallStatus status, {
    bool pinned = false,
  }) => switch (status) {
    ToolCallStatus.awaitingConfirmation => QiaoyueKnotKind.toolConfirming,
    ToolCallStatus.executing ||
    ToolCallStatus.prepared => QiaoyueKnotKind.toolRunning,
    ToolCallStatus.failed => QiaoyueKnotKind.toolFailed,
    ToolCallStatus.rejected ||
    ToolCallStatus.cancelled => QiaoyueKnotKind.toolMuted,
    ToolCallStatus.succeeded =>
      pinned ? QiaoyueKnotKind.toolDoneActive : QiaoyueKnotKind.toolDone,
  };

  /// 计算结中心纵坐标：滚动窗口 `CARD_ON` / `CARD_FLAT` 均为 25dp，保证完成瞬间结位零偏移；
  /// 窗口内单行收起态（`windowCollapsed`）与退场态回落到单行中心 `18dp`。
  static double knotYFor({
    required ToolCallStatus status,
    required ToolCardDisplayMode displayMode,
    required bool compactWhileRunning,
  }) {
    final isElevated =
        ToolCard.isElevatedStatus(status) &&
        !(compactWhileRunning && status != ToolCallStatus.awaitingConfirmation);
    if (displayMode == ToolCardDisplayMode.windowPreview ||
        displayMode == ToolCardDisplayMode.windowPinned) {
      final hasCardGeometry =
          isElevated || !ToolPresentation.isInFlight(status);
      return hasCardGeometry ? 25.0 : 18.0;
    }
    if (displayMode == ToolCardDisplayMode.windowCollapsed) {
      return isElevated ? 25.0 : 18.0;
    }
    if (displayMode == ToolCardDisplayMode.windowClosing) return 18.0;
    return isElevated ? 23.0 : 18.0;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ToolCallRecord? record = initialRecord;
    if (record == null) {
      final repository = ref.watch(toolCallRepositoryProvider).value;
      final cached = repository == null
          ? null
          : ToolCallRepository.peekCached(repository, toolCallId);
      record = cached ?? ref.watch(toolCallRecordProvider(toolCallId)).value;
    }
    if (record == null) {
      final streaming =
          initialStreaming ??
          ref.watch(
            chatControllerProvider.select(
              (state) => state.streamingToolCallFor(conversationId, toolCallId),
            ),
          );
      if (streaming == null) return const SizedBox.shrink();
      return StreamingToolCard(
        call: streaming,
        showThreadRail: showThreadRail,
        topLine: topLine,
        bottomLine: bottomLine,
        activeTurn: activeTurn,
        hideKnot: hideKnot,
      );
    }

    final card = _buildResolved(context, record);

    if (!showThreadRail) return card;

    final awaitingQuestion =
        record.toolName == AskQuestionTool.toolName &&
        record.status == ToolCallStatus.executing;
    final isLive =
        record.status == ToolCallStatus.executing ||
        record.status == ToolCallStatus.prepared ||
        record.status == ToolCallStatus.awaitingConfirmation;
    final effectiveTop = isLive ? QiaoyueLineTone.accent : topLine;
    final effectiveBottom = awaitingQuestion
        ? QiaoyueLineTone.none
        : switch (record.status) {
            ToolCallStatus.awaitingConfirmation => QiaoyueLineTone.none,
            ToolCallStatus.failed =>
              bottomLine == QiaoyueLineTone.none
                  ? QiaoyueLineTone.none
                  : bottomLine,
            _ => bottomLine,
          };

    return QiaoyueThreadRow(
      topLine: effectiveTop,
      bottomLine: effectiveBottom,
      knot: awaitingQuestion
          ? QiaoyueKnotKind.toolConfirming
          : _knotFor(record.status, pinned: pinned),
      knotY: knotYFor(
        status: record.status,
        displayMode: displayMode,
        compactWhileRunning: compactWhileRunning,
      ),
      hideKnot: hideKnot,
      animateEntrance: activeTurn,
      child: card,
    );
  }

  Widget _buildResolved(BuildContext context, ToolCallRecord record) =>
      ResolvedToolCard(
        record: record,
        grouped: grouped,
        compactWhileRunning: compactWhileRunning,
        displayMode: displayMode,
        onTogglePinned: onTogglePinned,
        artifacts: [
          for (final id in record.artifacts)
            if (attachments[id] != null) attachments[id]!,
        ],
        conversationAttachments: attachments,
        onOpenArtifact: (attachment) => showToolArtifact(context, attachment),
        onOpenImage: (attachment, tag) =>
            showToolArtifact(context, attachment, heroTag: tag),
        onOpenGallery: (images, index, vm) => showToolArtifactGallery(
          context,
          images,
          initialIndex: index,
          viewModel: vm,
        ),
      );
}
