import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:phase/app.dart';
import 'package:phase/core/router/app_router.dart';
import 'package:phase/core/theme/app_motion.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/widgets/app_dialog_reveal.dart';
import 'package:phase/core/widgets/app_option_sheet.dart';
import 'package:phase/core/widgets/app_sheet.dart';
import 'package:phase/core/widgets/qiaoyue_primitives.dart';
import 'package:phase/core/widgets/settings_list_motion.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/assistant.dart';
import 'package:phase/data/models/conversation.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/repositories/provider_profile_repository.dart';
import 'package:phase/features/assistants/assistants_page.dart';
import 'package:phase/features/chat/chat_controller.dart';
import 'package:phase/features/commands/command_channel_driver.dart';
import 'package:phase/features/execution/channel_driver.dart';
import 'package:phase/features/execution/execution_api.g.dart';
import 'package:phase/features/execution/execution_setup_controller.dart';
import 'package:phase/features/settings/predictive_back_controller.dart';
import 'package:phase/features/settings/settings_appearance_page.dart';
import 'package:phase/features/settings/settings_home_list.dart';
import 'package:phase/features/settings/settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_channel_driver.dart';
import '../support/fake_command_channel_driver.dart';

class _NoopSetupApi extends ExecutionSetupApi {
  @override
  Future<List<InstalledApplication>> installedApplications() async => const [];

  @override
  Future<void> openPermissionSettings(PermissionScreen screen) async {}
}

