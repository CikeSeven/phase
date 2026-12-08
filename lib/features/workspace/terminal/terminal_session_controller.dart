import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/error/failure.dart';
import '../../../data/models/workspace.dart';
import '../../../data/repositories/workspace_repository.dart';
import '../process_driver.dart';
import '../ssh/ssh_connection_manager.dart';
import '../ssh/ssh_pty_backend.dart';
import 'terminal_backend.dart';
import 'terminal_session.dart';

part 'terminal_session_controller.g.dart';

/// 终端后端创建回调，允许按工作区类型注入本地 Linux / Android Shell / SSH 后端或测试替身。
typedef TerminalBackendResolver = Future<TerminalBackend> Function({
  required String sessionId,
  WorkspaceSnapshot? workspace,
});

@Riverpod(keepAlive: true)
TerminalBackendResolver terminalBackendResolver(Ref ref) {
  return ({required String sessionId, WorkspaceSnapshot? workspace}) async {
    if (workspace != null && workspace.isRemote) {
      final sshManager = ref.read(sshConnectionManagerProvider);
      return SshPtyBackend(
        profile: workspace.sshProfile!,
        sshManager: sshManager,
        cwd: workspace.executionRoot,
      );
    }
    final driver = ref.read(processDriverProvider);
    final info = await driver.info();
    if (!info.ptyAvailable) {
      throw const WorkspaceFailure('ptyUnavailable', '当前设备不支持交互式 PTY 终端');
    }
    final repository = await ref.read(workspaceRepositoryProvider.future);
    final env = await repository.environment();
    final hasUbuntu = repository.environmentReady(env);

    if (hasUbuntu && env.rootPath != null) {
      final resolvedWorkspace =
          workspace ??
          (await repository.snapshotOptionalDefault(env.rootPath!));
      final cwd = resolvedWorkspace?.executionRoot ?? '/root';
      final bindMounts =
          resolvedWorkspace?.effectiveBindMounts ?? const <String>[];
      final useRootChroot = resolvedWorkspace?.useRootChroot ?? false;
      final isManagedWorkspace =
          resolvedWorkspace != null &&
          !resolvedWorkspace.isRemote &&
          resolvedWorkspace.id != 'ubuntu_home' &&
          resolvedWorkspace.id != 'custom';
      final fixOwnerDir = useRootChroot && isManagedWorkspace
          ? resolvedWorkspace.rootPath
          : null;
      return LocalLinuxPtyBackend(
        sessionId: sessionId,
        driver: driver,
        repository: repository,
        workspace: resolvedWorkspace,
        environmentRoot: env.rootPath!,
        cwd: cwd,
        useRootChroot: useRootChroot,
        bindMounts: bindMounts,
        fixOwnerDirectory: fixOwnerDir,
      );
    }

    final fallbackCwd =
        workspace?.sharedExchangeRoot ??
        (info.rootDirectory.isNotEmpty ? info.rootDirectory : '/');
    return AppShellPtyBackend(
      sessionId: sessionId,
      driver: driver,
      cwd: fallbackCwd,
    );
  };
}

extension WorkspaceRepoTerminalExt on WorkspaceRepository {
  Future<WorkspaceSnapshot?> snapshotOptionalDefault(
    String envRoot, {
    String? customWorkingDirectory,
  }) async {
    final runtime = readRuntimeContext == null
        ? (
            sharedExchangeRoot: null,
            sharedStorageRoot: null,
            useRootChroot: false,
          )
        : await readRuntimeContext!();
    final cleanCustomDir = customWorkingDirectory?.trim();
    final hasCustomDir = cleanCustomDir != null && cleanCustomDir.isNotEmpty;
    return WorkspaceSnapshot(
      id: hasCustomDir ? 'custom' : 'ubuntu_home',
      name: hasCustomDir ? '自定义工作区' : 'Ubuntu',
      rootPath: hasCustomDir ? cleanCustomDir : envRoot,
      kind: WorkspaceKind.session,
      environmentRoot: envRoot,
      environmentRevision: null,
      storageMounts: readStorageMounts?.call() ?? const [],
      workingDirectory: hasCustomDir ? cleanCustomDir : '/root',
      sharedExchangeRoot: runtime.sharedExchangeRoot,
      sharedStorageRoot: runtime.sharedStorageRoot,
      useRootChroot: runtime.useRootChroot,
    );
  }
}

/// 全局终端会话注册表（`keepAlive`）。
///
/// 切换工作台标签或收起工作台抽屉时保留底层 PTY 进程与滚动缓冲；
/// 仅当用户显式关闭终端标签页或应用退出时才终止对应进程组并释放环境租约。
@Riverpod(keepAlive: true)
class TerminalSessionController extends _$TerminalSessionController {
  final Map<String, TerminalSession> _sessions = {};
  final Map<String, WorkspaceSnapshot?> _workspaces = {};
  bool _publishScheduled = false;

