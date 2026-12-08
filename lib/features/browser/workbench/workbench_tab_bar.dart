import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_menu_anchor.dart';
import 'workbench_models.dart';

/// 右侧工作台底部标签栏（严格对齐设计稿 04 / 07 / 08 左列）。
///
/// 尺寸契约：
/// - 栏高 48dp（底部叠加 SafeArea），surface 底色 + 顶部 1dp line；
/// - 标签视觉高 32dp、圆角 8dp、间距 6dp、水平外边距 8dp，整条 48dp 为触控区；
/// - 当前标签显示 24×48 行内关闭按钮；其他标签长按呼出菜单；
/// - 4 种状态指示：相月操作中（5dp 茜菱形 + 2dp 茜晕 1.6s 呼吸）、等你操作（8dp 茜空心环）、
///   加载中（标签底缘 2dp 茜进度条）、加载失败（赭色 circleAlert 替代类型图标）；
/// - 列表最后一项为 32×32 新建按钮，随列表横滚；展开菜单时 track 底且加号旋 45°。
class WorkbenchTabBar extends StatefulWidget {
  static const double barHeight = 48;

  const WorkbenchTabBar({
    required this.state,
    required this.onSelectTab,
    required this.onCloseTab,
    required this.onCloseOtherTabs,
    required this.onAddTab,
    this.awaitingExternalUser = false,
    this.streamingSideAskThreadIds = const {},
    this.bottomSafePadding,
    super.key,
  });

  final OwnerWorkbenchState state;
  final ValueChanged<String> onSelectTab;
  final ValueChanged<String> onCloseTab;
  final ValueChanged<String> onCloseOtherTabs;
  final ValueChanged<WorkbenchTabKind> onAddTab;
  final bool awaitingExternalUser;
  final Set<String> streamingSideAskThreadIds;

  /// 由外层工作台显式注入底部系统安全区（通常取 `viewPadding.bottom`），
  /// 避免输入法升起过程中 `padding.bottom` 收缩导致标签栏下移抖动。
  final double? bottomSafePadding;

  @override
  State<WorkbenchTabBar> createState() => _WorkbenchTabBarState();
}

