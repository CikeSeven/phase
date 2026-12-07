import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:phase/core/theme/qiaoyue_colors.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/features/chat/chat_markdown.dart';
import 'package:phase/features/chat/chat_markdown_media.dart';

void main() {
  late Directory tempDir;
  late Directory allowedDir;
  late Directory outsideDir;
  late File pngFile;
  late File svgFile;
  late File outsidePngFile;
  late Attachment pngAttachment;
  late Attachment svgAttachment;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('phase_md_media_test_');
    allowedDir = Directory(p.join(tempDir.path, 'workspace'))..createSync();
    outsideDir = Directory(p.join(tempDir.path, 'outside'))..createSync();

    final pngBytes = img.encodePng(img.Image(width: 16, height: 12));
    pngFile = File(p.join(allowedDir.path, 'pelican.png'))
      ..writeAsBytesSync(pngBytes);
    outsidePngFile = File(p.join(outsideDir.path, 'secret.png'))
      ..writeAsBytesSync(pngBytes);
    svgFile = File(p.join(allowedDir.path, 'pelican-bike.svg'))
      ..writeAsStringSync(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'
        '<circle cx="12" cy="12" r="10" fill="#B83A4B"/></svg>',
      );

    pngAttachment = Attachment(
      id: 'att_png_1',
      kind: AttachmentKind.artifact,
      name: 'pelican.png',
      mimeType: 'image/png',
      size: pngBytes.length,
      localPath: pngFile.path,
      createdAt: DateTime(2026),
    );
    svgAttachment = Attachment(
      id: 'att_svg_1',
      kind: AttachmentKind.artifact,
      name: 'pelican-bike.svg',
      mimeType: 'image/svg+xml',
      size: svgFile.lengthSync(),
      localPath: svgFile.path,
      createdAt: DateTime(2026),
    );
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  Widget buildApp(Widget child, {Brightness brightness = Brightness.light}) {
    final qy = brightness == Brightness.dark
        ? QiaoyueColors.dark
        : QiaoyueColors.light;
    return MaterialApp(
      theme: ThemeData(
        brightness: brightness,
        extensions: [qy],
        colorScheme: ColorScheme.fromSeed(
          seedColor: qy.accent,
          brightness: brightness,
        ),
      ),
      home: Scaffold(body: child),
    );
  }

  group('resolveMarkdownMedia', () {
    test('resolves attachment:<id> and attachment://<id> to local file', () {
      final attachments = {'att_png_1': pngAttachment};
      final byId = resolveMarkdownMedia(
        'attachment:att_png_1',
        attachments: attachments,
      );
      expect(byId, isA<LocalMarkdownMedia>());
      final local = byId as LocalMarkdownMedia;
      expect(local.file.path, pngFile.path);
      expect(local.isSvg, isFalse);
      expect(local.attachment?.id, 'att_png_1');

      final byDoubleSlash = resolveMarkdownMedia(
        'attachment://att_png_1',
        attachments: attachments,
      );
      expect(byDoubleSlash, isA<LocalMarkdownMedia>());
    });

    test('resolves unique attachment filename and rejects ambiguous names', () {
      final duplicate = Attachment(
        id: 'att_png_2',
        kind: AttachmentKind.artifact,
        name: 'pelican.png',
        mimeType: 'image/png',
        size: 10,
        localPath: pngFile.path,
        createdAt: DateTime(2026),
      );
      expect(
        resolveMarkdownMedia(
          'attachment:pelican.png',
          attachments: {'att_png_1': pngAttachment},
        ),
        isA<LocalMarkdownMedia>(),
      );
      expect(
        resolveMarkdownMedia(
          'attachment:pelican.png',
          attachments: {'att_png_1': pngAttachment, 'att_png_2': duplicate},
        ),
        isA<InvalidMarkdownMedia>(),
      );
    });

    test('resolves allowed local path, file:// URI, and relative path', () {
      final abs = resolveMarkdownMedia(
        pngFile.path,
        allowedLocalRoots: [allowedDir.path],
        isAndroidOverride: false,
      );
      expect(abs, isA<LocalMarkdownMedia>());

      final fileUri = resolveMarkdownMedia(
        Uri.file(pngFile.path).toString(),
        allowedLocalRoots: [allowedDir.path],
        isAndroidOverride: false,
      );
      expect(fileUri, isA<LocalMarkdownMedia>());

      final rel = resolveMarkdownMedia(
        './pelican.png',
        workingDirectory: allowedDir.path,
        isAndroidOverride: false,
      );
      expect(rel, isA<LocalMarkdownMedia>());
    });

    test(
      'rejects paths outside allowed roots, traversal, and unsafe schemes',
      () {
        expect(
          resolveMarkdownMedia(
            outsidePngFile.path,
            allowedLocalRoots: [allowedDir.path],
            isAndroidOverride: false,
          ),
          isA<InvalidMarkdownMedia>(),
        );
        expect(
          resolveMarkdownMedia(
            '../outside/secret.png',
            workingDirectory: allowedDir.path,
            isAndroidOverride: false,
          ),
          isA<InvalidMarkdownMedia>(),
        );
        expect(
          resolveMarkdownMedia('javascript:alert(1)', isAndroidOverride: false),
          isA<InvalidMarkdownMedia>(),
        );
        expect(
          resolveMarkdownMedia('attachment:missing', isAndroidOverride: false),
          isA<InvalidMarkdownMedia>(),
        );
      },
    );

    test('keeps http and https URLs as NetworkMarkdownMedia', () {
      final res = resolveMarkdownMedia('https://example.com/a.png');
      expect(
        res,
        isA<NetworkMarkdownMedia>().having(
          (m) => m.url,
          'url',
          'https://example.com/a.png',
        ),
      );
    });
  });

  group('ChatMarkdown media widgets', () {
    testWidgets(
      'renders attachment:<id> PNG and local file PNG without error in light and dark themes',
      (tester) async {
        for (final brightness in [Brightness.light, Brightness.dark]) {
          await tester.pumpWidget(
            buildApp(
              ChatMarkdown(
                text:
                    '![鹈鹕](attachment:att_png_1)\n\n'
                    '![本地路径](${pngFile.path})',
                attachments: {'att_png_1': pngAttachment},
                allowedLocalRoots: [allowedDir.path],
              ),
              brightness: brightness,
            ),
          );
          await tester.pump();

          expect(find.text('图片加载失败'), findsNothing);
          final images = tester.widgetList<Image>(find.byType(Image)).toList();
          expect(images, hasLength(2));
          expect(images[0].image, isA<ResizeImage>());
          expect(
            (images[0].image as ResizeImage).imageProvider,
            isA<FileImage>(),
          );
          expect(
            (images[1].image as ResizeImage).imageProvider,
            isA<FileImage>(),
          );
        }
      },
    );

    testWidgets(
      'renders SVG attachment via SvgPicture and shows error for disallowed path',
      (tester) async {
        await tester.pumpWidget(
          buildApp(
            ChatMarkdown(
              text:
                  '![矢量](attachment:att_svg_1)\n\n'
                  '![越界](${outsidePngFile.path})',
              attachments: {'att_svg_1': svgAttachment},
              allowedLocalRoots: [allowedDir.path],
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(SvgPicture), findsOneWidget);
        expect(find.text('图片加载失败'), findsOneWidget);
      },
    );

    testWidgets(
      'tapping attachment:<id> SVG link opens artifact viewer with SvgPicture',
      (tester) async {
        await tester.pumpWidget(
          buildApp(
            ChatMarkdown(
              text: '[下载可编辑的 SVG](attachment:att_svg_1)',
              attachments: {'att_svg_1': svgAttachment},
            ),
          ),
        );
        await tester.pump();

        await tester.tap(find.text('下载可编辑的 SVG'));
        await tester.pumpAndSettle();

        expect(find.text('pelican-bike.svg'), findsOneWidget);
        expect(find.byType(SvgPicture), findsOneWidget);
        expect(find.text('此链接不是有效的网页地址'), findsNothing);
      },
    );

    testWidgets('tapping missing attachment link shows clear feedback', (
      tester,
    ) async {
      await tester.pumpWidget(
        buildApp(
          const ChatMarkdown(
            text: '[缺失产物](attachment:not_found)',
            attachments: {},
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.text('缺失产物'));
      await tester.pump();

      expect(find.text('找不到对应的附件或产物'), findsOneWidget);
    });

    testWidgets(
      'updates cached Markdown image when ChatMarkdownMediaScope gains attachment',
      (tester) async {
        const markdownText = '![延迟产物](attachment:att_png_1)';

        await tester.pumpWidget(
          buildApp(
            const ChatMarkdownMediaScope(
              attachments: {},
              child: ChatMarkdown(text: markdownText),
            ),
          ),
        );
        await tester.pump();
        expect(find.text('图片加载失败'), findsOneWidget);

        await tester.pumpWidget(
          buildApp(
            ChatMarkdownMediaScope(
              attachments: {'att_png_1': pngAttachment},
              child: const ChatMarkdown(text: markdownText),
            ),
          ),
        );
        await tester.pump();

        expect(find.text('图片加载失败'), findsNothing);
        expect(find.byType(Image), findsOneWidget);
      },
    );
  });
}
