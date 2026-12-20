import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/router/settings_material_page.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/theme/qiaoyue_colors.dart';
import 'package:phase/core/widgets/app_sheet.dart';
import 'package:phase/core/widgets/app_top_bar.dart';
import 'package:phase/core/widgets/icons/icons.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/attachment_storage.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/repositories/personalization_repository.dart';
import 'package:phase/data/repositories/skill_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/commands/command_channel_driver.dart';
import 'package:phase/features/execution/channel_driver.dart';
import 'package:phase/features/settings/settings_page.dart';
import 'package:phase/features/settings/settings_search_results.dart';
import 'package:phase/features/workspace/workspace_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/async_test_helpers.dart';
import '../../support/fake_channel_driver.dart';
import '../../support/fake_command_channel_driver.dart';
import '../../support/fake_secure_storage.dart';
import '../../support/qiaoyue_icon_finders.dart';

class _PushCounter extends NavigatorObserver {
  int pushes = 0;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushes++;
  }
}

final _searchField = find.byKey(const ValueKey('settings-search-field'));

typedef _SettingsSearchHost = ({
  _PushCounter observer,
  GoRouter router,
  AppDatabase db,
});

/// 从根页推入设置首页，使顶栏带返回按钮，贴近应用内真实入口。
Future<_SettingsSearchHost> _openSettings(
  WidgetTester tester, {
  bool dark = false,
  Size size = const Size(390, 844),
}) async {
  // 手机视口：正文未触发 720dp 限宽，顶栏与正文的左右边距可直接比较。
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final preferences = await SharedPreferences.getInstance();
  final tempDir = Directory.systemTemp.createTempSync('phase_settings_search');
  addTearDown(() => tempDir.deleteSync(recursive: true));
  final database = AppDatabase(NativeDatabase.memory());
  final observer = _PushCounter();

  Widget routeStub(String path) =>
      Scaffold(body: Center(child: Text('目标路由:$path')));

  final router = GoRouter(
    observers: [observer],
    routes: [
      GoRoute(
        path: '/',
        builder: (context, _) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => context.push('/settings'),
              child: const Text('打开设置'),
            ),
          ),
        ),
      ),
      GoRoute(
        path: '/settings',
        pageBuilder: (_, state) => SettingsMaterialPage(
          key: state.pageKey,
          child: const SettingsPage(),
        ),
      ),
      for (final path in [
        '/settings/personalization',
        '/settings/memories',
        '/settings/model-routing',
        '/settings/workspaces',
        '/settings/extensions',
        '/settings/execution',
        '/assistants',
        '/assistants/:id',
        '/assistants/:id/memories',
      ])
        GoRoute(
          path: path,
          builder: (_, state) => routeStub(state.matchedLocation),
        ),
    ],
  );
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    router.dispose();
    await closeDatabaseInWidgetTest(tester, database);
  });
  await tester.pumpWidget(
    ProviderScope(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        appDatabaseProvider.overrideWith((ref) => database),
        secureKeyStorageProvider.overrideWith(
          (ref) => SecureKeyStorage(FakeSecureStorage()),
        ),
        attachmentStorageProvider.overrideWith(
          (ref) => AttachmentStorage(Directory(p.join(tempDir.path, 'files'))),
        ),
        workspaceRepositoryProvider.overrideWith(
          (ref) => WorkspaceRepository(
            database,
            Directory(p.join(tempDir.path, 'linux')),
          ),
        ),
        skillRepositoryProvider.overrideWith(
          (ref) => SkillRepository(
            database,
            Directory(p.join(tempDir.path, 'skills')),
          ),
        ),
        runtimeEnvironmentProvider.overrideWith((_) => const Stream.empty()),
        commandChannelDriverProvider.overrideWith(
          (ref) => FakeCommandChannelDriver(),
        ),
        channelDriverProvider.overrideWith((ref) => FakeChannelDriver()),
      ],
      child: MaterialApp.router(
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        routerConfig: router,
      ),
    ),
  );
  await tester.tap(find.text('打开设置'));
  await tester.pumpAndSettle();
  return (observer: observer, router: router, db: database);
}