  @override
  Map<String, TerminalSessionSnapshot> build() {
    ref.onDispose(() {
      final remaining = _sessions.values.toList(growable: false);
      _sessions.clear();
      _workspaces.clear();
      for (final session in remaining) {
        unawaited(session.terminateAndDispose());
      }
    });
    return const {};
  }

  TerminalSession? sessionFor(String id) => _sessions[id];

  bool get hasAnyActive => state.values.any((s) => s.isActive);

  void _publish() {
    if (!ref.mounted) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      if (_publishScheduled) return;
      _publishScheduled = true;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        _publishScheduled = false;
        if (ref.mounted) _publishNow();
      });
      return;
    }
    _publishNow();
  }

  void _publishNow() {
    state = Map<String, TerminalSessionSnapshot>.unmodifiable({
      for (final entry in _sessions.entries) entry.key: entry.value.snapshot,
    });
  }

  /// 获取或按需创建指定标签的交互终端会话；已存在时直接复用。
  TerminalSession ensureSession({
    required String id,
    WorkspaceSnapshot? workspace,
  }) {
    final existing = _sessions[id];
    if (existing != null) return existing;

    _workspaces[id] = workspace;
    final initialKind = workspace?.isRemote == true
        ? TerminalBackendKind.ssh
        : (workspace?.useRootChroot == true
              ? TerminalBackendKind.rootChroot
              : TerminalBackendKind.ubuntu);
    final initialLabel = workspace?.name ?? initialKind.badgeLabel;
    final initialCwd = workspace?.executionRoot ?? '/root';

    final session = TerminalSession(
      id: id,
      initialKind: initialKind,
      initialLabel: initialLabel,
      initialCwd: initialCwd,
      onMetaChanged: _publish,
    );
    _sessions[id] = session;
    _publish();
    unawaited(_startSession(id, session, workspace));
    return session;
  }

  Future<void> _startSession(
    String id,
    TerminalSession session,
    WorkspaceSnapshot? workspace,
  ) async {
    try {
      final resolver = ref.read(terminalBackendResolverProvider);
      final backend = await resolver(sessionId: id, workspace: workspace);
      if (_sessions[id] != session) {
        await backend.close();
        return;
      }
      await session.attachAndStart(backend);
    } on Failure catch (failure) {
      if (_sessions[id] != session) return;
      await session.attachAndStart(
        _FailedTerminalBackend(
          kind: session.snapshot.backendKind,
          label: session.snapshot.backendLabel,
          cwd: session.snapshot.cwd,
          failure: failure,
        ),
      );
    } on Object {
      if (_sessions[id] != session) return;
      await session.attachAndStart(
        _FailedTerminalBackend(
          kind: session.snapshot.backendKind,
          label: session.snapshot.backendLabel,
          cwd: session.snapshot.cwd,
          failure: const WorkspaceFailure('ptyStartFailed', '无法启动终端会话，请检查环境配置'),
        ),
      );
    }
  }

  /// 重启指定终端会话（保留相同工作区目标）。
  Future<void> restartSession(String id, {WorkspaceSnapshot? workspace}) async {
    final session = _sessions[id];
    if (session == null) return;
    final targetWorkspace = workspace ?? _workspaces[id];
    _workspaces[id] = targetWorkspace;
    session.terminal.buffer.clear();
    session.terminal.buffer.setCursor(0, 0);
    await _startSession(id, session, targetWorkspace);
  }

  /// 显式关闭终端会话，终止其进程组并释放环境租约。
  Future<void> closeSession(String id) async {
    final session = _sessions.remove(id);
    _workspaces.remove(id);
    if (session == null) return;
    _publish();
    await session.terminateAndDispose();
  }
}

class _FailedTerminalBackend implements TerminalBackend {
  _FailedTerminalBackend({
    required this.kind,
    required this.label,
    required this.cwd,
    required this.failure,
  });

  @override
  final TerminalBackendKind kind;
  @override
  final String label;
  final String cwd;
  final Failure failure;

  @override
  String get initialCwd => cwd;

  @override
  Future<void> start({
    required int rows,
    required int cols,
    required void Function(Uint8List bytes) onOutput,
    required void Function(TerminalExitInfo exit) onExit,
  }) async {
    throw failure;
  }

  @override
  Future<void> write(Uint8List bytes) async {}

  @override
  Future<void> resize(int rows, int cols) async {}

  @override
  Future<void> close() async {}
}
