import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_menu_anchor.dart';
import '../../execution/virtual_display_preview_controller.dart';
import '../../workspace/terminal/terminal_backend.dart';
import '../../workspace/terminal/terminal_session.dart';
import '../../workspace/terminal/terminal_session_controller.dart';
import 'side_ask/side_ask_controller.dart';
import 'workbench_models.dart';
import '../../../core/widgets/icons/icons.dart';

/// 右侧工作台底部标签栏（严格对齐设计稿 04 / 07 / 08 左列）。
///
/// 尺寸契约：
/// - 标准字号下栏高 48dp（底部叠加 SafeArea），大字号下随行高弹性增高以防截断；
/// - 标签视觉最小高 32dp、圆角 8dp、间距 6dp、水平外边距 8dp，整条栏高为触控区；
/// - 当前标签显示 24×32 行内关闭按钮；其他标签长按呼出菜单；
/// - 4 种状态指示：相月操作中（5dp 茜菱形 + 2dp 茜晕 1.6s 呼吸）、等你操作（8dp 茜空心环）、
///   加载中（标签底缘 2dp 茜进度条）、加载失败（赭色 circleAlert 替代类型图标）；
/// - 列表最后一项为 32×32 新建按钮，随列表横滚；展开菜单时 track 底且加号旋 45°。
class WorkbenchTabBar extends StatefulWidget {
  static const double barHeight = 48;

  /// 计算当前字号缩放下的实际栏高：1.0× 时严格为 48dp，大字号下自适应不溢出。
  static double barHeightFor(BuildContext context) {
    final textHeight = MediaQuery.textScalerOf(context).scale(12) * (18 / 12);
    return math.max(barHeight, textHeight.ceilToDouble() + 26);
  }

  const WorkbenchTabBar({
    required this.state,
    required this.onSelectTab,
    required this.onCloseTab,
    required this.onCloseOtherTabs,
    required this.onAddTab,
    this.awaitingExternalUser = false,
    this.streamingSideAskThreadIds,
    this.terminalSnapshots,
    this.bottomSafePadding,
    super.key,
  });

  final OwnerWorkbenchState state;
  final ValueChanged<String> onSelectTab;
  final ValueChanged<String> onCloseTab;
  final ValueChanged<String> onCloseOtherTabs;
  final ValueChanged<WorkbenchTabKind> onAddTab;
  final bool awaitingExternalUser;

  /// 外部覆盖的流式侧问线程集合；为 null 时由每个侧问标签独立通过细粒度 selector 订阅，避免高频重建整栏。
  final Set<String>? streamingSideAskThreadIds;

  /// 外部覆盖的终端快照表；为 null 时由每个终端标签独立通过细粒度 selector 订阅。
  final Map<String, TerminalSessionSnapshot>? terminalSnapshots;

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
    final effectiveBarHeight = WorkbenchTabBar.barHeightFor(context);

