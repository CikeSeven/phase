import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
import '../tools/tool_presentation.dart';
import 'chat_controller.dart';

/// 巧月输入栏权限模式浮层菜单：支持点按展开，以及长按展开后按住滑动松手直接选中。
class PermissionModeMenu extends ConsumerStatefulWidget {
  const PermissionModeMenu({super.key, required this.submitting});

  final bool submitting;

  @override
  ConsumerState<PermissionModeMenu> createState() => _PermissionModeMenuState();
}

class _PermissionModeMenuState extends ConsumerState<PermissionModeMenu> {
  final _menu = MenuController();
  final _focus = FocusNode();
  final _buttonKey = GlobalKey();
  final _optionKeys = {
    for (final mode in PermissionMode.values) mode: GlobalKey(),
  };
  final _hoveredOption = ValueNotifier<PermissionMode?>(null);
  LocalHistoryEntry? _history;
  AnimationStatus _animation = AnimationStatus.dismissed;
  bool _dragging = false;
  bool _enteredOption = false;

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

  void _resetDrag() {
    _dragging = false;
    _enteredOption = false;
    if (_hoveredOption.value != null) _hoveredOption.value = null;
  }

  void _closed() {
    _resetDrag();
    final entry = _history;
    _history = null;
    entry?.remove();
  }

