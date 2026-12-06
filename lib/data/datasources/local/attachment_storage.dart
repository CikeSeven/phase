import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/error/failure.dart';
import '../../../core/utils/id.dart';
import '../../../features/execution/channel_driver.dart';
import '../../models/attachment.dart';

part 'attachment_storage.g.dart';

/// 附件存储：图片及应用内私有副本保存在 `attachments/`，跨端可读的文件/视频副本保存在
/// 应用共享交换目录 `shared/attachments/`；外部用户目录的引用绝不随会话删除。
class AttachmentStorage {
  AttachmentStorage(this.root, {this.sharedAttachmentsRoot});

  /// 附件根目录；测试注入临时目录。
  final Directory root;

  /// 免权限跨端共享交换附件目录（Android 下位于 `Android/data/<pkg>/files/shared/attachments`）。
  final Directory? sharedAttachmentsRoot;

  static Future<AttachmentStorage> create({
    String? sharedExchangeDirectory,
  }) async {
    final documents = await getApplicationDocumentsDirectory();
    final shared =
        sharedExchangeDirectory != null && sharedExchangeDirectory.isNotEmpty
        ? Directory(p.join(sharedExchangeDirectory, 'attachments'))
        : null;
    return AttachmentStorage(
      Directory(p.join(documents.path, 'attachments')),
      sharedAttachmentsRoot: shared,
    );
  }

  bool isManagedPath(String filePath) {
    final normalized = p.normalize(p.absolute(filePath));
    final privateRoot = p.normalize(p.absolute(root.path));
    if (p.isWithin(privateRoot, normalized)) return true;
    final shared = sharedAttachmentsRoot;
    if (shared != null) {
      final sharedRoot = p.normalize(p.absolute(shared.path));
      if (p.isWithin(sharedRoot, normalized)) return true;
    }
    return false;
  }

  /// 写入附件并返回元数据；文件名用生成的 id + 扩展名，与原始文件名解耦。
  ///
  /// 落盘时还不知道所属会话（会话在发送时创建），会话归属由会话侧认领。
  Future<Attachment> save({
    required String name,
    required String mimeType,
    required AttachmentKind kind,
    required List<int> bytes,
    int? width,
    int? height,
  }) async {
    await root.create(recursive: true);
    final id = generateId();
    final extension = p.extension(name);
    final file = File(p.join(root.path, '$id$extension'));
    await file.writeAsBytes(bytes);
    return Attachment(
      id: id,
      kind: kind,
      name: name,
      mimeType: mimeType,
      size: bytes.length,
      localPath: file.path,
      width: width,
      height: height,
      createdAt: DateTime.now(),
    );
  }

  /// 仅登记指向已有真实路径的文件引用，不复制文件内容。
  Attachment savePathReference({
    required String name,
    required String mimeType,
    required AttachmentKind kind,
    required String path,
    required int size,
    int? width,
    int? height,
  }) {
    return Attachment(
      id: generateId(),
      kind: kind,
      name: name,
      mimeType: mimeType,
      size: size,
      localPath: path,
      width: width,
      height: height,
      createdAt: DateTime.now(),
    );
  }

  /// 流式复制任意大小文件到托管目录（优先跨端共享交换目录，避免大文件占内存）。
  Future<Attachment> importStreamFile({
    required String sourcePath,
    required String name,
    required String mimeType,
    required AttachmentKind kind,
    bool preferShared = true,
  }) async {
    final id = generateId();
    final baseDir = preferShared && sharedAttachmentsRoot != null
        ? Directory(p.join(sharedAttachmentsRoot!.path, id))
        : root;
    await baseDir.create(recursive: true);
    final safeName = _sanitizeFileName(name);
    final targetPath = preferShared && sharedAttachmentsRoot != null
        ? p.join(baseDir.path, safeName)
        : p.join(baseDir.path, '$id${p.extension(safeName)}');
    final source = File(sourcePath);
    final target = File(targetPath);
    final sink = target.openWrite();
    var totalBytes = 0;
    try {
      await for (final chunk in source.openRead()) {
        totalBytes += chunk.length;
        sink.add(chunk);
      }
      await sink.flush();
      await sink.close();
    } catch (_) {
      await sink.close();
      await deletePaths([targetPath]);
      rethrow;
    }
    return Attachment(
      id: id,
      kind: kind,
      name: name,
      mimeType: mimeType,
      size: totalBytes,
      localPath: target.path,
      createdAt: DateTime.now(),
    );
  }

