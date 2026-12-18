import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/error/failure.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_option_sheet.dart';
import '../../core/widgets/app_sheet.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/conversation_mode.dart';
import 'default_conversation_mode_controller.dart';

QiaoyueIconData conversationModeIcon(ConversationMode mode) => switch (mode) {
  ConversationMode.chat => QiaoyueIcons.chatMode,
  ConversationMode.agent => QiaoyueIcons.agentMode,
};

/// 巧月「默认对话模式」底板：设置首页与设置搜索共用，修改后仅影响普通新开会话。
Future<void> showDefaultConversationModeSheet(
  BuildContext context,
  WidgetRef ref,
) async {
  final current = ref.read(defaultConversationModeControllerProvider);
  final selected = await showAppOptionSheet<ConversationMode>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) {
      final qy = sheetContext.qy;
      return AppSheet(
        title: '默认对话模式',
        subtitle: '普通新开会话默认采用此模式；项目会话默认 Agent，已有会话不受影响',
        scrollableChild: false,
        fitContent: true,
        child: QiaoyueGroupedCard(
          children: [
            for (final option in ConversationMode.values)
              ColoredBox(
                color: option == current ? qy.sel : Colors.transparent,
                child: QiaoyueSettingsRow(
                  key: ValueKey('default-conversation-mode-${option.name}'),
                  icon: conversationModeIcon(option),
                  title: option.label,
                  subtitle: option.description,
                  trailingText: option == current ? '当前' : null,
                  showChevron: false,
                  onTap: () => Navigator.of(sheetContext).pop(option),
                ),
              ),
          ],
        ),
      );
    },
  );
  if (selected == null || selected == current || !context.mounted) return;
  try {
    await ref
        .read(defaultConversationModeControllerProvider.notifier)
        .setDefaultMode(selected);
  } catch (error) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      buildAppSnackBar(
        content: Text(error is Failure ? error.userMessage : '默认对话模式保存失败，请重试'),
      ),
    );
  }
}
