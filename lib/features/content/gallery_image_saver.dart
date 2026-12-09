import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/error/failure.dart';
import '../../core/widgets/app_dialog.dart';
import '../../core/widgets/app_icon_badge.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../execution/execution_api.g.dart';

/// 图片保存到系统相册服务：统一封装本地文件、内存 PNG 与 SVG 矢量图光栅化写入，
/// 并处理 Android 运行时存储权限申请、临时拒绝重试与永久拒绝跳转系统设置。
///
/// - 输入：本地图片 [File]、图片字节 [Uint8List] 或 SVG 源码字符串，以及文件名与 MIME 类型。
/// - 输出：[GalleryImageSaveOutcome] 结构化保存结果（已保存 / 已取消 / 权限拒绝 / 永久拒绝 / 失败）。
/// - 副作用：Android 端通过 [ExecutionSetupApi.saveImageToGallery] 写入系统相册（`Pictures/Phase`），
///   必要时在缓存目录创建并自动清理临时导出文件；权限被拒时弹出巧月引导对话框。

const int _maxGalleryImageBytes = 64 * 1024 * 1024;

enum GalleryImageSaveStatus {
  saved,
  cancelled,
  permissionDenied,
  permissionPermanentlyDenied,
  failed,
}

@immutable
class GalleryImageSaveOutcome {
  const GalleryImageSaveOutcome({
    required this.status,
    this.displayName,
    this.message,
  });

  final GalleryImageSaveStatus status;
  final String? displayName;
  final String? message;

  bool get isSaved => status == GalleryImageSaveStatus.saved;
}

/// 平台相册保存适配器，供测试注入确定性权限与保存结果。
abstract interface class GalleryImageSaverPlatform {
  Future<GalleryImageSaveOutcome> saveFile({
    required File file,
    required String fileName,
    required String mimeType,
  });

  Future<GalleryImageSaveOutcome> saveBytes({
    required Uint8List bytes,
    required String fileName,
    required String mimeType,
  });

  Future<void> openPermissionSettings();
}

@visibleForTesting
GalleryImageSaverPlatform? debugGalleryImageSaverOverride;

class _DefaultGalleryImageSaverPlatform implements GalleryImageSaverPlatform {
  const _DefaultGalleryImageSaverPlatform();

  GalleryImageSaveOutcome _mapPigeonResult(GallerySaveResult result) =>
      switch (result.status) {
        GallerySaveStatus.saved => GalleryImageSaveOutcome(
          status: GalleryImageSaveStatus.saved,
          displayName: result.displayName,
        ),
        GallerySaveStatus.permissionDenied => GalleryImageSaveOutcome(
          status: GalleryImageSaveStatus.permissionDenied,
          message: result.message ?? '需要存储权限才能将图片保存到系统相册',
        ),
        GallerySaveStatus.permissionPermanentlyDenied =>
          GalleryImageSaveOutcome(
            status: GalleryImageSaveStatus.permissionPermanentlyDenied,
            message: result.message ?? '系统相册写入权限已关闭，请前往系统设置开启后重试',
          ),
        GallerySaveStatus.invalidImage => GalleryImageSaveOutcome(
          status: GalleryImageSaveStatus.failed,
          message: result.message ?? '图片文件暂不可用或超过 64 MiB 上限',
        ),
        GallerySaveStatus.failed => GalleryImageSaveOutcome(
          status: GalleryImageSaveStatus.failed,
          message: result.message ?? '保存到相册失败，请稍后重试',
        ),
      };

  @override
  Future<GalleryImageSaveOutcome> saveFile({
    required File file,
    required String fileName,
    required String mimeType,
  }) async {
    try {
      if (!await file.exists()) {
        return const GalleryImageSaveOutcome(
          status: GalleryImageSaveStatus.failed,
          message: '图片文件已不存在',
        );
      }
      final length = await file.length();
      if (length <= 0 || length > _maxGalleryImageBytes) {
        return const GalleryImageSaveOutcome(
          status: GalleryImageSaveStatus.failed,
          message: '图片文件为空或超过 64 MiB 上限',
        );
      }
      final safeName = p.basename(fileName);
      if (Platform.isAndroid) {
        final result = await ExecutionSetupApi().saveImageToGallery(
          file.path,
          safeName,
          mimeType,
        );
        return _mapPigeonResult(result);
      }
      final savedPath = await FilePicker.saveFile(
        fileName: safeName,
        mimeType: mimeType,
        bytes: await file.readAsBytes(),
      );
      if (savedPath == null) {
        return const GalleryImageSaveOutcome(
          status: GalleryImageSaveStatus.cancelled,
        );
      }
      return GalleryImageSaveOutcome(
        status: GalleryImageSaveStatus.saved,
        displayName: p.basename(savedPath.path),
      );
    } on PlatformException catch (error) {
      return GalleryImageSaveOutcome(
        status: GalleryImageSaveStatus.failed,
        message: error.message?.trim().isNotEmpty == true
            ? error.message
            : '保存到相册失败，请重试',
      );
    } on FileSystemException {
      return const GalleryImageSaveOutcome(
        status: GalleryImageSaveStatus.failed,
        message: '无法读取或写入图片文件',
      );
    }
  }

