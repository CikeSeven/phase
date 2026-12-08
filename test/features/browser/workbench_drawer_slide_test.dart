import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_motion.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/features/browser/workbench/workbench_drawer_overlay.dart';
import 'package:phase/features/chat/chat_drawer_push_back.dart';
import 'package:phase/features/chat/chat_horizontal_drag_priority.dart';
import 'package:phase/features/chat/drawer_predictive_back_host.dart';

const _stageSize = Size(400, 800);
const _leftDrawerWidth = 344.0;

class _DualDrawerHost {
  _DualDrawerHost({
    required this.pushBack,
    required this.workbench,
    required this.leftOpen,
    required this.rightOpen,
    required this.guardOpening,
    required this.scaffoldKey,
    required this.codeScrollController,
  });

  final ChatDrawerPushBackController pushBack;
  final WorkbenchDrawerController workbench;
  final ValueNotifier<bool> leftOpen;
  final ValueNotifier<bool> rightOpen;
  final ValueNotifier<bool> guardOpening;
  final GlobalKey<ScaffoldState> scaffoldKey;
  final ScrollController codeScrollController;
}

Future<Object?> _backEvent(
  WidgetTester tester,
  String method, {
  double? progress,
  int swipeEdge = 0,
  double touchY = 320.0,
  bool buttonEvent = false,
}) async {
  final result = Completer<Object?>();
  const codec = StandardMethodCodec();
  final touchX = swipeEdge == 0
      ? 12.0 + (progress ?? 0) * 240.0
      : 388.0 - (progress ?? 0) * 240.0;
  final data = codec.encodeMethodCall(
    MethodCall(
      method,
      progress == null
          ? null
          : <String, Object?>{
              'touchOffset': buttonEvent ? null : <double>[touchX, touchY],
              'progress': progress,
              'swipeEdge': swipeEdge,
            },
    ),
  );
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    SystemChannels.backGesture.name,
    data,
    (reply) =>
        result.complete(reply == null ? null : codec.decodeEnvelope(reply)),
  );
  return result.future;
}

