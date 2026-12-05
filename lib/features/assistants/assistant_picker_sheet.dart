import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_option_sheet.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/assistant.dart';
import '../chat/chat_controller.dart';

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
      subtitle: '决定本次会话的系统提示词与默认模型',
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

  String _monogram(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return '助';
    if (trimmed == '相月') return '月';
    return String.fromCharCode(trimmed.runes.first).toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final prompt = assistant.systemPrompt.trim();
    return Semantics(
      button: true,
      selected: selected,
      label: assistant.name,
      child: QiaoyueSettingsRow(
        key: ValueKey('assistant-option-${assistant.id}'),
        leading: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: selected ? qy.accent : qy.ink3,
            borderRadius: AppRadius.innerAll,
          ),
          alignment: Alignment.center,
          child: Text(
            _monogram(assistant.name),
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: selected ? qy.onAccent : qy.surface,
            ),
          ),
        ),
        title: assistant.name,
        subtitle: prompt.isEmpty ? '未设置系统提示词' : prompt,
        trailing: selected
            ? Icon(LucideIcons.check, size: 18, color: qy.accent)
            : null,
        showChevron: false,
        onTap: onTap,
      ),
    );
  }
}
