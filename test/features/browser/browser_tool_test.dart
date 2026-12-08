import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/permission_mode.dart';
import 'package:phase/data/models/tool_permission.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/models/tool_source.dart';
import 'package:phase/features/browser/browser_api.g.dart';
import 'package:phase/features/browser/browser_driver.dart';
import 'package:phase/features/browser/browser_tool.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/tools/tool_permission_policy.dart';

void main() {
  late Directory tempDir;
  late _FakeBrowserDriver driver;
  late _FakeToolStorage storage;

  const validPng = <int>[
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, // PNG signature
    0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, // IHDR header
    0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
    0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
    0x89,
  ];

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('phase_browser_tool_test_');
    driver = _FakeBrowserDriver();
    storage = _FakeToolStorage(tempDir.path);
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  ToolContext makeContext({String conversationId = 'conv-1'}) => ToolContext(
    conversationId: conversationId,
    runId: 'run-1',
    toolCallId: 'call-1',
    storage: storage,
    attachments: const [],
  );

  group('BrowserTool 主流程', () {
    test('navigate 支持网址导航与历史方向导航，并返回结构化标签状态', () async {
      final tool = BrowserTool(() => driver);
      driver.nextNavigate = BrowserResult(
        ok: true,
        tab: BrowserTabInfo(
          tabId: 'tab_1',
          url: 'https://example.com/docs',
          title: 'Example Docs',
          active: true,
          canGoBack: false,
          canGoForward: false,
          loading: false,
        ),
      );

      final outcome = await tool.execute(
        const {
          'action': 'navigate',
          'url': 'https://example.com/docs',
          'newTab': true,
          'description': '打开示例文档',
        },
        makeContext(),
        RunCancellation(),
      );

      expect(outcome.ok, isTrue);
      expect(driver.lastNavigateRequest?.ownerId, 'conv-1');
      expect(driver.lastNavigateRequest?.url, 'https://example.com/docs');
      expect(driver.lastNavigateRequest?.newTab, isTrue);
      expect(
        driver.lastNavigateRequest?.direction,
        BrowserNavigationDirection.url,
      );

      final decoded = jsonDecode(outcome.content) as Map<String, dynamic>;
      expect(decoded['action'], 'navigate');
      expect(decoded['tabId'], 'tab_1');
      expect(decoded['title'], 'Example Docs');
      expect(decoded['url'], 'https://example.com/docs');

      // 历史后退
      driver.nextNavigate = BrowserResult(
        ok: true,
        tab: BrowserTabInfo(
          tabId: 'tab_1',
          url: 'https://example.com/',
          title: 'Home',
          active: true,
          canGoBack: false,
          canGoForward: true,
          loading: false,
        ),
      );
      final back = await tool.execute(
        const {'action': 'navigate', 'direction': 'back'},
        makeContext(),
        RunCancellation(),
      );
      expect(back.ok, isTrue);
      expect(
        driver.lastNavigateRequest?.direction,
        BrowserNavigationDirection.back,
      );
      final backJson = jsonDecode(back.content) as Map<String, dynamic>;
      expect(backJson['direction'], 'back');
      expect(backJson['canGoForward'], isTrue);
    });

    test('snapshot 返回正文、交互元素与视口滚动指标', () async {
      final tool = BrowserTool(() => driver);
      driver.nextSnapshot = BrowserResult(
        ok: true,
        snapshot: BrowserSnapshot(
          tabId: 'tab_1',
          url: 'https://example.com/search',
          title: '搜索页',
          text: '主体正文内容',
          textTruncated: false,
          elements: [
            BrowserInteractiveElement(
              ref: 'e1',
              tag: 'input',
              role: 'searchbox',
              name: '搜索',
              value: 'phase',
              inputType: 'search',
              disabled: false,
            ),
            BrowserInteractiveElement(
              ref: 'e2',
              tag: 'button',
              role: 'button',
              name: '提交',
              disabled: false,
            ),
          ],
          elementsTruncated: true,
          totalElements: 10,
          scrollY: 120,
          scrollHeight: 2400,
          viewportWidth: 412,
          viewportHeight: 820,
          canGoBack: true,
          canGoForward: false,
        ),
      );

      final outcome = await tool.execute(
        const {'action': 'snapshot', 'maxChars': 4000, 'maxElements': 20},
        makeContext(),
        RunCancellation(),
      );

      expect(outcome.ok, isTrue);
      expect(driver.lastSnapshotRequest?.maxChars, 4000);
      expect(driver.lastSnapshotRequest?.maxElements, 20);
      final decoded = jsonDecode(outcome.content) as Map<String, dynamic>;
      expect(decoded['action'], 'snapshot');
      expect(decoded['text'], '主体正文内容');
      expect(decoded['totalElements'], 10);
      expect(decoded['elementsTruncated'], isTrue);
      expect((decoded['elements'] as List).length, 2);
      expect((decoded['elements'] as List)[0]['ref'], 'e1');
      expect((decoded['viewport'] as Map)['width'], 412);
    });

    test('screenshot 校验 PNG、登记会话图片产物并清理临时截图文件', () async {
      final shotFile = File('${tempDir.path}/raw_shot.png');
      await shotFile.writeAsBytes(validPng);

      final tool = BrowserTool(() => driver, supportsImages: true);
      driver.nextScreenshot = BrowserResult(
        ok: true,
        tab: BrowserTabInfo(
          tabId: 'tab_1',
          url: 'https://example.com/page',
          title: '示例页',
          active: true,
          canGoBack: false,
          canGoForward: false,
          loading: false,
        ),
        screenshotPath: shotFile.path,
        screenshotWidth: 784,
        screenshotHeight: 1568,
      );

      final outcome = await tool.execute(
        const {'action': 'screenshot'},
        makeContext(),
        RunCancellation(),
      );

      expect(outcome.ok, isTrue);
      expect(outcome.artifacts, hasLength(1));
      expect(storage.registeredBytes, hasLength(1));
      expect(storage.registeredBytes.single.mimeType, 'image/png');
      expect(storage.registeredBytes.single.bytes, validPng);
      // 临时截图文件必须被清理。
      expect(await shotFile.exists(), isFalse);

      final decoded = jsonDecode(outcome.content) as Map<String, dynamic>;
      expect(decoded['action'], 'screenshot');
      expect(decoded['width'], 784);
      expect(decoded['height'], 1568);
      expect(decoded['artifactId'], outcome.artifacts.single);
    });

    test('tabs 与 close 正确回传标签清单与关闭数量', () async {
      final tool = BrowserTool(() => driver);
      driver.nextTabs = BrowserResult(
        ok: true,
        tab: BrowserTabInfo(
          tabId: 'tab_2',
          url: 'https://example.com/b',
          title: 'B',
          active: true,
          canGoBack: false,
          canGoForward: false,
          loading: false,
        ),
        tabs: [
          BrowserTabInfo(
            tabId: 'tab_1',
            url: 'https://example.com/a',
            title: 'A',
            active: false,
            canGoBack: false,
            canGoForward: false,
            loading: false,
          ),
          BrowserTabInfo(
            tabId: 'tab_2',
            url: 'https://example.com/b',
            title: 'B',
            active: true,
            canGoBack: false,
            canGoForward: false,
            loading: false,
          ),
        ],
      );

      final tabsOutcome = await tool.execute(
        const {'action': 'tabs'},
        makeContext(),
        RunCancellation(),
      );
      expect(tabsOutcome.ok, isTrue);
      final tabsJson = jsonDecode(tabsOutcome.content) as Map<String, dynamic>;
      expect(tabsJson['activeTabId'], 'tab_2');
      expect((tabsJson['tabs'] as List).length, 2);

      driver.nextClose = BrowserResult(
        ok: true,
        tabs: const [],
        closedCount: 2,
      );
      final closeOutcome = await tool.execute(
        const {'action': 'close', 'all': true},
        makeContext(),
        RunCancellation(),
      );
      expect(closeOutcome.ok, isTrue);
      expect(driver.lastCloseRequest?.closeAll, isTrue);
      final closeJson =
          jsonDecode(closeOutcome.content) as Map<String, dynamic>;
      expect(closeJson['closedCount'], 2);
      expect(closeJson['remainingTabs'], 0);
    });
  });

  group('BrowserTool 参数校验、异常与边界路径', () {
    test('拒绝非法协议、认证信息 URL、互斥参数与超界参数', () {
      final tool = BrowserTool(() => driver);

      for (final invalid in [
        <String, dynamic>{},
        {'action': 'click'},
        {'action': 'navigate'},
        {'action': 'navigate', 'url': 'https://a.test', 'direction': 'back'},
        {'action': 'navigate', 'url': 'file:///etc/passwd'},
        {'action': 'navigate', 'url': 'javascript:alert(1)'},
        {'action': 'navigate', 'url': 'content://provider/1'},
        {'action': 'navigate', 'url': 'https://user:secret@example.com'},
        {'action': 'navigate', 'direction': 'reload', 'newTab': true},
        {'action': 'snapshot', 'maxChars': 100},
        {'action': 'snapshot', 'maxElements': 200},
        {'action': 'snapshot', 'url': 'https://a.test'},
        {'action': 'close', 'tabId': 'tab_1', 'all': true},
        {'action': 'tabs', 'tabId': 'tab_1'},
        {'action': 'tabs', 'description': 'bad\u0000desc'},
        {'action': 'navigate', 'url': 'https://a.test', 'timeoutMs': 1000},
      ]) {
        expect(
          tool.validateArguments(invalid),
          isNotNull,
          reason: '应拒绝无效参数: $invalid',
        );
      }
    });

    test('模型不支持图片输入时拒绝 screenshot 且不调用宿主', () async {
      final tool = BrowserTool(() => driver, supportsImages: false);
      final outcome = await tool.execute(
        const {'action': 'screenshot'},
        makeContext(),
        RunCancellation(),
      );
      expect(outcome.ok, isFalse);
      expect(outcome.errorCode, 'unsupportedModelCapability');
      expect(driver.screenshotCallCount, 0);
    });

    test('非 PNG 截图文件返回失败并仍清理临时文件', () async {
      final badFile = File('${tempDir.path}/corrupt.bin');
      await badFile.writeAsBytes(utf8.encode('not-a-png'));

      final tool = BrowserTool(() => driver);
      driver.nextScreenshot = BrowserResult(
        ok: true,
        screenshotPath: badFile.path,
      );
      final outcome = await tool.execute(
        const {'action': 'screenshot'},
        makeContext(),
        RunCancellation(),
      );
      expect(outcome.ok, isFalse);
      expect(outcome.errorCode, 'screenshotFailed');
      expect(await badFile.exists(), isFalse);
    });

    test('宿主失败码与取消信号正确透传', () async {
      final tool = BrowserTool(() => driver);
      driver.nextNavigate = BrowserResult(
        ok: false,
        errorCode: 'sslError',
        errorMessage: '证书校验失败',
      );
      final ssl = await tool.execute(
        const {'action': 'navigate', 'url': 'https://bad-ssl.test'},
        makeContext(),
        RunCancellation(),
      );
      expect(ssl.ok, isFalse);
      expect(ssl.errorCode, 'sslError');
      expect(ssl.content, contains('证书'));

      final cancelled = RunCancellation()..cancel();
      await expectLater(
        tool.execute(const {'action': 'tabs'}, makeContext(), cancelled),
        throwsA(isA<ToolCancelled>()),
      );
    });

    test('describeAction 与 URL 脱敏剥离查询串和认证信息', () {
      final tool = BrowserTool(() => driver);
      final desc = tool.describeAction(const {
        'action': 'navigate',
        'url': 'https://alice:pw@example.com/app/home?token=secret#frag',
      });
      expect(desc, contains('https://example.com/app/home'));
      expect(desc, isNot(contains('token=secret')));
      expect(desc, isNot(contains('alice:pw')));
    });
  });

  group('BrowserTool 按动作权限策略', () {
    test('审批模式下 navigate 询问，只读/关闭动作默认允许；显式动作规则可覆盖', () {
      final tool = BrowserTool(() => driver);

      final navBasic = evaluateToolPermission(
        mode: PermissionMode.basic,
        tool: tool,
        arguments: const {'action': 'navigate', 'url': 'https://example.com'},
        snapshotPolicy: ToolPolicy.ask,
      );
      expect(navBasic.policy, ToolPolicy.ask);
      expect(navBasic.request.action, 'navigate');
      expect(navBasic.request.effects, contains(ToolEffect.networkRequest));

      for (final readAction in const [
        'snapshot',
        'screenshot',
        'tabs',
        'close',
      ]) {
        final decision = evaluateToolPermission(
          mode: PermissionMode.basic,
          tool: tool,
          arguments: {'action': readAction},
          snapshotPolicy: ToolPolicy.ask,
        );
        expect(
          decision.policy,
          ToolPolicy.allow,
          reason: '$readAction 在审批模式应默认放行',
        );
        expect(decision.request.action, readAction);
        expect(decision.request.effects, contains(ToolEffect.informationRead));
      }

      const denyNavigate = ToolPermissionRule(
        sourceKind: ToolSourceKind.builtIn,
        sourceId: 'builtIn',
        toolName: 'browser',
        action: 'navigate',
        policy: ToolPolicy.deny,
      );
      final denied = evaluateToolPermission(
        mode: PermissionMode.fullAccess,
        tool: tool,
        arguments: const {'action': 'navigate', 'url': 'https://example.com'},
        snapshotPolicy: ToolPolicy.allow,
        rules: const [denyNavigate],
      );
      expect(denied.policy, ToolPolicy.deny);

      const allowNavigate = ToolPermissionRule(
        sourceKind: ToolSourceKind.builtIn,
        sourceId: 'builtIn',
        toolName: 'browser',
        action: 'navigate',
        policy: ToolPolicy.allow,
      );
      final allowed = evaluateToolPermission(
        mode: PermissionMode.basic,
        tool: tool,
        arguments: const {'action': 'navigate', 'url': 'https://example.com'},
        snapshotPolicy: ToolPolicy.ask,
        rules: const [allowNavigate],
      );
      expect(allowed.policy, ToolPolicy.allow);
    });
  });
}

