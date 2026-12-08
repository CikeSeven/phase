import 'dart:async';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

import '../../../core/error/failure.dart';
import '../../../core/utils/logger.dart';
import '../../../data/models/ssh_profile.dart';
import '../terminal/terminal_backend.dart';
import 'ssh_connection_manager.dart';

/// 基于 `dartssh2` 的 SSH 交互式 PTY 终端后端。
class SshPtyBackend implements TerminalBackend {
  SshPtyBackend({
    required this.profile,
    required this.sshManager,
    required this.cwd,
    this.onHostKeyChallenge,
  });

  final SshProfile profile;
  final SshConnectionManager sshManager;
  final String cwd;
  final SshHostKeyPrompt? onHostKeyChallenge;

  SSHSession? _session;
  StreamSubscription<Uint8List>? _stdoutSub;
  StreamSubscription<Uint8List>? _stderrSub;
  bool _closed = false;

  @override
  TerminalBackendKind get kind => TerminalBackendKind.ssh;

  @override
  String get label => '${profile.name} · ${profile.endpointLabel}';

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
      throw const OperationFailure('SSH 终端会话已关闭');
    }
    final session = await sshManager.openPty(
      profile,
      rows: rows,
      cols: cols,
      initialCwd: cwd,
      onHostKeyChallenge: onHostKeyChallenge,
    );
    if (_closed) {
      session.close();
      return;
    }
    _session = session;
    _stdoutSub = session.stdout.listen(
      (bytes) {
        if (!_closed && bytes.isNotEmpty) onOutput(bytes);
      },
      onError: (Object error) {
        AppLogger.warning('SSH PTY stdout 读取异常 (${error.runtimeType})');
      },
    );
    _stderrSub = session.stderr.listen(
      (bytes) {
        if (!_closed && bytes.isNotEmpty) onOutput(bytes);
      },
      onError: (Object error) {
        AppLogger.warning('SSH PTY stderr 读取异常 (${error.runtimeType})');
      },
    );
    unawaited(
      session.done.whenComplete(() async {
        await _cleanupStreams();
        final exitCode = session.exitCode;
        final signalName = session.exitSignal?.signalName;
        onExit(
          TerminalExitInfo(
            exitCode: exitCode,
            error: signalName == null ? null : '远端进程收到信号 $signalName 退出',
            cancelled: _closed,
          ),
        );
      }),
    );
  }

  @override
  Future<void> write(Uint8List bytes) async {
    final session = _session;
    if (_closed || session == null || bytes.isEmpty) return;
    session.write(bytes);
  }

  @override
  Future<void> resize(int rows, int cols) async {
    final session = _session;
    if (_closed || session == null) return;
    session.resizeTerminal(cols.clamp(1, 500), rows.clamp(1, 500));
  }

  Future<void> _cleanupStreams() async {
    final out = _stdoutSub;
    final err = _stderrSub;
    _stdoutSub = null;
    _stderrSub = null;
    await out?.cancel();
    await err?.cancel();
    _session = null;
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final session = _session;
    if (session != null) {
      try {
        session.kill(SSHSignal.HUP);
      } on Object {
        // 远端会话可能已先关闭，发送 HUP 失败时继续清理本地句柄。
      }
      session.close();
    }
    await _cleanupStreams();
  }
}
