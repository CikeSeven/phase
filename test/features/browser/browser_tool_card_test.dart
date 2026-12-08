import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/features/browser/workbench/workbench_panel.dart';
import 'package:phase/features/chat/streaming_tool_argument_scanner.dart';
import 'package:phase/features/chat/tool_confirmation_sheet.dart';
import 'package:phase/features/chat/turn_choreography.dart';
import 'package:phase/features/tools/tool_card.dart';
import 'package:phase/features/tools/tool_executor.dart';
import 'package:phase/features/tools/tool_presentation.dart';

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

      testWidgets('交互动作 click/type(密码隐藏)/console 与元素未找到诊断渲染完整且无泄漏', (
        tester,
      ) async {
        const secretPwd = 'TopSecretPwd#2026';

        // 1. 密码输入确认预览严格遮蔽
        final pwdConfirm = makeRecord(
          id: 'type-pwd-confirm',
          status: ToolCallStatus.awaitingConfirmation,
          arguments: const {
            'action': 'type',
            'ref': 'e2',
            'text': secretPwd,
            'submit': true,
            'description': '输入账号密码并登录',
          },
        );
        await tester.pumpWidget(
          buildHarness(
            dark: dark,
            width: 320,
            child: ToolCard(record: pwdConfirm),
          ),
        );
        await tester.pump();
        expect(find.text('填写网页内容'), findsWidgets);
        expect(find.text('提交表单'), findsOneWidget);
        expect(find.textContaining('密码内容（已隐藏'), findsOneWidget);
        expect(find.textContaining(secretPwd), findsNothing);
        expect(find.text('type'), findsNothing);

        // 2. click 成功回执卡片
        final clickDone = makeRecord(
          id: 'click-done',
          arguments: const {'action': 'click', 'ref': 'e4'},
          result: jsonEncode({
            'action': 'click',
            'tabId': 'tab_1',
            'url': 'https://example.com/orders?token=secret',
            'title': '订单列表',
            'ref': 'e4',
            'targetName': '立即查询',
            'navigated': true,
          }),
        );
        await tester.pumpWidget(
          buildHarness(
            dark: dark,
            width: 320,
            child: ToolCard(record: clickDone),
          ),
        );
        await tester.pump();
        expect(find.text('点击网页元素'), findsOneWidget);
        expect(find.text('「立即查询」'), findsOneWidget);
        expect(find.text('已跳转'), findsOneWidget);
        await tester.tap(find.byKey(ValueKey('tool-toggle-${clickDone.id}')));
        await tester.pumpAndSettle();
        expect(find.text('e4'), findsOneWidget);
        expect(find.text('立即查询'), findsOneWidget);
        expect(find.text('https://example.com/orders'), findsOneWidget);
        expect(find.textContaining('token=secret'), findsNothing);
        expect(find.text('click'), findsNothing);

        // 3. console 日志视图
        final consoleDone = makeRecord(
          id: 'console-done',
          arguments: const {'action': 'console', 'level': 'warn'},
          result: jsonEncode({
            'action': 'console',
            'tabId': 'tab_1',
            'level': 'warn',
            'total': 2,
            'entries': [
              {
                'level': 'error',
                'message': 'Uncaught TypeError: null ref',
                'source': 'https://example.com/main.js',
                'lineNumber': 88,
                'timestampMs': 1700000000000,
              },
              {
                'level': 'warn',
                'message': 'Deprecated API called',
                'timestampMs': 1700000001000,
              },
            ],
          }),
        );
        await tester.pumpWidget(
          buildHarness(
            dark: dark,
            width: 320,
            child: ToolCard(record: consoleDone),
          ),
        );
        await tester.pump();
        expect(find.text('查看控制台日志'), findsOneWidget);
        expect(find.text('2 条日志'), findsWidgets);
        await tester.tap(find.byKey(ValueKey('tool-toggle-${consoleDone.id}')));
        await tester.pumpAndSettle();
        expect(find.text('错误'), findsOneWidget);
        expect(find.text('警告'), findsOneWidget);
        expect(find.textContaining('Uncaught TypeError'), findsOneWidget);
        expect(find.text('example.com/main.js:88'), findsOneWidget);

        // 4. elementNotFound 结构化失败诊断
        final notFound = makeRecord(
          id: 'click-not-found',
          status: ToolCallStatus.failed,
          errorCode: 'elementNotFound',
          arguments: const {'action': 'click', 'ref': 'e99'},
          result: '未找到引用元素 e99，请重新 snapshot 获取最新引用',
        );
        await tester.pumpWidget(
          buildHarness(
            dark: dark,
            width: 320,
            child: ToolCard(record: notFound),
          ),
        );
        await tester.pump();
        await tester.tap(find.byKey(ValueKey('tool-toggle-${notFound.id}')));
        await tester.pumpAndSettle();
        expect(find.text('未找到页面元素'), findsOneWidget);
        expect(find.textContaining('重新读取网页快照'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets('eval/download/upload 确认预览、完成卡片与失败诊断渲染完整且无泄漏', (
        tester,
      ) async {
        // 1. eval 确认预览（显示脚本代码与「单次确认」徽章）
        final evalConfirm = makeRecord(
          id: 'eval-confirm',
          status: ToolCallStatus.awaitingConfirmation,
          arguments: const {
            'action': 'eval',
            'script': 'document.querySelectorAll("article").length',
          },
        );
        await tester.pumpWidget(
          buildHarness(
            dark: dark,
            width: 320,
            child: ToolCard(record: evalConfirm),
          ),
        );
        await tester.pump();
        expect(find.text('执行网页脚本'), findsWidgets);
        expect(find.text('单次确认'), findsOneWidget);
        expect(find.textContaining('querySelectorAll'), findsOneWidget);

        // 2. eval 完成回执
        final evalDone = makeRecord(
          id: 'eval-done',
          arguments: const {'action': 'eval', 'script': 'document.title'},
          result: jsonEncode({
            'action': 'eval',
            'tabId': 'tab_1',
            'valueType': 'string',
            'value': 'Phase Docs',
          }),
        );
        await tester.pumpWidget(
          buildHarness(
            dark: dark,
            width: 320,
            child: ToolCard(record: evalDone),
          ),
        );
        await tester.pump();
        await tester.tap(find.byKey(ValueKey('tool-toggle-${evalDone.id}')));
        await tester.pumpAndSettle();
        expect(find.text('页面脚本返回值'), findsOneWidget);
        expect(find.text('文本'), findsOneWidget);
        expect(find.text('Phase Docs'), findsOneWidget);

        // 3. download 完成回执（脱敏 URL + 工作区路径 + 大小）
        final dlDone = makeRecord(
          id: 'dl-done',
          arguments: const {
            'action': 'download',
            'url': 'https://example.com/files/spec.pdf?token=leak123',
          },
          result: jsonEncode({
            'action': 'download',
            'tabId': 'tab_1',
            'url': 'https://example.com/files/spec.pdf',
            'savedTo': 'workspace',
            'path': 'downloads/spec.pdf',
            'fileName': 'spec.pdf',
            'mimeType': 'application/pdf',
            'size': 2048,
          }),
        );
        await tester.pumpWidget(
          buildHarness(
            dark: dark,
            width: 320,
            child: ToolCard(record: dlDone),
          ),
        );
        await tester.pump();
        expect(find.text('下载网页文件'), findsOneWidget);
        expect(find.text('2.0 KB'), findsOneWidget);
        await tester.tap(find.byKey(ValueKey('tool-toggle-${dlDone.id}')));
        await tester.pumpAndSettle();
        expect(find.text('已保存到工作区：downloads/spec.pdf'), findsOneWidget);
        expect(find.textContaining('token=leak123'), findsNothing);

        // 4. upload 确认预览与失败诊断
        final upConfirm = makeRecord(
          id: 'up-confirm',
          status: ToolCallStatus.awaitingConfirmation,
          arguments: const {
            'action': 'upload',
            'ref': 'e7',
            'path': 'docs/resume.pdf',
          },
        );
        await tester.pumpWidget(
          buildHarness(
            dark: dark,
            width: 320,
            child: ToolCard(record: upConfirm),
          ),
        );
        await tester.pump();
        expect(find.text('上传本地文件'), findsWidgets);
        expect(find.text('外发文件'), findsOneWidget);
        expect(find.text('向网页文件框 e7 上传 docs/resume.pdf'), findsOneWidget);

        final notFileErr = makeRecord(
          id: 'up-err',
          status: ToolCallStatus.failed,
          errorCode: 'notFileInput',
          arguments: const {'action': 'upload', 'ref': 'e2', 'path': 'a.txt'},
          result: '目标元素不是文件选择框（input[type=file]）',
        );
        await tester.pumpWidget(
          buildHarness(
            dark: dark,
            width: 320,
            child: ToolCard(record: notFileErr),
          ),
        );
        await tester.pump();
        await tester.tap(find.byKey(ValueKey('tool-toggle-${notFileErr.id}')));
        await tester.pumpAndSettle();
        expect(find.text('目标不是文件上传框'), findsOneWidget);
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
      expect(
        stitchKindForTool(
          'browser',
          record: makeRecord(arguments: const {'action': 'wait', 'ms': 300}),
        ),
        StitchKind.read,
      );
      expect(
        stitchKindForTool(
          'browser',
          record: makeRecord(arguments: const {'action': 'console'}),
        ),
        StitchKind.read,
      );
      expect(
        stitchKindForTool(
          'browser',
          record: makeRecord(arguments: const {'action': 'click', 'ref': 'e1'}),
        ),
        StitchKind.act,
      );

      final scrollScanner = StreamingToolArgumentScanner();
      scrollScanner.addFragment('{"action":"scroll","direction":"up"}');
      expect(
        scrollScanner.snapshot(toolName: 'browser', isMcp: false).target,
        '上滑',
      );

      final runApproved = makeRecord(
        arguments: const {'action': 'click', 'ref': 'e1'},
      ).copyWith(decision: ToolDecision.approvedForRun);
      expect(ToolPresentation.decisionLabel(runApproved), '允许本轮浏览器操作');
    });

    testWidgets('消息生成中 windowPreview 模式下浏览器卡片与底部「在工作台查看」按钮不被 108dp 截断', (
      tester,
    ) async {
      final records = <ToolCallRecord>[
        makeRecord(
          id: 'preview-nav',
          arguments: const {
            'action': 'navigate',
            'url': 'https://example.com/articles/long-path',
          },
          result: jsonEncode({
            'action': 'navigate',
            'tabId': 'tab_nav',
            'url': 'https://example.com/articles/long-path',
            'title': '示例长标题文章页面',
            'canGoBack': true,
            'canGoForward': true,
          }),
        ),
        makeRecord(
          id: 'preview-snap',
          arguments: const {'action': 'snapshot'},
          result: jsonEncode({
            'action': 'snapshot',
            'tabId': 'tab_snap',
            'url': 'https://example.com/docs',
            'title': '长文档快照',
            'text': List.filled(
              20,
              '这是一段很长的网页正文内容，用于验证预览态限高而不截断底部按钮。',
            ).join('\n'),
            'textTruncated': true,
            'elements': const [],
            'totalElements': 12,
          }),
        ),
        makeRecord(
          id: 'preview-click',
          arguments: const {'action': 'click', 'ref': 'e3'},
          result: jsonEncode({
            'action': 'click',
            'tabId': 'tab_click',
            'url': 'https://example.com/orders',
            'title': '订单详情',
            'ref': 'e3',
            'targetName': '查询订单状态',
            'navigated': true,
          }),
        ),
        makeRecord(
          id: 'preview-exec',
          status: ToolCallStatus.executing,
          arguments: const {
            'action': 'navigate',
            'url': 'https://example.com/loading',
            'tabId': 'tab_exec',
          },
        ),
      ];

      for (final record in records) {
        String? openedTab;
        await tester.pumpWidget(
          buildHarness(
            width: 340,
            child: WorkbenchHostScope(
              onOpenWorkbench: ({tabId}) => openedTab = tabId,
              child: ToolCard(
                record: record,
                displayMode: ToolCardDisplayMode.windowPreview,
              ),
            ),
          ),
        );
        await tester.pump();

        final cardFinder = find.byType(ToolCard);
        final buttonFinder = find.byKey(
          const ValueKey('browser-open-in-workbench'),
        );
        expect(buttonFinder, findsOneWidget, reason: record.id);

        final cardRect = tester.getRect(cardFinder);
        final buttonRect = tester.getRect(buttonFinder);
        expect(
          buttonRect.height,
          greaterThanOrEqualTo(36.0),
          reason: record.id,
        );
        expect(
          buttonRect.bottom,
          lessThanOrEqualTo(cardRect.bottom + 0.5),
          reason: '${record.id} 底部「在工作台查看」不应超出 ToolCard 可视范围',
        );

        await tester.tap(buttonFinder);
        expect(openedTab, isNotNull, reason: record.id);
        expect(tester.takeException(), isNull, reason: record.id);
      }
    });
  });
}
