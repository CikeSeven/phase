import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/error/failure.dart';
import '../execution/execution_api.g.dart';

/// 会话导出落盘适配层：将序列化后的会话内容写入用户可见的下载目录。
///
/// - 输入：导出文件名、MIME 类型与 UTF-8 文本内容。
/// - 输出：[SavedConversationExport]，返回实际文件路径与面向界面的展示路径。
/// - 副作用：Android 端在缓存目录创建临时文件、经 [ExecutionSetupApi.saveFileToDownloads]
///   写入系统公共 `Download` 目录并清理临时文件；非 Android 端直接写入指定下载目录。
class SavedConversationExport {
  const SavedConversationExport({required this.path, String? displayPath})
    : displayPath = displayPath ?? path;

  /// 导出文件的实际路径（Android 优先为系统下载目录的绝对路径，不可用时回退为相对路径或 URI）。
  final String path;

  /// 面向界面提示的简洁路径（Android 上为 `Download/<文件名>`）。
  final String displayPath;
}

/// 会话导出落盘接口。
abstract interface class ConversationExportStorage {
  Future<SavedConversationExport> save({
    required String fileName,
    required String mimeType,
    required String content,
  });
}

/// 写入指定本地目录（非 Android 平台默认路径与单元测试使用）。
class DirectoryExportStorage implements ConversationExportStorage {
  const DirectoryExportStorage(this.directory);

  final Directory directory;

  @override
  Future<SavedConversationExport> save({
    required String fileName,
    required String mimeType,
    required String content,
  }) async {
    await directory.create(recursive: true);
    final file = await _nextUniqueFile(directory, p.basename(fileName));
    await file.writeAsString(content, flush: true);
    return SavedConversationExport(path: file.path);
  }
}

/// Android 写入系统公共下载文件夹（`Download`）。
///
/// 先将内容落盘到应用缓存目录的临时文件，再由原生层按流写入 MediaStore / 公共 Download 目录，
/// 避免长会话正文直接跨 Pigeon Binder 触发事务大小限制。
class AndroidDownloadsExportStorage implements ConversationExportStorage {
  AndroidDownloadsExportStorage({
    ExecutionSetupApi? setupApi,
    Future<Directory> Function()? temporaryDirectoryProvider,
  }) : _setupApi = setupApi ?? ExecutionSetupApi(),
       _temporaryDirectoryProvider =
           temporaryDirectoryProvider ?? getTemporaryDirectory;

  final ExecutionSetupApi _setupApi;
  final Future<Directory> Function() _temporaryDirectoryProvider;

  @override
  Future<SavedConversationExport> save({
    required String fileName,
    required String mimeType,
    required String content,
  }) async {
    final safeName = p.basename(fileName);
    File? tempFile;
    try {
      final tempDir = await _temporaryDirectoryProvider();
      await tempDir.create(recursive: true);
      final ext = p.extension(safeName);
      final stamp = DateTime.now().microsecondsSinceEpoch;
      tempFile = File(p.join(tempDir.path, 'phase_export_$stamp$ext'));
      await tempFile.writeAsString(content, flush: true);
      final result = await _setupApi.saveFileToDownloads(
        tempFile.path,
        safeName,
        mimeType,
      );
      return _mapResult(result, safeName);
    } on Failure {
      rethrow;
    } on PlatformException catch (error) {
      final message = error.message?.trim();
      throw OperationFailure(
        message != null && message.isNotEmpty ? message : '导出到下载文件夹失败，请稍后重试',
      );
    } on FileSystemException {
      throw const OperationFailure('写入临时导出文件失败，请检查存储空间');
    } finally {
      if (tempFile != null) {
        try {
          if (await tempFile.exists()) await tempFile.delete();
        } on FileSystemException {
          // 缓存文件清理失败不影响已写入下载目录的结果。
        }
      }
    }
  }

  SavedConversationExport _mapResult(
    DownloadSaveResult result,
    String fallbackName,
  ) {
    switch (result.status) {
      case DownloadSaveStatus.saved:
        final displayName = result.displayName?.trim().isNotEmpty == true
            ? result.displayName!.trim()
            : fallbackName;
        final relativePath = result.relativePath?.trim().isNotEmpty == true
            ? result.relativePath!.trim()
            : 'Download/$displayName';
        final actualPath = result.filePath?.trim().isNotEmpty == true
            ? result.filePath!.trim()
            : (result.uri?.trim().isNotEmpty == true
                  ? result.uri!.trim()
                  : relativePath);
        return SavedConversationExport(
          path: actualPath,
          displayPath: relativePath,
        );
      case DownloadSaveStatus.permissionDenied:
        throw OperationFailure(
          result.message?.trim().isNotEmpty == true
              ? result.message!.trim()
              : '需要存储权限才能将文件导出到下载文件夹',
        );
      case DownloadSaveStatus.permissionPermanentlyDenied:
        throw ExecutionFailure(
          ExecutionFailureCode.permissionRequired,
          detail: result.message?.trim().isNotEmpty == true
              ? result.message!.trim()
              : '存储权限已关闭，请前往系统设置开启后再导出',
        );
      case DownloadSaveStatus.invalidFile:
        throw OperationFailure(
          result.message?.trim().isNotEmpty == true
              ? result.message!.trim()
              : '导出文件暂不可用，请重试',
        );
      case DownloadSaveStatus.failed:
        throw OperationFailure(
          result.message?.trim().isNotEmpty == true
              ? result.message!.trim()
              : '导出到下载文件夹失败，请检查存储空间后重试',
        );
    }
  }
}

Future<File> _nextUniqueFile(Directory directory, String safeName) async {
  var candidate = File(p.join(directory.path, safeName));
  if (!await candidate.exists()) return candidate;
  final ext = p.extension(safeName);
  final stem = ext.isEmpty
      ? safeName
      : safeName.substring(0, safeName.length - ext.length);
  for (var seq = 1; seq < 1000; seq += 1) {
    candidate = File(p.join(directory.path, '${stem}_$seq$ext'));
    if (!await candidate.exists()) return candidate;
  }
  final stamp = DateTime.now().microsecondsSinceEpoch;
  return File(p.join(directory.path, '${stem}_$stamp$ext'));
}
