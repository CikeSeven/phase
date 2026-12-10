import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_motion.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/side_ask.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/models/workspace.dart';
import 'package:phase/data/repositories/side_ask_repository.dart';
import 'package:phase/features/browser/browser_api.g.dart';
import 'package:phase/features/browser/browser_driver.dart';
import 'package:phase/features/browser/browser_tool.dart';
import 'package:phase/features/browser/workbench/workbench_action_line_card.dart';
import 'package:phase/features/browser/workbench/workbench_controller.dart';
import 'package:phase/features/browser/workbench/workbench_drawer_overlay.dart';
import 'package:phase/features/browser/workbench/workbench_models.dart';
import 'package:phase/features/browser/workbench/workbench_panel.dart';
import 'package:phase/features/chat/chat_drawer_push_back.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/tools/tool_browser_panel.dart';
import 'package:phase/features/workspace/workspace_actions.dart';
import 'package:phase/core/widgets/icons/icons.dart';

import '../../support/qiaoyue_icon_finders.dart';

class _MemoryBrowserDriver implements BrowserDriver {
  final _events = StreamController<BrowserDriverEvent>.broadcast();
  final Map<String, List<BrowserTabInfo>> tabsByOwner = {};
  int _seq = 1;
  int createTabCount = 0;
  String? lastNavigatedUrl;
  BrowserClearDataRequest? lastClearDataRequest;

  void emitDownloadFinished(String ownerId, BrowserDownloadEvent event) {
    _events.add(BrowserDownloadFinishedEvent(ownerId: ownerId, event: event));
  }

  @override
  Stream<BrowserDriverEvent> get events => _events.stream;

  void dispose() {
    unawaited(_events.close());
  }

  @override
  Future<BrowserResult> createTab(BrowserCreateTabRequest request) async {
    createTabCount += 1;
    if (request.initialUrl != null) {
      lastNavigatedUrl = request.initialUrl;
    }
    final list = tabsByOwner.putIfAbsent(request.ownerId, () => []);
    for (final existing in list) {
      existing.active = false;
    }
    final tab = BrowserTabInfo(
      tabId: 'tab_${_seq++}',
      url: request.initialUrl ?? '',
      title: request.initialUrl == null ? '新标签页' : '示例页',
      active: true,
      canGoBack: false,
      canGoForward: false,
      loading: false,
    );
    list.add(tab);
    return BrowserResult(ok: true, tab: tab, tabs: List.of(list));
  }

  @override
  Future<BrowserResult> listTabs(String ownerId) async {
    final list = tabsByOwner[ownerId] ?? const <BrowserTabInfo>[];
    return BrowserResult(
      ok: true,
      tab: list.where((t) => t.active).firstOrNull,
      tabs: List.of(list),
    );
  }

  @override
  Future<BrowserResult> selectTab(BrowserTabActionRequest request) async {
    final list = tabsByOwner[request.ownerId] ?? const <BrowserTabInfo>[];
    for (final tab in list) {
      tab.active = tab.tabId == request.tabId;
    }
    return BrowserResult(
      ok: true,
      tab: list.where((t) => t.active).firstOrNull,
      tabs: List.of(list),
    );
  }

  @override
  Future<BrowserResult> navigate(
    BrowserNavigateRequest request,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    lastNavigatedUrl = request.url;
    final list = tabsByOwner.putIfAbsent(request.ownerId, () => []);
    final tab = list.isEmpty
        ? BrowserTabInfo(
            tabId: request.tabId ?? 'tab_${_seq++}',
            url: request.url ?? 'https://example.com',
            title: '书目检索',
            active: true,
            canGoBack: true,
            canGoForward: false,
            loading: false,
          )
        : list.firstWhere(
            (t) => t.tabId == request.tabId,
            orElse: () => list.first,
          );
    if (!list.contains(tab)) list.add(tab);
    if (request.url != null) {
      tab.url = request.url!;
      tab.title = '书目检索';
    }
    return BrowserResult(ok: true, tab: tab, tabs: List.of(list));
  }

  @override
  Future<BrowserResult> snapshot(
    BrowserSnapshotRequest request,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    return BrowserResult(
      ok: true,
      snapshot: BrowserSnapshot(
        tabId: request.tabId ?? 'tab_1',
        url: 'https://library.example.com/search',
        title: '书目检索',
        text: '宋词选注 可借 2 本',
        textTruncated: false,
        elements: const [],
        elementsTruncated: false,
        totalElements: 0,
        scrollY: 0,
        scrollHeight: 800,
        viewportWidth: 390,
        viewportHeight: 740,
        canGoBack: false,
        canGoForward: false,
      ),
    );
  }

  @override
  Future<BrowserResult> screenshot(
    BrowserScreenshotRequest request,
    RunCancellation cancellation,
  ) async => BrowserResult(ok: false, errorCode: 'unsupported');

  @override
  Future<BrowserResult> click(
    BrowserClickRequest request,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    return BrowserResult(
      ok: true,
      tab: BrowserTabInfo(
        tabId: request.tabId ?? 'tab_1',
        url: 'https://library.example.com/detail',
        title: '馆藏详情',
        active: true,
        canGoBack: true,
        canGoForward: false,
        loading: false,
      ),
      navigated: true,
      anchor: BrowserActionAnchor(
        normX: 0.72,
        normY: 0.42,
        normRectX: 0.62,
        normRectY: 0.38,
        normRectW: 0.2,
        normRectH: 0.08,
        targetName: '检索',
      ),
    );
  }

