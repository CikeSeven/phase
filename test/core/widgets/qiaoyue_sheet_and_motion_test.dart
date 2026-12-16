import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_motion.dart';
import 'package:phase/core/theme/app_spacing.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/widgets/app_bottom_bar.dart';
import 'package:phase/core/widgets/app_choice_chip.dart';
import 'package:phase/core/widgets/app_menu_anchor.dart';
import 'package:phase/core/widgets/app_option_sheet.dart';
import 'package:phase/core/widgets/app_popup_transition.dart';
import 'package:phase/core/widgets/app_scaffold.dart';
import 'package:phase/core/widgets/app_sheet.dart';
import 'package:phase/core/widgets/qiaoyue_motion.dart';
import 'package:phase/core/widgets/qiaoyue_primitives.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/conversation.dart';
import 'package:phase/data/models/execution_scope.dart';
import 'package:phase/data/models/mcp_server_profile.dart';
import 'package:phase/data/models/project.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/repositories/mcp_server_repository.dart';
import 'package:phase/features/chat/chat_controller.dart';
import 'package:phase/features/chat/chat_send_button.dart';
import 'package:phase/features/chat/conversation_drawer.dart';
import 'package:phase/features/chat/qiaoyue_thread_rail.dart';
import 'package:phase/features/chat/tool_confirmation_host.dart';
import 'package:phase/features/chat/tool_confirmation_sheet.dart';
import 'package:phase/features/commands/command_channel_driver.dart';
import 'package:phase/features/execution/channel_driver.dart';
import 'package:phase/features/execution/execution_api.g.dart';
import 'package:phase/features/execution/execution_controller.dart';
import 'package:phase/features/execution/execution_settings_page.dart';
import 'package:phase/features/execution/execution_setup_controller.dart';
import 'package:phase/features/projects/project_providers.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/tools/tool_card.dart';
import 'package:phase/features/tools/tool_executor.dart';
import 'package:phase/features/tools/tool_permission_rules_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_channel_driver.dart';
import '../../support/fake_command_channel_driver.dart';

class _TestSetupApi extends ExecutionSetupApi {
  final opened = <PermissionScreen>[];

  @override
  Future<List<InstalledApplication>> installedApplications() async => const [];

  @override
  Future<void> openPermissionSettings(PermissionScreen screen) async {
    opened.add(screen);
  }
}

