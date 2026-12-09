import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_icon_badge.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../chat/chat_controller.dart';
import '../../execution/execution_controller.dart';
import '../../execution/task_activity.dart';
import '../../execution/virtual_display_preview_controller.dart';
import '../browser_clear_data_sheet.dart';
import 'side_ask/workbench_side_ask_view.dart';
import 'workbench_browser_view.dart';
import 'workbench_controller.dart';
import 'workbench_launcher_view.dart';
import 'workbench_models.dart';
import 'workbench_tab_bar.dart';
import 'workbench_terminal_view.dart';
import 'workbench_virtual_display_view.dart';
import 'workbench_workspace_files_view.dart';

/// 向消息区浏览器与虚拟屏工具卡片暴露「在工作台查看 / 悬浮预览」入口的轻量上下文作用域。
class WorkbenchHostScope extends InheritedWidget {
  const WorkbenchHostScope({
    required this.onOpenWorkbench,
    this.onOpenVirtualDisplay,
    this.onFloatVirtualDisplay,
    required super.child,
    super.key,
  });

  final void Function({String? tabId}) onOpenWorkbench;
  final VoidCallback? onOpenVirtualDisplay;
  final VoidCallback? onFloatVirtualDisplay;

  static void Function({String? tabId})? openOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<WorkbenchHostScope>()
      ?.onOpenWorkbench;

  static VoidCallback? openVirtualDisplayOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<WorkbenchHostScope>()
      ?.onOpenVirtualDisplay;

  static VoidCallback? floatVirtualDisplayOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<WorkbenchHostScope>()
      ?.onFloatVirtualDisplay;

  @override
  bool updateShouldNotify(WorkbenchHostScope oldWidget) =>
      oldWidget.onOpenWorkbench != onOpenWorkbench ||
      oldWidget.onOpenVirtualDisplay != onOpenVirtualDisplay ||
      oldWidget.onFloatVirtualDisplay != onFloatVirtualDisplay;
}

/// 右侧工作台主面板：承载浏览器、当前会话工作区文件管理与侧问多标签视图，
/// 底部固定 48dp 标签栏，并承接相月操作可视化、人工接管与关闭确认规则。
class WorkbenchPanel extends ConsumerStatefulWidget {
  const WorkbenchPanel({
    required this.ownerId,
    required this.onCollapse,
    this.conversationTitle,
    this.workspaceId,
    this.workingDirectory,
    this.viewportBuilder,
    this.virtualDisplayViewportBuilder,
    this.drawerOpenListenable,
    this.settledListenable,
    this.onNestedBackChanged,
    super.key,
  });

  final String ownerId;
  final VoidCallback onCollapse;
  final String? conversationTitle;
  final String? workspaceId;
  final String? workingDirectory;
  final WorkbenchBrowserViewportBuilder? viewportBuilder;
  final WorkbenchVirtualDisplayViewportBuilder? virtualDisplayViewportBuilder;

  /// 外层抽屉开关状态通知，用于控制虚拟屏零拷贝纹理仅在工作台展开时消费帧。
  final ValueListenable<bool>? drawerOpenListenable;

  /// 外层滑出容器的落稳通知；非空时延后原生标签同步至滑入动画结束后执行，避免动画中途抢占主线程。
  final ValueListenable<bool>? settledListenable;

  /// 当工作台内嵌视图（如文件管理进入子目录）持有局部返回层时上报，用于暂停外层预测性返回。
  final ValueChanged<bool>? onNestedBackChanged;

  @override
  ConsumerState<WorkbenchPanel> createState() => _WorkbenchPanelState();
}

class _WorkbenchPanelState extends ConsumerState<WorkbenchPanel> {
  bool _syncedOwner = false;
  String? _autoFocusBrowserTabId;
  StreamSubscription<WorkbenchDownloadNotice>? _downloadSub;

  @override
  void initState() {
    super.initState();
    widget.settledListenable?.addListener(_onSettledChanged);
    _bindWorkspaceAndListen();
    _scheduleSyncIfReady();
  }

