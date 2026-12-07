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
import 'package:phase/core/widgets/app_option_sheet.dart';
import 'package:phase/core/widgets/app_sheet.dart';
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
import 'package:phase/features/settings/settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_channel_driver.dart';
import '../support/fake_command_channel_driver.dart';

class _NoopSetupApi extends ExecutionSetupApi {
  @override
  Future<List<FileGrant>> fileGrants() async => const [];

  @override
  Future<List<InstalledApplication>> installedApplications() async => const [];

  @override
  Future<FileGrant?> selectFile(bool directory) async => null;

  @override
  Future<void> releaseFileGrant(String uri) async {}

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

  testWidgets('左侧触发预测性返回时页面缩小并向右移，可取消，松手后向右滑出', (tester) async {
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

    // 左侧边缘触发并大幅上下拖动手指：整页缩小并向右侧（手势对侧）偏移，且纵轴严格固定不动。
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

    expect(route.popGestureInProgress, isTrue);
    expect(route.animation!.value, lessThan(1));
    expect(route.animation!.value, greaterThan(0));

    final draggedRect = tester.getRect(find.byType(SettingsPage));
    expect(draggedRect.width, lessThan(screenSize.width * 0.95));
    expect(draggedRect.height, lessThan(screenSize.height * 0.95));
    // 纵轴保持严格居中，不随手指上下漂移。
    expect(draggedRect.center.dy, closeTo(screenSize.height / 2, 0.5));
    // 左侧触发时向屏幕右侧偏移：中心右移且左侧露出宽于右侧留白。
    expect(draggedRect.center.dx, greaterThan(screenSize.width / 2 + 4));
    expect(draggedRect.left, greaterThan(screenSize.width - draggedRect.right));
    expect(draggedRect.right, lessThan(screenSize.width));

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

    // 取消手势后平滑复原至全屏且页面不退出。
    await _backEvent(tester, 'cancelBackGesture');
    await tester.pumpAndSettle();
    expect(route.popGestureInProgress, isFalse);
    expect(route.animation!.value, 1);
    expect(find.byType(SettingsPage), findsOneWidget);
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
    await tester.pump(const Duration(milliseconds: 90));
    final midCommitRect = tester.getRect(find.byType(SettingsPage));
    expect(midCommitRect.left, greaterThan(beforeCommitRect.left + 40));

    await tester.pump(const Duration(milliseconds: 90));
    final lateCommitRect = tester.getRect(find.byType(SettingsPage));
    expect(lateCommitRect.left, greaterThan(midCommitRect.left));

    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsNothing);
    expect(find.text('向相月提问'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('右侧触发预测性返回时页面缩小并向左移，松手后仍向右滑出屏幕', (tester) async {
    const screenSize = Size(390, 844);
    tester.view.physicalSize = screenSize;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final router = await _pumpPhaseApp(tester);
    router.push('/assistants');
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

    final draggedRect = tester.getRect(pageFinder);
    expect(draggedRect.width, lessThan(screenSize.width * 0.95));
    // 右侧触发时向屏幕左侧（对侧）偏移：中心左移且右侧露出宽于左侧留白。
    expect(draggedRect.center.dx, lessThan(screenSize.width / 2 - 4));
    expect(screenSize.width - draggedRect.right, greaterThan(draggedRect.left));
    expect(draggedRect.left, greaterThan(0));

    // 松手后依然丝滑向右滑出。
    await _backEvent(tester, 'commitBackGesture');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final midRect = tester.getRect(pageFinder);
    expect(midRect.left, greaterThan(draggedRect.left + 50));

    await tester.pumpAndSettle();
    expect(find.byType(AssistantsPage), findsNothing);
    expect(find.text('向相月提问'), findsOneWidget);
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

    await _backEvent(tester, 'commitBackGesture');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final midCommitRect = tester.getRect(find.byType(AppSheet));
    expect(midCommitRect.top, greaterThan(beforeCommitRect.top + 40));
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

Future<GoRouter> _pumpPhaseApp(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({});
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
