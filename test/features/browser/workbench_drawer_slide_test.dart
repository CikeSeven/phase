import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_motion.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/features/browser/workbench/workbench_drawer_overlay.dart';
import 'package:phase/features/chat/chat_drawer_push_back.dart';
import 'package:phase/features/chat/chat_horizontal_drag_priority.dart';

const _stageSize = Size(400, 800);

class _DualDrawerHost {
  _DualDrawerHost({
    required this.pushBack,
    required this.workbench,
    required this.guardOpening,
    required this.scaffoldKey,
    required this.codeScrollController,
  });

  final ChatDrawerPushBackController pushBack;
  final WorkbenchDrawerController workbench;
  final ValueNotifier<bool> guardOpening;
  final GlobalKey<ScaffoldState> scaffoldKey;
  final ScrollController codeScrollController;
}

Future<_DualDrawerHost> _pumpDualDrawerStage(WidgetTester tester) async {
  tester.view.physicalSize = _stageSize;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final pushBack = ChatDrawerPushBackController();
  final guardOpening = ValueNotifier<bool>(true);
  final scaffoldKey = GlobalKey<ScaffoldState>();
  final codeScrollController = ScrollController();
  var leftOpen = false;
  var rightOpen = false;

  late final WorkbenchDrawerController workbench;
  void syncGuard() {
    guardOpening.value = !leftOpen && !rightOpen;
  }

  workbench = WorkbenchDrawerController(
    onChanged: (open) {
      rightOpen = open;
      syncGuard();
    },
  );
  addTearDown(() {
    pushBack.dispose();
    workbench.dispose();
    guardOpening.dispose();
    codeScrollController.dispose();
  });

  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light(),
      home: ChatHorizontalDragPriority(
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
                  leftOpen = open;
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
                drawer: ChatDrawerPushBackProbe(
                  controller: pushBack,
                  child: const Drawer(
                    key: ValueKey('left-conversation-drawer'),
                    width: 400,
                    child: Center(child: Text('左侧会话栏')),
                  ),
                ),
                body: ChatDrawerPushBackSurface.body(
                  controller: pushBack,
                  child: ChatHorizontalDragRegion(
                    child: WorkbenchOpenSwipeDetector(
                      controller: workbench,
                      enabledListenable: guardOpening,
                      touchSlop: 36.0,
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
  await tester.pump();
  return _DualDrawerHost(
    pushBack: pushBack,
    workbench: workbench,
    guardOpening: guardOpening,
    scaffoldKey: scaffoldKey,
    codeScrollController: codeScrollController,
  );
}

void main() {
  group('双向全屏滑动抽屉与向左推压动画', () {
    testWidgets('全屏左滑跟手展开右侧工作台并将聊天页向左推压，且不误触左侧会话栏', (tester) async {
      final host = await _pumpDualDrawerStage(tester);
      host.pushBack.debugResetMetrics();

      final bodyBox = tester.renderObject<RenderBox>(
        find.byKey(const ValueKey('chat-body-area')),
      );
      final initialLeft = bodyBox.localToGlobal(Offset.zero).dx;
      expect(initialLeft, closeTo(0, 0.5));

      // 全屏左滑：分两步越过 36dp 门槛后拖动 220dp（约 55% 进度，对照设计稿 01）
      final gesture = await tester.startGesture(const Offset(340, 420));
      await gesture.moveBy(const Offset(-48, 0));
      await tester.pump();
      await gesture.moveBy(const Offset(-200, 0));
      await tester.pump();
      await tester.pump();

      expect(host.workbench.progress, greaterThan(0.4));
      expect(host.pushBack.activeSide, ChatDrawerPushBackSide.end);
      expect(host.pushBack.progress, greaterThan(0.4));
      // 聊天页整体向左侧平移：中心 200 缩至 0.9x 本应在左移后更靠近屏幕左缘
      final pushedLeft = bodyBox.localToGlobal(Offset.zero).dx;
      final expectedUnshiftedLeft =
          200 * (1 - (1 - 0.1 * host.pushBack.progress));
      expect(pushedLeft, lessThan(expectedUnshiftedLeft));
      expect(find.text('左侧会话栏'), findsNothing);

      // 抬手落稳至全屏展开
      await gesture.up();
      await tester.pumpAndSettle();
      expect(host.workbench.isOpen, isTrue);
      expect(host.workbench.progress, closeTo(1.0, 0.01));
      // 满进度时聊天卡片左缘应距屏幕左缘 8dp（对称于左侧栏的右缘 8dp）
      expect(bodyBox.localToGlobal(Offset.zero).dx, closeTo(8.0, 0.8));
      expect(host.pushBack.debugSnapshotCaptureCount, lessThanOrEqualTo(2));
    });

    testWidgets('全屏右滑仍顺畅打开左侧全屏会话栏并将聊天页向右推压', (tester) async {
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

    testWidgets('代码块横向滚动优先于左滑展开工作台，不互相打架', (tester) async {
      final host = await _pumpDualDrawerStage(tester);

      final gesture = await tester.startGesture(const Offset(320, 110));
      await gesture.moveBy(const Offset(-30, 0));
      await tester.pump();
      await gesture.moveBy(const Offset(-140, 0));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();

      expect(host.codeScrollController.offset, greaterThan(50));
      expect(host.workbench.isOpen, isFalse);
      expect(host.workbench.progress, closeTo(0.0, 0.01));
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
