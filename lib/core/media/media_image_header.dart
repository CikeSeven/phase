import 'dart:io';
import 'dart:typed_data';

/// 轻量级图片魔数识别与像素尺寸探测（不完整解码像素，避免大内存分配）。
///
/// 支持 PNG、JPEG、WebP（VP8 / VP8L / VP8X）与 GIF。
({String mimeType, String extension, int? width, int? height})?
probeImageHeader(Uint8List bytes) {
  if (bytes.length < 8) return null;
  final data = ByteData.sublistView(bytes);

  // PNG: 89 50 4E 47 0D 0A 1A 0A, IHDR width/height at offset 16..23
  if (data.getUint32(0) == 0x89504e47 && data.getUint32(4) == 0x0d0a1a0a) {
    int? width;
    int? height;
    if (bytes.length >= 24 &&
        bytes[12] == 0x49 &&
        bytes[13] == 0x48 &&
        bytes[14] == 0x44 &&
        bytes[15] == 0x52) {
      width = data.getUint32(16);
      height = data.getUint32(20);
    }
    return (
      mimeType: 'image/png',
      extension: 'png',
      width: width != null && width > 0 ? width : null,
      height: height != null && height > 0 ? height : null,
    );
  }

  // JPEG: FF D8 FF ... SOF0..SOF3/SOF5..SOF7/SOF9..SOF11/SOF13..SOF15
  if (bytes.length >= 3 && data.getUint16(0) == 0xffd8 && bytes[2] == 0xff) {
    final dims = _probeJpegDimensions(bytes);
    return (
      mimeType: 'image/jpeg',
      extension: 'jpg',
      width: dims?.width,
      height: dims?.height,
    );
  }

  // WebP: RIFF .... WEBP
  if (bytes.length >= 12 &&
      data.getUint32(0) == 0x52494646 &&
      data.getUint32(8) == 0x57454250) {
    final dims = _probeWebpDimensions(bytes, data);
    return (
      mimeType: 'image/webp',
      extension: 'webp',
      width: dims?.width,
      height: dims?.height,
    );
  }

  // GIF: GIF87a / GIF89a
  if (bytes.length >= 10 &&
      bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x38 &&
      (bytes[4] == 0x37 || bytes[4] == 0x39) &&
      bytes[5] == 0x61) {
    final width = data.getUint16(6, Endian.little);
    final height = data.getUint16(8, Endian.little);
    return (
      mimeType: 'image/gif',
      extension: 'gif',
      width: width > 0 ? width : null,
      height: height > 0 ? height : null,
    );
  }

  return null;
}

/// 仅读取磁盘图片文件头部（最多 64 KiB）探测像素尺寸。
Future<({int width, int height})?> probeImageFileDimensions(File file) async {
  RandomAccessFile? handle;
  try {
    handle = await file.open();
    final bytes = await handle.read(65536);
    final info = probeImageHeader(bytes);
    if (info != null && info.width != null && info.height != null) {
      return (width: info.width!, height: info.height!);
    }
    return null;
  } on Object {
    return null;
  } finally {
    await handle?.close();
  }
}

({int width, int height})? _probeJpegDimensions(Uint8List bytes) {
  var offset = 2;
  while (offset + 4 < bytes.length) {
    if (bytes[offset] != 0xff) {
      offset++;
      continue;
    }
    while (offset < bytes.length && bytes[offset] == 0xff) {
      offset++;
    }
    if (offset >= bytes.length) break;
    final marker = bytes[offset++];
    if (marker == 0xd8 || marker == 0xd9 || marker == 0x01) continue;
    if (marker >= 0xd0 && marker <= 0xd7) continue;
    if (offset + 2 > bytes.length) break;
    final length = (bytes[offset] << 8) | bytes[offset + 1];
    if (length < 2 || offset + length > bytes.length) break;
    final isSof =
        (marker >= 0xc0 && marker <= 0xc3) ||
        (marker >= 0xc5 && marker <= 0xc7) ||
        (marker >= 0xc9 && marker <= 0xcb) ||
        (marker >= 0xcd && marker <= 0xcf);
    if (isSof && length >= 7 && offset + 7 <= bytes.length) {
      final height = (bytes[offset + 3] << 8) | bytes[offset + 4];
      final width = (bytes[offset + 5] << 8) | bytes[offset + 6];
      if (width > 0 && height > 0) return (width: width, height: height);
      return null;
    }
    offset += length;
  }
  return null;
}

({int width, int height})? _probeWebpDimensions(
  Uint8List bytes,
  ByteData data,
) {
  if (bytes.length < 30) return null;
  final chunk = String.fromCharCodes(bytes.sublist(12, 16));
  if (chunk == 'VP8X') {
    final width = 1 + (bytes[24] | (bytes[25] << 8) | (bytes[26] << 16));
    final height = 1 + (bytes[27] | (bytes[28] << 8) | (bytes[29] << 16));
    return width > 0 && height > 0 ? (width: width, height: height) : null;
  }
  if (chunk == 'VP8 ' &&
      bytes[23] == 0x9d &&
      bytes[24] == 0x01 &&
      bytes[25] == 0x2a) {
    final width = data.getUint16(26, Endian.little) & 0x3fff;
    final height = data.getUint16(28, Endian.little) & 0x3fff;
    return width > 0 && height > 0 ? (width: width, height: height) : null;
  }
  if (chunk == 'VP8L' && bytes[20] == 0x2f) {
    final b0 = bytes[21];
    final b1 = bytes[22];
    final b2 = bytes[23];
    final b3 = bytes[24];
    final width = 1 + (((b1 & 0x3f) << 8) | b0);
    final height = 1 + (((b3 & 0x0f) << 10) | (b2 << 2) | ((b1 & 0xc0) >> 6));
    return width > 0 && height > 0 ? (width: width, height: height) : null;
  }
  return null;
}
