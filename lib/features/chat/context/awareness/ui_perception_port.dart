import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../../data/models/chat_message.dart';
import '../../../../data/models/message_part.dart';
import '../../../../data/models/tool_call_record.dart';
import '../../../../data/repositories/conversation_repository.dart';
import '../../../../data/repositories/generated_ui_repository.dart';
import '../../../generative_ui/engine/ui_branch_topology.dart';
import '../../../generative_ui/engine/ui_state_perception.dart';
import '../../../generative_ui/models/ui_state_record.dart';

part 'ui_perception_port.g.dart';

/// 面向生成式 UI 的可感知字段快照契约（单向端口，避免功能模块间循环依赖）。
///
/// 职责边界：
/// - 输入：当前会话 ID 与当轮查询文本；
/// - 输出：当前会话中可被模型感知的生成式 UI 状态字段快照列表；
/// - 副作用：仅只读查询当前活跃分支的生成式 UI 块与持久化交互状态。
class UiPerceptionSnapshotField {
  const UiPerceptionSnapshotField({
    required this.id,
    required this.widgetType,
    required this.label,
    required this.summaryText,
    required this.version,
    this.relevance = 0.72,
    this.updatedAt,
  });

  final String id;
  final String widgetType;
  final String label;
  final String summaryText;
  final String version;
  final double relevance;
  final DateTime? updatedAt;
}

/// 生成式 UI 状态感知提供者抽象端口；测试可通过 Riverpod override 替换为桩实现。
abstract interface class UiPerceptionContextProvider {
  Future<List<UiPerceptionSnapshotField>> snapshotFor({
    required String conversationId,
    required String query,
  });
}

/// 默认空实现（用于单元测试或无需生成式 UI 状态感知的场景）。
class EmptyUiPerceptionContextProvider implements UiPerceptionContextProvider {
  const EmptyUiPerceptionContextProvider();

  @override
  Future<List<UiPerceptionSnapshotField>> snapshotFor({
    required String conversationId,
    required String query,
  }) async => const [];
}

/// 生产级生成式 UI 状态感知适配器：直接从当前活跃分支与 `generated_ui_states` 读取有效交互状态，
/// 复用 [UiBranchTopology] 与 [UiStatePerceptionEngine] 的筛选和脱敏语义，并避免重复注入本轮已冻结的界面快照。
class DatabaseUiPerceptionContextProvider
    implements UiPerceptionContextProvider {
  const DatabaseUiPerceptionContextProvider({
    required this.loadConversations,
    required this.loadUiStates,
  });

  final Future<ConversationRepository> Function() loadConversations;
  final Future<GeneratedUiRepository> Function() loadUiStates;

  @override
  Future<List<UiPerceptionSnapshotField>> snapshotFor({
    required String conversationId,
    required String query,
  }) async {
    final conversations = await loadConversations();
    final thread = await conversations.getThread(conversationId);
    if (thread == null || thread.branch.isEmpty) return const [];

    final hasGeneratedUi = thread.branch.any(
      (m) =>
          m.role == ChatRole.assistant &&
          m.parts.any((p) => p is GeneratedUiPart),
    );
    if (!hasGeneratedUi) return const [];

    final uiRepo = await loadUiStates();
    final stateRecords = await uiRepo.listByConversation(
      conversationId,
      branchScopeKey: thread.activeBranchId,
    );
    final toolCallIds = <String>{
      for (final m in thread.branch)
        for (final p in m.parts)
          if (p is ToolCallPart) p.toolCallId,
    };
    final branchToolCalls = toolCallIds.isEmpty
        ? const <String, ToolCallRecord>{}
        : await conversations.toolCallsByIds(toolCallIds);

    final topology = UiBranchTopology.build(
      branchMessages: thread.branch,
      stateRecords: stateRecords,
      branchToolCalls: branchToolCalls,
    );
    if (topology.perceptionCandidates.isEmpty) return const [];

    // 若本轮最新用户消息已经由输入栏附带了某界面的冻结快照，不再在动态参考段重复注入同一界面。
    final alreadyFrozenUiIds = <String>{};
    final latestUser = thread.branch
        .where((m) => m.role == ChatRole.user)
        .lastOrNull;
    if (latestUser != null) {
      for (final part in latestUser.parts.whereType<UiEventPart>()) {
        if (part.kind != UiEventKind.stateSnapshot) continue;
        if (part.uiId.isNotEmpty) alreadyFrozenUiIds.add(part.uiId);
        for (final field in part.fields) {
          if (field.uiId != null && field.uiId!.isNotEmpty) {
            alreadyFrozenUiIds.add(field.uiId!);
          }
        }
      }
    }

    final evaluated = UiStatePerceptionEngine().evaluate(
      candidates: topology.perceptionCandidates,
      draftText: query,
    );
    final fields = <UiPerceptionSnapshotField>[];
    for (final block in evaluated) {
      if (!block.included || block.submitted || block.activeFieldCount <= 0) {
        continue;
      }
      if (alreadyFrozenUiIds.contains(block.uiId)) continue;
      final activeFields = [
        for (final f in block.fields)
          if (!f.excluded) f,
      ];
      if (activeFields.isEmpty) continue;
      final chunks = <String>[
        for (final f in activeFields)
          if (f.derived)
            '${f.label} ${f.currentText}（派生）'
          else if (f.changed && f.initialText != null)
            '${f.label} ${f.initialText} → ${f.currentText}'
          else
            '${f.label} ${f.currentText}',
      ];
      final relevance = switch (block.reason) {
        UiPerceptionReason.manual => 0.92,
        UiPerceptionReason.relevant => 0.84,
        UiPerceptionReason.recent => 0.72,
        _ => 0.65,
      };
      fields.add(
        UiPerceptionSnapshotField(
          id: block.blockId,
          widgetType: block.formLabel,
          label: block.title,
          summaryText: chunks.join('；'),
          version:
              'r${block.revision}:${block.updatedAt.millisecondsSinceEpoch}',
          relevance: relevance,
          updatedAt: block.updatedAt,
        ),
      );
    }
    return fields;
  }
}

@Riverpod(keepAlive: true)
UiPerceptionContextProvider uiPerceptionContextProvider(Ref ref) =>
    DatabaseUiPerceptionContextProvider(
      loadConversations: () => ref.read(conversationRepositoryProvider.future),
      loadUiStates: () => ref.read(generatedUiRepositoryProvider.future),
    );
