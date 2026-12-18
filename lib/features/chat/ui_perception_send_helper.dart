import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/chat_message.dart';
import '../../data/models/message_part.dart';
import '../../data/models/personalization.dart';
import '../../data/repositories/generated_ui_repository.dart';
import '../../data/repositories/personalization_repository.dart';
import '../generative_ui/engine/ui_branch_topology.dart';
import '../generative_ui/state/ui_perception_controller.dart';
import 'chat_controller.dart';

/// 统一冻结当前会话中「自上次发送后有新更新」或「手动引用」的生成式 UI 状态快照。
///
/// 供输入栏发送与卡片直接发送选项（followup）共用，并合并内存实时状态以消除 160ms 防抖落库竞态。
List<UiEventPart> freezeUiPerceptionEventsForSend(
  WidgetRef ref,
  String conversationId,
) {
  final thread = ref.read(conversationThreadProvider(conversationId)).value;
  if (thread == null) return const [];
  final hasAnyUi = thread.branch.any(
    (m) => m.parts.any((p) => p is GeneratedUiPart),
  );
  if (!hasAnyUi) return const [];

  final global = ref.read(personalizationSettingsProvider).value;
  final active = ref.read(activeConversationProvider);
  final assistant = ref.read(currentAssistantProvider(active));
  final enabled = resolveEffectiveContextPolicy(
    global: global ?? const GlobalPersonalizationSettings(),
    assistantPolicy: assistant?.contextPolicy,
    legacyAssistantMemoryScope: assistant?.memoryScope,
    isTemporarySession: thread.conversation.isTemporary,
    sessionPolicy: thread.conversation.sessionContextPolicy,
    hasProject: thread.conversation.projectId != null,
  ).uiPerceptionEnabled;
  if (!enabled) return const [];

  final notifier = ref.read(
    uiPerceptionControllerProvider(conversationId).notifier,
  );
  final persistedStates =
      ref
          .read(
            conversationUiStatesProvider(
              conversationId,
              branchScopeKey: thread.activeBranchId,
            ),
          )
          .value ??
      const {};
  final uiStates = notifier.mergeStateRecords(persistedStates);
  final topology = UiBranchTopology.build(
    branchMessages: thread.branch,
    stateRecords: uiStates,
  );
  if (topology.perceptionCandidates.isEmpty) return const [];

  final lastUserAt = _latestUserTimestamp(thread.branch);
  final frozen = notifier.freezeUpdatesAndReset(
    topology.perceptionCandidates,
    updatedAfter: lastUserAt,
  );
  if (frozen.isEmpty) return const [];

  final label = frozen.uiCount == 1
      ? '${frozen.blocks.first.title} · ${frozen.fieldCount} 项'
      : '${frozen.uiCount} 个界面 · ${frozen.fieldCount} 项';
  return [
    UiEventPart(
      kind: UiEventKind.stateSnapshot,
      uiId: frozen.blocks.first.uiId,
      title: label,
      fields: [
        for (final b in frozen.blocks)
          for (final f in b.fields)
            if (!f.excluded)
              UiEventField(
                label: frozen.uiCount > 1 ? '${b.title} · ${f.label}' : f.label,
                value: f.currentText,
                initialValue: f.initialText,
                uiTitle: b.title,
                uiId: b.uiId,
                revision: b.revision,
                derived: f.derived,
              ),
      ],
      observationText: frozen.observationText,
      frozenAt: frozen.frozenAt,
      uiCount: frozen.uiCount,
      fieldCount: frozen.fieldCount,
    ),
  ];
}

DateTime? _latestUserTimestamp(List<ChatMessage> branch) {
  DateTime? latest;
  for (final message in branch) {
    if (message.role != ChatRole.user) continue;
    if (latest == null || message.createdAt.isAfter(latest)) {
      latest = message.createdAt;
    }
    for (final part in message.parts.whereType<UiEventPart>()) {
      final frozenAt = part.frozenAt;
      if (frozenAt != null && (latest == null || frozenAt.isAfter(latest))) {
        latest = frozenAt;
      }
    }
  }
  return latest;
}
