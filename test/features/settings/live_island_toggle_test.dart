import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/theme/qiaoyue_colors.dart';
import 'package:phase/core/widgets/app_elastic_switch.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/attachment_storage.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/workspace.dart';
import 'package:phase/data/repositories/skill_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/commands/command_channel_driver.dart';
import 'package:phase/features/execution/channel_driver.dart';
import 'package:phase/features/execution/execution_api.g.dart';
import 'package:phase/features/execution/execution_setup_controller.dart';
import 'package:phase/features/settings/live_island_controller.dart';
import 'package:phase/features/settings/settings_page.dart';
import 'package:phase/features/settings/settings_search_results.dart';
import 'package:phase/features/workspace/process_api.g.dart';
import 'package:phase/features/workspace/workspace_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/async_test_helpers.dart';
import '../../support/fake_channel_driver.dart';
import '../../support/fake_command_channel_driver.dart';
import '../../support/fake_secure_storage.dart';
import 'settings_test_helpers.dart';

class _RecordingSetupApi extends ExecutionSetupApi {
  final openedScreens = <PermissionScreen>[];

  @override
  Future<void> openPermissionSettings(PermissionScreen screen) async {
    openedScreens.add(screen);
  }
}

Future<ProviderContainer> _pumpSettings(
  WidgetTester tester, {
  required FakeChannelDriver driver,
  _RecordingSetupApi? setupApi,
  bool dark = false,
  Size size = const Size(390, 844),
  double textScale = 1.0,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
  tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
  addTearDown(tester.view.reset);

  SharedPreferences.setMockInitialValues(const {});
  final preferences = await SharedPreferences.getInstance();
  final tempDir = Directory.systemTemp.createTempSync('phase_live_island_test');
  addTearDown(() => tempDir.deleteSync(recursive: true));
  final db = openAppDatabase(
    path: p.join(tempDir.path, 'phase.sqlite'),
    hexKey: '0123456789abcdef' * 4,
    background: false,
  );
  final workspaces = WorkspaceRepository(
    db,
    Directory(p.join(tempDir.path, 'linux')),
  );

  await tester.pumpWidget(
    ProviderScope(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWith((ref) => preferences),
        appDatabaseProvider.overrideWith((ref) => db),
        secureKeyStorageProvider.overrideWith(
          (ref) => SecureKeyStorage(FakeSecureStorage()),
        ),
        commandChannelDriverProvider.overrideWith(
          (ref) => FakeCommandChannelDriver(),
        ),
        channelDriverProvider.overrideWith((ref) => driver),
        if (setupApi != null)
          executionSetupApiProvider.overrideWithValue(setupApi),
        attachmentStorageProvider.overrideWith(
          (ref) => AttachmentStorage(Directory(p.join(tempDir.path, 'files'))),
        ),
        workspaceRepositoryProvider.overrideWith((ref) => workspaces),
        skillRepositoryProvider.overrideWith(
          (ref) =>
              SkillRepository(db, Directory(p.join(tempDir.path, 'skills'))),
        ),
        runtimeEnvironmentProvider.overrideWith(
          (_) => Stream.value(const RuntimeEnvironment()),
        ),
        linuxPlatformInfoProvider.overrideWith(
          (_) async => LinuxPlatformInfo(
            rootDirectory: p.join(tempDir.path, 'linux'),
            abi: 'arm64-v8a',
            available: true,
            freeBytes: 1024 * 1024 * 1024,
          ),
        ),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: const SettingsPage(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final container = ProviderScope.containerOf(
    tester.element(find.byType(SettingsPage)),
  );
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await closeDatabaseInWidgetTest(tester, db);
  });
  return container;
}

void main() {
  testWidgets('Android 15 及以下不显示灵动岛设置行，搜索也不出现', (tester) async {
    final driver = FakeChannelDriver()..liveUpdatesSupported = false;
    await _pumpSettings(tester, driver: driver);

    expect(find.byKey(const ValueKey('settings-live-island')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('settings-search-field')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '灵动岛');
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(SettingsSearchResults),
        matching: find.text('灵动岛', findRichText: true),
      ),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  for (final dark in [false, true]) {
    testWidgets('Android 16+ 灵动岛行按三态展示并同步原生开关 (${dark ? '深色' : '浅色'})', (
      tester,
    ) async {
      final driver = FakeChannelDriver()
        ..notificationsAllowed = true
        ..liveUpdatesSupported = true
        ..liveUpdatesAllowed = true;
      final setupApi = _RecordingSetupApi();
      final container = await _pumpSettings(
        tester,
        driver: driver,
        setupApi: setupApi,
        dark: dark,
        size: const Size(320, 844),
        textScale: 1.4,
      );

      final row = find.byKey(const ValueKey('settings-live-island'));
      await scrollSettingsTo(tester, row);
      expect(row, findsOneWidget);
      expect(
        find.descendant(of: row, matching: find.text('灵动岛')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: row, matching: find.text('实时动态 · 已允许')),
        findsOneWidget,
      );

      final toggle = find.descendant(
        of: row,
        matching: find.byType(AppElasticSwitch),
      );
      expect(tester.widget<AppElasticSwitch>(toggle).value, isTrue);

      // 关闭开关后隐藏副标题并同步原生。
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(tester.widget<AppElasticSwitch>(toggle).value, isFalse);
      expect(container.read(liveIslandControllerProvider), isFalse);
      expect(driver.liveIslandEnabledCalls.last, isFalse);
      expect(
        find.descendant(of: row, matching: find.text('实时动态 · 已允许')),
        findsNothing,
      );
      expect(
        find.descendant(of: row, matching: find.text('系统未允许实时动态')),
        findsNothing,
      );

      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('系统未允许实时动态时以赭色提示，点整行与开启开关均跳转系统设置', (tester) async {
    final driver = FakeChannelDriver()
      ..notificationsAllowed = true
      ..liveUpdatesSupported = true
      ..liveUpdatesAllowed = false;
    final setupApi = _RecordingSetupApi();
    final container = await _pumpSettings(
      tester,
      driver: driver,
      setupApi: setupApi,
    );

    final row = find.byKey(const ValueKey('settings-live-island'));
    await scrollSettingsTo(tester, row);

    final warningText = find.descendant(
      of: row,
      matching: find.text('系统未允许实时动态'),
    );
    expect(warningText, findsOneWidget);
    final textWidget = tester.widget<Text>(warningText);
    final expectedErr = AppTheme.light().extension<QiaoyueColors>()!.err;
    expect(textWidget.style?.color, expectedErr);

    // 点整行直接跳转系统实时动态权限页。
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(setupApi.openedScreens, [PermissionScreen.liveUpdates]);

    // 关闭后再打开，同样引导去系统实时动态设置页。
    final toggle = find.descendant(
      of: row,
      matching: find.byType(AppElasticSwitch),
    );
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(container.read(liveIslandControllerProvider), isFalse);

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(container.read(liveIslandControllerProvider), isTrue);
    expect(setupApi.openedScreens, [
      PermissionScreen.liveUpdates,
      PermissionScreen.liveUpdates,
    ]);

    // 设置搜索同样能命中灵动岛并支持实时切换。
    await tester.tap(find.byKey(const ValueKey('settings-search-field')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '实时动态');
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(SettingsSearchResults),
        matching: find.text('灵动岛'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(SettingsSearchResults),
        matching: find.textContaining('系统未允许', findRichText: true),
      ),
      findsOneWidget,
    );

    expect(tester.takeException(), isNull);
  });
}
