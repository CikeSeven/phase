import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_motion.dart';
import '../theme/app_radius.dart';
import '../theme/app_spacing.dart';

/// 巧月锚点菜单：展开 420ms 回弹弹簧（缩放 0.92→1 + 10dp 位移）+ 120ms 淡入；
/// 收起 240ms 临界阻尼（不回弹）+ 120ms 淡出。
class AppMenuAnchor extends StatefulWidget {
  const AppMenuAnchor({
    required this.controller,
    required this.menuChildren,
    required this.builder,
    this.childFocusNode,
    this.style = const MenuStyle(),
    this.alignmentOffset = Offset.zero,
    this.onOpen,
    this.onClose,
    this.onAnimationStatusChanged,
    this.surfaceBuilder,
    this.registerBackHistory = true,
    super.key,
  });

  static int _openCount = 0;

  /// 当前是否存在已打开的锚点菜单；用于让侧栏预测性返回把返回键优先让给顶层浮层菜单。
  static bool get hasOpenMenu => _openCount > 0;

  final MenuController controller;
  final List<Widget> menuChildren;
  final RawMenuAnchorChildBuilder builder;
  final FocusNode? childFocusNode;
  final MenuStyle style;
  final Offset alignmentOffset;
  final VoidCallback? onOpen;
  final VoidCallback? onClose;
  final ValueChanged<AnimationStatus>? onAnimationStatusChanged;

  /// 是否在菜单打开期间自动向当前 [ModalRoute] 注册 [LocalHistoryEntry]，
  /// 确保系统返回键 / 手势优先关闭菜单而非直接关闭所在页面或工作台。
  final bool registerBackHistory;

  /// 替换默认表面并接收夹紧透明度动画（0..1，不会超调）。
  final Widget Function(
    BuildContext context,
    Animation<double> animation,
    Widget child,
  )?
  surfaceBuilder;

  @override
  State<AppMenuAnchor> createState() => _AppMenuAnchorState();
}

