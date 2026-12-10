import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:phase/core/theme/app_motion.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/widgets/app_elastic_switch.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/conversation.dart';
import 'package:phase/data/models/project.dart';
import 'package:phase/features/chat/chat_controller.dart';
import 'package:phase/features/chat/conversation_drawer.dart';
import 'package:phase/features/chat/conversation_group_section.dart';
import 'package:phase/features/chat/conversation_groups.dart';
import 'package:phase/features/chat/qiaoyue_thread_rail.dart';
import 'package:phase/features/projects/project_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:phase/core/widgets/icons/icons.dart';

import '../../support/qiaoyue_icon_finders.dart';

Conversation _conv(
  String id,
  String title,
  DateTime updatedAt, {
  bool pinned = false,
}) => Conversation(
  id: id,
  title: title,
  pinned: pinned,
  createdAt: updatedAt,
  updatedAt: updatedAt,
);

class _StubChatController extends ChatController {
  _StubChatController(this._initial);

  final ChatState _initial;

  @override
  ChatState build() => _initial;
}

Future<ProviderContainer> _pumpDrawer(
  WidgetTester tester, {
  required List<Conversation> items,
  bool dark = false,
  bool reduceMotion = false,
  double textScale = 1.0,
  String? activeConversationId,
  ChatState? chatState,
}) async {
  SharedPreferences.setMockInitialValues({});
  final preferences = await SharedPreferences.getInstance();
  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(preferences),
      standaloneConversationsProvider.overrideWith((_) => Stream.value(items)),
      projectsProvider.overrideWith((_) => Stream.value(const <Project>[])),
      if (chatState != null)
        chatControllerProvider.overrideWith(
          () => _StubChatController(chatState),
        ),
    ],
  );
  addTearDown(container.dispose);

  if (activeConversationId != null) {
    container
        .read(activeConversationProvider.notifier)
        .open(activeConversationId);
  }

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: dark ? AppTheme.dark() : AppTheme.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: reduceMotion,
            textScaler: TextScaler.linear(textScale),
          ),
          child: child!,
        ),
        home: const Scaffold(body: ConversationDrawer(width: 316)),
      ),
    ),
  );
  if (chatState != null &&
      (chatState.isGenerating || chatState.runningConversationIds.isNotEmpty)) {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  } else {
    await tester.pumpAndSettle();
  }
  return container;
}

