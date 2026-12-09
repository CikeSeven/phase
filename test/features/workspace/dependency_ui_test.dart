import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/widgets/app_dialog.dart';
import 'package:phase/core/widgets/app_linear_progress_indicator.dart';
import 'package:phase/core/widgets/qiaoyue_primitives.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/workspace.dart';
import 'package:phase/features/commands/command_channel_driver.dart';
import 'package:phase/features/workspace/dependency_controller.dart';
import 'package:phase/features/workspace/dependency_profiles.dart';
import 'package:phase/features/workspace/installation_progress.dart';
import 'package:phase/features/workspace/process_api.g.dart';
import 'package:phase/features/workspace/workspace_controller.dart';
import 'package:phase/features/workspace/workspace_packages_page.dart';
import 'package:phase/features/workspace/workspaces_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_command_channel_driver.dart';

void main() {
  Future<SharedPreferences> initPreferences() async {
    SharedPreferences.setMockInitialValues({});
    return SharedPreferences.getInstance();
  }

  for (final (size, scale, dark) in [
    (const Size(360, 800), 1.0, false),
    (const Size(360, 800), 1.0, true),
    (const Size(320, 700), 2.0, false),
    (const Size(800, 360), 2.0, true),
  ]) {
    testWidgets('核心工具状态、修复安装、进度、取消与重试 $size/$scale/$dark', (tester) async {
      final preferences = await initPreferences();
      final operation = _ControlledDependency();
      final environment = _ControlledEnvironment();
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      Future<void> pump() => tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(preferences),
            commandChannelDriverProvider.overrideWith((ref) {
              final driver = FakeCommandChannelDriver();
              ref.onDispose(() => unawaited(driver.dispose()));
              return driver;
            }),
            environmentControllerProvider.overrideWith(() => environment),
            dependencyControllerProvider.overrideWith(() => operation),
            runtimeEnvironmentProvider.overrideWith(
              (_) => Stream.value(
                RuntimeEnvironment(
                  phase: EnvironmentPhase.ready,
                  rootPath: '/fixture/root',
                  revision: 'fixture',
                  installedDependencies: {
                    'git-tools': InstalledDependency(
                      installedAt: DateTime.utc(2024, 5, 1),
                      version: 'git version 2.43.0',
                    ),
                  },
                ),
              ),
            ),
            linuxPlatformInfoProvider.overrideWith(
              (_) async => LinuxPlatformInfo(
                rootDirectory: '/test',
                abi: 'arm64-v8a',
                available: true,
                freeBytes: 1024 * 1024 * 1024,
              ),
            ),
          ],
          child: MaterialApp(
            theme: dark ? AppTheme.dark() : AppTheme.light(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: const WorkspacesPage(),
          ),
        ),
      );
      await pump();
      await tester.pumpAndSettle();

      // 部分安装时展示待修复状态、核心工具清单与修复入口。
      expect(find.text('待修复'), findsOneWidget);
      await _dragUntilTappable(tester, find.text('核心工具'));
      expect(find.text('核心工具'), findsOneWidget);
      await _dragUntilTappable(tester, find.text('Python'));
      expect(find.text('Python'), findsOneWidget);
      await _dragUntilTappable(tester, find.text('uv / uvx'));
      expect(find.text('uv / uvx'), findsOneWidget);
      await _dragUntilTappable(tester, find.text('Node.js'));
      expect(find.text('Node.js'), findsOneWidget);
      await _dragUntilTappable(tester, find.text('Git 与搜索工具'));
      expect(find.text('Git 与搜索工具'), findsOneWidget);
      expect(find.text('git version 2.43.0'), findsOneWidget);
      expect(find.byType(AppLinearProgressIndicator), findsNothing);

      await _dragUntilTappable(tester, find.text('软件包管理'));
      expect(find.text('核心环境需要修复'), findsOneWidget);

      await _dragUntilTappable(tester, find.text('修复环境'));
      await tester.tap(find.text('修复环境'));
      await tester.pump();
      expect(operation.installed, 1);
      expect(operation.cancelled, isFalse);

      // 安装进行中展示不确定进度条、步骤位置与最近输出，并支持取消。
      operation.update(
        const DependencyOperation(
          busy: true,
          step: DependencyStep.installing,
          logTail: ['读取包列表', '解压 python3'],
        ),
      );
      await tester.pump();
      await _scrollToTop(tester);
      final indicator = find.byType(AppLinearProgressIndicator);
      expect(indicator, findsOneWidget);
      expect(
        tester.widget<AppLinearProgressIndicator>(indicator).value,
        isNull,
      );
      expect(find.text('配置中'), findsOneWidget);
      await _dragUntilTappable(tester, find.text('开发依赖 · 第 3 步，共 4 步'));
      expect(find.text('开发依赖 · 第 3 步，共 4 步'), findsOneWidget);
      await _dragUntilTappable(tester, find.text('解压 python3'));
      expect(find.text('解压 python3'), findsOneWidget);
      await _dragUntilTappable(tester, find.text('取消安装'));
      await tester.tap(find.text('取消安装'));
      await tester.pump();
      expect(operation.cancelled, isTrue);

      // 失败后保留错误信息并可通过维护区“修复环境”重新发起。
      operation.update(
        const DependencyOperation(
          error: '软件源更新失败，请检查网络后重试',
          failed: true,
          step: DependencyStep.updating,
        ),
      );
      await tester.pumpAndSettle();
      await _scrollToTop(tester);
      expect(find.text('软件源更新失败，请检查网络后重试'), findsOneWidget);
      await _dragUntilTappable(tester, find.text('修复环境'));
      await tester.tap(find.text('修复环境'));
      await tester.pump();
      expect(operation.installed, 2);

      // 环境级操作进行中时隐藏依赖分组。
      operation.update(const DependencyOperation());
      environment.update(
        const EnvironmentOperation(
          busy: true,
          phase: EnvironmentPhase.downloading,
        ),
      );
      await tester.pump();
      expect(find.text('核心工具', skipOffstage: false), findsNothing);
      expect(find.text('扩展包', skipOffstage: false), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('全部安装后状态就绪，扩展包页支持安装确认与重装确认', (tester) async {
    final preferences = await initPreferences();
    final operation = _ControlledDependency();
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final allInstalled = {
      for (final profile in DependencyProfile.managed)
        profile.id: InstalledDependency(
          installedAt: DateTime.utc(2024, 5, 1),
          version: '${profile.label} 1.0',
        ),
    };

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          commandChannelDriverProvider.overrideWith((ref) {
            final driver = FakeCommandChannelDriver();
            ref.onDispose(() => unawaited(driver.dispose()));
            return driver;
          }),
          dependencyControllerProvider.overrideWith(() => operation),
          runtimeEnvironmentProvider.overrideWith(
            (_) => Stream.value(
              RuntimeEnvironment(
                phase: EnvironmentPhase.ready,
                rootPath: '/fixture/root',
                revision: 'fixture',
                installedDependencies: allInstalled,
              ),
            ),
          ),
          linuxPlatformInfoProvider.overrideWith(
            (_) async => LinuxPlatformInfo(
              rootDirectory: '/test',
              abi: 'arm64-v8a',
              available: true,
              freeBytes: 1024 * 1024 * 1024,
            ),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const WorkspacesPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 全部安装时展示已就绪、4 项核心工具均已安装、不显示修复入口。
    expect(find.text('已就绪'), findsOneWidget);
    await _dragUntilTappable(tester, find.text('核心工具'));
    expect(find.text('Python 1.0'), findsOneWidget);
    expect(find.text('uv / uvx 1.0'), findsOneWidget);
    expect(find.text('Node.js 1.0'), findsOneWidget);
    expect(find.text('Git 与搜索工具 1.0'), findsOneWidget);
    expect(
      find.byWidgetPredicate((w) => w is QiaoyueStatusPill && w.label == '已安装'),
      findsNWidgets(DependencyProfile.base.length),
    );
    await _dragUntilTappable(tester, find.text('软件包管理'));
    expect(
      find.text('已安装全部 ${DependencyBundle.optionalBundles.length} 组可选扩展包'),
      findsOneWidget,
    );
    expect(find.text('修复环境', skipOffstage: false), findsNothing);
    expect(tester.takeException(), isNull);

    // 软件包管理页：已安装扩展包走独立重装确认弹窗，取消不触发，确认后触发。
    final firstBundle = DependencyBundle.optionalBundles.first;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          commandChannelDriverProvider.overrideWith((ref) {
            final driver = FakeCommandChannelDriver();
            ref.onDispose(() => unawaited(driver.dispose()));
            return driver;
          }),
          dependencyControllerProvider.overrideWith(() => operation),
          runtimeEnvironmentProvider.overrideWith(
            (_) => Stream.value(
              RuntimeEnvironment(
                phase: EnvironmentPhase.ready,
                rootPath: '/fixture/root',
                revision: 'fixture',
                installedDependencies: allInstalled,
              ),
            ),
          ),
          linuxPlatformInfoProvider.overrideWith(
            (_) async => LinuxPlatformInfo(
              rootDirectory: '/test',
              abi: 'arm64-v8a',
              available: true,
              freeBytes: 1024 * 1024 * 1024,
            ),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const WorkspacePackagesPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _dragUntilTappable(tester, find.text('重装').first);
    await tester.tap(find.text('重装').first);
    await tester.pumpAndSettle();
    expect(find.byType(AppDialog), findsOneWidget);
    expect(find.text('重新安装${firstBundle.label}？'), findsOneWidget);
    for (final profile in firstBundle.profiles) {
      expect(find.textContaining(profile.packages.join('、')), findsOneWidget);
    }
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(operation.selectedCalls, 0);

    await tester.tap(find.text('重装').first);
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(AppDialog),
        matching: find.widgetWithText(FilledButton, '重新安装'),
      ),
    );
    await tester.pumpAndSettle();
    expect(operation.selectedCalls, 1);
    expect(operation.lastTitle, firstBundle.label);
    expect(tester.takeException(), isNull);
  });

  testWidgets('未安装环境时不显示依赖区', (tester) async {
    final preferences = await initPreferences();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          commandChannelDriverProvider.overrideWith((ref) {
            final driver = FakeCommandChannelDriver();
            ref.onDispose(() => unawaited(driver.dispose()));
            return driver;
          }),
          dependencyControllerProvider.overrideWith(_ControlledDependency.new),
          runtimeEnvironmentProvider.overrideWith(
            (_) => Stream.value(const RuntimeEnvironment()),
          ),
          linuxPlatformInfoProvider.overrideWith(
            (_) async => LinuxPlatformInfo(
              rootDirectory: '/test',
              abi: 'arm64-v8a',
              available: true,
              freeBytes: 1024 * 1024 * 1024,
            ),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const WorkspacesPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('核心工具', skipOffstage: false), findsNothing);
    expect(find.text('扩展包', skipOffstage: false), findsNothing);
    expect(find.text('修复环境', skipOffstage: false), findsNothing);
  });

  testWidgets('软件源阶段展示整体位置、等待时间与新输出，不将静默判断为网络故障', (tester) async {
    final started = DateTime.now();
    Future<void> show(DateTime updated, List<String> lines) =>
        tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: InstallationProgress(
                title: '开发依赖',
                steps: [for (final step in DependencyStep.values) step.label],
                current: DependencyStep.updating.index,
                description: DependencyStep.updating.description,
                startedAt: started,
                updatedAt: updated,
                lines: lines,
              ),
            ),
          ),
        );
    await show(started, ['Get: 1 http://fixture/ubuntu noble InRelease']);
    expect(find.text('开发依赖 · 第 2 步，共 4 步'), findsOneWidget);
    expect(find.text(DependencyStep.updating.description), findsOneWidget);
    // Test time is passed explicitly because DateTime.now is not fake_async's clock.
    await show(started.subtract(const Duration(seconds: 25)), [
      'Get: 1 http://fixture/ubuntu noble InRelease',
    ]);
    expect(find.textContaining('可能在等待网络或处理文件'), findsOneWidget);
    await show(DateTime.now(), [
      '42% [3 Packages 420 kB/1000 kB 42%] 100 kB/s 6s',
    ]);
    expect(find.textContaining('可能在等待网络或处理文件'), findsNothing);
    expect(find.textContaining('420 kB/1000 kB'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  for (final (size, scale, dark) in [
    (const Size(360, 800), 1.0, false),
    (const Size(320, 700), 2.0, true),
  ]) {
    testWidgets('软件包页展示旧版 Node 可更新、检查更新、错误提示与确认升级 $size/$scale/$dark', (
      tester,
    ) async {
      final preferences = await initPreferences();
      final operation = _ControlledDependency();
      final updates = _ControlledUpdates();
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final legacyRecords = {
        'python': InstalledDependency(
          installedAt: DateTime.utc(2026, 1, 1),
          version: 'Python 3.12.3',
        ),
        'uv': InstalledDependency(
          installedAt: DateTime.utc(2026, 1, 1),
          version: 'uv 0.12.0',
        ),
        'node': InstalledDependency(
          installedAt: DateTime.utc(2026, 1, 1),
          version: 'v18.19.1',
        ),
        'git-tools': InstalledDependency(
          installedAt: DateTime.utc(2026, 1, 1),
          version: 'git version 2.43.0',
        ),
      };

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(preferences),
            commandChannelDriverProvider.overrideWith((ref) {
              final driver = FakeCommandChannelDriver();
              ref.onDispose(() => unawaited(driver.dispose()));
              return driver;
            }),
            dependencyControllerProvider.overrideWith(() => operation),
            runtimeUpdatesControllerProvider.overrideWith(() => updates),
            runtimeEnvironmentProvider.overrideWith(
              (_) => Stream.value(
                RuntimeEnvironment(
                  phase: EnvironmentPhase.ready,
                  rootPath: '/fixture/root',
                  revision: '24.04.5-arm64',
                  installedDependencies: legacyRecords,
                ),
              ),
            ),
            linuxPlatformInfoProvider.overrideWith(
              (_) async => LinuxPlatformInfo(
                rootDirectory: '/test',
                abi: 'arm64-v8a',
                available: true,
                freeBytes: 1024 * 1024 * 1024,
              ),
            ),
          ],
          child: MaterialApp(
            theme: dark ? AppTheme.dark() : AppTheme.light(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: const WorkspacePackagesPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 无需联网即识别旧版 Node 18 为可更新。
      await _dragUntilTappable(tester, find.text('v18.19.1 · 建议升级至最新 LTS'));
      expect(find.text('v18.19.1 · 建议升级至最新 LTS'), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (w) => w is QiaoyueStatusPill && w.label == '可更新',
        ),
        findsOneWidget,
      );

      // 点击检查更新后展示最新版本号。
      await _dragUntilTappable(tester, find.text('检查更新'));
      await tester.tap(find.text('检查更新'));
      await tester.pump();
      expect(updates.checkCalls, 1);

      updates.update(
        RuntimeUpdatesState(
          checkedAt: DateTime.utc(2026, 12, 9),
          availableVersions: const {'node': 'v26.14.0', 'uv': '0.13.13'},
        ),
      );
      await tester.pumpAndSettle();
      await _dragUntilTappable(tester, find.text('v18.19.1 → 可更新至 v26.14.0'));
      expect(find.text('v18.19.1 → 可更新至 v26.14.0'), findsOneWidget);
      expect(find.text('uv 0.12.0 → 可更新至 0.13.13'), findsOneWidget);
      await _dragUntilTappable(tester, find.text('更新核心环境'));
      expect(find.textContaining('发现新版本'), findsOneWidget);

      // 确认弹窗：先取消不触发，再确认触发核心环境更新。
      await tester.tap(find.text('更新核心环境'));
      await tester.pumpAndSettle();
      expect(find.byType(AppDialog), findsOneWidget);
      expect(find.text('更新核心环境？'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(operation.selectedCalls, 0);

      await _dragUntilTappable(tester, find.text('更新核心环境'));
      await tester.tap(find.text('更新核心环境'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AppDialog),
          matching: find.widgetWithText(FilledButton, '更新'),
        ),
      );
      await tester.pumpAndSettle();
      expect(operation.selectedCalls, 1);
      expect(operation.lastTitle, '核心环境更新');

      // 检查失败时清晰呈现错误行。
      updates.update(
        const RuntimeUpdatesState(error: '无法获取最新版本信息，现有环境不受影响，请检查网络后重试'),
      );
      await tester.pumpAndSettle();
      await _dragUntilTappable(tester, find.textContaining('无法获取最新版本信息'));
      expect(find.textContaining('无法获取最新版本信息'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}

Future<void> _scrollToTop(WidgetTester tester) async {
  final position = tester
      .state<ScrollableState>(find.byType(Scrollable))
      .position;
  for (var i = 0; i < 10; i++) {
    position.jumpTo(0);
    await tester.pump();
    if (position.pixels == 0 && i >= 1) break;
  }
}

/// Cached offscreen list items still build, so scrollUntilVisible can stop
/// without making the target tappable; step the scroll position (no fling
/// inertia) until the hit test succeeds.
Future<void> _dragUntilTappable(WidgetTester tester, Finder target) async {
  final position = tester
      .state<ScrollableState>(find.byType(Scrollable))
      .position;
  for (var step = 120.0; step > 10; step /= 2) {
    for (var i = 0; i < 60; i++) {
      if (target.hitTestable().evaluate().isNotEmpty) return;
      if (position.pixels >= position.maxScrollExtent) break;
      position.jumpTo(
        (position.pixels + step).clamp(0.0, position.maxScrollExtent),
      );
      // Two frames: tall lists may need a second pass to finish relayout.
      await tester.pump();
      await tester.pump();
    }
    for (var i = 0; i < 60; i++) {
      if (target.hitTestable().evaluate().isNotEmpty) return;
      if (position.pixels <= 0) break;
      position.jumpTo((position.pixels - step).clamp(0.0, double.infinity));
      await tester.pump();
      await tester.pump();
    }
  }
  fail('target never became tappable: $target');
}

class _ControlledDependency extends DependencyController {
  @override
  DependencyOperation build() => const DependencyOperation();
  void update(DependencyOperation value) => state = value;
  @override
  void cancel() => cancelled = true;
  bool cancelled = false;
  int installed = 0;
  int selectedCalls = 0;
  String? lastTitle;
  @override
  Future<void> install() async {
    installed++;
  }

  @override
  Future<void> installSelected({
    required List<DependencyProfile> profiles,
    required String title,
  }) async {
    selectedCalls++;
    lastTitle = title;
  }
}

class _ControlledEnvironment extends EnvironmentController {
  @override
  EnvironmentOperation build() => const EnvironmentOperation();
  void update(EnvironmentOperation value) => state = value;
}

class _ControlledUpdates extends RuntimeUpdatesController {
  @override
  RuntimeUpdatesState build() => const RuntimeUpdatesState();
  void update(RuntimeUpdatesState value) => state = value;
  int checkCalls = 0;

  @override
  Future<void> checkForUpdates({
    Object? dio,
    Object? resolver,
    Object? mirrorRegion,
  }) async {
    checkCalls++;
  }
}
