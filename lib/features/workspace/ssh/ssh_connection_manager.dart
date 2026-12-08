import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/error/failure.dart';
import '../../../core/utils/logger.dart';
import '../../../data/models/ssh_profile.dart';
import '../../../data/repositories/ssh_profile_repository.dart';
import '../../tools/tool.dart';

part 'ssh_connection_manager.g.dart';

/// 远端 SSH 命令执行结果。
final class SshExecResult {
  const SshExecResult({
    required this.exitCode,
    required this.signal,
    required this.cancelled,
    required this.timedOut,
    required this.outputLimitExceeded,
    this.error,
  });

  final int? exitCode;
  final String? signal;
  final bool cancelled;
  final bool timedOut;
  final bool outputLimitExceeded;
  final String? error;
}

class _PooledConnection {
  _PooledConnection(this.profile, this.client) : lastUsed = DateTime.now();
  SshProfile profile;
  final SSHClient client;
  SftpClient? sftp;
  Future<SftpClient>? sftpConnecting;
  DateTime lastUsed;

  void touch() => lastUsed = DateTime.now();
}

/// SSH 连接池与会话管理器：负责 TOFU 主机指纹核验、KeepAlive 保活、SFTP、命令执行与交互 PTY。
class SshConnectionManager {
  SshConnectionManager({required this.loadRepository});

  static const _idleTimeout = Duration(minutes: 8);
  static const _evictionInterval = Duration(minutes: 2);

  final Future<SshProfileRepository> Function() loadRepository;
  final Map<String, _PooledConnection> _pool = {};
  final Map<String, Future<SSHClient>> _connecting = {};
  Timer? _idleTimer;
  bool _disposed = false;

  void _ensureIdleTimer() {
    if (_disposed || _idleTimer != null) return;
    _idleTimer = Timer.periodic(_evictionInterval, (_) => _evictIdle());
  }

  void _evictIdle() {
    if (_disposed || _pool.isEmpty) return;
    final now = DateTime.now();
    final staleIds = [
      for (final entry in _pool.entries)
        if (now.difference(entry.value.lastUsed) >= _idleTimeout) entry.key,
    ];
    for (final id in staleIds) {
      unawaited(disconnect(id));
    }
    if (_pool.isEmpty) {
      _idleTimer?.cancel();
      _idleTimer = null;
    }
  }

  static String shellQuote(String value) =>
      "'${value.replaceAll("'", "'\\''")}'";

  /// 测试连接（不污染连接池，允许使用表单尚未保存的临时凭据），首次连接时可触发 TOFU 确认。
  Future<SshConnectionTestResult> testConnection(
    SshProfile profile, {
    SshCredentials? overrideCredentials,
    SshHostKeyPrompt? onHostKeyChallenge,
    bool persistTrustedHostKey = true,
  }) async {
    SSHClient? client;
    String? seenType;
    String? seenFingerprint;
    try {
      final result = await _connectFresh(
        profile,
        overrideCredentials: overrideCredentials,
        onHostKeyChallenge: onHostKeyChallenge,
        persistTrustedHostKey: persistTrustedHostKey,
        onHostKeyObserved: (type, fp) {
          seenType = type;
          seenFingerprint = fp;
        },
      );
      client = result;
      final remoteRoot = profile.normalizedRemoteRoot;
      final session = await client.execute(
        'if [ -d ${shellQuote(remoteRoot)} ]; then cd -- ${shellQuote(remoteRoot)} && pwd; else pwd; fi',
      );
      final outBytes = BytesBuilder(copy: false);
      await for (final chunk in session.stdout) {
        outBytes.add(chunk);
        if (outBytes.length > 4096) break;
      }
      await session.done;
      final cwd = utf8
          .decode(outBytes.takeBytes(), allowMalformed: true)
          .trim()
          .split('\n')
          .last
          .trim();
      return SshConnectionTestResult(
        ok: true,
        message: '连接成功',
        remoteCwd: cwd.isEmpty ? remoteRoot : cwd,
        hostKeyType: seenType ?? profile.hostKeyType,
        hostKeyFingerprint: seenFingerprint ?? profile.hostKeyFingerprint,
      );
    } on Failure catch (failure) {
      return SshConnectionTestResult(
        ok: false,
        message: failure.userMessage,
        hostKeyType: seenType,
        hostKeyFingerprint: seenFingerprint,
      );
    } on Object catch (error) {
      AppLogger.error('SSH 测试连接失败 (${error.runtimeType})');
      return const SshConnectionTestResult(
        ok: false,
        message: 'SSH 连接失败，请检查地址、端口、认证凭据或网络可达性',
      );
    } finally {
      client?.close();
    }
  }

