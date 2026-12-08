import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../../core/error/failure.dart';
import '../../../core/utils/id.dart';
import '../../../core/utils/logger.dart';
import '../../../data/models/workspace.dart';
import '../../../data/repositories/workspace_repository.dart';
import '../process_api.g.dart';
import '../process_driver.dart';

/// 终端后端类型，决定状态条徽章与底层连接方式。
enum TerminalBackendKind { ubuntu, rootChroot, appShell, ssh }

extension TerminalBackendKindLabel on TerminalBackendKind {
  String get badgeLabel => switch (this) {
    TerminalBackendKind.ubuntu => 'Ubuntu',
    TerminalBackendKind.rootChroot => 'Ubuntu · Root',
    TerminalBackendKind.appShell => 'Android',
    TerminalBackendKind.ssh => 'SSH',
  };
}

/// 终端进程或远端 Shell 结束信息。
final class TerminalExitInfo {
  const TerminalExitInfo({
    this.exitCode,
    this.signal,
    this.error,
    this.cancelled = false,
  });

  final int? exitCode;
  final int? signal;
  final String? error;
  final bool cancelled;

  String describe() {
    if (error != null && error!.trim().isNotEmpty) return error!;
    if (cancelled) return '终端会话已关闭';
    if (signal != null && signal! > 0) return '进程收到信号 $signal 退出';
    if (exitCode != null) return '进程已退出（退出码 $exitCode）';
    return '终端会话已结束';
  }
}

/// 交互式 PTY 终端后端抽象，统一本地 Ubuntu PRoot / Root chroot / Android Shell 与远端 SSH。
abstract interface class TerminalBackend {
  TerminalBackendKind get kind;
  String get label;
  String get initialCwd;

  Future<void> start({
    required int rows,
    required int cols,
    required void Function(Uint8List bytes) onOutput,
    required void Function(TerminalExitInfo exit) onExit,
  });

  Future<void> write(Uint8List bytes);
  Future<void> resize(int rows, int cols);
  Future<void> close();
}

String _sanitizeProcessToken(String raw, String prefix) {
  final cleaned = raw.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
  final candidate = '${prefix}_$cleaned';
  return candidate.length <= 96 ? candidate : candidate.substring(0, 96);
}

/// 本地 Ubuntu（PRoot / Root chroot）POSIX PTY 终端后端。
///
/// 存活期间持有 `WorkspaceRepository.retainEnvironment()` 租约，
/// 防止用户在终端打开状态下卸载或重建底层 Ubuntu rootfs。
class LocalLinuxPtyBackend implements TerminalBackend {
  LocalLinuxPtyBackend({
    required this.sessionId,
    required this.driver,
    required this.repository,
    this.workspace,
    required this.environmentRoot,
    required this.cwd,
    required this.useRootChroot,
    this.bindMounts = const [],
    this.fixOwnerDirectory,
  });

  final String sessionId;
  final ProcessDriver driver;
  final WorkspaceRepository repository;
  final WorkspaceSnapshot? workspace;
  final String environmentRoot;
  final String cwd;
  final bool useRootChroot;
  final List<String> bindMounts;
  final String? fixOwnerDirectory;

  String? _ownerId;
  LinuxProcess? _process;
  void Function()? _releaseEnvironment;
  StreamSubscription<String>? _stopSub;
  bool _closed = false;

  @override
  TerminalBackendKind get kind => useRootChroot
      ? TerminalBackendKind.rootChroot
      : TerminalBackendKind.ubuntu;

  @override
  String get label => workspace?.name ?? kind.badgeLabel;

  @override
  String get initialCwd => cwd;

  Future<String> _resolveShellExecutable() async {
    final bash = File(p.join(environmentRoot, 'bin', 'bash'));
    if (await bash.exists()) return '/bin/bash';
    return '/bin/sh';
  }

