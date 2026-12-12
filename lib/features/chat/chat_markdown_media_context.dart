import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../data/datasources/local/attachment_storage.dart';
import '../../data/models/ubuntu_filesystem_layout.dart';
import '../../data/models/workspace.dart';
import '../../data/repositories/workspace_repository.dart';

part 'chat_markdown_media_context.g.dart';

/// 当前会话用于 Markdown 相对路径与本地文件解析的宿主机路径上下文。
///
/// - 输入：会话绑定的 `workspaceId`、可选自定义 `workingDirectory`（可能是 `/storage/...`、
///   宿主机绝对路径或 Ubuntu guest 路径如 `/root/work`）以及附件/工作区仓储。
/// - 输出：可直接交给 `ChatMarkdownMediaScope` 的宿主机 [workingDirectory]、
///   允许读取根目录 [allowedLocalRoots] 与 Ubuntu guest 前缀到宿主目录映射 [guestPathMappings]。
@immutable
class ConversationMediaContext {
  const ConversationMediaContext({
    this.workingDirectory,
    this.allowedLocalRoots = const [],
    this.guestPathMappings = const {},
  });

  final String? workingDirectory;
  final List<String> allowedLocalRoots;
  final Map<String, String> guestPathMappings;

  @override
  bool operator ==(Object other) =>
      other is ConversationMediaContext &&
      workingDirectory == other.workingDirectory &&
      listEquals(allowedLocalRoots, other.allowedLocalRoots) &&
      mapEquals(guestPathMappings, other.guestPathMappings);

  @override
  int get hashCode => Object.hash(
    workingDirectory,
    Object.hashAll(allowedLocalRoots),
    Object.hashAllUnordered(
      guestPathMappings.entries.map((e) => Object.hash(e.key, e.value)),
    ),
  );
}

/// 将会话的 `workingDirectory`（guest 或宿主机）与工作区配置解析为宿主机可读媒体路径上下文。
///
/// 解析优先级：
/// 1. 会话显式设置的 `workingDirectory`（Android `/storage/`、宿主机现存目录、或映射到 Ubuntu `rootfs` 内的目录）；
/// 2. 未显式设置时回落到当前会话 / 项目本地工作区目录 `workspace.rootPath`；
/// 3. 同时把工作区目录、附件根目录、跨端共享交换目录加入 [ConversationMediaContext.allowedLocalRoots]，
///    并建立当前会话 guest 路径（如 `/sessions/<id>`、`/projects/<id>`、自定义 guest cwd）到宿主目录的映射。
ConversationMediaContext resolveConversationMediaPaths({
  String? rawWorkingDirectory,
  Workspace? workspace,
  String? environmentRootfs,
  List<String> baseAllowedRoots = const [],
  bool? isAndroidOverride,
  bool Function(String path)? directoryExistsOverride,
}) {
  final isAndroid = isAndroidOverride ?? Platform.isAndroid;
  final dirExists =
      directoryExistsOverride ?? (path) => Directory(path).existsSync();
  final cleanRawCwd = rawWorkingDirectory?.trim();
  final cleanRootfs = environmentRootfs?.trim();
  final normalizedRootfs = (cleanRootfs != null && cleanRootfs.isNotEmpty)
      ? p.normalize(p.absolute(cleanRootfs))
      : null;

  String? hostWorkingDir;
  final allowedRoots = <String>[];
  final guestMappings = <String, String>{};

  void addAllowedRoot(String? path) {
    final trimmed = path?.trim();
    if (trimmed == null || trimmed.isEmpty) return;
    final normalized = p.normalize(p.absolute(trimmed));
    if (!allowedRoots.contains(normalized)) {
      allowedRoots.add(normalized);
    }
  }

  // 1. 解析本地工作区宿主根目录与对应 guest 路径。
  if (workspace != null && !workspace.isRemote) {
    final wsHost = p.normalize(p.absolute(workspace.rootPath));
    addAllowedRoot(wsHost);
    final guestPath = switch (workspace.kind) {
      WorkspaceKind.session => UbuntuFilesystemLayout.sessionGuestPath(
        workspace.id,
      ),
      WorkspaceKind.project => UbuntuFilesystemLayout.projectGuestPath(
        workspace.id,
      ),
    };
    guestMappings[guestPath] = wsHost;
  }

  // 2. 解析会话自定义 workingDirectory（宿主机路径或 Ubuntu guest 路径）。
  if (cleanRawCwd != null && cleanRawCwd.isNotEmpty) {
    final expanded = _expandTildeToGuestRoot(cleanRawCwd);
    final androidNormalized = _normalizeAndroidStorageAlias(
      expanded,
      isAndroid: isAndroid,
    );
    if (_isAndroidSharedStoragePath(androidNormalized)) {
      hostWorkingDir = p.normalize(androidNormalized);
      addAllowedRoot(hostWorkingDir);
    } else if (normalizedRootfs != null &&
        expanded.startsWith('/') &&
        !_isDirectHostPathOutsideRootfs(
          expanded,
          normalizedRootfs,
          dirExists,
        )) {
      final mapped = _mapGuestPathInsideRootfs(normalizedRootfs, expanded);
      if (mapped != null) {
        hostWorkingDir = mapped;
        addAllowedRoot(mapped);
        guestMappings[p.posix.normalize(expanded)] = mapped;
      }
    } else if (expanded.startsWith('/')) {
      hostWorkingDir = p.normalize(expanded);
      addAllowedRoot(hostWorkingDir);
    }
  }

  // 3. 未指定自定义工作目录时，默认使用当前本地工作区根目录作为相对路径解析起点。
  if (hostWorkingDir == null && workspace != null && !workspace.isRemote) {
    hostWorkingDir = p.normalize(p.absolute(workspace.rootPath));
  }

  // 4. 合并基础允许根目录（附件目录、跨端共享目录等）。
  for (final root in baseAllowedRoots) {
    addAllowedRoot(root);
  }

  return ConversationMediaContext(
    workingDirectory: hostWorkingDir,
    allowedLocalRoots: List.unmodifiable(allowedRoots),
    guestPathMappings: Map.unmodifiable(guestMappings),
  );
}

