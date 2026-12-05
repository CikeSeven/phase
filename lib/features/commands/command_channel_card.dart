import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_elastic_switch.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/app_menu_anchor.dart';
import 'command_api.g.dart';
import 'command_channel_driver.dart';

enum CommandChannelAction { open, authorize, initialize, retry }

/// 派发前用当前状态核对菜单中的可用动作。
List<CommandChannelAction> commandChannelActions(String? state) =>
    switch (state) {
      'notInstalled' || 'notRunning' => const [CommandChannelAction.open],
      'permissionRequired' => [
        CommandChannelAction.authorize,
        CommandChannelAction.open,
      ],
      'ready' => [CommandChannelAction.open, CommandChannelAction.initialize],
      'unsupported' => const [],
      _ => const [CommandChannelAction.retry],
    };

class CommandChannelCard extends StatefulWidget {
  const CommandChannelCard({
    required this.enabled,
    required this.locked,
    required this.loading,
    required this.status,
    required this.onEnabled,
    required this.onAction,
    super.key,
  });

  final bool enabled;
  final bool locked;
  final bool loading;
  final CommandChannelStatus? status;
  final ValueChanged<bool>? onEnabled;
  final ValueChanged<CommandChannelAction> onAction;

  @override
  State<CommandChannelCard> createState() => _CommandChannelCardState();
}

class _CommandChannelCardState extends State<CommandChannelCard> {
  final _menu = MenuController();
  final _menuFocus = FocusNode();
  LocalHistoryEntry? _history;

  static const _name = 'Shizuku 虚拟屏';

  String _actionLabel(CommandChannelAction action) => switch (action) {
    CommandChannelAction.open =>
      widget.status?.state == 'notInstalled' ? '下载' : '打开应用',
    CommandChannelAction.authorize => '授权',
    CommandChannelAction.initialize => '连接',
    CommandChannelAction.retry => '重试',
  };

  IconData _actionIcon(CommandChannelAction action) => switch (action) {
    CommandChannelAction.open =>
      widget.status?.state == 'notInstalled'
          ? LucideIcons.download
          : LucideIcons.externalLink,
    CommandChannelAction.authorize => LucideIcons.keyRound,
    CommandChannelAction.initialize => LucideIcons.link,
    CommandChannelAction.retry => LucideIcons.rotateCw,
  };

  void _menuOpened() {
    final route = ModalRoute.of(context);
    if (route == null || _history != null) return;
    late final LocalHistoryEntry entry;
    entry = LocalHistoryEntry(
      impliesAppBarDismissal: false,
      onRemove: () {
        if (_history == entry) {
          _history = null;
          _menu.close();
        }
      },
    );
    _history = entry;
    route.addLocalHistoryEntry(entry);
  }

  void _menuClosed() {
    final entry = _history;
    _history = null;
    entry?.remove();
  }

  @override
  void didUpdateWidget(CommandChannelCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.locked || oldWidget.status?.state != widget.status?.state) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _menu.close();
        _menuClosed();
      });
    }
  }

  @override
  void dispose() {
    _menuClosed();
    _menuFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final actions = commandChannelActions(widget.status?.state);
    final canOpen = !widget.locked && actions.isNotEmpty;
    final canToggle =
        widget.enabled || hasShizukuDevicePermission([?widget.status]);

    return AppMenuAnchor(
      controller: _menu,
      childFocusNode: _menuFocus,
      onOpen: _menuOpened,
      onClose: _menuClosed,
      alignmentOffset: const Offset(0, AppSpacing.xs),
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(qy.surface),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        side: WidgetStatePropertyAll(BorderSide(color: qy.line)),
        minimumSize: const WidgetStatePropertyAll(Size(200, 0)),
        shape: const WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: AppRadius.panelAll),
        ),
      ),
      menuChildren: [
        for (final action in actions)
          AppMenuItemButton(
            leadingIcon: Icon(_actionIcon(action), size: 18, color: qy.ink),
            onPressed: widget.locked ? null : () => widget.onAction(action),
            child: Text(_actionLabel(action)),
          ),
      ],
      builder: (context, controller, _) => Semantics(
        expanded: controller.isOpen,
        hint: canOpen ? '打开$_name操作' : null,
        child: Material(
          color: qy.surface,
          shape: RoundedRectangleBorder(
            borderRadius: AppRadius.panelAll,
            side: BorderSide(color: qy.line),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            focusNode: _menuFocus,
            onTap: canOpen
                ? () =>
                      controller.isOpen ? controller.close() : controller.open()
                : null,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 56),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    ExcludeSemantics(
                      child: Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: qy.user,
                          borderRadius: AppRadius.innerAll,
                        ),
                        alignment: Alignment.center,
                        child: Icon(
                          LucideIcons.smartphone,
                          size: 18,
                          color: qy.ink,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            _name,
                            style: TextStyle(
                              fontSize: 15,
                              height: 22 / 15,
                              fontWeight: FontWeight.w500,
                              color: qy.ink,
                            ),
                          ),
                          const SizedBox(height: 1),
                          Text(
                            widget.status?.message ?? '状态不可用',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              height: 18 / 13,
                              color: qy.ink2,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      excludeFromSemantics: true,
                      onTap: !canToggle ? () {} : null,
                      child: Semantics(
                        container: true,
                        label: '启用 Shizuku 虚拟屏控制',
                        child: AppElasticSwitch(
                          value: widget.enabled,
                          onChanged: widget.locked || !canToggle
                              ? null
                              : widget.onEnabled,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    AppDelayedLoadingIndicator(
                      loading: widget.loading,
                      semanticsLabel: '正在配置 $_name',
                      placeholder: actions.isNotEmpty
                          ? ExcludeSemantics(
                              child: Icon(
                                LucideIcons.chevronRight,
                                size: 18,
                                color: qy.ink2,
                              ),
                            )
                          : null,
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
}
