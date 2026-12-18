import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../data/models/conversation.dart';
import 'chat_controller.dart';
import 'conversation_action_menu.dart';
import 'qiaoyue_thread_rail.dart';
import '../../core/widgets/icons/icons.dart';

class ConversationTile extends ConsumerStatefulWidget {
  const ConversationTile({
    required this.conversation,
    required this.onOpen,
    this.compact = false,
    this.showInlineTime = false,
    this.onDeleted,
    this.onDuplicated,
    this.onClose,
    super.key,
  });

  final Conversation conversation;
  final VoidCallback onOpen;

  /// 单行紧凑样式：用于已按时间细化分组的侧栏列表，省略独立时间副行以压缩行高。
  final bool compact;

  /// 在单行紧凑模式下于右侧展示极简时间（如搜索结果无时间分组时）。
  final bool showInlineTime;
  final VoidCallback? onDeleted;
  final ValueChanged<String>? onDuplicated;
  final VoidCallback? onClose;

  @override
  ConsumerState<ConversationTile> createState() => _ConversationTileState();
}

class _ConversationTileState extends ConsumerState<ConversationTile> {
  final _menuTrigger = ConversationMenuTrigger();

  /// 本行是否是刚置顶后在「置顶」分组里的首次出现：只此一次播放图钉落下。
  bool _playPinOnMount = false;

  Conversation get conversation => widget.conversation;

  @override
  void initState() {
    super.initState();
    _playPinOnMount = justPinnedConversations.remove(conversation.id);
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final selected = ref.watch(
      activeConversationProvider.select(
        (active) => active.conversationId == conversation.id,
      ),
    );
    final phase = ref.watch(
      chatControllerProvider.select(
        (state) => state.conversationPhase(conversation.id),
      ),
    );
    final isCompleted = ref.watch(
      chatControllerProvider.select(
        (state) => state.isConversationCompleted(conversation.id),
      ),
    );
    final isActive = phase.isActive;
    final semanticStatus = switch (phase) {
      ConversationActivityPhase.generating => '运行中',
      ConversationActivityPhase.awaitingBackgroundTasks => '等待后台任务',
      ConversationActivityPhase.idle => isCompleted ? '已完成' : null,
    };

    final reduced = AppMotion.reduce(context);
    final compact = widget.compact;

    final leadingBadge = SizedBox(
      width: compact ? 16 : 18,
      child: Center(
        child: AnimatedSwitcher(
          duration: reduced ? Duration.zero : AppMotion.toggleBounce,
          switchInCurve: AppMotion.bounceCurve,
          switchOutCurve: AppMotion.criticalFastReverseCurve,
          transitionBuilder: (child, anim) =>
              ScaleTransition(scale: anim, child: child),
          child: isActive
              ? const QiaoyueLiveDiamondBadge(key: ValueKey('running'))
              : selected
              ? Container(
                  key: const ValueKey('selected'),
                  width: compact ? 7 : 8,
                  height: compact ? 7 : 8,
                  decoration: BoxDecoration(
                    color: qy.accent,
                    shape: BoxShape.circle,
                  ),
                )
              : conversation.pinned
              ? QiaoyueAnimatedIcon.trigger(
                  QiaoyueMotions.pin,
                  key: const ValueKey('pinned'),
                  trigger: null,
                  playOnMount: _playPinOnMount,
                  size: compact ? 12.5 : 13,
                  color: qy.ink2,
                )
              : conversation.isTemporary
              ? QiaoyueIcon(
                  QiaoyueIcons.hide,
                  key: const ValueKey('temporary'),
                  size: compact ? 12.5 : 13,
                  color: qy.ink2,
                )
              : const SizedBox.shrink(key: ValueKey('empty')),
        ),
      ),
    );

    final titleText = Text(
      conversation.title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 14,
        height: 20 / 14,
        fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
        color: qy.ink,
      ),
    );

