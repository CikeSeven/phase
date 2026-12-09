import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_expansion.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import 'chat_message_queue.dart';

/// 从输入栏上半部分背后伸出的待发送队列抽屉。
///
/// 职责边界：
/// - 输入：当前会话的 [queue] 快照、是否正在生成 [isGenerating]、是否禁用操作 [disabled] 与三项行操作回调。
/// - 输出：与 [ChatEditingBanner] 同构的 `user` 浅石底分层面板（顶部 `16dp` 圆角、底部向输入表面后方延伸 `-24dp`），
///   支持整体折展、单条引导发送、撤回编辑框与删除取消，以及暂停态「继续」恢复。
/// - 副作用：无直接业务写操作，全部通过回调交由调用方执行。
class ChatQueueDrawer extends StatefulWidget {
  const ChatQueueDrawer({
    required this.queue,
    required this.isGenerating,
    required this.onSteer,
    required this.onRecall,
    required this.onDelete,
    required this.onResume,
    this.awaitingBackgroundTasks = false,
    this.hidden = false,
    this.disabled = false,
    super.key,
  });

  final ConversationMessageQueueState queue;
  final bool isGenerating;
  final bool awaitingBackgroundTasks;
  final ValueChanged<QueuedChatMessage> onSteer;
  final ValueChanged<QueuedChatMessage> onRecall;
  final ValueChanged<QueuedChatMessage> onDelete;
  final VoidCallback onResume;

  /// 当存在编辑历史消息引用栏时暂时隐去队列抽屉，避免两层后置伸出条重叠。
  final bool hidden;
  final bool disabled;

  @override
  State<ChatQueueDrawer> createState() => _ChatQueueDrawerState();
}