  @override
  Future<GalleryImageSaveOutcome> saveBytes({
    required Uint8List bytes,
    required String fileName,
    required String mimeType,
  }) async {
    if (bytes.isEmpty || bytes.length > _maxGalleryImageBytes) {
      return const GalleryImageSaveOutcome(
        status: GalleryImageSaveStatus.failed,
        message: '图片内容为空或超过 64 MiB 上限',
      );
    }
    final safeName = p.basename(fileName);
    if (!Platform.isAndroid) {
      try {
        final savedPath = await FilePicker.saveFile(
          fileName: safeName,
          mimeType: mimeType,
          bytes: bytes,
        );
        if (savedPath == null) {
          return const GalleryImageSaveOutcome(
            status: GalleryImageSaveStatus.cancelled,
          );
        }
        return GalleryImageSaveOutcome(
          status: GalleryImageSaveStatus.saved,
          displayName: p.basename(savedPath.path),
        );
      } on PlatformException {
        return const GalleryImageSaveOutcome(
          status: GalleryImageSaveStatus.failed,
          message: '保存图片失败，请重试',
        );
      }
    }

    File? tempFile;
    try {
      final tempDir = await getTemporaryDirectory();
      final ext = p.extension(safeName).isNotEmpty
          ? p.extension(safeName)
          : '.png';
      final stamp = DateTime.now().microsecondsSinceEpoch;
      tempFile = File(p.join(tempDir.path, 'phase_gallery_$stamp$ext'));
      await tempFile.writeAsBytes(bytes, flush: true);
      final result = await ExecutionSetupApi().saveImageToGallery(
        tempFile.path,
        safeName,
        mimeType,
      );
      return _mapPigeonResult(result);
    } on PlatformException catch (error) {
      return GalleryImageSaveOutcome(
        status: GalleryImageSaveStatus.failed,
        message: error.message?.trim().isNotEmpty == true
            ? error.message
            : '保存到相册失败，请重试',
      );
    } on FileSystemException {
      return const GalleryImageSaveOutcome(
        status: GalleryImageSaveStatus.failed,
        message: '写入临时导出图片失败，请检查存储空间',
      );
    } finally {
      if (tempFile != null) {
        try {
          if (await tempFile.exists()) await tempFile.delete();
        } on FileSystemException {
          // 缓存文件清理失败不影响已写入相册的结果。
        }
      }
    }
  }

  @override
  Future<void> openPermissionSettings() async {
    if (!Platform.isAndroid) return;
    await ExecutionSetupApi().openPermissionSettings(
      PermissionScreen.appSettings,
    );
  }
}

GalleryImageSaverPlatform get _platform =>
    debugGalleryImageSaverOverride ?? const _DefaultGalleryImageSaverPlatform();

/// 将 SVG 源码光栅化为带主题底色的高清 PNG 字节，供保存到系统相册。
Future<Uint8List> rasterizeSvgToPng(
  String source, {
  required Color backgroundColor,
  double maxEdge = 2400,
  double padding = 24,
}) async {
  PictureInfo? pictureInfo;
  ui.Picture? composed;
  ui.Image? image;
  try {
    pictureInfo = await vg.loadPicture(SvgStringLoader(source), null);
    final rawSize = pictureInfo.size;
    final srcW = rawSize.width.isFinite && rawSize.width > 1
        ? rawSize.width
        : 800.0;
    final srcH = rawSize.height.isFinite && rawSize.height > 1
        ? rawSize.height
        : 600.0;

    final longest = math.max(srcW, srcH);
    final targetScale = longest < 640
        ? (1600.0 / longest).clamp(2.0, 4.0)
        : (maxEdge / (longest + padding * 2)).clamp(1.0, 3.0);
    final outW = ((srcW + padding * 2) * targetScale).round().clamp(
      128,
      maxEdge.round(),
    );
    final outH = ((srcH + padding * 2) * targetScale).round().clamp(
      128,
      maxEdge.round(),
    );

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(
      recorder,
      Rect.fromLTWH(0, 0, outW.toDouble(), outH.toDouble()),
    );
    canvas.drawRect(
      Rect.fromLTWH(0, 0, outW.toDouble(), outH.toDouble()),
      Paint()..color = backgroundColor,
    );
    final drawScale = math.min(
      (outW - padding * 2 * targetScale) / srcW,
      (outH - padding * 2 * targetScale) / srcH,
    );
    final dx = (outW - srcW * drawScale) / 2;
    final dy = (outH - srcH * drawScale) / 2;
    canvas.save();
    canvas.translate(dx, dy);
    canvas.scale(drawScale, drawScale);
    canvas.drawPicture(pictureInfo.picture);
    canvas.restore();

    composed = recorder.endRecording();
    image = await composed.toImage(outW, outH);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) {
      throw const OperationFailure('SVG 导出 PNG 编码失败');
    }
    return data.buffer.asUint8List();
  } on Failure {
    rethrow;
  } catch (_) {
    throw const OperationFailure('SVG 渲染导出失败，请检查图形内容');
  } finally {
    image?.dispose();
    composed?.dispose();
    pictureInfo?.picture.dispose();
  }
}