  @override
  Future<void> start({
    required int rows,
    required int cols,
    required void Function(Uint8List bytes) onOutput,
    required void Function(TerminalExitInfo exit) onExit,
  }) async {
    if (_closed) {
      throw const OperationFailure('终端会话已关闭');
    }
    final release = repository.retainEnvironment();
    _releaseEnvironment = release;
    final ownerId = _sanitizeProcessToken(sessionId, 'term');
    final processId = _sanitizeProcessToken(generateId(), 'pty');
    _ownerId = ownerId;
    var taskStarted = false;
    try {
      final isManagedWorkspace =
          workspace != null &&
          !workspace!.isRemote &&
          workspace!.id != 'ubuntu_home' &&
          workspace!.id != 'custom';
      if (isManagedWorkspace) {
        final dir = Directory(workspace!.rootPath);
        if (!await dir.exists()) {
          await dir.create(recursive: true);
        }
      }
      if (_closed) {
        throw const OperationFailure('终端会话已关闭');
      }
      await driver.beginTask(ownerId, '交互终端');
      taskStarted = true;
      if (_closed) {
        throw const OperationFailure('终端会话已关闭');
      }
      final executable = await _resolveShellExecutable();
      if (_closed) {
        throw const OperationFailure('终端会话已关闭');
      }
      final env = <String, String>{
        'TERM': 'xterm-256color',
        'COLORTERM': 'truecolor',
        if (workspace != null)
          'PHASE_WORKSPACE': workspace!.defaultExecutionRoot,
      };
      final process = await driver.start(
        LinuxProcessSpec(
          ownerId: ownerId,
          processId: processId,
          rootfs: environmentRoot,
          executable: executable,
          argv: const [],
          cwd: cwd,
          environment: env,
          timeoutMs: null,
          outputLimitBytes: null,
          bindMounts: bindMounts,
          useRootChroot: useRootChroot,
          enableAndroidBridge: true,
          fixOwnerDirectory: fixOwnerDirectory,
          usePty: true,
          ptyRows: rows.clamp(1, 500),
          ptyColumns: cols.clamp(1, 500),
        ),
        (_, bytes) async {
          if (!_closed && bytes.isNotEmpty) {
            onOutput(bytes);
          }
        },
      );
      if (_closed) {
        try {
          await process.cancel();
        } on Object {
          AppLogger.warning('启动中途关闭本地 PTY 进程未收到完整回执');
        }
        throw const OperationFailure('终端会话已关闭');
      }
      _process = process;
      _stopSub = driver.stops.listen((stoppedOwner) {
        if (stoppedOwner == ownerId) {
          unawaited(close());
        }
      });
      unawaited(
        process.exited.then((event) async {
          await _cleanup();
          onExit(
            TerminalExitInfo(
              exitCode: event.exitCode,
              signal: event.signal,
              error: event.error,
              cancelled: event.cancelled,
            ),
          );
        }),
      );
    } catch (_) {
      final cleanupOwner = _ownerId;
      _ownerId = null;
      if (taskStarted && cleanupOwner != null) {
        try {
          await driver.endTask(cleanupOwner);
        } on Object {
          AppLogger.warning('PTY 启动失败后释放任务宿主未收到回执');
        }
      }
      _releaseEnvironment?.call();
      _releaseEnvironment = null;
      rethrow;
    }
  }

  @override
  Future<void> write(Uint8List bytes) async {
    final process = _process;
    if (_closed || process == null || bytes.isEmpty) return;
    await process.write(bytes);
  }

  @override
  Future<void> resize(int rows, int cols) async {
    final process = _process;
    if (_closed || process == null) return;
    await process.resize(rows.clamp(1, 500), cols.clamp(1, 500));
  }

  Future<void> _cleanup() async {
    final sub = _stopSub;
    _stopSub = null;
    await sub?.cancel();
    _process = null;
    final ownerId = _ownerId;
    _ownerId = null;
    if (ownerId != null) {
      try {
        await driver.endTask(ownerId);
      } on Object {
        AppLogger.warning('结束终端任务宿主未收到回执');
      }
    }
    _releaseEnvironment?.call();
    _releaseEnvironment = null;
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final process = _process;
    if (process != null) {
      try {
        await process.cancel();
      } on Object {
        AppLogger.warning('停止本地 PTY 进程未收到完整回执');
      }
    }
    await _cleanup();
  }
}