  @override
  Future<BrowserResult> type(
    BrowserTypeRequest request,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    final isPwd = request.ref == 'e_pwd';
    return BrowserResult(
      ok: true,
      tab: BrowserTabInfo(
        tabId: request.tabId ?? 'tab_1',
        url: 'https://library.example.com/search',
        title: '书目检索',
        active: true,
        canGoBack: false,
        canGoForward: false,
        loading: false,
      ),
      navigated: false,
      anchor: BrowserActionAnchor(
        normX: 0.45,
        normY: 0.22,
        normRectX: 0.1,
        normRectY: 0.18,
        normRectW: 0.7,
        normRectH: 0.08,
        targetName: isPwd ? '读者密码' : '书名检索框',
        isPassword: isPwd,
      ),
    );
  }

  @override
  Future<BrowserResult> select(
    BrowserSelectRequest request,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    return BrowserResult(
      ok: true,
      selectedValue: request.value ?? 'all',
      selectedLabel: request.label ?? '全部馆藏',
      anchor: BrowserActionAnchor(normX: 0.3, normY: 0.28, targetName: '馆藏类型'),
    );
  }

  @override
  Future<BrowserResult> scroll(
    BrowserScrollRequest request,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    return BrowserResult(
      ok: true,
      scrollY: 600,
      scrollHeight: 2400,
      viewportHeight: 740,
      movedPx: 600,
      atTop: false,
      atBottom: false,
      anchor: BrowserActionAnchor(
        normX: 0.84,
        normY: 0.72,
        normEndX: 0.84,
        normEndY: 0.26,
      ),
    );
  }

  @override
  Future<BrowserResult> wait(
    BrowserWaitRequest request,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    return BrowserResult(ok: true, matchedCondition: 'text', waitedMs: 120);
  }

  @override
  Future<BrowserResult> console(BrowserConsoleRequest request) async =>
      BrowserResult(ok: true, totalConsoleEntries: 0);

  @override
  Future<BrowserResult> eval(
    BrowserEvalRequest request,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    return BrowserResult(
      ok: true,
      evalValue: 'ok',
      evalValueType: 'string',
      evalTruncated: false,
    );
  }

  @override
  Future<BrowserResult> download(
    BrowserDownloadRequest request,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    return BrowserResult(ok: true);
  }

  @override
  Future<BrowserResult> upload(
    BrowserUploadRequest request,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    return BrowserResult(ok: true, uploadedFileName: request.fileName);
  }

  @override
  Future<BrowserResult> clearData(BrowserClearDataRequest request) async {
    lastClearDataRequest = request;
    return BrowserResult(ok: true);
  }

  @override
  Future<BrowserResult> stopLoading(BrowserTabActionRequest request) async =>
      BrowserResult(ok: true);

  @override
  Future<BrowserResult> setDesktopMode(BrowserTabActionRequest request) async =>
      BrowserResult(ok: true);

  @override
  Future<BrowserResult> close(BrowserCloseRequest request) async {
    final list = tabsByOwner[request.ownerId];
    if (list != null) {
      list.removeWhere((t) => t.tabId == request.tabId);
    }
    return BrowserResult(
      ok: true,
      tabs: List.of(list ?? const []),
      closedCount: 1,
    );
  }

  @override
  Future<void> releaseOwner(String ownerId) async {
    tabsByOwner.remove(ownerId);
  }
}