  void _closeAfterBuild() {
    _resetDrag();
    if (!_menu.isOpen) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _menu.close();
    });
  }

  @override
  void dispose() {
    _closed();
    _hoveredOption.dispose();
    _focus.dispose();
    super.dispose();
  }

  Rect? _globalRectFor(GlobalKey key) {
    final box = key.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || !box.attached) return null;
    final topLeft = box.localToGlobal(Offset.zero);
    final bottomRight = box.localToGlobal(box.size.bottomRight(Offset.zero));
    return Rect.fromPoints(topLeft, bottomRight);
  }

  PermissionMode? _hitOption(Offset globalPosition) {
    for (final option in PermissionMode.values) {
      final rect = _globalRectFor(_optionKeys[option]!);
      if (rect != null && rect.contains(globalPosition)) return option;
    }
    return null;
  }

  void _updateDragSelection(Offset globalPosition) {
    final hit = _hitOption(globalPosition);
    if (hit != null) _enteredOption = true;
    if (hit == _hoveredOption.value) return;
    _hoveredOption.value = hit;
    if (hit != null) HapticFeedback.selectionClick();
  }

  void _onLongPressStart(LongPressStartDetails details) {
    _dragging = true;
    _enteredOption = false;
    _hoveredOption.value = null;
    HapticFeedback.selectionClick();
    if (!_animation.isForwardOrCompleted) _menu.open();
    _updateDragSelection(details.globalPosition);
  }

  void _onLongPressMoveUpdate(LongPressMoveUpdateDetails details) {
    if (!_dragging) return;
    _updateDragSelection(details.globalPosition);
  }

  void _onLongPressEnd(LongPressEndDetails details) {
    if (!_dragging) return;
    final chosen = _hitOption(details.globalPosition);
    final enteredOption = _enteredOption;
    _resetDrag();
    if (chosen != null) {
      _menu.close();
      final activeId = ref.read(activeConversationProvider).conversationId;
      final current = ref.read(conversationPermissionsProvider).value?.mode;
      if (chosen != current) unawaited(_select(chosen, activeId));
      return;
    }
    // 仅在原按钮处长按松手（未滑入选项）时保持菜单展开；滑出菜单松手则取消并收起。
    final buttonRect = _globalRectFor(_buttonKey);
    if (!enteredOption &&
        buttonRect != null &&
        buttonRect.contains(details.globalPosition)) {
      return;
    }
    _menu.close();
  }

  void _onLongPressCancel() {
    if (!_dragging) return;
    _resetDrag();
    _menu.close();
  }

  Future<void> _select(PermissionMode mode, String? conversationId) async {
    final state = ref.read(chatControllerProvider);
    final saving = conversationId == null
        ? state.savingPermissionMode
        : state.forConversation(conversationId).savingPermissionMode;
    if (widget.submitting ||
        saving ||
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

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final permissions = ref.watch(conversationPermissionsProvider);
    final active = ref.watch(activeConversationProvider);
    final savingPermissionMode = ref.watch(
      chatControllerProvider.select((s) {
        final id = active.conversationId;
        return id == null
            ? s.savingPermissionMode
            : s.forConversation(id).savingPermissionMode;
      }),
    );
    ref.listen(activeConversationProvider, (_, _) => _closeAfterBuild());
    final enabled =
        !widget.submitting &&
        !savingPermissionMode &&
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
    final triggerIcon = permissions.hasError
        ? LucideIcons.rotateCw
        : mode == null
        ? LucideIcons.shield
        : permissionModeIcon(mode);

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
          _PermissionModeMenuOption(
            option: PermissionMode.values[i],
            optionKey: _optionKeys[PermissionMode.values[i]]!,
            selected: PermissionMode.values[i] == mode,
            enabled: enabled,
            reduced: reduced,
            width: width,
            delay: Duration(milliseconds: 20 + i * 28),
            hoveredOption: _hoveredOption,
            onPressed: () =>
                _select(PermissionMode.values[i], active.conversationId),
          ),
      ],
      builder: (context, controller, _) => Semantics(
        label: '权限模式',
        value: label,
        expanded: controller.isOpen,
        child: GestureDetector(
          key: _buttonKey,
          behavior: HitTestBehavior.translucent,
          onLongPressStart: enabled ? _onLongPressStart : null,
          onLongPressMoveUpdate: enabled ? _onLongPressMoveUpdate : null,
          onLongPressEnd: enabled ? _onLongPressEnd : null,
          onLongPressCancel: enabled ? _onLongPressCancel : null,
          child: TextButton(
            key: const ValueKey('chat-agent-mode'),
            focusNode: _focus,
            style: TextButton.styleFrom(
              foregroundColor: permissions.hasError ? qy.err : qy.ink,
              minimumSize: const Size(44, 40),
              // 尾部图标字形自带约 2dp 留白，尾内边距收到 6 视觉上仍与首部平衡，
              // 也让模式与右侧上下文圆环的可见间距和圆环到发送按钮一致。
              padding: const EdgeInsetsDirectional.fromSTEB(10, 8, 6, 8),
              shape: const RoundedRectangleBorder(
                borderRadius: AppRadius.innerAll,
              ),
            ),
            onPressed: enabled
                ? () => _animation.isForwardOrCompleted
                      ? _menu.close()
                      : _menu.open()
                : permissions.hasError &&
                      !savingPermissionMode &&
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
                const SizedBox(width: 5),
                ExcludeSemantics(
                  child: AnimatedSwitcher(
                    duration: reduced ? Duration.zero : AppMotion.effects,
                    child: Icon(
                      triggerIcon,
                      key: ValueKey(
                        permissions.hasError
                            ? 'error'
                            : (mode?.name ?? 'loading'),
                      ),
                      size: 14,
                      color: permissions.hasError
                          ? qy.err
                          : controller.isOpen
                          ? qy.ink
                          : qy.ink2,
                    ),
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

class _PermissionModeMenuOption extends StatelessWidget {
  const _PermissionModeMenuOption({
    required this.option,
    required this.optionKey,
    required this.selected,
    required this.enabled,
    required this.reduced,
    required this.width,
    required this.delay,
    required this.hoveredOption,
    required this.onPressed,
  });

  final PermissionMode option;
  final GlobalKey optionKey;
  final bool selected;
  final bool enabled;
  final bool reduced;
  final double width;
  final Duration delay;
  final ValueNotifier<PermissionMode?> hoveredOption;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return QiaoyueReveal(
      kind: QiaoyueRevealKind.up,
      delay: delay,
      child: Padding(
        key: optionKey,
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: ValueListenableBuilder<PermissionMode?>(
          valueListenable: hoveredOption,
          builder: (context, hovered, _) {
            final isHovered = hovered == option;
            return AppMenuItemButton(
              key: ValueKey('permission-mode-${option.name}'),
              onPressed: enabled ? onPressed : null,
              style: ButtonStyle(
                minimumSize: const WidgetStatePropertyAll(Size(48, 48)),
                padding: const WidgetStatePropertyAll(
                  EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                ),
                backgroundColor: WidgetStatePropertyAll(
                  isHovered
                      ? qy.track
                      : selected
                      ? qy.sel
                      : Colors.transparent,
                ),
                foregroundColor: WidgetStatePropertyAll(qy.ink),
                shape: WidgetStatePropertyAll(
                  RoundedRectangleBorder(
                    borderRadius: AppRadius.innerAll,
                    side: isHovered
                        ? BorderSide(color: qy.ink)
                        : selected
                        ? BorderSide(color: qy.line)
                        : BorderSide.none,
                  ),
                ),
                animationDuration: reduced ? Duration.zero : AppMotion.effects,
              ),
              child: Semantics(
                selected: selected,
                child: SizedBox(
                  width: math.max(48, width - 32),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: ExcludeSemantics(
                          child: Icon(
                            permissionModeIcon(option),
                            size: 16,
                            color: selected || isHovered ? qy.ink : qy.ink2,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              option.label,
                              style: TextStyle(
                                fontSize: 14,
                                height: 20 / 14,
                                fontWeight: selected || isHovered
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                                color: qy.ink,
                              ),
                            ),
                            const SizedBox(height: 1),
                            Text(
                              option.description,
                              maxLines: 3,
                              style: TextStyle(
                                fontSize: 12,
                                height: 16 / 12,
                                color: qy.ink2,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