void main() {
  group('巧月物理弹簧与曲线契约', () {
    test('标准/回弹/滑块曲线产生规范超调，临界阻尼曲线不超调', () {
      double peakOf(Curve curve) {
        var maxVal = 0.0;
        for (var i = 0; i <= 200; i++) {
          final v = curve.transform(i / 200);
          if (v > maxVal) maxVal = v;
        }
        return maxVal;
      }

      // 回弹弹簧（ζ=0.50, ω=32）超调约 16%
      final bouncePeak = peakOf(AppMotion.bounceCurve);
      expect(bouncePeak, greaterThan(1.10));
      expect(bouncePeak, lessThan(1.22));

      // 标准弹簧（ζ=0.70, ω=28）轻超调约 4.6%
      final standardPeak = peakOf(AppMotion.standardCurve);
      expect(standardPeak, greaterThan(1.02));
      expect(standardPeak, lessThan(1.08));

      final sheetPeak = peakOf(AppMotion.sheetOpenCurve);
      expect(sheetPeak, greaterThan(1.02));
      expect(sheetPeak, lessThan(1.08));

      // 滑块弹簧（ζ=0.80, ω=30）微超调约 1.5%
      final snapPeak = peakOf(AppMotion.snapCurve);
      expect(snapPeak, greaterThan(1.005));
      expect(snapPeak, lessThan(1.04));

      // 临界阻尼（ζ=1.00, ω=34）零超调
      expect(peakOf(AppMotion.criticalCurve), lessThanOrEqualTo(1.0005));
      expect(peakOf(AppMotion.criticalFastCurve), lessThanOrEqualTo(1.0005));
    });

    test('反向令牌倒放后起手即动、末尾缓停，且为稳定单例', () {
      // 反向动画按 reverseCurve.transform(t)（t 由 1 到 0）求值；已流逝比例 p 对应 t = 1 - p。
      final reverseTokens = <Curve, Curve>{
        AppMotion.criticalReverseCurve: AppMotion.criticalCurve,
        AppMotion.criticalFastReverseCurve: AppMotion.criticalFastCurve,
        AppMotion.bounceReverseCurve: AppMotion.bounceCurve,
        AppMotion.sheetCloseReverseCurve: AppMotion.pageExitCurve,
      };
      for (final MapEntry(key: reverse, value: forward)
          in reverseTokens.entries) {
        for (var i = 0; i <= 20; i++) {
          final p = i / 20;
          expect(
            reverse.transform(1 - p),
            closeTo(1 - forward.transform(p), 1e-9),
          );
        }
        // 前 20% 时长内至少走完 40% 位移；直接倒放减速曲线时此处几乎不动。
        expect(reverse.transform(0.8), lessThan(0.6));
      }
      expect(
        AppMotion.menuReverseCurve,
        same(AppMotion.criticalFastReverseCurve),
      );
      // 底板 didUpdateWidget 断言 reverseCurve 为同一实例：令牌不能是每次新建的 getter。
      expect(
        AppMotion.criticalReverseCurve,
        same(AppMotion.criticalReverseCurve),
      );
    });

    testWidgets('浮层关闭起手即退，中途重新打开不跳变', (tester) async {
      final progress = AnimationController(
        vsync: tester,
        duration: AppMotion.cardBounce,
        reverseDuration: AppMotion.menuClose,
        value: 1,
      );
      addTearDown(progress.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: AppPopupTransition(
            progress: progress,
            child: const SizedBox(width: 100, height: 100),
          ),
        ),
      );
      double slideOf() => tester
          .widget<Transform>(
            find
                .descendant(
                  of: find.byType(AppPopupTransition),
                  matching: find.byType(Transform),
                )
                .first,
          )
          .transform
          .getTranslation()
          .y;
      expect(slideOf(), 0);

      progress.reverse();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 48));
      // 240ms 退场的前 20%：倒放减速曲线时位移仍接近 0，翻转令牌应已退出 40% 以上。
      final closing = slideOf();
      expect(closing, greaterThan(12 * 0.4));

      progress.forward();
      await tester.pump();
      expect(slideOf(), closeTo(closing, 0.01));
      await tester.pumpAndSettle();
      expect(slideOf(), closeTo(0, 0.01));
    });

    testWidgets('减少动画模式下 sheetStyle 返回无动画', (tester) async {
      late AnimationStyle normalStyle;
      late AnimationStyle reducedStyle;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Column(
            children: [
              Builder(
                builder: (context) {
                  normalStyle = AppMotion.sheetStyle(context);
                  return const SizedBox.shrink();
                },
              ),
              MediaQuery(
                data: const MediaQueryData(disableAnimations: true),
                child: Builder(
                  builder: (context) {
                    reducedStyle = AppMotion.sheetStyle(context);
                    return const SizedBox.shrink();
                  },
                ),
              ),
            ],
          ),
        ),
      );

      expect(normalStyle.duration, AppMotion.sheetOpen);
      expect(normalStyle.reverseDuration, AppMotion.sheetClose);
      expect(normalStyle.curve, AppMotion.sheetOpenCurve);
      expect(normalStyle.reverseCurve, same(AppMotion.sheetCloseReverseCurve));
      expect(reducedStyle, AnimationStyle.noAnimation);
    });
  });

  group('底板水平边距、贴合内容高度与小屏兜底', () {
    for (final (label, theme) in [
      ('浅色素绢', AppTheme.light()),
      ('深色墨纸', AppTheme.dark()),
    ]) {
      testWidgets('$label AppSheet 默认正文左右边距不小于 16dp 且 fitContent 贴合内容高度', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => showAppOptionSheet<void>(
                    context: context,
                    backgroundColor: Colors.transparent,
                    builder: (_) => const AppSheet(
                      title: '示例底板',
                      showClose: false,
                      scrollableChild: false,
                      fitContent: true,
                      child: SizedBox(
                        key: ValueKey('sheet-content-box'),
                        width: double.infinity,
                        height: 120,
                        child: Text('正文内容'),
                      ),
                    ),
                  ),
                  child: const Text('打开底板'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('打开底板'));
        await tester.pumpAndSettle();

        final contentRect = tester.getRect(
          find.byKey(const ValueKey('sheet-content-box')),
        );
        expect(contentRect.left, greaterThanOrEqualTo(AppSpacing.l));
        expect(390 - contentRect.right, greaterThanOrEqualTo(AppSpacing.l));

        final sheetRect = tester.getRect(find.byType(AppSheet));
        expect(sheetRect.height, lessThan(844 * 0.6));
        expect(tester.takeException(), isNull);
      });

      testWidgets('$label 无障碍授权引导底板正文与按钮均保持 16dp 左右边距且包裹高度', (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final settings = SettingsStorage(prefs);
        await settings.writeExecutionScope(const ExecutionScope());
        final api = _TestSetupApi();
        final driver = FakeChannelDriver();
        final commandDriver = FakeCommandChannelDriver();
        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWith((_) => prefs),
            settingsStorageProvider.overrideWith((_) => settings),
            executionSetupApiProvider.overrideWith((_) => api),
            channelDriverProvider.overrideWith((_) => driver),
            commandChannelDriverProvider.overrideWith((_) => commandDriver),
          ],
        );
        addTearDown(() async {
          container.dispose();
          await driver.dispose();
          await commandDriver.dispose();
        });

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: theme,
              home: const ExecutionSettingsPage(),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        await tester.tap(find.text('授权无障碍'));
        // 含循环呼吸光晕，使用有限帧推进避免无限动画等待超时。
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));

        expect(find.text('授权无障碍服务'), findsOneWidget);
        final descRect = tester.getRect(
          find.textContaining('相月只在执行工具时读取当前屏幕上的控件'),
        );
        final stepRect = tester.getRect(find.text('打开系统设置').first);
        final openBtnRect = tester.getRect(
          find.widgetWithText(FilledButton, '打开系统设置'),
        );
        expect(descRect.left, greaterThanOrEqualTo(AppSpacing.l));
        expect(390 - descRect.right, greaterThanOrEqualTo(AppSpacing.l));
        expect(stepRect.left, greaterThan(AppSpacing.l));
        expect(390 - openBtnRect.right, greaterThanOrEqualTo(AppSpacing.l));

        final sheetRect = tester.getRect(find.byType(AppSheet));
        expect(sheetRect.height, lessThan(844 * 0.7));
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('边界：极矮视口与大字号下 fitContent 带 footer 底板滚动不溢出', (tester) async {
      tester.view.physicalSize = const Size(360, 300);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.6)),
            child: child!,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showAppOptionSheet<void>(
                  context: context,
                  backgroundColor: Colors.transparent,
                  builder: (_) => AppSheet(
                    title: '窄高视口确认',
                    subtitle: '确保在横屏大字号下仍可整体滚动且不报溢出',
                    scrollableChild: false,
                    fitContent: true,
                    footer: SizedBox(
                      height: 88,
                      child: FilledButton(
                        onPressed: () {},
                        child: const Text('确认'),
                      ),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 0; i < 6; i++)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Text('参数条目 $i：内容展示测试'),
                          ),
                      ],
                    ),
                  ),
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      expect(find.text('确认'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('显式传入 contentPadding: EdgeInsets.zero 允许横向通栏内容贴边', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showAppOptionSheet<void>(
                  context: context,
                  backgroundColor: Colors.transparent,
                  builder: (_) => const AppSheet(
                    title: '通栏滚动面板',
                    contentPadding: EdgeInsets.zero,
                    child: SizedBox(
                      key: ValueKey('full-bleed-child'),
                      width: double.infinity,
                      height: 120,
                    ),
                  ),
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();

      final rect = tester.getRect(
        find.byKey(const ValueKey('full-bleed-child')),
      );
      expect(rect.left, closeTo(0, 1.5));
      expect(rect.right, closeTo(390, 1.5));
    });
  });

  group('巧月动效组件、减少动画与边界清理', () {
    testWidgets('QiaoyueReveal 全部变体正常完成且提前销毁不残留延迟 Timer', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Column(
              children: [
                for (final kind in QiaoyueRevealKind.values)
                  QiaoyueReveal(
                    kind: kind,
                    delay: const Duration(milliseconds: 60),
                    child: Text('kind-${kind.name}'),
                  ),
              ],
            ),
          ),
        ),
      );

      // 延迟尚未触发时直接销毁，确认不会残留 pending timer 或断言失败。
      await tester.pump(const Duration(milliseconds: 20));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 再次挂载并完整播放过回弹超调曲线（含 opacity 夹紧校验）。
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: Column(
              children: [
                for (final kind in QiaoyueRevealKind.values)
                  QiaoyueReveal(
                    kind: kind,
                    delay: const Duration(milliseconds: 30),
                    child: Text('run-${kind.name}'),
                  ),
              ],
            ),
          ),
        ),
      );
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.text('run-card'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('QiaoyueBounceCheck、AppChoiceChip 与空态丝线绘制在正常与减少动画下无异常', (
      tester,
    ) async {
      var selected = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: StatefulBuilder(
            builder: (context, setState) => Scaffold(
              body: Column(
                children: [
                  const QiaoyueThreadEmptyArtwork(width: 150, height: 96),
                  AppChoiceChip(
                    label: '高推理',
                    selected: selected,
                    onSelected: (next) => setState(() => selected = next),
                  ),
                  QiaoyueBounceCheck(selected: selected, color: Colors.black),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('高推理'));
      await tester.pump(const Duration(milliseconds: 120));
      await tester.pumpAndSettle();
      expect(selected, isTrue);
      expect(tester.takeException(), isNull);

      // 减少动画模式下直接落至静息态。
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: const Scaffold(
            body: Column(
              children: [
                QiaoyueThreadEmptyArtwork(width: 150, height: 96),
                QiaoyueBounceCheck(selected: true, color: Colors.white),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('ChatSendButton 发送与停止态双向旋缩切换正常', (tester) async {
      var generating = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: StatefulBuilder(
            builder: (context, setState) => Scaffold(
              body: ChatSendButton(
                isGenerating: generating,
                onPressed: () => setState(() => generating = !generating),
              ),
            ),
          ),
        ),
      );

      expect(find.byTooltip('发送'), findsOneWidget);
      await tester.tap(find.byType(ChatSendButton));
      await tester.pump(const Duration(milliseconds: 140));
      await tester.pumpAndSettle();
      expect(find.byTooltip('停止生成'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('QiaoyueThreadRow 入场、结纵坐标变形、失败轻抖与减少动画无异常', (tester) async {
      var knot = QiaoyueKnotKind.toolRunning;
      var knotY = 23.0;
      var topTone = QiaoyueLineTone.accent;
      var bottomTone = QiaoyueLineTone.accent;

      late StateSetter update;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return Scaffold(
                body: QiaoyueThreadRow(
                  knot: knot,
                  knotY: knotY,
                  topLine: topTone,
                  bottomLine: bottomTone,
                  animateEntrance: true,
                  child: const SizedBox(height: 48, child: Text('工具执行')),
                ),
              );
            },
          ),
        ),
      );

      // 推进完整入场编排（线生长 + 结弹出 + 呼吸光晕）
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }

      // 切换至失败结：触发 knotY 形变 + 线变淡 + 水平轻抖
      update(() {
        knot = QiaoyueKnotKind.toolFailed;
        knotY = 18.0;
        topTone = QiaoyueLineTone.thread;
        bottomTone = QiaoyueLineTone.none;
      });
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('AppScaffold 挂载 QiaoyueSaveBar 时不再嵌套重复的 AppBottomBar', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: AppScaffold(
            title: '编辑',
            body: const SizedBox.expand(),
            bottomBar: QiaoyueSaveBar(
              dirtyCount: 2,
              onSave: () {},
              onDiscard: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(QiaoyueSaveBar), findsOneWidget);
      expect(find.byType(AppBottomBar), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('ToolPermissionRulesPage 使用巧月弹出菜单切换策略并持久化', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      SharedPreferences.setMockInitialValues({
        'tool_permission_rules_v1': jsonEncode(<Map<String, Object?>>[]),
      });
      final preferences = await SharedPreferences.getInstance();
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          mcpServersProvider.overrideWith(
            (_) => Stream.value(const <McpServerEntry>[]),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const ToolPermissionRulesPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final ruleTrigger = find.byType(AppMenuAnchor).first;
      await tester.tap(ruleTrigger);
      await tester.pumpAndSettle();

      expect(find.text('直接允许'), findsOneWidget);
      expect(find.text('禁止执行'), findsOneWidget);
      final menuRect = tester.getRect(find.text('直接允许'));
      expect(menuRect.left, greaterThanOrEqualTo(0));
      expect(menuRect.right, lessThanOrEqualTo(390));
      await tester.tap(find.text('直接允许'));
      await tester.pumpAndSettle();

      final saved = preferences.getString('tool_permission_rules_v1');
      expect(saved, isNotNull);
      expect(saved, contains(ToolPolicy.allow.name));
      expect(tester.takeException(), isNull);
    });

    testWidgets('侧栏聊天与项目切换保持分段器实例并播放滑块弹簧与列表过渡，快速连切不冲突', (tester) async {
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
          projectsProvider.overrideWith((_) => Stream.value(const <Project>[])),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const Scaffold(body: ConversationDrawer(width: 316)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final tabsFinder = find.byKey(const ValueKey('sidebar-mode-tabs'));
      final tabsElementBefore = tester.element(tabsFinder);
      final thumbFinder = find.descendant(
        of: tabsFinder,
        matching: find.byType(AnimatedOpacity),
      );
      // 滑块使用绘制阶段的位移，检查屏幕上的实际位置，覆盖快速反向的交接帧。
      double thumbX() => tester.getCenter(thumbFinder).dx;
      final start = tester.getCenter(find.text('聊天')).dx;
      final end = tester.getCenter(find.text('项目')).dx;
      expect(thumbX(), closeTo(start, .5));

      await tester.tap(find.text('项目'));
      await tester.pump();
      await tester.pump(AppMotion.snapDuration ~/ 5);

      // 分段控件未销毁重建，滑块正处于中间帧过渡位置。
      expect(identical(tester.element(tabsFinder), tabsElementBefore), isTrue);
      final mid = thumbX();
      expect(mid, inExclusiveRange(start + (end - start) * .4, end));
      expect(tester.getCenter(find.text('项目')).dx, end);

      // 快速切回聊天再切项目，验证无 ScrollController 冲突。
      await tester.tap(find.text('聊天'));
      await tester.pump();
      expect(thumbX(), closeTo(mid, .5));
      await tester.pump(const Duration(milliseconds: 50));
      expect(thumbX(), lessThan(mid));
      await tester.tap(find.text('项目'));
      await tester.pumpAndSettle();

      expect(thumbX(), closeTo(end, .5));
      expect(
        find.byKey(const ValueKey('project-drawer-scroll')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('聊天页内工具确认直接在消息卡片行内操作且不自动弹底板，点详情可按需打开', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final navKey = GlobalKey<NavigatorState>();
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final now = DateTime.now();
      final record = ToolCallRecord(
        id: 'tc-inline-1',
        runId: 'run-inline-1',
        assistantMessageId: 'msg-1',
        toolName: 'write_file',
        arguments: const {'path': 'demo.txt', 'content': 'hello'},
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.ask,
        status: ToolCallStatus.awaitingConfirmation,
        createdAt: now,
        confirmationRequestedAt: now,
        confirmationExpiresAt: now.add(const Duration(seconds: 60)),
      );
      final request = ToolConfirmationRequest(
        record: record,
        summary: '写入文件 demo.txt',
        policy: ToolPolicy.ask,
        expiresAt: now.add(const Duration(seconds: 60)),
      );

      final controller = container.read(executionControllerProvider.notifier);
      controller.beginRun(record.runId, stop: () {});
      final cancellation = RunCancellation();
      final decisionFuture = controller.confirm(request, cancellation);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            navigatorKey: navKey,
            theme: AppTheme.light(),
            builder: (context, child) =>
                ToolConfirmationHost(navigatorKey: navKey, child: child!),
            home: ToolConfirmationInlineScope(
              child: Scaffold(body: ToolCard(record: record)),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      // 聊天页前台不自动弹出底部确认面板。
      expect(find.byType(ToolConfirmationSheet), findsNothing);
      expect(find.textContaining('等你确认 · '), findsOneWidget);
      expect(
        find.byKey(const ValueKey('tool-inline-detail-tc-inline-1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('tool-inline-reject-tc-inline-1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('tool-inline-allow-tc-inline-1')),
        findsOneWidget,
      );

      // 主动点击「详情」按需弹出完整确认底板，关闭后仍留在行内卡片。
      await tester.tap(
        find.byKey(const ValueKey('tool-inline-detail-tc-inline-1')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 420));
      expect(find.byType(ToolConfirmationSheet), findsOneWidget);

      navKey.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(ToolConfirmationSheet), findsNothing);

      // 直接在行内卡片点击「允许一次」完成确认。
      await tester.tap(
        find.byKey(const ValueKey('tool-inline-allow-tc-inline-1')),
      );
      await tester.pump();
      expect(await decisionFuture, ToolDecision.approved);
      await controller.endRun(record.runId);
      expect(tester.takeException(), isNull);
    });

    testWidgets('边界：行内卡片拒绝直接生效；离开聊天页时由应用级底板兜底弹出', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final navKey = GlobalKey<NavigatorState>();
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final now = DateTime.now();
      final recordReject = ToolCallRecord(
        id: 'tc-reject-1',
        runId: 'run-reject-1',
        assistantMessageId: 'msg-2',
        toolName: 'shell',
        arguments: const {'command': 'ls'},
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.ask,
        status: ToolCallStatus.awaitingConfirmation,
        createdAt: now,
        confirmationExpiresAt: now.add(const Duration(seconds: 60)),
      );
      final controller = container.read(executionControllerProvider.notifier);
      controller.beginRun(recordReject.runId, stop: () {});
      final rejectFuture = controller.confirm(
        ToolConfirmationRequest(
          record: recordReject,
          summary: '执行命令 ls',
          policy: ToolPolicy.ask,
          expiresAt: now.add(const Duration(seconds: 60)),
        ),
        RunCancellation(),
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            navigatorKey: navKey,
            theme: AppTheme.dark(),
            builder: (context, child) =>
                ToolConfirmationHost(navigatorKey: navKey, child: child!),
            home: ToolConfirmationInlineScope(
              child: Scaffold(body: ToolCard(record: recordReject)),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      await tester.tap(
        find.byKey(const ValueKey('tool-inline-reject-tc-reject-1')),
      );
      await tester.pump();
      expect(await rejectFuture, ToolDecision.rejected);
      await controller.endRun(recordReject.runId);

      // 离开聊天页（无 ToolConfirmationInlineScope）时，确认请求由底部面板自动承接。
      final bgRecord = ToolCallRecord(
        id: 'tc-bg-1',
        runId: 'run-bg-1',
        assistantMessageId: 'msg-3',
        toolName: 'shell',
        arguments: const {'command': 'pwd'},
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.ask,
        status: ToolCallStatus.awaitingConfirmation,
        createdAt: now,
        confirmationExpiresAt: now.add(const Duration(seconds: 60)),
      );
      controller.beginRun(bgRecord.runId, stop: () {});
      final bgFuture = controller.confirm(
        ToolConfirmationRequest(
          record: bgRecord,
          summary: '执行命令 pwd',
          policy: ToolPolicy.ask,
          expiresAt: now.add(const Duration(seconds: 60)),
        ),
        RunCancellation(),
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            navigatorKey: navKey,
            theme: AppTheme.dark(),
            builder: (context, child) =>
                ToolConfirmationHost(navigatorKey: navKey, child: child!),
            home: const Scaffold(body: Text('设置页')),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));

      expect(find.byType(ToolConfirmationSheet), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('tool-confirm-reject')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(await bgFuture, ToolDecision.rejected);
      await controller.endRun(bgRecord.runId);
      expect(tester.takeException(), isNull);
    });

    testWidgets('命令等待确认不加限时且不显示倒计时，超过 60 秒仍可直接批准', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final navKey = GlobalKey<NavigatorState>();
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final now = DateTime.now();
      final cmdRecord = ToolCallRecord(
        id: 'tc-cmd-no-limit',
        runId: 'run-cmd-no-limit',
        assistantMessageId: 'msg-cmd-1',
        toolName: 'shell',
        arguments: const {'command': 'echo hello'},
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.ask,
        status: ToolCallStatus.awaitingConfirmation,
        createdAt: now,
        confirmationRequestedAt: now,
      );
      final controller = container.read(executionControllerProvider.notifier);
      controller.beginRun(cmdRecord.runId, stop: () {});
      var completed = false;
      final decisionFuture = controller
          .confirm(
            ToolConfirmationRequest(
              record: cmdRecord,
              summary: '运行命令 echo hello',
              policy: ToolPolicy.ask,
            ),
            RunCancellation(),
          )
          .then((value) {
            completed = true;
            return value;
          });

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            navigatorKey: navKey,
            theme: AppTheme.light(),
            builder: (context, child) =>
                ToolConfirmationHost(navigatorKey: navKey, child: child!),
            home: ToolConfirmationInlineScope(
              child: Scaffold(body: ToolCard(record: cmdRecord)),
            ),
          ),
        ),
      );
      await tester.pump();

      // 命令卡片右上角仅显示「等你确认」，无倒计时秒数。
      expect(find.text('等你确认'), findsOneWidget);
      expect(find.textContaining('等你确认 · '), findsNothing);

      // 推进超过原本 60 秒期限，仍未超时且可正常点击详情与批准。
      await tester.pump(const Duration(seconds: 120));
      expect(completed, isFalse);

      await tester.tap(
        find.byKey(const ValueKey('tool-inline-detail-tc-cmd-no-limit')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 420));
      expect(find.byType(ToolConfirmationSheet), findsOneWidget);
      expect(
        find.byKey(const ValueKey('tool-confirmation-countdown')),
        findsNothing,
      );

      navKey.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      await tester.tap(
        find.byKey(const ValueKey('tool-inline-allow-tc-cmd-no-limit')),
      );
      await tester.pump();
      expect(await decisionFuture, ToolDecision.approved);
      await controller.endRun(cmdRecord.runId);
      expect(tester.takeException(), isNull);
    });

    testWidgets('等待确认卡片在丝线入场动画结束时不重建 ToolCard 与底部确认按钮（零闪烁）', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final navKey = GlobalKey<NavigatorState>();
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final now = DateTime.now();
      final record = ToolCallRecord(
        id: 'tc-no-flicker',
        runId: 'run-no-flicker',
        assistantMessageId: 'msg-nf',
        toolName: 'shell',
        arguments: const {'command': 'ls -la'},
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.ask,
        status: ToolCallStatus.awaitingConfirmation,
        createdAt: now,
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            navigatorKey: navKey,
            theme: AppTheme.light(),
            builder: (context, child) =>
                ToolConfirmationHost(navigatorKey: navKey, child: child!),
            home: ToolConfirmationInlineScope(
              child: Scaffold(
                body: QiaoyueThreadRow(
                  knot: QiaoyueKnotKind.toolConfirming,
                  knotY: 23,
                  topLine: QiaoyueLineTone.accent,
                  bottomLine: QiaoyueLineTone.none,
                  animateEntrance: true,
                  child: ToolCard(record: record),
                ),
              ),
            ),
          ),
        ),
      );

      // 入场动画中段（120ms）记录卡片与底部按钮 Element 实例。
      await tester.pump(const Duration(milliseconds: 120));
      final cardFinder = find.byType(ToolCard);
      final allowFinder = find.byKey(
        const ValueKey('tool-inline-allow-tc-no-flicker'),
      );
      final midCardElement = tester.element(cardFinder);
      final midAllowElement = tester.element(allowFinder);

      // 推进至入场动画完全结束（600ms > 550ms），验证子树未被拆壳重建。
      await tester.pump(const Duration(milliseconds: 500));
      expect(identical(tester.element(cardFinder), midCardElement), isTrue);
      expect(identical(tester.element(allowFinder), midAllowElement), isTrue);
      expect(tester.takeException(), isNull);
    });
  });
}
