import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';

import '../execution/execution_api.g.dart';

import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/error/failure.dart';
import '../../../core/utils/id.dart';
import '../../../data/models/attachment.dart';
import '../../../data/models/workspace.dart';
import '../../../data/repositories/workspace_repository.dart';
import '../../../data/repositories/project_repository.dart';
import '../tools/tool.dart';
import 'workspace_files.dart';

part 'workspace_actions.g.dart';

@riverpod
Future<Workspace?> workspace(Ref ref, String id) async {
  if (id == 'custom') return null;
  return (await ref.watch(workspaceRepositoryProvider.future)).get(id);
}

Future<String> _resolveBrowseHostRoot(
  WorkspaceRepository repository,
  String workingDirectory,
) async {
  final trimmed = workingDirectory.trim();
  if (trimmed.isEmpty ||
      trimmed.contains('\u0000') ||
      trimmed.split('/').contains('..')) {
    throw const WorkspaceFailure('invalidPath', '工作区目录路径无效');
  }
  if (trimmed.startsWith('/storage/')) {
    if (trimmed == '/storage/emulated') {
      throw const WorkspaceFailure('invalidPath', '不允许直接浏览该存储路径');
    }
    final dir = Directory(trimmed);
    if (!await dir.exists()) {
      throw WorkspaceFailure('mountUnavailable', '工作区目录不存在或无访问权限：$trimmed');
    }
    final canonical = await dir.resolveSymbolicLinks();
    if (!canonical.startsWith('/storage/') ||
        canonical == '/storage/emulated') {
      throw const WorkspaceFailure('invalidPath', '目录链接越出存储范围');
    }
    return canonical;
  }
  final env = await repository.environment();
  final rootfs = env.rootPath;
  if (rootfs == null || !repository.environmentReady(env)) {
    throw const WorkspaceFailure('environmentMissing', 'Ubuntu 环境未就绪，无法浏览该目录');
  }
  final canonicalRootfs = await Directory(rootfs).resolveSymbolicLinks();
  final rel = trimmed.startsWith('/') ? trimmed.substring(1) : trimmed;
  final hostPath = p.normalize(p.join(canonicalRootfs, rel));
  if (hostPath != canonicalRootfs && !p.isWithin(canonicalRootfs, hostPath)) {
    throw const WorkspaceFailure('invalidPath', '工作区目录越出环境根目录');
  }
  final dir = Directory(hostPath);
  if (!await dir.exists()) {
    throw WorkspaceFailure('fileMissing', '目录不存在：$trimmed');
  }
  final canonicalTarget = await dir.resolveSymbolicLinks();
  if (canonicalTarget != canonicalRootfs &&
      !p.isWithin(canonicalRootfs, canonicalTarget)) {
    throw const WorkspaceFailure('invalidPath', '目录符号链接越出环境根目录');
  }
  return canonicalTarget;
}

@riverpod
Stream<List<(String, int)>> workspaceEntries(
  Ref ref,
  String id,
  String path, {
  String? workingDirectory,
}) async* {
  final repository = await ref.watch(workspaceRepositoryProvider.future);
  if (workingDirectory != null && workingDirectory.isNotEmpty) {
    final hostRoot = await _resolveBrowseHostRoot(repository, workingDirectory);
    yield* WorkspaceFiles(repository).watchHostDirectory(hostRoot, path);
    return;
  }
  final value = await repository.get(id);
  if (value == null || value.deleting) throw const OperationFailure('工作区已删除');
  yield* WorkspaceFiles(repository).watch(value, path);
}

@riverpod
class WorkspaceActions extends _$WorkspaceActions {
  @override
  AsyncValue<void> build() => const AsyncData(null);
  Future<T?> perform<T>(Future<T?> Function() operation) async {
    if (state.isLoading) return null;
    state = const AsyncLoading();
    try {
      final result = await operation();
      if (ref.mounted) state = const AsyncData(null);
      return result;
    } catch (error, stack) {
      if (ref.mounted) {
        state = AsyncError(
          error is Failure ? error : const OperationFailure('工作区文件操作失败，请重试'),
          stack,
        );
      }
      return null;
    }
  }

  Future<Attachment> preview(
    String id,
    String relative, {
    String? workingDirectory,
  }) async {
    final target = await previewTarget(
      id,
      relative,
      workingDirectory: workingDirectory,
    );
    return target.attachment;
  }

  /// 解析工作区待预览文件及其所属本地根目录（供 HTML / Markdown 解析相对静态资源）。
  Future<({Attachment attachment, String? baseDirectory})> previewTarget(
    String id,
    String relative, {
    String? workingDirectory,
  }) async {
    final repository = await ref.read(workspaceRepositoryProvider.future);
    if (workingDirectory != null && workingDirectory.isNotEmpty) {
      final hostRoot = await _resolveBrowseHostRoot(
        repository,
        workingDirectory,
      );
      final path = await workspacePath(hostRoot, relative);
      return (
        attachment: Attachment(
          id: generateId(),
          kind: AttachmentKind.file,
          name: p.basename(relative),
          mimeType: lookupMimeType(relative) ?? 'application/octet-stream',
          size: await File(path).length(),
          localPath: path,
          createdAt: DateTime.now(),
        ),
        baseDirectory: hostRoot,
      );
    }
    final value = await repository.get(id);
    if (value == null || value.deleting) throw const OperationFailure('工作区已删除');
    final lease = await repository.acquire(id);
    try {
      if (lease.snapshot.isRemote) {
        final files = repository.files(lease.snapshot);
        final cancel = RunCancellation();
        final entry = await files.stat(relative, cancel);
        if (entry.type != 'file') {
          throw const WorkspaceFailure('fileMissing', '远端文件不存在或不是普通文件');
        }
        if (entry.size > WorkspaceFiles.maxCopyBytes) {
          throw const OperationFailure('单次预览或导出文件上限为 64 MiB');
        }
        final temp = await files.temporary();
        final local = p.join(temp.path, p.basename(relative));
        await files.exportPath(relative, local, cancel);
        return (
          attachment: Attachment(
            id: generateId(),
            kind: AttachmentKind.artifact,
            name: p.basename(relative),
            mimeType: lookupMimeType(relative) ?? 'application/octet-stream',
            size: await File(local).length(),
            localPath: local,
            createdAt: DateTime.now(),
          ),
          baseDirectory: null,
        );
      }
      final path = await workspacePath(value.rootPath, relative);
      return (
        attachment: Attachment(
          id: generateId(),
          kind: AttachmentKind.artifact,
          name: p.basename(relative),
          mimeType: lookupMimeType(relative) ?? 'application/octet-stream',
          size: await File(path).length(),
          localPath: path,
          createdAt: DateTime.now(),
        ),
        baseDirectory: value.rootPath,
      );
    } finally {
      lease.close();
    }
  }