class _AppMenuAnchorState extends State<AppMenuAnchor>
    with SingleTickerProviderStateMixin {
  late final _animation = AnimationController(
    vsync: this,
    duration: AppMotion.menuOpen,
    reverseDuration: AppMotion.menuClose,
  )..addStatusListener(_statusChanged);
  late final _transform = CurvedAnimation(
    parent: _animation,
    curve: AppMotion.menuCurve,
    reverseCurve: AppMotion.menuReverseCurve,
  );
  // 120ms 淡入 / 120ms 淡出，夹紧 [0, 1] 避免回弹超调触发 Opacity 断言。
  late final _opacity = CurvedAnimation(
    parent: _animation,
    curve: const Interval(0, 120 / 420, curve: Curves.easeOut),
    reverseCurve: const Interval(0.5, 1.0, curve: Curves.easeIn),
  );
  final _menuFocus = FocusScopeNode();
  final _scroll = ScrollController();
  VoidCallback? _hideOverlay;
  LocalHistoryEntry? _historyEntry;
  bool _reduced = false;
  bool _countedOpen = false;

  bool get _interactive => _animation.status.isForwardOrCompleted;

  void _ensureBackHistory() {
    if (!widget.registerBackHistory || _historyEntry != null) return;
    final route = ModalRoute.of(context);
    if (route == null) return;
    late final LocalHistoryEntry entry;
    entry = LocalHistoryEntry(
      impliesAppBarDismissal: false,
      onRemove: () {
        if (_historyEntry == entry) {
          _historyEntry = null;
          _setOpenCount(false);
          widget.controller.close();
        }
      },
    );
    _historyEntry = entry;
    route.addLocalHistoryEntry(entry);
  }

  void _removeBackHistory() {
    final entry = _historyEntry;
    if (entry == null) return;
    _historyEntry = null;
    entry.remove();
  }

  void _setOpenCount(bool isOpen) {
    if (isOpen && !_countedOpen) {
      _countedOpen = true;
      AppMenuAnchor._openCount += 1;
    } else if (!isOpen && _countedOpen) {
      _countedOpen = false;
      AppMenuAnchor._openCount = math.max(0, AppMenuAnchor._openCount - 1);
    }
  }

  void _syncAndroidBack() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      NavigationNotification(canHandlePop: Navigator.of(context).canPop())
          .dispatch(context);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = AppMotion.reduce(context);
    _animation.duration = _reduced ? Duration.zero : AppMotion.menuOpen;
    _animation.reverseDuration = _reduced ? Duration.zero : AppMotion.menuClose;
    if (_reduced && _animation.isAnimating) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _reduced) _animation.value = _interactive ? 1 : 0;
      });
    }
  }

  void _statusChanged(AnimationStatus status) {
    setState(() {});
    widget.onAnimationStatusChanged?.call(status);
    if (status == AnimationStatus.dismissed) _finishClose();
  }

  void _open(Offset? position, VoidCallback showOverlay) {
    // 反向展开沿用当前浮层和进度，不重建内容，也不遗留上次收起的回调。
    _hideOverlay = null;
    _setOpenCount(true);
    _ensureBackHistory();
    _syncAndroidBack();
    if (!widget.controller.isOpen) {
      showOverlay();
    } else if (!_interactive) {
      widget.onOpen?.call();
    }
    if (!_interactive) _animation.forward();
  }

  void _close(VoidCallback hideOverlay) {
    if (!widget.controller.isOpen) return;
    _hideOverlay = hideOverlay;
    _setOpenCount(false);
    _removeBackHistory();
    _syncAndroidBack();
    if (_menuFocus.hasFocus) widget.childFocusNode?.requestFocus();
    if (_animation.status == AnimationStatus.reverse) return;
    if (_reduced || _animation.value == 0) {
      _animation.value = 0;
      _finishClose();
    } else {
      _animation.reverse();
    }
  }

  void _finishClose() {
    final hide = _hideOverlay;
    _hideOverlay = null;
    hide?.call();
  }

  void _overlayChanged(VoidCallback? callback, {required bool isOpen}) {
    if (isOpen) {
      _setOpenCount(true);
      _ensureBackHistory();
    } else {
      _setOpenCount(false);
      _removeBackHistory();
    }
    callback?.call();
    // 菜单可能增删 LocalHistoryEntry，首页也需要同步 Android 的返回处理状态。
    _syncAndroidBack();
  }

  void _moveFocus({required bool forward}) {
    if (!_interactive || _menuFocus.context == null) return;
    if (_menuFocus.hasFocus) {
      forward ? _menuFocus.nextFocus() : _menuFocus.previousFocus();
    } else {
      final policy = FocusTraversalGroup.of(_menuFocus.context!);
      final node = forward
          ? policy.findFirstFocus(_menuFocus, ignoreCurrentFocus: true)
          : policy.findLastFocus(_menuFocus, ignoreCurrentFocus: true);
      node?.requestFocus();
    }
  }

  Widget _shortcuts(Widget child) => CallbackShortcuts(
    bindings: {
      if (widget.controller.isOpen) ...{
        const SingleActivator(LogicalKeyboardKey.escape):
            widget.controller.close,
        const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
            _moveFocus(forward: true),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
            _moveFocus(forward: false),
      },
    },
    child: child,
  );

  @override
  void dispose() {
    _setOpenCount(false);
    _removeBackHistory();
    _hideOverlay = null;
    _transform.dispose();
    _opacity.dispose();
    _animation.dispose();
    _menuFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RawMenuAnchor(
    controller: widget.controller,
    childFocusNode: widget.childFocusNode,
    consumeOutsideTaps: true,
    onOpenRequested: _open,
    onCloseRequested: _close,
    onOpen: () => _overlayChanged(widget.onOpen, isOpen: true),
    onClose: () => _overlayChanged(widget.onClose, isOpen: false),
    builder: (context, controller, child) =>
        _shortcuts(widget.builder(context, controller, child)),
    overlayBuilder: _buildOverlay,
  );

  Widget _buildOverlay(BuildContext context, RawMenuOverlayInfo info) {
    final theme = Theme.of(context);
    final style = widget.style.merge(MenuTheme.of(context).style);
    final direction = Directionality.of(context);
    final media = MediaQuery.of(context);
    final viewport = media.padding.deflateRect(
      media.viewInsets.deflateRect(Offset.zero & info.overlaySize),
    );
    final screens = DisplayFeatureSubScreen.subScreensInBounds(
      viewport,
      DisplayFeatureSubScreen.avoidBounds(media),
    );
    final screen = screens.reduce(
      (a, b) =>
          (a.center - info.anchorRect.center).distanceSquared <=
              (b.center - info.anchorRect.center).distanceSquared
          ? a
          : b,
    );
    final bounds = screen.deflate(AppSpacing.s);
    final layout = _MenuLayout(
      progress: _transform,
      anchor: info.anchorRect,
      bounds: bounds,
      alignment: style.alignment ?? AlignmentDirectional.bottomStart,
      offset: widget.alignmentOffset,
      position: info.position,
      direction: direction,
    );
    return Flow.unwrapped(
      clipBehavior: Clip.none,
      delegate: layout,
      children: [
        TapRegion(
          groupId: info.tapRegionGroupId,
          consumeOutsideTaps: true,
          onTapOutside: (_) => widget.controller.close(),
          child: ExcludeSemantics(
            excluding: !_interactive,
            child: ExcludeFocus(
              excluding: !_interactive,
              child: IgnorePointer(
                ignoring: !_interactive,
                child: Semantics(
                  scopesRoute: true,
                  explicitChildNodes: true,
                  child: FocusTraversalGroup(
                    child: FocusScope(
                      node: _menuFocus,
                      skipTraversal: true,
                      child: _shortcuts(_buildPanel(theme, style)),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPanel(ThemeData theme, MenuStyle style) {
    final minimum = style.minimumSize?.resolve({}) ?? Size.zero;
    final maximum =
        style.maximumSize?.resolve({}) ??
        const Size(double.infinity, double.infinity);
    final content = Padding(
      padding: style.padding?.resolve({}) ?? const EdgeInsets.all(AppSpacing.s),
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(
          scrollbars: false,
          overscroll: false,
          physics: const ClampingScrollPhysics(),
        ),
        child: Scrollbar(
          controller: _scroll,
          thumbVisibility: _animation.status == AnimationStatus.completed,
          child: SingleChildScrollView(
            controller: _scroll,
            primary: false,
            child: ListBody(children: widget.menuChildren),
          ),
        ),
      ),
    );
    final surface =
        widget.surfaceBuilder?.call(context, _opacity, content) ??
        Material(
          color:
              style.backgroundColor?.resolve({}) ??
              theme.colorScheme.surfaceContainer,
          surfaceTintColor:
              style.surfaceTintColor?.resolve({}) ?? Colors.transparent,
          shadowColor: style.shadowColor?.resolve({}),
          elevation: style.elevation?.resolve({}) ?? 2,
          shape:
              style.shape?.resolve({}) ??
              const RoundedRectangleBorder(borderRadius: AppRadius.cardAll),
          clipBehavior: Clip.antiAlias,
          child: content,
        );
    Widget panel = RepaintBoundary(child: IntrinsicWidth(child: surface));
    if (widget.surfaceBuilder == null) {
      panel = FadeTransition(
        opacity: _opacity,
        alwaysIncludeSemantics: true,
        child: panel,
      );
    }
    return ConstrainedBox(
      constraints: BoxConstraints(
        minWidth: minimum.width,
        minHeight: minimum.height,
        maxWidth: maximum.width,
        maxHeight: maximum.height,
      ),
      child: panel,
    );
  }
}

/// 保留 Material 条目样式；RawMenuAnchor 不会替条目自动关闭菜单。
class AppMenuItemButton extends StatelessWidget {
  const AppMenuItemButton({
    required this.onPressed,
    required this.child,
    this.style,
    this.leadingIcon,
    this.trailingIcon,
    super.key,
  });

  final VoidCallback? onPressed;
  final Widget child;
  final ButtonStyle? style;
  final Widget? leadingIcon;
  final Widget? trailingIcon;

  @override
  Widget build(BuildContext context) => MenuItemButton(
    closeOnActivate: false,
    overflowAxis: Axis.vertical,
    style: style,
    leadingIcon: leadingIcon,
    trailingIcon: trailingIcon,
    onPressed: onPressed == null
        ? null
        : () {
            if (!context.mounted) return;
            final anchor = context
                .findAncestorStateOfType<_AppMenuAnchorState>();
            if (anchor == null || !anchor._interactive) return;
            anchor.widget.controller.close();
            FocusManager.instance.applyFocusChangesIfNeeded();
            onPressed?.call();
          },
    child: child,
  );
}

class _MenuLayout extends FlowDelegate {
  const _MenuLayout({
    required this.progress,
    required this.anchor,
    required this.bounds,
    required this.alignment,
    required this.offset,
    required this.position,
    required this.direction,
  }) : super(repaint: progress);

  final Animation<double> progress;
  final Rect anchor;
  final Rect bounds;
  final AlignmentGeometry alignment;
  final Offset offset;
  final Offset? position;
  final TextDirection direction;

  @override
  BoxConstraints getConstraintsForChild(
    int index,
    BoxConstraints constraints,
  ) => BoxConstraints.loose(
    Size(math.max(0, bounds.width), math.max(0, bounds.height)),
  );

  ({Offset origin, bool openedAbove}) _resolve(Size childSize) {
    final rtl = direction == TextDirection.rtl;
    final directionalOffset = alignment is AlignmentDirectional && rtl
        ? Offset(-offset.dx, offset.dy)
        : offset;
    final origin = position == null
        ? alignment.resolve(direction).withinRect(anchor) + directionalOffset
        : anchor.topLeft + position!;
    var x = origin.dx - (rtl && position == null ? childSize.width : 0);
    var y = origin.dy;
    var openedAbove = false;
    if (position == null && y + childSize.height > bounds.bottom) {
      y = anchor.top - childSize.height - offset.dy;
      openedAbove = true;
    } else if (position == null && y < bounds.top) {
      y = anchor.bottom + offset.dy;
      openedAbove = false;
    }
    x = x.clamp(
      bounds.left,
      math.max(bounds.left, bounds.right - childSize.width),
    );
    y = y.clamp(
      bounds.top,
      math.max(bounds.top, bounds.bottom - childSize.height),
    );
    return (origin: Offset(x, y), openedAbove: openedAbove);
  }

  @override
  void paintChildren(FlowPaintingContext context) {
    final childSize = context.getChildSize(0)!;
    final resolved = _resolve(childSize);
    final origin = resolved.origin;
    final pivot = position == null ? anchor.center : anchor.topLeft + position!;
    final t = progress.value;
    final scale = 0.92 + 0.08 * t;
    final slideY = (resolved.openedAbove ? 10.0 : -10.0) * (1 - t);
    final translated =
        origin + (pivot - origin) * (1 - scale) + Offset(0, slideY);
    context.paintChild(
      0,
      transform: Matrix4.translationValues(translated.dx, translated.dy, 0)
        ..scaleByDouble(scale, scale, 1, 1),
    );
  }

  @override
  bool shouldRelayout(_MenuLayout oldDelegate) =>
      bounds.size != oldDelegate.bounds.size;

  @override
  bool shouldRepaint(_MenuLayout oldDelegate) =>
      progress != oldDelegate.progress ||
      anchor != oldDelegate.anchor ||
      bounds != oldDelegate.bounds ||
      alignment != oldDelegate.alignment ||
      offset != oldDelegate.offset ||
      position != oldDelegate.position ||
      direction != oldDelegate.direction;
}
