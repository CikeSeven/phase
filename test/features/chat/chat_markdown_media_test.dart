import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:phase/core/media/local_video_player.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/widgets/app_media_preview_panel.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/workspace.dart';
import 'package:phase/features/chat/chat_markdown.dart';
import 'package:phase/features/chat/chat_markdown_media.dart';
import 'package:phase/features/chat/chat_markdown_media_context.dart';
import 'package:phase/features/content/external_file_opener.dart';
import 'package:phase/features/content/video_artifact_preview.dart';

class _FakeVideoBackend implements LocalVideoPlayerBackend {
  final List<({String path, bool autoPlay})> opened = [];
  final List<String> disposed = [];
  final Map<String, StreamController<VideoPlayerState>> _streams = {};
  int _seq = 0;

  @override
  Future<VideoPlayerState> openVideo(
    String path, {
    bool autoPlay = true,
  }) async {
    opened.add((path: path, autoPlay: autoPlay));
    final id = 'p_${++_seq}';
    _streams[id] = StreamController<VideoPlayerState>.broadcast();
    return VideoPlayerState(
      playerId: id,
      status: autoPlay
          ? VideoPlaybackStatus.playing
          : VideoPlaybackStatus.paused,
      textureId: 100 + _seq,
      width: 1920,
      height: 1080,
      rotationDegrees: 0,
      durationMs: 60000,
      positionMs: 0,
      speed: 1.0,
      muted: false,
    );
  }

  @override
  Future<void> play(String playerId) async {}

  @override
  Future<void> pause(String playerId) async {}

  @override
  Future<VideoPlayerState> seekTo(String playerId, int positionMs) async =>
      VideoPlayerState(
        playerId: playerId,
        status: VideoPlaybackStatus.paused,
        textureId: 101,
        width: 1920,
        height: 1080,
        rotationDegrees: 0,
        durationMs: 60000,
        positionMs: positionMs,
        speed: 1.0,
        muted: false,
      );

  @override
  Future<void> setMuted(String playerId, bool muted) async {}

  @override
  Future<void> setSpeed(String playerId, double speed) async {}

  @override
  Stream<VideoPlayerState> stateStream(String playerId) =>
      _streams[playerId]?.stream ?? const Stream.empty();

  @override
  Future<void> disposePlayer(String playerId) async {
    disposed.add(playerId);
    await _streams.remove(playerId)?.close();
  }
}

class _FakeExternalFileOpener implements ExternalFileOpenerPlatform {
  _FakeExternalFileOpener({
    this.outcome = const ExternalFileOpenOutcome(
      status: ExternalFileOpenStatus.opened,
    ),
  });

  ExternalFileOpenOutcome outcome;
  final List<({String path, String fileName, String mimeType})> calls = [];

  @override
  Future<ExternalFileOpenOutcome> openFile({
    required File file,
    required String fileName,
    required String mimeType,
  }) async {
    calls.add((path: file.path, fileName: fileName, mimeType: mimeType));
    return outcome;
  }
}