  Future<void> importFile(String id) async {
    await perform(() async {
      final repository = await ref.read(workspaceRepositoryProvider.future);
      final value = await repository.get(id);
      if (value == null || value.deleting) {
        throw const OperationFailure('工作区已删除');
      }
      if (value.kind == WorkspaceKind.session && repository.inUse(id)) {
        throw const OperationFailure('工作区正在使用，请结束任务后导入');
      }
      final picked = await FilePicker.pickFiles();
      final file = picked.firstOrNull;
      if (file == null) return null;
      if (file.path == null) throw const OperationFailure('无法读取所选文件');
      // 文件选择器打开期间会话可能已删除或开始运行，导入前重新取得租约。
      final lease = await repository.acquire(id);
      try {
        await WorkspaceFiles(repository).importAttachment(
          value,
          Attachment(
            id: generateId(),
            kind: AttachmentKind.artifact,
            name: file.name,
            mimeType: lookupMimeType(file.name) ?? 'application/octet-stream',
            size: file.lengthSync() ?? await file.length(),
            localPath: file.path!,
            createdAt: DateTime.now(),
          ),
          RunCancellation(),
        );
      } finally {
        lease.close();
      }
      if (ref.mounted) ref.invalidate(workspaceEntriesProvider);
      return true;
    });
  }

  Future<void> exportFile(
    String id,
    String relative, {
    String? workingDirectory,
  }) async {
    await perform(() async {
      final repository = await ref.read(workspaceRepositoryProvider.future);
      final value = workingDirectory != null && workingDirectory.isNotEmpty
          ? null
          : await repository.get(id);
      if (value != null && !value.deleting && value.isRemote) {
        final lease = await repository.acquire(id);
        Directory? temporary;
        try {
          final files = repository.files(lease.snapshot);
          final cancel = RunCancellation();
          final entry = await files.stat(relative, cancel);
          if (entry.type != 'file') {
            throw const WorkspaceFailure('fileMissing', '远端文件不存在或不是普通文件');
          }
          if (entry.size > WorkspaceFiles.maxCopyBytes) {
            throw const OperationFailure('单次导出文件上限为 64 MiB');
          }
          temporary = await files.temporary();
          final local = p.join(temporary.path, p.basename(relative));
          await files.exportPath(relative, local, cancel);
          await _export(
            Attachment(
              id: generateId(),
              kind: AttachmentKind.artifact,
              name: p.basename(relative),
              mimeType: lookupMimeType(relative) ?? 'application/octet-stream',
              size: await File(local).length(),
              localPath: local,
              createdAt: DateTime.now(),
            ),
          );
          return true;
        } finally {
          try {
            await temporary?.delete(recursive: true);
          } finally {
            lease.close();
          }
        }
      }
      final file = await preview(
        id,
        relative,
        workingDirectory: workingDirectory,
      );
      await _export(file);
      return true;
    });
  }

  Future<void> exportProjectAttachment(String id, String attachmentId) async {
    await perform(() async {
      final projects = await ref.read(projectRepositoryProvider.future);
      final attachment = await projects.attachment(id, attachmentId);
      final repository = await ref.read(workspaceRepositoryProvider.future);
      final lease = await repository.acquire(id);
      Directory? temporary;
      try {
        temporary = await repository.files(lease.snapshot).temporary();
        final source = File(attachment.localPath);
        if (await source.length() > WorkspaceFiles.maxCopyBytes) {
          throw const OperationFailure('单次导出文件上限为 64 MiB');
        }
        final destination = p.join(temporary.path, p.basename(attachment.name));
        await source.copy(destination);
        await _export(attachment, localPath: destination);
        return true;
      } on FileSystemException {
        throw const OperationFailure('无法读取项目资料，请刷新后重试');
      } finally {
        try {
          await temporary?.delete(recursive: true);
        } finally {
          lease.close();
        }
      }
    });
  }

  Future<void> _export(Attachment file, {String? localPath}) async {
    if (file.size > WorkspaceFiles.maxCopyBytes) {
      throw const OperationFailure('单次导出文件上限为 64 MiB');
    }
    try {
      await ExecutionSetupApi().exportWorkspaceFile(
        localPath ?? file.localPath,
        file.name,
        file.mimeType,
      );
    } on PlatformException catch (error) {
      throw OperationFailure(
        error.code == 'exportFailed'
            ? '文件导出未完整保存，请检查目标位置后重试'
            : '无法导出文件，请检查工作区文件和目标授权',
      );
    }
  }
}
