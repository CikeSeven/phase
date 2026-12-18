import 'package:flutter/material.dart';

import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_sheet.dart';
import '../../core/widgets/icons/icons.dart';
import '../../data/models/conversation_branch.dart';
import '../../data/models/message_part.dart';
import '../../data/models/writing_block.dart';
import '../../data/repositories/writing_block_repository.dart';
import '../chat/qiaoyue_thread_rail.dart';
import 'writing_block_card.dart';
import 'writing_block_perception.dart';

/// 会话页向下传递文案块持久化状态与操作回调的作用域。
class WritingBlockChatScope extends InheritedWidget {
  const WritingBlockChatScope({
    required this.conversationId,
    required this.branchId,
    required this.stateRecords,
    this.peekPendingDraft,
    this.onDraftChanged,
    this.onSwitchVersion,
    this.onResolveConflict,
    this.onPolish,
    this.onRegenerateMessage,
    required super.child,
    super.key,
  });

  final String conversationId;
  final String branchId;
  final Map<String, WritingBlockStateRecord> stateRecords;
  final String? Function({required String messageId, required String blockId})?
  peekPendingDraft;
  final void Function({
    required String messageId,
    required WritingBlockPart part,
    required String draftText,
    required String baseVersionId,
  })?
  onDraftChanged;
  final void Function({
    required String messageId,
    required String blockId,
    required String versionId,
  })?
  onSwitchVersion;
  final void Function({
    required String messageId,
    required String blockId,
    required bool adoptNewVersion,
  })?
  onResolveConflict;
  final void Function(WritingBlockTargetRef target)? onPolish;
  final void Function(String messageId)? onRegenerateMessage;

  static WritingBlockChatScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<WritingBlockChatScope>();

  @override
  bool updateShouldNotify(WritingBlockChatScope oldWidget) =>
      conversationId != oldWidget.conversationId ||
      branchId != oldWidget.branchId ||
      stateRecords != oldWidget.stateRecords;
}

/// 将 [WritingBlockCard] 接入巧月左侧丝线轨道。
class WritingBlockRailRow extends StatelessWidget {
  const WritingBlockRailRow({
    required this.part,
    required this.conversationId,
    required this.messageId,
    required this.topLine,
    required this.bottomLine,
    this.animateEntrance = false,
    super.key,
  });

  final WritingBlockPart part;
  final String conversationId;
  final String messageId;
  final QiaoyueLineTone topLine;
  final QiaoyueLineTone bottomLine;
  final bool animateEntrance;

  @override
  Widget build(BuildContext context) {
    final scope = WritingBlockChatScope.maybeOf(context);
    final branchId = scope?.branchId ?? kRootBranchId;
    final key = WritingBlockRepository.stateMapKey(
      messageId: messageId,
      blockId: part.blockId,
    );
    final record = scope?.stateRecords[key];
    final pending = scope?.peekPendingDraft?.call(
      messageId: messageId,
      blockId: part.blockId,
    );
    final knot = switch (part.status) {
      WritingBlockStatus.streaming => QiaoyueKnotKind.uiStreaming,
      WritingBlockStatus.invalid => QiaoyueKnotKind.toolFailed,
      WritingBlockStatus.cancelled ||
      WritingBlockStatus.incomplete => QiaoyueKnotKind.uiSuperseded,
      WritingBlockStatus.ready => QiaoyueKnotKind.uiDone,
    };

    return QiaoyueThreadRow(
      key: ValueKey('writing-rail-${branchId}_${messageId}_${part.blockId}'),
      topLine: topLine,
      bottomLine: bottomLine,
      knot: knot,
      knotY: 24,
      animateEntrance: animateEntrance,
      growHeightOnEntrance: false,
      slideContentOnEntrance: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: WritingBlockCard(
          key: ValueKey(
            'writing-card-${branchId}_${messageId}_${part.blockId}',
          ),
          part: part,
          conversationId: scope?.conversationId ?? conversationId,
          messageId: messageId,
          branchId: branchId,
          record: record,
          pendingDraftText: pending,
          onDraftChanged: scope?.onDraftChanged == null
              ? null
              : (text, baseVersionId) => scope!.onDraftChanged!(
                  messageId: messageId,
                  part: part,
                  draftText: text,
                  baseVersionId: baseVersionId,
                ),
          onSwitchVersion: scope?.onSwitchVersion == null
              ? null
              : (versionId) => scope!.onSwitchVersion!(
                  messageId: messageId,
                  blockId: part.blockId,
                  versionId: versionId,
                ),
          onResolveConflict: scope?.onResolveConflict == null
              ? null
              : (adopt) => scope!.onResolveConflict!(
                  messageId: messageId,
                  blockId: part.blockId,
                  adoptNewVersion: adopt,
                ),
          onPolish: scope?.onPolish,
          onRegenerate: scope?.onRegenerateMessage == null
              ? null
              : () => scope!.onRegenerateMessage!(messageId),
        ),
      ),
    );
  }
}