String _expandTildeToGuestRoot(String raw) {
  if (raw == '~') return '/root';
  if (raw.startsWith('~/')) return '/root/${raw.substring(2)}';
  return raw;
}

String _normalizeAndroidStorageAlias(String path, {required bool isAndroid}) {
  if (!isAndroid) return path;
  if (path == '/sdcard') return '/storage/emulated/0';
  if (path.startsWith('/sdcard/')) {
    return '/storage/emulated/0${path.substring('/sdcard'.length)}';
  }
  if (path == '/mnt/sdcard') return '/storage/emulated/0';
  if (path.startsWith('/mnt/sdcard/')) {
    return '/storage/emulated/0${path.substring('/mnt/sdcard'.length)}';
  }
  return path;
}

bool _isAndroidSharedStoragePath(String path) =>
    path.startsWith('/storage/') && path != '/storage/emulated';

bool _isDirectHostPathOutsideRootfs(
  String path,
  String normalizedRootfs,
  bool Function(String) dirExists,
) {
  if (p.isWithin(normalizedRootfs, path) || path == normalizedRootfs) {
    return true;
  }
  // 桌面或测试环境下的真实宿主机路径（如 /tmp/... 或 /home/...），仅当 guest 映射不存在且宿主机目录存在时直连。
  final mapped = _mapGuestPathInsideRootfs(normalizedRootfs, path);
  if (mapped != null && dirExists(mapped)) return false;
  return dirExists(path);
}

String? _mapGuestPathInsideRootfs(String normalizedRootfs, String guestPath) {
  if (guestPath.contains('\u0000')) return null;
  final cleanGuest = p.posix.normalize(guestPath);
  if (!cleanGuest.startsWith('/')) return null;
  if (cleanGuest.split('/').contains('..')) return null;
  final rel = cleanGuest.substring(1);
  final joined = rel.isEmpty
      ? normalizedRootfs
      : p.normalize(p.join(normalizedRootfs, rel));
  if (joined != normalizedRootfs && !p.isWithin(normalizedRootfs, joined)) {
    return null;
  }
  return joined;
}

/// 读取当前会话的 Markdown 媒体宿主机路径上下文；工作区服务不可用时自动优雅降级。
@riverpod
Future<ConversationMediaContext> conversationMediaContext(
  Ref ref, {
  String? workspaceId,
  String? rawWorkingDirectory,
}) async {
  final storage = ref.watch(attachmentStorageProvider).value;
  final baseAllowedRoots = <String>[
    if (storage != null) storage.root.path,
    if (storage?.sharedAttachmentsRoot case final shared?) shared.parent.path,
  ];

  final trimmedCwd = rawWorkingDirectory?.trim();
  final needsWorkspaceLookup =
      (workspaceId != null && workspaceId.isNotEmpty) ||
      (trimmedCwd != null &&
          trimmedCwd.isNotEmpty &&
          !_isAndroidSharedStoragePath(
            _normalizeAndroidStorageAlias(
              _expandTildeToGuestRoot(trimmedCwd),
              isAndroid: Platform.isAndroid,
            ),
          ));

  Workspace? workspace;
  String? rootfs;
  if (needsWorkspaceLookup) {
    try {
      final repo = await ref.watch(workspaceRepositoryProvider.future);
      rootfs = repo.filesystem.layout.rootfs;
      if (workspaceId != null && workspaceId.isNotEmpty) {
        workspace = await repo.get(workspaceId);
      }
    } on Object {
      // 未启用 Linux 运行环境或测试未注入进程驱动时静默降级，仅使用已有路径与附件目录。
    }
  }

  return resolveConversationMediaPaths(
    rawWorkingDirectory: trimmedCwd,
    workspace: workspace,
    environmentRootfs: rootfs,
    baseAllowedRoots: baseAllowedRoots,
  );
}