/// 将本地图片文件保存到系统相册。
Future<GalleryImageSaveOutcome> saveFileToGallery({
  required File file,
  required String fileName,
  required String mimeType,
}) => _platform.saveFile(file: file, fileName: fileName, mimeType: mimeType);

/// 将内存图片字节保存到系统相册。
Future<GalleryImageSaveOutcome> saveBytesToGallery({
  required Uint8List bytes,
  required String fileName,
  String mimeType = 'image/png',
}) => _platform.saveBytes(bytes: bytes, fileName: fileName, mimeType: mimeType);

/// 统一执行「保存到相册 + 权限提示 / 跳转设置 + 结果反馈」交互闭环。
///
/// 返回 `true` 表示已成功写入相册。
Future<bool> saveImageToGalleryWithFeedback(
  BuildContext context, {
  required Future<GalleryImageSaveOutcome> Function() save,
}) async {
  Future<GalleryImageSaveOutcome> execute() async {
    try {
      return await save();
    } on Failure catch (error) {
      return GalleryImageSaveOutcome(
        status: GalleryImageSaveStatus.failed,
        message: error.userMessage,
      );
    } catch (_) {
      return const GalleryImageSaveOutcome(
        status: GalleryImageSaveStatus.failed,
        message: '保存到相册失败，请稍后重试',
      );
    }
  }

  var outcome = await execute();
  if (!context.mounted) return outcome.isSaved;

  if (outcome.status == GalleryImageSaveStatus.permissionDenied) {
    final retry = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AppDialog(
        icon: LucideIcons.shieldAlert,
        tone: AppTone.gold,
        title: '需要存储权限',
        description: outcome.message ?? '保存图片到系统相册需要存储写入权限，请授权后继续保存。',
        content: const SizedBox.shrink(),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('重新授权'),
          ),
        ],
      ),
    );
    if (retry != true || !context.mounted) return false;
    outcome = await execute();
    if (!context.mounted) return outcome.isSaved;
  }

  switch (outcome.status) {
    case GalleryImageSaveStatus.saved:
      _showGallerySnackBar(context, '已保存到相册');
      return true;
    case GalleryImageSaveStatus.cancelled:
      return false;
    case GalleryImageSaveStatus.permissionDenied:
      _showGallerySnackBar(context, outcome.message ?? '未获得存储权限，未保存图片');
      return false;
    case GalleryImageSaveStatus.permissionPermanentlyDenied:
      final openSettings = await showAppDialog<bool>(
        context: context,
        builder: (dialogContext) => AppDialog(
          icon: LucideIcons.shieldAlert,
          tone: AppTone.gold,
          title: '相册权限未开启',
          description: outcome.message ?? '存储或照片写入权限已被系统关闭，请前往系统设置开启后再保存图片。',
          content: const SizedBox.shrink(),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('暂不设置'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('前往设置'),
            ),
          ],
        ),
      );
      if (openSettings == true && context.mounted) {
        try {
          await _platform.openPermissionSettings();
        } on PlatformException {
          if (context.mounted) {
            _showGallerySnackBar(context, '无法打开系统设置，请手动前往应用权限中开启');
          }
        }
      }
      return false;
    case GalleryImageSaveStatus.failed:
      _showGallerySnackBar(context, outcome.message ?? '保存到相册失败，请稍后重试');
      return false;
  }
}

void _showGallerySnackBar(BuildContext context, String message) {
  ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(buildAppSnackBar(content: Text(message)));
}