/// 输入栏上方的「关联草稿」感知芯片，支持一键取消、多候选切换与快捷润色预设。
class WritingBlockPerceptionChip extends StatelessWidget {
  const WritingBlockPerceptionChip({
    required this.result,
    required this.showPolishPresets,
    required this.onSelectCandidate,
    required this.onDismiss,
    this.onApplyPreset,
    super.key,
  });

  final WritingBlockPerceptionResult result;
  final bool showPolishPresets;
  final void Function(WritingBlockCandidate candidate) onSelectCandidate;
  final VoidCallback onDismiss;
  final void Function(String preset)? onApplyPreset;

  static const _presets = ['更精炼', '更正式', '更自然'];

  @override
  Widget build(BuildContext context) {
    if (!result.isVisible) return const SizedBox.shrink();
    final qy = context.qy;
    final selected = result.selected;
    final label = selected != null
        ? '关联草稿 · ${selected.displayTitle}'
        : '选择要润色的草稿 (${result.candidates.length})';

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Flexible(
                child: Material(
                  color: qy.user,
                  borderRadius: BorderRadius.circular(8),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: result.candidates.length > 1 || selected == null
                        ? () => _openCandidatePicker(context)
                        : null,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(9, 5, 4, 5),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          QiaoyueIcon(
                            QiaoyueIcons.writingBlock,
                            size: 14,
                            color: qy.ink,
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                height: 16 / 12,
                                fontWeight: FontWeight.w500,
                                color: qy.ink,
                              ),
                            ),
                          ),
                          if (result.candidates.length > 1 || selected == null)
                            Padding(
                              padding: const EdgeInsets.only(left: 4),
                              child: QiaoyueIcon(
                                QiaoyueIcons.chevronDown,
                                size: 12,
                                color: qy.ink2,
                              ),
                            ),
                          const SizedBox(width: 2),
                          InkResponse(
                            radius: 14,
                            onTap: onDismiss,
                            child: Padding(
                              padding: const EdgeInsets.all(3),
                              child: QiaoyueIcon(
                                QiaoyueIcons.close,
                                size: 12,
                                color: qy.ink2,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (showPolishPresets && selected != null && onApplyPreset != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final preset in _presets)
                    InkWell(
                      borderRadius: AppRadius.innerAll,
                      onTap: () => onApplyPreset!(preset),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: qy.bg,
                          borderRadius: AppRadius.innerAll,
                          border: Border.all(color: qy.line),
                        ),
                        child: Text(
                          preset,
                          style: TextStyle(
                            fontSize: 11,
                            height: 16 / 11,
                            color: qy.ink2,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  void _openCandidatePicker(BuildContext context) {
    final qy = context.qy;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) => AppSheet(
        title: '选择关联草稿',
        scrollableChild: false,
        fitContent: true,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final c in result.candidates)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: QiaoyueIcon(
                  QiaoyueIcons.writingBlock,
                  size: 16,
                  color: qy.ink,
                ),
                title: Text(
                  c.displayTitle,
                  style: TextStyle(fontSize: 14, color: qy.ink),
                ),
                subtitle: Text(
                  '${c.activeVersionId}${c.hasLocalEdits ? ' · 已手改' : ''}',
                  style: TextStyle(fontSize: 12, color: qy.ink2),
                ),
                trailing: result.selected?.compositeKey == c.compositeKey
                    ? QiaoyueIcon(QiaoyueIcons.confirm, size: 16, color: qy.ink)
                    : null,
                onTap: () {
                  Navigator.of(sheetCtx).pop();
                  onSelectCandidate(c);
                },
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}
