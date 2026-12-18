import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/error/failure.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_menu_anchor.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/icons/icons.dart';
import '../../data/models/conversation_mode.dart';
import '../settings/default_conversation_mode_sheet.dart';
import 'chat_controller.dart';

/// 聊天顶栏紧凑 `Chat / Agent` 对话模式切换菜单。
///
/// 视觉遵循 DESIGN.md §6：高 32dp 圆角 8 胶囊，外层保证 ≥ 44dp 触控区，无按压缩放。
/// 运行中允许切换，成功后轻提示「下次回复生效」，不改动当前运行快照与权限模式。
class ConversationModeMenu extends ConsumerStatefulWidget {
  const ConversationModeMenu({super.key});

  @override
  ConsumerState<ConversationModeMenu> createState() =>
      _ConversationModeMenuState();
}

class _ConversationModeMenuState extends ConsumerState<ConversationModeMenu> {
  final _menu = MenuController();
  final _focus = FocusNode();
  bool _saving = false;

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  Future<void> _select(ConversationMode mode) async {
    if (_saving) return;
    final current = ref.read(conversationModeProvider).value;
    if (current == mode) return;
    setState(() => _saving = true);
    try {
      final runningNow = await ref
          .read(chatControllerProvider.notifier)
          .setConversationMode(mode);
      if (!mounted) return;
      if (runningNow) {
        ScaffoldMessenger.of(context).showSnackBar(
          buildAppSnackBar(content: Text('已切换为 ${mode.label}，下次回复生效')),
        );
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        buildAppSnackBar(
          content: Text(error is Failure ? error.userMessage : '切换对话模式失败，请重试'),
        ),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final modeAsync = ref.watch(conversationModeProvider);
    final mode = modeAsync.value;
    final enabled = !_saving && mode != null;

    return AppMenuAnchor(
      controller: _menu,
      childFocusNode: _focus,
      alignmentOffset: const Offset(0, 6),
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(qy.surface),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        shadowColor: WidgetStatePropertyAll(qy.shadow),
        elevation: const WidgetStatePropertyAll(8),
        padding: const WidgetStatePropertyAll(EdgeInsets.all(6)),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: AppRadius.cardAll,
            side: BorderSide(color: qy.line),
          ),
        ),
      ),
      menuChildren: [
        for (final option in ConversationMode.values)
          _ConversationModeOption(
            option: option,
            selected: option == mode,
            onTap: () {
              _menu.close();
              unawaited(_select(option));
            },
          ),
      ],
      builder: (context, controller, child) {
        final activeMode = mode ?? ConversationMode.chat;
        return Tooltip(
          message: '切换对话模式（Chat / Agent）',
          child: SizedBox(
            height: 44,
            child: Center(
              child: Material(
                color: qy.tag,
                shape: RoundedRectangleBorder(
                  borderRadius: AppRadius.tagAll,
                  side: BorderSide(color: qy.line),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: const ValueKey('chat-conversation-mode-button'),
                  focusNode: _focus,
                  onTap: enabled
                      ? () => controller.isOpen
                            ? controller.close()
                            : controller.open()
                      : null,
                  child: SizedBox(
                    height: 30,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          QiaoyueIcon(
                            conversationModeIcon(activeMode),
                            size: 14,
                            color: enabled ? qy.ink : qy.ink2,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            activeMode.label,
                            key: const ValueKey('chat-conversation-mode-label'),
                            style: TextStyle(
                              fontSize: 12,
                              height: 16 / 12,
                              fontWeight: FontWeight.w600,
                              color: enabled ? qy.ink : qy.ink2,
                            ),
                          ),
                          const SizedBox(width: 2),
                          QiaoyueIcon(
                            QiaoyueIcons.chevronDown,
                            size: 12,
                            color: qy.ink2,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _ConversationModeOption extends StatelessWidget {
  const _ConversationModeOption({
    required this.option,
    required this.selected,
    required this.onTap,
  });

  final ConversationMode option;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Material(
      color: selected ? qy.sel : Colors.transparent,
      borderRadius: AppRadius.innerAll,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: ValueKey('conversation-mode-option-${option.name}'),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 216, maxWidth: 264),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            child: Row(
              children: [
                QiaoyueIcon(
                  conversationModeIcon(option),
                  size: 18,
                  color: selected ? qy.ink : qy.ink2,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        option.label,
                        style: TextStyle(
                          fontSize: 14,
                          height: 20 / 14,
                          fontWeight: FontWeight.w600,
                          color: qy.ink,
                        ),
                      ),
                      Text(
                        option.description,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          height: 17 / 12,
                          color: qy.ink2,
                        ),
                      ),
                    ],
                  ),
                ),
                if (selected) ...[
                  const SizedBox(width: 8),
                  QiaoyueIcon(QiaoyueIcons.confirm, size: 16, color: qy.accent),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