void main() {
  group('groupConversations 细化时间分组', () {
    test('空列表返回空分组', () {
      expect(groupConversations(const []), isEmpty);
    });

    test('按置顶、今天、昨天、最近 7 天、最近 30 天与更早月份精确分桶并省略空组', () {
      final now = DateTime(2026, 12, 8, 11, 30);
      final items = [
        _conv('pin-old', '置顶老会话', DateTime(2025, 2, 1, 9, 0), pinned: true),
        _conv('future', '时钟偏移未来', DateTime(2026, 12, 8, 14, 0)),
        _conv('today-midnight', '今天零点', DateTime(2026, 12, 8, 0, 0)),
        _conv('yesterday-late', '昨天深夜', DateTime(2026, 12, 7, 23, 59, 59)),
        _conv('yesterday-start', '昨天零点', DateTime(2026, 12, 7, 0, 0)),
        _conv('d2', '前天', DateTime(2026, 12, 6, 18, 0)),
        _conv('d7-edge', '7 天前零点', DateTime(2026, 12, 1, 0, 0)),
        _conv('d8', '8 天前', DateTime(2026, 11, 30, 23, 59)),
        _conv('d30-edge', '30 天前零点', DateTime(2026, 11, 8, 0, 0)),
        _conv('nov-early', '11 月初', DateTime(2026, 11, 7, 23, 59)),
        _conv('oct', '10 月会话', DateTime(2026, 10, 15, 12, 0)),
        _conv('prev-year-dec', '去年 12 月', DateTime(2025, 12, 20, 8, 0)),
        _conv('prev-year-mar', '去年 3 月', DateTime(2025, 3, 2, 8, 0)),
      ];

      final groups = groupConversations(items, now: now);
      expect(groups.map((g) => (g.id, g.label)).toList(), [
        ('pinned', '置顶'),
        ('today', '今天'),
        ('yesterday', '昨天'),
        ('last7Days', '最近 7 天'),
        ('last30Days', '最近 30 天'),
        ('month-2026-11', '11月'),
        ('month-2026-10', '10月'),
        ('month-2025-12', '2025年12月'),
        ('month-2025-03', '2025年3月'),
      ]);

      expect(groups[0].items.map((e) => e.id), ['pin-old']);
      expect(groups[1].items.map((e) => e.id), ['future', 'today-midnight']);
      expect(groups[2].items.map((e) => e.id), [
        'yesterday-late',
        'yesterday-start',
      ]);
      expect(groups[3].items.map((e) => e.id), ['d2', 'd7-edge']);
      expect(groups[4].items.map((e) => e.id), ['d8', 'd30-edge']);
      expect(groups[5].items.map((e) => e.id), ['nov-early']);
      expect(groups[6].items.map((e) => e.id), ['oct']);
      expect(groups[7].items.map((e) => e.id), ['prev-year-dec']);
      expect(groups[8].items.map((e) => e.id), ['prev-year-mar']);
    });

    test('跨年初时近 7 天、近 30 天与往年月份边界正确且无空分组', () {
      final now = DateTime(2026, 1, 3, 9, 0);
      final items = [
        _conv('today', '新年对话', DateTime(2026, 1, 3, 8, 0)),
        _conv('last7', '跨年近 7 天', DateTime(2025, 12, 29, 20, 0)),
        _conv('last30', '跨年近 30 天', DateTime(2025, 12, 10, 10, 0)),
        _conv('nov', '去年 11 月', DateTime(2025, 11, 20, 10, 0)),
      ];

      final groups = groupConversations(items, now: now);
      expect(groups.map((g) => (g.id, g.label)).toList(), [
        ('today', '今天'),
        ('last7Days', '最近 7 天'),
        ('last30Days', '最近 30 天'),
        ('month-2025-11', '2025年11月'),
      ]);
    });
  });

  group('ConversationDrawer 紧凑行高与可折叠时间分组', () {
    for (final dark in [false, true]) {
      testWidgets('${dark ? "深色" : "浅色"} 主题：紧凑单行高度、独立折叠展开、选中微提示与搜索互不干扰', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final now = DateTime.now();
        final today = DateTime(now.year, now.month, now.day, 10, 0);
        final yesterday = DateTime(now.year, now.month, now.day - 1, 16, 0);
        final last7 = DateTime(now.year, now.month, now.day - 4, 12, 0);
        final last30 = DateTime(now.year, now.month, now.day - 15, 12, 0);
        final older = DateTime(now.year - 1, 10, 5, 12, 0);

        final items = [
          _conv('c-pin', '置顶方案', older, pinned: true),
          _conv('c-today-1', '今天需求梳理', today),
          _conv('c-today-2', '今天接口联调', today),
          _conv('c-yest', '昨天性能复盘', yesterday),
          _conv('c-7d', '本周架构评审', last7),
          _conv('c-30d', '上月迁移记录', last30),
          _conv('c-old', '往年归档对话', older),
        ];

        await _pumpDrawer(
          tester,
          items: items,
          dark: dark,
          activeConversationId: 'c-today-1',
        );

        // 1. 紧凑单行高度：40dp，显著低于原 60dp 双行高度。
        final rowHeight = tester
            .getSize(find.byKey(const ValueKey('conversation-row-c-today-1')))
            .height;
        expect(rowHeight, closeTo(40, 1));

        // 2. 展示细化后的全部非空分组。
        expect(find.text('置顶'), findsOneWidget);
        expect(find.text('今天'), findsOneWidget);
        expect(find.text('昨天'), findsOneWidget);
        expect(find.text('最近 7 天'), findsOneWidget);
        expect(find.text('最近 30 天'), findsOneWidget);
        expect(find.text('${now.year - 1}年10月'), findsOneWidget);

        // 3. 折叠「今天」：仅隐藏「今天」组，其他分组不受影响，且标题行显示当前会话茜点微提示。
        expect(
          find.byKey(const ValueKey('conversation-group-selected-today')),
          findsNothing,
        );
        await tester.tap(
          find.byKey(const ValueKey('conversation-group-header-today')),
        );
        await tester.pumpAndSettle();

        expect(find.text('今天需求梳理'), findsNothing);
        expect(find.text('今天接口联调'), findsNothing);
        expect(find.text('昨天性能复盘'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('conversation-group-selected-today')),
          findsOneWidget,
        );

        // 4. 独立折叠「昨天」，随后搜索「昨天」组内会话仍能命中并展示，清空搜索后维持折叠态。
        await tester.tap(
          find.byKey(const ValueKey('conversation-group-header-yesterday')),
        );
        await tester.pumpAndSettle();
        expect(find.text('昨天性能复盘'), findsNothing);

        await tester.enterText(
          find.byKey(const ValueKey('conversation-search')),
          '复盘',
        );
        await tester.pumpAndSettle();
        expect(find.text('搜索结果'), findsOneWidget);
        expect(find.text('昨天性能复盘'), findsOneWidget);

        await tester.enterText(
          find.byKey(const ValueKey('conversation-search')),
          '',
        );
        await tester.pumpAndSettle();
        expect(find.text('昨天性能复盘'), findsNothing);
        expect(find.text('今天需求梳理'), findsNothing);

        // 5. 切到「项目」再切回「聊天」，折叠状态保持不丢失。
        await tester.tap(find.text('项目'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('聊天'));
        await tester.pumpAndSettle();
        expect(find.text('今天需求梳理'), findsNothing);
        expect(find.text('昨天性能复盘'), findsNothing);

        // 6. 重新展开「今天」恢复展示，选中茜点提示从分组标题移回行内。
        await tester.tap(
          find.byKey(const ValueKey('conversation-group-header-today')),
        );
        await tester.pumpAndSettle();
        expect(find.text('今天需求梳理'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('conversation-group-selected-today')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('大字号（2 倍缩放）下分组标题与紧凑会话行自然增高不溢出', (tester) async {
      tester.view.physicalSize = const Size(320, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final now = DateTime.now();
      await _pumpDrawer(
        tester,
        textScale: 2.0,
        items: [
          _conv('c1', '一段非常长的会话标题用于验证大字号单行截断与布局安全', now),
          _conv(
            'c2',
            '昨天的会话记录',
            DateTime(now.year, now.month, now.day - 1, 10),
          ),
        ],
      );

      final rowHeight = tester
          .getSize(find.byKey(const ValueKey('conversation-row-c1')))
          .height;
      expect(rowHeight, greaterThan(48));
      expect(tester.takeException(), isNull);
    });

    testWidgets('超长分组保持惰性构建，折叠后正常收起', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day, 10);
      final items = [
        for (var i = 0; i < 80; i++) _conv('lazy-$i', '今天第 $i 条会话', today),
      ];

      await _pumpDrawer(tester, items: items);
      // 仅懒加载视口附近条目，尾项未提前构建。
      expect(
        find.byKey(const ValueKey('conversation-row-lazy-0')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('conversation-row-lazy-79')),
        findsNothing,
      );

      await tester.tap(
        find.byKey(const ValueKey('conversation-group-header-today')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('conversation-row-lazy-0')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('运行中与已完成会话保持紧凑单行，且运行中分组折叠时标题展示活跃菱形徽章', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final now = DateTime.now();
      await _pumpDrawer(
        tester,
        items: [
          _conv('run-1', '执行中的任务会话', now),
          _conv('done-1', '后台已完成会话', now),
        ],
        chatState: const ChatState(
          activeConversationId: 'run-1',
          isGenerating: true,
          completedConversationIds: {'done-1'},
        ),
      );

      // 展开态：运行中行显示「运行中」且仍保持 40dp 紧凑单行，已完成行显示苔色勾选。
      expect(find.text('运行中'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('conversation-completed-done-1')),
        findsOneWidget,
      );
      expect(
        tester
            .getSize(find.byKey(const ValueKey('conversation-row-run-1')))
            .height,
        closeTo(40, 1),
      );
      final headerFinder = find.byKey(
        const ValueKey('conversation-group-header-today'),
      );
      expect(
        find.descendant(
          of: headerFinder,
          matching: find.byType(QiaoyueLiveDiamondBadge),
        ),
        findsNothing,
      );

      // 折叠「今天」后，行内隐藏，分组标题行展示运行中茜色菱形徽章。
      await tester.tap(headerFinder);
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(find.text('执行中的任务会话'), findsNothing);
      expect(
        find.descendant(
          of: headerFinder,
          matching: find.byType(QiaoyueLiveDiamondBadge),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('SliverCollapsible 动效规范验收', () {
    Widget buildHarness({required bool expanded, bool reduceMotion = false}) {
      return MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduceMotion),
          child: Scaffold(
            body: CustomScrollView(
              slivers: [
                SliverCollapsible(
                  key: const ValueKey('test-sliver-collapsible'),
                  expanded: expanded,
                  sliverBuilder: (_) => SliverList.builder(
                    itemCount: 4,
                    itemBuilder: (_, i) => SizedBox(
                      key: ValueKey('item-$i'),
                      height: 50,
                      child: Text('条目 $i'),
                    ),
                  ),
                ),
                const SliverToBoxAdapter(
                  child: SizedBox(
                    key: ValueKey('anchor-below'),
                    height: 40,
                    child: Text('下方锚点'),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    double anchorTop(WidgetTester tester) =>
        tester.getTopLeft(find.byKey(const ValueKey('anchor-below'))).dy;

    testWidgets('收起起手即动：20% 时长内完成 40% 以上高度收缩，且中途反向连续不跳变', (tester) async {
      await tester.pumpWidget(buildHarness(expanded: true));
      const fullHeight = 200.0;
      expect(anchorTop(tester), closeTo(fullHeight, 0.5));

      // 开始收起，推进 20% 时长（280ms * 0.2 = 56ms）。
      await tester.pumpWidget(buildHarness(expanded: false));
      await tester.pump();
      await tester.pump(
        Duration(
          milliseconds: (AppMotion.expansionClose.inMilliseconds * 0.2).round(),
        ),
      );
      final after20Pct = anchorTop(tester);
      // 20% 时长内至少收掉 40%（即剩余高度 < 60%）。
      expect(after20Pct, lessThan(fullHeight * 0.6));
      expect(after20Pct, greaterThan(0));

      // 中途反向展开：下一帧应从当前高度连续起步，不发生跳变。
      await tester.pumpWidget(buildHarness(expanded: true));
      await tester.pump();
      expect(anchorTop(tester), closeTo(after20Pct, 1.5));
      await tester.pump(const Duration(milliseconds: 16));
      expect(anchorTop(tester), greaterThan(after20Pct));

      await tester.pumpAndSettle();
      expect(anchorTop(tester), closeTo(fullHeight, 0.5));

      // 彻底收起后子项卸载且无残留动画。
      await tester.pumpWidget(buildHarness(expanded: false));
      await tester.pumpAndSettle();
      expect(anchorTop(tester), closeTo(0, 0.5));
      expect(find.text('条目 0'), findsNothing);
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('减少动画模式下折叠与展开立即到位', (tester) async {
      await tester.pumpWidget(buildHarness(expanded: true, reduceMotion: true));
      expect(anchorTop(tester), closeTo(200, 0.5));

      await tester.pumpWidget(
        buildHarness(expanded: false, reduceMotion: true),
      );
      await tester.pump();
      expect(anchorTop(tester), closeTo(0, 0.5));
      expect(find.text('条目 0'), findsNothing);
      expect(tester.hasRunningAnimations, isFalse);
    });
  });

  group('ConversationDrawer 底部区域', () {
    for (final dark in [false, true]) {
      testWidgets('${dark ? "深色" : "浅色"}主题：不展示深色模式开关，保留设置入口并可跳转设置页', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        SharedPreferences.setMockInitialValues({});
        final preferences = await SharedPreferences.getInstance();
        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(preferences),
            standaloneConversationsProvider.overrideWith(
              (_) => Stream.value(const <Conversation>[]),
            ),
            projectsProvider.overrideWith(
              (_) => Stream.value(const <Project>[]),
            ),
          ],
        );
        addTearDown(container.dispose);

        final scaffoldKey = GlobalKey<ScaffoldState>();
        final router = GoRouter(
          routes: [
            GoRoute(
              path: '/',
              builder: (_, _) => Scaffold(
                key: scaffoldKey,
                drawer: const ConversationDrawer(width: 316),
                body: const SizedBox.shrink(),
              ),
            ),
            GoRoute(
              path: '/settings',
              builder: (_, _) => const Scaffold(body: Text('设置页占位')),
            ),
          ],
        );
        addTearDown(router.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(
              theme: dark ? AppTheme.dark() : AppTheme.light(),
              routerConfig: router,
            ),
          ),
        );
        scaffoldKey.currentState!.openDrawer();
        await tester.pumpAndSettle();

        expect(find.text('深色'), findsNothing);
        expect(find.byQiaoyueIcon(QiaoyueIcons.darkMode), findsNothing);
        expect(find.byType(AppElasticSwitch), findsNothing);
        expect(find.text('设置'), findsOneWidget);
        expect(find.byQiaoyueIcon(QiaoyueIcons.settings), findsOneWidget);

        await tester.tap(find.text('设置'));
        await tester.pumpAndSettle();

        expect(find.text('设置页占位'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('边界：极矮横屏与 320dp 窄屏 2.0x 大字号下底部仅展示设置入口且零溢出', (tester) async {
      for (final (size, scale) in const [
        (Size(480, 360), 1.0),
        (Size(320, 640), 2.0),
      ]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        await _pumpDrawer(
          tester,
          items: [_conv('c-1', '边界测试会话', DateTime.now())],
          dark: scale > 1.0,
          textScale: scale,
        );

        expect(find.text('深色'), findsNothing);
        expect(find.byQiaoyueIcon(QiaoyueIcons.darkMode), findsNothing);
        expect(find.byType(AppElasticSwitch), findsNothing);
        expect(find.text('设置'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    });
  });
}
