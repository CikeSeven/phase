import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/error/failure.dart';
import '../../../data/datasources/local/attachment_storage.dart';
import '../../../data/models/attachment.dart';
import '../execution/execution_api.g.dart';
import 'attachment_processor.dart';
import 'document_extractor.dart';

part 'attachment_picker.g.dart';

/// 保留旧常量以兼容引用；文件选择器现支持所有格式且仅传递路径。
const textFileExtensions = {
  'txt',
  'md',
  'markdown',
  'json',
  'jsonl',
  'csv',
  'log',
  'yaml',
  'yml',
  'xml',
  'html',
  'htm',
  'py',
  'dart',
  'js',
  'ts',
  'java',
  'kt',
  'kts',
  'c',
  'h',
  'cpp',
  'cc',
  'rs',
  'go',
  'sh',
  'sql',
  'toml',
  'ini',
  'env',
};

const maxTextFileBytes = 1024 * 1024;
const documentFileExtensions = {'pdf', 'docx'};
const maxDocumentBytes = 20 * 1024 * 1024;

/// 附件选择入口抽象：测试可注入假实现返回预制文件。
abstract class AttachmentPicker {
  /// 相册多选媒体（包含图片与视频）。
  Future<List<Attachment>> pickImages();

  /// 拍照。
  Future<Attachment?> pickCameraImage();

  /// 选择任意格式文件（仅传递文件路径，不抽取或内联内容）。
  Future<List<Attachment>> pickFiles();
}

/// 平台实现：image_picker（拍照 / 相册图片与视频）+ file_picker（任意格式路径引用）。
class PlatformAttachmentPicker implements AttachmentPicker {
  PlatformAttachmentPicker(
    this._storage,
    this._processor, {
    this.extractor = const DocumentExtractor(),
    ExecutionSetupApi? setupApi,
  }) : _setupApi = setupApi ?? ExecutionSetupApi();

  final AttachmentStorage _storage;
  final AttachmentImageProcessor _processor;
  final DocumentExtractor extractor;
  final ExecutionSetupApi _setupApi;
  final _imagePicker = ImagePicker();

  @override
  Future<List<Attachment>> pickImages() async {
    final List<XFile> picked;
    try {
      picked = await _imagePicker.pickMultipleMedia();
    } on PlatformException catch (error) {
      throw OperationFailure(_pickerErrorMessage(error, fallback: '无法选择图片或视频'));
    }
    final results = <Attachment>[];
    for (final file in picked) {
      final mime =
          file.mimeType ??
          lookupMimeType(file.path) ??
          lookupMimeType(file.name) ??
          '';
      if (mime.startsWith('video/')) {
        results.add(await _saveVideo(file, mime));
      } else {
        results.add(await _saveImage(file));
      }
    }
    return results;
  }

  @override
  Future<Attachment?> pickCameraImage() async {
    final XFile? picked;
    try {
      picked = await _imagePicker.pickImage(source: ImageSource.camera);
    } on PlatformException catch (error) {
      throw OperationFailure(_pickerErrorMessage(error, fallback: '无法打开相机拍照'));
    }
    return picked == null ? null : await _saveImage(picked);
  }

  Future<Attachment> _saveImage(XFile file) async {
    final Uint8List bytes;
    try {
      bytes = await file.readAsBytes();
    } on FileSystemException {
      throw OperationFailure('无法读取所选图片：${file.name}');
    }
    final mime =
        file.mimeType ??
        lookupMimeType(file.name, headerBytes: bytes) ??
        'image/jpeg';
    final processed = await _processor.process(bytes, mime);
    return _storage.save(
      name: _normalizeImageFileName(file.name, processed.mimeType),
      mimeType: processed.mimeType,
      kind: AttachmentKind.image,
      bytes: processed.bytes,
    );
  }

