import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_bottom_bar.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/app_list_skeleton.dart';
import '../../../core/widgets/app_scaffold.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/assistant.dart';
import '../chat/chat_controller.dart';

/// 巧月助手列表：首字徽章、实时配置摘要与「当前」茜色状态徽章。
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
          icon: const Icon(LucideIcons.plus),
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
                icon: const Icon(LucideIcons.plus, size: 18),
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
        loading: () => const AppListSkeleton(label: '正在读取助手'),
        error: (error, _) => AppEmptyState(
          icon: LucideIcons.circleAlert,
          title: '无法读取助手',
          message: error is Failure ? error.userMessage : '读取助手失败。',
          action: FilledButton.icon(
            style: AppControlStyle.inkPrimary(context, compact: true),
            onPressed: () => ref.invalidate(assistantsProvider),
            icon: const Icon(LucideIcons.rotateCw, size: 16),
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
    final qy = context.qy;
    if (assistants.isEmpty) {
      return const AppEmptyState(
        title: '还没有助手',
        message: '新建一个助手，为它写系统提示词并选定默认模型。',
      );
    }
    return ListView(
      key: const ValueKey('assistants-list'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Text(
            '助手决定系统提示词、默认模型，以及能用哪些工具和记忆。',
            style: TextStyle(fontSize: 13, height: 20 / 13, color: qy.ink2),
          ),
        ),
        const SizedBox(height: 10),
        QiaoyueGroupedCard(
          children: [
            for (final assistant in assistants)
              _AssistantRow(
                assistant: assistant,
                current: assistant.id == currentId,
              ),
          ],
        ),
        const SizedBox(height: 8),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Text(
            '在对话顶栏点助手名，可以随时切换。',
            style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink2),
          ),
        ),
      ],
    );
  }
}

class _AssistantRow extends StatelessWidget {
  const _AssistantRow({required this.assistant, required this.current});

  final Assistant assistant;
  final bool current;

  String _monogram(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return '助';
    if (trimmed == '相月') return '月';
    return String.fromCharCode(trimmed.runes.first).toUpperCase();
  }

  String _subtitle() {
    final prompt = assistant.systemPrompt.trim();
    final selection = assistant.defaultModelSelection;
    if (prompt.isEmpty &&
        selection == null &&
        assistant.mcpServerIds.isEmpty &&
        assistant.skillIds.isEmpty) {
      return '还没有系统提示词';
    }
    final parts = <String>[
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
    final qy = context.qy;
    return QiaoyueSettingsRow(
      key: ValueKey('assistant-${assistant.id}'),
      leading: ExcludeSemantics(
        child: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: current ? qy.accent : qy.ink3,
            borderRadius: AppRadius.innerAll,
          ),
          alignment: Alignment.center,
          child: Text(
            _monogram(assistant.name),
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: current ? qy.onAccent : qy.surface,
            ),
          ),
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
