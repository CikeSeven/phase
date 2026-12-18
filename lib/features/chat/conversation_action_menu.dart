import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/error/failure.dart';
import '../../core/theme/app_control_style.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_dialog.dart';
import '../../core/widgets/app_menu_anchor.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/conversation.dart';
import '../../data/models/personalization.dart';
import '../../data/repositories/conversation_repository.dart';
import '../execution/execution_api.g.dart';
import '../execution/execution_setup_controller.dart';
import '../memory/memory_embedding_service.dart';
import 'chat_controller.dart';
import 'context/awareness/context_orchestrator.dart';
import 'context/context_debug_sheet.dart';
import 'context/request_debug_store.dart';
import 'conversation_export.dart';
import 'conversation_export_sheet.dart';
import '../../core/widgets/icons/icons.dart';

/// 刚被用户置顶的会话 id。置顶后会话移入「置顶」分组、行组件重建，
/// 由新行首次出现时取走并播放一次图钉落下；之后打开侧栏不再重播。
final Set<String> justPinnedConversations = {};

/// 供外层行 `onLongPress` 触发懒加载会话操作菜单的轻量句柄。
class ConversationMenuTrigger {
  VoidCallback? _toggle;

  void toggle() => _toggle?.call();
}

/// 懒加载会话操作菜单按钮（停止运行 / 重命名 / 复制 / 导出 / 执行记录 / 置顶 / 删除）。
///
/// 输入：会话元数据、运行态、紧凑尺寸开关与可选操作回调。
/// 输出：未点击前仅渲染轻量化 `IconButton`，首次点击或长按再挂载 `AppMenuAnchor`。
/// 副作用：执行仓储读写并失效 `conversationSearchProvider`，使搜索结果实时反映变更。
class ConversationActionMenu extends ConsumerStatefulWidget {
  const ConversationActionMenu({
    required this.conversation,
    this.isRunning = false,
    this.compact = false,
    this.trigger,
    this.onDeleted,
    this.onDuplicated,
    this.onClose,
    super.key,
  });

  final Conversation conversation;
  final bool isRunning;
  final bool compact;
  final ConversationMenuTrigger? trigger;
  final VoidCallback? onDeleted;
  final ValueChanged<String>? onDuplicated;
  final VoidCallback? onClose;

  @override
  ConsumerState<ConversationActionMenu> createState() =>
      _ConversationActionMenuState();
}

