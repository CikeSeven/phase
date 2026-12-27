import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:phase/core/error/failure.dart';
import 'package:phase/features/chat/attachment_processor.dart';

void main() {
  final processor = AttachmentImageProcessor();

  img.Image noise(int width, int height) {
    final image = img.Image(width: width, height: height);
    for (final pixel in image) {
      pixel
        ..r = (pixel.x * 255 ~/ width)
        ..g = (pixel.y * 255 ~/ height)
        ..b = ((pixel.x + pixel.y) * 255 ~/ (width + height));
    }
    return image;
  }

  test('小图保持原格式（JPEG 进来 JPEG 出去）', () async {
    final bytes = img.encodeJpg(noise(320, 240), quality: 90);
    final result = await processor.process(bytes, 'image/jpeg');
    expect(result.mimeType, 'image/jpeg');
    expect(img.decodeImage(Uint8List.fromList(result.bytes)), isNotNull);
  });

  test('超长边等比缩到 2000px', () async {
    final bytes = img.encodeJpg(noise(4000, 1000), quality: 90);
    final result = await processor.process(bytes, 'image/jpeg');
    final decoded = img.decodeImage(Uint8List.fromList(result.bytes))!;
    expect(decoded.width, AttachmentImageProcessor.maxDimension);
    expect(decoded.height, 500);
  });

  test('带透明通道的 PNG 保持 PNG', () async {
    final image = img.Image(width: 64, height: 64, numChannels: 4);
    final bytes = img.encodePng(image);
    final result = await processor.process(bytes, 'image/png');
    expect(result.mimeType, 'image/png');
  });

  test('带尾随重启标记 RST 的 Android/小米截图 JPEG 可正常解码处理', () async {
    // 构造与真机截图相同的结构：在正常基线 JPEG 的 EOI (FF D9) 之前插入尾随 RST2 (FF D2)。
    // 纯 Dart image 包会抛出 Unknown JPEG marker d2，经原生 codec 后应正常解码并输出标准 JPEG。
    final clean = Uint8List.fromList(img.encodeJpg(noise(32, 32), quality: 90));
    expect(clean[clean.length - 2], 0xFF);
    expect(clean[clean.length - 1], 0xD9);
    final trailingRst = Uint8List(clean.length + 2)
      ..setRange(0, clean.length - 2, clean)
      ..[clean.length - 2] = 0xFF
      ..[clean.length - 1] = 0xD2
      ..[clean.length] = 0xFF
      ..[clean.length + 1] = 0xD9;

    // 确认该样例确实会触发 image 包的旧缺陷。
    expect(() => img.decodeImage(trailingRst), throwsA(anything));

    final result = await processor.process(trailingRst, 'image/jpeg');
    expect(result.mimeType, 'image/jpeg');
    final decoded = img.decodeImage(Uint8List.fromList(result.bytes));
    expect(decoded, isNotNull);
    expect(decoded!.width, 32);
    expect(decoded.height, 32);
  });

  test('GIF 原样保留，超限报用户可读的 OperationFailure', () async {
    final gif = img.encodeGif(noise(8, 8));
    final result = await processor.process(gif, 'image/gif');
    expect(result.bytes, gif);
    expect(result.mimeType, 'image/gif');

    final huge = List<int>.filled(
      (AttachmentImageProcessor.maxBase64Bytes * 0.9).round(),
      7,
    );
    expect(
      () => processor.process(huge, 'image/gif'),
      throwsA(
        isA<OperationFailure>().having(
          (error) => error.userMessage,
          'userMessage',
          'GIF 图片过大，无法发送',
        ),
      ),
    );
  });

  test('rasterizeGif 提取多帧 GIF 首帧为 JPEG，含透明通道时转单帧 PNG', () async {
    // 构造 2 帧不透明 GIF：首帧纯红，第二帧纯蓝，验证只提取首帧。
    final anim = img.Image(width: 8, height: 8)
      ..clear(img.ColorRgb8(240, 20, 20));
    final secondFrame = img.Image(width: 8, height: 8)
      ..clear(img.ColorRgb8(20, 20, 240));
    anim.addFrame(secondFrame);
    final opaqueGif = img.encodeGif(anim);

    final jpegResult = await processor.process(
      opaqueGif,
      'image/gif',
      rasterizeGif: true,
    );
    expect(jpegResult.mimeType, 'image/jpeg');
    final decodedJpeg = img.decodeJpg(Uint8List.fromList(jpegResult.bytes));
    expect(decodedJpeg, isNotNull);
    expect(decodedJpeg!.width, 8);
    expect(decodedJpeg.height, 8);
    final center = decodedJpeg.getPixel(4, 4);
    expect(center.r, greaterThan(180));
    expect(center.b, lessThan(80));

    // 构造带透明索引的 2 帧 GIF：验证只提取首帧转为单帧 PNG 且保留透明像素。
    final palette = img.PaletteUint8(2, 4)
      ..setRgba(0, 0, 0, 0, 0)
      ..setRgba(1, 20, 200, 80, 255);
    final transparentFrame = img.Image(
      width: 8,
      height: 8,
      numChannels: 1,
      palette: palette,
    );
    for (var y = 0; y < 8; y++) {
      for (var x = 0; x < 8; x++) {
        transparentFrame.setPixelIndex(x, y, x >= 4 ? 1 : 0);
      }
    }
    final transparentFrame2 = img.Image(
      width: 8,
      height: 8,
      numChannels: 1,
      palette: img.PaletteUint8(2, 4)
        ..setRgba(0, 0, 0, 0, 0)
        ..setRgba(1, 200, 20, 20, 255),
    );
    for (var y = 0; y < 8; y++) {
      for (var x = 0; x < 8; x++) {
        transparentFrame2.setPixelIndex(x, y, 1);
      }
    }
    transparentFrame.addFrame(transparentFrame2);
    final transparentGif = img.encodeGif(transparentFrame);

    final pngResult = await processor.process(
      transparentGif,
      'image/gif',
      rasterizeGif: true,
    );
    expect(pngResult.mimeType, 'image/png');
    final decodedPng = img.decodePng(Uint8List.fromList(pngResult.bytes));
    expect(decodedPng, isNotNull);
    expect(decodedPng!.hasAnimation, isFalse);
    expect(decodedPng.getPixel(1, 1).a, 0);
    expect(decodedPng.getPixel(6, 6).a, 255);
    expect(decodedPng.getPixel(6, 6).g, greaterThan(180));

    // 损坏的 GIF 字节（仅含头部无帧）报用户可读失败。
    final brokenGif = Uint8List.fromList([
      0x47, 0x49, 0x46, 0x38, 0x39, 0x61, // GIF89a
      0x08, 0x00, 0x08, 0x00, 0x00, 0x00, 0x00,
    ]);
    expect(
      () => processor.process(brokenGif, 'image/gif', rasterizeGif: true),
      throwsA(
        isA<OperationFailure>().having(
          (error) => error.userMessage,
          'userMessage',
          '无法识别的图片格式',
        ),
      ),
    );
  });

  test('无法解码的内容报用户可读的 OperationFailure 而非未知错误', () async {
    expect(
      () => processor.process([1, 2, 3, 4], 'image/jpeg'),
      throwsA(
        isA<OperationFailure>().having(
          (error) => error.userMessage,
          'userMessage',
          '无法识别的图片格式',
        ),
      ),
    );
  });
}
