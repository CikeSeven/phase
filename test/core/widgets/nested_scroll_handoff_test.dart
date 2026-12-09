import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/widgets/nested_scroll_handoff.dart';

void main() {
  Widget buildHarness({
    required ScrollController outerController,
    required Widget innerChild,
    bool dark = false,
  }) {
    return MaterialApp(
      theme: dark ? AppTheme.dark() : AppTheme.light(),
      home: Scaffold(
        body: ListView(
          controller: outerController,
          children: [
            for (var i = 0; i < 8; i++)
              SizedBox(height: 120, child: Center(child: Text('上方消息 $i'))),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: innerChild,
            ),
            for (var i = 0; i < 16; i++)
              SizedBox(height: 120, child: Center(child: Text('下方消息 $i'))),
          ],
        ),
      ),
    );
  }

  group('NestedScrollHandoffController & NestedScrollArea', () {
    testWidgets('内层正常滑动不牵动外层，触边继续滑动无缝移交外层原生拖动并保留惯性 Fling', (tester) async {
      tester.view.physicalSize = const Size(390, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final outerController = ScrollController(initialScrollOffset: 760);
      final innerController = NestedScrollHandoffController();
      addTearDown(() {
        outerController.dispose();
        innerController.dispose();
      });

      await tester.pumpWidget(
        buildHarness(
          outerController: outerController,
          innerChild: SizedBox(
            key: const ValueKey('inner-box'),
            height: 160,
            child: NestedScrollArea(
              controller: innerController,
              child: Column(
                children: [
                  for (var i = 0; i < 20; i++)
                    SizedBox(height: 30, child: Text('卡片行 $i')),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final innerBox = find.byKey(const ValueKey('inner-box'));
      expect(innerController.position.maxScrollExtent, greaterThan(200));
      final initialOuter = outerController.offset;

      // 1) 在内层边界内向上滑（手指上移）：只滚内层，外层完全不动。
      await tester.drag(innerBox, const Offset(0, -100));
      await tester.pumpAndSettle();
      expect(innerController.offset, greaterThan(50));
      expect(outerController.offset, closeTo(initialOuter, 0.5));

      // 2) 回到内层顶部后，直接向下快速猛划（fling）：零延迟移交外层并产生显著惯性滑行！
      innerController.jumpTo(0);
      await tester.pumpAndSettle();
      final outerBeforeFling = outerController.offset;
      await tester.fling(innerBox, const Offset(0, 140), 1800);
      final outerRightAfterRelease = outerController.offset;
      await tester.pumpAndSettle();
      final outerAfterCoast = outerController.offset;

      // 松手瞬间已跟手移动，松手后惯性继续滑行远超过拖动距离。
      expect(outerRightAfterRelease, lessThan(outerBeforeFling - 60));
      expect(outerAfterCoast, lessThan(outerRightAfterRelease - 120));
      expect(innerController.offset, closeTo(0, 0.5));

      // 3) 滚到距内层底部 40dp 处，单指一次上滑 160dp 跨越底部边界：
      // 同一手势内先滚满内层，剩余位移与速度自然无缝交棒给外层继续滑行。
      outerController.jumpTo(760);
      await tester.pumpAndSettle();
      final nearBottom = innerController.position.maxScrollExtent - 40;
      innerController.jumpTo(nearBottom);
      await tester.pumpAndSettle();
      final outerBeforeCross = outerController.offset;

      await tester.fling(innerBox, const Offset(0, -160), 1600);
      final outerAtCrossRelease = outerController.offset;
      await tester.pumpAndSettle();
      final outerAfterCrossCoast = outerController.offset;

      expect(
        innerController.offset,
        closeTo(innerController.position.maxScrollExtent, 0.5),
      );
      expect(outerAtCrossRelease, greaterThan(outerBeforeCross + 60));
      expect(outerAfterCrossCoast, greaterThan(outerAtCrossRelease + 100));
      expect(tester.takeException(), isNull);
    });

    testWidgets('同一手势交棒给外层后，不抬手反向微调继续由外层响应而不回陷内层', (tester) async {
      tester.view.physicalSize = const Size(390, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final outerController = ScrollController(initialScrollOffset: 760);
      final innerController = NestedScrollHandoffController();
      addTearDown(() {
        outerController.dispose();
        innerController.dispose();
      });

      await tester.pumpWidget(
        buildHarness(
          outerController: outerController,
          innerChild: SizedBox(
            key: const ValueKey('inner-box'),
            height: 160,
            child: NestedScrollArea(
              controller: innerController,
              child: Column(
                children: [
                  for (var i = 0; i < 20; i++)
                    SizedBox(height: 30, child: Text('卡片行 $i')),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final center = tester.getCenter(find.byKey(const ValueKey('inner-box')));
      final gesture = await tester.startGesture(center);
      // 内层在顶部（offset = 0），手指向下拖动 -> 立即交棒给外层。
      await gesture.moveBy(const Offset(0, 30));
      await tester.pump();
      await gesture.moveBy(const Offset(0, 80));
      await tester.pump();
      final outerAfterDown = outerController.offset;
      expect(outerAfterDown, lessThan(760));

      // 不抬手反向向上滑 50dp：应调整外层偏移，内层保持在 0 不回陷。
      await gesture.moveBy(const Offset(0, -50));
      await tester.pump();
      expect(outerController.offset, greaterThan(outerAfterDown + 30));
      expect(innerController.offset, closeTo(0, 0.5));

      await gesture.up();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'reverse: true 终端列表与 NestedScrollArea.builder 同样支持无缝移交与惯性 Fling',
      (tester) async {
        tester.view.physicalSize = const Size(390, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final outerController = ScrollController(initialScrollOffset: 760);
        final innerController = NestedScrollHandoffController();
        addTearDown(() {
          outerController.dispose();
          innerController.dispose();
        });

        await tester.pumpWidget(
          buildHarness(
            outerController: outerController,
            dark: true,
            innerChild: SizedBox(
              key: const ValueKey('rev-terminal'),
              height: 140,
              child: NestedScrollArea.builder(
                controller: innerController,
                reverse: true,
                builder: (context, controller, physics) => ListView.builder(
                  controller: controller,
                  reverse: true,
                  primary: false,
                  physics: physics,
                  itemCount: 30,
                  itemBuilder: (_, i) =>
                      SizedBox(height: 24, child: Text('终端行 $i')),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final box = find.byKey(const ValueKey('rev-terminal'));
        expect(innerController.offset, closeTo(0, 0.5));

        // reverse: true 时初始贴底（offset == 0），手指继续上滑应无缝移交给外层向下滚并带惯性！
        final outerBefore = outerController.offset;
        await tester.fling(box, const Offset(0, -140), 1600);
        final outerAtRelease = outerController.offset;
        await tester.pumpAndSettle();
        expect(outerAtRelease, greaterThan(outerBefore + 60));
        expect(outerController.offset, greaterThan(outerAtRelease + 100));

        // 手指向下滑：消费内层 reverse 方向回看更早日志，不牵动外层。
        outerController.jumpTo(760);
        await tester.pumpAndSettle();
        final outerMid = outerController.offset;
        await tester.drag(box, const Offset(0, 100));
        await tester.pumpAndSettle();
        expect(innerController.offset, greaterThan(40));
        expect(outerController.offset, closeTo(outerMid, 0.5));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('边界与异常路径：内容未溢出不抢手势、无外层不抛错、拖动中途卸载卡片安全取消外层拖动、滚轮越界转发', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      // 1) 无外层 Scrollable（独立卡片）：边界拖动与滚轮不抛异常。
      final standaloneController = NestedScrollHandoffController();
      addTearDown(standaloneController.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SizedBox(
              key: const ValueKey('standalone'),
              height: 120,
              child: NestedScrollArea(
                controller: standaloneController,
                child: Column(
                  children: [
                    for (var i = 0; i < 15; i++)
                      SizedBox(height: 24, child: Text('独立行 $i')),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.fling(
        find.byKey(const ValueKey('standalone')),
        const Offset(0, 120),
        1200,
      );
      await tester.pumpAndSettle();
      expect(standaloneController.offset, closeTo(0, 0.5));
      expect(tester.takeException(), isNull);

      // 2) 内容未超限高时不抢手势：直接驱动外层滚动。
      final outerController = ScrollController(initialScrollOffset: 760);
      final showInner = ValueNotifier<bool>(true);
      final shortController = NestedScrollHandoffController();
      final removableController = NestedScrollHandoffController();
      addTearDown(() {
        outerController.dispose();
        showInner.dispose();
        shortController.dispose();
        removableController.dispose();
      });

      await tester.pumpWidget(
        buildHarness(
          outerController: outerController,
          innerChild: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                key: const ValueKey('short-box'),
                height: 120,
                child: NestedScrollArea(
                  controller: shortController,
                  child: const SizedBox(height: 40, child: Text('短内容')),
                ),
              ),
              const SizedBox(height: 12),
              ValueListenableBuilder<bool>(
                valueListenable: showInner,
                builder: (_, visible, _) => visible
                    ? SizedBox(
                        key: const ValueKey('removable-box'),
                        height: 120,
                        child: NestedScrollArea(
                          controller: removableController,
                          child: Column(
                            children: [
                              for (var i = 0; i < 15; i++)
                                SizedBox(height: 24, child: Text('可卸载行 $i')),
                            ],
                          ),
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      final outerBeforeShort = outerController.offset;
      await tester.drag(
        find.byKey(const ValueKey('short-box')),
        const Offset(0, -100),
      );
      await tester.pumpAndSettle();
      expect(outerController.offset, greaterThan(outerBeforeShort + 40));

      // 3) 鼠标滚轮越界转发：内层剩余少量空间时，溢出增量精准转发给外层。
      outerController.jumpTo(760);
      await tester.pumpAndSettle();
      removableController.jumpTo(10);
      await tester.pumpAndSettle();
      final outerBeforeWheel = outerController.offset;
      final wheelCenter = tester.getCenter(
        find.byKey(const ValueKey('removable-box')),
      );
      tester.binding.handlePointerEvent(
        PointerScrollEvent(
          position: wheelCenter,
          scrollDelta: const Offset(0, -60),
        ),
      );
      await tester.pumpAndSettle();
      expect(removableController.offset, closeTo(0, 0.5));
      expect(outerController.offset, closeTo(outerBeforeWheel - 50, 1.5));

      // 4) 交棒给外层后，拖动中途内层被折叠卸载：外层拖动安全取消且恢复可自由操作。
      final gesture = await tester.startGesture(wheelCenter);
      await gesture.moveBy(const Offset(0, 30));
      await tester.pump();
      await gesture.moveBy(const Offset(0, 60));
      await tester.pump();
      showInner.value = false;
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(outerController.position.activity, isA<IdleScrollActivity>());
      expect(tester.takeException(), isNull);
    });
  });
}
