import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/features/browser/browser_api.g.dart';
import 'package:phase/features/browser/browser_driver.dart';
import 'package:phase/features/browser/workbench/workbench_models.dart';
import 'package:phase/features/browser/workbench/workbench_panel.dart';
import 'package:phase/features/browser/workbench/workbench_virtual_display_app_picker.dart';
import 'package:phase/features/browser/workbench/workbench_virtual_display_view.dart';
import 'package:phase/features/execution/execution_api.g.dart';
import 'package:phase/features/execution/execution_setup_controller.dart';
import 'package:phase/features/execution/virtual_display_api.g.dart';
import 'package:phase/features/execution/virtual_display_driver.dart';
import 'package:phase/features/execution/virtual_display_preview_controller.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/tools/tool_card.dart';

class _NoopBrowserDriver implements BrowserDriver {
  final _events = StreamController<BrowserDriverEvent>.broadcast();

  @override
  Stream<BrowserDriverEvent> get events => _events.stream;

  @override
  Future<BrowserResult> listTabs(String ownerId) async =>
      BrowserResult(ok: true, tabs: const []);

  @override
  Future<BrowserResult> createTab(BrowserCreateTabRequest request) async =>
      BrowserResult(ok: false);

  @override
  Future<BrowserResult> selectTab(BrowserTabActionRequest request) async =>
      BrowserResult(ok: false);

  @override
  Future<BrowserResult> navigate(
    BrowserNavigateRequest request,
    RunCancellation cancellation,
  ) async => BrowserResult(ok: false);

  @override
  Future<BrowserResult> snapshot(
    BrowserSnapshotRequest request,
    RunCancellation cancellation,
  ) async => BrowserResult(ok: false);

  @override
  Future<BrowserResult> screenshot(
    BrowserScreenshotRequest request,
    RunCancellation cancellation,
  ) async => BrowserResult(ok: false);

  @override
  Future<BrowserResult> click(
    BrowserClickRequest request,
    RunCancellation cancellation,
  ) async => BrowserResult(ok: false);

  @override
  Future<BrowserResult> type(
    BrowserTypeRequest request,
    RunCancellation cancellation,
  ) async => BrowserResult(ok: false);

  @override
  Future<BrowserResult> select(
    BrowserSelectRequest request,
    RunCancellation cancellation,
  ) async => BrowserResult(ok: false);

  @override
  Future<BrowserResult> scroll(
    BrowserScrollRequest request,
    RunCancellation cancellation,
  ) async => BrowserResult(ok: false);

  @override
  Future<BrowserResult> wait(
    BrowserWaitRequest request,
    RunCancellation cancellation,
  ) async => BrowserResult(ok: false);

  @override
  Future<BrowserResult> console(BrowserConsoleRequest request) async =>
      BrowserResult(ok: false);

  @override
  Future<BrowserResult> eval(
    BrowserEvalRequest request,
    RunCancellation cancellation,
  ) async => BrowserResult(ok: false);

  @override
  Future<BrowserResult> download(
    BrowserDownloadRequest request,
    RunCancellation cancellation,
  ) async => BrowserResult(ok: false);

  @override
  Future<BrowserResult> upload(
    BrowserUploadRequest request,
    RunCancellation cancellation,
  ) async => BrowserResult(ok: false);

  @override
  Future<BrowserResult> setDesktopMode(BrowserTabActionRequest request) async =>
      BrowserResult(ok: false);

  @override
  Future<BrowserResult> stopLoading(BrowserTabActionRequest request) async =>
      BrowserResult(ok: false);

  @override
  Future<BrowserResult> close(BrowserCloseRequest request) async =>
      BrowserResult(ok: true);

  @override
  Future<BrowserResult> clearData(BrowserClearDataRequest request) async =>
      BrowserResult(ok: true);

  @override
  Future<void> releaseOwner(String ownerId) async {}
}

class _FakeVirtualDisplayDriver implements VirtualDisplayDriver {
  _FakeVirtualDisplayDriver([VirtualDisplayPreviewState? initial])
    : current = initial ?? VirtualDisplayPreviewState();

  VirtualDisplayPreviewState current;
  final _events = StreamController<VirtualDisplayDriverEvent>.broadcast();

  final List<({bool visible, bool darkTheme})> visibilityCalls = [];
  final List<({int action, double x, double y})> touchEvents = [];
  final List<String> keyEvents = [];
  final List<({String ownerId, String packageName})> launchCalls = [];
  bool enterFloatingShouldDenyPermission = false;
  int enterFloatingCalls = 0;
  int exitFloatingCalls = 0;
  int closeInteractiveCalls = 0;

