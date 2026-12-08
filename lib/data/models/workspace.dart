import 'ssh_profile.dart';
import 'storage_mount.dart';
import 'ubuntu_filesystem_layout.dart';

enum EnvironmentPhase {
  notInstalled,
  downloading,
  verifying,
  extracting,
  configuring,
  checking,
  ready,
  failed,
  cancelled,
}

/// 一个已安装依赖 profile 的记录；版本来自验证命令输出，缺失不视为失败。
class InstalledDependency {
  const InstalledDependency({required this.installedAt, this.version});
  final DateTime installedAt;
  final String? version;
  Map<String, dynamic> toJson() => {
    'installedAt': installedAt.toIso8601String(),
    'version': version,
  };
  factory InstalledDependency.fromJson(Map<String, dynamic> json) =>
      InstalledDependency(
        installedAt:
            DateTime.tryParse(json['installedAt'] as String? ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0),
        version: json['version'] as String?,
      );
}

class RuntimeEnvironment {
  const RuntimeEnvironment({
    this.phase = EnvironmentPhase.notInstalled,
    this.rootPath,
    this.revision,
    this.error,
    this.imageUrl,
    this.imageDigest,
    this.abi = 'arm64-v8a',
    this.downloadBytes = 0,
    this.installedDependencies = const {},
  });
  final EnvironmentPhase phase;
  final String? rootPath;
  final String? revision;
  final String? error;
  final String? imageUrl;
  final String? imageDigest;
  final String abi;
  final int downloadBytes;
  final Map<String, InstalledDependency> installedDependencies;
  bool get ready => phase == EnvironmentPhase.ready && rootPath != null;
  RuntimeEnvironment withDependencies(
    String profileId,
    InstalledDependency dependency,
  ) => RuntimeEnvironment(
    phase: phase,
    rootPath: rootPath,
    revision: revision,
    error: error,
    imageUrl: imageUrl,
    imageDigest: imageDigest,
    abi: abi,
    downloadBytes: downloadBytes,
    installedDependencies: {...installedDependencies, profileId: dependency},
  );
  Map<String, dynamic> toJson() => {
    'imageUrl': imageUrl,
    'imageDigest': imageDigest,
    'abi': abi,
    'downloadBytes': downloadBytes,
    'phase': phase.name,
    'rootPath': rootPath,
    'revision': revision,
    'error': error,
    'installedDependencies': {
      for (final entry in installedDependencies.entries)
        entry.key: entry.value.toJson(),
    },
  };
  factory RuntimeEnvironment.fromJson(Map<String, dynamic> json) =>
      RuntimeEnvironment(
        imageUrl: json['imageUrl'] as String?,
        imageDigest: json['imageDigest'] as String?,
        abi: json['abi'] as String,
        downloadBytes: json['downloadBytes'] as int,
        phase: EnvironmentPhase.values.byName(json['phase'] as String),
        rootPath: json['rootPath'] as String?,
        revision: json['revision'] as String?,
        error: json['error'] as String?,
        installedDependencies: {
          for (final entry
              in (json['installedDependencies'] as Map<String, dynamic>? ??
                      const <String, dynamic>{})
                  .entries)
            entry.key: InstalledDependency.fromJson(
              (entry.value as Map<dynamic, dynamic>).cast<String, dynamic>(),
            ),
        },
      );
}

enum WorkspaceKind { session, project }

class Workspace {
  const Workspace({
    required this.id,
    required this.name,
    required this.rootPath,
    required this.createdAt,
    this.kind = WorkspaceKind.session,
    this.deleting = false,
    this.sshProfileId,
  });
  final String id;
  final String name;
  final String rootPath;
  final DateTime createdAt;
  final WorkspaceKind kind;
  final bool deleting;
  final String? sshProfileId;

  bool get isRemote => sshProfileId != null && sshProfileId!.isNotEmpty;
}

/// 一次运行固定的工作区快照；本地工作区绑定 Ubuntu 环境，
/// 远程工作区绑定脱敏后的 SSH 主机配置（不含凭据）。
class WorkspaceSnapshot {
  const WorkspaceSnapshot({
    required this.id,
    required this.name,
    required this.rootPath,
    required this.environmentRoot,
    required this.environmentRevision,
    this.kind = WorkspaceKind.session,
    this.storageMounts = const [],
    this.workingDirectory,
    this.sharedExchangeRoot,
    this.sharedStorageRoot,
    this.useRootChroot = false,
    this.sshProfileId,
    this.sshProfile,
  });
  final String id;
  final String name;
  final String rootPath;
  final String? environmentRoot;
  final String? environmentRevision;
  final WorkspaceKind kind;
  final List<StorageMount> storageMounts;

  /// 用户手动指定的会话工作目录（cwd）；为 null 时使用默认托管目录。
  final String? workingDirectory;

