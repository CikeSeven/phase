import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/features/chat/streaming_tool_argument_scanner.dart';
import 'package:phase/features/chat/tool_confirmation_sheet.dart';
import 'package:phase/features/chat/turn_choreography.dart';
import 'package:phase/features/tools/tool_card.dart';
import 'package:phase/features/tools/tool_executor.dart';

void main() {
  ToolCallRecord makeRecord({
    String id = 'browser-1',
    required Map<String, dynamic> arguments,
    ToolCallStatus status = ToolCallStatus.succeeded,
    String? result,
    String? errorCode,
    List<String> artifacts = const [],
  }) => ToolCallRecord(
    id: id,
    runId: 'run-1',
    assistantMessageId: 'msg-1',
    toolName: 'browser',
    arguments: arguments,
    channel: ExecutionChannel.app,
    defaultPolicy: ToolPolicy.ask,
    status: status,
    result: result,
    errorCode: errorCode,
    artifacts: artifacts,
    createdAt: DateTime(2026, 12, 8, 12, 0),
  );

  Widget buildHarness({
    required Widget child,
    bool dark = false,
    double width = 390,
  }) => MaterialApp(
    theme: dark ? AppTheme.dark() : AppTheme.light(),
    builder: (context, inner) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: true),
      child: inner!,
    ),
    home: Scaffold(
      body: Align(
        alignment: Alignment.topCenter,
        child: SizedBox(
          width: width,
          child: ListView(padding: const EdgeInsets.all(12), children: [child]),
        ),
      ),
    ),
  );

  for (final dark in [false, true]) {
    final themeLabel = dark ? '深色（墨纸）' : '浅色（素绢）';

    group('browser 工具卡片四态验收（$themeLabel）', () {
      testWidgets('navigate 与 snapshot：收起单行、展开结构化详情、URL 脱敏且无内部字段泄漏', (
        tester,
      ) async {
        final snapRecord = makeRecord(
          id: 'snap-1',
          arguments: const {
            'action': 'snapshot',
            'maxChars': 8000,
            'maxElements': 40,
          },
          result: jsonEncode({
            'action': 'snapshot',
            'tabId': 'tab_1',
            'url': 'https://alice:secret@example.com/docs/api?token=xyz#top',
            'title': 'Phase API 文档',
            'text': '这是网页正文第一段内容，用于验证巧月快照卡片渲染。',
            'textTruncated': true,
            'elements': [
              {
                'ref': 'e1',
                'role': 'searchbox',
                'tag': 'input',
                'name': '搜索文档',
              },
              {'ref': 'e2', 'role': 'link', 'tag': 'a', 'name': '快速开始'},
            ],
            'elementsTruncated': true,
            'totalElements': 15,
            'scrollY': 0,
            'scrollHeight': 2400,
            'viewport': {'width': 412, 'height': 820},
            'canGoBack': true,
            'canGoForward': false,
          }),
        );

        await tester.pumpWidget(
          buildHarness(
            dark: dark,
            width: 320,
            child: ToolCard(record: snapRecord),
          ),
        );
        await tester.pump();

        // 1. 收起单行状态
        expect(find.text('读取网页快照'), findsOneWidget);
        expect(find.text('Phase API 文档'), findsOneWidget);
        expect(find.text('15 个元素'), findsOneWidget);

        // 2. 展开结构化面板
        await tester.tap(find.byKey(ValueKey('tool-toggle-${snapRecord.id}')));
        await tester.pumpAndSettle();

        expect(find.text('https://example.com/docs/api'), findsOneWidget);
        expect(find.text('15 个交互元素'), findsOneWidget);
        expect(find.text('正文已截断'), findsOneWidget);
        expect(find.text('已展示 2/15'), findsOneWidget);
        expect(find.textContaining('这是网页正文第一段内容'), findsOneWidget);
        expect(find.text('e1'), findsOneWidget);
        expect(find.text('搜索框'), findsOneWidget);
        expect(find.text('搜索文档'), findsOneWidget);

        // 禁止出现未脱敏凭据/查询串、英文动作枚举或内部 JSON 键名
        expect(find.textContaining('token=xyz'), findsNothing);
        expect(find.textContaining('alice:secret'), findsNothing);
        expect(find.textContaining('textTruncated'), findsNothing);
        expect(find.textContaining('elementsTruncated'), findsNothing);
        expect(find.textContaining('maxChars'), findsNothing);
        expect(find.textContaining('tab_1'), findsNothing);
        expect(find.text('snapshot'), findsNothing);
        expect(tester.takeException(), isNull);
      });

      testWidgets('awaitingConfirmation 行内抬升与确认底板复用同一脱敏面板', (tester) async {
        final awaiting = makeRecord(
          id: 'nav-confirm',
          status: ToolCallStatus.awaitingConfirmation,
          arguments: const {
            'action': 'navigate',
            'url': 'https://u:p@example.com/login?secret=123',
            'newTab': true,
            'timeoutMs': 20000,
          },
        );

        await tester.pumpWidget(
          buildHarness(
            dark: dark,
            width: 320,
            child: ToolCard(record: awaiting),
          ),
        );
        await tester.pump();

        expect(find.text('打开网页'), findsWidgets);
        expect(find.text('新标签'), findsOneWidget);
        expect(find.text('https://example.com/login'), findsOneWidget);
        expect(find.text('等待上限 20 秒'), findsOneWidget);
        expect(find.textContaining('secret=123'), findsNothing);
        expect(find.textContaining('u:p@'), findsNothing);
        expect(find.text('navigate'), findsNothing);
        expect(find.textContaining('"action"'), findsNothing);
        expect(tester.takeException(), isNull);

        // 确认底板同样使用结构化浏览器面板
        final req = ToolConfirmationRequest(
          record: awaiting,
          summary: '打开网页',
          policy: ToolPolicy.ask,
          expiresAt: DateTime.now().add(const Duration(seconds: 30)),
        );
        await tester.pumpWidget(
          buildHarness(
            dark: dark,
            width: 320,
            child: ToolConfirmationSheet(request: req),
          ),
        );
        await tester.pump();

        expect(find.text('https://example.com/login'), findsOneWidget);
        expect(find.text('新标签'), findsOneWidget);
        expect(find.textContaining('secret=123'), findsNothing);
        expect(tester.takeException(), isNull);
      });

      testWidgets('failed 展示结构化失败诊断（标题、原因、建议与脱敏地址）', (tester) async {
        final failed = makeRecord(
          id: 'nav-ssl-fail',
          status: ToolCallStatus.failed,
          errorCode: 'sslError',
          arguments: const {
            'action': 'navigate',
            'url': 'https://expired.example.com/pay?session=abc',
          },
          result: '网页安全证书校验失败，已阻止加载',
        );

        await tester.pumpWidget(
          buildHarness(
            dark: dark,
            width: 320,
            child: ToolCard(record: failed),
          ),
        );
        await tester.pump();
        await tester.tap(find.byKey(ValueKey('tool-toggle-${failed.id}')));
        await tester.pumpAndSettle();

        expect(find.text('证书校验失败'), findsOneWidget);
        expect(find.text('网页安全证书校验失败，已阻止加载'), findsOneWidget);
        expect(find.text('https://expired.example.com/pay'), findsOneWidget);
        expect(find.textContaining('session=abc'), findsNothing);
        expect(tester.takeException(), isNull);
      });
    });
  }

  group('browser 截图、标签列表、流式扫描与编排联动', () {
    testWidgets('screenshot 展开展示尺寸与图片预览，tabs 展示标签清单，close 展示关闭摘要', (
      tester,
    ) async {
      final tempDir = Directory.systemTemp.createTempSync('phase_browser_ui_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final pngFile = File('${tempDir.path}/shot.png');
      // 合法 1x1 PNG 像素图
      pngFile.writeAsBytesSync(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
        ),
      );
      final attachment = Attachment(
        id: 'att-shot-1',
        kind: AttachmentKind.image,
        name: 'browser-shot.png',
        mimeType: 'image/png',
        size: pngFile.lengthSync(),
        localPath: pngFile.path,
        sha256: 'sha-shot',
        width: 412,
        height: 820,
        createdAt: DateTime(2026, 12, 8),
      );

      final shotRecord = makeRecord(
        id: 'shot-1',
        arguments: const {'action': 'screenshot'},
        artifacts: const ['att-shot-1'],
        result: jsonEncode({
          'action': 'screenshot',
          'tabId': 'tab_1',
          'url': 'https://example.com/board?key=1',
          'title': '看板页',
          'width': 412,
          'height': 820,
          'artifactId': 'att-shot-1',
        }),
      );

      await tester.pumpWidget(
        buildHarness(
          width: 320,
          child: ToolCard(record: shotRecord, artifacts: [attachment]),
        ),
      );
      await tester.pump();
      expect(find.text('截取网页画面'), findsOneWidget);
      expect(find.text('412×820'), findsOneWidget);

      await tester.runAsync(
        () => precacheImage(
          ResizeImage(FileImage(pngFile), width: 600),
          tester.element(find.byType(Scaffold)),
        ),
      );
      await tester.tap(find.byKey(ValueKey('tool-toggle-${shotRecord.id}')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('tool-screenshot-att-shot-1')),
        findsOneWidget,
      );
      expect(find.text('https://example.com/board'), findsOneWidget);
      expect(find.textContaining('key=1'), findsNothing);

      // tabs 卡片
      final tabsRecord = makeRecord(
        id: 'tabs-1',
        arguments: const {'action': 'tabs'},
        result: jsonEncode({
          'action': 'tabs',
          'activeTabId': 'tab_1',
          'tabs': [
            {
              'tabId': 'tab_1',
              'url': 'https://example.com/home?auth=1',
              'title': '首页',
              'active': true,
              'canGoBack': false,
              'canGoForward': false,
              'loading': false,
            },
          ],
        }),
      );
      await tester.pumpWidget(
        buildHarness(child: ToolCard(record: tabsRecord)),
      );
      await tester.pump();
      await tester.tap(find.byKey(ValueKey('tool-toggle-${tabsRecord.id}')));
      await tester.pumpAndSettle();
      expect(find.text('首页'), findsOneWidget);
      expect(find.text('当前'), findsOneWidget);
      expect(find.text('https://example.com/home'), findsOneWidget);
      expect(find.textContaining('auth=1'), findsNothing);

      // close 卡片
      final closeRecord = makeRecord(
        id: 'close-1',
        arguments: const {'action': 'close', 'all': true},
        result: jsonEncode({
          'action': 'close',
          'closedCount': 2,
          'remainingTabs': 0,
        }),
      );
      await tester.pumpWidget(
        buildHarness(child: ToolCard(record: closeRecord)),
      );
      await tester.pump();
      expect(find.text('关闭全部标签'), findsOneWidget);
      expect(find.text('关闭 2 个'), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('tool-toggle-${closeRecord.id}')));
      await tester.pumpAndSettle();
      expect(find.textContaining('已关闭 2 个浏览器标签'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    test('StreamingToolArgumentScanner 与 stitchKindForTool 同步浏览器语义', () {
      final scanner = StreamingToolArgumentScanner();
      scanner.addFragment(
        '{"action":"navigate","url":"https://u:p@example.com/docs?token=secret"}',
      );
      final preview = scanner.snapshot(toolName: 'browser', isMcp: false);
      expect(preview.target, '打开 · example.com/docs');
      expect(preview.target, isNot(contains('token=secret')));
      expect(preview.target, isNot(contains('navigate')));

      final backScanner = StreamingToolArgumentScanner();
      backScanner.addFragment('{"action":"navigate","direction":"back"}');
      expect(
        backScanner.snapshot(toolName: 'browser', isMcp: false).target,
        '后退',
      );

      expect(
        stitchKindForTool(
          'browser',
          record: makeRecord(arguments: const {'action': 'snapshot'}),
        ),
        StitchKind.read,
      );
      expect(
        stitchKindForTool(
          'browser',
          record: makeRecord(arguments: const {'action': 'screenshot'}),
        ),
        StitchKind.read,
      );
      expect(
        stitchKindForTool(
          'browser',
          record: makeRecord(arguments: const {'action': 'tabs'}),
        ),
        StitchKind.read,
      );
      expect(
        stitchKindForTool(
          'browser',
          record: makeRecord(
            arguments: const {'action': 'navigate', 'url': 'https://a.test'},
          ),
        ),
        StitchKind.act,
      );
    });
  });
}
