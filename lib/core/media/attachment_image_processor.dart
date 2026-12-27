import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:image/image.dart' as img;

import '../error/failure.dart';

/// 发送前的图片处理：限尺寸、限 base64 体积（压在 Anthropic 5MB 之下）、
/// 超大时转 JPEG。GIF 原样保留（重编码会丢动画），超限报错。
///
/// 优先使用 Flutter 原生图像解码器（Skia / Android ImageDecoder），以兼容
/// Android/小米截图带尾随重启标记（RST）的 JPEG、Ultra HDR 多帧 JPEG 及
/// HEIC/AVIF 等相册常见格式，并在解码阶段按目标尺寸缩放以降低大图内存峰值；
/// 原生解码失败时再回退到纯 Dart `image` 包。
class AttachmentImageProcessor {
  /// 最长边（px）。
  static const maxDimension = 2000;

  /// base64 编码后的体积上限。
  static const maxBase64Bytes = 4.5 * 1024 * 1024;

  /// 处理图片字节，返回（处理后的字节, mimeType）。
  ///
  /// 默认保留 GIF 动图；当 [rasterizeGif] 为 `true`（如生图 / 生视频参考图）时，
  /// 提取 GIF 首帧并按是否含透明像素转码为静态 PNG 或 JPEG。
  Future<({List<int> bytes, String mimeType})> process(
    List<int> bytes,
    String mimeType, {
    bool rasterizeGif = false,
  }) async {
    if (mimeType == 'image/gif' && !rasterizeGif) {
      if (bytes.length * 4 / 3 > maxBase64Bytes) {
        throw const OperationFailure('GIF 图片过大，无法发送');
      }
      return (bytes: bytes, mimeType: mimeType);
    }

    final raw = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    final nativeResult = await _processWithFlutterCodec(raw);
    if (nativeResult != null) {
      return nativeResult;
    }

    final decoded = _decodeWithImagePackage(raw);
    if (decoded == null) {
      throw const OperationFailure('无法识别的图片格式');
    }
    return _encodeImage(
      decoded,
      hasAlpha: decoded.hasAlpha && _imageHasTransparentPixel(decoded),
    );
  }

  /// 使用原生 codec 解码并在必要时同步缩放；无法解码时返回 null 交由纯 Dart 回退。
  Future<({List<int> bytes, String mimeType})?> _processWithFlutterCodec(
    Uint8List raw,
  ) async {
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? frameImage;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(raw);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final srcWidth = descriptor.width;
      final srcHeight = descriptor.height;
      if (srcWidth < 1 || srcHeight < 1) return null;

      int? targetWidth;
      int? targetHeight;
      if (srcWidth > maxDimension || srcHeight > maxDimension) {
        if (srcWidth >= srcHeight) {
          targetWidth = maxDimension;
        } else {
          targetHeight = maxDimension;
        }
      }

      codec = await descriptor.instantiateCodec(
        targetWidth: targetWidth,
        targetHeight: targetHeight,
      );
      final frame = await codec.getNextFrame();
      frameImage = frame.image;

      final rgbaData = await frameImage.toByteData(
        format: ui.ImageByteFormat.rawStraightRgba,
      );
      if (rgbaData == null) return null;
      final rgba = rgbaData.buffer.asUint8List(
        rgbaData.offsetInBytes,
        rgbaData.lengthInBytes,
      );
      final hasAlpha = !_isJpegMagic(raw) && _rgbaHasTransparency(rgba);

      // 带透明像素且尺寸符合上限时优先使用原生 PNG 编码，避免纯 Dart 重编码开销。
      if (hasAlpha &&
          frameImage.width <= maxDimension &&
          frameImage.height <= maxDimension) {
        final pngData = await frameImage.toByteData(
          format: ui.ImageByteFormat.png,
        );
        if (pngData != null &&
            pngData.lengthInBytes * 4 / 3 <= maxBase64Bytes) {
          return (
            bytes: Uint8List.fromList(
              pngData.buffer.asUint8List(
                pngData.offsetInBytes,
                pngData.lengthInBytes,
              ),
            ),
            mimeType: 'image/png',
          );
        }
      }

      final image = img.Image.fromBytes(
        width: frameImage.width,
        height: frameImage.height,
        bytes: rgba.buffer,
        bytesOffset: rgba.offsetInBytes,
        numChannels: 4,
        order: img.ChannelOrder.rgba,
      );
      return _encodeImage(image, hasAlpha: hasAlpha);
    } on OperationFailure {
      rethrow;
    } on Object {
      return null;
    } finally {
      frameImage?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }

  ({List<int> bytes, String mimeType}) _encodeImage(
    img.Image decoded, {
    required bool hasAlpha,
  }) {
    var current = decoded;
    if (current.width > maxDimension || current.height > maxDimension) {
      current = img.copyResize(
        current,
        width: current.width >= current.height ? maxDimension : null,
        height: current.width >= current.height ? null : maxDimension,
      );
    }
    // 带透明像素用单帧 PNG，其余 JPEG；仍超限就继续降档。
    List<int> encoded = hasAlpha
        ? img.encodePng(current, singleFrame: true)
        : img.encodeJpg(current, quality: 85);
    var resultMime = hasAlpha ? 'image/png' : 'image/jpeg';
    if (encoded.length * 4 / 3 > maxBase64Bytes) {
      current = img.copyResize(
        current,
        width: current.width >= current.height ? 1200 : null,
        height: current.width >= current.height ? null : 1200,
      );
      encoded = img.encodeJpg(current, quality: 75);
      resultMime = 'image/jpeg';
    }
    if (encoded.length * 4 / 3 > maxBase64Bytes) {
      throw const OperationFailure('图片过大，无法发送');
    }
    return (bytes: encoded, mimeType: resultMime);
  }

  /// image 包对损坏内容可能抛 RangeError 而不是返回 null，统一归为无法识别。
  /// 固定 `frame: 0` 只解码首帧，避免多帧 GIF 展开全部帧引发额外内存开销或输出 APNG。
  img.Image? _decodeWithImagePackage(Uint8List bytes) {
    try {
      final decoded = img.decodeImage(bytes, frame: 0);
      if (decoded == null || !decoded.isValid) return null;
      return img.bakeOrientation(decoded);
    } on Object {
      return null;
    }
  }

  static bool _isJpegMagic(Uint8List bytes) =>
      bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xD8;

  static bool _rgbaHasTransparency(Uint8List rgba) {
    for (var i = 3; i < rgba.length; i += 4) {
      if (rgba[i] < 255) return true;
    }
    return false;
  }

  static bool _imageHasTransparentPixel(img.Image image) {
    for (final pixel in image) {
      if (pixel.a < 255) return true;
    }
    return false;
  }
}
