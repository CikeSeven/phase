import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/theme/qiaoyue_colors.dart';
import 'package:phase/core/widgets/app_linear_progress_indicator.dart';
import 'package:phase/core/widgets/app_loading_indicator.dart';
import 'package:phase/data/models/ssh_profile.dart';
import 'package:phase/data/models/workspace.dart';
import 'package:phase/data/repositories/ssh_profile_repository.dart';
import 'package:phase/features/commands/command_api.g.dart';
import 'package:phase/features/commands/command_channel_card.dart';
import 'package:phase/features/commands/command_channel_driver.dart';
import 'package:phase/features/workspace/process_api.g.dart';
import 'package:phase/features/workspace/workspace_controller.dart';
import 'package:phase/features/workspace/workspaces_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/async_test_helpers.dart';
import '../../support/fake_command_channel_driver.dart';
import '../tools/tool_loop_harness.dart';
import 'local_process_driver.dart';

import 'package:phase/core/widgets/icons/icons.dart';

import '../../support/qiaoyue_icon_finders.dart';

const capture = bool.fromEnvironment('CAPTURE_WORKSPACE');
void main() {
  setUpAll(() async {
    if (!capture) return;
    final bytes = await File('build/ui-preview/NotoSansCJKsc-Regular.otf')
        .readAsBytes();
    for (final family in ['Roboto', 'Ahem', 'sans-serif']) {
      await (FontLoader(
        family,
      )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
    }
    final manifest =
        jsonDecode(await rootBundle.loadString('FontManifest.json')) as List;
    for (final entry in manifest.cast<Map<String, dynamic>>()) {
      if (!(entry['family'] as String).toLowerCase().contains('material')) {
        continue;
      }
      final loader = FontLoader(entry['family'] as String);
      for (final font
          in (entry['fonts'] as List).cast<Map<String, dynamic>>()) {
        loader.addFont(rootBundle.load(font['asset'] as String));
      }
      await loader.load();
    }
  });
  for (final (size, scale, dark) in [
    (const Size(360, 800), 1.0, false),
    (const Size(360, 800), 1.0, true),
    (const Size(320, 700), 2.0, false),
    (const Size(800, 360), 2.0, true),
  ]) {
    testWidgets('安装进度在卡片与步骤区实时更新，支持取消与失败恢复 $size/$scale/$dark', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final operation = _ControlledEnvironment();
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final boundary = GlobalKey();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(preferences),
            commandChannelDriverProvider.overrideWith((ref) {
              final driver = FakeCommandChannelDriver();
              ref.onDispose(() => unawaited(driver.dispose()));
              return driver;
            }),
            environmentControllerProvider.overrideWith(() => operation),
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
            theme: dark ? AppTheme.dark() : AppTheme.light(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: RepaintBoundary(key: boundary, child: child!),
            ),
            home: const WorkspacesPage(),
          ),
        ),
      );
      final indicator = find.byType(AppLinearProgressIndicator);
      expect(find.text('正在读取环境状态…'), findsOneWidget);
      expect(indicator, findsNothing);
      await tester.pumpAndSettle();
      expect(find.byType(AppLoadingIndicator), findsNothing);
      expect(indicator, findsNothing);
      expect(find.text('未安装'), findsOneWidget);

      operation.update(
        const EnvironmentOperation(
          busy: true,
          phase: EnvironmentPhase.downloading,
          bytes: 5 * 1048576,
          total: 20 * 1048576,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(indicator, findsOneWidget);
      expect(tester.widget<AppLinearProgressIndicator>(indicator).value, 0.25);
      expect(find.text('安装中'), findsOneWidget);
      expect(find.text('未安装'), findsNothing);
      expect(find.text('已写入 5.0 / 20.0 MiB'), findsOneWidget);
      final rect = tester.getRect(indicator);
      expect(rect.height, 6);
      expect(rect.top, greaterThan(tester.getBottomLeft(find.text('环境设置')).dy));
      if (capture) {
        await _saveProgress(
          tester,
          boundary,
          'download-${dark ? 'dark' : 'light'}-${size.width}-$scale',
        );
      }
      await tester.scrollUntilVisible(
        find.text('基础环境 · 第 2 步，共 6 步'),
        150,
        scrollable: find.byType(Scrollable),
      );
      await tester.pump();
      expect(find.text('基础环境 · 第 2 步，共 6 步'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.textContaining('25% · 5.0 / 20.0 MiB'),
        150,
        scrollable: find.byType(Scrollable),
      );
      await tester.pump();
      expect(find.textContaining('25% · 5.0 / 20.0 MiB'), findsOneWidget);

      tester.state<ScrollableState>(find.byType(Scrollable)).position.jumpTo(0);
      await tester.pump();
      operation.update(
        const EnvironmentOperation(
          busy: true,
          phase: EnvironmentPhase.downloading,
          bytes: 15 * 1048576,
          total: 20 * 1048576,
        ),
      );
      await tester.pump();
      expect(tester.widget<AppLinearProgressIndicator>(indicator).value, 0.75);
      operation.update(
        const EnvironmentOperation(
          busy: true,
          phase: EnvironmentPhase.verifying,
        ),
      );
      await tester.pump();
      expect(
        tester.widget<AppLinearProgressIndicator>(indicator).value,
        isNull,
      );
      await tester.scrollUntilVisible(
        find.text('取消安装'),
        150,
        scrollable: find.byType(Scrollable),
      );
      await tester.pump();
      await tester.tap(find.text('取消安装'));
      await tester.pumpAndSettle();
      expect(operation.cancelled, isTrue);
      expect(indicator, findsNothing);
      tester.state<ScrollableState>(find.byType(Scrollable)).position.jumpTo(0);
      await tester.pump();
      await tester.scrollUntilVisible(
        find.text('已取消环境安装'),
        120,
        scrollable: find.byType(Scrollable),
      );
      await tester.pump();
      expect(find.text('已取消环境安装'), findsOneWidget);

      operation.update(const EnvironmentOperation(error: '下载失败，请重试'));
      await tester.pumpAndSettle();
      expect(indicator, findsNothing);
      tester.state<ScrollableState>(find.byType(Scrollable)).position.jumpTo(0);
      await tester.pump();
      await tester.scrollUntilVisible(
        find.text('下载失败，请重试'),
        120,
        scrollable: find.byType(Scrollable),
      );
      await tester.pump();
      expect(find.text('下载失败，请重试'), findsOneWidget);
      operation.update(const EnvironmentOperation());
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.widgetWithText(FilledButton, '安装'),
        120,
        scrollable: find.byType(Scrollable),
      );
      await tester.pump();
      expect(find.widgetWithText(FilledButton, '安装'), findsOneWidget);
      expect(tester.hasRunningAnimations, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'environment settings omit conversation workspaces $size/$scale/$dark',
      (tester) async {
        late ToolLoopHarness h;
        await tester.runAsync(() async {
          final processes = LocalProcessDriver();
          addTearDown(processes.dispose);
          h = await ToolLoopHarness.create(processes: processes);
          await (await h.container.read(conversationRepositoryProvider.future))
              .createConversation(title: '论文与月相观测的长期会话');
        });
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final router = GoRouter(
          routes: [
            GoRoute(
              path: '/',
              pageBuilder: (_, state) => MaterialPage(
                key: state.pageKey,
                child: const WorkspacesPage(),
              ),
            ),
          ],
        );
        addTearDown(router.dispose);
        final boundary = GlobalKey();
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: h.container,
            child: MaterialApp.router(
              theme: dark ? AppTheme.dark() : AppTheme.light(),
              routerConfig: router,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale)),
                child: RepaintBoundary(key: boundary, child: child!),
              ),
            ),
          ),
        );
        final install = find.widgetWithText(FilledButton, '安装');
        await pumpUntil(
          tester,
          () => install.evaluate().isNotEmpty,
          reason: '环境安装按钮未加载',
        );
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 500));
        expect(tester.takeException(), isNull);
        expect(tester.widget<FilledButton>(install).onPressed, isNotNull);
        final label = tester.element(
          find.descendant(of: install, matching: find.text('安装')),
        );
        expect(DefaultTextStyle.of(label).style.color, label.qy.onInkBtn);
        if (capture && scale == 1) {
          await tester.runAsync(() async {
            final image =
                await (boundary.currentContext!.findRenderObject()!
                        as RenderRepaintBoundary)
                    .toImage();
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            await Directory('build/e3_ui').create(recursive: true);
            await File('build/e3_ui/workspaces-${dark ? 'dark' : 'light'}.png')
                .writeAsBytes(bytes!.buffer.asUint8List());
            image.dispose();
          });
        }
        await tester.pumpAndSettle();
        expect(find.text('环境设置'), findsOneWidget);
        expect(find.text('会话工作区'), findsNothing);
        expect(find.text('论文与月相观测的长期会话'), findsNothing);
        expect(find.text('新建'), findsNothing);
        expect(find.text('不绑定工作区'), findsNothing);
        expect(find.text('保存'), findsNothing);
        expect(find.byTooltip('删除工作区'), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );
  }

  for (final dark in [false, true]) {
    testWidgets(
      '环境设置页不显示 Android 文件互通描述，且 Shizuku 虚拟屏卡片不显示右侧箭头 ${dark ? 'dark' : 'light'}',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        SharedPreferences.setMockInitialValues({});
        final preferences = await SharedPreferences.getInstance();
        final operation = _ControlledEnvironment();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              sharedPreferencesProvider.overrideWithValue(preferences),
              commandChannelDriverProvider.overrideWith((ref) {
                final driver = _ReadyShizukuCommandChannelDriver();
                ref.onDispose(() => unawaited(driver.dispose()));
                return driver;
              }),
              environmentControllerProvider.overrideWith(() => operation),
              runtimeEnvironmentProvider.overrideWith(
                (_) => Stream.value(const RuntimeEnvironment()),
              ),
              sshProfilesStreamProvider.overrideWith(
                (_) => Stream.value([
                  SshProfile(
                    id: 'ssh-1',
                    name: 'DevBox',
                    host: '10.0.0.2',
                    username: 'dev',
                    createdAt: DateTime(2026),
                    updatedAt: DateTime(2026),
                  ),
                ]),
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
              home: const WorkspacesPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(
          find.text('Android 文件互通（SAF）'),
          150,
          scrollable: find.byType(Scrollable),
        );
        await tester.pump();
        expect(find.text('SSH 远程主机'), findsOneWidget);
        expect(find.text('已配置 1 台主机'), findsOneWidget);
        expect(find.textContaining('可在项目中绑定'), findsNothing);
        expect(find.text('Android 文件互通（SAF）'), findsOneWidget);
        expect(find.textContaining('系统文件管理器'), findsNothing);
        expect(find.textContaining('MT 管理器'), findsNothing);

        await tester.scrollUntilVisible(
          find.byType(CommandChannelCard),
          150,
          scrollable: find.byType(Scrollable),
        );
        await tester.pump();
        final shizukuCard = find.byType(CommandChannelCard);
        expect(shizukuCard, findsOneWidget);
        expect(
          find.descendant(
            of: shizukuCard,
            matching: find.byQiaoyueIcon(QiaoyueIcons.chevronRight),
          ),
          findsNothing,
        );

        // 点击卡片仍能打开 Shizuku 操作菜单。
        await tester.tap(find.text('Shizuku 虚拟屏'));
        await tester.pumpAndSettle();
        expect(find.text('打开应用'), findsOneWidget);
        expect(find.text('连接'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
}

class _ReadyShizukuCommandChannelDriver extends FakeCommandChannelDriver {
  @override
  Future<List<CommandChannelStatus>> status() async => [
    CommandChannelStatus(
      channel: 'shizuku',
      state: 'ready',
      message: 'Shizuku 服务已就绪',
      uid: 2000,
    ),
  ];
}

class _ControlledEnvironment extends EnvironmentController {
  bool cancelled = false;

  @override
  EnvironmentOperation build() => const EnvironmentOperation();

  void update(EnvironmentOperation value) => state = value;

  @override
  void cancel() {
    cancelled = true;
    state = const EnvironmentOperation(error: '已取消环境安装');
  }
}

Future<void> _saveProgress(
  WidgetTester tester,
  GlobalKey boundary,
  String name,
) async {
  await tester.runAsync(() async {
    final image =
        await (boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary)
            .toImage();
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await Directory('build/environment-progress').create(recursive: true);
    await File('build/environment-progress/$name.png')
        .writeAsBytes(bytes!.buffer.asUint8List());
    image.dispose();
  });
}