  /// 免权限跨端公共交换目录（`/storage/emulated/0/Android/data/<pkg>/files/shared`）。
  final String? sharedExchangeRoot;

  /// 授予所有文件访问权限后的手机共享存储根目录（如 `/storage/emulated/0`）。
  final String? sharedStorageRoot;

  /// Root 模式下是否以原生 `su` + 私有 mount namespace `chroot` 运行 Ubuntu。
  final bool useRootChroot;

  /// 绑定的 SSH 远程主机配置 ID（为空表示本地工作区）。
  final String? sshProfileId;

  /// 绑定的 SSH 远程主机脱敏配置（不含任何明文凭据）。
  final SshProfile? sshProfile;

  bool get isRemote => sshProfileId != null && sshProfile != null;

  String get defaultExecutionRoot {
    if (isRemote) return sshProfile!.normalizedRemoteRoot;
    return switch (kind) {
      WorkspaceKind.session => UbuntuFilesystemLayout.sessionGuestPath(id),
      WorkspaceKind.project => UbuntuFilesystemLayout.projectGuestPath(id),
    };
  }

  String get executionRoot => workingDirectory ?? defaultExecutionRoot;

  bool get hasCustomWorkingDirectory =>
      workingDirectory != null && workingDirectory != defaultExecutionRoot;

  /// 合并公共交换目录、已授权共享存储根目录、用户显式挂载项与会话自定义手机目录。
  List<StorageMount> get effectiveStorageMounts {
    if (isRemote) return const [];
    final byPath = <String, StorageMount>{};
    if (sharedExchangeRoot case final exchange?
        when exchange.startsWith('/storage/')) {
      byPath[exchange] = StorageMount(path: exchange, writable: true);
    }
    if (sharedStorageRoot case final shared?
        when shared.startsWith('/storage/')) {
      byPath[shared] = StorageMount(path: shared, writable: true);
    }
    // 用户显式配置的挂载规则优先（允许将特定目录设为只读保护）。
    for (final mount in storageMounts) {
      byPath[mount.path] = mount;
    }
    if (workingDirectory case final cwd?
        when cwd.startsWith('/storage/') && cwd != '/storage/emulated') {
      byPath.putIfAbsent(cwd, () => StorageMount(path: cwd, writable: true));
    }
    return List.unmodifiable(byPath.values);
  }

  /// 传给 Ubuntu（PRoot / Root chroot）的实际 bind-mount 目录列表。
  List<String> get effectiveBindMounts {
    if (isRemote) return const [];
    final paths = <String>{
      for (final mount in effectiveStorageMounts) mount.path,
    };
    return List.unmodifiable(paths);
  }

  bool get executable => isRemote || linuxAvailable;
  bool get linuxAvailable =>
      !isRemote && environmentRoot != null && environmentRevision != null;
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'rootPath': rootPath,
    'kind': kind.name,
    'environmentRoot': environmentRoot,
    'environmentRevision': environmentRevision,
    if (storageMounts.isNotEmpty)
      'storageMounts': [for (final mount in storageMounts) mount.toJson()],
    if (workingDirectory != null) 'workingDirectory': workingDirectory,
    if (sharedExchangeRoot != null) 'sharedExchangeRoot': sharedExchangeRoot,
    if (sharedStorageRoot != null) 'sharedStorageRoot': sharedStorageRoot,
    if (useRootChroot) 'useRootChroot': true,
    if (sshProfileId != null) 'sshProfileId': sshProfileId,
    if (sshProfile != null) 'sshProfile': sshProfile!.toJson(),
  };
  factory WorkspaceSnapshot.fromJson(Map<String, dynamic> json) =>
      WorkspaceSnapshot(
        id: json['id'] as String,
        name: json['name'] as String,
        rootPath: json['rootPath'] as String,
        kind: WorkspaceKind.values.byName(
          json['kind'] as String? ?? WorkspaceKind.session.name,
        ),
        environmentRoot: json['environmentRoot'] as String?,
        environmentRevision: json['environmentRevision'] as String?,
        storageMounts: [
          for (final entry
              in (json['storageMounts'] as List<dynamic>? ?? const []))
            StorageMount.fromJson(
              (entry as Map<dynamic, dynamic>).cast<String, dynamic>(),
            ),
        ],
        workingDirectory: json['workingDirectory'] as String?,
        sharedExchangeRoot: json['sharedExchangeRoot'] as String?,
        sharedStorageRoot: json['sharedStorageRoot'] as String?,
        useRootChroot: json['useRootChroot'] as bool? ?? false,
        sshProfileId: json['sshProfileId'] as String?,
        sshProfile: json['sshProfile'] is Map
            ? SshProfile.fromJson(
                (json['sshProfile'] as Map<dynamic, dynamic>)
                    .cast<String, dynamic>(),
              )
            : null,
      );
}
