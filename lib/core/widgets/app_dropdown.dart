import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../theme/app_motion.dart';
import '../theme/app_radius.dart';
import '../theme/app_spacing.dart';
import '../theme/qiaoyue_colors.dart';
import 'app_menu_anchor.dart';

class AppDropdown<T extends Object> extends StatefulWidget {
  const AppDropdown({
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
    super.key,
    this.menuMinWidth = 0,
  }) : assert(menuMinWidth >= 0);

  final String label;
  final T value;
  final Map<T, String> options;
  final ValueChanged<T>? onChanged;
  final double menuMinWidth;

  @override
  State<AppDropdown<T>> createState() => _AppDropdownState<T>();
}

class _AppDropdownState<T extends Object> extends State<AppDropdown<T>> {
  final _menu = MenuController();
  final _focus = FocusNode();
  LocalHistoryEntry? _history;
  AnimationStatus _animationStatus = AnimationStatus.dismissed;
  bool get _enabled => widget.onChanged != null;

  void _toggle() {
    if (!_enabled) return;
    _animationStatus.isForwardOrCompleted ? _menu.close() : _menu.open();
  }

  @override
  void didUpdateWidget(AppDropdown<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_enabled && _menu.isOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_enabled) _menu.close();
      });
    }
  }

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

  @override
  void dispose() {
    _closed();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final reduced = AppMotion.reduce(context);
    final menuMinWidth = math.min(
      widget.menuMinWidth,
      MediaQuery.sizeOf(context).width - AppSpacing.l,
    );
    return LayoutBuilder(
      builder: (context, constraints) => AppMenuAnchor(
        controller: _menu,
        childFocusNode: _focus,
        onAnimationStatusChanged: (status) => _animationStatus = status,
        onOpen: _opened,
        onClose: _closed,
        alignmentOffset: const Offset(0, AppSpacing.xs),
        style: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(qy.surface),
          shadowColor: WidgetStatePropertyAll(qy.shadow),
          elevation: const WidgetStatePropertyAll(6),
          minimumSize: WidgetStatePropertyAll(
            Size(math.max(constraints.maxWidth, menuMinWidth), 0),
          ),
          maximumSize: WidgetStatePropertyAll(
            Size(math.max(constraints.maxWidth, menuMinWidth), double.infinity),
          ),
          padding: const WidgetStatePropertyAll(EdgeInsets.all(6)),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(
              borderRadius: AppRadius.cardAll,
              side: BorderSide(color: qy.line),
            ),
          ),
        ),
        menuChildren: [
          for (final entry in widget.options.entries)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: AppMenuItemButton(
                onPressed: !_enabled
                    ? null
                    : () {
                        if (mounted) widget.onChanged?.call(entry.key);
                      },
                style: ButtonStyle(
                  minimumSize: const WidgetStatePropertyAll(Size(48, 44)),
                  padding: const WidgetStatePropertyAll(
                    EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  ),
                  shape: const WidgetStatePropertyAll(
                    RoundedRectangleBorder(borderRadius: AppRadius.innerAll),
                  ),
                  backgroundColor: WidgetStatePropertyAll(
                    entry.key == widget.value ? qy.sel : Colors.transparent,
                  ),
                  foregroundColor: WidgetStatePropertyAll(qy.ink),
                  iconColor: WidgetStatePropertyAll(qy.accent),
                  textStyle: WidgetStatePropertyAll(
                    TextStyle(
                      fontSize: 14,
                      height: 20 / 14,
                      fontWeight: entry.key == widget.value
                          ? FontWeight.w600
                          : FontWeight.w400,
                    ),
                  ),
                  animationDuration: reduced
                      ? Duration.zero
                      : AppMotion.effects,
                ),
                trailingIcon: SizedBox.square(
                  dimension: 18,
                  child: entry.key == widget.value
                      ? ExcludeSemantics(
                          child: Icon(
                            LucideIcons.check,
                            size: 16,
                            color: qy.accent,
                          ),
                        )
                      : null,
                ),
                child: Semantics(
                  selected: entry.key == widget.value,
                  child: Text(entry.value),
                ),
              ),
            ),
        ],
        builder: (context, controller, _) => Semantics(
          button: true,
          enabled: _enabled,
          expanded: controller.isOpen,
          label: widget.label,
          value: widget.options[widget.value],
          child: Material(
            color: Colors.transparent,
            borderRadius: AppRadius.mediumAll,
            child: InkWell(
              focusNode: _focus,
              canRequestFocus: _enabled,
              borderRadius: AppRadius.mediumAll,
              onFocusChange: (_) {
                if (mounted) setState(() {});
              },
              onTap: _enabled ? _toggle : null,
              child: ExcludeSemantics(
                child: InputDecorator(
                  isFocused: controller.isOpen || _focus.hasFocus,
                  decoration: InputDecoration(
                    enabled: _enabled,
                    fillColor: qy.surface,
                    labelText: widget.label,
                    suffixIcon: Icon(
                      controller.isOpen
                          ? LucideIcons.chevronUp
                          : LucideIcons.chevronDown,
                      size: 18,
                      color: qy.ink2,
                    ),
                  ),
                  child: Text(
                    widget.options[widget.value]!,
                    style: TextStyle(
                      fontSize: 15,
                      height: 22 / 15,
                      color: _enabled ? qy.ink : qy.disFg,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