  static String _pickerErrorMessage(
    PlatformException error, {
    required String fallback,
  }) {
    return switch (error.code) {
      'camera_access_denied' => '未获得相机权限，请在系统设置中开启后重试',
      'photo_access_denied' => '未获得相册权限，请在系统设置中开启后重试',
      'already_active' => '选择器正在打开，请稍候',
      _ => error.message?.trim().isNotEmpty == true ? error.message! : fallback,
    };
  }

  static String _normalizeImageFileName(String name, String mimeType) {
    final base = p.basename(name).trim();
    final safeBase = base.isEmpty || base == '.' || base == '..'
        ? 'image'
        : base;
    final ext = p.extension(safeBase).toLowerCase();
    final stem = safeBase.substring(0, safeBase.length - ext.length);
    final safeStem = stem.isEmpty ? 'image' : stem;
    return switch (mimeType) {
      'image/jpeg' =>
        ext == '.jpg' || ext == '.jpeg' ? safeBase : '$safeStem.jpg',
      'image/png' => ext == '.png' ? safeBase : '$safeStem.png',
      'image/gif' => ext == '.gif' ? safeBase : '$safeStem.gif',
      _ => safeBase,
    };
  }

  Future<Attachment> _saveVideo(XFile file, String mime) async {
    final resolved = await _resolveSharedPath(file.path);
    if (resolved != null) {
      final size = await File(resolved).length();
      return _storage.savePathReference(
        name: file.name,
        mimeType: mime,
        kind: AttachmentKind.video,
        path: resolved,
        size: size,
      );
    }
    return _storage.importStreamFile(
      sourcePath: file.path,
      name: file.name,
      mimeType: mime,
      kind: AttachmentKind.video,
      preferShared: true,
    );
  }

  @override
  Future<List<Attachment>> pickFiles() async {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      try {
        final picked = await _setupApi.pickSharedFiles();
        return [
          for (final item in picked)
            _storage.savePathReference(
              name: item.name,
              mimeType: item.mimeType,
              kind: AttachmentKind.file,
              path: item.path,
              size: item.size,
            ),
        ];
      } on PlatformException catch (error) {
        throw OperationFailure(error.message ?? '无法选择文件');
      }
    }
    final files = await FilePicker.pickFiles(type: FileType.any);
    final attachments = <Attachment>[];
    for (final file in files) {
      final mime =
          lookupMimeType(file.name) ??
          (file.path == null ? null : lookupMimeType(file.path!)) ??
          'application/octet-stream';
      final resolved = await _resolveSharedPath(
        file.path ?? file.uri.toString(),
      );
      if (resolved != null) {
        final size = await File(resolved).length();
        attachments.add(
          _storage.savePathReference(
            name: file.name,
            mimeType: mime,
            kind: AttachmentKind.file,
            path: resolved,
            size: size,
          ),
        );
        continue;
      }

      final path = file.path;
      if (path == null) {
        throw OperationFailure('无法读取所选文件：${file.name}');
      }
      attachments.add(
        await _storage.importStreamFile(
          sourcePath: path,
          name: file.name,
          mimeType: mime,
          kind: AttachmentKind.file,
          preferShared: true,
        ),
      );
    }
    return attachments;
  }

  Future<String?> _resolveSharedPath(String uriOrPath) async {
    if (uriOrPath.isEmpty) return null;
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      try {
        return await _setupApi.resolveSharedFilePath(uriOrPath);
      } on Object {
        return null;
      }
    }
    if (uriOrPath.startsWith('/')) {
      final f = File(uriOrPath);
      if (await f.exists()) return f.path;
    }
    return null;
  }
}

/// 附件选择器；依赖附件存储的异步初始化。
@Riverpod(keepAlive: true, dependencies: [attachmentStorage])
Future<AttachmentPicker> attachmentPicker(Ref ref) async {
  final storage = await ref.watch(attachmentStorageProvider.future);
  return PlatformAttachmentPicker(storage, AttachmentImageProcessor());
}