Future<ProviderContainer> _pumpWorkbench(
  WidgetTester tester, {
  required _MemoryBrowserDriver driver,
  String ownerId = 'conv-1',
  OwnerWorkbenchState? initialState,
  bool dark = false,
  Size viewport = const Size(390, 844),
  VoidCallback? onCollapse,
  String? conversationTitle = '查《宋词选注》借阅',
  String? workspaceId,
  String? workingDirectory,
  List<dynamic> extraOverrides = const [],
}) async {
  tester.view.physicalSize = viewport;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final container = ProviderContainer(
    overrides: [
      browserDriverProvider.overrideWithValue(driver),
      sideAskThreadsProvider(ownerId)
          .overrideWith((_) => Stream.value(const <SideAskThread>[])),
      ...extraOverrides.cast(),
    ],
  );
  addTearDown(container.dispose);

  if (initialState != null) {
    container
        .read(workbenchControllerProvider.notifier)
        .debugSetOwnerState(ownerId, initialState);
  }

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: dark ? AppTheme.dark() : AppTheme.light(),
        home: WorkbenchPanel(
          ownerId: ownerId,
          conversationTitle: conversationTitle,
          workspaceId: workspaceId,
          workingDirectory: workingDirectory,
          onCollapse: onCollapse ?? () {},
          viewportBuilder: (_, _, tab) => ColoredBox(
            key: ValueKey('fake-webview-${tab.id}'),
            color: Colors.white,
            child: Center(child: Text('WebView:${tab.displayTitle}')),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return container;
}

void main() {
  late _MemoryBrowserDriver driver;

  setUp(() {
    driver = _MemoryBrowserDriver();
  });

  tearDown(() {
    driver.dispose();
  });

  group('WorkbenchPanel 标签栏、占位页与深浅主题', () {
    testWidgets('新建标签菜单可新建浏览器、文件管理、侧问并切换与关闭', (tester) async {
      await _pumpWorkbench(
        tester,
        driver: driver,
        initialState: const OwnerWorkbenchState(
          ownerId: 'conv-1',
          tabs: [
            WorkbenchTab(
              id: 'tab_1',
              kind: WorkbenchTabKind.browser,
              title: '书目检索',
              url: 'https://library.example.com/search',
              nativeTabId: 'tab_1',
            ),
          ],
          activeTabId: 'tab_1',
        ),
      );

      expect(find.text('书目检索'), findsOneWidget);
      expect(find.text('library.example.com/search'), findsOneWidget);

      // 打开新建标签菜单，确认三项入口齐全
      await tester.tap(find.byKey(const ValueKey('workbench-add-tab-button')));
      await tester.pumpAndSettle();
      expect(find.text('浏览器'), findsOneWidget);
      expect(find.text('文件管理'), findsOneWidget);
      expect(find.text('侧问'), findsOneWidget);

      // 新建「文件管理」标签（未绑定工作区时展示空态引导）
      await tester.tap(find.byKey(const ValueKey('workbench-new-tab-files')));
      await tester.pumpAndSettle();
      expect(find.text('暂无会话工作区'), findsOneWidget);
      expect(find.text('尚无会话工作区'), findsOneWidget);
      expect(find.text('关闭标签'), findsOneWidget);

      // 再新建「侧问」标签（未发送消息时展示当前会话侧问列表/空态，输入栏真实可用）
      await tester.tap(find.byKey(const ValueKey('workbench-add-tab-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('workbench-new-tab-sideask')));
      await tester.pumpAndSettle();
      expect(find.text('基于当前对话 · 查《宋词选注》借阅'), findsOneWidget);
      expect(find.text('当前会话暂无侧问'), findsOneWidget);
      expect(find.text('侧问开发中'), findsNothing);
      expect(
        find.byKey(const ValueKey('workbench-sideask-input')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('workbench-sideask-send')),
        findsOneWidget,
      );

      // 切回「文件」并通过页面内「关闭标签」关闭
      await tester.tap(find.text('文件').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('workbench-files-close-tab')));
      await tester.pumpAndSettle();
      expect(find.text('暂无会话工作区'), findsNothing);
    });

    testWidgets('文件管理标签在绑定会话工作区时支持真实目录浏览、进入子目录与逐级返回', (tester) async {
      final workspace = Workspace(
        id: 'ws-1',
        name: '会话工作区',
        rootPath: '/tmp/ws-1',
        kind: WorkspaceKind.session,
        createdAt: DateTime(2026, 12, 8),
      );
      await _pumpWorkbench(
        tester,
        driver: driver,
        workspaceId: 'ws-1',
        extraOverrides: [
          workspaceProvider('ws-1').overrideWith((_) async => workspace),
          workspaceEntriesProvider('ws-1', '.').overrideWith(
            (_) => Stream.value(const [('docs', -1), ('notes.md', 512)]),
          ),
          workspaceEntriesProvider(
            'ws-1',
            'docs',
          ).overrideWith((_) => Stream.value(const [('docs/readme.txt', 128)])),
        ],
        initialState: const OwnerWorkbenchState(
          ownerId: 'conv-1',
          tabs: [
            WorkbenchTab(
              id: 'files_1',
              kind: WorkbenchTabKind.files,
              title: '文件',
            ),
          ],
          activeTabId: 'files_1',
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('docs'), findsOneWidget);
      expect(find.text('notes.md'), findsOneWidget);

      // 进入子目录后按系统返回应先退回根目录
      await tester.tap(find.text('docs'));
      await tester.pumpAndSettle();
      expect(find.text('readme.txt'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('notes.md'), findsOneWidget);
      expect(find.text('readme.txt'), findsNothing);

      // 排序菜单点击展开后，再次点击排序方式图标应关闭菜单
      final sortButton = find.byKey(
        const ValueKey('workspace-sort-menu-button'),
      );
      await tester.tap(sortButton);
      await tester.pumpAndSettle();
      expect(find.text('按大小降序 (大 → 小)'), findsOneWidget);

      await tester.tap(sortButton);
      await tester.pumpAndSettle();
      expect(find.text('按大小降序 (大 → 小)'), findsNothing);
    });

    testWidgets('展开新建标签菜单或浏览器更多菜单后按返回先关闭菜单，不关闭工作台', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final pushBack = ChatDrawerPushBackController();
      final workbenchDrawer = WorkbenchDrawerController();
      final container = ProviderContainer(
        overrides: [browserDriverProvider.overrideWithValue(driver)],
      );
      addTearDown(() {
        pushBack.dispose();
        workbenchDrawer.dispose();
        container.dispose();
      });

      container
          .read(workbenchControllerProvider.notifier)
          .debugSetOwnerState(
            'conv-1',
            const OwnerWorkbenchState(
              ownerId: 'conv-1',
              tabs: [
                WorkbenchTab(
                  id: 'tab_1',
                  kind: WorkbenchTabKind.browser,
                  title: '书目检索',
                  url: 'https://library.example.com/search',
                  nativeTabId: 'tab_1',
                ),
              ],
              activeTabId: 'tab_1',
            ),
          );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: ValueListenableBuilder<bool>(
              valueListenable: workbenchDrawer.isOpenListenable,
              builder: (context, isOpen, child) => PopScope<void>(
                canPop: !isOpen,
                onPopInvokedWithResult: (didPop, _) {
                  if (didPop || !isOpen) return;
                  if (ModalRoute.of(context)?.willHandlePopInternally ??
                      false) {
                    Navigator.of(context).pop();
                  } else {
                    workbenchDrawer.close();
                  }
                },
                child: child!,
              ),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  const Scaffold(body: Center(child: Text('聊天页'))),
                  WorkbenchDrawerOverlay(
                    controller: workbenchDrawer,
                    pushBackController: pushBack,
                    child: WorkbenchPanel(
                      ownerId: 'conv-1',
                      onCollapse: workbenchDrawer.close,
                      viewportBuilder: (_, _, tab) =>
                          ColoredBox(color: Colors.white, child: Text(tab.id)),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      workbenchDrawer.open();
      await tester.pumpAndSettle();
      expect(workbenchDrawer.isOpen, isTrue);

      Future<Object?> sendBack(String method, {double? progress}) async {
        final done = Completer<Object?>();
        const codec = StandardMethodCodec();
        final data = codec.encodeMethodCall(
          MethodCall(
            method,
            progress == null
                ? null
                : <String, Object?>{
                    'touchOffset': <double>[20, 300],
                    'progress': progress,
                    'swipeEdge': 0,
                  },
          ),
        );
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          SystemChannels.backGesture.name,
          data,
          (reply) =>
              done.complete(reply == null ? null : codec.decodeEnvelope(reply)),
        );
        return done.future;
      }

      // 1. 展开底部「新建标签」菜单 → 预测性返回提交只关闭菜单，工作台保持打开
      await tester.tap(find.byKey(const ValueKey('workbench-add-tab-button')));
      await tester.pumpAndSettle();
      expect(find.text('文件管理'), findsOneWidget);

      expect(await sendBack('startBackGesture', progress: 0), isFalse);
      await sendBack('commitBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('文件管理'), findsNothing);
      expect(workbenchDrawer.isOpen, isTrue);

      // 2. 展开浏览器「更多」菜单 → 预测性返回提交同样只关闭菜单，工作台保持打开
      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      expect(find.text('复制网址'), findsOneWidget);

      expect(await sendBack('startBackGesture', progress: 0), isFalse);
      await sendBack('commitBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('复制网址'), findsNothing);
      expect(workbenchDrawer.isOpen, isTrue);

      // 3. 菜单都已收起后再次按返回 → 正常关闭工作台
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(workbenchDrawer.isOpen, isFalse);
    });

    testWidgets('展示全部 4 种标签状态指示（操作中 / 等你操作 / 加载中 / 加载失败）', (tester) async {
      await _pumpWorkbench(
        tester,
        driver: driver,
        initialState: const OwnerWorkbenchState(
          ownerId: 'conv-1',
          tabs: [
            WorkbenchTab(
              id: 'tab_acting',
              kind: WorkbenchTabKind.browser,
              title: '书目检索',
              url: 'https://library.example.com/search',
              nativeTabId: 'tab_acting',
            ),
            WorkbenchTab(
              id: 'tab_loading',
              kind: WorkbenchTabKind.browser,
              title: '加载中',
              url: 'https://example.org',
              loading: true,
              progress: 0.6,
              nativeTabId: 'tab_loading',
            ),
            WorkbenchTab(
              id: 'tab_failed',
              kind: WorkbenchTabKind.browser,
              title: '无法打开',
              url: 'https://broken.example.org',
              errorMessage: '网络连接失败',
              nativeTabId: 'tab_failed',
            ),
          ],
          activeTabId: 'tab_acting',
          agentTabId: 'tab_acting',
          agentActing: true,
        ),
      );

      expect(
        find.byKey(const ValueKey('workbench-status-acting')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('workbench-progress-tab_loading')),
        findsOneWidget,
      );
      expect(find.byQiaoyueIcon(QiaoyueIcons.error), findsOneWidget);

      // 切到失败标签，看到失败兜底与重试按钮
      await tester.tap(find.byKey(const ValueKey('workbench-tab-tab_failed')));
      await tester.pump();
      expect(find.text('无法打开此网页'), findsOneWidget);
      expect(find.text('重新加载'), findsOneWidget);
    });

    testWidgets('地址栏遵循胶囊内嵌输入框规范：无内框线、44dp 高度、不触发密码键盘、支持一键清空与回车导航', (
      tester,
    ) async {
      await _pumpWorkbench(
        tester,
        driver: driver,
        initialState: const OwnerWorkbenchState(
          ownerId: 'conv-1',
          tabs: [
            WorkbenchTab(
              id: 'tab_1',
              kind: WorkbenchTabKind.browser,
              title: '书目检索',
              url: 'https://library.example.com/search',
              nativeTabId: 'tab_1',
            ),
          ],
          activeTabId: 'tab_1',
        ),
      );

      final pill = find.byKey(const ValueKey('workbench-address-pill'));
      expect(pill, findsOneWidget);
      expect(tester.getSize(pill).height, closeTo(44, 0.5));

      // 点击地址栏进入编辑态
      await tester.tap(pill);
      await tester.pump();

      final fieldFinder = find.byKey(
        const ValueKey('workbench-address-text-field'),
      );
      expect(fieldFinder, findsOneWidget);
      final field = tester.widget<TextField>(fieldFinder);
      final decoration = field.decoration!;
      expect(decoration.filled, isFalse);
      expect(decoration.border, InputBorder.none);
      expect(decoration.enabledBorder, InputBorder.none);
      expect(decoration.focusedBorder, InputBorder.none);
      expect(decoration.disabledBorder, InputBorder.none);
      expect(decoration.errorBorder, InputBorder.none);
      expect(decoration.focusedErrorBorder, InputBorder.none);
      expect(decoration.contentPadding, EdgeInsets.zero);
      // 严禁 enableSuggestions: false，避免 Android 输入法拉起密码键盘
      expect(field.enableSuggestions, isTrue);
      expect(field.textInputAction, TextInputAction.go);

      // 一键清空并输入新网址提交
      final clearBtn = find.byKey(const ValueKey('workbench-address-clear'));
      expect(clearBtn, findsOneWidget);
      await tester.tap(clearBtn);
      await tester.pump();
      expect(field.controller!.text, isEmpty);

      await tester.enterText(fieldFinder, 'example.org/docs');
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pump();
      expect(driver.lastNavigatedUrl, 'https://example.org/docs');
    });

    test('首次打开工作台与新建空白标签不触发原生 WebView 创建，直到真正导航才懒绑定并原地替换', () async {
      final container = ProviderContainer(
        overrides: [browserDriverProvider.overrideWithValue(driver)],
      );
      addTearDown(container.dispose);

      final workbench = container.read(workbenchControllerProvider.notifier);
      workbench.prepareInitialTab('conv-lazy');
      await workbench.ensureInitialized('conv-lazy');

      // 首次打开后立即可见一个空白标签，且未调用原生 createTab（零 WebView 冷启动开销）
      expect(driver.createTabCount, 0);
      final initialState = workbench.stateFor('conv-lazy');
      expect(initialState.tabs, hasLength(1));
      expect(initialState.tabs.first.nativeTabId, isNull);
      final localId = initialState.tabs.first.id;

      // 首次导航网址时懒创建原生标签并原地替换本地空白标签，不残留重复标签
      await workbench.navigateUrl('conv-lazy', localId, 'example.org/hello');
      expect(driver.createTabCount, 1);
      expect(driver.lastNavigatedUrl, 'https://example.org/hello');
      final afterNav = workbench.stateFor('conv-lazy');
      expect(afterNav.tabs, hasLength(1));
      expect(afterNav.tabs.first.nativeTabId, isNotNull);
      expect(afterNav.tabs.first.url, 'https://example.org/hello');
      expect(afterNav.activeTabId, afterNav.tabs.first.id);
    });

    testWidgets('非当前标签长按呼出菜单可关闭其他标签，窄屏 320dp 与墨纸深色模式零溢出', (tester) async {
      await _pumpWorkbench(
        tester,
        driver: driver,
        dark: true,
        viewport: const Size(320, 640),
        initialState: OwnerWorkbenchState(
          ownerId: 'conv-1',
          tabs: const [
            WorkbenchTab(
              id: 'tab_1',
              kind: WorkbenchTabKind.browser,
              title: '书目检索超长标题测试截断',
              url: 'https://library.example.com/search',
              nativeTabId: 'tab_1',
            ),
            WorkbenchTab(
              id: 'tab_2',
              kind: WorkbenchTabKind.files,
              title: '文件',
            ),
            WorkbenchTab(
              id: 'tab_3',
              kind: WorkbenchTabKind.sideAsk,
              title: '侧问',
            ),
          ],
          activeTabId: 'tab_1',
          agentTabId: 'tab_1',
          agentActing: true,
          sessionStartedAt: DateTime.now().subtract(
            const Duration(seconds: 42),
          ),
          steps: [
            WorkbenchActionStep(
              id: 's1',
              stepNumber: 3,
              label: '输入「宋词选注」',
              startedAt: DateTime.now().subtract(const Duration(seconds: 3)),
              durationMs: 600,
            ),
            WorkbenchActionStep(
              id: 's2',
              stepNumber: 4,
              label: '点击「检索」',
              startedAt: DateTime.now().subtract(const Duration(seconds: 1)),
            ),
          ],
          activeCue: const WorkbenchOperationCue(
            kind: WorkbenchCueKind.click,
            tabId: 'tab_1',
            stepNumber: 4,
            normalizedPoint: Offset(0.62, 0.34),
            normalizedRect: Rect.fromLTWH(0.08, 0.30, 0.84, 0.08),
            previousMarker: WorkbenchStepMarker(
              stepNumber: 3,
              normalizedPoint: Offset(0.90, 0.16),
            ),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.text('相月正在操作'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('workbench-overlay-click')),
        findsOneWidget,
      );
      expect(find.text('3'), findsOneWidget);
      expect(find.text('4'), findsOneWidget);

      // 长按非当前标签「文件」呼出上下文菜单并执行「关闭其他标签」（因含相月操作中的标签，需确认）
      await tester.longPress(find.byKey(const ValueKey('workbench-tab-tab_2')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('关闭其他标签'), findsOneWidget);
      await tester.tap(find.text('关闭其他标签'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('停止并关闭标签？'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('workbench-confirm-close-acting-tab')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byKey(const ValueKey('workbench-tab-tab_1')), findsNothing);
      expect(find.byKey(const ValueKey('workbench-tab-tab_3')), findsNothing);
      expect(find.byKey(const ValueKey('workbench-tab-tab_2')), findsOneWidget);
    });
  });

  group('操作可视化叠加层与操作线卡交互/动效契约', () {
    testWidgets('点击 / 输入（密码掩码）/ 滑动 / 读取页面 4 种操作可视化全部正确渲染', (tester) async {
      final container = await _pumpWorkbench(
        tester,
        driver: driver,
        initialState: const OwnerWorkbenchState(
          ownerId: 'conv-1',
          tabs: [
            WorkbenchTab(
              id: 'tab_1',
              kind: WorkbenchTabKind.browser,
              title: '书目检索',
              url: 'https://library.example.com/login',
              nativeTabId: 'tab_1',
            ),
          ],
          activeTabId: 'tab_1',
          agentTabId: 'tab_1',
          agentActing: true,
          activeCue: WorkbenchOperationCue(
            kind: WorkbenchCueKind.type,
            tabId: 'tab_1',
            stepNumber: 2,
            typingPreview: 'secret',
            isPassword: true,
          ),
        ),
      );

      expect(
        find.byKey(const ValueKey('workbench-overlay-type')),
        findsOneWidget,
      );
      expect(find.text('输入中'), findsOneWidget);
      expect(find.text('••••••'), findsOneWidget);
      expect(find.text('secret'), findsNothing);

      final notifier = container.read(workbenchControllerProvider.notifier);
      final base = container.read(workbenchControllerProvider)['conv-1']!;

      // 切换为滑动轨迹
      notifier.debugSetOwnerState(
        'conv-1',
        base.copyWith(
          activeCue: const WorkbenchOperationCue(
            kind: WorkbenchCueKind.scroll,
            tabId: 'tab_1',
            stepNumber: 3,
            normalizedPoint: Offset(0.85, 0.72),
            normalizedEndPoint: Offset(0.85, 0.25),
          ),
        ),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('workbench-overlay-scroll')),
        findsOneWidget,
      );

      // 切换为读取页面取景角标
      notifier.debugSetOwnerState(
        'conv-1',
        base.copyWith(
          activeCue: const WorkbenchOperationCue(
            kind: WorkbenchCueKind.readPage,
            tabId: 'tab_1',
            stepNumber: 4,
          ),
        ),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('workbench-overlay-readpage')),
        findsOneWidget,
      );
    });

    testWidgets('点击「接管操作」切换为等你操作，点击「继续，让相月接管」恢复运行；关闭操作中标签需确认', (tester) async {
      await _pumpWorkbench(
        tester,
        driver: driver,
        initialState: OwnerWorkbenchState(
          ownerId: 'conv-1',
          tabs: const [
            WorkbenchTab(
              id: 'tab_1',
              kind: WorkbenchTabKind.browser,
              title: '读者登录',
              url: 'https://library.example.com/login',
              nativeTabId: 'tab_1',
            ),
          ],
          activeTabId: 'tab_1',
          agentTabId: 'tab_1',
          agentActing: true,
          sessionStartedAt: DateTime.now(),
          steps: [
            WorkbenchActionStep(
              id: 's1',
              stepNumber: 1,
              label: '打开 library.example.com/login',
              startedAt: DateTime.now(),
            ),
          ],
        ),
      );

      // 先测试关闭正在操作的标签前必须弹确认框（设计稿 08 规则）
      await tester.tap(find.byKey(const ValueKey('workbench-close-tab_1')));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('停止并关闭标签？'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const ValueKey('workbench-tab-tab_1')), findsOneWidget);

      // 点击「接管操作」立即暂停相月，展示「等待操作 · 已暂停」与空心环状态
      await tester.tap(find.byKey(const ValueKey('workbench-action-takeover')));
      await tester.pump();
      expect(find.text('等待操作 · 已暂停'), findsOneWidget);
      expect(find.text('继续，让相月接管'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('workbench-status-awaiting')),
        findsOneWidget,
      );

      // 点击「继续，让相月接管」恢复操作中状态
      await tester.tap(find.byKey(const ValueKey('workbench-action-resume')));
      await tester.pump();
      expect(find.text('相月正在操作'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('workbench-status-acting')),
        findsOneWidget,
      );

      // 再次点击关闭并确认「停止并关闭」
      await tester.tap(find.byKey(const ValueKey('workbench-close-tab_1')));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(
        find.byKey(const ValueKey('workbench-confirm-close-acting-tab')),
      );
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byKey(const ValueKey('workbench-tab-tab_1')), findsNothing);
    });

    testWidgets('操作线卡收起满足起手即动且中途反向连续不跳变（docs/rules/motion.md）', (tester) async {
      var collapsed = false;
      late StateSetter hostSetState;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: StatefulBuilder(
                builder: (context, setState) {
                  hostSetState = setState;
                  return WorkbenchActionLineCard(
                    isAwaitingUser: false,
                    collapsed: collapsed,
                    stepCount: 2,
                    steps: [
                      WorkbenchActionStep(
                        id: 's1',
                        stepNumber: 1,
                        label: '输入「宋词选注」',
                        startedAt: DateTime(2026, 12, 8),
                        durationMs: 600,
                      ),
                      WorkbenchActionStep(
                        id: 's2',
                        stepNumber: 2,
                        label: '点击「检索」',
                        startedAt: DateTime(2026, 12, 8),
                      ),
                    ],
                    onToggleCollapsed: () =>
                        setState(() => collapsed = !collapsed),
                    onStop: () {},
                    onTakeOver: () {},
                    onResume: () {},
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final cardFinder = find.byKey(
        const ValueKey('workbench-action-line-card'),
      );
      final expandedHeight = tester.getSize(cardFinder).height;

      // 触发收起并在前 20% 时长（56ms）采样：收起行程必须已走过 ≥ 40%（禁止倒放缓出迟滞）。
      hostSetState(() => collapsed = true);
      await tester.pump();
      final earlyMs = (AppMotion.expansionClose.inMilliseconds * 0.2).round();
      await tester.pump(Duration(milliseconds: earlyMs));
      final heightAt20 = tester.getSize(cardFinder).height;

      // 跑完收起测得收起态高度
      await tester.pump(const Duration(milliseconds: 500));
      final collapsedHeight = tester.getSize(cardFinder).height;
      final totalDelta = expandedHeight - collapsedHeight;
      expect(totalDelta, greaterThan(40));
      final progressAt20 = (expandedHeight - heightAt20) / totalDelta;
      expect(progressAt20, greaterThanOrEqualTo(0.4));

      // 再次展开到一半后立刻反向收起，验证高度连续无瞬跳
      hostSetState(() => collapsed = false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      final midExpandHeight = tester.getSize(cardFinder).height;

      hostSetState(() => collapsed = true);
      await tester.pump();
      final immediatelyAfterReverse = tester.getSize(cardFinder).height;
      expect((immediatelyAfterReverse - midExpandHeight).abs(), lessThan(2.0));
    });

    testWidgets('ToolBrowserPanel 在 WorkbenchHostScope 内显示「在工作台查看」并跳转目标标签', (
      tester,
    ) async {
      String? openedTabId;
      final record = ToolCallRecord(
        id: 'tc-1',
        runId: 'run-1',
        assistantMessageId: 'msg-1',
        toolName: 'browser',
        arguments: const {
          'action': 'navigate',
          'url': 'https://library.example.com/search',
          'tabId': 'tab_7',
        },
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.ask,
        status: ToolCallStatus.executing,
        createdAt: DateTime(2026, 12, 8),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: WorkbenchHostScope(
            onOpenWorkbench: ({tabId}) => openedTabId = tabId,
            child: Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(16),
                child: ToolBrowserPanel(record: record),
              ),
            ),
          ),
        ),
      );

      final btn = find.byKey(const ValueKey('browser-open-in-workbench'));
      expect(btn, findsOneWidget);
      expect(find.text('在工作台查看'), findsOneWidget);
      await tester.tap(btn);
      expect(openedTabId, 'tab_7');
    });
  });

  group('BrowserTool 与 WorkbenchController 人工接管暂停闸门联动', () {
    test('接管暂停后阻断下一步浏览器动作，点击恢复后立即继续并记录步骤与读取角标', () async {
      final tempDir = Directory.systemTemp.createTempSync('wb_tool_test_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final container = ProviderContainer(
        overrides: [browserDriverProvider.overrideWithValue(driver)],
      );
      addTearDown(container.dispose);

      final workbench = container.read(workbenchControllerProvider.notifier);
      final tool = BrowserTool(() => driver, observer: () => workbench);
      final context = ToolContext(
        conversationId: 'conv-gate',
        runId: 'run-1',
        toolCallId: 'call-1',
        storage: _StubToolStorage(tempDir.path),
        attachments: const [],
      );

      // 激活人工接管暂停态
      workbench.takeOver('conv-gate');
      expect(workbench.stateFor('conv-gate').isAwaitingUser, isTrue);

      var finished = false;
      final future = tool
          .execute(const {'action': 'snapshot'}, context, RunCancellation())
          .then((outcome) {
            finished = true;
            return outcome;
          });

      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(finished, isFalse);

      // 点击「继续，让相月接管」解除闸门
      workbench.resumeAgent('conv-gate');
      final outcome = await future;
      expect(outcome.ok, isTrue);

      final state = workbench.stateFor('conv-gate');
      expect(state.steps, hasLength(1));
      expect(state.steps.first.label, '读取页面');
      expect(state.steps.first.durationMs, isNotNull);
    });

    test('多步交互循环实时同步点击轨迹序号、密码脱敏输入叠加层与滚动箭头', () async {
      final tempDir = Directory.systemTemp.createTempSync('wb_loop_test_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final container = ProviderContainer(
        overrides: [browserDriverProvider.overrideWithValue(driver)],
      );
      addTearDown(container.dispose);

      final workbench = container.read(workbenchControllerProvider.notifier);
      final tool = BrowserTool(() => driver, observer: () => workbench);
      final context = ToolContext(
        conversationId: 'conv-loop',
        runId: 'run-2',
        toolCallId: 'call-loop',
        storage: _StubToolStorage(tempDir.path),
        attachments: const [],
      );

      // 1. 密码输入：生成 type cue 且绝不回显明文
      const pwd = 'SecretLibrary#42';
      final typeOut = await tool.execute(
        const {'action': 'type', 'ref': 'e_pwd', 'text': pwd},
        context,
        RunCancellation(),
      );
      expect(typeOut.ok, isTrue);
      var state = workbench.stateFor('conv-loop');
      expect(state.activeCue?.kind, WorkbenchCueKind.type);
      expect(state.activeCue?.isPassword, isTrue);
      expect(state.activeCue?.typingPreview, isNot(contains(pwd)));
      expect(state.steps.last.label, '在「读者密码」中输入');

      // 2. 点击检索按钮：生成 click cue 并携带上一步 previousMarker 形成轨迹序号
      final clickOut = await tool.execute(
        const {'action': 'click', 'ref': 'e_submit'},
        context,
        RunCancellation(),
      );
      expect(clickOut.ok, isTrue);
      state = workbench.stateFor('conv-loop');
      expect(state.activeCue?.kind, WorkbenchCueKind.click);
      expect(state.activeCue?.normalizedPoint, const Offset(0.72, 0.42));
      expect(state.activeCue?.previousMarker, isNotNull);
      expect(state.activeCue?.previousMarker?.stepNumber, 1);
      expect(state.steps.last.label, '点击「检索」');

      // 3. 向下滚动：生成 scroll cue 含起止坐标
      final scrollOut = await tool.execute(
        const {'action': 'scroll', 'direction': 'down'},
        context,
        RunCancellation(),
      );
      expect(scrollOut.ok, isTrue);
      state = workbench.stateFor('conv-loop');
      expect(state.activeCue?.kind, WorkbenchCueKind.scroll);
      expect(state.activeCue?.normalizedPoint, const Offset(0.84, 0.72));
      expect(state.activeCue?.normalizedEndPoint, const Offset(0.84, 0.26));

      workbench.endAgentSession('conv-loop');
    });

    testWidgets('工作台更多菜单支持「清理浏览数据」底板并按勾选项调用原生 clearData', (tester) async {
      await _pumpWorkbench(
        tester,
        driver: driver,
        ownerId: 'conv-clear',
        initialState: const OwnerWorkbenchState(
          ownerId: 'conv-clear',
          activeTabId: 'tab_1',
          tabs: [
            WorkbenchTab(
              id: 'tab_1',
              kind: WorkbenchTabKind.browser,
              title: '示例页',
              url: 'https://example.com',
              nativeTabId: 'tab_1',
            ),
          ],
        ),
      );

      await tester.tap(find.byKey(const ValueKey('workbench-browser-more')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('workbench-browser-clear-data')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey('workbench-browser-clear-data')),
      );
      await tester.pumpAndSettle();
      expect(find.text('清理浏览数据'), findsOneWidget);
      expect(find.text('Cookie 与登录态'), findsOneWidget);

      // 取消勾选「站点本地存储」再点「立即清理」
      await tester.tap(find.byKey(const ValueKey('browser-clear-storage-row')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('browser-clear-data-confirm')),
      );
      await tester.pumpAndSettle();

      expect(driver.lastClearDataRequest, isNotNull);
      expect(driver.lastClearDataRequest!.clearCookies, isTrue);
      expect(driver.lastClearDataRequest!.clearStorage, isFalse);
      expect(driver.lastClearDataRequest!.clearCache, isTrue);
      expect(find.text('清理浏览数据'), findsNothing);
    });

    test('前台被动下载事件自动将文件归档到已绑定工作区的 downloads/ 并清理临时文件', () async {
      final tempDir = Directory.systemTemp.createTempSync('wb_passive_dl_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final wsDir = Directory('${tempDir.path}/ws')
        ..createSync(recursive: true);
      final rawTemp = File('${tempDir.path}/dl_raw.txt')
        ..writeAsStringSync('downloaded-content');

      final container = ProviderContainer(
        overrides: [browserDriverProvider.overrideWithValue(driver)],
      );
      addTearDown(container.dispose);

      final wb = container.read(workbenchControllerProvider.notifier);
      wb.bindWorkspace('conv-dl', workingDirectory: wsDir.path);
      final noticeFuture = wb.downloadNoticeStream().first;

      driver.emitDownloadFinished(
        'conv-dl',
        BrowserDownloadEvent(
          ok: true,
          url: 'https://example.com/manual.txt',
          tempFilePath: rawTemp.path,
          fileName: 'manual.txt',
          mimeType: 'text/plain',
          sizeBytes: 18,
          sha256: 'abc',
        ),
      );

      final notice = await noticeFuture;
      expect(notice.ok, isTrue);
      expect(notice.savedPath, 'downloads/manual.txt');
      expect(await rawTemp.exists(), isFalse);
      expect(
        File('${wsDir.path}/downloads/manual.txt').readAsStringSync(),
        'downloaded-content',
      );
    });
  });
}

class _StubToolStorage implements ToolStorage {
  _StubToolStorage(this.root);

  final String root;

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
  }) => throw UnimplementedError();

  @override
  Future<Attachment> registerBytes({
    required String conversationId,
    required String name,
    required String mimeType,
    required List<int> bytes,
  }) => throw UnimplementedError();
}
