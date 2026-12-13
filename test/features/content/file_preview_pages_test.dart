import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/features/chat/rendering/mermaid_render_engine.dart';
import 'package:phase/features/chat/tool_artifact_viewer.dart';
import 'package:phase/features/content/csv_table_parser.dart';
import 'package:phase/features/content/external_file_opener.dart';
import 'package:phase/features/content/file_code_viewer.dart';
import 'package:phase/features/content/file_preview_kind.dart';
import 'package:phase/features/content/html_file_preview_page.dart';
import 'package:phase/features/content/svg_file_preview_page.dart';

final _tinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

Widget _wrapApp(Widget child, {Brightness brightness = Brightness.light}) =>
    MaterialApp(
      theme: brightness == Brightness.light
          ? AppTheme.light()
          : AppTheme.dark(),
      home: child,
    );

Attachment _makeAttachment({
  required String name,
  required String path,
  String mimeType = 'application/octet-stream',
  AttachmentKind kind = AttachmentKind.artifact,
  int? size,
}) => Attachment(
  id: 'att-${name.hashCode}',
  conversationId: 'conv-1',
  kind: kind,
  name: name,
  mimeType: mimeType,
  size: size ?? (File(path).existsSync() ? File(path).lengthSync() : 0),
  localPath: path,
  createdAt: DateTime(2026, 12, 13),
);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 60));
  }
}

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('phase_file_preview_test_');
    debugHtmlFilePreviewViewportBuilder = null;
    debugExternalFileOpenerOverride = null;
    MermaidRenderEngine.clearCache();
  });

  tearDown(() {
    debugHtmlFilePreviewViewportBuilder = null;
    debugExternalFileOpenerOverride = null;
    MermaidRenderEngine.clearCache();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('resolveFilePreviewKind 与解析工具', () {
    test('按格式准确归类 HTML/Markdown/SVG/Mermaid/CSV/TS/JSON/二进制，兼容 AttachmentKind.file', () {
      final htmlFile = File(p.join(tempDir.path, 'index.html'))
        ..writeAsStringSync('<h1>hi</h1>');
      final mdFile = File(p.join(tempDir.path, 'README.md'))
        ..writeAsStringSync('# Title');
      final svgFile = File(p.join(tempDir.path, 'icon.svg'))
        ..writeAsStringSync('<svg></svg>');
      final mmdFile = File(p.join(tempDir.path, 'flow.mmd'))
        ..writeAsStringSync('graph TD; A-->B;');
      final csvFile = File(p.join(tempDir.path, 'data.csv'))
        ..writeAsStringSync('a,b\n1,2');
      final jsonFile = File(p.join(tempDir.path, 'pkg.json'))
        ..writeAsStringSync('{"a":1}');
      final binFile = File(p.join(tempDir.path, 'blob.bin'))
        ..writeAsBytesSync([0, 1, 2, 3]);
      final txtWithMdMime = File(p.join(tempDir.path, 'stdout.txt'))
        ..writeAsStringSync('# plain log');
      final extensionlessHtml = File(p.join(tempDir.path, 'downloaded_page'))
        ..writeAsStringSync('<h1>no ext</h1>');

      // 超过 1024 字节且在采样边界处包含中文多字节 UTF-8 的 TypeScript 源码不应误判为视频。
      final tsSource = File(
        p.join(tempDir.path, 'app.ts'),
      )..writeAsStringSync('// ${'中文注释' * 200}\nexport const x: number = 1;\n');
      final tsVideo = File(p.join(tempDir.path, 'stream.ts'))
        ..writeAsBytesSync([
          0x47,
          ...List<int>.filled(187, 0x00),
          0x47,
          ...List<int>.filled(187, 0x01),
        ]);

      expect(
        resolveFilePreviewKind(
          _makeAttachment(
            name: 'index.html',
            path: htmlFile.path,
            mimeType: 'text/html',
            kind: AttachmentKind.file,
          ),
          file: htmlFile,
        ),
        FilePreviewKind.html,
      );
      expect(
        resolveFilePreviewKind(
          _makeAttachment(
            name: 'README.md',
            path: mdFile.path,
            mimeType: 'text/markdown',
            kind: AttachmentKind.file,
          ),
          file: mdFile,
        ),
        FilePreviewKind.markdown,
      );
      expect(
        resolveFilePreviewKind(
          _makeAttachment(
            name: 'icon.svg',
            path: svgFile.path,
            mimeType: 'image/svg+xml',
          ),
          file: svgFile,
        ),
        FilePreviewKind.svg,
      );
      expect(
        resolveFilePreviewKind(
          _makeAttachment(name: 'flow.mmd', path: mmdFile.path),
          file: mmdFile,
        ),
        FilePreviewKind.mermaid,
      );
      expect(
        resolveFilePreviewKind(
          _makeAttachment(name: 'data.csv', path: csvFile.path),
          file: csvFile,
        ),
        FilePreviewKind.csv,
      );
      expect(
        resolveFilePreviewKind(
          _makeAttachment(
            name: 'pkg.json',
            path: jsonFile.path,
            mimeType: 'application/json',
            kind: AttachmentKind.file,
          ),
          file: jsonFile,
        ),
        FilePreviewKind.text,
      );
      expect(
        resolveFilePreviewKind(
          _makeAttachment(
            name: 'app.ts',
            path: tsSource.path,
            kind: AttachmentKind.file,
          ),
          file: tsSource,
        ),
        FilePreviewKind.text,
      );
      expect(
        resolveFilePreviewKind(
          _makeAttachment(name: 'stream.ts', path: tsVideo.path),
          file: tsVideo,
        ),
        FilePreviewKind.video,
      );
      expect(
        resolveFilePreviewKind(
          _makeAttachment(name: 'blob.bin', path: binFile.path),
          file: binFile,
        ),
        FilePreviewKind.unsupported,
      );
      expect(
        resolveFilePreviewKind(
          _makeAttachment(
            name: 'stdout.txt',
            path: txtWithMdMime.path,
            mimeType: 'text/markdown',
          ),
          file: txtWithMdMime,
        ),
        FilePreviewKind.text,
      );
      expect(
        resolveFilePreviewKind(
          _makeAttachment(
            name: 'downloaded_page',
            path: extensionlessHtml.path,
            mimeType: 'text/html',
          ),
          file: extensionlessHtml,
        ),
        FilePreviewKind.html,
      );
    });

    test(
      'svgRequiresWebViewRenderer 区分常规 SVG 与含 foreignObject/style/动画的复杂 SVG',
      () {
        expect(
          svgRequiresWebViewRenderer(
            '<svg><circle cx="10" cy="10" r="5"/></svg>',
          ),
          isFalse,
        );
        expect(
          svgRequiresWebViewRenderer(
            '<svg><foreignObject><div/></foreignObject></svg>',
          ),
          isTrue,
        );
        expect(
          svgRequiresWebViewRenderer('<svg><style>.a{fill:red}</style></svg>'),
          isTrue,
        );
        expect(
          svgRequiresWebViewRenderer('<svg><animate attributeName="x"/></svg>'),
          isTrue,
        );
      },
    );

    test('parseDelimitedTable 正确解析 RFC 4180 引号、转义、跨行字段、TSV 与行上限截断', () {
      final csv = parseDelimitedTable(
        '\uFEFFname,note,score\r\n"Alice, ""A""","line1\nline2",98\r\nBob,ok,87\r\n',
      );
      expect(csv.headers, ['name', 'note', 'score']);
      expect(csv.columnCount, 3);
      expect(csv.totalDataRows, 2);
      expect(csv.truncated, isFalse);
      expect(csv.rows[0], ['Alice, "A"', 'line1\nline2', '98']);
      expect(csv.rows[1], ['Bob', 'ok', '87']);

      final tsv = parseDelimitedTable(
        'k\tv\na\t1\nb\t2\nc\t3\n',
        delimiter: '\t',
        maxDataRows: 2,
      );
      expect(tsv.headers, ['k', 'v']);
      expect(tsv.rows, hasLength(2));
      expect(tsv.totalDataRows, 3);
      expect(tsv.truncated, isTrue);

      expect(tryPrettyPrintJson('{"a":1,"b":[2,3]}'), contains('\n  "a": 1'));
      expect(tryPrettyPrintJson('not-json'), isNull);
    });
  });

  group('应用内文件预览交互与浅深主题验证', () {
    testWidgets('HTML 文件默认进入渲染预览，启动同源本地服务并支持切换源码与桌面视口', (tester) async {
      final siteDir = Directory(p.join(tempDir.path, 'demo'))..createSync();
      final htmlFile = File(p.join(siteDir.path, 'index.html'))
        ..writeAsStringSync(
          '<!doctype html><html><head><link rel="stylesheet" href="app.css"></head>'
          '<body><h1>巧月预览</h1></body></html>',
        );
      File(p.join(siteDir.path, 'app.css'))
          .writeAsStringSync('h1{color:#B83A4B;}');
      final attachment = _makeAttachment(
        name: 'index.html',
        path: htmlFile.path,
        mimeType: 'text/html',
        kind: AttachmentKind.file,
      );

      Uri? capturedUri;
      var capturedDesktop = false;
      debugHtmlFilePreviewViewportBuilder = (context, uri, desktopMode) {
        capturedUri = uri;
        capturedDesktop = desktopMode;
        return Center(
          child: Text(
            'WEBVIEW:${uri != null ? 'READY' : 'LOADING'}:${desktopMode ? 'DESKTOP' : 'MOBILE'}',
          ),
        );
      };

      for (final brightness in [Brightness.light, Brightness.dark]) {
        capturedUri = null;
        capturedDesktop = false;
        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: Builder(
                builder: (context) => Center(
                  child: FilledButton(
                    onPressed: () => showToolArtifact(
                      context,
                      attachment,
                      baseDirectory: siteDir.path,
                    ),
                    child: const Text('打开 HTML'),
                  ),
                ),
              ),
            ),
            brightness: brightness,
          ),
        );

        await tester.tap(find.text('打开 HTML'));
        await _settle(tester);

        expect(find.text('index.html'), findsOneWidget);
        expect(find.text('WEBVIEW:READY:MOBILE'), findsOneWidget);
        expect(capturedUri, isNotNull);
        expect(capturedUri!.scheme, 'http');
        expect(capturedUri!.host, '127.0.0.1');
        expect(capturedUri!.port, greaterThan(0));
        expect(capturedUri!.path, '/__phase_preview_auth');
        expect(capturedUri!.queryParameters['next'], '/index.html');
        expect(capturedUri!.queryParameters['t'], hasLength(32));
        expect(capturedDesktop, isFalse);

        // 切换桌面视口。
        await tester.tap(find.byKey(const ValueKey('html-preview-more')));
        await _settle(tester);
        await tester.tap(
          find.byKey(const ValueKey('html-preview-toggle-desktop')),
        );
        await _settle(tester);
        expect(find.text('WEBVIEW:READY:DESKTOP'), findsOneWidget);

        // 切换查看源码并切回预览。
        await tester.tap(
          find.byKey(const ValueKey('html-preview-toggle-mode')),
        );
        await _settle(tester);
        expect(
          find.byKey(const ValueKey('html-source-viewer')),
          findsOneWidget,
        );
        expect(find.textContaining('<h1>巧月预览</h1>'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('html-preview-toggle-mode')),
        );
        await _settle(tester);
        expect(find.text('WEBVIEW:READY:DESKTOP'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('media-preview-close')));
        await _settle(tester);
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('HTML 预览在无 WebView 宿主平台时优雅降级并可一键切换源码', (tester) async {
      final htmlFile = File(p.join(tempDir.path, 'fallback.html'))
        ..writeAsStringSync('<p>降级内容</p>');
      final attachment = _makeAttachment(
        name: 'fallback.html',
        path: htmlFile.path,
        mimeType: 'text/html',
      );

      await tester.pumpWidget(
        _wrapApp(
          Scaffold(
            body: Builder(
              builder: (context) => FilledButton(
                onPressed: () => showToolArtifact(context, attachment),
                child: const Text('打开降级 HTML'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开降级 HTML'));
      await _settle(tester);

      expect(find.text('当前平台暂不支持内置网页渲染'), findsOneWidget);
      await tester.tap(find.text('查看源码'));
      await _settle(tester);
      expect(find.byKey(const ValueKey('html-source-viewer')), findsOneWidget);
      expect(find.textContaining('<p>降级内容</p>'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Markdown 文件默认渲染排版视图并支持切换源码（浅深主题）', (tester) async {
      final mdFile = File(p.join(tempDir.path, 'report.md'))
        ..writeAsStringSync('# 项目报告\n\n这是渲染后的正文内容。');
      final attachment = _makeAttachment(
        name: 'report.md',
        path: mdFile.path,
        mimeType: 'text/markdown',
      );

      for (final brightness in [Brightness.light, Brightness.dark]) {
        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: Builder(
                builder: (context) => FilledButton(
                  onPressed: () => showToolArtifact(context, attachment),
                  child: const Text('打开 MD'),
                ),
              ),
            ),
            brightness: brightness,
          ),
        );

        await tester.tap(find.text('打开 MD'));
        await _settle(tester);

        expect(
          find.byKey(const ValueKey('markdown-rendered-scroll')),
          findsOneWidget,
        );
        expect(find.textContaining('项目报告'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('markdown-preview-toggle-mode')),
        );
        await _settle(tester);
        expect(
          find.byKey(const ValueKey('markdown-source-viewer')),
          findsOneWidget,
        );
        expect(find.textContaining('# 项目报告'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('media-preview-close')));
        await _settle(tester);
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('CSV 文件默认渲染结构化表格、支持点按单元格复制与切换源码', (tester) async {
      final csvFile = File(p.join(tempDir.path, 'metrics.csv'))
        ..writeAsStringSync('指标,数值,单位\n延迟,42,ms\n吞吐,1280,req/s\n');
      final attachment = _makeAttachment(
        name: 'metrics.csv',
        path: csvFile.path,
        mimeType: 'text/csv',
      );

      String? clipboardValue;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              clipboardValue = (call.arguments as Map)['text'] as String?;
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      await tester.pumpWidget(
        _wrapApp(
          Scaffold(
            body: Builder(
              builder: (context) => FilledButton(
                onPressed: () => showToolArtifact(context, attachment),
                child: const Text('打开 CSV'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开 CSV'));
      await _settle(tester);

      expect(find.byKey(const ValueKey('csv-table-scroll')), findsOneWidget);
      expect(find.textContaining('2 行 × 3 列'), findsOneWidget);
      expect(find.text('延迟'), findsOneWidget);
      expect(find.text('1280'), findsOneWidget);

      await tester.tap(find.text('1280'));
      await _settle(tester);
      expect(clipboardValue, '1280');
      expect(find.text('已复制单元格内容'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('csv-preview-toggle-mode')));
      await _settle(tester);
      expect(find.byKey(const ValueKey('csv-source-viewer')), findsOneWidget);
      expect(find.textContaining('指标,数值,单位'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('SVG 与 Mermaid 文件直接预览渲染结果并支持切换源码', (tester) async {
      final svgFile = File(p.join(tempDir.path, 'logo.svg'))
        ..writeAsStringSync(
          '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'
          '<circle cx="12" cy="12" r="10" fill="#B83A4B"/></svg>',
        );
      final svgAtt = _makeAttachment(
        name: 'logo.svg',
        path: svgFile.path,
        mimeType: 'image/svg+xml',
      );

      await tester.pumpWidget(
        _wrapApp(
          Scaffold(
            body: Builder(
              builder: (context) => FilledButton(
                onPressed: () => showToolArtifact(context, svgAtt),
                child: const Text('打开 SVG'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开 SVG'));
      await _settle(tester);

      expect(find.byType(SvgPicture), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('svg-preview-toggle-mode')));
      await _settle(tester);
      expect(find.byKey(const ValueKey('svg-source-viewer')), findsOneWidget);
      expect(find.textContaining('<circle'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('media-preview-close')));
      await _settle(tester);

      // Mermaid 命中缓存渲染结果时直接展示高清位图与源码切换。
      const mmdSource = 'graph LR\n  A[开始] --> B[完成]';
      final mmdFile = File(p.join(tempDir.path, 'flow.mmd'))
        ..writeAsStringSync(mmdSource);
      final mmdAtt = _makeAttachment(name: 'flow.mmd', path: mmdFile.path);
      MermaidRenderEngine.putCachedForTest(
        mmdSource,
        Brightness.light,
        MermaidRenderResult(width: 240, height: 120, pngBytes: _tinyPng),
      );

      await tester.pumpWidget(
        _wrapApp(
          Scaffold(
            body: Builder(
              builder: (context) => FilledButton(
                onPressed: () => showToolArtifact(context, mmdAtt),
                child: const Text('打开 Mermaid'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开 Mermaid'));
      await _settle(tester);

      expect(find.byType(InteractiveViewer), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('mermaid-preview-toggle-mode')),
      );
      await _settle(tester);
      expect(
        find.byKey(const ValueKey('mermaid-source-viewer')),
        findsOneWidget,
      );
      expect(find.textContaining('graph LR'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('压缩 JSON 附件支持直接打开、默认格式化展示与切换原始文本', (tester) async {
      final jsonFile = File(p.join(tempDir.path, 'config.json'))
        ..writeAsStringSync('{"theme":"qiaoyue","enabled":true}');
      final attachment = _makeAttachment(
        name: 'config.json',
        path: jsonFile.path,
        mimeType: 'application/json',
        kind: AttachmentKind.file,
      );

      await tester.pumpWidget(
        _wrapApp(
          Scaffold(
            body: Builder(
              builder: (context) => FilledButton(
                onPressed: () => showToolArtifact(context, attachment),
                child: const Text('打开 JSON'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开 JSON'));
      await _settle(tester);

      expect(
        find.byKey(const ValueKey('tool-artifact-content')),
        findsOneWidget,
      );
      expect(find.textContaining('已格式化 JSON'), findsOneWidget);
      expect(find.textContaining('"theme": "qiaoyue"'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('artifact-text-toggle-pretty')),
      );
      await _settle(tester);
      expect(
        find.textContaining('{"theme":"qiaoyue","enabled":true}'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });
}