  @override
  Stream<VirtualDisplayDriverEvent> get events => _events.stream;

  void emitState(VirtualDisplayPreviewState next) {
    current = next;
    _events.add(VirtualDisplayStateChangedEvent(next));
  }

  void emitCue(VirtualDisplayActionCue cue) {
    _events.add(VirtualDisplayActionCueEvent(cue));
  }

  void emitReturnToWorkbench() {
    _events.add(const VirtualDisplayReturnToWorkbenchEvent());
  }

  @override
  Future<VirtualDisplayPreviewState> getState() async => current;

  @override
  Future<VirtualDisplayReply> setWorkbenchVisible({
    required bool visible,
    required bool darkTheme,
  }) async {
    visibilityCalls.add((visible: visible, darkTheme: darkTheme));
    if (current.active && current.mode != VirtualDisplayPreviewMode.floating) {
      current = VirtualDisplayPreviewState(
        active: current.active,
        available: current.available,
        agentControlled: current.agentControlled,
        floatingSupported: current.floatingSupported,
        ownerId: current.ownerId,
        backend: current.backend,
        displayId: current.displayId,
        packageName: current.packageName,
        appName: current.appName,
        width: current.width,
        height: current.height,
        textureId: visible ? 42 : null,
        mode: visible
            ? VirtualDisplayPreviewMode.workbench
            : VirtualDisplayPreviewMode.hidden,
      );
    }
    return VirtualDisplayReply(ok: true, state: current);
  }

  @override
  Future<VirtualDisplayReply> enterFloating({required bool darkTheme}) async {
    enterFloatingCalls += 1;
    if (enterFloatingShouldDenyPermission) {
      return VirtualDisplayReply(
        ok: false,
        errorCode: 'overlayPermissionRequired',
        message: '需要悬浮窗权限才能转为悬浮虚拟屏窗口',
        state: current,
      );
    }
    current = VirtualDisplayPreviewState(
      active: true,
      available: true,
      agentControlled: current.agentControlled,
      floatingSupported: true,
      ownerId: current.ownerId ?? 'vdisp_conv_1',
      backend: current.backend ?? 'shizuku',
      displayId: current.displayId ?? 7,
      packageName: current.packageName ?? 'com.example.notes',
      appName: current.appName ?? '便签',
      width: current.width,
      height: current.height,
      textureId: null,
      mode: VirtualDisplayPreviewMode.floating,
    );
    return VirtualDisplayReply(ok: true, state: current);
  }

  @override
  Future<VirtualDisplayReply> exitFloating({
    required bool returnToWorkbench,
  }) async {
    exitFloatingCalls += 1;
    current = VirtualDisplayPreviewState(
      active: current.active,
      available: current.available,
      agentControlled: current.agentControlled,
      floatingSupported: current.floatingSupported,
      ownerId: current.ownerId,
      backend: current.backend,
      displayId: current.displayId,
      packageName: current.packageName,
      appName: current.appName,
      width: current.width,
      height: current.height,
      textureId: returnToWorkbench ? 42 : null,
      mode: returnToWorkbench
          ? VirtualDisplayPreviewMode.workbench
          : VirtualDisplayPreviewMode.hidden,
    );
    return VirtualDisplayReply(ok: true, state: current);
  }

  @override
  Future<VirtualDisplayReply> launchApp({
    required String ownerId,
    required String packageName,
  }) async {
    launchCalls.add((ownerId: ownerId, packageName: packageName));
    current = VirtualDisplayPreviewState(
      active: true,
      available: true,
      agentControlled: false,
      floatingSupported: true,
      ownerId: 'vdisp_$ownerId',
      backend: 'root',
      displayId: 9,
      packageName: packageName,
      appName: packageName == 'com.example.notes' ? '便签' : '计算器',
      width: 720,
      height: 1280,
      textureId: 42,
      mode: VirtualDisplayPreviewMode.workbench,
    );
    return VirtualDisplayReply(ok: true, state: current);
  }

  @override
  Future<VirtualDisplayReply> closeInteractive({String? ownerId}) async {
    closeInteractiveCalls += 1;
    current = VirtualDisplayPreviewState(
      active: false,
      available: true,
      floatingSupported: true,
      backend: current.backend,
      mode: VirtualDisplayPreviewMode.hidden,
    );
    return VirtualDisplayReply(ok: true, state: current);
  }