class _ChatQueueDrawerState extends State<ChatQueueDrawer>
    with SingleTickerProviderStateMixin {
  static const _maxListHeight = 168.0;

  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: AppMotion.expansionOpen,
    reverseDuration: AppMotion.menuClose,
    value: _visible ? 1 : 0,
  );
  // 收起采用翻转令牌起手即动；CurvedAnimation 锁定本轮方向，中途反向连续不跳变。
  late final CurvedAnimation _height = CurvedAnimation(
    parent: _controller,
    curve: AppMotion.criticalCurve,
    reverseCurve: AppMotion.criticalFastReverseCurve,
  );
  late final CurvedAnimation _fade = CurvedAnimation(
    parent: _controller,
    curve: const Interval(0, 1 / 2.2, curve: Curves.easeOut),
    reverseCurve: const Interval(1 - 1 / 2.2, 1, curve: Curves.easeIn),
  );

  ConversationMessageQueueState _displayedQueue =
      const ConversationMessageQueueState();
  bool _expanded = true;
  bool _reduced = false;

  bool get _visible => !widget.hidden && widget.queue.isNotEmpty;

  @override
  void initState() {
    super.initState();
    if (widget.queue.isNotEmpty) {
      _displayedQueue = widget.queue;
    }
    _controller.addStatusListener(_onStatusChanged);
  }

  void _onStatusChanged(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && !_visible && mounted) {
      setState(() => _displayedQueue = const ConversationMessageQueueState());
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = AppMotion.reduce(context);
    if (_reduced) {
      _controller.value = _visible ? 1 : 0;
      if (!_visible) _displayedQueue = const ConversationMessageQueueState();
    }
  }

  @override
  void didUpdateWidget(covariant ChatQueueDrawer oldWidget) {
    super.didUpdateWidget(oldWidget);
    final wasVisible = !oldWidget.hidden && oldWidget.queue.isNotEmpty;
    if (widget.queue.isNotEmpty) {
      if (oldWidget.queue.isEmpty) {
        // 新一批消息入队时默认展开，方便用户确认与操作。
        _expanded = true;
      }
      _displayedQueue = widget.queue;
    }
    if (wasVisible != _visible) {
      if (_reduced) {
        _controller.value = _visible ? 1 : 0;
        if (!_visible) _displayedQueue = const ConversationMessageQueueState();
      } else if (_visible) {
        _controller.forward();
      } else {
        _controller.reverse();
      }
    }
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_onStatusChanged);
    _height.dispose();
    _fade.dispose();
    _controller.dispose();
    super.dispose();
  }

  String _headerTitle(ConversationMessageQueueState queue) {
    if (queue.paused) {
      return '已暂停 · ${queue.totalCount} 条待发送';
    }
    if (queue.queuedMessages.isEmpty && queue.hasPendingSteers) {
      return '即将引导 · ${queue.pendingSteers.length} 条';
    }
    if (!widget.isGenerating && widget.awaitingBackgroundTasks) {
      return '等待后台任务 · ${queue.totalCount} 条待发送';
    }
    return '待发送队列 · ${queue.totalCount}';
  }

  @override
  Widget build(BuildContext context) {
    final shown = _displayedQueue;
    if (shown.isEmpty || (!_visible && _controller.isDismissed)) {
      return const SizedBox.shrink();
    }
    final qy = context.qy;
    final items = shown.allItems;

    final header = Material(
      type: MaterialType.transparency,
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              key: const ValueKey('chat-queue-header'),
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(AppRadius.panel),
              ),
              onTap: () => setState(() => _expanded = !_expanded),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.m + 2,
                  8,
                  AppSpacing.s,
                  8,
                ),
                child: Row(
                  children: [
                    ExcludeSemantics(
                      child:
                          (shown.hasPendingSteers ||
                                  (!widget.isGenerating &&
                                      widget.awaitingBackgroundTasks)) &&
                              !shown.paused
                          ? Container(
                              width: 7,
                              height: 7,
                              margin: const EdgeInsets.symmetric(horizontal: 3),
                              decoration: BoxDecoration(
                                color: qy.accent,
                                shape: BoxShape.circle,
                              ),
                            )
                          : Icon(
                              LucideIcons.listOrdered,
                              size: 14,
                              color: qy.ink2,
                            ),
                    ),
                    const SizedBox(width: AppSpacing.s),
                    Expanded(
                      child: Text(
                        _headerTitle(shown),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          height: 18 / 13,
                          fontWeight: FontWeight.w600,
                          color: qy.ink2,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (shown.paused)
            TextButton(
              key: const ValueKey('chat-queue-resume'),
              style: TextButton.styleFrom(
                foregroundColor: qy.ink,
                minimumSize: const Size(44, 34),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                textStyle: const TextStyle(
                  fontSize: 13,
                  height: 18 / 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              onPressed: widget.disabled ? null : widget.onResume,
              child: const Text('继续'),
            ),
          IconButton(
            key: const ValueKey('chat-queue-toggle'),
            tooltip: _expanded ? '收起队列' : '展开队列',
            style: IconButton.styleFrom(
              minimumSize: const Size.square(36),
              maximumSize: const Size.square(36),
              padding: EdgeInsets.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              foregroundColor: qy.ink2,
              shape: const RoundedRectangleBorder(
                borderRadius: AppRadius.innerAll,
              ),
            ),
            onPressed: () => setState(() => _expanded = !_expanded),
            icon: AppExpansionArrow(
              expanded: _expanded,
              color: qy.ink2,
              size: 15,
            ),
          ),
          const SizedBox(width: AppSpacing.xs),
        ],
      ),
    );

    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header,
        AppExpansionBody(
          expanded: _expanded,
          builder: (context) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: AppSpacing.m),
                child: QiaoyueDashedDivider(),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: _maxListHeight),
                child: ListView.separated(
                  shrinkWrap: true,
                  primary: false,
                  padding: const EdgeInsets.only(bottom: 4),
                  itemCount: items.length,
                  separatorBuilder: (_, _) => const Padding(
                    padding: EdgeInsets.symmetric(horizontal: AppSpacing.m),
                    child: QiaoyueDashedDivider(),
                  ),
                  itemBuilder: (context, index) => _QueuedMessageRow(
                    item: items[index],
                    isGenerating: widget.isGenerating,
                    disabled: widget.disabled,
                    onSteer: () => widget.onSteer(items[index]),
                    onRecall: () => widget.onRecall(items[index]),
                    onDelete: () => widget.onDelete(items[index]),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );

    final background = Positioned(
      left: 0,
      right: 0,
      top: 0,
      bottom: -24,
      child: DecoratedBox(
        key: const ValueKey('chat-queue-drawer-surface'),
        decoration: BoxDecoration(
          color: qy.user,
          borderRadius: const BorderRadius.vertical(
            top: Radius.circular(AppRadius.panel),
          ),
          border: Border(
            top: BorderSide(color: qy.line, width: 1),
            left: BorderSide(color: qy.line, width: 1),
            right: BorderSide(color: qy.line, width: 1),
          ),
        ),
      ),
    );

    if (_reduced) {
      return RepaintBoundary(
        key: const ValueKey('chat-queue-drawer'),
        child: Stack(clipBehavior: Clip.none, children: [background, content]),
      );
    }

    return ExcludeFocus(
      excluding: !_visible,
      child: IgnorePointer(
        ignoring: !_visible,
        child: ExcludeSemantics(
          excluding: !_visible,
          child: RepaintBoundary(
            key: const ValueKey('chat-queue-drawer'),
            child: AnimatedBuilder(
              animation: _controller,
              child: content,
              builder: (context, child) {
                final heightFactor = _height.value.clamp(0.0, 1.0);
                final opacity = _fade.value;
                return Opacity(
                  opacity: opacity,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      background,
                      ClipRect(
                        child: Align(
                          alignment: Alignment.topCenter,
                          heightFactor: heightFactor,
                          child: child,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _QueuedMessageRow extends StatelessWidget {
  const _QueuedMessageRow({
    required this.item,
    required this.isGenerating,
    required this.disabled,
    required this.onSteer,
    required this.onRecall,
    required this.onDelete,
  });

  final QueuedChatMessage item;
  final bool isGenerating;
  final bool disabled;
  final VoidCallback onSteer;
  final VoidCallback onRecall;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final attachmentLabel = item.attachmentBadgeLabel;

    return Material(
      type: MaterialType.transparency,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.m + 2,
          4,
          AppSpacing.xs,
          4,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (item.isSteering) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: qy.halo,
                            borderRadius: AppRadius.tagAll,
                          ),
                          child: Text(
                            '即将引导',
                            style: TextStyle(
                              fontSize: 11,
                              height: 15 / 11,
                              fontWeight: FontWeight.w600,
                              color: qy.accent,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      Expanded(
                        child: Text(
                          item.previewText,
                          key: ValueKey('queue-item-text-${item.id}'),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            height: 18 / 13,
                            fontWeight: FontWeight.w400,
                            color: qy.ink,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (attachmentLabel != null) ...[
                    const SizedBox(height: 3),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: qy.surface,
                        borderRadius: AppRadius.tagAll,
                        border: Border.all(color: qy.line, width: 1),
                      ),
                      child: Text(
                        attachmentLabel,
                        style: TextStyle(
                          fontSize: 11,
                          height: 15 / 11,
                          color: qy.ink2,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: AppSpacing.xs),
            if (!item.isSteering)
              _QueueActionIconButton(
                key: ValueKey('queue-steer-${item.id}'),
                icon: isGenerating
                    ? LucideIcons.cornerUpRight
                    : LucideIcons.arrowUp,
                tooltip: isGenerating ? '引导发送' : '立即发送',
                color: qy.ink,
                onPressed: disabled ? null : onSteer,
              ),
            _QueueActionIconButton(
              key: ValueKey('queue-recall-${item.id}'),
              icon: LucideIcons.pencil,
              tooltip: '撤回编辑',
              color: qy.ink2,
              onPressed: disabled ? null : onRecall,
            ),
            _QueueActionIconButton(
              key: ValueKey('queue-delete-${item.id}'),
              icon: LucideIcons.trash2,
              tooltip: '删除',
              color: qy.ink2,
              onPressed: disabled ? null : onDelete,
            ),
          ],
        ),
      ),
    );
  }
}

class _QueueActionIconButton extends StatelessWidget {
  const _QueueActionIconButton({
    required this.icon,
    required this.tooltip,
    required this.color,
    required this.onPressed,
    super.key,
  });

  final IconData icon;
  final String tooltip;
  final Color color;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      style: IconButton.styleFrom(
        minimumSize: const Size.square(36),
        maximumSize: const Size.square(36),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        foregroundColor: color,
        shape: const RoundedRectangleBorder(borderRadius: AppRadius.innerAll),
      ),
      onPressed: onPressed,
      icon: Icon(icon, size: 15),
    );
  }
}
