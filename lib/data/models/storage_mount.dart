import 'package:path/path.dart' as p;

import '../../core/error/failure.dart';

const defaultSharedStorageRoot = '/storage/emulated/0';

const _storageAliases = ['/sdcard', '/mnt/sdcard', '/storage/self/primary'];

/// 挂载进工作区与 PRoot 的手机共享存储目录（同路径映射）。
class StorageMount {
  const StorageMount({required this.path, this.writable = true});

  final String path;

  /// 是否允许文件工具直接写入；false 时文件工具写入会被拒绝。
  final bool writable;

  StorageMount copyWith({String? path, bool? writable}) => StorageMount(
    path: path ?? this.path,
    writable: writable ?? this.writable,
  );

  Map<String, dynamic> toJson() => {'path': path, 'writable': writable};

  factory StorageMount.fromJson(Map<String, dynamic> json) => StorageMount(
    path: json['path'] as String,
    writable: json['writable'] != false,
  );

  @override
  bool operator ==(Object other) =>
      other is StorageMount && other.path == path && other.writable == writable;

  @override
  int get hashCode => Object.hash(path, writable);
}

/// 将 `/sdcard` 等别名展开为真实共享存储路径（不校验是否在 `/storage/` 下）。
String expandStorageAliasPath(
  String path, {
  String sharedRoot = defaultSharedStorageRoot,
}) {
  final root = sharedRoot.endsWith('/') && sharedRoot.length > 1
      ? sharedRoot.substring(0, sharedRoot.length - 1)
      : sharedRoot;
  final normalized = p.posix.normalize(path);
  for (final alias in _storageAliases) {
    if (normalized == alias) return root;
    if (normalized.startsWith('$alias/')) {
      return '$root${normalized.substring(alias.length)}';
    }
  }
  return normalized;
}

/// 规范化并校验待挂载的手机共享存储目录，只允许 `/storage/...` 下的有效目录。
String normalizeStorageMountPath(
  String input, {
  String sharedRoot = defaultSharedStorageRoot,
}) {
  final trimmed = input.trim();
  if (trimmed.isEmpty ||
      !trimmed.startsWith('/') ||
      trimmed.contains('\u0000') ||
      trimmed.contains('\\')) {
    throw const OperationFailure('请输入以 / 开头的有效手机存储路径');
  }
  var resolved = expandStorageAliasPath(trimmed, sharedRoot: sharedRoot);
  if (resolved.length > 1 && resolved.endsWith('/')) {
    resolved = resolved.substring(0, resolved.length - 1);
  }
  if (!resolved.startsWith('/storage/') || resolved == '/storage/emulated') {
    throw const OperationFailure(
      '仅支持挂载 /storage 下的手机共享存储目录（如 /storage/emulated/0）',
    );
  }
  return resolved;
}

/// 规范化并校验会话自定义工作目录（支持 `/storage/...`、`/sdcard/...` 及 Ubuntu 绝对路径）。
String normalizeWorkingDirectoryPath(
  String input, {
  String sharedRoot = defaultSharedStorageRoot,
}) {
  final trimmed = input.trim();
  if (trimmed.isEmpty ||
      !trimmed.startsWith('/') ||
      trimmed.contains('\u0000') ||
      trimmed.contains('\\')) {
    throw const OperationFailure('请输入以 / 开头的有效目录路径');
  }
  var resolved = expandStorageAliasPath(trimmed, sharedRoot: sharedRoot);
  if (resolved.length > 1 && resolved.endsWith('/')) {
    resolved = resolved.substring(0, resolved.length - 1);
  }
  if (p.posix.split(resolved).contains('..')) {
    throw const OperationFailure('目录路径不能包含 ..');
  }
  if (resolved == '/storage/emulated') {
    throw const OperationFailure('请选择具体的共享存储目录（如 /storage/emulated/0）');
  }
  return resolved;
}