class _FakeBrowserDriver implements BrowserDriver {
  BrowserNavigateRequest? lastNavigateRequest;
  BrowserSnapshotRequest? lastSnapshotRequest;
  BrowserCloseRequest? lastCloseRequest;
  int screenshotCallCount = 0;

  BrowserResult nextNavigate = BrowserResult(ok: true);
  BrowserResult nextSnapshot = BrowserResult(ok: true);
  BrowserResult nextScreenshot = BrowserResult(ok: true);
  BrowserResult nextTabs = BrowserResult(ok: true);
  BrowserResult nextClose = BrowserResult(ok: true);

  @override
  Stream<BrowserDriverEvent> get events => const Stream.empty();

  @override
  Future<BrowserResult> navigate(
    BrowserNavigateRequest request,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    lastNavigateRequest = request;
    return nextNavigate;
  }

  @override
  Future<BrowserResult> snapshot(
    BrowserSnapshotRequest request,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    lastSnapshotRequest = request;
    return nextSnapshot;
  }

  @override
  Future<BrowserResult> screenshot(
    BrowserScreenshotRequest request,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    screenshotCallCount++;
    return nextScreenshot;
  }

  @override
  Future<BrowserResult> listTabs(String ownerId) async => nextTabs;

  @override
  Future<BrowserResult> createTab(BrowserCreateTabRequest request) async =>
      BrowserResult(ok: true);

