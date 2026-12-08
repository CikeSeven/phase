import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:path/path.dart' as p;

import '../../../core/error/failure.dart';
import '../../../core/utils/id.dart';
import '../../../data/models/ssh_profile.dart';
import '../../tools/file_text.dart';
import '../../tools/tool.dart';
import '../workspace_file_access.dart';
import 'ssh_connection_manager.dart';

/// 基于 SFTPv3 的远端工作区文件访问实现，复用全部文件工具与工作台「文件」标签页能力。
class SshWorkspaceFileAccess extends WorkspaceFileAccess {
  SshWorkspaceFileAccess(
    super.binding,
    super.staging, {
    required this.sshManager,
    this.environmentPaths = false,
  }) : assert(binding.sshProfile != null);

  final SshConnectionManager sshManager;
  final bool environmentPaths;

  SshProfile get _profile => binding.sshProfile!;

  @override
  WorkspaceFileAccess forTools() => SshWorkspaceFileAccess(
    binding,
    staging,
    sshManager: sshManager,
    environmentPaths: true,
  );

  String _resolveRemotePath(String path) {
    final trimmed = path.trim();
    if (trimmed.contains('\u0000')) {
      throw const WorkspaceFailure('invalidPath', '路径包含非法字符');
    }
    final root = binding.executionRoot;
    if (trimmed.isEmpty || trimmed == '.') return root;

    if (environmentPaths) {
      if (trimmed.startsWith('/')) {
        return p.posix.normalize(trimmed);
      }
      if (trimmed == '~') return _profile.normalizedRemoteRoot;
      if (trimmed.startsWith('~/')) {
        return p.posix.normalize(
          p.posix.join(_profile.normalizedRemoteRoot, trimmed.substring(2)),
        );
      }
      return p.posix.normalize(p.posix.join(root, trimmed));
    }

    if (trimmed.startsWith('/')) {
      final normalized = p.posix.normalize(trimmed);
      if (normalized == root || p.posix.isWithin(root, normalized)) {
        return normalized;
      }
      throw const WorkspaceFailure('pathOutOfBounds', '路径超出当前远程工作区范围');
    }
    final joined = p.posix.normalize(p.posix.join(root, trimmed));
    if (joined != root && !p.posix.isWithin(root, joined)) {
      throw const WorkspaceFailure('pathOutOfBounds', '路径超出当前远程工作区范围');
    }
    return joined;
  }

  Future<SftpClient> _sftp() => sshManager.openSftp(_profile);

  /// 非环境路径模式下，通过远端 `realpath` 校验符号链接解析后仍位于当前工作区根目录内。
  Future<void> _verifyRemoteContainment(
    SftpClient sftp,
    String remote, {
    bool allowMissing = false,
    bool checkParent = false,
  }) async {
    if (environmentPaths) return;
    final String canonicalRoot;
    try {
      canonicalRoot = p.posix.normalize(
        await sftp.absolute(binding.executionRoot),
      );
    } on SftpStatusError catch (error) {
      if (allowMissing && error.code == SftpStatusCode.noSuchFile) return;
      rethrow;
    }
    final target = checkParent ? p.posix.dirname(remote) : remote;
    try {
      final resolved = p.posix.normalize(await sftp.absolute(target));
      if (resolved != canonicalRoot &&
          !p.posix.isWithin(canonicalRoot, resolved)) {
        throw const WorkspaceFailure('pathOutOfBounds', '符号链接指向超出当前远程工作区范围');
      }
    } on SftpStatusError catch (error) {
      if (allowMissing && error.code == SftpStatusCode.noSuchFile) return;
      rethrow;
    }
  }

  Future<String> _remoteSha256(
    SftpClient sftp,
    String remotePath,
    RunCancellation cancellation,
  ) async {
    final file = await sftp.open(remotePath, mode: SftpFileOpenMode.read);
    try {
      Digest? result;
      final out = _SingleValueSink<Digest>((value) => result = value);
      final hashSink = sha256.startChunkedConversion(out);
      await for (final chunk in file.read()) {
        cancellation.throwIfCancelled();
        hashSink.add(chunk);
      }
      hashSink.close();
      return result!.toString();
    } finally {
      await file.close();
    }
  }

