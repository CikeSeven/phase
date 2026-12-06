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
}

Future<_Host> _pumpHost(
  WidgetTester tester, {
  bool reduceMotion = false,
  bool dark = false,
}) async {
  tester.view.physicalSize = _view;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final host = _Host(ChatDrawerPushBackController());
  addTearDown(host.controller.dispose);
  final controller = host.controller;
  await tester.pumpWidget(
    MaterialApp(
      theme: dark ? AppTheme.dark() : AppTheme.light(),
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
                const SizedBox.expand(key: ValueKey('content')),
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
  });
}