void main() {
  test('页面水平入场与滑出曲线起手顺滑、零超调且端点收敛', () {
    for (final curve in [AppMotion.pageEnterCurve, AppMotion.pageExitCurve]) {
      expect(curve.transform(0), closeTo(0, 1e-6));
      expect(curve.transform(1), closeTo(1, 1e-6));
      expect(curve.transform(0.1), greaterThan(0.25));
      for (var i = 0; i <= 100; i++) {
        final value = curve.transform(i / 100);
        expect(value, greaterThanOrEqualTo(0));
        expect(value, lessThanOrEqualTo(1.0));
      }
    }
  });

  testWidgets('设置页拖动和取消保持原位，松手后才全宽向右滑出', (tester) async {
    const screenSize = Size(390, 844);
    tester.view.physicalSize = screenSize;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final router = await _pumpPhaseApp(tester);
    router.push('/settings');
    await tester.pumpAndSettle();

    final route =
        ModalRoute.of(tester.element(find.byType(SettingsPage)))!
            as PageRoute<void>;
    expect(route.popGestureEnabled, isTrue);

    final restRect = tester.getRect(find.byType(SettingsPage));
    expect(restRect, const Rect.fromLTWH(0, 0, 390, 844));

    final search = find.byKey(const ValueKey('settings-search-field'));
    final fieldRect = tester.getRect(search);
    await tester.enterText(
      find.descendant(of: search, matching: find.byType(TextField)),
      'theme',
    );
    await tester.pumpAndSettle();
    expect(tester.getRect(search), fieldRect);

    expect(
      await _backEvent(
        tester,
        'startBackGesture',
        progress: 0,
        swipeEdge: 0,
        touchY: 320,
      ),
      isTrue,
    );
    await _backEvent(
      tester,
      'updateBackGestureProgress',
      progress: 0.55,
      swipeEdge: 0,
      touchY: 560,
    );
    await tester.pump();

    expect(route.popGestureInProgress, isFalse);
    expect(route.animation!.value, 1);
    expect(tester.getRect(find.byType(SettingsPage)), restRect);

    // 手指继续向上剧烈滑动，纵轴依然固定不变。
    await _backEvent(
      tester,
      'updateBackGestureProgress',
      progress: 0.55,
      swipeEdge: 0,
      touchY: 100,
    );
    await tester.pump();
    final afterVerticalMoveRect = tester.getRect(find.byType(SettingsPage));
    expect(
      afterVerticalMoveRect.center.dy,
      closeTo(screenSize.height / 2, 0.5),
    );

    // 取消手势后仍在本页。
    await _backEvent(tester, 'cancelBackGesture');
    await tester.pumpAndSettle();
    expect(route.popGestureInProgress, isFalse);
    expect(route.animation!.value, 1);
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(find.text('theme'), findsOneWidget);
    expect(tester.getRect(search), fieldRect);
    final restoredRect = tester.getRect(find.byType(SettingsPage));
    expect(restoredRect.width, closeTo(screenSize.width, 0.5));
    expect(restoredRect.left, closeTo(0, 0.5));

    // 再次从左侧拖动并松手提交：页面从当前位置向右滑出屏幕。
    expect(
      await _backEvent(tester, 'startBackGesture', progress: 0, swipeEdge: 0),
      isTrue,
    );
    await _backEvent(
      tester,
      'updateBackGestureProgress',
      progress: 0.7,
      swipeEdge: 0,
    );
    await tester.pump();
    final beforeCommitRect = tester.getRect(find.byType(SettingsPage));

    await _backEvent(tester, 'commitBackGesture');
    await tester.pump();
    await tester.pump(AppMotion.pageClose ~/ 5);
    final midCommitRect = tester.getRect(find.byType(SettingsPage));
    expect(midCommitRect.left, greaterThan(beforeCommitRect.width * .4));
    expect(midCommitRect.top, 0);
    expect(midCommitRect.size, restRect.size);

    await tester.pump(const Duration(milliseconds: 90));
    final lateCommitRect = tester.getRect(find.byType(SettingsPage));
    expect(lateCommitRect.left, greaterThan(midCommitRect.left));

    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsNothing);
    expect(find.text('向相月提问'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('设置子页只做水平转场，快速返回连续，右侧手势松手才退出', (tester) async {
    final router = await _pumpPhaseApp(tester);
    router.push('/settings');
    await tester.pumpAndSettle();
    final page = find.byType(SettingsAppearancePage);
    router.push('/settings/appearance');
    await tester.pump();
    await tester.pump(AppMotion.pageOpen ~/ 4);
    final before = tester.getRect(page);
    expect(before.left, inExclusiveRange(0, before.width));
    expect(before.top, 0);
    router.pop();
    await tester.pump();
    expect(tester.getRect(page), before);
    await tester.pumpAndSettle();

    router.push('/settings/appearance');
    await tester.pumpAndSettle();
    final rest = tester.getRect(page);
    expect(
      await _backEvent(tester, 'startBackGesture', progress: 0, swipeEdge: 1),
      isTrue,
    );
    await _backEvent(
      tester,
      'updateBackGestureProgress',
      progress: 1,
      swipeEdge: 1,
    );
    await tester.pump();
    expect(tester.getRect(page), rest);
    await _backEvent(tester, 'commitBackGesture');
    await tester.pump();
    await tester.pump(AppMotion.pageClose ~/ 5);
    expect(tester.getRect(page).left, greaterThan(rest.width * .4));
    expect(tester.getRect(page).top, 0);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);
  });

  testWidgets('图像与视频从各自入口展开，点遮罩可原路收回，提前关闭位置连续', (tester) async {
    final router = await _pumpPhaseApp(tester);
    router.push('/settings/extensions');
    await tester.pumpAndSettle();
    final reveal = find.byType(AppDialogReveal);
    final face = find
        .descendant(of: reveal, matching: find.byType(FadeTransition))
        .first;
    for (final label in ['图像生成', '视频生成']) {
      final row = find.text(label);
      final entry = tester.getCenter(row);
      await tester.tap(row);
      await tester.pump();
      final source = tester.widget<AppDialogReveal>(reveal).origin;
      final origin = source.bounds;
      expect(origin.contains(entry), isTrue);
      final preview = find.descendant(
        of: reveal,
        matching: find.byType(QiaoyueSettingsRow),
      );
      final title = find.descendant(of: preview, matching: find.text(label));
      expect(tester.getCenter(title), entry);
      expect(tester.getRect(preview), origin);
      expect(tester.widget<FadeTransition>(face).opacity.value, 0);
      final dialog = tester.widget<Dialog>(find.byType(Dialog));
      expect((dialog.shape! as RoundedRectangleBorder).side, BorderSide.none);
      final start = source.corners.toRRect(
        origin.shift(-tester.getTopLeft(reveal)),
      );
      expect(
        reveal,
        paints
          ..rrect(rrect: start)
          ..drrect(outer: start, inner: start.deflate(1)),
      );
      await tester.pump(AppMotion.cardBounce ~/ 5);
      final opening = (tester.getTopLeft(face) - origin.topLeft).distance;
      final mask = find.byType(AnimatedModalBarrier).last;
      double alpha() =>
          tester.widget<AnimatedModalBarrier>(mask).color.value!.a;
      final earlyAlpha = alpha();
      final opacity = tester.widget<FadeTransition>(face).opacity.value;
      expect(opacity, inExclusiveRange(0, 1));
      expect(tester.getCenter(title), isNot(entry));
      await tester.pumpAndSettle();
      final distance = (tester.getTopLeft(face) - origin.topLeft).distance;
      final fullAlpha = alpha();
      expect(earlyAlpha, inExclusiveRange(fullAlpha * .2, fullAlpha));
      await tester.tapAt(const Offset(4, 44));
      await tester.pump();
      await tester.pump(AppMotion.menuClose ~/ 5);
      expect(alpha(), inExclusiveRange(0, fullAlpha * .8));
      final closing =
          distance - (tester.getTopLeft(face) - origin.topLeft).distance;
      expect(closing, greaterThan(distance * .4));
      expect(closing, closeTo(opening, .5));
      expect(
        tester.widget<FadeTransition>(face).opacity.value,
        closeTo(1 - opacity, .01),
      );
      await tester.pumpAndSettle();
      expect(reveal, findsNothing);
      expect(tester.getCenter(row), entry);

      await tester.tap(row);
      await tester.pump();
      await tester.pump(AppMotion.cardBounce ~/ 4);
      final before = tester.getCenter(face);
      final beforeAlpha = alpha();
      await tester.tapAt(const Offset(4, 44));
      await tester.pump();
      expect(tester.getCenter(face), before);
      expect(alpha(), closeTo(beforeAlpha, .001));
      await tester.pumpAndSettle();
      expect(reveal, findsNothing);
    }
  });

  testWidgets('深色主题下从底部图像与视频面板展开，收回仍停在原入口', (tester) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    final router = await _pumpPhaseApp(tester);
    router.push('/settings');
    await tester.pumpAndSettle();
    await tester.tap(find.text('图像与视频'));
    await tester.pumpAndSettle();
    final entry = find.text('视频生成');
    final before = tester.getRect(entry);
    await tester.tap(entry);
    await tester.pump();
    final reveal = find.byType(AppDialogReveal);
    final preview = find.descendant(
      of: reveal,
      matching: find.byType(QiaoyueSettingsRow),
    );
    expect(
      tester.getRect(find.descendant(of: preview, matching: entry)),
      before,
    );
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(4, 44));
    await tester.pumpAndSettle();
    expect(reveal, findsNothing);
    expect(tester.getRect(entry), before);
    expect(find.byType(AppSheet), findsOneWidget);
  });

  testWidgets('从设置进入助手，右侧返回保持原尺寸，松手才水平退出到设置', (tester) async {
    const screenSize = Size(390, 844);
    tester.view.physicalSize = screenSize;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final router = await _pumpPhaseApp(tester);
    router.push('/settings');
    await tester.pumpAndSettle();
    await tester.tap(find.text('助手'));
    await tester.pumpAndSettle();

    final pageFinder = find.byType(AssistantsPage);
    expect(pageFinder, findsOneWidget);

    expect(
      await _backEvent(tester, 'startBackGesture', progress: 0, swipeEdge: 1),
      isTrue,
    );
    await _backEvent(
      tester,
      'updateBackGestureProgress',
      progress: 0.65,
      swipeEdge: 1,
    );
    await tester.pump();

    expect(tester.getRect(pageFinder), Offset.zero & screenSize);

    await _backEvent(tester, 'commitBackGesture');
    await tester.pump();
    await tester.pump(AppMotion.pageClose ~/ 5);
    final midRect = tester.getRect(pageFinder);
    expect(midRect.left, greaterThan(screenSize.width * .4));
    expect(midRect.top, 0);
    expect(midRect.size, screenSize);
    expect(tester.getRect(find.byType(SettingsPage)), Offset.zero & screenSize);

    await tester.pumpAndSettle();
    expect(find.byType(AssistantsPage), findsNothing);
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('开启返回手势预测后在当前设置页即时生效，保持滚动位置并恢复缩略拖动预览', (tester) async {
    const screenSize = Size(390, 844);
    tester.view.physicalSize = screenSize;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final router = await _pumpPhaseApp(tester);
    router.push('/settings');
    await tester.pumpAndSettle();

    final listScroll = find.descendant(
      of: find.byType(SettingsHomeList),
      matching: find.byType(Scrollable),
    );
    final row = find.byKey(const ValueKey('settings-predictive-back'));
    await tester.scrollUntilVisible(
      row,
      240,
      scrollable: listScroll,
      maxScrolls: 30,
    );
    await tester.pumpAndSettle();

    final scrollBeforeToggle = tester
        .state<ScrollableState>(listScroll)
        .position
        .pixels;
    expect(scrollBeforeToggle, greaterThan(0));

    // 原地开启开关：不重建设置页，滚动位置保持不变，且立刻启用跟手预测返回。
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(
      tester.state<ScrollableState>(listScroll).position.pixels,
      closeTo(scrollBeforeToggle, 0.5),
    );

    final route =
        ModalRoute.of(tester.element(find.byType(SettingsPage)))!
            as PageRoute<void>;

    expect(
      await _backEvent(
        tester,
        'startBackGesture',
        progress: 0,
        swipeEdge: 0,
        touchY: 320,
      ),
      isTrue,
    );
    await _backEvent(
      tester,
      'updateBackGestureProgress',
      progress: 0.6,
      swipeEdge: 0,
      touchY: 540,
    );
    await tester.pump();

    expect(route.popGestureInProgress, isTrue);
    final draggedRect = tester.getRect(find.byType(SettingsPage));
    expect(draggedRect.width, lessThan(screenSize.width * 0.95));
    expect(draggedRect.center.dx, greaterThan(screenSize.width / 2 + 4));
    expect(draggedRect.center.dy, closeTo(screenSize.height / 2, 0.5));
    _expectSettingsItemsVisible(tester, find.byType(SettingsPage));

    // 即使拖至满进度 (1.0)，列表项仍全程保持满不透明度与零偏移，不会变空白。
    await _backEvent(
      tester,
      'updateBackGestureProgress',
      progress: 1.0,
      swipeEdge: 0,
      touchY: 540,
    );
    await tester.pump();
    _expectSettingsItemsVisible(tester, find.byType(SettingsPage));

    // 取消手势平滑复原，复原过程与结束后列表项持续保持完全可见。
    await _backEvent(tester, 'cancelBackGesture');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    _expectSettingsItemsVisible(tester, find.byType(SettingsPage));
    await tester.pumpAndSettle();
    expect(route.popGestureInProgress, isFalse);
    expect(tester.getRect(find.byType(SettingsPage)), Offset.zero & screenSize);
    _expectSettingsItemsVisible(tester, find.byType(SettingsPage));

    // 再次拖动并提交：从当前缩略位置丝滑向右滑出，滑出过程列表项不淡出变空白。
    expect(
      await _backEvent(tester, 'startBackGesture', progress: 0, swipeEdge: 0),
      isTrue,
    );
    await _backEvent(
      tester,
      'updateBackGestureProgress',
      progress: 0.7,
      swipeEdge: 0,
    );
    await tester.pump();
    final beforeCommit = tester.getRect(find.byType(SettingsPage));
    _expectSettingsItemsVisible(tester, find.byType(SettingsPage));

    await _backEvent(tester, 'commitBackGesture');
    await tester.pump();
    await tester.pump(AppMotion.pageClose ~/ 5);
    final midCommit = tester.getRect(find.byType(SettingsPage));
    expect(midCommit.left, greaterThan(beforeCommit.left + 80));
    _expectSettingsItemsVisible(tester, find.byType(SettingsPage));
    await tester.pump(AppMotion.pageClose ~/ 3);
    _expectSettingsItemsVisible(tester, find.byType(SettingsPage));

    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsNothing);
    expect(find.text('向相月提问'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('开启返回手势预测后设置子页与助手页均恢复缩略预览，且快退与拖动中切关无异常', (tester) async {
    const screenSize = Size(390, 844);
    tester.view.physicalSize = screenSize;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final router = await _pumpPhaseApp(
      tester,
      initialPrefs: const {'settings_predictive_back_v1': true},
    );
    router.push('/settings');
    await tester.pumpAndSettle();

    // 开启态下普通推入中途打断返回，位置依然连续不跳变。
    final appearance = find.byType(SettingsAppearancePage);
    router.push('/settings/appearance');
    await tester.pump();
    await tester.pump(AppMotion.pageOpen ~/ 4);
    final midEnter = tester.getRect(appearance);
    expect(midEnter.left, inExclusiveRange(0, screenSize.width));
    router.pop();
    await tester.pump();
    expect(tester.getRect(appearance), midEnter);
    await tester.pumpAndSettle();

    // 设置子页预测返回满进度拖动时，列表项同样保持完全可见；常规返回仍照常执行退场淡出。
    router.push('/settings/appearance');
    await tester.pumpAndSettle();
    expect(
      await _backEvent(tester, 'startBackGesture', progress: 0, swipeEdge: 0),
      isTrue,
    );
    await _backEvent(
      tester,
      'updateBackGestureProgress',
      progress: 1.0,
      swipeEdge: 0,
    );
    await tester.pump();
    _expectSettingsItemsVisible(tester, appearance);
    await _backEvent(tester, 'cancelBackGesture');
    await tester.pumpAndSettle();
    router.pop();
    await tester.pump();
    await tester.pump(AppMotion.pageClose ~/ 2);
    final exitItems = find.descendant(
      of: appearance,
      matching: find.byType(SettingsListItem),
    );
    expect(exitItems, findsWidgets);
    final firstFade = tester.widget<FadeTransition>(
      find.descendant(
        of: exitItems.first,
        matching: find.byType(FadeTransition),
      ),
    );
    expect(firstFade.opacity.value, lessThan(1.0));
    await tester.pumpAndSettle();

    // 进入助手页：右缘拖动缩略并向左侧偏移，底页保持全尺寸静止，提交向右滑出。
    await tester.tap(find.text('助手'));
    await tester.pumpAndSettle();
    final assistants = find.byType(AssistantsPage);
    expect(assistants, findsOneWidget);

    expect(
      await _backEvent(tester, 'startBackGesture', progress: 0, swipeEdge: 1),
      isTrue,
    );
    await _backEvent(
      tester,
      'updateBackGestureProgress',
      progress: 0.65,
      swipeEdge: 1,
    );
    await tester.pump();

    final dragged = tester.getRect(assistants);
    expect(dragged.width, lessThan(screenSize.width * 0.95));
    expect(dragged.center.dx, lessThan(screenSize.width / 2 - 4));
    expect(screenSize.width - dragged.right, greaterThan(dragged.left));
    expect(dragged.left, greaterThan(0));
    expect(tester.getRect(find.byType(SettingsPage)), Offset.zero & screenSize);

    // 边界：拖动进行中突然关闭开关，自动释放预测手势状态并复原。
    final container = ProviderScope.containerOf(
      tester.element(find.byType(AssistantsPage)),
    );
    await container
        .read(settingsPredictiveBackControllerProvider.notifier)
        .setEnabled(false);
    await tester.pumpAndSettle();
    final route =
        ModalRoute.of(tester.element(find.byType(AssistantsPage)))!
            as PageRoute<void>;
    expect(route.popGestureInProgress, isFalse);
    expect(tester.getRect(assistants), Offset.zero & screenSize);

    // 重新开启后完整提交返回到设置页。
    await container
        .read(settingsPredictiveBackControllerProvider.notifier)
        .setEnabled(true);
    await tester.pumpAndSettle();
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
    final beforeCommit = tester.getRect(assistants);
    await _backEvent(tester, 'commitBackGesture');
    await tester.pump();
    await tester.pump(AppMotion.pageClose ~/ 5);
    expect(
      tester.getRect(assistants).left,
      greaterThan(beforeCommit.left + 80),
    );
    await tester.pumpAndSettle();
    expect(find.byType(AssistantsPage), findsNothing);
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('边界：拖动至满进度 (1.0) 后提交仍完整播放向右滑出动画', (tester) async {
    const screenSize = Size(390, 844);
    tester.view.physicalSize = screenSize;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final router = await _pumpPhaseApp(tester);
    router.push('/settings');
    await tester.pumpAndSettle();

    final route =
        ModalRoute.of(tester.element(find.byType(SettingsPage)))!
            as PageRoute<void>;

    expect(
      await _backEvent(tester, 'startBackGesture', progress: 0, swipeEdge: 0),
      isTrue,
    );
    await _backEvent(
      tester,
      'updateBackGestureProgress',
      progress: 1.0,
      swipeEdge: 0,
    );
    await tester.pump();
    expect(route.animation!.value, greaterThan(0));

    final beforeCommit = tester.getRect(find.byType(SettingsPage));
    await _backEvent(tester, 'commitBackGesture');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));

    // 未因 progress == 1.0 被跳过离场动画，页面仍可见且正在向右滑出。
    expect(find.byType(SettingsPage), findsOneWidget);
    final midCommit = tester.getRect(find.byType(SettingsPage));
    expect(midCommit.left, greaterThan(beforeCommit.left + 30));

    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('边界：侧栏进入设置后预测返回及取消均正常回到聊天页', (tester) async {
    const screenSize = Size(390, 844);
    tester.view.physicalSize = screenSize;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await _pumpPhaseApp(tester);

    await tester.tap(find.byTooltip('打开侧栏'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);

    expect(
      await _backEvent(tester, 'startBackGesture', progress: 0, swipeEdge: 0),
      isTrue,
    );
    await _backEvent(
      tester,
      'updateBackGestureProgress',
      progress: 0.55,
      swipeEdge: 0,
    );
    await tester.pump();
    await _backEvent(tester, 'cancelBackGesture');
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);

    expect(
      await _backEvent(tester, 'startBackGesture', progress: 0, swipeEdge: 0),
      isTrue,
    );
    await _backEvent(
      tester,
      'updateBackGestureProgress',
      progress: 0.7,
      swipeEdge: 0,
    );
    await tester.pump();
    await _backEvent(tester, 'commitBackGesture');
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsNothing);
    expect(find.text('向相月提问'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('边界：减少动画模式、按键事件与 PopScope(canPop: false) 不启动预测手势，深浅主题渲染无异常', (
    tester,
  ) async {
    const screenSize = Size(390, 844);
    tester.view.physicalSize = screenSize;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // 1. 深色主题下 PopScope(canPop: false) 禁止预测性返回拦截。
    final navKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navKey,
        theme: AppTheme.dark(),
        home: const Scaffold(body: Text('首页')),
      ),
    );
    navKey.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) =>
            const PopScope(canPop: false, child: Scaffold(body: Text('拦截页'))),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      await _backEvent(tester, 'startBackGesture', progress: 0, swipeEdge: 0),
      isFalse,
    );

    // 2. 普通页面在按键事件 (touchOffset == null) 下不接管预测手势。
    navKey.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('深色子页')),
      ),
    );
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

    // 3. 深色主题正常预测返回并提交，无异常。
    expect(
      await _backEvent(tester, 'startBackGesture', progress: 0, swipeEdge: 0),
      isTrue,
    );
    await _backEvent(
      tester,
      'updateBackGestureProgress',
      progress: 0.6,
      swipeEdge: 0,
    );
    await tester.pump();
    await _backEvent(tester, 'commitBackGesture');
    await tester.pumpAndSettle();
    expect(find.text('深色子页'), findsNothing);
    expect(find.text('拦截页'), findsOneWidget);

    // 4. 减少动画模式下不启动预测手势。
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(size: screenSize, disableAnimations: true),
        child: MaterialApp(
          navigatorKey: navKey,
          theme: AppTheme.light(),
          home: const Scaffold(body: Text('首页')),
        ),
      ),
    );
    navKey.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('无动画子页')),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      await _backEvent(tester, 'startBackGesture', progress: 0, swipeEdge: 0),
      isFalse,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('底部弹出面板触发预测性返回时缩小并向下移、横轴居中，可取消，松手后向下滑出', (tester) async {
    const screenSize = Size(390, 844);
    tester.view.physicalSize = screenSize;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showAppOptionSheet<void>(
                  context: context,
                  backgroundColor: Colors.transparent,
                  builder: (_) => const AppSheet(
                    title: '选择操作',
                    scrollableChild: false,
                    fitContent: true,
                    child: SizedBox(height: 220, child: Text('面板正文')),
                  ),
                ),
                child: const Text('打开面板'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('打开面板'));
    await tester.pumpAndSettle();
    expect(find.byType(AppSheet), findsOneWidget);

    final route = ModalRoute.of(tester.element(find.byType(AppSheet)))!;
    final restRect = tester.getRect(find.byType(AppSheet));
    expect(restRect.width, closeTo(screenSize.width, 0.5));
    expect(restRect.center.dx, closeTo(screenSize.width / 2, 0.5));

    // 从左侧或右侧边缘划入均向下预览且保持水平居中。
    expect(
      await _backEvent(tester, 'startBackGesture', progress: 0, swipeEdge: 1),
      isTrue,
    );
    await _backEvent(
      tester,
      'updateBackGestureProgress',
      progress: 0.65,
      swipeEdge: 1,
    );
    await tester.pump();

    expect(route.popGestureInProgress, isTrue);
    final draggedRect = tester.getRect(find.byType(AppSheet));
    expect(draggedRect.width, lessThan(restRect.width * 0.96));
    expect(draggedRect.top, greaterThan(restRect.top + 20));
    expect(draggedRect.center.dx, closeTo(screenSize.width / 2, 0.5));

    // 取消手势后平滑复原，面板保持打开且 userGestureInProgress 释放。
    await _backEvent(tester, 'cancelBackGesture');
    await tester.pumpAndSettle();
    expect(route.popGestureInProgress, isFalse);
    expect(find.byType(AppSheet), findsOneWidget);
    final restoredRect = tester.getRect(find.byType(AppSheet));
    expect(restoredRect.width, closeTo(restRect.width, 0.5));
    expect(restoredRect.top, closeTo(restRect.top, 0.5));

    // 再次拖动并松手确认：面板从当前缩略位置持续向下滑出直至关闭。
    expect(
      await _backEvent(tester, 'startBackGesture', progress: 0, swipeEdge: 0),
      isTrue,
    );
    await _backEvent(
      tester,
      'updateBackGestureProgress',
      progress: 0.7,
      swipeEdge: 0,
    );
    await tester.pump();
    final beforeCommitRect = tester.getRect(find.byType(AppSheet));
    final mask = find.byType(AnimatedModalBarrier);
    double alpha() => tester.widget<AnimatedModalBarrier>(mask).color.value!.a;
    final beforeAlpha = alpha();

    await _backEvent(tester, 'commitBackGesture');
    await tester.pump();
    expect(alpha(), closeTo(beforeAlpha, .001));
    await tester.pump(AppMotion.sheetClose ~/ 5);
    expect(alpha(), inExclusiveRange(0, beforeAlpha * .8));
    final midCommitRect = tester.getRect(find.byType(AppSheet));
    expect(
      midCommitRect.top,
      greaterThan(beforeCommitRect.top + beforeCommitRect.height * .4),
    );
    expect(midCommitRect.center.dx, closeTo(screenSize.width / 2, 0.5));

    await tester.pump(const Duration(milliseconds: 80));
    final lateCommitRect = tester.getRect(find.byType(AppSheet));
    expect(lateCommitRect.top, greaterThan(midCommitRect.top));

    await tester.pumpAndSettle();
    expect(find.byType(AppSheet), findsNothing);
    expect(
      Navigator.of(tester.element(find.text('打开面板'))).userGestureInProgress,
      isFalse,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('边界：子页之上弹出底板时预测返回只作用于底板，深色主题/按键/减少动画/PopScope 均正确处理', (
    tester,
  ) async {
    const screenSize = Size(390, 844);
    tester.view.physicalSize = screenSize;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final navKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navKey,
        theme: AppTheme.dark(),
        home: const Scaffold(body: Text('首页')),
      ),
    );
    navKey.currentState!.push(
      MaterialPageRoute<void>(
        builder: (context) => Scaffold(
          key: const ValueKey('sub-page'),
          body: TextButton(
            onPressed: () => showAppOptionSheet<void>(
              context: context,
              backgroundColor: Colors.transparent,
              builder: (_) => const AppSheet(
                title: '深色底板',
                scrollableChild: false,
                fitContent: true,
                child: SizedBox(height: 180, child: Text('深色正文')),
              ),
            ),
            child: const Text('弹底板'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('弹底板'));
    await tester.pumpAndSettle();

    final subPageBefore = tester.getRect(
      find.byKey(const ValueKey('sub-page')),
    );
    final sheetBefore = tester.getRect(find.byType(AppSheet));

    // 按键事件不触发底板预测手势。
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

    // 侧滑拖动底板期间，底板缩小下移，底层子页保持完全静止。
    expect(
      await _backEvent(tester, 'startBackGesture', progress: 0, swipeEdge: 0),
      isTrue,
    );
    await _backEvent(
      tester,
      'updateBackGestureProgress',
      progress: 0.6,
      swipeEdge: 0,
    );
    await tester.pump();

    expect(
      tester.getRect(find.byType(AppSheet)).top,
      greaterThan(sheetBefore.top + 15),
    );
    expect(
      tester.getRect(find.byKey(const ValueKey('sub-page'))),
      subPageBefore,
    );

    // 松手关闭底板后，底层子页仍可正常触发水平预测返回。
    await _backEvent(tester, 'commitBackGesture');
    await tester.pumpAndSettle();
    expect(find.byType(AppSheet), findsNothing);
    expect(find.byKey(const ValueKey('sub-page')), findsOneWidget);

    expect(
      await _backEvent(tester, 'startBackGesture', progress: 0, swipeEdge: 0),
      isTrue,
    );
    await _backEvent(
      tester,
      'updateBackGestureProgress',
      progress: 0.6,
      swipeEdge: 0,
    );
    await tester.pump();
    expect(
      tester.getRect(find.byKey(const ValueKey('sub-page'))).center.dx,
      greaterThan(screenSize.width / 2 + 4),
    );
    await _backEvent(tester, 'commitBackGesture');
    await tester.pumpAndSettle();
    expect(find.text('首页'), findsOneWidget);

    // PopScope(canPop: false) 保护的底板不启动预测手势。
    showAppOptionSheet<void>(
      context: navKey.currentContext!,
      backgroundColor: Colors.transparent,
      builder: (_) => const PopScope(
        canPop: false,
        child: AppSheet(
          title: '受保护底板',
          scrollableChild: false,
          fitContent: true,
          child: SizedBox(height: 120, child: Text('禁止直接返回')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      await _backEvent(tester, 'startBackGesture', progress: 0, swipeEdge: 0),
      isFalse,
    );

    // 减少动画模式下底板不启动预测手势。
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(size: screenSize, disableAnimations: true),
        child: MaterialApp(
          navigatorKey: navKey,
          theme: AppTheme.light(),
          home: const Scaffold(body: Text('首页')),
        ),
      ),
    );
    showAppOptionSheet<void>(
      context: navKey.currentContext!,
      backgroundColor: Colors.transparent,
      builder: (_) => const AppSheet(
        title: '无动画底板',
        scrollableChild: false,
        fitContent: true,
        child: SizedBox(height: 120, child: Text('静态正文')),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      await _backEvent(tester, 'startBackGesture', progress: 0, swipeEdge: 0),
      isFalse,
    );
    expect(tester.takeException(), isNull);
  });
}

void _expectSettingsItemsVisible(WidgetTester tester, Finder pageFinder) {
  final items = find.descendant(
    of: pageFinder,
    matching: find.byType(SettingsListItem),
  );
  expect(items, findsWidgets);
  for (final item in items.evaluate()) {
    final itemFinder = find.byElementPredicate((e) => identical(e, item));
    final fade = tester.widget<FadeTransition>(
      find
          .descendant(of: itemFinder, matching: find.byType(FadeTransition))
          .first,
    );
    final slide = tester.widget<SlideTransition>(
      find
          .descendant(of: itemFinder, matching: find.byType(SlideTransition))
          .first,
    );
    expect(fade.opacity.value, 1.0);
    expect(slide.position.value, Offset.zero);
  }
}

Future<GoRouter> _pumpPhaseApp(
  WidgetTester tester, {
  Map<String, Object> initialPrefs = const {},
}) async {
  SharedPreferences.setMockInitialValues(initialPrefs);
  final preferences = await SharedPreferences.getInstance();
  final driver = FakeChannelDriver();
  final commandDriver = FakeCommandChannelDriver();
  addTearDown(driver.dispose);
  addTearDown(commandDriver.dispose);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWith((ref) => preferences),
        channelDriverProvider.overrideWith((ref) => driver),
        commandChannelDriverProvider.overrideWith((ref) => commandDriver),
        executionSetupApiProvider.overrideWith((ref) => _NoopSetupApi()),
        conversationsProvider.overrideWith(
          (ref) => Stream.value(const <Conversation>[]),
        ),
        assistantsProvider.overrideWith(
          (ref) => Stream.value(const <Assistant>[]),
        ),
        providerProfilesProvider.overrideWith(
          (ref) => Stream.value(const <ProviderProfile>[]),
        ),
      ],
      child: const PhaseApp(),
    ),
  );
  await tester.pumpAndSettle();
  final container = ProviderScope.containerOf(
    tester.element(find.byType(Navigator).first),
  );
  return container.read(appRouterProvider);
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
      : 378.0 - (progress ?? 0) * 240.0;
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
