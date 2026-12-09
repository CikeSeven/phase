import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:phase/core/theme/app_motion.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/theme/qiaoyue_colors.dart';
import 'package:phase/core/theme/qiaoyue_syntax.dart';
import 'package:phase/core/widgets/app_media_preview_panel.dart';
import 'package:phase/core/widgets/app_media_preview_route.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/features/chat/rendering/block_ir.dart';
import 'package:phase/features/chat/rendering/block_renderer.dart';
import 'package:phase/features/chat/rendering/mermaid_render_engine.dart';
import 'package:phase/features/chat/rendering/renderers/mermaid_fullscreen_viewer.dart';
import 'package:phase/features/chat/rendering/renderers/svg_block_renderer.dart';
import 'package:phase/features/chat/tool_artifact_viewer.dart';
import 'package:phase/features/content/gallery_image_saver.dart';

final Uint8List _tinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

const String _sampleSvg =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 80" width="120" height="80">'
    '<rect width="120" height="80" fill="#2f6b58"/>'
    '<circle cx="60" cy="40" r="24" fill="#ffffff"/>'
    '</svg>';

class _FakeGalleryPlatform implements GalleryImageSaverPlatform {
  _FakeGalleryPlatform(this.outcomes);

  final List<GalleryImageSaveOutcome> outcomes;
  final List<({String fileName, String mimeType, int byteLength})> savedCalls =
      [];
  int openedSettingsCount = 0;
  int _index = 0;

  GalleryImageSaveOutcome _next() {
    if (_index < outcomes.length) {
      return outcomes[_index++];
    }
    return outcomes.last;
  }

  @override
  Future<GalleryImageSaveOutcome> saveFile({
    required File file,
    required String fileName,
    required String mimeType,
  }) async {
    savedCalls.add((
      fileName: fileName,
      mimeType: mimeType,
      byteLength: file.lengthSync(),
    ));
    return _next();
  }

  @override
  Future<GalleryImageSaveOutcome> saveBytes({
    required Uint8List bytes,
    required String fileName,
    required String mimeType,
  }) async {
    savedCalls.add((
      fileName: fileName,
      mimeType: mimeType,
      byteLength: bytes.length,
    ));
    return _next();
  }

  @override
  Future<void> openPermissionSettings() async {
    openedSettingsCount += 1;
  }
}

Widget _wrapApp(Widget home, {Brightness brightness = Brightness.light}) =>
    MaterialApp(
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: brightness == Brightness.dark
          ? ThemeMode.dark
          : ThemeMode.light,
      home: home,
    );

