import 'package:flutter/foundation.dart';

/// SSH 认证方式。
enum SshAuthKind { password, privateKey }

/// SSH 远程主机配置（仅含非敏感元数据；密码/私钥/口令仅存 `SecureKeyStorage`）。
@immutable
class SshProfile {
  const SshProfile({
    required this.id,
    required this.name,
    required this.host,
    this.port = 22,
    required this.username,
    this.authKind = SshAuthKind.privateKey,
    this.credentialRef,
    this.defaultRemoteRoot = '/root',
    this.hostKeyType,
    this.hostKeyFingerprint,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String name;
  final String host;
  final int port;
  final String username;
  final SshAuthKind authKind;

  /// `SecureKeyStorage` 中 `ssh_secret_<ref>` 的引用键；不含任何明文凭据。
  final String? credentialRef;

  /// 绑定为远程工作区时的默认远端根目录（POSIX 绝对路径）。
  final String defaultRemoteRoot;

  /// TOFU 已信任的主机公钥算法（如 `ssh-ed25519`）。
  final String? hostKeyType;

  /// TOFU 已信任的 OpenSSH SHA256 指纹（`SHA256:...`）。
  final String? hostKeyFingerprint;

  final DateTime createdAt;
  final DateTime updatedAt;

  bool get hasTrustedHostKey =>
      hostKeyFingerprint != null && hostKeyFingerprint!.trim().isNotEmpty;

  String get endpointLabel => '$username@$host${port == 22 ? '' : ':$port'}';

  String get normalizedRemoteRoot {
    final trimmed = defaultRemoteRoot.trim();
    if (trimmed.isEmpty) return '/';
    final normalized = trimmed.startsWith('/') ? trimmed : '/$trimmed';
    if (normalized.length > 1 && normalized.endsWith('/')) {
      return normalized.substring(0, normalized.length - 1);
    }
    return normalized;
  }

  SshProfile copyWith({
    String? name,
    String? host,
    int? port,
    String? username,
    SshAuthKind? authKind,
    String? credentialRef,
    bool clearCredentialRef = false,
    String? defaultRemoteRoot,
    String? hostKeyType,
    String? hostKeyFingerprint,
    bool clearHostKey = false,
    DateTime? updatedAt,
  }) => SshProfile(
    id: id,
    name: name ?? this.name,
    host: host ?? this.host,
    port: port ?? this.port,
    username: username ?? this.username,
    authKind: authKind ?? this.authKind,
    credentialRef: clearCredentialRef
        ? null
        : (credentialRef ?? this.credentialRef),
    defaultRemoteRoot: defaultRemoteRoot ?? this.defaultRemoteRoot,
    hostKeyType: clearHostKey ? null : (hostKeyType ?? this.hostKeyType),
    hostKeyFingerprint: clearHostKey
        ? null
        : (hostKeyFingerprint ?? this.hostKeyFingerprint),
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'host': host,
    'port': port,
    'username': username,
    'authKind': authKind.name,
    if (credentialRef != null) 'credentialRef': credentialRef,
    'defaultRemoteRoot': defaultRemoteRoot,
    if (hostKeyType != null) 'hostKeyType': hostKeyType,
    if (hostKeyFingerprint != null) 'hostKeyFingerprint': hostKeyFingerprint,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
  };

  factory SshProfile.fromJson(Map<String, dynamic> json) => SshProfile(
    id: json['id'] as String,
    name: json['name'] as String,
    host: json['host'] as String,
    port: (json['port'] as num?)?.toInt() ?? 22,
    username: json['username'] as String,
    authKind: SshAuthKind.values.byName(
      json['authKind'] as String? ?? SshAuthKind.privateKey.name,
    ),
    credentialRef: json['credentialRef'] as String?,
    defaultRemoteRoot: json['defaultRemoteRoot'] as String? ?? '/root',
    hostKeyType: json['hostKeyType'] as String?,
    hostKeyFingerprint: json['hostKeyFingerprint'] as String?,
    createdAt:
        DateTime.tryParse(json['createdAt'] as String? ?? '') ??
        DateTime.fromMillisecondsSinceEpoch(0),
    updatedAt:
        DateTime.tryParse(json['updatedAt'] as String? ?? '') ??
        DateTime.fromMillisecondsSinceEpoch(0),
  );

  @override
  bool operator ==(Object other) =>
      other is SshProfile &&
      other.id == id &&
      other.name == name &&
      other.host == host &&
      other.port == port &&
      other.username == username &&
      other.authKind == authKind &&
      other.credentialRef == credentialRef &&
      other.defaultRemoteRoot == defaultRemoteRoot &&
      other.hostKeyType == hostKeyType &&
      other.hostKeyFingerprint == hostKeyFingerprint;

  @override
  int get hashCode => Object.hash(
    id,
    name,
    host,
    port,
    username,
    authKind,
    credentialRef,
    defaultRemoteRoot,
    hostKeyType,
    hostKeyFingerprint,
  );
}

/// 仅在安全存储通道读写与连接握手时驻留内存的 SSH 凭据，禁止写入数据库或日志。
@immutable
class SshCredentials {
  const SshCredentials({this.password, this.privateKey, this.passphrase});

  final String? password;
  final String? privateKey;
  final String? passphrase;

  bool get isEmpty =>
      (password == null || password!.isEmpty) &&
      (privateKey == null || privateKey!.trim().isEmpty);

  Map<String, dynamic> toJson() => {
    if (password != null && password!.isNotEmpty) 'password': password,
    if (privateKey != null && privateKey!.trim().isNotEmpty)
      'privateKey': privateKey,
    if (passphrase != null && passphrase!.isNotEmpty) 'passphrase': passphrase,
  };

  factory SshCredentials.fromJson(Map<String, dynamic> json) => SshCredentials(
    password: json['password'] as String?,
    privateKey: json['privateKey'] as String?,
    passphrase: json['passphrase'] as String?,
  );
}

/// 首次连接或指纹核验时抛给界面的主机公钥质询信息。
@immutable
class SshHostKeyChallenge {
  const SshHostKeyChallenge({
    required this.host,
    required this.port,
    required this.keyType,
    required this.fingerprint,
    this.expectedKeyType,
    this.expectedFingerprint,
  });

  final String host;
  final int port;
  final String keyType;
  final String fingerprint;
  final String? expectedKeyType;
  final String? expectedFingerprint;

  bool get isMismatch =>
      expectedFingerprint != null &&
      expectedFingerprint!.isNotEmpty &&
      expectedFingerprint != fingerprint;
}

typedef SshHostKeyPrompt = Future<bool> Function(SshHostKeyChallenge challenge);

/// SSH 连通性测试结果。
@immutable
class SshConnectionTestResult {
  const SshConnectionTestResult({
    required this.ok,
    required this.message,
    this.remoteCwd,
    this.hostKeyType,
    this.hostKeyFingerprint,
  });

  final bool ok;
  final String message;
  final String? remoteCwd;
  final String? hostKeyType;
  final String? hostKeyFingerprint;
}
