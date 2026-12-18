import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/widgets/app_bottom_bar.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/app_scaffold.dart';
import '../../../core/widgets/icons/icons.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../core/widgets/settings_list_motion.dart';
import '../../../data/models/assistant.dart';
import '../chat/chat_controller.dart';
import '../chat/context/prompt_assembly.dart';
import 'assistant_display_helpers.dart';

/// 巧月助手列表：标识徽章、简介与实时配置摘要以及「当前」茜色状态徽章。
class AssistantsPage extends ConsumerWidget {
  const AssistantsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final assistantsAsync = ref.watch(assistantsProvider);
    final currentId = ref
        .watch(currentAssistantProvider(ref.watch(activeConversationProvider)))
        ?.id;

    return AppScaffold(
      title: '助手',
      actions: [
        IconButton(
          tooltip: '新建助手',
          onPressed: () => context.push('/assistants/new'),
          icon: const QiaoyueIcon(QiaoyueIcons.add),
        ),
      ],
      bottomBar: AppBottomBar(
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 688),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                key: const ValueKey('add-assistant'),
                style: AppControlStyle.inkPrimary(context),
                onPressed: () => context.push('/assistants/new'),
                icon: const QiaoyueIcon(QiaoyueIcons.add, size: 18),
                label: const Text('新建助手'),
              ),
            ),
          ),
        ),
      ),
      body: assistantsAsync.when(
        skipLoadingOnReload: true,
        data: (assistants) =>
            _AssistantList(assistants: assistants, currentId: currentId),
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
  const _AssistantList({required this.assistants, this.currentId});

  final List<Assistant> assistants;
  final String? currentId;

  @override
  Widget build(BuildContext context) {
    if (assistants.isEmpty) {
      return const AppEmptyState(
        title: '还没有助手',
        message: '新建一个助手，为它设定身份、默认模型与能力。',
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
              ),
          ],
        ),
      ],
    );
  }
}

class _AssistantRow extends StatelessWidget {
  const _AssistantRow({required this.assistant, required this.current});

  final Assistant assistant;
  final bool current;

  String _subtitle() {
    final bio = assistant.bio.trim();
    final prompt = assistant.systemPrompt.trim();
    final mergedPersona = mergeAssistantIdentityAndPersona(
      assistant.identity,
      assistant.persona,
    );
    final selection = assistant.defaultModelSelection;
    if (bio.isEmpty &&
        prompt.isEmpty &&
        mergedPersona.isEmpty &&
        selection == null &&
        assistant.mcpServerIds.isEmpty &&
        assistant.skillIds.isEmpty) {
      return '还没有系统提示词';
    }
    final summaryBio = bio.isNotEmpty
        ? bio
        : deriveAssistantBioFromPersona(mergedPersona);
    final parts = <String>[
      if (summaryBio.isNotEmpty) summaryBio,
      selection == null ? '默认模型：跟随当前选择' : '默认模型：${selection.modelId}',
      if (assistant.mcpServerIds.isNotEmpty)
        '${assistant.mcpServerIds.length} 个 MCP',
      if (assistant.skillIds.isNotEmpty)
        '${assistant.skillIds.length} 个 Skills',
    ];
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
      showChevron: !current,
      onTap: () => context.push('/assistants/${assistant.id}'),
    );
  }
}