/// 未安装 Ubuntu 时的 Android App Shell（`/system/bin/sh`）PTY 兜底后端。
class AppShellPtyBackend implements TerminalBackend {
  AppShellPtyBackend({
    required this.sessionId,
    required this.driver,
    required this.cwd,
  });

  final String sessionId;
  final ProcessDriver driver;
  final String cwd;

  String? _ownerId;
  LinuxProcess? _process;
  StreamSubscription<String>? _stopSub;
  bool _closed = false;

  @override
  TerminalBackendKind get kind => TerminalBackendKind.appShell;

  @override
  String get label => 'Android Shell';

  @override
  String get initialCwd => cwd;

  @override
  Future<void> start({
    required int rows,
    required int cols,
    required void Function(Uint8List bytes) onOutput,
    required void Function(TerminalExitInfo exit) onExit,
  }) async {
    if (_closed) {
      throw const OperationFailure('终端会话已关闭');
    }
    final ownerId = _sanitizeProcessToken(sessionId, 'term');
    final processId = _sanitizeProcessToken(generateId(), 'pty');
    _ownerId = ownerId;
    var taskStarted = false;
    try {
      await driver.beginTask(ownerId, '交互终端');
      taskStarted = true;
      if (_closed) {
        throw const OperationFailure('终端会话已关闭');
      }
      final process = await driver.start(
        LinuxProcessSpec(
          ownerId: ownerId,
          processId: processId,
          rootfs: '',
          executable: '/system/bin/sh',
          argv: const [],
          cwd: cwd,
          environment: const {
            'TERM': 'xterm-256color',
            'COLORTERM': 'truecolor',
          },
          timeoutMs: null,
          outputLimitBytes: null,
          usePty: true,
          ptyRows: rows.clamp(1, 500),
          ptyColumns: cols.clamp(1, 500),
        ),
        (_, bytes) async {
          if (!_closed && bytes.isNotEmpty) {
            onOutput(bytes);
          }
        },
      );
      if (_closed) {
        try {
          await process.cancel();
        } on Object {
          AppLogger.warning('启动中途关闭 App Shell PTY 进程未收到完整回执');
        }
        throw const OperationFailure('终端会话已关闭');
      }
      _process = process;
      _stopSub = driver.stops.listen((stoppedOwner) {
        if (stoppedOwner == ownerId) {
          unawaited(close());
        }
      });
      unawaited(
        process.exited.then((event) async {
          await _cleanup();
          onExit(
            TerminalExitInfo(
              exitCode: event.exitCode,
              signal: event.signal,
              error: event.error,
              cancelled: event.cancelled,
            ),
          );
        }),
      );
    } catch (_) {
      final cleanupOwner = _ownerId;
      _ownerId = null;
      if (taskStarted && cleanupOwner != null) {
        try {
          await driver.endTask(cleanupOwner);
        } on Object {
          AppLogger.warning('App Shell PTY 启动失败后清理任务宿主未收到回执');
        }
      }
      rethrow;
    }
  }

  @override
  Future<void> write(Uint8List bytes) async {
    final process = _process;
    if (_closed || process == null || bytes.isEmpty) return;
    await process.write(bytes);
  }

  @override
  Future<void> resize(int rows, int cols) async {
    final process = _process;
    if (_closed || process == null) return;
    await process.resize(rows.clamp(1, 500), cols.clamp(1, 500));
  }

  Future<void> _cleanup() async {
    final sub = _stopSub;
    _stopSub = null;
    await sub?.cancel();
    _process = null;
    final ownerId = _ownerId;
    _ownerId = null;
    if (ownerId != null) {
      try {
        await driver.endTask(ownerId);
      } on Object {
        AppLogger.warning('结束 App Shell 终端任务宿主未收到回执');
      }
    }
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final process = _process;
    if (process != null) {
      try {
        await process.cancel();
      } on Object {
        AppLogger.warning('停止 App Shell PTY 进程未收到完整回执');
      }
    }
    await _cleanup();
  }
}