void main() {
  tearDown(() {
    debugGalleryImageSaverOverride = null;
  });

  group('AppMediaPreviewRoute & Panel 底部展开样式与动效规范', () {
    testWidgets('不使用 BottomSheet，向上展开、关闭起手即滑（20% 时长内下滑 ≥ 40%）且中途反向连续', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final brightness in [Brightness.light, Brightness.dark]) {
        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: Builder(
                builder: (context) => Center(
                  child: FilledButton(
                    onPressed: () => showAppMediaPreview<void>(
                      context: context,
                      builder: (_) => const AppMediaPreviewPanel(
                        title: '测试大图',
                        body: ColoredBox(
                          key: ValueKey('preview-body'),
                          color: Colors.teal,
                          child: SizedBox.expand(),
                        ),
                      ),
                    ),
                    child: const Text('打开预览'),
                  ),
                ),
              ),
            ),
            brightness: brightness,
          ),
        );

        await tester.tap(find.text('打开预览'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));
        final startY = tester
            .getTopLeft(find.byKey(const ValueKey('media-preview-drag-header')))
            .dy;
        // 起始帧面板从屏幕下方向上滑入。
        expect(startY, greaterThan(450));

        await tester.pumpAndSettle();
        expect(find.byType(BottomSheet), findsNothing);
        expect(find.byIcon(LucideIcons.zoomIn), findsNothing);
        expect(find.byIcon(LucideIcons.zoomOut), findsNothing);

        final openY = tester
            .getTopLeft(find.byKey(const ValueKey('media-preview-drag-header')))
            .dy;
        expect(openY, lessThan(100));

        // 触发关闭：docs/rules/motion.md §2 要求反向开始后约 20% 时长内完成 40% 以上位移。
        await tester.tap(find.byKey(const ValueKey('media-preview-close')));
        await tester.pump();
        final exitStepMs = (AppMotion.sheetClose.inMilliseconds * 0.2).round();
        await tester.pump(Duration(milliseconds: exitStepMs));
        final earlyExitY = tester
            .getTopLeft(find.byKey(const ValueKey('media-preview-drag-header')))
            .dy;
        final totalTravel = 800.0 - openY;
        final movedFraction = (earlyExitY - openY) / totalTravel;
        expect(movedFraction, greaterThanOrEqualTo(0.40));

        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('preview-body')), findsNothing);

        // 中途反向连续性校验：入场中途 pop 后下一帧不应大幅跳变。
        await tester.tap(find.text('打开预览'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 110));
        final beforeReverseY = tester
            .getTopLeft(find.byKey(const ValueKey('media-preview-drag-header')))
            .dy;
        final navContext = tester.element(find.text('测试大图'));
        Navigator.of(navContext).pop();
        await tester.pump();
        final firstReverseFrameY = tester
            .getTopLeft(find.byKey(const ValueKey('media-preview-drag-header')))
            .dy;
        expect((firstReverseFrameY - beforeReverseY).abs(), lessThan(80.0));

        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('preview-body')), findsNothing);
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('顶部把手下拉超过阈值顺滑下滑关闭，轻拉松手回弹，点按顶部暗区也可关闭', (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        _wrapApp(
          Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: FilledButton(
                  onPressed: () => showAppMediaPreview<void>(
                    context: context,
                    builder: (_) => const AppMediaPreviewPanel(
                      title: '手势测试',
                      body: SizedBox.expand(
                        key: ValueKey('gesture-preview-body'),
                      ),
                    ),
                  ),
                  child: const Text('打开'),
                ),
              ),
            ),
          ),
        ),
      );

      // 1. 轻拉 30dp 松手回弹，面板保持打开。
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      final headerFinder = find.byKey(
        const ValueKey('media-preview-drag-header'),
      );
      final openY = tester.getTopLeft(headerFinder).dy;
      await tester.drag(headerFinder, const Offset(0, 30));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('gesture-preview-body')),
        findsOneWidget,
      );
      expect(tester.getTopLeft(headerFinder).dy, closeTo(openY, 1.5));

      // 2. 下拉 180dp 超过关闭阈值，平滑滑出并退栈。
      await tester.drag(headerFinder, const Offset(0, 180));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('gesture-preview-body')), findsNothing);

      // 3. 点按顶部暗缝也可关闭面板。
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(200, 8));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('gesture-preview-body')), findsNothing);
    });

    testWidgets('打开大图预览先释放输入焦点，关闭后不会误拉起键盘', (tester) async {
      final focusNode = FocusNode();
      addTearDown(focusNode.dispose);

      await tester.pumpWidget(
        _wrapApp(
          Scaffold(
            body: Column(
              children: [
                TextField(focusNode: focusNode),
                Builder(
                  builder: (context) => FilledButton(
                    onPressed: () => showAppMediaPreview<void>(
                      context: context,
                      builder: (_) => const AppMediaPreviewPanel(
                        title: '键盘焦点测试',
                        body: SizedBox.expand(),
                      ),
                    ),
                    child: const Text('看图'),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      focusNode.requestFocus();
      await tester.pump();
      expect(focusNode.hasFocus, isTrue);

      await tester.tap(find.text('看图'));
      await tester.pumpAndSettle();
      expect(focusNode.hasFocus, isFalse);

      await tester.tap(find.byKey(const ValueKey('media-preview-close')));
      await tester.pumpAndSettle();
      expect(focusNode.hasFocus, isFalse);
    });

    testWidgets('Android 预测性返回支持取消复原与确认向下滑出', (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        _wrapApp(
          Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: FilledButton(
                  onPressed: () => showAppMediaPreview<void>(
                    context: context,
                    builder: (_) => const AppMediaPreviewPanel(
                      title: '预测返回测试',
                      body: SizedBox.expand(key: ValueKey('pb-body')),
                    ),
                  ),
                  child: const Text('打开'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();

      Future<void> sendBack(String method, [Map<String, Object?>? args]) async {
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        const codec = StandardMethodCodec();
        await messenger.handlePlatformMessage(
          'flutter/backgesture',
          codec.encodeMethodCall(MethodCall(method, args)),
          (_) {},
        );
      }

      // 开始手势并更新进度后取消 -> 面板复原仍留在屏幕上。
      await sendBack('startBackGesture', {
        'touchOffset': <double>[10, 400],
        'progress': 0.1,
        'swipeEdge': 0,
      });
      await tester.pump();
      await sendBack('updateBackGestureProgress', {
        'touchOffset': <double>[120, 400],
        'progress': 0.5,
        'swipeEdge': 0,
      });
      await tester.pump();
      await sendBack('cancelBackGesture');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('pb-body')), findsOneWidget);

      // 再次开始手势并确认 -> 面板向下滑出关闭。
      await sendBack('startBackGesture', {
        'touchOffset': <double>[10, 400],
        'progress': 0.2,
        'swipeEdge': 0,
      });
      await tester.pump();
      await sendBack('commitBackGesture');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('pb-body')), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('三大图预览入口保存相册与权限管理闭环', () {
    testWidgets('Mermaid 大图预览无缩放按钮，点击保存为图片直接写入相册并反馈', (tester) async {
      final fake = _FakeGalleryPlatform(const [
        GalleryImageSaveOutcome(
          status: GalleryImageSaveStatus.saved,
          displayName: 'mermaid_gantt.png',
        ),
      ]);
      debugGalleryImageSaverOverride = fake;

      await tester.pumpWidget(
        _wrapApp(
          Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: FilledButton(
                  onPressed: () => showMermaidFullscreenViewer(
                    context,
                    payload: const DiagramBlockPayload(
                      engine: DiagramEngineIR.mermaid,
                      diagramType: 'gantt',
                      source: 'gantt\n  title 排期\n  a1 :2024-05-01, 5d',
                      valid: true,
                      closed: true,
                    ),
                    rendered: MermaidRenderResult(
                      width: 320,
                      height: 180,
                      pngBytes: _tinyPng,
                    ),
                  ),
                  child: const Text('打开 Mermaid'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开 Mermaid'));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.byIcon(LucideIcons.zoomIn), findsNothing);
      expect(find.byIcon(LucideIcons.zoomOut), findsNothing);
      expect(
        find.byKey(const ValueKey('media-preview-save-image')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('media-preview-save-image')));
      await tester.pumpAndSettle();

      expect(fake.savedCalls, hasLength(1));
      expect(fake.savedCalls.single.mimeType, 'image/png');
      expect(fake.savedCalls.single.byteLength, _tinyPng.length);
      expect(find.text('已保存到相册'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('SVG 大图预览光栅化为有效 PNG 字节并写入相册', (tester) async {
      final fake = _FakeGalleryPlatform(const [
        GalleryImageSaveOutcome(
          status: GalleryImageSaveStatus.saved,
          displayName: 'svg.png',
        ),
      ]);
      debugGalleryImageSaverOverride = fake;

      const block = RenderBlock(
        blockId: 1,
        rev: 1,
        settled: true,
        sourceU16Start: 0,
        sourceU16End: 128,
        payload: DiagramBlockPayload(
          engine: DiagramEngineIR.svg,
          diagramType: 'svg',
          source: _sampleSvg,
          valid: true,
          closed: true,
        ),
      );
      const renderer = SvgBlockRenderer();

      await tester.pumpWidget(
        _wrapApp(
          Scaffold(
            body: Builder(
              builder: (context) => renderer.build(
                block,
                BlockRenderContext(
                  buildContext: context,
                  colors: context.qy,
                  syntaxPalette: QiaoyueSyntaxPalette.light,
                  baseTextStyle: const TextStyle(fontSize: 15),
                  streaming: false,
                  renderNestedBlocks: (_) => const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(LucideIcons.maximize2));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(AppMediaPreviewPanel),
          matching: find.text('SVG 矢量图'),
        ),
        findsOneWidget,
      );
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.byIcon(LucideIcons.zoomIn), findsNothing);
      expect(find.byIcon(LucideIcons.zoomOut), findsNothing);

      // rasterizeSvgToPng 产出真实 PNG（含 PNG 魔数头）。
      final png = (await tester.runAsync(
        () => rasterizeSvgToPng(_sampleSvg, backgroundColor: Colors.white),
      ))!;
      expect(png.length, greaterThan(32));
      expect(png.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);

      await tester.runAsync(() async {
        await tester.tap(
          find.byKey(const ValueKey('media-preview-save-image')),
        );
        await Future<void>.delayed(const Duration(milliseconds: 120));
      });
      await tester.pumpAndSettle();

      expect(fake.savedCalls, hasLength(1));
      expect(fake.savedCalls.single.mimeType, 'image/png');
      expect(fake.savedCalls.single.byteLength, greaterThan(32));
      expect(find.text('已保存到相册'), findsOneWidget);
    });

    testWidgets('图片产物预览覆盖权限被拒重试成功、永久拒绝跳转设置与保存失败反馈', (tester) async {
      final dir = Directory.systemTemp.createTempSync('phase_gallery_test_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final imgFile = File('${dir.path}/chart.png')..writeAsBytesSync(_tinyPng);
      final attachment = Attachment(
        id: 'att-img-1',
        conversationId: 'conv-1',
        kind: AttachmentKind.image,
        name: 'chart.png',
        mimeType: 'image/png',
        size: _tinyPng.length,
        localPath: imgFile.path,
        createdAt: DateTime(2026, 12, 9),
      );

      // 场景 1：首次权限临时被拒 -> 弹权限引导框 -> 点击「重新授权」后成功保存。
      final retryFake = _FakeGalleryPlatform(const [
        GalleryImageSaveOutcome(
          status: GalleryImageSaveStatus.permissionDenied,
          message: '需要存储权限才能将图片保存到系统相册',
        ),
        GalleryImageSaveOutcome(
          status: GalleryImageSaveStatus.saved,
          displayName: 'chart.png',
        ),
      ]);
      debugGalleryImageSaverOverride = retryFake;

      await tester.pumpWidget(
        _wrapApp(
          Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: FilledButton(
                  onPressed: () => showToolArtifact(context, attachment),
                  child: const Text('打开图片'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开图片'));
      await tester.pumpAndSettle();
      expect(find.text('chart.png'), findsOneWidget);
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.byIcon(LucideIcons.zoomIn), findsNothing);
      expect(find.byIcon(LucideIcons.zoomOut), findsNothing);

      await tester.tap(find.byKey(const ValueKey('media-preview-save-image')));
      // 对话框打开期间保存按钮保持忙碌态防连点，用定长 pump 等待对话框入场动画结束。
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(find.text('需要存储权限'), findsOneWidget);
      expect(find.text('重新授权'), findsOneWidget);

      await tester.tap(find.text('重新授权'));
      await tester.pumpAndSettle();
      expect(retryFake.savedCalls, hasLength(2));
      expect(find.text('已保存到相册'), findsOneWidget);

      // 场景 2：权限被永久拒绝 -> 弹出设置引导框 -> 点击「前往设置」触发系统设置页跳转。
      final permDeniedFake = _FakeGalleryPlatform(const [
        GalleryImageSaveOutcome(
          status: GalleryImageSaveStatus.permissionPermanentlyDenied,
          message: '存储权限已被关闭，请前往系统设置开启',
        ),
      ]);
      debugGalleryImageSaverOverride = permDeniedFake;
      // 等待 2 秒勾选态恢复后再次点击。
      await tester.pump(const Duration(seconds: 3));
      await tester.tap(find.byKey(const ValueKey('media-preview-save-image')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(find.text('相册权限未开启'), findsOneWidget);
      expect(find.text('前往设置'), findsOneWidget);

      await tester.tap(find.text('前往设置'));
      await tester.pumpAndSettle();
      expect(permDeniedFake.openedSettingsCount, 1);

      // 场景 3：保存失败明确提示错误，不伪装成功。
      final failFake = _FakeGalleryPlatform(const [
        GalleryImageSaveOutcome(
          status: GalleryImageSaveStatus.failed,
          message: '存储空间不足，保存失败',
        ),
      ]);
      debugGalleryImageSaverOverride = failFake;
      await tester.tap(find.byKey(const ValueKey('media-preview-save-image')));
      await tester.pumpAndSettle();
      expect(find.text('存储空间不足，保存失败'), findsOneWidget);
    });
  });
}
