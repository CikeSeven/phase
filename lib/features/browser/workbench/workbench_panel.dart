import 'dart:async';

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
import '../browser_clear_data_sheet.dart';
import 'workbench_browser_view.dart';
import 'workbench_controller.dart';
import 'workbench_models.dart';
import 'workbench_placeholder_tabs.dart';
import 'workbench_tab_bar.dart';
import 'workbench_workspace_files_view.dart';

/// 向消息区浏览器工具卡片暴露「在工作台查看」入口的轻量上下文作用域。
class WorkbenchHostScope extends InheritedWidget {
  const WorkbenchHostScope({
    required this.onOpenWorkbench,
    required super.child,
    super.key,
  });

  final void Function({String? tabId}) onOpenWorkbench;

  static void Function({String? tabId})? openOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<WorkbenchHostScope>()
      ?.onOpenWorkbench;

  @override
  bool updateShouldNotify(WorkbenchHostScope oldWidget) =>
      oldWidget.onOpenWorkbench != onOpenWorkbench;
}

/// 右侧工作台主面板：承载浏览器、当前会话工作区文件管理与侧问（占位）多标签视图，
/// 底部固定 48dp 标签栏，并承接相月操作可视化、人工接管与关闭确认规则。
class WorkbenchPanel extends ConsumerStatefulWidget {
  const WorkbenchPanel({
    required this.ownerId,
    required this.onCollapse,
    this.conversationTitle,
    this.workspaceId,
    this.workingDirectory,
    this.viewportBuilder,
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

  /// 外层滑出容器的落稳通知；非空时延后原生标签同步至滑入动画结束后执行，避免动画中途抢占主线程。
  final ValueListenable<bool>? settledListenable;

  /// 当工作台内嵌视图（如文件管理进入子目录）持有局部返回层时上报，用于暂停外层预测性返回。
  final ValueChanged<bool>? onNestedBackChanged;

  @override
  ConsumerState<WorkbenchPanel> createState() => _WorkbenchPanelState();
}

class _WorkbenchPanelState extends ConsumerState<WorkbenchPanel> {
  bool _syncedOwner = false;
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
            style: AppControlStyle.madderConfirm(dialogContext, compact: true),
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

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final ownerState = ref.watch(
      workbenchControllerProvider.select(
        (map) =>
            map[widget.ownerId] ?? OwnerWorkbenchState(ownerId: widget.ownerId),
      ),
    );
    final externalUserAction = ref.watch(
      executionControllerProvider.select((e) => e.userAction),
    );
    final controller = ref.read(workbenchControllerProvider.notifier);
    final activeTab = ownerState.activeTab;

    return Material(
      color: qy.bg,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: SafeArea(
              bottom: false,
              child: activeTab == null
                  ? _EmptyWorkbenchView(
                      onCollapse: widget.onCollapse,
                      onNewBrowser: () => unawaited(
                        controller.addTab(
                          widget.ownerId,
                          WorkbenchTabKind.browser,
                        ),
                      ),
                    )
                  : _buildTabContent(
                      activeTab,
                      ownerState,
                      externalUserAction,
                      controller,
                    ),
            ),
          ),
          WorkbenchTabBar(
            state: ownerState,
            awaitingExternalUser: externalUserAction != null,
            onSelectTab: (tabId) =>
                unawaited(controller.selectTab(widget.ownerId, tabId)),
            onCloseTab: (tabId) =>
                unawaited(_handleCloseTab(ownerState, tabId)),
            onCloseOtherTabs: (keepId) =>
                unawaited(_handleCloseOtherTabs(ownerState, keepId)),
            onAddTab: (kind) =>
                unawaited(controller.addTab(widget.ownerId, kind)),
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
      case WorkbenchTabKind.sideAsk:
        return WorkbenchSideAskPlaceholderView(
          key: ValueKey('workbench-sideask-view-${tab.id}'),
          conversationTitle: widget.conversationTitle,
          onCollapse: widget.onCollapse,
        );
    }
  }
}

class _EmptyWorkbenchView extends StatelessWidget {
  const _EmptyWorkbenchView({
    required this.onCollapse,
    required this.onNewBrowser,
  });

  final VoidCallback onCollapse;
  final VoidCallback onNewBrowser;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 56,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(
              children: [
                Semantics(
                  button: true,
                  label: '收起工作台',
                  child: Tooltip(
                    message: '收起工作台',
                    child: InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: onCollapse,
                      child: SizedBox(
                        width: 40,
                        height: 44,
                        child: Center(
                          child: Icon(
                            LucideIcons.panelRightClose,
                            size: 20,
                            color: qy.ink,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Text(
                  '工作台',
                  style: QiaoyueTypography.serif(
                    fontSize: 18,
                    height: 24,
                    fontWeight: FontWeight.w600,
                    color: qy.ink,
                  ),
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: qy.line)),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(40, 96, 40, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '暂无打开的标签',
                    style: QiaoyueTypography.serif(
                      fontSize: 22,
                      height: 30,
                      fontWeight: FontWeight.w600,
                      color: qy.ink,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '点下方「+」或按钮新建浏览器标签开始浏览。',
                    style: TextStyle(
                      fontSize: 15,
                      height: 24 / 15,
                      color: qy.ink2,
                    ),
                  ),
                  const SizedBox(height: 24),
                  SizedBox(
                    height: 44,
                    child: OutlinedButton(
                      onPressed: onNewBrowser,
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 18),
                        foregroundColor: qy.ink,
                        side: BorderSide(color: qy.outline),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        textStyle: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      child: const Text('新建浏览器标签'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
