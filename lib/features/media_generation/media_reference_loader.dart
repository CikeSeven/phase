import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../core/error/failure.dart';
import '../../core/media/attachment_image_processor.dart';
import '../../core/media/media_image_header.dart';
import '../../data/models/image_generation.dart';
import '../tools/tool.dart';

/// 从会话附件或工作区相对路径安全加载生图 / 生视频参考图。
///
/// - 优先匹配当前会话附件（ID 或文件名）；
/// - 其次经 [ToolContext.fileAccess] 读取工作区文件（遵循工作区安全边界）；
/// - 校验 PNG / JPEG / WebP / GIF 魔数：GIF 自动提取首帧转为 PNG 或 JPEG，
///   过大参考图自动压缩（蒙版图保留 PNG 不破坏透明通道）。
class MediaReferenceLoader {
  const MediaReferenceLoader._();

  static const int _maxRawBytes = 20 * 1024 * 1024;
  static const int _compressThresholdSingleBytes = 6 * 1024 * 1024;
  static const int _compressThresholdMediumBatchBytes =
      (5 * 1024 * 1024) ~/ 2; // 2.5 MiB
  static const int _compressThresholdLargeBatchBytes =
      (6 * 1024 * 1024) ~/ 5; // 1.2 MiB

  static int _compressThresholdForBatch(int batchCount) {
    if (batchCount <= 2) return _compressThresholdSingleBytes;
    if (batchCount <= 6) return _compressThresholdMediumBatchBytes;
    return _compressThresholdLargeBatchBytes;
  }

  static Future<MediaInputImage> load(
    String reference,
    ToolContext context,
    RunCancellation cancellation, {
    bool requirePng = false,
    int batchCount = 1,
  }) async {
    final trimmed = reference.trim();
    if (trimmed.isEmpty) {
      throw const OperationFailure('参考图路径或附件名不能为空');
    }

    Uint8List? rawBytes;
    String fileName = p.basename(trimmed);

    final attachment = context.attachmentBy(trimmed);
    if (attachment != null) {
      final file = File(attachment.localPath);
      if (!await file.exists()) {
        throw OperationFailure('参考图附件「${attachment.name}」已不存在');
      }
      final length = await file.length();
      if (length <= 0 || length > _maxRawBytes) {
        throw OperationFailure('参考图「${attachment.name}」为空或超过 20 MiB 上限');
      }
      rawBytes = await file.readAsBytes();
      fileName = attachment.name;
    } else if (context.fileAccess case final access?) {
      final int entrySize;
      try {
        final entry = await access.stat(trimmed, cancellation);
        if (entry.type != 'file') {
          throw _notFoundFailure(trimmed, context, hasWorkspace: true);
        }
        entrySize = entry.size;
      } on CancelledFailure {
        rethrow;
      } on Failure {
        throw _notFoundFailure(trimmed, context, hasWorkspace: true);
      }
      if (entrySize <= 0 || entrySize > _maxRawBytes) {
        throw OperationFailure('参考图「$trimmed」为空或超过 20 MiB 上限');
      }
      final temp = await access.temporary();
      try {
        final exported = File(p.join(temp.path, 'ref'));
        await access.exportPath(trimmed, exported.path, cancellation);
        cancellation.throwIfCancelled();
        if (await exported.length() > _maxRawBytes) {
          throw OperationFailure('参考图「$trimmed」超过 20 MiB 上限');
        }
        rawBytes = await exported.readAsBytes();
      } finally {
        try {
          await temp.delete(recursive: true);
        } on Object {
          // 忽略临时目录清理错误。
        }
      }
    } else {
      throw _notFoundFailure(trimmed, context, hasWorkspace: false);
    }

    cancellation.throwIfCancelled();
    final header = probeImageHeader(rawBytes);
    if (header == null ||
        !const {
          'image/png',
          'image/jpeg',
          'image/webp',
          'image/gif',
        }.contains(header.mimeType)) {
      throw OperationFailure('参考图「$fileName」须为有效的 PNG、JPEG、WebP 或 GIF 图片');
    }
    if (requirePng && header.mimeType != 'image/png') {
      throw OperationFailure('局部重绘蒙版「$fileName」须为带透明通道的 PNG 图片');
    }

    var finalBytes = rawBytes;
    var finalMime = header.mimeType;
    var width = header.width;
    var height = header.height;

    final isGif = finalMime == 'image/gif';
    final compressThreshold = _compressThresholdForBatch(batchCount);
    if (!requirePng && (isGif || finalBytes.length > compressThreshold)) {
      final processed = await AttachmentImageProcessor().process(
        finalBytes,
        finalMime,
        rasterizeGif: isGif,
      );
      cancellation.throwIfCancelled();
      finalBytes = Uint8List.fromList(processed.bytes);
      finalMime = processed.mimeType;
      final nextHeader = probeImageHeader(finalBytes);
      width = nextHeader?.width ?? width;
      height = nextHeader?.height ?? height;
    }

    final safeName = _ensureExtension(fileName, finalMime);
    return MediaInputImage(
      bytes: finalBytes,
      mimeType: finalMime,
      fileName: safeName,
      width: width,
      height: height,
    );
  }

  static OperationFailure _notFoundFailure(
    String reference,
    ToolContext context, {
    required bool hasWorkspace,
  }) {
    final images = [
      for (final attachment in context.attachments.reversed)
        if (attachment.isImage) '${attachment.name}（id: ${attachment.id}）',
    ];
    if (images.isNotEmpty) {
      final listed = images.take(8).join('、');
      final suffix = images.length > 8 ? ' 等共 ${images.length} 张' : '';
      return OperationFailure('找不到参考图「$reference」。当前会话可用图片附件：$listed$suffix');
    }
    if (hasWorkspace) {
      return OperationFailure('找不到参考图文件「$reference」');
    }
    return OperationFailure('未找到参考图「$reference」（请传入当前会话的图片附件 ID、附件名或工作区相对路径）');
  }

  static String _ensureExtension(String name, String mimeType) {
    final ext = switch (mimeType) {
      'image/png' => '.png',
      'image/webp' => '.webp',
      _ => '.jpg',
    };
    final clean = p.basename(name).trim();
    if (clean.isEmpty) return 'reference$ext';
    final currentExt = p.extension(clean).toLowerCase();
    final matchesMime = switch (mimeType) {
      'image/png' => currentExt == '.png',
      'image/webp' => currentExt == '.webp',
      'image/jpeg' => currentExt == '.jpg' || currentExt == '.jpeg',
      _ => false,
    };
    if (matchesMime) return clean;
    if (const {'.gif', '.png', '.jpg', '.jpeg', '.webp'}.contains(currentExt)) {
      final stem = p.basenameWithoutExtension(clean).trim();
      return '${stem.isEmpty ? 'reference' : stem}$ext';
    }
    return '$clean$ext';
  }
}