    return Semantics(
      selected: selected,
      value: semanticStatus,
      child: AnimatedContainer(
        key: ValueKey('conversation-row-${conversation.id}'),
        duration: reduced ? Duration.zero : AppMotion.colorTransition,
        curve: Curves.easeOut,
        decoration: BoxDecoration(
          color: selected ? qy.sel : Colors.transparent,
          borderRadius: AppRadius.innerAll,
        ),
        clipBehavior: Clip.antiAlias,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onLongPress: _menuTrigger.toggle,
            onTap: () {
              FocusScope.of(context).unfocus();
              widget.onOpen();
            },
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: compact ? 40 : 48),
              child: Padding(
                padding: compact
                    ? const EdgeInsets.fromLTRB(8, 0, 2, 0)
                    : const EdgeInsets.fromLTRB(10, 5, 2, 5),
                child: Row(
                  children: [
                    leadingBadge,
                    const SizedBox(width: 6),
                    if (compact) ...[
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: titleText,
                        ),
                      ),
                      if (isActive) ...[
                        const SizedBox(width: 6),
                        Text(
                          phase.isGenerating ? '运行中' : '等待任务',
                          style: TextStyle(
                            fontSize: 11.5,
                            height: 16 / 11.5,
                            fontWeight: FontWeight.w600,
                            color: qy.accent,
                          ),
                        ),
                      ] else if (isCompleted) ...[
                        const SizedBox(width: 6),
                        QiaoyueIcon(
                          QiaoyueIcons.confirm,
                          key: ValueKey(
                            'conversation-completed-${conversation.id}',
                          ),
                          size: 13,
                          color: qy.ready,
                          semanticLabel: '已完成',
                        ),
                      ] else if (widget.showInlineTime) ...[
                        const SizedBox(width: 6),
                        Text(
                          _compactTime(conversation.updatedAt),
                          style: TextStyle(
                            fontSize: 11.5,
                            height: 16 / 11.5,
                            color: qy.ink2,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ] else
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            titleText,
                            const SizedBox(height: 1),
                            Row(
                              children: [
                                if (isActive)
                                  Text(
                                    phase.isGenerating ? '运行中' : '等待后台任务',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      height: 16 / 11.5,
                                      fontWeight: FontWeight.w600,
                                      color: qy.accent,
                                    ),
                                  )
                                else ...[
                                  Text(
                                    _relativeTime(conversation.updatedAt),
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      height: 16 / 11.5,
                                      color: qy.ink2,
                                    ),
                                  ),
                                  if (isCompleted) ...[
                                    const SizedBox(width: 6),
                                    QiaoyueIcon(
                                      QiaoyueIcons.confirm,
                                      key: ValueKey(
                                        'conversation-completed-${conversation.id}',
                                      ),
                                      size: 12,
                                      color: qy.ready,
                                      semanticLabel: '已完成',
                                    ),
                                  ],
                                ],
                              ],
                            ),
                          ],
                        ),
                      ),
                    ConversationActionMenu(
                      conversation: conversation,
                      isRunning: phase.isGenerating,
                      compact: compact,
                      trigger: _menuTrigger,
                      onDeleted: widget.onDeleted,
                      onDuplicated: widget.onDuplicated,
                      onClose: widget.onClose,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  static String _relativeTime(DateTime time) {
    final diff = DateTime.now().difference(time);
    if (diff.inMinutes < 1) return '刚刚';
    if (diff.inHours < 1) return '${diff.inMinutes} 分钟前';
    if (diff.inDays < 1) return '${diff.inHours} 小时前';
    if (diff.inDays < 7) return '${diff.inDays} 天前';
    return '${time.month}月${time.day}日';
  }

  static String _compactTime(DateTime time) {
    final now = DateTime.now();
    final local = time.toLocal();
    final todayStart = DateTime(now.year, now.month, now.day);
    final yesterdayStart = DateTime(now.year, now.month, now.day - 1);
    if (!local.isBefore(todayStart)) {
      final hh = local.hour.toString().padLeft(2, '0');
      final mm = local.minute.toString().padLeft(2, '0');
      return '$hh:$mm';
    }
    if (!local.isBefore(yesterdayStart)) return '昨天';
    if (local.year == now.year) return '${local.month}/${local.day}';
    final yy = (local.year % 100).toString().padLeft(2, '0');
    return '$yy/${local.month}/${local.day}';
  }
}