  static String _sanitizeFileName(String name) {
    final base = p.basename(name).trim();
    if (base.isEmpty || base == '.' || base == '..') return 'file';
    return base.replaceAll(RegExp(r'[/\\\x00]'), '_');
  }

  /// 保存文档的抽取文本，返回文本文件路径。
  ///
  /// 抽取结果与原始文件分开保存：请求用文本，查看用原文件。
  Future<String> saveExtractedText(String attachmentId, String text) async {
    await root.create(recursive: true);
    final file = File(p.join(root.path, '$attachmentId.extracted.txt'));
    await file.writeAsString(text);
    return file.path;
  }

  /// 把附件及其抽取文本复制到新 id，保证不同会话互不删除文件。
  /// 外部路径引用只复制元数据引用，不复制原文件。
  Future<Attachment> copy(
    Attachment source, {
    required String conversationId,
    required String id,
  }) async {
    if (!isManagedPath(source.localPath)) {
      return source.copyTo(
        conversationId: conversationId,
        id: id,
        localPath: source.localPath,
        extractedTextPath: null,
      );
    }
    final inShared =
        sharedAttachmentsRoot != null &&
        p.isWithin(
          p.normalize(p.absolute(sharedAttachmentsRoot!.path)),
          p.normalize(p.absolute(source.localPath)),
        );
    final String copiedPath;
    if (inShared) {
      final dir = Directory(p.join(sharedAttachmentsRoot!.path, id));
      await dir.create(recursive: true);
      copiedPath = p.join(dir.path, _sanitizeFileName(source.name));
    } else {
      await root.create(recursive: true);
      final extension = p.extension(source.localPath);
      copiedPath = p.join(root.path, '$id$extension');
    }
    final extractedPath = source.extractedTextPath;
    final copiedTextPath = extractedPath == null
        ? null
        : p.join(root.path, '$id.extracted.txt');
    try {
      await File(source.localPath).copy(copiedPath);
      if (extractedPath != null) {
        await File(extractedPath).copy(copiedTextPath!);
      }
      return source.copyTo(
        conversationId: conversationId,
        id: id,
        localPath: copiedPath,
        extractedTextPath: copiedTextPath,
      );
    } catch (_) {
      await deletePaths([copiedPath, ?copiedTextPath]);
      rethrow;
    }
  }

  /// 会话删除包含未登记的中间产物；仅清理应用托管副本，绝不删除外部用户文件。
  Future<void> deleteConversationFiles(
    String conversationId,
    Iterable<String> paths,
  ) async {
    try {
      for (final path in paths.toSet()) {
        if (!isManagedPath(path)) continue;
        final file = File(path);
        if (await file.exists()) await file.delete();
        await _pruneEmptySharedParent(file.parent);
      }
      final artifacts = Directory(
        p.join(root.path, 'artifacts', conversationId),
      );
      if (await artifacts.exists()) await artifacts.delete(recursive: true);
    } on FileSystemException {
      throw const OperationFailure('会话附件或产物清理失败，请重试删除会话');
    }
  }

  /// 删除应用托管的附件文件；外部路径与已不存在文件跳过。
  Future<void> deletePaths(Iterable<String> paths) async {
    for (final path in paths) {
      if (!isManagedPath(path)) continue;
      try {
        final file = File(path);
        await file.delete();
        await _pruneEmptySharedParent(file.parent);
      } on FileSystemException {
        // 文件可能已被删或从未写入成功，忽略。
      }
    }
  }

  Future<void> _pruneEmptySharedParent(Directory parent) async {
    final shared = sharedAttachmentsRoot;
    if (shared == null) return;
    final sharedPath = p.normalize(p.absolute(shared.path));
    final parentPath = p.normalize(p.absolute(parent.path));
    if (!p.isWithin(sharedPath, parentPath)) return;
    try {
      if (await parent.exists() && await parent.list().isEmpty) {
        await parent.delete();
      }
    } on FileSystemException {
      // 忽略空目录清理竞态。
    }
  }
}

@Riverpod(keepAlive: true)
Future<AttachmentStorage> attachmentStorage(Ref ref) async {
  String? sharedExchange;
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    try {
      final caps = await ref.read(channelDriverProvider).queryCapabilities();
      sharedExchange = caps.sharedExchangeDirectory;
    } on Object {
      // 平台能力暂不可用时仅使用应用私有目录。
    }
  }
  return AttachmentStorage.create(sharedExchangeDirectory: sharedExchange);
}