void main() {
  late Directory tempDir;
  late Directory allowedDir;
  late Directory deliverDir;
  late Directory outsideDir;
  late File pngFile;
  late File previewPngFile;
  late File framesJpgFile;
  late File playMp4File;
  late File masterMp4File;
  late File sourceZipFile;
  late File svgFile;
  late File outsidePngFile;
  late Attachment pngAttachment;
  late Attachment svgAttachment;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('phase_md_media_test_');
    allowedDir = Directory(p.join(tempDir.path, 'workspace'))..createSync();
    deliverDir = Directory(p.join(allowedDir.path, 'Deliver'))..createSync();
    outsideDir = Directory(p.join(tempDir.path, 'outside'))..createSync();

    final pngBytes = img.encodePng(img.Image(width: 16, height: 12));
    final jpgBytes = img.encodeJpg(img.Image(width: 24, height: 16));
    pngFile = File(p.join(allowedDir.path, 'pelican.png'))
      ..writeAsBytesSync(pngBytes);
    previewPngFile = File(p.join(allowedDir.path, 'preview.png'))
      ..writeAsBytesSync(pngBytes);
    framesJpgFile = File(p.join(deliverDir.path, 'Frames.jpg'))
      ..writeAsBytesSync(jpgBytes);
    playMp4File = File(p.join(deliverDir.path, 'Still-in-motion_Play.mp4'))
      ..writeAsBytesSync(List<int>.filled(2048, 0));
    masterMp4File = File(p.join(deliverDir.path, 'Still-in-motion.mp4'))
      ..writeAsBytesSync(List<int>.filled(4096, 0));
    sourceZipFile = File(p.join(deliverDir.path, 'Still-in-motion_Source.zip'))
      ..writeAsBytesSync(const [0x50, 0x4B, 0x05, 0x06, 0, 0, 0, 0]);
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
    debugLocalVideoPlayerBackendOverride = null;
    debugExternalFileOpenerOverride = null;
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  Widget buildApp(Widget child, {Brightness brightness = Brightness.light}) =>
      MaterialApp(
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        themeMode: brightness == Brightness.dark
            ? ThemeMode.dark
            : ThemeMode.light,
        home: Scaffold(body: SingleChildScrollView(child: child)),
      );

  group('resolveConversationMediaPaths', () {
    test('无自定义 workingDirectory 时默认解析到会话或项目本地工作区根目录', () {
      final rootfs = p.join(tempDir.path, 'rootfs');
      final sessionWs = Workspace(
        id: 'conv_1',
        name: '会话工作区',
        rootPath: p.join(rootfs, 'sessions', 'conv_1'),
        createdAt: DateTime(2026),
      );
      final resolved = resolveConversationMediaPaths(
        workspace: sessionWs,
        environmentRootfs: rootfs,
        baseAllowedRoots: [p.join(tempDir.path, 'attachments')],
        isAndroidOverride: true,
      );
      expect(resolved.workingDirectory, sessionWs.rootPath);
      expect(resolved.allowedLocalRoots, contains(sessionWs.rootPath));
      expect(
        resolved.guestPathMappings['/sessions/conv_1'],
        sessionWs.rootPath,
      );
    });

    test('自定义 Ubuntu guest 目录映射到 rootfs 宿主机目录并保留工作区映射', () {
      final rootfs = p.join(tempDir.path, 'rootfs');
      final customHost = Directory(p.join(rootfs, 'root', 'video_job'))
        ..createSync(recursive: true);
      final projectWs = Workspace(
        id: 'proj_1',
        name: '项目',
        kind: WorkspaceKind.project,
        rootPath: p.join(rootfs, 'projects', 'proj_1'),
        createdAt: DateTime(2026),
      );
      final resolved = resolveConversationMediaPaths(
        rawWorkingDirectory: '~/video_job',
        workspace: projectWs,
        environmentRootfs: rootfs,
        isAndroidOverride: true,
      );
      expect(resolved.workingDirectory, customHost.path);
      expect(resolved.allowedLocalRoots, contains(customHost.path));
      expect(resolved.allowedLocalRoots, contains(projectWs.rootPath));
      expect(resolved.guestPathMappings['/root/video_job'], customHost.path);
      expect(
        resolved.guestPathMappings['/projects/proj_1'],
        projectWs.rootPath,
      );
    });

    test('Android /sdcard 别名归一到 /storage/emulated/0，远端 SSH 工作区不伪装本地目录', () {
      final androidRes = resolveConversationMediaPaths(
        rawWorkingDirectory: '/sdcard/Download/Deliver',
        isAndroidOverride: true,
      );
      expect(
        androidRes.workingDirectory,
        '/storage/emulated/0/Download/Deliver',
      );

      final remoteWs = Workspace(
        id: 'ssh_1',
        name: '远端',
        rootPath: '/remote/path',
        sshProfileId: 'profile_1',
        createdAt: DateTime(2026),
      );
      final remoteRes = resolveConversationMediaPaths(
        workspace: remoteWs,
        isAndroidOverride: true,
      );
      expect(remoteRes.workingDirectory, isNull);
      expect(remoteRes.allowedLocalRoots, isEmpty);
    });
  });

  group('resolveMarkdownMedia & resolveMarkdownLink', () {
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
      expect(local.isVideo, isFalse);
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

    test('解析裸相对路径、子目录相对路径、query/fragment、URL 编码与 guest 映射路径', () {
      expect(
        resolveMarkdownMedia(
          'preview.png',
          workingDirectory: allowedDir.path,
          isAndroidOverride: false,
        ),
        isA<LocalMarkdownMedia>().having(
          (m) => m.file.path,
          'file.path',
          previewPngFile.path,
        ),
      );

      expect(
        resolveMarkdownMedia(
          'Deliver/Frames.jpg?v=2#hero',
          workingDirectory: allowedDir.path,
          isAndroidOverride: false,
        ),
        isA<LocalMarkdownMedia>().having(
          (m) => m.file.path,
          'file.path',
          framesJpgFile.path,
        ),
      );

      final videoMedia = resolveMarkdownMedia(
        'Deliver/Still-in-motion_Play.mp4',
        workingDirectory: allowedDir.path,
        isAndroidOverride: false,
      );
      expect(
        videoMedia,
        isA<LocalMarkdownMedia>()
            .having((m) => m.isVideo, 'isVideo', isTrue)
            .having((m) => m.file.path, 'file.path', playMp4File.path),
      );

      final fromGuest = resolveMarkdownMedia(
        '/sessions/s1/Deliver/Frames.jpg',
        guestPathMappings: {'/sessions/s1': allowedDir.path},
        isAndroidOverride: false,
      );
      expect(
        fromGuest,
        isA<LocalMarkdownMedia>().having(
          (m) => m.file.path,
          'file.path',
          framesJpgFile.path,
        ),
      );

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
          resolveMarkdownMedia(
            '/sessions/s1/../outside/secret.png',
            guestPathMappings: {'/sessions/s1': allowedDir.path},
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

    test('不存在的本地相对路径链接归类为 MissingLocalFileMarkdownLink 而非外部网页', () {
      final missing = resolveMarkdownLink(
        'Deliver/not-found.mp4',
        workingDirectory: allowedDir.path,
        isAndroidOverride: false,
      );
      expect(
        missing,
        isA<MissingLocalFileMarkdownLink>().having(
          (m) => m.displayPath,
          'displayPath',
          'Deliver/not-found.mp4',
        ),
      );
      expect(
        resolveMarkdownLink('javascript:alert(1)', isAndroidOverride: false),
        isA<ExternalWebMarkdownLink>(),
      );
      expect(
        resolveMarkdownLink('https://example.com/a.png'),
        isA<ExternalWebMarkdownLink>(),
      );
    });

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
    testWidgets('渲染相对路径图片 ![图片](preview.png) 与附件图片，浅深主题均正常', (tester) async {
      for (final brightness in [Brightness.light, Brightness.dark]) {
        await tester.pumpWidget(
          buildApp(
            ChatMarkdown(
              text:
                  '![图片](preview.png)\n\n'
                  '![鹈鹕](attachment:att_png_1)\n\n'
                  '![本地路径](${pngFile.path})',
              attachments: {'att_png_1': pngAttachment},
              workingDirectory: allowedDir.path,
              allowedLocalRoots: [allowedDir.path],
            ),
            brightness: brightness,
          ),
        );
        await tester.pump();

        expect(find.text('图片加载失败'), findsNothing);
        final images = tester.widgetList<Image>(find.byType(Image)).toList();
        expect(images, hasLength(3));
        for (final image in images) {
          expect(image.image, isA<ResizeImage>());
          expect((image.image as ResizeImage).imageProvider, isA<FileImage>());
        }
      }
    });

    testWidgets('Markdown 表格中视频与图片链接直接在应用内打开，zip 等其他文件显示用其他应用打开', (
      tester,
    ) async {
      final fakeVideo = _FakeVideoBackend();
      final fakeExternal = _FakeExternalFileOpener();
      debugLocalVideoPlayerBackendOverride = fakeVideo;
      debugExternalFileOpenerOverride = fakeExternal;

      const tableMarkdown = '''
| 文件 | 内容 |
| --- | --- |
| [▶ 观看成片](Deliver/Still-in-motion_Play.mp4) | 1080p60 播放版 · 34 MB |
| [高码率成片](Deliver/Still-in-motion.mp4) | 高品质母版 · 227 MB |
| [完整可编辑工程](Deliver/Still-in-motion_Source.zip) | 源码、字体、声音分轨、矢量稿 · 29 MB |
| [关键画面预览](Deliver/Frames.jpg) | 八幅海报式关键帧 |
''';

      for (final brightness in [Brightness.light, Brightness.dark]) {
        fakeVideo.opened.clear();
        fakeExternal.calls.clear();

        await tester.pumpWidget(
          buildApp(
            ChatMarkdown(
              text: tableMarkdown,
              workingDirectory: allowedDir.path,
            ),
            brightness: brightness,
          ),
        );
        await tester.pump();

        // 1. 点击视频链接 -> 应用内打开 VideoArtifactPreviewPage。
        await tester.tap(find.text('▶ 观看成片'));
        await tester.pumpAndSettle();
        expect(find.text('此链接不是有效的网页地址'), findsNothing);
        expect(find.byType(VideoArtifactPreviewPage), findsOneWidget);
        expect(find.text('Still-in-motion_Play.mp4'), findsOneWidget);
        expect(fakeVideo.opened.last.path, playMp4File.path);
        expect(fakeVideo.opened.last.autoPlay, isTrue);

        await tester.tap(find.byKey(const ValueKey('media-preview-close')));
        await tester.pumpAndSettle();

        // 2. 点击高码率视频链接 -> 应用内打开视频播放器。
        await tester.tap(find.text('高码率成片'));
        await tester.pumpAndSettle();
        expect(find.byType(VideoArtifactPreviewPage), findsOneWidget);
        expect(fakeVideo.opened.last.path, masterMp4File.path);

        await tester.tap(find.byKey(const ValueKey('media-preview-close')));
        await tester.pumpAndSettle();

        // 3. 点击图片链接 -> 应用内打开大图预览面板。
        await tester.tap(find.text('关键画面预览'));
        await tester.pumpAndSettle();
        expect(find.text('此链接不是有效的网页地址'), findsNothing);
        expect(find.byType(AppMediaPreviewPanel), findsOneWidget);
        expect(find.text('Frames.jpg'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('media-preview-close')));
        await tester.pumpAndSettle();

        // 4. 点击 zip 链接 -> 弹出文件信息框并显示「用其他应用打开」按钮，点按调起外部打开器。
        await tester.tap(find.text('完整可编辑工程'));
        await tester.pumpAndSettle();
        expect(find.text('此链接不是有效的网页地址'), findsNothing);
        expect(find.text('用其他应用打开'), findsOneWidget);
        expect(find.text('Still-in-motion_Source.zip'), findsAtLeast(1));

        await tester.tap(find.byKey(const ValueKey('artifact-open-external')));
        await tester.pumpAndSettle();
        expect(fakeExternal.calls, hasLength(1));
        expect(fakeExternal.calls.single.path, sourceZipFile.path);
        expect(fakeExternal.calls.single.mimeType, 'application/zip');
      }
    });

    testWidgets('无可用外部应用时弹出明确提示且保留页面状态不崩溃', (tester) async {
      debugExternalFileOpenerOverride = _FakeExternalFileOpener(
        outcome: const ExternalFileOpenOutcome(
          status: ExternalFileOpenStatus.noAppFound,
          message: '未找到可打开此文件的应用',
        ),
      );

      await tester.pumpWidget(
        buildApp(
          ChatMarkdown(
            text: '[完整可编辑工程](Deliver/Still-in-motion_Source.zip)',
            workingDirectory: allowedDir.path,
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.text('完整可编辑工程'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('artifact-open-external')));
      await tester.pump();

      expect(find.text('未找到可打开此文件的应用'), findsOneWidget);
    });

    testWidgets('Markdown 内嵌视频语法渲染视频卡片并在应用内打开播放', (tester) async {
      final fakeVideo = _FakeVideoBackend();
      debugLocalVideoPlayerBackendOverride = fakeVideo;

      await tester.pumpWidget(
        buildApp(
          ChatMarkdown(
            text: '![观看成片](Deliver/Still-in-motion_Play.mp4)',
            workingDirectory: allowedDir.path,
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(ChatMarkdownVideoCard), findsOneWidget);
      expect(find.text('观看成片'), findsOneWidget);
      await tester.tap(find.byType(ChatMarkdownVideoCard));
      await tester.pumpAndSettle();

      expect(find.byType(VideoArtifactPreviewPage), findsOneWidget);
      expect(fakeVideo.opened.single.path, playMp4File.path);
    });

    testWidgets('点击不存在的本地相对路径链接给出缺失文件提示而非无效网页提示', (tester) async {
      await tester.pumpWidget(
        buildApp(
          ChatMarkdown(
            text: '[缺失视频](Deliver/missing.mp4)',
            workingDirectory: allowedDir.path,
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.text('缺失视频'));
      await tester.pump();

      expect(find.text('此链接不是有效的网页地址'), findsNothing);
      expect(find.text('找不到本地文件：Deliver/missing.mp4'), findsOneWidget);
    });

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
      'updates cached Markdown image when ChatMarkdownMediaScope gains workingDirectory or attachment',
      (tester) async {
        const markdownText = '![延迟图片](preview.png)';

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
              attachments: const {},
              workingDirectory: allowedDir.path,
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