class _WorkbenchTabBarState extends State<WorkbenchTabBar>
    with SingleTickerProviderStateMixin {
  final MenuController _addMenuController = MenuController();
  late final AnimationController _plusRotation = AnimationController(
    vsync: this,
    duration: AppMotion.chevronBounce,
    reverseDuration: AppMotion.menuClose,
  );
  late final Animation<double> _plusTurns = CurvedAnimation(
    parent: _plusRotation,
    curve: AppMotion.chevronCurve,
    reverseCurve: AppMotion.criticalFastReverseCurve,
  ).drive(Tween<double>(begin: 0, end: 0.125)); // 45° = 1/8 圈
  bool _addMenuOpen = false;

  @override
  void dispose() {
    _plusRotation.dispose();
    super.dispose();
  }

  void _setAddMenuOpen(bool open) {
    if (_addMenuOpen == open) return;
    setState(() => _addMenuOpen = open);
    final reduced = AppMotion.reduce(context);
    if (reduced) {
      _plusRotation.value = open ? 1.0 : 0.0;
    } else if (open) {
      _plusRotation.forward();
    } else {
      _plusRotation.reverse();
    }
  }

  void _toggleAddMenu() {
    if (_addMenuController.isOpen) {
      _addMenuController.close();
    } else {
      _addMenuController.open();
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final activeId = widget.state.activeTab?.id;
    final tabs = widget.state.tabs;

    final bottomPadding =
        widget.bottomSafePadding ?? MediaQuery.paddingOf(context).bottom;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: qy.surface,
        border: Border(top: BorderSide(color: qy.line)),
      ),
      child: Padding(
        padding: EdgeInsets.only(bottom: bottomPadding),
        child: SizedBox(
          height: WorkbenchTabBar.barHeight,
          child: SingleChildScrollView(
            key: const ValueKey('workbench-tab-scroll'),
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              children: [
                for (var i = 0; i < tabs.length; i++) ...[
                  if (i > 0) const SizedBox(width: 6),
                  _WorkbenchTabChip(
                    key: ValueKey('workbench-tab-${tabs[i].id}'),
                    tab: tabs[i],
                    active: tabs[i].id == activeId,
                    status: tabs[i].effectiveStatus(
                      isAgentActingTab:
                          widget.state.isAgentOperatingTab(tabs[i].id) ||
                          (tabs[i].kind == WorkbenchTabKind.sideAsk &&
                              tabs[i].sideAskThreadId != null &&
                              widget.streamingSideAskThreadIds.contains(
                                tabs[i].sideAskThreadId,
                              )),
                      isAwaitingUserTab:
                          widget.state.isAwaitingUserOnTab(tabs[i].id) ||
                          (widget.awaitingExternalUser &&
                              tabs[i].id ==
                                  (widget.state.agentTabId ?? activeId)),
                    ),
                    canCloseOthers: tabs.length > 1,
                    onTap: () => widget.onSelectTab(tabs[i].id),
                    onClose: () => widget.onCloseTab(tabs[i].id),
                    onCloseOthers: () => widget.onCloseOtherTabs(tabs[i].id),
                  ),
                ],
                if (tabs.isNotEmpty) const SizedBox(width: 6),
                _buildAddTabButton(qy),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAddTabButton(QiaoyueColors qy) {
    const menuWidth = 176.0;
    final itemStyle = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size(menuWidth - 12, 44)),
      maximumSize: const WidgetStatePropertyAll(Size(menuWidth - 12, 44)),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 12),
      ),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      foregroundColor: WidgetStatePropertyAll(qy.ink),
      textStyle: const WidgetStatePropertyAll(
        TextStyle(fontSize: 14, height: 21 / 14, fontWeight: FontWeight.w400),
      ),
    );

    return AppMenuAnchor(
      controller: _addMenuController,
      onOpen: () => _setAddMenuOpen(true),
      onClose: () => _setAddMenuOpen(false),
      // 右缘与新建按钮对齐；底部无空间时自动翻到按钮上方且留 4dp 间距（对齐设计稿 04）。
      alignmentOffset: const Offset(-menuWidth, 4),
      style: MenuStyle(
        alignment: AlignmentDirectional.bottomEnd,
        backgroundColor: WidgetStatePropertyAll(qy.surface),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        shadowColor: WidgetStatePropertyAll(qy.shadow),
        elevation: const WidgetStatePropertyAll(6),
        padding: const WidgetStatePropertyAll(EdgeInsets.all(6)),
        minimumSize: const WidgetStatePropertyAll(Size(menuWidth, 0)),
        maximumSize: const WidgetStatePropertyAll(Size(menuWidth, 260)),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: qy.line),
          ),
        ),
      ),
      menuChildren: [
        AppMenuItemButton(
          key: const ValueKey('workbench-new-tab-browser'),
          style: itemStyle,
          leadingIcon: Icon(LucideIcons.globe, size: 16, color: qy.ink2),
          onPressed: () => widget.onAddTab(WorkbenchTabKind.browser),
          child: const Text('浏览器'),
        ),
        AppMenuItemButton(
          key: const ValueKey('workbench-new-tab-files'),
          style: itemStyle,
          leadingIcon: Icon(LucideIcons.folder, size: 16, color: qy.ink2),
          onPressed: () => widget.onAddTab(WorkbenchTabKind.files),
          child: const Text('文件管理'),
        ),
        AppMenuItemButton(
          key: const ValueKey('workbench-new-tab-sideask'),
          style: itemStyle,
          leadingIcon: Icon(
            LucideIcons.messageCircleQuestionMark,
            size: 16,
            color: qy.ink2,
          ),
          onPressed: () => widget.onAddTab(WorkbenchTabKind.sideAsk),
          child: const Text('侧问'),
        ),
      ],
      builder: (context, controller, child) => Semantics(
        button: true,
        toggled: _addMenuOpen,
        label: '新建标签',
        child: Tooltip(
          message: '新建标签',
          child: GestureDetector(
            key: const ValueKey('workbench-add-tab-button'),
            behavior: HitTestBehavior.opaque,
            onTap: _toggleAddMenu,
            child: SizedBox(
              width: 36,
              height: 48,
              child: Center(
                child: AnimatedContainer(
                  duration: AppMotion.reduce(context)
                      ? Duration.zero
                      : AppMotion.effects,
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: _addMenuOpen ? qy.track : Colors.transparent,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: _addMenuOpen ? qy.track : qy.line,
                    ),
                  ),
                  alignment: Alignment.center,
                  child: RotationTransition(
                    turns: _plusTurns,
                    child: Icon(LucideIcons.plus, size: 16, color: qy.ink),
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

class _WorkbenchTabChip extends StatefulWidget {
  const _WorkbenchTabChip({
    required this.tab,
    required this.active,
    required this.status,
    required this.canCloseOthers,
    required this.onTap,
    required this.onClose,
    required this.onCloseOthers,
    super.key,
  });

  final WorkbenchTab tab;
  final bool active;
  final WorkbenchTabStatus status;
  final bool canCloseOthers;
  final VoidCallback onTap;
  final VoidCallback onClose;
  final VoidCallback onCloseOthers;

  @override
  State<_WorkbenchTabChip> createState() => _WorkbenchTabChipState();
}

class _WorkbenchTabChipState extends State<_WorkbenchTabChip> {
  final MenuController _contextMenu = MenuController();

  IconData _leadingIcon() {
    if (widget.status == WorkbenchTabStatus.failed) {
      return LucideIcons.circleAlert;
    }
    return switch (widget.tab.kind) {
      WorkbenchTabKind.browser => LucideIcons.globe,
      WorkbenchTabKind.files => LucideIcons.folder,
      WorkbenchTabKind.sideAsk => LucideIcons.messageCircleQuestionMark,
    };
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final hasTrailingStatus =
        widget.status == WorkbenchTabStatus.acting ||
        widget.status == WorkbenchTabStatus.awaitingUser;
    final rightPadding = widget.active ? 2.0 : (hasTrailingStatus ? 8.0 : 10.0);
    final iconColor = widget.status == WorkbenchTabStatus.failed
        ? qy.err
        : (widget.active ? qy.ink : qy.ink2);
    final labelColor = widget.active ? qy.ink : qy.ink2;

    final chipBody = SizedBox(
      height: 48,
      child: Center(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: Container(
            height: 32,
            decoration: BoxDecoration(
              color: widget.active ? qy.track : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: widget.active ? qy.ink : qy.line),
            ),
            child: Stack(
              alignment: Alignment.centerLeft,
              children: [
                Padding(
                  padding: EdgeInsets.only(left: 8, right: rightPadding),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(_leadingIcon(), size: 14, color: iconColor),
                      const SizedBox(width: 5),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 96),
                        child: Text(
                          widget.tab.displayTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            height: 18 / 12,
                            fontWeight: widget.active
                                ? FontWeight.w600
                                : FontWeight.w400,
                            color: labelColor,
                          ),
                        ),
                      ),
                      if (widget.status == WorkbenchTabStatus.acting) ...[
                        const SizedBox(width: 5),
                        const _ActingDiamondIndicator(),
                      ] else if (widget.status ==
                          WorkbenchTabStatus.awaitingUser) ...[
                        const SizedBox(width: 5),
                        const _AwaitingRingIndicator(),
                      ],
                      if (widget.active) ...[
                        const SizedBox(width: 3),
                        Semantics(
                          button: true,
                          label: '关闭标签',
                          child: GestureDetector(
                            key: ValueKey('workbench-close-${widget.tab.id}'),
                            behavior: HitTestBehavior.opaque,
                            onTap: widget.onClose,
                            child: SizedBox(
                              width: 24,
                              height: 32,
                              child: Center(
                                child: Icon(
                                  LucideIcons.x,
                                  size: 12,
                                  color: qy.ink2,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (widget.status == WorkbenchTabStatus.loading)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: 2,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: FractionallySizedBox(
                        key: ValueKey('workbench-progress-${widget.tab.id}'),
                        widthFactor: widget.tab.progress.clamp(0.12, 1.0),
                        child: ColoredBox(
                          color: qy.accent,
                          child: const SizedBox.expand(),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );

    if (widget.active) {
      return Semantics(
        selected: true,
        label: widget.tab.displayTitle,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: chipBody,
        ),
      );
    }

    // 非当前标签：点击切换，长按呼出关闭菜单（对齐设计稿 08）。
    const menuWidth = 156.0;
    final itemStyle = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size(menuWidth - 12, 44)),
      maximumSize: const WidgetStatePropertyAll(Size(menuWidth - 12, 44)),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 12),
      ),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      foregroundColor: WidgetStatePropertyAll(qy.ink),
      textStyle: const WidgetStatePropertyAll(
        TextStyle(fontSize: 14, height: 21 / 14),
      ),
    );

    return AppMenuAnchor(
      controller: _contextMenu,
      alignmentOffset: const Offset(0, 4),
      style: MenuStyle(
        alignment: AlignmentDirectional.bottomStart,
        backgroundColor: WidgetStatePropertyAll(qy.surface),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        shadowColor: WidgetStatePropertyAll(qy.shadow),
        elevation: const WidgetStatePropertyAll(6),
        padding: const WidgetStatePropertyAll(EdgeInsets.all(6)),
        minimumSize: const WidgetStatePropertyAll(Size(menuWidth, 0)),
        maximumSize: const WidgetStatePropertyAll(Size(menuWidth, 160)),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: qy.line),
          ),
        ),
      ),
      menuChildren: [
        AppMenuItemButton(
          style: itemStyle,
          leadingIcon: Icon(LucideIcons.x, size: 16, color: qy.ink2),
          onPressed: widget.onClose,
          child: const Text('关闭标签'),
        ),
        if (widget.canCloseOthers)
          AppMenuItemButton(
            style: itemStyle,
            leadingIcon: Icon(LucideIcons.layers, size: 16, color: qy.ink2),
            onPressed: widget.onCloseOthers,
            child: const Text('关闭其他标签'),
          ),
      ],
      builder: (context, controller, child) => Semantics(
        button: true,
        label: widget.tab.displayTitle,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          onLongPress: controller.open,
          child: chipBody,
        ),
      ),
    );
  }
}

/// 5dp 茜色菱形 + 2dp 茜晕，呼吸周期 1.6s（减少动画偏好下静默呈现）。
class _ActingDiamondIndicator extends StatefulWidget {
  const _ActingDiamondIndicator();

  @override
  State<_ActingDiamondIndicator> createState() =>
      _ActingDiamondIndicatorState();
}

class _ActingDiamondIndicatorState extends State<_ActingDiamondIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _breathe = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (AppMotion.reduce(context)) {
      _breathe.stop();
      _breathe.value = 0.5;
    } else if (!_breathe.isAnimating) {
      _breathe.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _breathe.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Semantics(
      container: true,
      label: '相月操作中',
      child: AnimatedBuilder(
        key: const ValueKey('workbench-status-acting'),
        animation: _breathe,
        builder: (context, _) {
          final spread = 1.5 + _breathe.value * 1.2;
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: Transform.rotate(
              angle: 0.7853981633974483, // 45°
              child: Container(
                width: 5,
                height: 5,
                decoration: BoxDecoration(
                  color: qy.accent,
                  borderRadius: BorderRadius.circular(1),
                  boxShadow: [BoxShadow(color: qy.halo, spreadRadius: spread)],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// 8dp 茜色空心环（等你操作）。
class _AwaitingRingIndicator extends StatelessWidget {
  const _AwaitingRingIndicator();

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Semantics(
      container: true,
      label: '等你操作',
      child: Padding(
        key: const ValueKey('workbench-status-awaiting'),
        padding: const EdgeInsets.symmetric(horizontal: 1),
        child: Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: qy.accent, width: 2),
          ),
        ),
      ),
    );
  }
}