  @override
  Future<WorkspaceEntry> stat(
    String path,
    RunCancellation cancellation, {
    bool withDigest = false,
  }) async {
    cancellation.throwIfCancelled();
    final remote = _resolveRemotePath(path);
    final sftp = await _sftp();
    try {
      await _verifyRemoteContainment(sftp, remote, allowMissing: true);
      final attrs = await sftp.stat(remote);
      final type = attrs.isDirectory
          ? 'directory'
          : attrs.isFile
          ? 'file'
          : attrs.isSymbolicLink
          ? 'link'
          : 'file';
      final size = attrs.size ?? 0;
      String? digest;
      if (withDigest && type == 'file' && size <= 64 * 1024 * 1024) {
        digest = await _remoteSha256(sftp, remote, cancellation);
      }
      return WorkspaceEntry(path, type, size, digest: digest);
    } on SftpStatusError catch (error) {
      if (error.code == SftpStatusCode.noSuchFile) {
        return WorkspaceEntry(path, 'missing', 0);
      }
      throw WorkspaceFailure('sftpStatFailed', '读取远端文件状态失败：${error.message}');
    }
  }

  @override
  Future<List<WorkspaceEntry>> list(
    String path,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    final remote = _resolveRemotePath(path);
    final sftp = await _sftp();
    try {
      await _verifyRemoteContainment(sftp, remote);
      final items = await sftp.listdir(remote);
      final result = <WorkspaceEntry>[];
      for (final item in items) {
        cancellation.throwIfCancelled();
        if (item.filename == '.' || item.filename == '..') continue;
        final childPath = path == '.' || path.isEmpty
            ? item.filename
            : p.posix.normalize(p.posix.join(path, item.filename));
        final attrs = item.attr;
        final type = attrs.isDirectory
            ? 'directory'
            : attrs.isSymbolicLink
            ? 'link'
            : 'file';
        result.add(WorkspaceEntry(childPath, type, attrs.size ?? 0));
      }
      result.sort((a, b) => a.path.compareTo(b.path));
      return result;
    } on SftpStatusError catch (error) {
      if (error.code == SftpStatusCode.noSuchFile) {
        throw const FileToolException('fileNotFound', '远端目录不存在');
      }
      throw WorkspaceFailure('sftpListFailed', '列出远端目录失败：${error.message}');
    }
  }

  @override
  Future<FileTextPage> readPage(
    String path,
    Map<String, dynamic> arguments,
    RunCancellation cancellation,
  ) async {
    final temp = await temporary();
    try {
      final local = File(p.join(temp.path, 'content'));
      await exportPath(path, local.path, cancellation);
      return await readFilePage(local, arguments, cancellation);
    } finally {
      await temp.delete(recursive: true);
    }
  }

  @override
  Future<Uint8List> readPrefix(
    String path,
    int byteCount,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    final remote = _resolveRemotePath(path);
    final sftp = await _sftp();
    try {
      await _verifyRemoteContainment(sftp, remote);
      final file = await sftp.open(remote, mode: SftpFileOpenMode.read);
      try {
        cancellation.throwIfCancelled();
        return await file.readBytes(length: byteCount);
      } finally {
        await file.close();
      }
    } on SftpStatusError catch (error) {
      if (error.code == SftpStatusCode.noSuchFile) {
        throw const FileToolException('fileNotFound', '远端文件不存在');
      }
      throw WorkspaceFailure('sftpReadFailed', '读取远端文件失败：${error.message}');
    }
  }

  Future<void> _ensureRemoteDirectory(SftpClient sftp, String remoteDir) async {
    final normalized = p.posix.normalize(remoteDir);
    if (normalized == '/' || normalized == '.') return;
    try {
      final attrs = await sftp.stat(normalized);
      if (attrs.isDirectory) return;
      throw const WorkspaceFailure('notDirectory', '远端目标父路径不是目录');
    } on SftpStatusError catch (error) {
      if (error.code != SftpStatusCode.noSuchFile) rethrow;
    }
    final parent = p.posix.dirname(normalized);
    if (parent != normalized) {
      await _ensureRemoteDirectory(sftp, parent);
    }
    try {
      await sftp.mkdir(normalized);
    } on SftpStatusError catch (error) {
      // 并发创建时目标目录可能已存在，再 stat 校验一次。
      if (error.code != SftpStatusCode.failure) rethrow;
      final attrs = await sftp.stat(normalized);
      if (!attrs.isDirectory) rethrow;
    }
  }

