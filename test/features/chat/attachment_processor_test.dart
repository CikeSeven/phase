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