  /// 获取或复用指定主机的已认证 `SSHClient`。
  Future<SSHClient> acquireClient(
    SshProfile profile, {
    SshHostKeyPrompt? onHostKeyChallenge,
  }) async {
    if (_disposed) {
      throw const WorkspaceFailure('sshDisposed', 'SSH 连接管理器已关闭');
    }
    final existing = _pool[profile.id];
    if (existing != null && !existing.client.isClosed) {
      final sameEndpoint =
          existing.profile.host == profile.host &&
          existing.profile.port == profile.port &&
          existing.profile.username == profile.username &&
          existing.profile.authKind == profile.authKind &&
          existing.profile.credentialRef == profile.credentialRef;
      if (sameEndpoint) {
        existing.touch();
        return existing.client;
      }
      await disconnect(profile.id);
    }
    final inFlight = _connecting[profile.id];
    if (inFlight != null) return inFlight;

    final future = _connectAndPool(
      profile,
      onHostKeyChallenge: onHostKeyChallenge,
    );
    _connecting[profile.id] = future;
    try {
      return await future;
    } finally {
      if (identical(_connecting[profile.id], future)) {
        _connecting.remove(profile.id);
      }
    }
  }

  Future<SSHClient> _connectAndPool(
    SshProfile profile, {
    SshHostKeyPrompt? onHostKeyChallenge,
  }) async {
    final client = await _connectFresh(
      profile,
      onHostKeyChallenge: onHostKeyChallenge,
      persistTrustedHostKey: true,
    );
    if (_disposed) {
      client.close();
      throw const WorkspaceFailure('sshDisposed', 'SSH 连接管理器已关闭');
    }
    final pooled = _PooledConnection(profile, client);
    _pool[profile.id] = pooled;
    _ensureIdleTimer();
    unawaited(
      client.done.whenComplete(() {
        if (identical(_pool[profile.id], pooled)) {
          _pool.remove(profile.id);
        }
      }),
    );
    return client;
  }