  @override
  Future<void> ensure(RunCancellation cancellation) async {
    cancellation.throwIfCancelled();
    final sftp = await _sftp();
    await _ensureRemoteDirectory(sftp, binding.executionRoot);
  }

  @override
  Future<void> exportPath(
    String path,
    String localPath,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    final remote = _resolveRemotePath(path);
    final sftp = await _sftp();
    final destination = File(localPath);
    await destination.parent.create(recursive: true);
    try {
      await _verifyRemoteContainment(sftp, remote);
      final remoteFile = await sftp.open(remote, mode: SftpFileOpenMode.read);
      final sink = destination.openWrite();
      try {
        await for (final chunk in remoteFile.read()) {
          cancellation.throwIfCancelled();
          sink.add(chunk);
        }
        await sink.flush();
      } finally {
        await sink.close();
        await remoteFile.close();
      }
    } on SftpStatusError catch (error) {
      if (error.code == SftpStatusCode.noSuchFile) {
        throw const FileToolException('fileNotFound', '远端文件不存在');
      }
      throw WorkspaceFailure('sftpDownloadFailed', '下载远端文件失败：${error.message}');
    }
  }

  @override
  Future<void> importPath(
    String path,
    String localPath,
    RunCancellation cancellation, {
    String? expectedDigest,
  }) async {
    cancellation.throwIfCancelled();
    final remote = _resolveRemotePath(path);
    final sftp = await _sftp();
    if (expectedDigest != null) {
      final current = await stat(path, cancellation, withDigest: true);
      if (current.type != 'file' || current.digest != expectedDigest) {
        throw const FileToolException(
          'fileChanged',
          '远端文件在编辑期间已发生变化，请重新读取后再修改',
        );
      }
    }
    final parent = p.posix.dirname(remote);
    await _ensureRemoteDirectory(sftp, parent);
    await _verifyRemoteContainment(sftp, remote, checkParent: true);
    await _verifyRemoteContainment(sftp, remote, allowMissing: true);

    final bytes = await File(localPath).readAsBytes();
    cancellation.throwIfCancelled();

    final tempRemote = p.posix.join(parent, '.phase_tmp_${generateId()}');
    var uploadedTemp = false;
    try {
      final file = await sftp.open(
        tempRemote,
        mode:
            SftpFileOpenMode.create |
            SftpFileOpenMode.truncate |
            SftpFileOpenMode.write,
      );
      try {
        if (bytes.isNotEmpty) {
          await file.writeBytes(bytes);
        }
      } finally {
        await file.close();
      }
      uploadedTemp = true;
      cancellation.throwIfCancelled();
      await sftp.rename(tempRemote, remote);
      uploadedTemp = false;
    } on SftpStatusError catch (error) {
      final renameFailed = uploadedTemp;
      if (uploadedTemp) {
        uploadedTemp = false;
        try {
          await sftp.remove(tempRemote);
        } on Object {
          // 清理临时上传文件失败不影响主错误返回。
        }
      }
      // 仅当临时文件已完整上传且服务器不支持覆写 rename 时，回落直写目标文件。
      if (renameFailed &&
          (error.code == SftpStatusCode.failure ||
              error.code == SftpStatusCode.opUnsupported)) {
        try {
          final direct = await sftp.open(
            remote,
            mode:
                SftpFileOpenMode.create |
                SftpFileOpenMode.truncate |
                SftpFileOpenMode.write,
          );
          try {
            if (bytes.isNotEmpty) {
              await direct.writeBytes(bytes);
            }
          } finally {
            await direct.close();
          }
          return;
        } on SftpStatusError catch (directError) {
          throw WorkspaceFailure(
            'sftpUploadFailed',
            '写入远端文件失败：${directError.message}',
          );
        }
      }
      throw WorkspaceFailure('sftpUploadFailed', '写入远端文件失败：${error.message}');
    } catch (_) {
      if (uploadedTemp) {
        try {
          await sftp.remove(tempRemote);
        } on Object {
          // 清理临时上传文件失败不影响主异常重新抛出。
        }
      }
      rethrow;
    }
  }

  @override
  Future<void> deleteRoot(RunCancellation cancellation) async {
    // 远程 SSH 工作区不随本地会话清理删除远端目录，防止误删服务器文件。
  }
}

class _SingleValueSink<T> implements Sink<T> {
  _SingleValueSink(this._onValue);
  final void Function(T value) _onValue;

  @override
  void add(T data) => _onValue(data);

  @override
  void close() {}
}
