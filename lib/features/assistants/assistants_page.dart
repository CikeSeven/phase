import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/error/failure.dart';
import '../../core/theme/app_control_style.dart';
import '../../core/widgets/app_empty_state.dart';
import '../../core/widgets/app_scaffold.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../core/widgets/settings_list_motion.dart';
import '../../data/models/assistant.dart';
import '../../data/models/memory_entry.dart';
import '../../data/repositories/memory_repository.dart';
import '../chat/chat_controller.dart';
import '../chat/context/prompt_assembly.dart';
import 'assistant_display_helpers.dart';

/// 巧月助手列表：标识徽章、简介与实时配置/专属记忆摘要以及「当前」茜色状态徽章。
class AssistantsPage extends ConsumerWidget {
  const AssistantsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final assistantsAsync = ref.watch(assistantsProvider);
    final currentId = ref
        .watch(currentAssistantProvider(ref.watch(activeConversationProvider)))
        ?.id;
    final memories = ref.watch(memoriesProvider).value ?? const [];
    final now = DateTime.now();
    final memoryCountByAssistant = <String, int>{};
    for (final entry in memories) {
      if (entry.scopeType != MemoryScopeType.assistant ||
          !entry.enabled ||
          entry.isExpiredAt(now)) {
        continue;
      }
      final ownerId = entry.ownerId ?? entry.assistantId;
      if (ownerId == null || ownerId.isEmpty) continue;
      memoryCountByAssistant[ownerId] =
          (memoryCountByAssistant[ownerId] ?? 0) + 1;
    }

    return AppScaffold(
      title: '助手',
      actions: [
        IconButton(
          key: const ValueKey('add-assistant'),
          tooltip: '新建助手',
          onPressed: () => context.push('/assistants/new'),
          icon: const QiaoyueIcon(QiaoyueIcons.add),
        ),
      ],
      body: assistantsAsync.when(
        skipLoadingOnReload: true,
        data: (assistants) => _AssistantList(
          assistants: assistants,
          currentId: currentId,
          memoryCountByAssistant: memoryCountByAssistant,
        ),
        loading: () => const SettingsLoading('正在读取助手'),
        error: (error, _) => AppEmptyState(
          icon: QiaoyueIcons.error,
          title: '无法读取助手',
          message: error is Failure ? error.userMessage : '读取助手失败。',
          action: FilledButton.icon(
            style: AppControlStyle.inkPrimary(context, compact: true),
            onPressed: () => ref.invalidate(assistantsProvider),
            icon: const QiaoyueIcon(QiaoyueIcons.retry, size: 16),
            label: const Text('重试'),
          ),
        ),
      ),
    );
  }
}

class _AssistantList extends StatelessWidget {
  const _AssistantList({
    required this.assistants,
    required this.memoryCountByAssistant,
    this.currentId,
  });

  final List<Assistant> assistants;
  final Map<String, int> memoryCountByAssistant;
  final String? currentId;

  @override
  Widget build(BuildContext context) {
    if (assistants.isEmpty) {
      return AppEmptyState(
        icon: QiaoyueIcons.assistant,
        title: '还没有助手',
        message: '新建一个助手，为它设定身份、默认模型与能力。',
        action: FilledButton.icon(
          style: AppControlStyle.inkPrimary(context),
          onPressed: () => context.push('/assistants/new'),
          icon: const QiaoyueIcon(QiaoyueIcons.add, size: 18),
          label: const Text('新建助手'),
        ),
      );
    }
    return settingsListView(
      key: const ValueKey('assistants-list'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        QiaoyueGroupedCard(
          children: [
            for (final assistant in assistants)
              _AssistantRow(
                assistant: assistant,
                current: assistant.id == currentId,
                memoryCount: memoryCountByAssistant[assistant.id] ?? 0,
              ),
          ],
        ),
      ],
    );
  }
}

class _AssistantRow extends StatelessWidget {
  const _AssistantRow({
    required this.assistant,
    required this.current,
    required this.memoryCount,
  });

  final Assistant assistant;
  final bool current;
  final int memoryCount;

  String _subtitle() {
    final bio = assistant.bio.trim();
    final prompt = assistant.systemPrompt.trim();
    final mergedPersona = mergeAssistantIdentityAndPersona(
      assistant.identity,
      assistant.persona,
    );
    final selection = assistant.defaultModelSelection;
    final summaryBio = bio.isNotEmpty
        ? bio
        : deriveAssistantBioFromPersona(mergedPersona);
    final parts = <String>[
      if (summaryBio.isNotEmpty) summaryBio,
      if (assistant.conversationPrivacyEnabled) '对话隐私',
      if (selection != null)
        '默认模型：${selection.modelId}'
      else if (summaryBio.isEmpty &&
          !assistant.conversationPrivacyEnabled &&
          prompt.isNotEmpty &&
          memoryCount == 0 &&
          assistant.mcpServerIds.isEmpty &&
          assistant.skillIds.isEmpty)
        '默认模型：跟随当前选择',
      if (memoryCount > 0) '$memoryCount 条记忆',
      if (assistant.skillIds.isNotEmpty) '${assistant.skillIds.length} 个 Skill',
      if (assistant.mcpServerIds.isNotEmpty)
        '${assistant.mcpServerIds.length} 个 MCP',
    ];
    if (parts.isEmpty) {
      return '默认配置 · 跟随当前模型';
    }
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    return QiaoyueSettingsRow(
      key: ValueKey('assistant-${assistant.id}'),
      leading: ExcludeSemantics(
        child: AssistantAvatarBadge(
          name: assistant.name,
          avatar: assistant.avatar,
          highlighted: current,
        ),
      ),
      title: assistant.name,
      subtitle: _subtitle(),
      trailing: current
          ? const QiaoyueStatusPill(
              key: ValueKey('assistant-current-badge'),
              label: '当前',
              tone: QiaoyuePillTone.progress,
            )
          : null,
      showChevron: true,
      onTap: () => context.push('/assistants/${assistant.id}'),
    );
  }
}