  Future<SSHClient> _connectFresh(
    SshProfile profile, {
    SshCredentials? overrideCredentials,
    SshHostKeyPrompt? onHostKeyChallenge,
    required bool persistTrustedHostKey,
    void Function(String type, String fingerprint)? onHostKeyObserved,
  }) async {
    final repo = await loadRepository();
    // 优先刷新数据库中的最新指纹（防止快照持有旧指纹）。
    final latest = await repo.get(profile.id) ?? profile;
    final credentials =
        overrideCredentials ?? await repo.readCredentials(latest);

    List<SSHKeyPair>? identities;
    String? password;
    if (latest.authKind == SshAuthKind.privateKey) {
      final pem = credentials?.privateKey?.trim();
      if (pem == null || pem.isEmpty) {
        throw const WorkspaceFailure(
          'sshCredentialsMissing',
          '尚未配置 SSH 私钥，请先在 SSH 主机设置中补充私钥',
        );
      }
      try {
        identities = SSHKeyPair.fromPem(pem, credentials?.passphrase);
      } on Object {
        throw const WorkspaceFailure('sshInvalidKey', 'SSH 私钥格式无效或解密口令错误');
      }
    } else {
      password = credentials?.password;
      if (password == null || password.isEmpty) {
        throw const WorkspaceFailure(
          'sshCredentialsMissing',
          '尚未配置 SSH 密码，请先在 SSH 主机设置中填写密码',
        );
      }
    }

    SSHSocket socket;
    try {
      socket = await SSHSocket.connect(
        latest.host,
        latest.port,
        timeout: const Duration(seconds: 15),
      );
    } on SocketException {
      throw WorkspaceFailure(
        'sshConnectionFailed',
        '无法连接到 ${latest.host}:${latest.port}，请检查网络与主机地址',
      );
    } on TimeoutException {
      throw WorkspaceFailure(
        'sshTimeout',
        '连接 ${latest.host}:${latest.port} 超时',
      );
    }

    Failure? hostKeyFailure;
    String? newlyTrustedType;
    String? newlyTrustedFingerprint;

    final client = SSHClient(
      socket,
      username: latest.username,
      identities: identities,
      onPasswordRequest: password == null ? null : () => password,
      onUserInfoRequest: password == null
          ? null
          : (request) => List<String>.filled(request.prompts.length, password!),
      keepAliveInterval: const Duration(seconds: 15),
      handshakeTimeout: const Duration(seconds: 15),
      authTimeout: const Duration(seconds: 15),
      onVerifyHostKey: (type, fingerprintBytes) async {
        final fingerprint = utf8.decode(fingerprintBytes, allowMalformed: true);
        onHostKeyObserved?.call(type, fingerprint);
        final expectedFp = latest.hostKeyFingerprint;
        if (expectedFp != null && expectedFp.isNotEmpty) {
          if (expectedFp == fingerprint &&
              (latest.hostKeyType == null || latest.hostKeyType == type)) {
            return true;
          }
          hostKeyFailure = WorkspaceFailure(
            'sshHostKeyMismatch',
            '主机 ${latest.host}:${latest.port} 的密钥指纹发生变化（预期 $expectedFp，收到 $fingerprint），已拒绝连接。若确认主机已重装，请在 SSH 配置中清除信任指纹后重新验证。',
          );
          return false;
        }
        if (onHostKeyChallenge == null) {
          hostKeyFailure = WorkspaceFailure(
            'sshHostKeyUntrusted',
            '主机 ${latest.host}:${latest.port} 尚未验证指纹，请先在设置 → SSH 远程主机中测试连接并信任指纹',
          );
          return false;
        }
        final accepted = await onHostKeyChallenge(
          SshHostKeyChallenge(
            host: latest.host,
            port: latest.port,
            keyType: type,
            fingerprint: fingerprint,
          ),
        );
        if (!accepted) {
          hostKeyFailure = const WorkspaceFailure(
            'sshHostKeyRejected',
            '已取消信任该 SSH 主机指纹，连接已中止',
          );
          return false;
        }
        newlyTrustedType = type;
        newlyTrustedFingerprint = fingerprint;
        return true;
      },
    );

    try {
      await client.authenticated;
    } on SSHHostkeyError {
      client.close();
      throw hostKeyFailure ??
          const WorkspaceFailure('sshHostKeyRejected', 'SSH 主机密钥验证未通过');
    } on SSHAuthFailError {
      client.close();
      throw const WorkspaceFailure('sshAuthFailed', 'SSH 认证失败，请检查用户名与密码/私钥配置');
    } on SSHAuthAbortError {
      client.close();
      throw const WorkspaceFailure('sshAuthFailed', 'SSH 认证被远端中断');
    } on TimeoutException {
      client.close();
      throw const WorkspaceFailure('sshTimeout', 'SSH 握手或认证超时');
    } on Object catch (error) {
      client.close();
      if (hostKeyFailure != null) throw hostKeyFailure!;
      AppLogger.error('SSH 握手失败 (${error.runtimeType})');
      throw const WorkspaceFailure('sshConnectionFailed', 'SSH 连接建立失败');
    }

    if (persistTrustedHostKey &&
        newlyTrustedType != null &&
        newlyTrustedFingerprint != null &&
        await repo.get(latest.id) != null) {
      await repo.updateTrustedHostKey(
        latest.id,
        keyType: newlyTrustedType!,
        fingerprint: newlyTrustedFingerprint!,
      );
    }
    return client;
  }

  /// 获取可复用的 `SftpClient`（随底层 `SSHClient` 生命周期失效自动重建，且去重并发打开）。
  Future<SftpClient> openSftp(
    SshProfile profile, {
    SshHostKeyPrompt? onHostKeyChallenge,
  }) async {
    final client = await acquireClient(
      profile,
      onHostKeyChallenge: onHostKeyChallenge,
    );
    final pooled = _pool[profile.id];
    if (pooled != null && identical(pooled.client, client)) {
      pooled.touch();
      final existing = pooled.sftp;
      if (existing != null) return existing;
      final inflight = pooled.sftpConnecting;
      if (inflight != null) return inflight;
      final future = client.sftp().then((sftp) {
        if (identical(_pool[profile.id], pooled) && !client.isClosed) {
          pooled.sftp = sftp;
          unawaited(
            client.done.whenComplete(() {
              if (identical(pooled.sftp, sftp)) {
                pooled.sftp = null;
              }
            }),
          );
        }
        return sftp;
      });
      pooled.sftpConnecting = future;
      try {
        return await future;
      } finally {
        if (identical(pooled.sftpConnecting, future)) {
          pooled.sftpConnecting = null;
        }
      }
    }
    return client.sftp();
  }

