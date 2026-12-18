import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_option_sheet.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_motion.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/assistant.dart';
import '../chat/chat_controller.dart';
import '../chat/context/prompt_assembly.dart';
import 'assistant_display_helpers.dart';

/// 会话内切换助手；选中后立即作用于当前会话（新会话则作用于下一条消息）。
Future<void> showAssistantPickerSheet(BuildContext context) {
  return showAppOptionSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (context) => const _AssistantPickerSheet(),
  );
}

class _AssistantPickerSheet extends ConsumerWidget {
  const _AssistantPickerSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final qy = context.qy;
    final assistants =
        ref.watch(assistantsProvider).value ?? const <Assistant>[];
    final current = ref.watch(
      currentAssistantProvider(ref.watch(activeConversationProvider)),
    );

    return AppSheet(
      title: '切换助手',
      titleTrailing: TextButton(
        key: const ValueKey('manage-assistants'),
        onPressed: () {
          Navigator.of(context).pop();
          context.push('/assistants');
        },
        style: TextButton.styleFrom(
          foregroundColor: qy.accent,
          minimumSize: const Size(48, 36),
          padding: const EdgeInsets.symmetric(horizontal: 8),
        ),
        child: const Text('管理助手'),
      ),
      child: ListView(
        key: const ValueKey('assistant-options'),
        padding: const EdgeInsets.only(bottom: 12),
        children: [
          QiaoyueGroupedCard(
            children: [
              for (final assistant in assistants)
                _AssistantOption(
                  assistant: assistant,
                  selected: assistant.id == current?.id,
                  onTap: () async {
                    final messenger = ScaffoldMessenger.of(context);
                    final navigator = Navigator.of(context);
                    try {
                      await ref
                          .read(chatControllerProvider.notifier)
                          .selectAssistant(assistant.id);
                    } on Failure catch (error) {
                      messenger.showSnackBar(
                        buildAppSnackBar(content: Text(error.userMessage)),
                      );
                      return;
                    }
                    navigator.pop();
                  },
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _AssistantOption extends StatelessWidget {
  const _AssistantOption({
    required this.assistant,
    required this.selected,
    required this.onTap,
  });

  final Assistant assistant;
  final bool selected;
  final VoidCallback onTap;

  String? _subtitle() {
    final bio = assistant.bio.trim();
    if (bio.isNotEmpty) return bio;
    final derived = deriveAssistantBioFromPersona(
      mergeAssistantIdentityAndPersona(assistant.identity, assistant.persona),
    );
    if (derived.isNotEmpty) return derived;
    final prompt = assistant.systemPrompt.trim();
    if (prompt.isNotEmpty) return prompt;
    final modelId = assistant.defaultModelSelection?.modelId.trim() ?? '';
    return modelId.isEmpty ? null : modelId;
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Semantics(
      button: true,
      selected: selected,
      label: assistant.name,
      child: QiaoyueSettingsRow(
        key: ValueKey('assistant-option-${assistant.id}'),
        leading: ExcludeSemantics(
          child: AssistantAvatarBadge(
            name: assistant.name,
            avatar: assistant.avatar,
            highlighted: selected,
          ),
        ),
        title: assistant.name,
        subtitle: _subtitle(),
        trailing: QiaoyueBounceCheck(selected: selected, color: qy.accent),
        showChevron: false,
        onTap: onTap,
      ),
    );
  }
}