void main() {
  for (final dark in [false, true]) {
    testWidgets('标题在顶栏，搜索框固定在顶栏下方且底色可辨认 (${dark ? '深色' : '浅色'})', (
      tester,
    ) async {
      await _openSettings(tester, dark: dark);

      final topBar = find.byType(AppTopBar);
      expect(
        find.descendant(of: topBar, matching: find.text('设置')),
        findsOneWidget,
      );
      expect(find.descendant(of: topBar, matching: _searchField), findsNothing);
      final fieldRect = tester.getRect(_searchField);
      expect(
        fieldRect.top,
        greaterThanOrEqualTo(tester.getRect(topBar).bottom),
      );
      expect(find.text('就绪情况'), findsNothing);
      expect(find.textContaining('缺少的那一项'), findsNothing);
      expect(find.text('模型与助手'), findsOneWidget);

      // 搜索框用 track 底，与画布、卡片表面都拉开差距，提示文字保持正文对比度。
      final qy = tester.element(_searchField).qy;
      final box = tester.widget<Container>(
        find
            .descendant(of: _searchField, matching: find.byType(Container))
            .first,
      );
      expect((box.decoration! as BoxDecoration).color, qy.track);
      expect(qy.track, isNot(qy.bg));
      expect(_contrast(qy.ink2, qy.track), greaterThanOrEqualTo(4.5));

      // 列表滚动时搜索框不跟随移走。
      await tester.drag(find.text('模型与助手'), const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(tester.getRect(_searchField), fieldRect);
      expect(_searchField.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('搜索时标题与输入框固定在原位，清除后恢复设置列表', (tester) async {
    final host = await _openSettings(tester);
    final observer = host.observer;
    final pushesBefore = observer.pushes;
    final fieldRect = tester.getRect(_searchField);

    await tester.tap(_searchField);
    await tester.pumpAndSettle();

    expect(observer.pushes, pushesBefore);
    expect(find.text('常用入口'), findsOneWidget);
    // 分组列表离屏保留，搜索态下不可见。
    expect(find.text('模型与助手'), findsNothing);

    expect(tester.getRect(_searchField), fieldRect);
    expect(find.text('设置').hitTestable(), findsOneWidget);
    expect(
      tester.getRect(find.text('常用入口')).top,
      greaterThanOrEqualTo(fieldRect.bottom),
    );
    expect(_searchField.hitTestable(), findsOneWidget);

    await tester.enterText(find.byType(TextField), '放行');
    await tester.pumpAndSettle();
    expect(find.textContaining(RegExp(r'^找到 \d+ 项$')), findsOneWidget);
    expect(find.text('默认权限'), findsOneWidget);
    expect(find.textContaining('同义词也会匹配'), findsNothing);

    await tester.enterText(find.byType(TextField), '不存在的设置项');
    await tester.pumpAndSettle();
    expect(find.text('未找到「不存在的设置项」相关设置'), findsOneWidget);
    expect(tester.takeException(), isNull);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    expect(find.text('未找到「不存在的设置项」相关设置'), findsOneWidget);
    await tester.tap(find.byQiaoyueIcon(QiaoyueIcons.close));
    await tester.pumpAndSettle();
    expect(find.text('模型与助手'), findsOneWidget);
    expect(tester.getRect(_searchField), fieldRect);
  });

  for (final systemBack in [true, false]) {
    testWidgets('搜索时${systemBack ? '系统' : '顶栏'}返回一次直接离开设置', (tester) async {
      await _openSettings(tester, dark: systemBack);
      final fieldRect = tester.getRect(_searchField);
      await tester.tap(_searchField);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(tester.getRect(_searchField), fieldRect);
      await tester.enterText(find.byType(TextField), 'theme');
      await tester.pumpAndSettle();
      expect(find.text('外观与主题'), findsOneWidget);
      expect(tester.getRect(_searchField), fieldRect);
      if (systemBack) {
        await tester.binding.handlePopRoute();
      } else {
        await tester.tap(find.byQiaoyueIcon(QiaoyueIcons.back));
      }
      await tester.pumpAndSettle();
      expect(find.byType(SettingsPage), findsNothing);
      expect(find.text('打开设置'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final dark in [false, true]) {
    final themeLabel = dark ? '深色（墨纸）' : '浅色（素绢）';

    testWidgets('个性化、记忆、模型路由、感知与任务通知全部关键搜索词准确命中并跳转（$themeLabel · 320dp）', (
      tester,
    ) async {
      final host = await _openSettings(
        tester,
        dark: dark,
        size: const Size(320, 800),
      );
      await tester.tap(_searchField);
      await tester.pumpAndSettle();

      const routeCases = <({String query, String title, String route})>[
        (query: '个性化', title: '个性化与记忆', route: '/settings/personalization'),
        (query: '记忆', title: '管理记忆', route: '/settings/memories'),
        (
          query: '专属记忆',
          title: '相月 · 专属记忆',
          route: '/assistants/assistant-default/memories',
        ),
        (query: '关于你', title: '个性化与记忆', route: '/settings/personalization'),
        (query: '自定义指令', title: '个性化与记忆', route: '/settings/personalization'),
        (query: '遗忘', title: '管理记忆', route: '/settings/memories'),
        (query: '自动整理', title: '个性化与记忆', route: '/settings/personalization'),
        (query: '模型路由', title: '模型路由', route: '/settings/model-routing'),
        (query: '记忆整理', title: '记忆整理模型', route: '/settings/model-routing'),
        (query: '记忆向量', title: '记忆向量与索引', route: '/settings/model-routing'),
        (query: '向量索引', title: '记忆向量与索引', route: '/settings/model-routing'),
        (query: '语义检索', title: '记忆向量与索引', route: '/settings/model-routing'),
        (query: '设备环境', title: '设备环境感知', route: '/settings/workspaces'),
        (query: '界面感知', title: '界面状态感知', route: '/settings/extensions'),
        (query: '任务通知', title: '执行与权限', route: '/settings/execution'),
        (query: '对话隐私', title: '助手', route: '/assistants'),
      ];

      for (final item in routeCases) {
        await tester.enterText(find.byType(TextField), item.query);
        await tester.pumpAndSettle();

        final resultFinder = _searchResultTitle(item.title);
        await _scrollSearchResultsTo(tester, resultFinder);
        expect(
          resultFinder,
          findsOneWidget,
          reason: '搜索「${item.query}」应命中「${item.title}」',
        );

        await tester.tap(resultFinder);
        await tester.pumpAndSettle();
        expect(
          find.text('目标路由:${item.route}'),
          findsOneWidget,
          reason: '搜索「${item.query}」点击「${item.title}」应跳转 ${item.route}',
        );
        expect(
          GoRouterState.of(tester.element(find.text('目标路由:${item.route}')))
              .uri
              .path,
          item.route,
        );

        host.router.pop();
        await tester.pumpAndSettle();
      }

      // 「后台整理」命中「整理记录」并打开整理记录底板。
      await tester.enterText(find.byType(TextField), '后台整理');
      await tester.pumpAndSettle();
      final recordsFinder = _searchResultTitle('整理记录');
      await _scrollSearchResultsTo(tester, recordsFinder);
      expect(recordsFinder, findsOneWidget);
      await tester.tap(recordsFinder);
      await tester.pumpAndSettle();
      expect(find.byType(AppSheet), findsOneWidget);
      expect(
        find.descendant(of: find.byType(AppSheet), matching: find.text('整理记录')),
        findsOneWidget,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(AppSheet), findsNothing);

      // 「项目感知」命中「项目资料感知」并支持行内切换持久化。
      await tester.enterText(find.byType(TextField), '项目感知');
      await tester.pumpAndSettle();
      final projectCtxFinder = _searchResultTitle('项目资料感知');
      await _scrollSearchResultsTo(tester, projectCtxFinder);
      expect(projectCtxFinder, findsOneWidget);
      await tester.tap(projectCtxFinder);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pumpAndSettle();
      late bool enabledAfterFirstTap;
      await tester.runAsync(() async {
        final repo = PersonalizationRepository(host.db);
        enabledAfterFirstTap = (await repo.load()).projectContextEnabled;
      });
      expect(enabledAfterFirstTap, isFalse);

      await tester.tap(projectCtxFinder);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pumpAndSettle();
      late bool enabledAfterSecondTap;
      await tester.runAsync(() async {
        final repo = PersonalizationRepository(host.db);
        enabledAfterSecondTap = (await repo.load()).projectContextEnabled;
      });
      expect(enabledAfterSecondTap, isTrue);
      expect(tester.takeException(), isNull);
    });
  }
}

Finder _searchResultTitle(String expectedTitle) => find.descendant(
  of: find.byType(SettingsSearchResults),
  matching: find.byWidgetPredicate((widget) {
    if (widget is! Text) return false;
    // 排除高亮芯片内部嵌套的加粗子 Text，只匹配行标题本身（w500 或其外层 Text.rich）。
    if (widget.data != null) {
      return widget.style?.fontWeight == FontWeight.w500 &&
          widget.data == expectedTitle;
    }
    final span = widget.textSpan;
    if (span == null) return false;
    return span.style?.fontWeight == FontWeight.w500 &&
        _flattenInlineSpan(span) == expectedTitle;
  }),
);

String _flattenInlineSpan(InlineSpan span) {
  final buffer = StringBuffer();
  span.visitChildren((child) {
    if (child is TextSpan && child.text != null) {
      buffer.write(child.text);
    } else if (child is WidgetSpan) {
      final w = child.child;
      if (w is Text && w.data != null) {
        buffer.write(w.data);
      } else if (w is Container && w.child is Text) {
        buffer.write((w.child! as Text).data ?? '');
      }
    }
    return true;
  });
  return buffer.toString();
}

Future<void> _scrollSearchResultsTo(WidgetTester tester, Finder target) async {
  await tester.scrollUntilVisible(
    target,
    180,
    scrollable: find
        .descendant(
          of: find.byType(SettingsSearchResults),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  await tester.pumpAndSettle();
}

double _contrast(Color foreground, Color background) {
  final a = foreground.computeLuminance();
  final b = background.computeLuminance();
  return (a > b ? a + 0.05 : b + 0.05) / (a > b ? b + 0.05 : a + 0.05);
}