  /// 在远端 SSH 主机执行非交互命令，流式回调 stdout/stderr，支持超时、取消与输出上限。
  Future<SshExecResult> execCommand(
    SshProfile profile, {
    required String command,
    String? cwd,
    Duration? timeout,
    int outputLimitBytes = 8 * 1024 * 1024,
    required Future<void> Function(bool stderr, Uint8List bytes) onBytes,
    required RunCancellation cancellation,
    SshHostKeyPrompt? onHostKeyChallenge,
  }) async {
    cancellation.throwIfCancelled();
    final client = await acquireClient(
      profile,
      onHostKeyChallenge: onHostKeyChallenge,
    );
    _pool[profile.id]?.touch();
    cancellation.throwIfCancelled();

    final wrapped = cwd == null || cwd.trim().isEmpty
        ? command
        : 'cd -- ${shellQuote(cwd)} || exit 1\n$command';

    final session = await client.execute(wrapped);
    var received = 0;
    var outputLimitExceeded = false;
    var timedOut = false;
    var cancelled = false;
    var closed = false;

    void stopSession({bool isTimeout = false, bool isCancel = false}) {
      if (isTimeout) timedOut = true;
      if (isCancel) cancelled = true;
      if (closed) return;
      closed = true;
      try {
        session.kill(SSHSignal.TERM);
      } on Object {
        // 部分 SSH 服务器不支持 signal 请求，直接关闭通道兜底。
      }
      session.close();
    }

    final timer = timeout == null
        ? null
        : Timer(timeout, () => stopSession(isTimeout: true));
    unawaited(
      cancellation.whenCancelled.then((_) => stopSession(isCancel: true)),
    );

    Future<void> pump(Stream<Uint8List> stream, bool isStderr) async {
      await for (final chunk in stream) {
        if (chunk.isEmpty) continue;
        final remaining = (outputLimitBytes - received).clamp(0, chunk.length);
        received += remaining;
        if (remaining > 0) {
          await onBytes(
            isStderr,
            remaining == chunk.length
                ? chunk
                : Uint8List.sublistView(chunk, 0, remaining),
          );
        }
        if (remaining < chunk.length || received >= outputLimitBytes) {
          outputLimitExceeded = true;
          stopSession();
          break;
        }
      }
    }

    String? error;
    try {
      await session.stdin.close();
      await Future.wait([
        pump(session.stdout, false),
        pump(session.stderr, true),
        session.done,
      ]);
    } on Object catch (err) {
      if (!cancelled && !timedOut && !outputLimitExceeded) {
        AppLogger.warning('SSH 命令流读取异常: $err');
        error = 'SSH 命令输出中断';
      }
    } finally {
      timer?.cancel();
      if (!closed) {
        closed = true;
        session.close();
      }
    }

    return SshExecResult(
      exitCode: session.exitCode,
      signal: session.exitSignal?.signalName,
      cancelled: cancelled || cancellation.isCancelled,
      timedOut: timedOut,
      outputLimitExceeded: outputLimitExceeded,
      error: error,
    );
  }

  /// 在远端 SSH 主机打开带 PTY 的交互式 Shell 会话。
  Future<SSHSession> openPty(
    SshProfile profile, {
    required int rows,
    required int cols,
    String? initialCwd,
    SshHostKeyPrompt? onHostKeyChallenge,
  }) async {
    final client = await acquireClient(
      profile,
      onHostKeyChallenge: onHostKeyChallenge,
    );
    final ptyConfig = SSHPtyConfig(
      type: 'xterm-256color',
      width: cols.clamp(1, 500),
      height: rows.clamp(1, 500),
    );
    final targetDir = initialCwd?.trim();
    if (targetDir != null &&
        targetDir.isNotEmpty &&
        targetDir.startsWith('/')) {
      try {
        return await client.execute(
          'cd -- ${shellQuote(targetDir)} 2>/dev/null; exec "\${SHELL:-/bin/sh}" -l',
          pty: ptyConfig,
        );
      } on Object {
        // 某些受限 SSH 服务器不允许 exec+pty，回落标准 shell 通道。
      }
    }
    return client.shell(pty: ptyConfig);
  }

  Future<void> disconnect(String profileId) async {
    final pooled = _pool.remove(profileId);
    if (pooled == null) return;
    try {
      pooled.sftp?.close();
    } on Object {
      // 忽略已关闭的 SFTP 通道。
    }
    pooled.client.close();
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _idleTimer?.cancel();
    _idleTimer = null;
    final entries = _pool.values.toList(growable: false);
    _pool.clear();
    _connecting.clear();
    for (final entry in entries) {
      try {
        entry.sftp?.close();
      } on Object {
        // 连接池销毁阶段忽略已断链 SFTP 通道的关闭异常。
      }
      entry.client.close();
    }
  }
}

@Riverpod(keepAlive: true)
SshConnectionManager sshConnectionManager(Ref ref) {
  final manager = SshConnectionManager(
    loadRepository: () => ref.read(sshProfileRepositoryProvider.future),
  );
  ref.onDispose(() {
    unawaited(manager.dispose());
  });
  return manager;
}