Future<_DualDrawerHost> _pumpDualDrawerStage(
  WidgetTester tester, {
  bool disableAnimations = false,
}) async {
  tester.view.physicalSize = _stageSize;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final pushBack = ChatDrawerPushBackController();
  final leftOpen = ValueNotifier<bool>(false);
  final rightOpen = ValueNotifier<bool>(false);
  final guardOpening = ValueNotifier<bool>(true);
  final scaffoldKey = GlobalKey<ScaffoldState>();
  final codeScrollController = ScrollController();

  void syncGuard() {
    guardOpening.value = !leftOpen.value && !rightOpen.value;
  }

  final workbench = WorkbenchDrawerController(
    onChanged: (open) {
      rightOpen.value = open;
      syncGuard();
    },
  );
  addTearDown(() {
    pushBack.dispose();
    workbench.dispose();
    leftOpen.dispose();
    rightOpen.dispose();
    guardOpening.dispose();
    codeScrollController.dispose();
  });

  Widget app = MaterialApp(
    theme: AppTheme.light(),
    home: ListenableBuilder(
      listenable: Listenable.merge([leftOpen, rightOpen]),
      builder: (context, child) {
        final anyOpen = leftOpen.value || rightOpen.value;
        return PopScope<void>(
          canPop: !anyOpen,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop || !anyOpen) return;
            if (ModalRoute.of(context)?.willHandlePopInternally ?? false) {
              Navigator.of(context).pop();
            } else if (rightOpen.value) {
              workbench.close();
            } else if (leftOpen.value) {
              scaffoldKey.currentState?.closeDrawer();
            }
          },
          child: child!,
        );
      },
      child: ChatHorizontalDragPriority(
        guardDrawerOpening: true,
        guardDrawerOpeningListenable: guardOpening,
        child: ChatDrawerPushBackScope(
          controller: pushBack,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Scaffold(
                key: scaffoldKey,
                drawerEdgeDragWidth: _stageSize.width,
                onDrawerChanged: (open) {
                  leftOpen.value = open;
                  syncGuard();
                  pushBack.wake();
                },
                appBar: PreferredSize(
                  preferredSize: const Size.fromHeight(64),
                  child: ChatDrawerPushBackSurface.topBar(
                    controller: pushBack,
                    child: const ColoredBox(
                      key: ValueKey('dual-top-bar'),
                      color: Colors.white,
                      child: SizedBox.expand(),
                    ),
                  ),
                ),
                drawer: DrawerPredictiveBackHost(
                  isOpenListenable: leftOpen,
                  pushBackController: pushBack,
                  onCommitClose: () => scaffoldKey.currentState?.closeDrawer(),
                  child: ChatDrawerPushBackProbe(
                    controller: pushBack,
                    child: const Drawer(
                      key: ValueKey('left-conversation-drawer'),
                      width: _leftDrawerWidth,
                      child: Center(child: Text('左侧会话栏')),
                    ),
                  ),
                ),
                body: ChatDrawerPushBackSurface.body(
                  controller: pushBack,
                  child: ChatHorizontalDragRegion(
                    child: Column(
                      children: [
                        SizedBox(
                          height: 120,
                          child: SingleChildScrollView(
                            key: const ValueKey('code-block-scroll'),
                            controller: codeScrollController,
                            scrollDirection: Axis.horizontal,
                            child: const SizedBox(
                              width: 1200,
                              height: 120,
                              child: ColoredBox(color: Colors.amber),
                            ),
                          ),
                        ),
                        const Expanded(
                          child: ColoredBox(
                            key: ValueKey('chat-body-area'),
                            color: Color(0xFFF6F1E7),
                            child: Center(child: Text('聊天正文')),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              WorkbenchDrawerOverlay(
                controller: workbench,
                pushBackController: pushBack,
                child: const Material(
                  key: ValueKey('right-workbench-surface'),
                  color: Color(0xFFF6F1E7),
                  child: Center(child: Text('右侧工作台')),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  if (disableAnimations) {
    app = MediaQuery(
      data: const MediaQueryData(size: _stageSize, disableAnimations: true),
      child: app,
    );
  }

  await tester.pumpWidget(app);
  await tester.pump();
  return _DualDrawerHost(
    pushBack: pushBack,
    workbench: workbench,
    leftOpen: leftOpen,
    rightOpen: rightOpen,
    guardOpening: guardOpening,
    scaffoldKey: scaffoldKey,
    codeScrollController: codeScrollController,
  );
}

void main() {
  group('双侧栏开关、推压动画与返回手势', () {
    testWidgets('全屏左滑不会触发打开右侧工作台；打开后向右滑动也不会关闭右侧工作台', (tester) async {
      final host = await _pumpDualDrawerStage(tester);

      // 正文左滑：不展开右侧工作台
      final openAttempt = await tester.startGesture(const Offset(360, 420));
      await openAttempt.moveBy(const Offset(-60, 0));
      await tester.pump();
      await openAttempt.moveBy(const Offset(-220, 0));
      await tester.pump();
      await openAttempt.up();
      await tester.pumpAndSettle();
      expect(host.workbench.isOpen, isFalse);
      expect(host.workbench.progress, closeTo(0.0, 0.01));

      // 通过按钮/代码打开右侧工作台，并验证聊天页向左推压且左缘留 8dp
      final bodyBox = tester.renderObject<RenderBox>(
        find.byKey(const ValueKey('chat-body-area')),
      );
      host.pushBack.debugResetMetrics();
      host.workbench.open();
      await tester.pumpAndSettle();

      expect(host.workbench.isOpen, isTrue);
      expect(host.workbench.progress, closeTo(1.0, 0.01));
      expect(host.pushBack.activeSide, ChatDrawerPushBackSide.end);
      expect(host.pushBack.progress, closeTo(1.0, 0.01));
      expect(bodyBox.localToGlobal(Offset.zero).dx, closeTo(8.0, 0.8));
      expect(host.pushBack.debugSnapshotCaptureCount, lessThanOrEqualTo(2));

      // 在工作台左缘或中部向右拖动：不得关闭工作台
      final closeAttempt = await tester.startGesture(const Offset(10, 420));
      await closeAttempt.moveBy(const Offset(260, 0));
      await tester.pump();
      await closeAttempt.up();
      await tester.pumpAndSettle();
      expect(host.workbench.isOpen, isTrue);
      expect(host.workbench.progress, closeTo(1.0, 0.01));
    });

    testWidgets('全屏右滑仍顺畅打开左侧会话栏并将聊天页向右推压', (tester) async {
      final host = await _pumpDualDrawerStage(tester);

      final gesture = await tester.startGesture(const Offset(60, 420));
      await gesture.moveBy(const Offset(48, 0));
      await tester.pump();
      await gesture.moveBy(const Offset(220, 0));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();

      expect(host.scaffoldKey.currentState?.isDrawerOpen, isTrue);
      expect(host.workbench.isOpen, isFalse);
      expect(host.pushBack.activeSide, ChatDrawerPushBackSide.start);
      expect(host.pushBack.progress, closeTo(1.0, 0.01));
    });

    testWidgets('右侧工作台复用页面级预测性返回样式（缩放、对侧偏移、取消复原、向右滑出）与普通系统返回', (tester) async {
      final host = await _pumpDualDrawerStage(tester);
      final surfaceFinder = find.byKey(
        const ValueKey('right-workbench-surface'),
      );

      host.workbench.open();
      await tester.pumpAndSettle();
      expect(host.workbench.isOpen, isTrue);
      expect(
        tester.getRect(surfaceFinder),
        const Rect.fromLTWH(0, 0, 400, 800),
      );

      // 1. 左侧触发预测性返回：与 SettingsPage 一致缩小并向右侧（对侧）偏移，纵轴居中，底层聊天页复原为 1.0
      expect(
        await _backEvent(tester, 'startBackGesture', progress: 0, swipeEdge: 0),
        isTrue,
      );
      await _backEvent(
        tester,
        'updateBackGestureProgress',
        progress: 0.65,
        swipeEdge: 0,
      );
      await tester.pump();
      await tester.pump();

      final leftDragged = tester.getRect(surfaceFinder);
      expect(leftDragged.width, lessThan(_stageSize.width * 0.95));
      expect(leftDragged.height, lessThan(_stageSize.height * 0.95));
      expect(leftDragged.center.dy, closeTo(_stageSize.height / 2, 0.5));
      expect(leftDragged.center.dx, greaterThan(_stageSize.width / 2 + 4));
      expect(
        leftDragged.left,
        greaterThan(_stageSize.width - leftDragged.right),
      );
      expect(host.pushBack.progress, closeTo(0.0, 0.01));

      // 2. 取消返回：平滑复原至全屏展开
      await _backEvent(tester, 'cancelBackGesture');
      await tester.pumpAndSettle();
      expect(host.workbench.isOpen, isTrue);
      expect(
        tester.getRect(surfaceFinder),
        const Rect.fromLTWH(0, 0, 400, 800),
      );

      // 3. 右侧触发预测性返回并提交：拖动期向左侧偏移，松手后从当前缩略位置向右滑出关闭
      expect(
        await _backEvent(tester, 'startBackGesture', progress: 0, swipeEdge: 1),
        isTrue,
      );
      await _backEvent(
        tester,
        'updateBackGestureProgress',
        progress: 0.7,
        swipeEdge: 1,
      );
      await tester.pump();
      final beforeCommit = tester.getRect(surfaceFinder);
      expect(beforeCommit.width, lessThan(_stageSize.width * 0.95));
      expect(beforeCommit.center.dx, lessThan(_stageSize.width / 2 - 4));

      await _backEvent(tester, 'commitBackGesture');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      final midCommit = tester.getRect(surfaceFinder);
      expect(midCommit.left, greaterThan(beforeCommit.left + 40));

      await tester.pumpAndSettle();
      expect(host.workbench.isOpen, isFalse);
      expect(host.workbench.progress, closeTo(0.0, 0.01));
      expect(surfaceFinder, findsNothing);

      // 4. 常规系统返回（三键返回 / LocalHistoryEntry）：关闭工作台且不退出根路由
      host.workbench.open();
      await tester.pumpAndSettle();
      expect(host.workbench.isOpen, isTrue);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(host.workbench.isOpen, isFalse);
      expect(find.byKey(const ValueKey('chat-body-area')), findsOneWidget);
    });

    testWidgets('左侧会话侧栏沿用贴边缩略预测性返回样式（锚左中缩至 0.90 + 左移 24dp、取消复原、提交关闭）', (
      tester,
    ) async {
      final host = await _pumpDualDrawerStage(tester);

      host.scaffoldKey.currentState!.openDrawer();
      await tester.pumpAndSettle();
      expect(host.leftOpen.value, isTrue);

      final drawerFinder = find.byKey(
        const ValueKey('left-conversation-drawer'),
      );
      expect(tester.getRect(drawerFinder).left, closeTo(0, 0.5));
      expect(
        tester.getRect(drawerFinder).height,
        closeTo(_stageSize.height, 0.5),
      );
      expect(host.pushBack.progress, closeTo(1.0, 0.01));

      // 1. 开始并更新预测性返回：以左缘中点等比缩小并向左轻移，推压进度同步减小
      expect(
        await _backEvent(tester, 'startBackGesture', progress: 0, swipeEdge: 0),
        isTrue,
      );
      await _backEvent(
        tester,
        'updateBackGestureProgress',
        progress: 0.65,
        swipeEdge: 0,
      );
      await tester.pump();
      await tester.pump();

      final retractedRect = tester.getRect(drawerFinder);
      expect(retractedRect.left, lessThan(-12));
      expect(retractedRect.height, lessThan(_stageSize.height * 0.96));
      expect(retractedRect.width, lessThan(_leftDrawerWidth * 0.96));
      expect(retractedRect.center.dy, closeTo(_stageSize.height / 2, 0.5));
      expect(host.pushBack.progress, lessThan(0.98));

      // 2. 取消返回：平滑复原回原尺寸与 left == 0，不关闭侧栏
      await _backEvent(tester, 'cancelBackGesture');
      await tester.pumpAndSettle();
      expect(host.leftOpen.value, isTrue);
      expect(tester.getRect(drawerFinder).left, closeTo(0, 0.5));
      expect(
        tester.getRect(drawerFinder).height,
        closeTo(_stageSize.height, 0.5),
      );
      expect(host.pushBack.progress, closeTo(1.0, 0.01));

      // 3. 再次拖动并提交返回：保持缩略基线继续向左关闭，零右跳
      expect(
        await _backEvent(tester, 'startBackGesture', progress: 0, swipeEdge: 1),
        isTrue,
      );
      await _backEvent(
        tester,
        'updateBackGestureProgress',
        progress: 0.7,
        swipeEdge: 1,
      );
      await tester.pump();
      final beforeCommitLeft = tester.getRect(drawerFinder).left;
      expect(beforeCommitLeft, lessThan(-12));

      await _backEvent(tester, 'commitBackGesture');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.getRect(drawerFinder).left, lessThan(beforeCommitLeft));

      await tester.pumpAndSettle();
      expect(host.leftOpen.value, isFalse);
      expect(host.scaffoldKey.currentState?.isDrawerOpen, isFalse);
      expect(host.pushBack.progress, closeTo(0.0, 0.01));
    });

    testWidgets('边界：按键返回事件与减少动画模式不启动预测性返回手势', (tester) async {
      final host = await _pumpDualDrawerStage(tester);
      host.workbench.open();
      await tester.pumpAndSettle();

      expect(
        await _backEvent(
          tester,
          'startBackGesture',
          progress: 0,
          swipeEdge: 0,
          buttonEvent: true,
        ),
        isFalse,
      );

      final reducedHost = await _pumpDualDrawerStage(
        tester,
        disableAnimations: true,
      );
      reducedHost.workbench.open();
      await tester.pump();
      expect(reducedHost.workbench.isOpen, isTrue);
      expect(
        await _backEvent(tester, 'startBackGesture', progress: 0, swipeEdge: 0),
        isFalse,
      );
    });

    testWidgets('右侧工作台收起动效满足起手即动且中途反向展开不跳变（docs/rules/motion.md）', (
      tester,
    ) async {
      final host = await _pumpDualDrawerStage(tester);

      host.workbench.open();
      await tester.pumpAndSettle();
      expect(host.workbench.progress, closeTo(1.0, 0.01));

      // 触发收起并在前 20% 时长采样：已收回行程必须 ≥ 40%
      host.workbench.close();
      await tester.pump();
      final earlyMs = (AppMotion.drawerClose.inMilliseconds * 0.2).round();
      await tester.pump(Duration(milliseconds: earlyMs));
      final progressAt20 = host.workbench.progress;
      expect(1.0 - progressAt20, greaterThanOrEqualTo(0.4));

      // 中途立刻反向打开，验证进度连续无瞬跳
      host.workbench.open();
      await tester.pump();
      expect((host.workbench.progress - progressAt20).abs(), lessThan(0.08));

      await tester.pumpAndSettle();
      expect(host.workbench.progress, closeTo(1.0, 0.01));
    });
  });
}
