import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/features/chat/chat_drawer_push_back.dart';

const _view = Size(400, 800);
const _drawerWidth = 300.0;
const _fullScale = 0.9;
// 满进度时卡片右缘离屏幕 8dp：400 * (1 - 0.9) / 2 - 8 = 12dp 平移。
const _fullShift = 12.0;

class _Host {
  _Host(this.controller);

  final ChatDrawerPushBackController controller;
  var bodyTaps = 0;
  var contentPaintCount = 0;
}

class _CountingPainter extends CustomPainter {
  _CountingPainter(this.onPaint);

  final VoidCallback onPaint;

  @override
  void paint(Canvas canvas, Size size) {
    onPaint();
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0x01000000),
    );
  }

  @override
  bool shouldRepaint(_CountingPainter oldDelegate) => false;
}

Future<_Host> _pumpHost(
  WidgetTester tester, {
  bool reduceMotion = false,
  bool dark = false,
  ValueNotifier<bool>? darkModeNotifier,
}) async {
  tester.view.physicalSize = _view;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final host = _Host(ChatDrawerPushBackController());
  addTearDown(host.controller.dispose);
  final controller = host.controller;

  Widget buildApp(bool isDark) => MaterialApp(
    theme: isDark ? AppTheme.dark() : AppTheme.light(),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
      child: child!,
    ),
    home: ChatDrawerPushBackScope(
      controller: controller,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        extendBodyBehindAppBar: true,
        drawerEdgeDragWidth: _view.width,
        // 与聊天页一致：系统返回等非触摸开关由侧栏回调唤醒。
        onDrawerChanged: (_) => controller.wake(),
        appBar: PreferredSize(
          preferredSize: const Size.fromHeight(64),
          child: ChatDrawerPushBackSurface.topBar(
            controller: controller,
            child: const SizedBox.expand(key: ValueKey('top-bar')),
          ),
        ),
        drawer: ChatDrawerPushBackProbe(
          controller: controller,
          child: const Drawer(width: _drawerWidth),
        ),
        body: ChatDrawerPushBackSurface.body(
          controller: controller,
          child: Stack(
            children: [
              CustomPaint(
                key: const ValueKey('content'),
                painter: _CountingPainter(() => host.contentPaintCount += 1),
                child: const SizedBox.expand(),
              ),
              Center(
                child: TextButton(
                  onPressed: () => host.bodyTaps += 1,
                  child: const Text('正文'),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  await tester.pumpWidget(
    darkModeNotifier == null
        ? buildApp(dark)
        : ValueListenableBuilder<bool>(
            valueListenable: darkModeNotifier,
            builder: (_, isDark, _) => buildApp(isDark),
          ),
  );
  return host;
}

ScaffoldState _scaffold(WidgetTester tester) =>
    tester.state<ScaffoldState>(find.byType(Scaffold));

Rect _content(WidgetTester tester) =>
    tester.getRect(find.byKey(const ValueKey('content')));

/// 按卡片变换推算：绕屏幕中心缩放，再向右平移。
Rect _expectedCard(double progress, {double height = 800}) {
  final scale = 1 - (1 - _fullScale) * progress;
  final shift = _fullShift * progress;
  final cx = _view.width / 2;
  final cy = _view.height / 2;
  return Rect.fromLTRB(
    cx + (0 - cx) * scale + shift,
    cy + (0 - cy) * scale,
    cx + (_view.width - cx) * scale + shift,
    cy + (height - cy) * scale,
  );
}

void _expectRect(Rect actual, Rect expected) {
  expect(actual.left, moreOrLessEquals(expected.left, epsilon: 0.5));
  expect(actual.top, moreOrLessEquals(expected.top, epsilon: 0.5));
  expect(actual.right, moreOrLessEquals(expected.right, epsilon: 0.5));
  expect(actual.bottom, moreOrLessEquals(expected.bottom, epsilon: 0.5));
}

void main() {
  for (final dark in [false, true]) {
    testWidgets('${dark ? "深色" : "浅色"}侧栏展开时正文与顶栏一起向后缩成卡片，收起后复原且可点', (
      tester,
    ) async {
      final host = await _pumpHost(tester, dark: dark);
      _expectRect(_content(tester), Offset.zero & _view);

      _scaffold(tester).openDrawer();
      await tester.pumpAndSettle();
      expect(host.controller.progress, 1);
      final card = _expectedCard(1);
      _expectRect(_content(tester), card);
      // 满进度卡片右缘与屏幕保留 8dp。
      expect(card.right, moreOrLessEquals(_view.width - 8));
      // 顶栏与正文共用同一舞台变换，左上角重合。
      final bar = tester.getRect(find.byKey(const ValueKey('top-bar')));
      expect(bar.topLeft, offsetMoreOrLessEquals(card.topLeft, epsilon: 0.5));
      expect(bar.width, moreOrLessEquals(_view.width * _fullScale));

      _scaffold(tester).closeDrawer();
      await tester.pumpAndSettle();
      expect(host.controller.progress, 0);
      _expectRect(_content(tester), Offset.zero & _view);
      await tester.tap(find.text('正文'));
      expect(host.bodyTaps, 1);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('拖动侧栏时卡片在同一帧按侧栏露出比例缩放，松手后停稳不再逐帧刷新', (tester) async {
    final host = await _pumpHost(tester);
    final drawer = find.byType(Drawer);
    final drag = await tester.startGesture(const Offset(60, 400));
    await drag.moveBy(const Offset(30, 0));
    await tester.pump();

    for (final step in [60.0, 45.0, -70.0, 90.0]) {
      await drag.moveBy(Offset(step, 0));
      await tester.pump();
      final progress = tester.getRect(drawer).right / _drawerWidth;
      expect(progress, inExclusiveRange(0, 1));
      // 与本帧侧栏位置一致，不落后一帧。
      expect(
        host.controller.progress,
        moreOrLessEquals(progress, epsilon: 1e-3),
      );
      _expectRect(_content(tester), _expectedCard(progress));
    }

    await drag.up();
    await tester.pumpAndSettle();
    expect(_scaffold(tester).isDrawerOpen, isTrue);
    _expectRect(_content(tester), _expectedCard(1));
    // 停稳后不再持续请求帧，侧栏常开也不耗电。
    expect(tester.binding.hasScheduledFrame, isFalse);

    // 停稳后从遮罩上拖回：触摸重新唤醒，卡片继续跟随。
    final closing = await tester.startGesture(const Offset(360, 400));
    await closing.moveBy(const Offset(-30, 0));
    await tester.pump();
    await closing.moveBy(const Offset(-180, 0));
    await tester.pump();
    final progress = tester.getRect(drawer).right / _drawerWidth;
    // 过半松手才会收起。
    expect(progress, inExclusiveRange(0, 0.5));
    _expectRect(_content(tester), _expectedCard(progress));
    await closing.up();
    await tester.pumpAndSettle();
    expect(_scaffold(tester).isDrawerOpen, isFalse);
    _expectRect(_content(tester), Offset.zero & _view);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('侧栏停稳后系统返回关闭，卡片随侧栏逐帧复原', (tester) async {
    final host = await _pumpHost(tester);
    _scaffold(tester).openDrawer();
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);

    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final drawerRight = tester.getRect(find.byType(Drawer)).right;
    final progress = drawerRight / _drawerWidth;
    expect(progress, inExclusiveRange(0, 1));
    expect(host.controller.progress, moreOrLessEquals(progress, epsilon: 1e-3));
    _expectRect(_content(tester), _expectedCard(progress));

    await tester.pumpAndSettle();
    expect(find.byType(Drawer), findsNothing);
    expect(host.controller.progress, 0);
    _expectRect(_content(tester), Offset.zero & _view);
  });

  testWidgets('减少动态效果时侧栏照常开关，正文保持原位不缩放', (tester) async {
    final host = await _pumpHost(tester, reduceMotion: true);
    _scaffold(tester).openDrawer();
    await tester.pumpAndSettle();
    expect(_scaffold(tester).isDrawerOpen, isTrue);
    expect(host.controller.progress, 0);
    _expectRect(_content(tester), Offset.zero & _view);

    _scaffold(tester).closeDrawer();
    await tester.pumpAndSettle();
    await tester.tap(find.text('正文'));
    expect(host.bodyTaps, 1);
    expect(host.controller.debugSnapshotCaptureCount, 0);
    expect(host.controller.debugHasActiveSnapshot, isFalse);
  });

  testWidgets('推压全周期只捕获一次纹理快照、不重绘正文子树，收起后立即释放纹理', (tester) async {
    final host = await _pumpHost(tester);
    final controller = host.controller;
    final paintsBefore = host.contentPaintCount;
    controller.debugResetMetrics();

    final drag = await tester.startGesture(const Offset(40, 400));
    await drag.moveBy(const Offset(30, 0));
    await tester.pump();
    for (final step in [50.0, 60.0, 50.0, -40.0, 70.0]) {
      await drag.moveBy(Offset(step, 0));
      await tester.pump(const Duration(milliseconds: 8));
    }
    await drag.up();
    await tester.pumpAndSettle();

    expect(_scaffold(tester).isDrawerOpen, isTrue);
    expect(controller.debugHasActiveSnapshot, isTrue);
    // 顶栏与正文各捕获 1 次快照，拖动与惯性落定期间不重复捕获、不回退实时重绘。
    expect(controller.debugSnapshotCaptureCount, 2);
    expect(controller.debugLivePaintCountDuringPushBack, 0);
    expect(host.contentPaintCount, paintsBefore);

    // 拖动收起复用已有快照，不额外捕获也不重绘正文。
    final closing = await tester.startGesture(const Offset(360, 400));
    await closing.moveBy(const Offset(-30, 0));
    await tester.pump(const Duration(milliseconds: 8));
    await closing.moveBy(const Offset(-200, 0));
    await tester.pump(const Duration(milliseconds: 8));
    await closing.up();
    await tester.pumpAndSettle();

    expect(_scaffold(tester).isDrawerOpen, isFalse);
    expect(controller.debugHasActiveSnapshot, isFalse);
    expect(controller.debugSnapshotCaptureCount, 2);
    expect(controller.debugLivePaintCountDuringPushBack, 0);
    expect(host.contentPaintCount, paintsBefore);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('侧栏停稳时切换深浅主题或失效快照，关闭时刷新画面且不留残影与纹理泄漏', (tester) async {
    final darkMode = ValueNotifier<bool>(false);
    addTearDown(darkMode.dispose);
    final host = await _pumpHost(tester, darkModeNotifier: darkMode);
    final controller = host.controller;

    _scaffold(tester).openDrawer();
    await tester.pumpAndSettle();
    expect(controller.debugHasActiveSnapshot, isTrue);

    // 侧栏停稳打开时切换深色主题，应释放旧快照进入实时过渡。
    darkMode.value = true;
    await tester.pump();
    await tester.pumpAndSettle();
    expect(controller.debugHasActiveSnapshot, isFalse);

    // 随后收起侧栏：按新主题重新捕获快照平滑复原，收起后立即释放。
    final capturesBeforeClose = controller.debugSnapshotCaptureCount;
    _scaffold(tester).closeDrawer();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    expect(
      controller.debugSnapshotCaptureCount,
      greaterThan(capturesBeforeClose),
    );
    await tester.pumpAndSettle();
    expect(controller.progress, 0);
    expect(controller.debugHasActiveSnapshot, isFalse);

    // 显式失效快照（如侧栏切换会话）后也能平滑收起并释放纹理。
    _scaffold(tester).openDrawer();
    await tester.pumpAndSettle();
    expect(controller.debugHasActiveSnapshot, isTrue);
    controller.invalidateSnapshots();
    await tester.pump();
    expect(controller.debugHasActiveSnapshot, isFalse);
    _scaffold(tester).closeDrawer();
    await tester.pumpAndSettle();
    expect(controller.debugHasActiveSnapshot, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('侧栏打开期间窗口尺寸或 DPR 变化时自动废弃旧快照并正常复原', (tester) async {
    final host = await _pumpHost(tester);
    final controller = host.controller;

    _scaffold(tester).openDrawer();
    await tester.pumpAndSettle();
    expect(controller.debugHasActiveSnapshot, isTrue);

    tester.view.devicePixelRatio = 2;
    await tester.pump();
    // DPR 变化后先清空旧分辨率快照并实时刷新一帧，再次移动收起时按新 DPR 重抓快照。
    expect(controller.debugHasActiveSnapshot, isFalse);

    _scaffold(tester).closeDrawer();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    expect(controller.debugSnapshotCaptureCount, greaterThan(2));
    await tester.pumpAndSettle();
    expect(controller.progress, 0);
    expect(controller.debugHasActiveSnapshot, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点击侧栏切会话（伴随 pointer wake 与快照失效）后收起全程复用单张新纹理、零逐帧重绘', (
    tester,
  ) async {
    final host = await _pumpHost(tester);
    final controller = host.controller;

    _scaffold(tester).openDrawer();
    await tester.pumpAndSettle();
    expect(controller.debugHasActiveSnapshot, isTrue);

    // 模拟点击侧栏会话项：Listener.onPointerUp 会先调用 wake() 将停稳态置为 false，
    // 紧接着 activeConversationProvider 变更触发 invalidateSnapshots()。
    controller.wake();
    controller.invalidateSnapshots();
    // 模拟 ConversationDrawer._openConversation 等待 endOfFrame：首帧先实绘一次新会话。
    await tester.pump();
    expect(controller.debugHasActiveSnapshot, isFalse);

    // 开始收起侧栏：此后必须立即捕获单张新纹理，收起全过程 0 次逐帧实绘矢量字形。
    controller.debugResetMetrics();
    _scaffold(tester).closeDrawer();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    expect(controller.debugSnapshotCaptureCount, greaterThanOrEqualTo(1));
    expect(controller.debugLivePaintCountDuringPushBack, 0);

    await tester.pumpAndSettle();
    expect(controller.progress, 0);
    expect(controller.debugHasActiveSnapshot, isFalse);
    expect(controller.debugLivePaintCountDuringPushBack, 0);
    expect(tester.takeException(), isNull);
  });
}
