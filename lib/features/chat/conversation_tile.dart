import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_menu_anchor.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/conversation.dart';
import '../../../data/repositories/conversation_repository.dart';
import 'chat_controller.dart';
import 'conversation_export.dart';
import 'conversation_export_sheet.dart';
import 'qiaoyue_thread_rail.dart';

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
  // 延迟挂载 AppMenuAnchor：侧栏展开时跳过十余行的 OverlayPortal / FocusScope /
  // AnimationController 构造开销，首次点按或长按菜单按钮时再即时挂载展开。
  bool _menuMounted = false;
  MenuController? _menuController;
  FocusNode? _menuFocus;
  AnimationStatus _menuAnimationStatus = AnimationStatus.dismissed;
  LocalHistoryEntry? _menuHistory;

  Conversation get conversation => widget.conversation;

  void _toggleMenu() {
    if (!_menuMounted) {
      _menuMounted = true;
      _menuController ??= MenuController();
      _menuFocus ??= FocusNode();
      setState(() {});
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _menuController?.open();
      });
      return;
    }
    final controller = _menuController!;
    _menuAnimationStatus.isForwardOrCompleted
        ? controller.close()
        : controller.open();
  }

  void _menuOpened() {
    final route = ModalRoute.of(context);
    if (route == null || _menuHistory != null) return;
    late final LocalHistoryEntry entry;
    entry = LocalHistoryEntry(
      impliesAppBarDismissal: false,
      onRemove: () {
        if (_menuHistory == entry) {
          _menuHistory = null;
          _menuController?.close();
        }
      },
    );
    _menuHistory = entry;
    route.addLocalHistoryEntry(entry);
  }

  void _menuClosed() {
    final entry = _menuHistory;
    _menuHistory = null;
    entry?.remove();
  }

  @override
  void dispose() {
    _menuClosed();
    _menuFocus?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final selected = ref.watch(
      activeConversationProvider.select(
        (active) => active.conversationId == conversation.id,
      ),
    );
    final isRunning = ref.watch(
      chatControllerProvider.select(
        (state) => state.isConversationRunning(conversation.id),
      ),
    );
    final isCompleted = ref.watch(
      chatControllerProvider.select(
        (state) => state.isConversationCompleted(conversation.id),
      ),
    );
    final menuWidth = 176.0;
    final semanticStatus = isRunning
        ? '运行中'
        : isCompleted
        ? '已完成'
        : null;

    final reduced = AppMotion.reduce(context);
    final compact = widget.compact;
    final menuButtonStyle = IconButton.styleFrom(
      minimumSize: compact ? const Size(36, 40) : const Size.square(38),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      foregroundColor: qy.ink2,
    );

    final leadingBadge = SizedBox(
      width: compact ? 16 : 18,
      child: Center(
        child: AnimatedSwitcher(
          duration: reduced ? Duration.zero : AppMotion.toggleBounce,
          switchInCurve: AppMotion.bounceCurve,
          switchOutCurve: AppMotion.criticalFastReverseCurve,
          transitionBuilder: (child, anim) =>
              ScaleTransition(scale: anim, child: child),
          child: isRunning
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
              ? Icon(
                  LucideIcons.pin,
                  key: const ValueKey('pinned'),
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
            onLongPress: _toggleMenu,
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
                      if (isRunning) ...[
                        const SizedBox(width: 6),
                        Text(
                          '运行中',
                          style: TextStyle(
                            fontSize: 11.5,
                            height: 16 / 11.5,
                            fontWeight: FontWeight.w600,
                            color: qy.accent,
                          ),
                        ),
                      ] else if (isCompleted) ...[
                        const SizedBox(width: 6),
                        Icon(
                          LucideIcons.check,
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
                                if (isRunning)
                                  Text(
                                    '运行中',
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
                                    Icon(
                                      LucideIcons.check,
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
                    if (!_menuMounted)
                      IconButton(
                        key: ValueKey('conversation-menu-${conversation.id}'),
                        tooltip: '会话菜单',
                        style: menuButtonStyle,
                        onPressed: _toggleMenu,
                        icon: const Icon(LucideIcons.ellipsis, size: 16),
                      )
                    else
                      AppMenuAnchor(
                        controller: _menuController!,
                        childFocusNode: _menuFocus,
                        onAnimationStatusChanged: (status) =>
                            _menuAnimationStatus = status,
                        onOpen: _menuOpened,
                        onClose: _menuClosed,
                        alignmentOffset: Offset(-menuWidth, AppSpacing.xs),
                        style: MenuStyle(
                          alignment: AlignmentDirectional.bottomEnd,
                          minimumSize: WidgetStatePropertyAll(
                            Size(menuWidth, 0),
                          ),
                          maximumSize: WidgetStatePropertyAll(
                            Size(menuWidth, double.infinity),
                          ),
                        ),
                        menuChildren: [
                          if (isRunning)
                            AppMenuItemButton(
                              key: ValueKey(
                                'stop-conversation-${conversation.id}',
                              ),
                              leadingIcon: const Icon(
                                LucideIcons.square,
                                size: 16,
                              ),
                              onPressed: () => ref
                                  .read(chatControllerProvider.notifier)
                                  .stopConversation(conversation.id),
                              child: const Text('停止运行'),
                            ),
                          AppMenuItemButton(
                            leadingIcon: const Icon(
                              LucideIcons.pencil,
                              size: 16,
                            ),
                            onPressed: () => _rename(context, ref),
                            child: const Text('重命名'),
                          ),
                          AppMenuItemButton(
                            key: ValueKey(
                              'duplicate-conversation-${conversation.id}',
                            ),
                            leadingIcon: const Icon(LucideIcons.copy, size: 16),
                            onPressed: () =>
                                _duplicate(context, ref, conversation.id),
                            child: const Text('复制会话'),
                          ),
                          AppMenuItemButton(
                            key: ValueKey(
                              'export-conversation-${conversation.id}',
                            ),
                            leadingIcon: const Icon(
                              LucideIcons.download,
                              size: 16,
                            ),
                            onPressed: () => _export(context, ref),
                            child: const Text('导出会话'),
                          ),
                          AppMenuItemButton(
                            key: ValueKey('tool-records-${conversation.id}'),
                            leadingIcon: const Icon(
                              LucideIcons.history,
                              size: 16,
                            ),
                            onPressed: () => context.push(
                              '/conversations/${conversation.id}/tools',
                            ),
                            child: const Text('执行记录'),
                          ),
                          AppMenuItemButton(
                            leadingIcon: const Icon(LucideIcons.pin, size: 16),
                            onPressed: () => _runGuarded(context, () async {
                              final repository = await ref.read(
                                conversationRepositoryProvider.future,
                              );
                              await repository.setPinned(
                                conversation.id,
                                pinned: !conversation.pinned,
                              );
                            }),
                            child: Text(conversation.pinned ? '取消置顶' : '置顶'),
                          ),
                          AppMenuItemButton(
                            style: MenuItemButton.styleFrom(
                              foregroundColor: qy.err,
                              iconColor: qy.err,
                            ),
                            leadingIcon: const Icon(
                              LucideIcons.trash2,
                              size: 16,
                            ),
                            onPressed: () => _confirmDelete(context, ref),
                            child: const Text('删除'),
                          ),
                        ],
                        builder: (context, controller, child) => IconButton(
                          focusNode: _menuFocus,
                          key: ValueKey('conversation-menu-${conversation.id}'),
                          tooltip: '会话菜单',
                          style: menuButtonStyle,
                          onPressed: _toggleMenu,
                          icon: const Icon(LucideIcons.ellipsis, size: 16),
                        ),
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

  Future<void> _rename(BuildContext context, WidgetRef ref) async {
    final newTitle = await showAppDialog<String>(
      context: context,
      builder: (context) =>
          _RenameConversationDialog(title: conversation.title),
    );
    if (newTitle == null || !context.mounted) return;
    await _runGuarded(context, () async {
      final repository = await ref.read(conversationRepositoryProvider.future);
      await repository.renameConversation(conversation.id, newTitle);
    });
  }

  Future<void> _duplicate(
    BuildContext context,
    WidgetRef ref,
    String conversationId,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final id = await ref
          .read(chatControllerProvider.notifier)
          .duplicateFrom(conversationId, open: conversation.projectId == null);
      if (!context.mounted) return;
      widget.onClose?.call();
      widget.onDuplicated?.call(id);
      messenger.showSnackBar(buildAppSnackBar(content: const Text('已复制会话')));
    } on Failure catch (error) {
      messenger.showSnackBar(
        buildAppSnackBar(content: Text(error.userMessage)),
      );
    }
  }

  Future<void> _export(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    final format = await showConversationExportSheet(context);
    if (format == null || !context.mounted) return;
    final ConversationExporter exporter;
    try {
      exporter = await ref.read(conversationExporterProvider.future);
    } on Failure catch (error) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: Text(error.userMessage)));
      return;
    }
    if (!context.mounted) return;
    widget.onClose?.call();
    try {
      final result = await exporter.export(conversation.id, format);
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text('已导出 ${result.formatLabel}：${result.path}'),
          ),
        );
    } on Failure catch (error) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: Text(error.userMessage)));
    }
  }

  Future<void> _confirmDelete(BuildContext context, WidgetRef ref) async {
    final confirmed = await showQiaoyueConfirmDialog(
      context: context,
      title: '删除「${conversation.title}」？',
      message: conversation.projectId == null
          ? '该会话的所有消息、附件、工作区文件与产物将一并删除，无法恢复。'
          : '仅删除此会话的历史和运行记录，项目文件、附件和产物均会保留。',
      confirmLabel: '删除',
      danger: true,
    );
    if (!confirmed || !context.mounted) return;
    final deleted = await _runGuarded(context, () async {
      await ref
          .read(chatControllerProvider.notifier)
          .deleteConversation(conversation.id);
    });
    if (deleted) widget.onDeleted?.call();
  }

  Future<bool> _runGuarded(
    BuildContext context,
    Future<void> Function() action,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await action();
      return true;
    } catch (error) {
      if (messenger.mounted) {
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(
            buildAppSnackBar(
              content: Text(
                error is Failure ? error.userMessage : '会话操作失败，稍后重试',
              ),
            ),
          );
      }
      return false;
    }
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

class _RenameConversationDialog extends StatefulWidget {
  const _RenameConversationDialog({required this.title});

  final String title;

  @override
  State<_RenameConversationDialog> createState() =>
      _RenameConversationDialogState();
}

class _RenameConversationDialogState extends State<_RenameConversationDialog> {
  late final TextEditingController _controller;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.title);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _save() {
    final title = _controller.text.trim();
    if (title.isEmpty) {
      setState(() => _error = '输入会话名称');
      return;
    }
    Navigator.of(context).pop(title);
  }

  @override
  Widget build(BuildContext context) {
    return AppDialog(
      title: '重命名会话',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const QiaoyueFieldLabel('会话名称', requiredField: true),
          TextField(
            key: const ValueKey('conversation-name-input'),
            controller: _controller,
            autofocus: true,
            maxLength: 50,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(counterText: ''),
            onSubmitted: (_) => _save(),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
          ),
          if (_error != null) QiaoyueFieldError(_error!),
        ],
      ),
      actions: [
        OutlinedButton(
          style: AppControlStyle.secondaryOutlined(context),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          style: AppControlStyle.inkPrimary(context),
          onPressed: _save,
          child: const Text('保存'),
        ),
      ],
    );
  }
}