  @override
  void injectTouch({
    required int action,
    required double x,
    required double y,
  }) {
    touchEvents.add((action: action, x: x, y: y));
  }

  @override
  void injectKey(String key) {
    keyEvents.add(key);
  }

  @override
  void setTheme({required bool darkTheme}) {}

  @override
  Future<void> dispose() async {
    await _events.close();
  }
}

void main() {
  group('VirtualDisplayPreviewController 性能节流与状态流转', () {
    test('高频 ACTION_MOVE 合并节流且保底发送最新坐标，DOWN/UP 零延迟直发', () async {
      final driver = _FakeVirtualDisplayDriver(
        VirtualDisplayPreviewState(
          active: true,
          available: true,
          agentControlled: false,
          ownerId: 'vdisp_c1',
          backend: 'shizuku',
          displayId: 5,
          packageName: 'com.example.notes',
          appName: '便签',
          textureId: 42,
          mode: VirtualDisplayPreviewMode.workbench,
        ),
      );
      final container = ProviderContainer(
        overrides: [virtualDisplayDriverProvider.overrideWithValue(driver)],
      );
      addTearDown(container.dispose);

      final ctrl = container.read(
        virtualDisplayPreviewControllerProvider.notifier,
      );
      await ctrl.refresh();

      ctrl.sendTouch(action: 0, x: 100, y: 200);
      // 同一毫秒连续触发多次高频 MOVE，应仅立即发送首帧，中间帧合并，保底最终坐标。
      ctrl.sendTouch(action: 2, x: 110, y: 210);
      ctrl.sendTouch(action: 2, x: 120, y: 220);
      ctrl.sendTouch(action: 2, x: 130, y: 230);
      expect(driver.touchEvents.length, 2);
      expect(driver.touchEvents.first.action, 0);
      expect(driver.touchEvents.last, (action: 2, x: 110.0, y: 210.0));

      await Future<void>.delayed(const Duration(milliseconds: 24));
      expect(driver.touchEvents.length, 3);
      expect(driver.touchEvents.last, (action: 2, x: 130.0, y: 230.0));

      ctrl.sendTouch(action: 1, x: 130, y: 230);
      expect(driver.touchEvents.last, (action: 1, x: 130.0, y: 230.0));
    });

    test('相月操作中自动阻断用户触控与按键输入，防止冲突', () async {
      final driver = _FakeVirtualDisplayDriver(
        VirtualDisplayPreviewState(
          active: true,
          available: true,
          agentControlled: true,
          ownerId: 'run_1',
          backend: 'root',
          displayId: 6,
          packageName: 'com.example.notes',
          appName: '便签',
          textureId: 9,
          mode: VirtualDisplayPreviewMode.workbench,
        ),
      );
      final container = ProviderContainer(
        overrides: [virtualDisplayDriverProvider.overrideWithValue(driver)],
      );
      addTearDown(container.dispose);

      final ctrl = container.read(
        virtualDisplayPreviewControllerProvider.notifier,
      );
      await ctrl.refresh();

      ctrl.sendTouch(action: 0, x: 200, y: 300);
      ctrl.sendKey('back');
      expect(driver.touchEvents, isEmpty);
      expect(driver.keyEvents, isEmpty);
    });

    test('原生动作 Cue 映射为工作台叠加层信号，且虚拟屏关闭时清理', () async {
      final driver = _FakeVirtualDisplayDriver(
        VirtualDisplayPreviewState(
          active: true,
          available: true,
          agentControlled: true,
          ownerId: 'run_2',
          backend: 'shizuku',
          displayId: 8,
          textureId: 12,
          mode: VirtualDisplayPreviewMode.workbench,
        ),
      );
      final container = ProviderContainer(
        overrides: [virtualDisplayDriverProvider.overrideWithValue(driver)],
      );
      addTearDown(container.dispose);

      final ctrl = container.read(
        virtualDisplayPreviewControllerProvider.notifier,
      );
      await ctrl.refresh();

      driver.emitCue(
        VirtualDisplayActionCue(
          ownerId: 'run_2',
          action: 'tap',
          normX: 0.5,
          normY: 0.4,
          stepNumber: 3,
        ),
      );
      await Future<void>.delayed(Duration.zero);

      final snap = container.read(virtualDisplayPreviewControllerProvider);
      expect(snap.activeCue?.kind, WorkbenchCueKind.click);
      expect(snap.activeCue?.stepNumber, 3);

      driver.emitState(
        VirtualDisplayPreviewState(active: false, available: true),
      );
      await Future<void>.delayed(Duration.zero);
      expect(
        container.read(virtualDisplayPreviewControllerProvider).activeCue,
        isNull,
      );
    });
  });

  group('侧栏工作台虚拟屏实时预览与悬浮窗切换 UI', () {
    testWidgets('首页入口可打开虚拟屏标签，抽屉收起立即通知原生停帧零能耗', (tester) async {
      final driver = _FakeVirtualDisplayDriver(
        VirtualDisplayPreviewState(
          active: true,
          available: true,
          agentControlled: false,
          floatingSupported: true,
          ownerId: 'vdisp_conv_1',
          backend: 'root',
          displayId: 11,
          packageName: 'com.example.notes',
          appName: '便签',
          textureId: 77,
          mode: VirtualDisplayPreviewMode.workbench,
        ),
      );
      final drawerOpen = ValueNotifier<bool>(true);
      addTearDown(drawerOpen.dispose);
      var collapsedCount = 0;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            browserDriverProvider.overrideWithValue(_NoopBrowserDriver()),
            virtualDisplayDriverProvider.overrideWithValue(driver),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: WorkbenchPanel(
              ownerId: 'conv_1',
              drawerOpenListenable: drawerOpen,
              virtualDisplayViewportBuilder: (context, snap) => Center(
                child: Text(
                  'LIVE:${snap.textureId}',
                  key: const ValueKey('mock-vdisp-live'),
                ),
              ),
              onCollapse: () => collapsedCount += 1,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 工作台首页出现虚拟屏入口。
      expect(
        find.byKey(const ValueKey('workbench-launcher-virtual-display')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('workbench-launcher-virtual-display')),
      );
      await tester.pumpAndSettle();

      // 进入零拷贝实时预览舞台，向原生上报 visible=true。
      expect(find.byKey(const ValueKey('vdisp-live-stage')), findsOneWidget);
      expect(find.text('LIVE:42'), findsOneWidget);
      expect(driver.visibilityCalls.last.visible, isTrue);

      // 抽屉收起后立即通知原生 visible=false，保证后台零能耗。
      drawerOpen.value = false;
      await tester.pumpAndSettle();
      expect(driver.visibilityCalls.last.visible, isFalse);

      // 再次展开抽屉并点击转为悬浮窗，成功后自动收起侧栏工作台。
      drawerOpen.value = true;
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('vdisp-float-pill-button')));
      await tester.pumpAndSettle();

      expect(driver.enterFloatingCalls, 1);
      expect(collapsedCount, 1);
      expect(
        find.byKey(const ValueKey('vdisp-floating-active-state')),
        findsOneWidget,
      );

      // 点击「收回到工作台」无缝切回工作台实时画面。
      await tester.tap(find.byKey(const ValueKey('vdisp-dock-back-button')));
      await tester.pumpAndSettle();
      expect(driver.exitFloatingCalls, 1);
      expect(find.byKey(const ValueKey('vdisp-live-stage')), findsOneWidget);
    });

    testWidgets('暗色墨纸主题下应用列表搜索与一键启动虚拟屏正常可用，无权限时给出悬浮提示', (tester) async {
      final driver = _FakeVirtualDisplayDriver(
        VirtualDisplayPreviewState(
          active: false,
          available: true,
          floatingSupported: false,
          backend: 'shizuku',
          mode: VirtualDisplayPreviewMode.hidden,
        ),
      )..enterFloatingShouldDenyPermission = true;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [virtualDisplayDriverProvider.overrideWithValue(driver)],
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: Scaffold(
              body: WorkbenchVirtualDisplayView(
                ownerId: 'conv_2',
                onCollapse: () {},
                viewportBuilder: (_, snap) => Text('DARK:${snap.appName}'),
                appsLoader: () async => [
                  InstalledApplication(
                    packageName: 'com.example.notes',
                    label: '便签',
                    isSystem: false,
                    installedAtMs: 1,
                    launchable: true,
                  ),
                  InstalledApplication(
                    packageName: 'com.example.calc',
                    label: '计算器',
                    isSystem: false,
                    installedAtMs: 2,
                    launchable: true,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('vdisp-idle-launcher')), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('virtual-display-app-search')),
        '便签',
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('vdisp-app-com.example.notes')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('vdisp-app-com.example.calc')),
        findsNothing,
      );

      // 点击应用一键启动虚拟屏。
      await tester.tap(
        find.byKey(const ValueKey('vdisp-app-com.example.notes')),
      );
      await tester.pumpAndSettle();
      expect(driver.launchCalls.single.packageName, 'com.example.notes');
      expect(find.text('DARK:便签'), findsOneWidget);

      // 模拟无悬浮窗权限时点击「悬浮窗」，展示引导去授权的 SnackBar。
      await tester.tap(find.byKey(const ValueKey('vdisp-float-pill-button')));
      await tester.pumpAndSettle();
      expect(find.text('去授权'), findsOneWidget);
    });

    testWidgets('未启用 Root / Shizuku 时渲染未就绪引导页', (tester) async {
      final driver = _FakeVirtualDisplayDriver(
        VirtualDisplayPreviewState(active: false, available: false),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [virtualDisplayDriverProvider.overrideWithValue(driver)],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: WorkbenchVirtualDisplayView(
                ownerId: 'conv_3',
                onCollapse: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('vdisp-unavailable-state')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('vdisp-open-execution-settings')),
        findsOneWidget,
      );
    });

    testWidgets('虚拟屏工具卡片在 WorkbenchHostScope 中展示「工作台实时预览」和「悬浮窗」入口', (
      tester,
    ) async {
      var openedVirtualDisplay = false;
      var floatedVirtualDisplay = false;

      final record = ToolCallRecord(
        id: 'tc_vd_1',
        runId: 'run_vd_1',
        assistantMessageId: 'msg_vd_1',
        toolName: 'shizuku_display',
        arguments: const {
          'action': 'launch',
          'packageName': 'com.example.notes',
        },
        channel: ExecutionChannel.shizuku,
        defaultPolicy: ToolPolicy.ask,
        status: ToolCallStatus.executing,
        createdAt: DateTime(2026, 12, 9),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: WorkbenchHostScope(
              onOpenWorkbench: ({tabId}) {},
              onOpenVirtualDisplay: () => openedVirtualDisplay = true,
              onFloatVirtualDisplay: () => floatedVirtualDisplay = true,
              child: ToolCard(record: record),
            ),
          ),
        ),
      );
      // executing 态卡片含循环呼吸动画，使用有限帧步进避免 pumpAndSettle 无限等待。
      await tester.pump(const Duration(milliseconds: 120));

      await tester.tap(find.byKey(const ValueKey('vdisp-open-in-workbench')));
      await tester.pump(const Duration(milliseconds: 60));
      expect(openedVirtualDisplay, isTrue);

      await tester.tap(
        find.byKey(const ValueKey('vdisp-open-floating-from-card')),
      );
      await tester.pump(const Duration(milliseconds: 60));
      expect(floatedVirtualDisplay, isTrue);
    });

    testWidgets('虚拟屏应用选择底板正常渲染不报高度异常且支持长列表滚动选择', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 640);
      addTearDown(tester.view.reset);

      final fakeApi = _FakeAppsSetupApi([
        for (var i = 0; i < 20; i++)
          InstalledApplication(
            packageName: 'com.example.app$i',
            label: '测试应用 ${i.toString().padLeft(2, '0')}',
            launchable: true,
            isSystem: false,
            installedAtMs: 0,
          ),
      ]);
      InstalledApplication? picked;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [executionSetupApiProvider.overrideWithValue(fakeApi)],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Builder(
              builder: (context) => Scaffold(
                body: FilledButton(
                  onPressed: () async {
                    picked = await showVirtualDisplayAppPickerSheet(context);
                  },
                  child: const Text('选择应用'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('选择应用'));
      await tester.pumpAndSettle();
      expect(find.text('在虚拟屏中打开应用'), findsOneWidget);
      expect(tester.takeException(), isNull);

      final lastApp = find.byKey(const ValueKey('vdisp-app-com.example.app19'));
      await tester.scrollUntilVisible(
        lastApp,
        240,
        scrollable: find.descendant(
          of: find.byKey(const ValueKey('virtual-display-app-list')),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(lastApp);
      await tester.pumpAndSettle();

      expect(picked?.packageName, 'com.example.app19');
      expect(tester.takeException(), isNull);
    });
  });
}

class _FakeAppsSetupApi extends ExecutionSetupApi {
  _FakeAppsSetupApi(this.apps);

  final List<InstalledApplication> apps;

  @override
  Future<List<InstalledApplication>> installedApplications() async => apps;
}
