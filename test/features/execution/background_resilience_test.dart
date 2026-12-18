import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/provider_error.dart';
import 'package:phase/core/native/phase_net_client.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/datasources/remote/dio_client.dart';
import 'package:phase/data/datasources/remote/proxy_http_adapter.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/features/chat/model_retry.dart';
import 'package:phase/features/commands/command_api.g.dart';
import 'package:phase/features/commands/command_channel_driver.dart';
import 'package:phase/features/execution/channel_driver.dart';
import 'package:phase/features/execution/execution_api.g.dart';
import 'package:phase/features/execution/execution_controller.dart';
import 'package:phase/features/execution/execution_settings_page.dart';
import 'package:phase/features/execution/execution_setup_controller.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/providers/sse_transport.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_channel_driver.dart';

class _SilentStreamAdapter implements HttpClientAdapter {
  _SilentStreamAdapter(this.streamController);

  final StreamController<Uint8List> streamController;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody(
      streamController.stream,
      200,
      headers: const {
        'content-type': ['text/event-stream'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _FailingAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    throw DioException(
      requestOptions: options,
      type: DioExceptionType.connectionTimeout,
    );
  }

  @override
  void close({bool force = false}) {}
}

class _RecordingSetupApi extends ExecutionSetupApi {
  final opened = <PermissionScreen>[];

  @override
  Future<List<InstalledApplication>> installedApplications() async => [];

  @override
  Future<void> openPermissionSettings(PermissionScreen screen) async {
    opened.add(screen);
  }
}

class _StubCommandDriver implements CommandChannelDriver {
  final _changes = StreamController<void>.broadcast(sync: true);

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Future<List<CommandChannelStatus>> status() async => [
    CommandChannelStatus(
      channel: 'shizuku',
      state: 'ready',
      message: '已授权',
      uid: 0,
      revision: 'virtual-display-1',
    ),
  ];

  @override
  Future<void> authorize(String channel) async {}

  @override
  Future<void> initialize(String channel) async {}

  @override
  Future<void> openSettings(String channel) async {}

  @override
  Future<void> setEnabled(List<String> channels) async {}

  @override
  Future<void> authorizeRoot() async {}

  @override
  Future<ShellExecutionResult> executeShell(
    ShellExecutionRequest request,
  ) async => ShellExecutionResult(
    status: 'exited',
    exitCode: 0,
    stdout: '',
    stderr: '',
    truncated: false,
  );

  @override
  Future<void> cancelShell(String id) async {}

  @override
  void statusChanged() => _changes.add(null);

  @override
  Future<void> dispose() => _changes.close();
}

void main() {
  group('后台网络自愈与重试唤醒', () {
    test('createAppDio 使用 Rust phase-net 连接池适配器并支持网络切换驱逐', () async {
      final dio = createAppDio(baseUrl: 'https://example.test');
      expect(dio.options.connectTimeout, const Duration(seconds: 12));
      expect(dio.options.sendTimeout, const Duration(seconds: 60));
      expect(dio.options.receiveTimeout, const Duration(seconds: 600));
      expect(dio.httpClientAdapter, isA<PhaseRustHttpClientAdapter>());

      final customDio = createAppDio(
        baseUrl: 'https://example.test',
        connectTimeout: const Duration(seconds: 25),
        firstByteTimeout: const Duration(seconds: 300),
        chunkIdleTimeout: const Duration(seconds: 90),
      );
      expect(customDio.options.connectTimeout, const Duration(seconds: 25));
      expect(customDio.options.receiveTimeout, const Duration(seconds: 300));
      final adapter = customDio.httpClientAdapter as PhaseRustHttpClientAdapter;
      expect(adapter.defaultConnectTimeout, const Duration(seconds: 25));
      expect(adapter.defaultFirstByteTimeout, const Duration(seconds: 300));
      expect(adapter.defaultChunkIdleTimeout, const Duration(seconds: 90));
      customDio.close(force: true);

      // 验证 Rust 连接池在网络切换事件时自愈驱逐旧连接并推进代数。
      final before = PhaseNetClient.poolStats();
      PhaseNetClient.onNetworkChanged();
      final after = PhaseNetClient.poolStats();
      expect(after.poolGeneration, greaterThan(before.poolGeneration));
      expect(after.cachedPools, BigInt.zero);
      dio.close(force: true);
    });

    test('createAppDio 注入自定义测试适配器时，传输异常不覆盖该适配器', () async {
      final dio = createAppDio(baseUrl: 'https://example.test');
      final custom = _FailingAdapter();
      dio.httpClientAdapter = custom;

      await expectLater(dio.get<void>('/ping'), throwsA(isA<DioException>()));
      expect(identical(dio.httpClientAdapter, custom), isTrue);
    });

    test('postSseStream 在响应头到达后若字节流静默超时，转为可重试 timeout 错误', () async {
      final controller = StreamController<Uint8List>();
      addTearDown(controller.close);
      final dio = Dio()..httpClientAdapter = _SilentStreamAdapter(controller);

      final stream = postSseStream(
        dio: dio,
        uri: Uri.parse('https://example.test/v1/chat/completions'),
        payload: const {'model': 'demo'},
        headers: const {},
        chunkTimeout: const Duration(milliseconds: 60),
        decode: (body) async* {
          await for (final _ in decodeSseDataLines(body)) {
            yield const TextDelta(partId: 'p1', text: 'x');
          }
        },
      );

      await expectLater(
        stream.toList(),
        throwsA(
          isA<ProviderError>()
              .having(
                (e) => e.category,
                'category',
                ProviderErrorCategory.timeout,
              )
              .having((e) => e.retryable, 'retryable', isTrue),
        ),
      );
    });

    test('waitForModelRetry 收到恢复唤醒信号时提前结束长退避，取消时仍即时退出', () async {
      final wake = StreamController<void>.broadcast();
      addTearDown(wake.close);
      final cancellation = RunCancellation();
      final sw = Stopwatch()..start();

      Timer(const Duration(milliseconds: 120), () => wake.add(null));
      await waitForModelRetry(
        const Duration(seconds: 10),
        cancellation,
        wakeSignal: wake.stream,
      );
      sw.stop();
      expect(sw.elapsedMilliseconds, lessThan(2000));
      expect(sw.elapsedMilliseconds, greaterThanOrEqualTo(200));

      final cancelSw = Stopwatch()..start();
      Timer(const Duration(milliseconds: 40), cancellation.cancel);
      await waitForModelRetry(
        const Duration(seconds: 10),
        cancellation,
        wakeSignal: wake.stream,
      );
      cancelSw.stop();
      expect(cancelSw.elapsedMilliseconds, lessThan(1000));
    });

    test('ExecutionController 切回前台或收到网络/能力回调时发出唤醒信号', () async {
      final driver = FakeChannelDriver();
      final container = ProviderContainer(
        overrides: [channelDriverProvider.overrideWith((_) => driver)],
      );
      addTearDown(() async {
        container.dispose();
        await driver.dispose();
      });
      final controller = container.read(executionControllerProvider.notifier);
      var wakes = 0;
      final sub = controller.resumeWakeStream().listen((_) => wakes++);
      addTearDown(sub.cancel);

      controller.setForeground(false);
      expect(wakes, 0);
      controller.setForeground(true);
      await Future<void>.delayed(Duration.zero);
      expect(wakes, 1);

      controller.beginRun('run-1', stop: () {});
      await controller.ensureDeviceHost('run-1', deviceTask: false);
      driver.eventsController.add(
        NativeCapabilities(
          ExecutionCapabilities(
            actions: const [],
            notificationsAllowed: true,
            activityResumed: false,
            ignoringBatteryOptimizations: true,
          ),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(wakes, 2);
      await controller.endRun('run-1');
    });
  });

  group('执行与权限页后台保活引导（浅色与深色）', () {
    for (final dark in [false, true]) {
      testWidgets('未加入电池优化白名单时显示引导横幅并可一键跳转省电/自启动设置 (dark=$dark)', (
        tester,
      ) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        SharedPreferences.setMockInitialValues({
          'command_channel_shizuku': true,
        });
        final prefs = await SharedPreferences.getInstance();
        final settings = SettingsStorage(prefs);
        final channelDriver = FakeChannelDriver()
          ..shizukuAvailable = true
          ..ignoringBatteryOptimizations = false;
        final commandDriver = _StubCommandDriver();
        final setupApi = _RecordingSetupApi();
        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWith((_) => prefs),
            settingsStorageProvider.overrideWith((_) => settings),
            channelDriverProvider.overrideWith((_) => channelDriver),
            commandChannelDriverProvider.overrideWith((_) => commandDriver),
            executionSetupApiProvider.overrideWith((_) => setupApi),
          ],
        );
        addTearDown(() async {
          container.dispose();
          await channelDriver.dispose();
          await commandDriver.dispose();
        });

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: dark ? AppTheme.dark() : AppTheme.light(),
              home: const ExecutionSettingsPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('battery-optimization-banner')),
          findsOneWidget,
        );
        expect(find.text('建议开启后台无限制运行'), findsOneWidget);

        await tester.tap(find.text('去设置'));
        await tester.pumpAndSettle();
        expect(setupApi.opened, [PermissionScreen.batteryOptimization]);

        final scrollable = find.byType(Scrollable).first;
        await tester.scrollUntilVisible(
          find.text('后台自启动与保活设置'),
          250,
          scrollable: scrollable,
        );
        await tester.pumpAndSettle();
        expect(find.text('未放行'), findsOneWidget);

        await tester.tap(find.text('后台自启动与保活设置'));
        await tester.pumpAndSettle();
        expect(setupApi.opened, [
          PermissionScreen.batteryOptimization,
          PermissionScreen.autoStart,
        ]);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('已加入电池优化白名单时不显示警告横幅，显示已放行状态', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      SharedPreferences.setMockInitialValues({'command_channel_shizuku': true});
      final prefs = await SharedPreferences.getInstance();
      final settings = SettingsStorage(prefs);
      final channelDriver = FakeChannelDriver()
        ..shizukuAvailable = true
        ..ignoringBatteryOptimizations = true;
      final commandDriver = _StubCommandDriver();
      final setupApi = _RecordingSetupApi();
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWith((_) => prefs),
          settingsStorageProvider.overrideWith((_) => settings),
          channelDriverProvider.overrideWith((_) => channelDriver),
          commandChannelDriverProvider.overrideWith((_) => commandDriver),
          executionSetupApiProvider.overrideWith((_) => setupApi),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await channelDriver.dispose();
        await commandDriver.dispose();
      });

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const ExecutionSettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('battery-optimization-banner')),
        findsNothing,
      );
      final scrollable = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.text('电池优化白名单（无限制）'),
        250,
        scrollable: scrollable,
      );
      await tester.pumpAndSettle();
      expect(find.text('已放行'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('执行与权限页悬浮任务窗状态与手动兜底（浅色与深色）', () {
    for (final dark in [false, true]) {
      testWidgets('仅 Shizuku 且未授权悬浮窗时展示未授权，点按跳系统悬浮窗设置 (dark=$dark)', (
        tester,
      ) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        SharedPreferences.setMockInitialValues({
          'command_channel_shizuku': true,
        });
        final prefs = await SharedPreferences.getInstance();
        final settings = SettingsStorage(prefs);
        final channelDriver = FakeChannelDriver()
          ..shizukuAvailable = true
          ..accessibilityConnected = false
          ..overlayAllowed = false;
        final commandDriver = _StubCommandDriver();
        final setupApi = _RecordingSetupApi();
        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWith((_) => prefs),
            settingsStorageProvider.overrideWith((_) => settings),
            channelDriverProvider.overrideWith((_) => channelDriver),
            commandChannelDriverProvider.overrideWith((_) => commandDriver),
            executionSetupApiProvider.overrideWith((_) => setupApi),
          ],
        );
        addTearDown(() async {
          container.dispose();
          await channelDriver.dispose();
          await commandDriver.dispose();
        });

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: dark ? AppTheme.dark() : AppTheme.light(),
              home: const ExecutionSettingsPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final status = find.byKey(const ValueKey('overlay-permission-status'));
        expect(status, findsOneWidget);
        expect(
          find.descendant(of: status, matching: find.text('未授权')),
          findsOneWidget,
        );

        await tester.tap(find.text('悬浮任务窗'));
        await tester.pumpAndSettle();
        expect(setupApi.opened, [PermissionScreen.overlay]);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('已授权应用悬浮窗或已连接无障碍时显示对应就绪状态', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      SharedPreferences.setMockInitialValues({'command_channel_shizuku': true});
      final prefs = await SharedPreferences.getInstance();
      final settings = SettingsStorage(prefs);
      final channelDriver = FakeChannelDriver()
        ..shizukuAvailable = true
        ..accessibilityConnected = false
        ..overlayAllowed = true;
      final commandDriver = _StubCommandDriver();
      final setupApi = _RecordingSetupApi();
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWith((_) => prefs),
          settingsStorageProvider.overrideWith((_) => settings),
          channelDriverProvider.overrideWith((_) => channelDriver),
          commandChannelDriverProvider.overrideWith((_) => commandDriver),
          executionSetupApiProvider.overrideWith((_) => setupApi),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await channelDriver.dispose();
        await commandDriver.dispose();
      });

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const ExecutionSettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final status = find.byKey(const ValueKey('overlay-permission-status'));
      expect(
        find.descendant(of: status, matching: find.text('已授权')),
        findsOneWidget,
      );

      channelDriver
        ..accessibilityConnected = true
        ..overlayAllowed = false;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(
        find.descendant(of: status, matching: find.text('已就绪')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });
}