    return DecoratedBox(
      decoration: BoxDecoration(
        color: qy.surface,
        border: Border(top: BorderSide(color: qy.line)),
      ),
      child: Padding(
        padding: EdgeInsets.only(bottom: bottomPadding),
        child: SizedBox(
          height: effectiveBarHeight,
          child: SingleChildScrollView(
            key: const ValueKey('workbench-tab-scroll'),
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              children: [
                for (var i = 0; i < tabs.length; i++) ...[
                  if (i > 0) const SizedBox(width: 6),
                  _WorkbenchTabSlot(
                    key: ValueKey('workbench-tab-slot-${tabs[i].id}'),
                    state: widget.state,
                    tab: tabs[i],
                    activeId: activeId,
                    awaitingExternalUser: widget.awaitingExternalUser,
                    barHeight: effectiveBarHeight,
                    streamingSideAskThreadIds: widget.streamingSideAskThreadIds,
                    terminalSnapshots: widget.terminalSnapshots,
                    canCloseOthers: tabs.length > 1,
                    onTap: () => widget.onSelectTab(tabs[i].id),
                    onClose: () => widget.onCloseTab(tabs[i].id),
                    onCloseOthers: () => widget.onCloseOtherTabs(tabs[i].id),
                  ),
                ],
                if (tabs.isNotEmpty) const SizedBox(width: 6),
                _buildAddTabButton(qy, effectiveBarHeight),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAddTabButton(QiaoyueColors qy, double effectiveBarHeight) {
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
        maximumSize: const WidgetStatePropertyAll(Size(menuWidth, 300)),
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
          leadingIcon: QiaoyueIcon(
            QiaoyueIcons.browser,
            size: 16,
            color: qy.ink2,
          ),
          onPressed: () => widget.onAddTab(WorkbenchTabKind.browser),
          child: const Text('浏览器'),
        ),
        AppMenuItemButton(
          key: const ValueKey('workbench-new-tab-files'),
          style: itemStyle,
          leadingIcon: QiaoyueIcon(
            QiaoyueIcons.folder,
            size: 16,
            color: qy.ink2,
          ),
          onPressed: () => widget.onAddTab(WorkbenchTabKind.files),
          child: const Text('文件管理'),
        ),
        AppMenuItemButton(
          key: const ValueKey('workbench-new-tab-terminal'),
          style: itemStyle,
          leadingIcon: QiaoyueIcon(
            QiaoyueIcons.terminal,
            size: 16,
            color: qy.ink2,
          ),
          onPressed: () => widget.onAddTab(WorkbenchTabKind.terminal),
          child: const Text('终端'),
        ),
        AppMenuItemButton(
          key: const ValueKey('workbench-new-tab-virtual-display'),
          style: itemStyle,
          leadingIcon: QiaoyueIcon(
            QiaoyueIcons.virtualDisplay,
            size: 16,
            color: qy.ink2,
          ),
          onPressed: () => widget.onAddTab(WorkbenchTabKind.virtualDisplay),
          child: const Text('虚拟屏'),
        ),
        AppMenuItemButton(
          key: const ValueKey('workbench-new-tab-sideask'),
          style: itemStyle,
          leadingIcon: QiaoyueIcon(
            QiaoyueIcons.sideAsk,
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
              height: effectiveBarHeight,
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
                    child: QiaoyueIcon(
                      QiaoyueIcons.add,
                      size: 16,
                      color: qy.ink,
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

/// 按标签类型按需订阅最小状态切片，避免侧问流式推送或终端事件触发整个工作台与其余标签重建。
class _WorkbenchTabSlot extends StatelessWidget {
  const _WorkbenchTabSlot({
    required this.state,
    required this.tab,
    required this.activeId,
    required this.awaitingExternalUser,
    required this.barHeight,
    required this.canCloseOthers,
    required this.onTap,
    required this.onClose,
    required this.onCloseOthers,
    this.streamingSideAskThreadIds,
    this.terminalSnapshots,
    super.key,
  });

  final OwnerWorkbenchState state;
  final WorkbenchTab tab;
  final String? activeId;
  final bool awaitingExternalUser;
  final double barHeight;
  final Set<String>? streamingSideAskThreadIds;
  final Map<String, TerminalSessionSnapshot>? terminalSnapshots;
  final bool canCloseOthers;
  final VoidCallback onTap;
  final VoidCallback onClose;
  final VoidCallback onCloseOthers;

  Widget _buildChip({
    required WorkbenchTabStatus status,
    String? titleOverride,
    bool isTerminalConnected = false,
  }) => _WorkbenchTabChip(
    key: ValueKey('workbench-tab-${tab.id}'),
    tab: tab,
    active: tab.id == activeId,
    status: status,
    barHeight: barHeight,
    displayTitleOverride: titleOverride,
    isTerminalConnected: isTerminalConnected,
    canCloseOthers: canCloseOthers,
    onTap: onTap,
    onClose: onClose,
    onCloseOthers: onCloseOthers,
  );

  Widget _buildTerminalChip(
    ({
      TerminalSessionStatus status,
      String? title,
      TerminalBackendKind backendKind,
    })?
    summary,
  ) {
    final status = switch (summary?.status) {
      TerminalSessionStatus.error => WorkbenchTabStatus.failed,
      TerminalSessionStatus.connecting => WorkbenchTabStatus.loading,
      _ => WorkbenchTabStatus.idle,
    };
    final titleOverride = summary == null
        ? null
        : (summary.title?.trim().isNotEmpty == true
              ? summary.title!.trim()
              : '${summary.backendKind.badgeLabel} 终端');
    return _buildChip(
      status: status,
      titleOverride: titleOverride,
      isTerminalConnected: summary?.status == TerminalSessionStatus.connected,
    );
  }

  Widget _buildStandardChip({required bool isSideAskStreaming}) {
    final status = tab.effectiveStatus(
      isAgentActingTab: state.isAgentOperatingTab(tab.id) || isSideAskStreaming,
      isAwaitingUserTab:
          state.isAwaitingUserOnTab(tab.id) ||
          (awaitingExternalUser && tab.id == (state.agentTabId ?? activeId)),
    );
    return _buildChip(status: status);
  }

  @override
  Widget build(BuildContext context) {
    if (tab.kind == WorkbenchTabKind.terminal) {
      if (terminalSnapshots != null) {
        final snap = terminalSnapshots![tab.id];
        return _buildTerminalChip(
          snap == null
              ? null
              : (
                  status: snap.status,
                  title: snap.title,
                  backendKind: snap.backendKind,
                ),
        );
      }
      return Consumer(
        builder: (context, ref, _) {
          final summary = ref.watch(
            terminalSessionControllerProvider.select((map) {
              final snap = map[tab.id];
              if (snap == null) return null;
              return (
                status: snap.status,
                title: snap.title,
                backendKind: snap.backendKind,
              );
            }),
          );
          return _buildTerminalChip(summary);
        },
      );
    }

    if (tab.kind == WorkbenchTabKind.virtualDisplay) {
      return Consumer(
        builder: (context, ref, _) {
          final summary = ref.watch(
            virtualDisplayPreviewControllerProvider.select(
              (s) => (
                active: s.active,
                agentControlled: s.agentControlled,
                title: s.active ? s.displayTitle : '虚拟屏',
                hasError: s.errorMessage != null && s.errorMessage!.isNotEmpty,
              ),
            ),
          );
          final status = summary.agentControlled
              ? WorkbenchTabStatus.acting
              : (summary.hasError
                    ? WorkbenchTabStatus.failed
                    : WorkbenchTabStatus.idle);
          return _buildChip(
            status: status,
            titleOverride: summary.title,
            isTerminalConnected: summary.active && !summary.agentControlled,
          );
        },
      );
    }

    if (tab.kind == WorkbenchTabKind.sideAsk && tab.sideAskThreadId != null) {
      final threadId = tab.sideAskThreadId!;
      if (streamingSideAskThreadIds != null) {
        return _buildStandardChip(
          isSideAskStreaming: streamingSideAskThreadIds!.contains(threadId),
        );
      }
      return Consumer(
        builder: (context, ref, _) {
          final streaming = ref.watch(
            sideAskControllerProvider.select(
              (map) => map.containsKey(threadId),
            ),
          );
          return _buildStandardChip(isSideAskStreaming: streaming);
        },
      );
    }

    return _buildStandardChip(isSideAskStreaming: false);
  }
}

class _WorkbenchTabChip extends StatefulWidget {
  const _WorkbenchTabChip({
    required this.tab,
    required this.active,
    required this.status,
    required this.barHeight,
    required this.canCloseOthers,
    required this.onTap,
    required this.onClose,
    required this.onCloseOthers,
    this.displayTitleOverride,
    this.isTerminalConnected = false,
    super.key,
  });

  final WorkbenchTab tab;
  final bool active;
  final WorkbenchTabStatus status;
  final double barHeight;
  final bool canCloseOthers;
  final VoidCallback onTap;
  final VoidCallback onClose;
  final VoidCallback onCloseOthers;
  final String? displayTitleOverride;
  final bool isTerminalConnected;

  @override
  State<_WorkbenchTabChip> createState() => _WorkbenchTabChipState();
}

class _WorkbenchTabChipState extends State<_WorkbenchTabChip> {
  final MenuController _contextMenu = MenuController();

  QiaoyueIconData _leadingIcon() {
    if (widget.status == WorkbenchTabStatus.failed) {
      return QiaoyueIcons.error;
    }
    return switch (widget.tab.kind) {
      WorkbenchTabKind.browser => QiaoyueIcons.browser,
      WorkbenchTabKind.files => QiaoyueIcons.folder,
      WorkbenchTabKind.terminal => QiaoyueIcons.terminal,
      WorkbenchTabKind.virtualDisplay => QiaoyueIcons.virtualDisplay,
      WorkbenchTabKind.sideAsk => QiaoyueIcons.sideAsk,
    };
  }

  /// 浏览器标签切到前台时罗盘摆针一次；其余标签与失败态画静态图标。
  Widget _buildLeadingIcon(Color color) {
    final icon = _leadingIcon();
    if (!identical(icon, QiaoyueIcons.browser)) {
      return QiaoyueIcon(icon, size: 14, color: color);
    }
    return QiaoyueAnimatedIcon.trigger(
      QiaoyueMotions.browser,
      trigger: widget.active ? true : null,
      size: 14,
      color: color,
    );
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final hasTrailingStatus =
        widget.status == WorkbenchTabStatus.acting ||
        widget.status == WorkbenchTabStatus.awaitingUser ||
        widget.isTerminalConnected;
    final rightPadding = widget.active ? 2.0 : (hasTrailingStatus ? 8.0 : 10.0);
    final iconColor = widget.status == WorkbenchTabStatus.failed
        ? qy.err
        : (widget.active ? qy.ink : qy.ink2);
    final labelColor = widget.active ? qy.ink : qy.ink2;
    final titleText = widget.displayTitleOverride ?? widget.tab.displayTitle;

    final chipBody = SizedBox(
      height: widget.barHeight,
      child: Center(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: Container(
            constraints: const BoxConstraints(minHeight: 32),
            decoration: BoxDecoration(
              color: widget.active ? qy.track : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: widget.active ? qy.ink : qy.line),
            ),
            child: Stack(
              alignment: Alignment.centerLeft,
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(8, 3, rightPadding, 3),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _buildLeadingIcon(iconColor),
                      const SizedBox(width: 5),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 96),
                        child: Text(
                          titleText,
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
                      ] else if (widget.isTerminalConnected) ...[
                        const SizedBox(width: 5),
                        ExcludeSemantics(
                          child: Container(
                            key: const ValueKey(
                              'workbench-status-terminal-connected',
                            ),
                            width: 5,
                            height: 5,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: qy.ready,
                            ),
                          ),
                        ),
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
                                child: QiaoyueIcon(
                                  QiaoyueIcons.close,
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
        label: titleText,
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
          leadingIcon: QiaoyueIcon(
            QiaoyueIcons.close,
            size: 16,
            color: qy.ink2,
          ),
          onPressed: widget.onClose,
          child: const Text('关闭标签'),
        ),
        if (widget.canCloseOthers)
          AppMenuItemButton(
            style: itemStyle,
            leadingIcon: QiaoyueIcon(
              QiaoyueIcons.tabs,
              size: 16,
              color: qy.ink2,
            ),
            onPressed: widget.onCloseOthers,
            child: const Text('关闭其他标签'),
          ),
      ],
      builder: (context, controller, child) => Semantics(
        button: true,
        label: titleText,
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
    return RepaintBoundary(
      child: Semantics(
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
                    boxShadow: [
                      BoxShadow(color: qy.halo, spreadRadius: spread),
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
