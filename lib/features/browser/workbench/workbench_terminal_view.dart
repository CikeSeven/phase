import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/qiaoyue_colors.dart';
import '../../../data/models/workspace.dart';
import '../../../data/repositories/workspace_repository.dart';
import '../../workspace/terminal/interactive_terminal_view.dart';
import '../../workspace/terminal/terminal_session.dart';
import '../../workspace/terminal/terminal_session_controller.dart';
import 'workbench_models.dart';
import 'workbench_placeholder_tabs.dart';

/// 右侧工作台「终端」标签页：
///
/// 职责边界：
/// - 输入：工作台标签 [tab]、当前会话绑定的 [workspaceId] / [workingDirectory] 以及顶栏操作回调；
/// - 输出：56dp 工作台顶栏 + 巧月交互式 PTY 终端视图（自动路由远端 SSH / 本地 Ubuntu / App Shell）；
/// - 副作用：首次打开时向全局 [TerminalSessionController] 申请并复用持久终端会话；
///   切走标签或收起抽屉不销毁 PTY，仅在标签关闭时由 [WorkbenchController.closeTab] 显式终止。
class WorkbenchTerminalView extends ConsumerStatefulWidget {
  const WorkbenchTerminalView({
    required this.tab,
    required this.onCollapse,
    required this.onNewTerminalTab,
    this.workspaceId,
    this.workingDirectory,
    super.key,
  });

  final WorkbenchTab tab;
  final String? workspaceId;
  final String? workingDirectory;
  final VoidCallback onCollapse;
  final VoidCallback onNewTerminalTab;

  @override
  ConsumerState<WorkbenchTerminalView> createState() =>
      _WorkbenchTerminalViewState();
}

class _WorkbenchTerminalViewState extends ConsumerState<WorkbenchTerminalView> {
  TerminalSession? _session;
  int _loadGen = 0;

  @override
  void initState() {
    super.initState();
    _attachOrCreateSession();
  }

  @override
  void didUpdateWidget(covariant WorkbenchTerminalView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tab.id != widget.tab.id) {
      _attachOrCreateSession();
    }
  }

  void _attachOrCreateSession() {
    final controller = ref.read(terminalSessionControllerProvider.notifier);
    final existing = controller.sessionFor(widget.tab.id);
    if (existing != null) {
      _loadGen++;
      _session = existing;
      return;
    }

    final cleanWorkspaceId = widget.workspaceId?.trim();
    final cleanWorkingDir = widget.workingDirectory?.trim();
    final hasWorkspaceBinding =
        (cleanWorkspaceId != null &&
            cleanWorkspaceId.isNotEmpty &&
            cleanWorkspaceId != 'custom') ||
        (cleanWorkingDir != null && cleanWorkingDir.isNotEmpty);

    if (!hasWorkspaceBinding) {
      _loadGen++;
      _session = controller.ensureSession(id: widget.tab.id);
      return;
    }

    _session = null;
    final gen = ++_loadGen;
    unawaited(
      _resolveAndEnsureSession(
        gen: gen,
        tabId: widget.tab.id,
        workspaceId: cleanWorkspaceId,
        workingDirectory: cleanWorkingDir,
      ),
    );
  }

  Future<void> _resolveAndEnsureSession({
    required int gen,
    required String tabId,
    required String? workspaceId,
    required String? workingDirectory,
  }) async {
    WorkspaceSnapshot? snapshot;
    try {
      final repo = await ref.read(workspaceRepositoryProvider.future);
      if (workspaceId != null &&
          workspaceId.isNotEmpty &&
          workspaceId != 'custom') {
        snapshot = await repo.snapshot(
          workspaceId,
          workingDirectory: workingDirectory,
        );
      } else if (workingDirectory != null && workingDirectory.isNotEmpty) {
        final env = await repo.environment();
        if (repo.environmentReady(env) && env.rootPath != null) {
          snapshot = await repo.snapshotOptionalDefault(
            env.rootPath!,
            customWorkingDirectory: workingDirectory,
          );
        }
      }
    } on Object {
      // 仓储未就绪或工作区不可用时退回默认终端后端，不阻断交互终端打开。
      snapshot = null;
    }

    if (!mounted || gen != _loadGen) return;
    final session = ref
        .read(terminalSessionControllerProvider.notifier)
        .ensureSession(id: tabId, workspace: snapshot);
    setState(() => _session = session);
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final liveSnapshot = ref.watch(
      terminalSessionControllerProvider.select((m) => m[widget.tab.id]),
    );
    final subtitle = liveSnapshot == null
        ? '正在准备终端…'
        : '${liveSnapshot.backendLabel} · ${liveSnapshot.cwd}';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: Row(
              children: [
                WorkbenchCollapseIconButton(onPressed: widget.onCollapse),
                const SizedBox(width: 4),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        liveSnapshot?.title?.trim().isNotEmpty == true
                            ? liveSnapshot!.title!.trim()
                            : '终端',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: QiaoyueTypography.serif(
                          fontSize: 18,
                          height: 24,
                          fontWeight: FontWeight.w600,
                          color: qy.ink,
                        ),
                      ),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: QiaoyueTypography.mono(
                          fontSize: 12,
                          height: 16,
                          color: qy.ink2,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  key: const ValueKey('workbench-terminal-new-tab'),
                  tooltip: '新建终端',
                  onPressed: widget.onNewTerminalTab,
                  icon: Icon(LucideIcons.plus, size: 19, color: qy.ink),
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
            child: _session == null
                ? ColoredBox(
                    color: qy.term,
                    child: Center(
                      child: Text(
                        '正在连接终端…',
                        style: QiaoyueTypography.mono(
                          fontSize: 12.5,
                          height: 18,
                          color: qy.termDim,
                        ),
                      ),
                    ),
                  )
                : InteractiveTerminalView(
                    key: ValueKey('workbench-terminal-body-${widget.tab.id}'),
                    session: _session!,
                    onRestart: () => unawaited(
                      ref
                          .read(terminalSessionControllerProvider.notifier)
                          .restartSession(widget.tab.id),
                    ),
                  ),
          ),
        ),
      ],
    );
  }
}
