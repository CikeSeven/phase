import 'package:flutter/material.dart';

import '../../../data/models/attachment.dart';
import '../../../data/models/message_part.dart';
import '../../../data/models/tool_call_record.dart';
import '../../chat/qiaoyue_thread_rail.dart';
import '../engine/ui_branch_topology.dart';
import '../models/ui_action.dart';
import '../models/ui_document.dart';
import '../models/ui_state_record.dart';
import '../state/ui_block_controller.dart';
import 'ui_block_host.dart';

/// 会话页向下传递生成式 UI 拓扑、分支持久化状态与宿主动作回调的作用域。
class GenerativeUiChatScope extends InheritedWidget {
  const GenerativeUiChatScope({
    required this.conversationId,
    required this.branchScopeKey,
    required this.topology,
    required this.stateRecords,
    required this.branchToolCalls,
    this.isToolDataLoading = false,
    required this.attachments,
    this.onPersistState,
    this.onLiveStateChanged,
    this.onSubmitEvent,
    this.onFollowup,
    this.onReferenceUi,
    this.onExecuteToolAction,
    this.onSendToolFeedback,
    this.onJumpToBlock,
    this.onViewToolCall,
    this.onRegenerate,
    this.onRegenerateMessage,
    required super.child,
    super.key,
  });

  final String conversationId;
  final String branchScopeKey;
  final UiBranchTopology topology;
  final Map<String, GeneratedUiStateRecord> stateRecords;
  final Map<String, ToolCallRecord> branchToolCalls;
  final bool isToolDataLoading;
  final Map<String, Attachment> attachments;
  final Future<void> Function(GeneratedUiStateRecord record)? onPersistState;
  final void Function(GeneratedUiStateRecord record)? onLiveStateChanged;
  final void Function(UiEventPart event)? onSubmitEvent;
  final void Function(String prompt)? onFollowup;
  final void Function(String uiId)? onReferenceUi;
  final UiToolExecutionCallback? onExecuteToolAction;
  final void Function(UiEventPart event)? onSendToolFeedback;
  final void Function(String targetBlockId)? onJumpToBlock;
  final void Function(String toolCallId)? onViewToolCall;
  final VoidCallback? onRegenerate;
  final void Function(String messageId)? onRegenerateMessage;

  static GenerativeUiChatScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<GenerativeUiChatScope>();

  @override
  bool updateShouldNotify(GenerativeUiChatScope oldWidget) =>
      conversationId != oldWidget.conversationId ||
      branchScopeKey != oldWidget.branchScopeKey ||
      topology != oldWidget.topology ||
      stateRecords != oldWidget.stateRecords ||
      branchToolCalls != oldWidget.branchToolCalls ||
      isToolDataLoading != oldWidget.isToolDataLoading ||
      attachments != oldWidget.attachments;
}

/// 将 [UiBlockHost] 接入巧月左侧丝线轨道：
/// - `inline` 形态不落结（`QiaoyueKnotKind.none`），直接落画布
/// - `panel` / `card` 形态按当前生命周期落对应方结（`uiDone`/`uiStreaming`/`uiConfirming`/`uiSuperseded`/`toolFailed`）
class GenerativeUiRailRow extends StatelessWidget {
  const GenerativeUiRailRow({
    required this.part,
    required this.conversationId,
    required this.messageId,
    required this.topLine,
    required this.bottomLine,
    this.animateEntrance = false,
    super.key,
  });

  final GeneratedUiPart part;
  final String conversationId;
  final String messageId;
  final QiaoyueLineTone topLine;
  final QiaoyueLineTone bottomLine;
  final bool animateEntrance;

  static QiaoyueKnotKind resolveKnotKind({
    required GeneratedUiPart part,
    UiBlockTopologyEntry? topology,
    GeneratedUiStateRecord? record,
  }) {
    final form = topology?.doc.form ?? uiFormFromName(part.form);
    if (form == UiForm.inline &&
        part.status == GeneratedUiStatus.ready &&
        !(topology?.doc.hasFatalError ?? false)) {
      return QiaoyueKnotKind.none;
    }
    if (part.status == GeneratedUiStatus.streaming) {
      return QiaoyueKnotKind.uiStreaming;
    }
    if (part.status == GeneratedUiStatus.invalid ||
        part.status == GeneratedUiStatus.unsupportedVersion ||
        (topology?.doc.hasFatalError ?? false)) {
      return QiaoyueKnotKind.toolFailed;
    }
    if (part.status == GeneratedUiStatus.cancelled ||
        part.status == GeneratedUiStatus.incomplete) {
      return QiaoyueKnotKind.uiSuperseded;
    }
    if (topology?.isSuperseded == true) {
      return QiaoyueKnotKind.uiSuperseded;
    }
    if (record != null &&
        record.actionStates.values.any(
          (a) => a.phase == UiToolActionPhase.awaitingConfirmation,
        )) {
      return QiaoyueKnotKind.uiConfirming;
    }
    return QiaoyueKnotKind.uiDone;
  }

  @override
  Widget build(BuildContext context) {
    final scope = GenerativeUiChatScope.maybeOf(context);
    final entry = scope?.topology.entryForBlock(part.blockId);
    final record = scope?.stateRecords[part.blockId];
    final prevRecord = entry?.replacesBlockId != null
        ? scope?.stateRecords[entry!.replacesBlockId!]
        : null;
    final prevState = prevRecord?.values;
    final prevUpdatedAt = prevRecord?.updatedAt;
    final knot = resolveKnotKind(part: part, topology: entry, record: record);

    return QiaoyueThreadRow(
      key: ValueKey('ui-rail-${part.blockId}'),
      topLine: topLine,
      bottomLine: bottomLine,
      knot: knot,
      knotY: 26,
      animateEntrance: animateEntrance,
      growHeightOnEntrance: false,
      slideContentOnEntrance: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: UiBlockHost(
          key: ValueKey('ui-host-${part.blockId}'),
          part: part,
          conversationId: scope?.conversationId ?? conversationId,
          messageId: messageId,
          branchScopeKey: scope?.branchScopeKey ?? '',
          topologyEntry: entry,
          persistedRecord: record,
          previousVersionState: prevState,
          previousVersionUpdatedAt: prevUpdatedAt,
          attachments: scope?.attachments ?? const {},
          branchToolCalls: scope?.branchToolCalls ?? const {},
          isToolDataLoading: scope?.isToolDataLoading ?? false,
          onPersistState: scope?.onPersistState,
          onLiveStateChanged: scope?.onLiveStateChanged,
          onSubmitEvent: scope?.onSubmitEvent,
          onFollowup: scope?.onFollowup,
          onReferenceUi: scope?.onReferenceUi,
          onExecuteToolAction: scope?.onExecuteToolAction,
          onSendToolFeedback: scope?.onSendToolFeedback,
          onJumpToBlock: scope?.onJumpToBlock,
          onViewToolCall: scope?.onViewToolCall,
          onRegenerate: scope?.onRegenerateMessage != null
              ? () => scope!.onRegenerateMessage!(messageId)
              : scope?.onRegenerate,
        ),
      ),
    );
  }
}
