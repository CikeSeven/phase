import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_menu_anchor.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_motion.dart';
import '../../../data/models/permission_mode.dart';
import 'chat_controller.dart';

/// 巧月输入栏权限模式浮层菜单（圆角 14 `surface` 描边单选菜单）。
class PermissionModeMenu extends ConsumerStatefulWidget {
  const PermissionModeMenu({super.key, required this.submitting});

  final bool submitting;

  @override
  ConsumerState<PermissionModeMenu> createState() => _PermissionModeMenuState();
}

class _PermissionModeMenuState extends ConsumerState<PermissionModeMenu> {
  final _menu = MenuController();
  final _focus = FocusNode();
  LocalHistoryEntry? _history;
  AnimationStatus _animation = AnimationStatus.dismissed;

  void _opened() {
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

  void _closed() {
    final entry = _history;
    _history = null;
    entry?.remove();
  }

  void _closeAfterBuild() {
    if (!_menu.isOpen) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _menu.close();
    });
  }

  @override
  void dispose() {
    _closed();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _select(PermissionMode mode, String? conversationId) async {
    final state = ref.read(chatControllerProvider);
    if (widget.submitting ||
        state.isGenerating ||
        state.savingPermissionMode ||
        ref.read(activeConversationProvider).conversationId != conversationId) {
      return;
    }
    try {
      await ref.read(chatControllerProvider.notifier).setPermissionMode(mode);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        buildAppSnackBar(
          content: Text(error is Failure ? error.userMessage : '保存权限模式失败，重试'),
        ),
      );
    }
  }

  static String _descriptionFor(PermissionMode mode) => switch (mode) {
    PermissionMode.plan => '仅规划与读取，不改动设备或文件',
    PermissionMode.basic => '只读自动执行，改动与命令前询问',
    PermissionMode.fullAccess => '直接执行本轮全部可用工具',
  };

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final permissions = ref.watch(conversationPermissionsProvider);
    final state = ref.watch(
      chatControllerProvider.select(
        (s) => (s.isGenerating, s.savingPermissionMode),
      ),
    );
    final active = ref.watch(activeConversationProvider);
    ref.listen(activeConversationProvider, (_, _) => _closeAfterBuild());
    final enabled =
        !widget.submitting &&
        !state.$1 &&
        !state.$2 &&
        !permissions.isLoading &&
        !permissions.hasError;
    if (!enabled) _closeAfterBuild();
    final mode = permissions.value?.mode;
    final reduced = AppMotion.reduce(context);
    final screenSize = MediaQuery.sizeOf(context);
    final viewInsetsBottom = MediaQuery.viewInsetsOf(context).bottom;
    final paddingVertical = MediaQuery.paddingOf(context).vertical;
    final width = math.min(248.0, screenSize.width - AppSpacing.xl);
    final label = permissions.hasError ? '重试权限模式' : mode?.label ?? '读取中…';

    return AppMenuAnchor(
      controller: _menu,
      childFocusNode: _focus,
      onAnimationStatusChanged: (value) => _animation = value,
      onOpen: _opened,
      onClose: _closed,
      alignmentOffset: Offset(-width / 2, AppSpacing.xs),
      surfaceBuilder: (context, animation, child) => FadeTransition(
        opacity: animation,
        child: Material(
          color: qy.surface,
          shadowColor: qy.shadow,
          elevation: 8,
          shape: RoundedRectangleBorder(
            borderRadius: AppRadius.cardAll,
            side: BorderSide(color: qy.line),
          ),
          clipBehavior: Clip.antiAlias,
          child: child,
        ),
      ),
      style: MenuStyle(
        alignment: AlignmentDirectional.bottomCenter,
        padding: const WidgetStatePropertyAll(EdgeInsets.all(6)),
        minimumSize: WidgetStatePropertyAll(Size(width, 0)),
        maximumSize: WidgetStatePropertyAll(
          Size(
            width,
            math.max(
              48,
              screenSize.height -
                  viewInsetsBottom -
                  paddingVertical -
                  AppSpacing.xl,
            ),
          ),
        ),
      ),
      menuChildren: [
        for (var i = 0; i < PermissionMode.values.length; i++)
          Builder(
            builder: (context) {
              final option = PermissionMode.values[i];
              return QiaoyueReveal(
                kind: QiaoyueRevealKind.up,
                delay: Duration(milliseconds: 20 + i * 28),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: AppMenuItemButton(
                    key: ValueKey('permission-mode-${option.name}'),
                    onPressed: enabled
                        ? () => _select(option, active.conversationId)
                        : null,
                    style: ButtonStyle(
                      minimumSize: const WidgetStatePropertyAll(Size(48, 48)),
                      padding: const WidgetStatePropertyAll(
                        EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      ),
                      backgroundColor: WidgetStatePropertyAll(
                        option == mode ? qy.sel : Colors.transparent,
                      ),
                      foregroundColor: WidgetStatePropertyAll(qy.ink),
                      shape: const WidgetStatePropertyAll(
                        RoundedRectangleBorder(
                          borderRadius: AppRadius.innerAll,
                        ),
                      ),
                      animationDuration: reduced
                          ? Duration.zero
                          : AppMotion.effects,
                    ),
                    trailingIcon: QiaoyueBounceCheck(
                      selected: option == mode,
                      size: 16,
                      color: qy.accent,
                    ),
                    child: Semantics(
                      selected: option == mode,
                      child: SizedBox(
                        width: math.max(48, width - 58),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              option.label,
                              style: TextStyle(
                                fontSize: 14,
                                height: 20 / 14,
                                fontWeight: option == mode
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                                color: qy.ink,
                              ),
                            ),
                            const SizedBox(height: 1),
                            Text(
                              _descriptionFor(option),
                              maxLines: 2,
                              style: TextStyle(
                                fontSize: 12,
                                height: 16 / 12,
                                color: qy.ink2,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
      ],
      builder: (context, controller, _) => LayoutBuilder(
        builder: (context, constraints) => Semantics(
          label: '权限模式',
          value: label,
          expanded: controller.isOpen,
          child: TextButton(
            key: const ValueKey('chat-agent-mode'),
            focusNode: _focus,
            style: TextButton.styleFrom(
              foregroundColor: permissions.hasError ? qy.err : qy.ink,
              minimumSize: const Size(44, 40),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              shape: const RoundedRectangleBorder(
                borderRadius: AppRadius.innerAll,
              ),
            ),
            onPressed: enabled
                ? () => _animation.isForwardOrCompleted
                      ? _menu.close()
                      : _menu.open()
                : permissions.hasError &&
                      !state.$1 &&
                      !state.$2 &&
                      !widget.submitting
                ? () {
                    final id = active.conversationId;
                    if (id != null) {
                      ref.invalidate(conversationThreadProvider(id));
                    }
                  }
                : null,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      height: 18 / 13,
                      fontWeight: FontWeight.w600,
                      color: permissions.hasError ? qy.err : qy.ink,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                AnimatedRotation(
                  turns: controller.isOpen ? 0.5 : 0,
                  duration: reduced ? Duration.zero : AppMotion.toggleBounce,
                  curve: AppMotion.bounceCurve,
                  child: Icon(
                    LucideIcons.chevronUp,
                    size: 14,
                    color: permissions.hasError ? qy.err : qy.ink2,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