  void _bindWorkspaceAndListen() {
    final controller = ref.read(workbenchControllerProvider.notifier);
    controller.bindWorkspace(
      widget.ownerId,
      workspaceId: widget.workspaceId,
      workingDirectory: widget.workingDirectory,
    );
    _downloadSub?.cancel();
    _downloadSub = controller.downloadNoticeStream().listen((notice) {
      if (!mounted || notice.ownerId != widget.ownerId) return;
      if (Scaffold.maybeOf(context) == null) return;
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: Text(notice.message)));
    });
  }

  @override
  void didUpdateWidget(covariant WorkbenchPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.settledListenable, widget.settledListenable)) {
      oldWidget.settledListenable?.removeListener(_onSettledChanged);
      widget.settledListenable?.addListener(_onSettledChanged);
    }
    if (oldWidget.ownerId != widget.ownerId ||
        oldWidget.workspaceId != widget.workspaceId ||
        oldWidget.workingDirectory != widget.workingDirectory) {
      _bindWorkspaceAndListen();
    }
    if (oldWidget.ownerId != widget.ownerId) {
      _syncedOwner = false;
      _scheduleSyncIfReady();
    }
  }

  @override
  void dispose() {
    unawaited(_downloadSub?.cancel());
    _downloadSub = null;
    widget.settledListenable?.removeListener(_onSettledChanged);
    super.dispose();
  }

  void _onSettledChanged() {
    if (widget.settledListenable?.value == true) {
      _scheduleSyncIfReady();
    }
  }

  void _scheduleSyncIfReady() {
    if (_syncedOwner) return;
    final settled = widget.settledListenable;
    if (settled != null && !settled.value) return;
    _syncedOwner = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        ref
            .read(workbenchControllerProvider.notifier)
            .ensureInitialized(widget.ownerId),
      );
    });
  }

  Future<bool> _confirmStopAgentBeforeClose() async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AppDialog(
        icon: LucideIcons.circleAlert,
        tone: AppTone.error,
        title: '停止并关闭标签？',
        description: '相月正在操作这个浏览器标签，关闭前需要先停止这次浏览器操作。',
        content: const SizedBox.shrink(),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('workbench-confirm-close-acting-tab'),
            style: AppControlStyle.dangerPrimary(dialogContext, compact: true),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('停止并关闭'),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  Future<void> _handleCloseTab(OwnerWorkbenchState state, String tabId) async {
    final controller = ref.read(workbenchControllerProvider.notifier);
    if (state.isAgentOperatingTab(tabId)) {
      final confirmed = await _confirmStopAgentBeforeClose();
      if (!confirmed || !mounted) return;
      _stopAgentRun();
    }
    await controller.closeTab(widget.ownerId, tabId);
  }

  Future<void> _handleCloseOtherTabs(
    OwnerWorkbenchState state,
    String keepTabId,
  ) async {
    final controller = ref.read(workbenchControllerProvider.notifier);
    final closingActing = state.tabs.any(
      (t) => t.id != keepTabId && state.isAgentOperatingTab(t.id),
    );
    if (closingActing) {
      final confirmed = await _confirmStopAgentBeforeClose();
      if (!confirmed || !mounted) return;
      _stopAgentRun();
    }
    await controller.closeOtherTabs(widget.ownerId, keepTabId);
  }

  void _stopAgentRun() {
    ref
        .read(workbenchControllerProvider.notifier)
        .endAgentSession(widget.ownerId);
    if (widget.ownerId != draftWorkbenchOwnerId) {
      ref
          .read(chatControllerProvider.notifier)
          .stopConversation(widget.ownerId);
    }
  }

  void _resumeAgent(UserActionRequest? externalUserAction) {
    final workbench = ref.read(workbenchControllerProvider.notifier);
    workbench.resumeAgent(widget.ownerId);
    if (externalUserAction != null) {
      ref
          .read(executionControllerProvider.notifier)
          .continueRun(externalUserAction.runId, externalUserAction.toolCallId);
    }
  }

  Future<void> _openBrowserFromHome(WorkbenchController controller) async {
    final tab = await controller.openFromLauncher(
      widget.ownerId,
      WorkbenchTabKind.browser,
    );
    if (mounted) {
      setState(() => _autoFocusBrowserTabId = tab.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final ownerState =
        ref.watch(
          workbenchControllerProvider.select((map) => map[widget.ownerId]),
        ) ??
        OwnerWorkbenchState(ownerId: widget.ownerId);
    final externalUserAction = ref.watch(
      executionControllerProvider.select((e) {
        final action = e.userAction;
        if (action == null) return null;
        if (action.conversationId != null &&
            action.conversationId != widget.ownerId) {
          return null;
        }
        return action;
      }),
    );
    final controller = ref.read(workbenchControllerProvider.notifier);
    final activeTab = ownerState.activeTab;
    final media = MediaQuery.of(context);
    final bottomSafePadding = media.viewPadding.bottom;
    final tabBarExtent =
        WorkbenchTabBar.barHeightFor(context) + bottomSafePadding;
    final viewInsetBottom = media.viewInsets.bottom;
    // 输入法升起时先自然覆盖底部标签栏，超过标签栏高度后内容区与输入框贴齐键盘顶缘 1:1 跟随上移。
    final contentBottomInset = math.max(tabBarExtent, viewInsetBottom);
    final tabBarCoveredByKeyboard = viewInsetBottom > tabBarExtent;

    return Material(
      color: qy.bg,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: ExcludeSemantics(
              excluding: tabBarCoveredByKeyboard,
              child: ExcludeFocus(
                excluding: tabBarCoveredByKeyboard,
                child: IgnorePointer(
                  ignoring: tabBarCoveredByKeyboard,
                  child: WorkbenchTabBar(
                    state: ownerState,
                    awaitingExternalUser: externalUserAction != null,
                    bottomSafePadding: bottomSafePadding,
                    onSelectTab: (tabId) =>
                        unawaited(controller.selectTab(widget.ownerId, tabId)),
                    onCloseTab: (tabId) =>
                        unawaited(_handleCloseTab(ownerState, tabId)),
                    onCloseOtherTabs: (keepId) =>
                        unawaited(_handleCloseOtherTabs(ownerState, keepId)),
                    onAddTab: (kind) =>
                        unawaited(controller.addTab(widget.ownerId, kind)),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            bottom: contentBottomInset,
            child: MediaQuery.removePadding(
              context: context,
              removeBottom: true,
              child: MediaQuery.removeViewInsets(
                context: context,
                removeBottom: true,
                child: ColoredBox(
                  color: qy.bg,
                  child: SafeArea(
                    bottom: false,
                    child: activeTab == null
                        ? Consumer(
                            builder: (context, ref, _) {
                              final vdSummary = ref.watch(
                                virtualDisplayPreviewControllerProvider.select(
                                  (s) => (
                                    active: s.active,
                                    isFloating: s.isFloating,
                                    agentControlled: s.agentControlled,
                                    title: s.displayTitle,
                                    available: s.available,
                                  ),
                                ),
                              );
                              final vdSubtitle = vdSummary.active
                                  ? (vdSummary.isFloating
                                        ? '悬浮窗实时预览中 · ${vdSummary.title}'
                                        : (vdSummary.agentControlled
                                              ? '相月正在操作 · ${vdSummary.title}'
                                              : '正在运行 · ${vdSummary.title}'))
                                  : (vdSummary.available
                                        ? '独立虚拟屏实时预览，可转为悬浮窗口'
                                        : '需在「执行与权限」中启用 Root 或 Shizuku');
                              return WorkbenchHomeView(
                                conversationTitle: widget.conversationTitle,
                                virtualDisplaySubtitle: vdSubtitle,
                                onCollapse: widget.onCollapse,
                                onOpenBrowser: () =>
                                    unawaited(_openBrowserFromHome(controller)),
                                onOpenFiles: () => unawaited(
                                  controller.openFromLauncher(
                                    widget.ownerId,
                                    WorkbenchTabKind.files,
                                  ),
                                ),
                                onOpenTerminal: () => unawaited(
                                  controller.openFromLauncher(
                                    widget.ownerId,
                                    WorkbenchTabKind.terminal,
                                  ),
                                ),
                                onOpenVirtualDisplay: () => unawaited(
                                  controller.openFromLauncher(
                                    widget.ownerId,
                                    WorkbenchTabKind.virtualDisplay,
                                  ),
                                ),
                                onOpenSideAsk: () => unawaited(
                                  controller.openFromLauncher(
                                    widget.ownerId,
                                    WorkbenchTabKind.sideAsk,
                                  ),
                                ),
                              );
                            },
                          )
                        : _buildTabContent(
                            activeTab,
                            ownerState,
                            externalUserAction,
                            controller,
                          ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTabContent(
    WorkbenchTab tab,
    OwnerWorkbenchState state,
    UserActionRequest? externalUserAction,
    WorkbenchController controller,
  ) {
    switch (tab.kind) {
      case WorkbenchTabKind.browser:
        final isAwaiting =
            state.isAwaitingUserOnTab(tab.id) || externalUserAction != null;
        final isActing = !isAwaiting && state.isAgentOperatingTab(tab.id);
        final shouldAutoFocus = _autoFocusBrowserTabId == tab.id;
        return WorkbenchBrowserView(
          key: ValueKey('workbench-browser-view-${tab.id}'),
          ownerId: widget.ownerId,
          tab: tab,
          isActing: isActing,
          isAwaitingUser: isAwaiting,
          lineCardCollapsed: state.lineCardCollapsed,
          stepCount: state.stepCount,
          steps: state.steps,
          activeCue: state.activeCue,
          sessionStartedAt: state.sessionStartedAt,
          pausedAt: state.pausedAt,
          awaitingPrompt:
              externalUserAction?.prompt ?? state.awaitingUserPrompt,
          viewportBuilder: widget.viewportBuilder,
          autoFocusAddressBar: shouldAutoFocus,
          onCollapse: widget.onCollapse,
          onBack: () => unawaited(controller.goBack(widget.ownerId, tab.id)),
          onForward: () =>
              unawaited(controller.goForward(widget.ownerId, tab.id)),
          onReloadOrStop: () =>
              unawaited(controller.reloadOrStop(widget.ownerId, tab.id)),
          onNavigateUrl: (url) =>
              unawaited(controller.navigateUrl(widget.ownerId, tab.id, url)),
          onToggleDesktopMode: () =>
              unawaited(controller.toggleDesktopMode(widget.ownerId, tab.id)),
          onCloseTab: () => unawaited(_handleCloseTab(state, tab.id)),
          onToggleLineCard: () =>
              controller.toggleLineCardCollapsed(widget.ownerId),
          onStopAgent: _stopAgentRun,
          onTakeOver: () => controller.takeOver(widget.ownerId),
          onResumeAgent: () => _resumeAgent(externalUserAction),
          onClearBrowserData: () =>
              unawaited(showBrowserClearDataSheet(context, ref)),
          onOpenFiles: () => unawaited(
            controller.openFromLauncher(
              widget.ownerId,
              WorkbenchTabKind.files,
              replaceBlankTabId: tab.id,
            ),
          ),
          onOpenTerminal: () => unawaited(
            controller.openFromLauncher(
              widget.ownerId,
              WorkbenchTabKind.terminal,
              replaceBlankTabId: tab.id,
            ),
          ),
          onOpenVirtualDisplay: () => unawaited(
            controller.openFromLauncher(
              widget.ownerId,
              WorkbenchTabKind.virtualDisplay,
              replaceBlankTabId: tab.id,
            ),
          ),
          onOpenSideAsk: () => unawaited(
            controller.openFromLauncher(
              widget.ownerId,
              WorkbenchTabKind.sideAsk,
              replaceBlankTabId: tab.id,
            ),
          ),
          onNestedBackChanged: widget.onNestedBackChanged,
        );
      case WorkbenchTabKind.files:
        return WorkbenchWorkspaceFilesView(
          key: ValueKey('workbench-files-view-${tab.id}'),
          workspaceId: widget.workspaceId,
          workingDirectory: widget.workingDirectory,
          onCollapse: widget.onCollapse,
          onCloseTab: () => unawaited(_handleCloseTab(state, tab.id)),
          onNestedBackChanged: widget.onNestedBackChanged,
        );
      case WorkbenchTabKind.terminal:
        return WorkbenchTerminalView(
          key: ValueKey('workbench-terminal-view-${tab.id}'),
          tab: tab,
          workspaceId: widget.workspaceId,
          workingDirectory: widget.workingDirectory,
          onCollapse: widget.onCollapse,
          onNewTerminalTab: () => unawaited(
            controller.addTab(widget.ownerId, WorkbenchTabKind.terminal),
          ),
        );
      case WorkbenchTabKind.virtualDisplay:
        return WorkbenchVirtualDisplayView(
          key: ValueKey('workbench-virtual-display-view-${tab.id}'),
          ownerId: widget.ownerId,
          visibleListenable: widget.drawerOpenListenable,
          viewportBuilder: widget.virtualDisplayViewportBuilder,
          onCollapse: widget.onCollapse,
        );
      case WorkbenchTabKind.sideAsk:
        return WorkbenchSideAskView(
          key: ValueKey('workbench-sideask-view-${tab.id}'),
          ownerId: widget.ownerId,
          tab: tab,
          conversationTitle: widget.conversationTitle,
          onCollapse: widget.onCollapse,
          onBindThread: (threadId, {title}) => controller.bindSideAskThread(
            widget.ownerId,
            tab.id,
            threadId,
            title: title,
          ),
          onNewSideAskTab: () => unawaited(
            controller.addTab(widget.ownerId, WorkbenchTabKind.sideAsk),
          ),
          onThreadDeleted: (threadId) => unawaited(
            controller.closeTabsForSideAskThread(widget.ownerId, threadId),
          ),
        );
    }
  }
}