  @override
  Future<BrowserResult> selectTab(BrowserTabActionRequest request) async =>
      BrowserResult(ok: true);

  @override
  Future<BrowserResult> stopLoading(BrowserTabActionRequest request) async =>
      BrowserResult(ok: true);

  @override
  Future<BrowserResult> setDesktopMode(BrowserTabActionRequest request) async =>
      BrowserResult(ok: true);

  @override
  Future<BrowserResult> close(BrowserCloseRequest request) async {
    lastCloseRequest = request;
    return nextClose;
  }

  @override
  Future<void> releaseOwner(String ownerId) async {}
}

class _FakeToolStorage implements ToolStorage {
  _FakeToolStorage(this.root);

  final String root;
  final List<({String name, String mimeType, List<int> bytes})>
  registeredBytes = [];

  @override
  String artifactsDirectory(String conversationId) => '$root/$conversationId';

  @override
  Future<List<Attachment>> attachments(String conversationId) async => const [];

  @override
  Future<Attachment> registerArtifact({
    required String conversationId,
    required String path,
    required String name,
    String? sha256,
    String? extractedTextPath,
    String? extractionError,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<Attachment> registerBytes({
    required String conversationId,
    required String name,
    required String mimeType,
    required List<int> bytes,
  }) async {
    registeredBytes.add((name: name, mimeType: mimeType, bytes: bytes));
    final id = 'att-${registeredBytes.length}';
    return Attachment(
      id: id,
      kind: AttachmentKind.image,
      name: name,
      mimeType: mimeType,
      size: bytes.length,
      localPath: '$root/$name',
      sha256: 'sha-$id',
      createdAt: DateTime(2026, 12, 8),
    );
  }
}