class _ConversationActionMenuState
    extends ConsumerState<ConversationActionMenu> {
  // 延迟挂载 AppMenuAnchor：列表展开时跳过十余行的 OverlayPortal / FocusScope /
  // AnimationController 构造开销，首次点按或长按菜单按钮时再即时挂载展开。
  bool _menuMounted = false;
  MenuController? _menuController;
  FocusNode? _menuFocus;
  AnimationStatus _menuAnimationStatus = AnimationStatus.dismissed;

  Conversation get conversation => widget.conversation;

  @override
  void initState() {
    super.initState();
    widget.trigger?._toggle = _toggleMenu;
  }

  @override
  void didUpdateWidget(covariant ConversationActionMenu oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.trigger != widget.trigger) {
      if (identical(oldWidget.trigger?._toggle, _toggleMenu)) {
        oldWidget.trigger?._toggle = null;
      }
      widget.trigger?._toggle = _toggleMenu;
    }
  }

  @override
  void dispose() {
    if (identical(widget.trigger?._toggle, _toggleMenu)) {
      widget.trigger?._toggle = null;
    }
    _menuFocus?.dispose();
    super.dispose();
  }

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

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    const menuWidth = 176.0;
    final menuButtonStyle = IconButton.styleFrom(
      minimumSize: widget.compact ? const Size(36, 40) : const Size.square(38),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      foregroundColor: qy.ink2,
    );

    if (!_menuMounted) {
      return IconButton(
        key: ValueKey('conversation-menu-${conversation.id}'),
        tooltip: '会话菜单',
        style: menuButtonStyle,
        onPressed: _toggleMenu,
        icon: const QiaoyueIcon(QiaoyueIcons.more, size: 16),
      );
    }

    return AppMenuAnchor(
      controller: _menuController!,
      childFocusNode: _menuFocus,
      onAnimationStatusChanged: (status) => _menuAnimationStatus = status,
      alignmentOffset: const Offset(-menuWidth, AppSpacing.xs),
      style: const MenuStyle(
        alignment: AlignmentDirectional.bottomEnd,
        minimumSize: WidgetStatePropertyAll(Size(menuWidth, 0)),
        maximumSize: WidgetStatePropertyAll(Size(menuWidth, double.infinity)),
      ),
      menuChildren: [
        if (widget.isRunning)
          AppMenuItemButton(
            key: ValueKey('stop-conversation-${conversation.id}'),
            leadingIcon: const QiaoyueIcon(QiaoyueIcons.stop, size: 16),
            onPressed: () => ref
                .read(chatControllerProvider.notifier)
                .stopConversation(conversation.id),
            child: const Text('停止运行'),
          ),
        AppMenuItemButton(
          leadingIcon: const QiaoyueIcon(QiaoyueIcons.textInput, size: 16),
          onPressed: () => _rename(context, ref),
          child: const Text('重命名'),
        ),
        AppMenuItemButton(
          key: ValueKey('duplicate-conversation-${conversation.id}'),
          leadingIcon: const QiaoyueIcon(QiaoyueIcons.copy, size: 16),
          onPressed: () => _duplicate(context, ref, conversation.id),
          child: const Text('复制会话'),
        ),
        AppMenuItemButton(
          key: ValueKey('export-conversation-${conversation.id}'),
          leadingIcon: const QiaoyueIcon(QiaoyueIcons.exportOut, size: 16),
          onPressed: () => _export(context, ref),
          child: const Text('导出会话'),
        ),
        AppMenuItemButton(
          key: ValueKey('tool-records-${conversation.id}'),
          leadingIcon: const QiaoyueIcon(QiaoyueIcons.history, size: 16),
          onPressed: () =>
              context.push('/conversations/${conversation.id}/tools'),
          child: const Text('执行记录'),
        ),
        AppMenuItemButton(
          key: ValueKey('context-debug-${conversation.id}'),
          leadingIcon: const QiaoyueIcon(QiaoyueIcons.logs, size: 16),
          onPressed: () =>
              showContextDebugSheet(context, conversationId: conversation.id),
          child: const Text('上下文调试'),
        ),
        AppMenuItemButton(
          key: ValueKey('toggle-temporary-${conversation.id}'),
          leadingIcon: const QiaoyueIcon(QiaoyueIcons.hide, size: 16),
          onPressed: () => _runGuarded(context, () async {
            final next = !conversation.isTemporary;
            final repository = await ref.read(
              conversationRepositoryProvider.future,
            );
            await repository.setTemporary(conversation.id, isTemporary: next);
            ref
                .read(requestDebugStoreProvider.notifier)
                .onPermissionOrPrivacyRevoked(conversationId: conversation.id);
            if (ref.exists(contextDiagnosticsStoreProvider)) {
              ref
                  .read(contextDiagnosticsStoreProvider.notifier)
                  .clear(conversation.id);
            }
            if (ref.exists(memoryEmbeddingServiceProvider)) {
              ref
                  .read(memoryEmbeddingServiceProvider)
                  .asData
                  ?.value
                  .invalidateCacheAndCancelPending(
                    reason: next
                        ? 'temporary_session_enabled'
                        : 'temporary_session_disabled',
                  );
            }
            if (!context.mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              buildAppSnackBar(
                content: Text(next ? '已切换为临时会话（不读不写记忆与跨会话历史）' : '已取消临时会话隔离'),
              ),
            );
          }),
          child: Text(conversation.isTemporary ? '取消临时会话' : '设为临时会话'),
        ),
        AppMenuItemButton(
          key: ValueKey('toggle-session-personalization-${conversation.id}'),
          leadingIcon: const QiaoyueIcon(QiaoyueIcons.memory, size: 16),
          onPressed: () => _runGuarded(context, () async {
            final paused =
                conversation.sessionContextPolicy?.personalizationDisabled ==
                true;
            final repository = await ref.read(
              conversationRepositoryProvider.future,
            );
            await repository.setSessionContextPolicy(
              conversation.id,
              paused
                  ? const SessionContextPolicy()
                  : const SessionContextPolicy(personalizationDisabled: true),
            );
            if (!paused) {
              ref
                  .read(requestDebugStoreProvider.notifier)
                  .onPermissionOrPrivacyRevoked(
                    conversationId: conversation.id,
                  );
              if (ref.exists(contextDiagnosticsStoreProvider)) {
                ref
                    .read(contextDiagnosticsStoreProvider.notifier)
                    .clear(conversation.id);
              }
              if (ref.exists(memoryEmbeddingServiceProvider)) {
                ref
                    .read(memoryEmbeddingServiceProvider)
                    .asData
                    ?.value
                    .invalidateCacheAndCancelPending(
                      reason: 'session_personalization_paused',
                    );
              }
            }
            if (!context.mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              buildAppSnackBar(
                content: Text(paused ? '已恢复本会话个性化' : '已暂停本会话个性化与记忆读写'),
              ),
            );
          }),
          child: Text(
            conversation.sessionContextPolicy?.personalizationDisabled == true
                ? '恢复本会话个性化'
                : '暂停本会话个性化',
          ),
        ),
        AppMenuItemButton(
          leadingIcon: const QiaoyueIcon(QiaoyueIcons.pin, size: 16),
          onPressed: () => _runGuarded(context, () async {
            final repository = await ref.read(
              conversationRepositoryProvider.future,
            );
            if (!conversation.pinned) {
              justPinnedConversations.add(conversation.id);
            }
            await repository.setPinned(
              conversation.id,
              pinned: !conversation.pinned,
            );
            if (mounted) ref.invalidate(conversationSearchProvider);
          }),
          child: Text(conversation.pinned ? '取消置顶' : '置顶'),
        ),
        AppMenuItemButton(
          style: MenuItemButton.styleFrom(
            foregroundColor: qy.err,
            iconColor: qy.err,
          ),
          leadingIcon: const QiaoyueIcon(QiaoyueIcons.delete, size: 16),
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
        icon: const QiaoyueIcon(QiaoyueIcons.more, size: 16),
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
      if (mounted) ref.invalidate(conversationSearchProvider);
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
      if (mounted) ref.invalidate(conversationSearchProvider);
      if (!context.mounted) return;
      widget.onClose?.call();
      widget.onDuplicated?.call(id);
      messenger.showSnackBar(buildAppSnackBar(content: const Text('已复制会话')));
    } on Failure catch (error) {
      if (!messenger.mounted) return;
      messenger.showSnackBar(
        buildAppSnackBar(content: Text(error.userMessage)),
      );
    }
  }

  Future<void> _export(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    final setupApi = ref.read(executionSetupApiProvider);
    final format = await showConversationExportSheet(context);
    if (format == null || !context.mounted) return;
    final ConversationExporter exporter;
    try {
      exporter = await ref.read(conversationExporterProvider.future);
    } on Failure catch (error) {
      if (!messenger.mounted) return;
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: Text(error.userMessage)));
      return;
    }
    if (!context.mounted) return;
    widget.onClose?.call();
    try {
      final result = await exporter.export(conversation.id, format);
      if (!messenger.mounted) return;
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text('已导出 ${result.formatLabel}：${result.displayPath}'),
          ),
        );
    } on Failure catch (error) {
      if (!messenger.mounted) return;
      final needsSettings =
          error is ExecutionFailure &&
          error.code == ExecutionFailureCode.permissionRequired;
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(error.userMessage),
            action: needsSettings
                ? SnackBarAction(
                    label: '前往设置',
                    onPressed: () async {
                      try {
                        await setupApi.openPermissionSettings(
                          PermissionScreen.appSettings,
                        );
                      } on PlatformException {
                        if (!messenger.mounted) return;
                        messenger
                          ..hideCurrentSnackBar()
                          ..showSnackBar(
                            buildAppSnackBar(
                              content: const Text('无法打开系统设置，请手动前往应用权限中开启'),
                            ),
                          );
                      }
                    },
                  )
                : null,
          ),
        );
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
      if (mounted) ref.invalidate(conversationSearchProvider);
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
