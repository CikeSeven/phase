import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/widgets/app_dialog.dart';
import 'package:phase/core/widgets/app_elastic_switch.dart';
import 'package:phase/core/widgets/app_top_bar.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/attachment_storage.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/memory_consolidation.dart';
import 'package:phase/data/models/memory_entry.dart';
import 'package:phase/data/models/personalization.dart';
import 'package:phase/data/models/workspace.dart';
import 'package:phase/data/repositories/memory_consolidation_repository.dart';
import 'package:phase/data/repositories/memory_repository.dart';
import 'package:phase/data/repositories/personalization_repository.dart';
import 'package:phase/data/repositories/project_repository.dart';
import 'package:phase/data/repositories/skill_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/commands/command_channel_driver.dart';
import 'package:phase/features/execution/channel_driver.dart';
import 'package:phase/features/projects/project_page.dart';
import 'package:phase/features/settings/extensions_page.dart';
import 'package:phase/features/settings/settings_appearance_page.dart';
import 'package:phase/features/settings/settings_page.dart';
import 'package:phase/features/settings/theme_mode_controller.dart';
import 'package:phase/features/settings/theme_mode_dialog.dart';
import 'package:phase/features/settings/theme_preview.dart';
import 'package:phase/features/workspace/process_api.g.dart';
import 'package:phase/features/workspace/workspace_controller.dart';
import 'package:phase/features/workspace/workspaces_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/async_test_helpers.dart';
import '../../support/fake_channel_driver.dart';
import '../../support/fake_command_channel_driver.dart';
import '../../support/fake_secure_storage.dart';

import 'package:phase/core/widgets/icons/icons.dart';

import '../../support/qiaoyue_icon_finders.dart';
import 'settings_test_helpers.dart';

void main() {
  testWidgets('设置首页采用巧月六组分组卡片，可进入外观页切换并持久化主题', (tester) async {
    final host = await _pumpSettings(tester);
    expect(find.byType(AppTopBar).evaluate().single, isNotNull);
    final topBar = tester.widget<AppTopBar>(find.byType(AppTopBar));
    expect(topBar.showDivider, isFalse);
    expect(find.byKey(const ValueKey('settings-search-field')), findsOneWidget);
    expect(find.text('服务商与模型'), findsOneWidget);
    expect(find.text('执行与权限'), findsOneWidget);
    expect(find.text('默认权限'), findsOneWidget);
    await scrollSettingsTo(
      tester,
      find.byKey(const ValueKey('settings-personalization')),
    );
    expect(
      find.byKey(const ValueKey('settings-personalization')),
      findsOneWidget,
    );
    expect(find.text('个性化与记忆'), findsOneWidget);
    expect(find.text('暂无记忆 · 仅按明确要求记住'), findsOneWidget);
    expect(find.text('长期记忆'), findsNothing);
    expect(find.text('整理记录'), findsNothing);
    await scrollSettingsTo(tester, find.text('关于相月'));
    expect(find.text('外观'), findsOneWidget);
    expect(find.text('跟随系统'), findsOneWidget);
    expect(find.text('1.0.0 预览版'), findsOneWidget);
    expect(find.byQiaoyueIcon(QiaoyueIcons.chevronRight), findsWidgets);

    await _tapVisible(tester, find.text('外观'));
    expect(find.byType(SettingsAppearancePage), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(SettingsAppearancePage),
        matching: find.byType(ThemePreview),
      ),
      findsNWidgets(3),
    );
    expect(find.text('1.0.0+1 · 开发预览版'), findsOneWidget);
    await _tapVisible(tester, find.text('深色'));
    expect(host.preferences.getString('theme_mode'), 'dark');
    expect(tester.takeException(), isNull);
  });

  testWidgets('系统、浅色和深色主题均通过外观页与预览弹窗真实切换并持久化', (tester) async {
    final host = await _pumpSettings(tester);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await tester.pumpAndSettle();

    for (final mode in [ThemeMode.dark, ThemeMode.light, ThemeMode.system]) {
      await _openThemeDialog(tester);
      await _chooseTheme(tester, mode);
      expect(find.byType(AppDialog), findsOneWidget);
      await _tapVisible(tester, find.byKey(const ValueKey('apply-theme')));
      expect(find.byType(ThemeModeDialog), findsNothing);
      expect(host.preferences.getString('theme_mode'), mode.name);
      expect(host.container.read(themeModeControllerProvider), mode);
      expect(
        Theme.of(tester.element(find.byType(SettingsPage))).brightness,
        mode == ThemeMode.light ? Brightness.light : Brightness.dark,
      );
    }

    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pumpAndSettle();
    expect(
      Theme.of(tester.element(find.byType(SettingsPage))).brightness,
      Brightness.light,
    );
    expect(host.preferences.getString('theme_mode'), 'system');
    expect(tester.takeException(), isNull);
  });

  testWidgets('预览选择及取消不会改变已保存主题', (tester) async {
    final host = await _pumpSettings(tester, initialMode: ThemeMode.dark);
    await _openThemeDialog(tester);
    expect(
      tester.widget<AppDialog>(find.byType(AppDialog)).description,
      isNull,
    );
    for (final phrase in ['随系统变化', '自动适应设备外观', '清透月白', '柔和墨蓝']) {
      expect(find.textContaining(phrase), findsNothing);
    }
    await _chooseTheme(tester, ThemeMode.light);
    expect(host.preferences.getString('theme_mode'), 'dark');
    expect(host.container.read(themeModeControllerProvider), ThemeMode.dark);
    expect(
      Theme.of(tester.element(find.byType(SettingsPage))).brightness,
      Brightness.dark,
    );
    await _tapVisible(tester, find.text('取消'));
    expect(find.byType(ThemeModeDialog), findsNothing);
    expect(host.preferences.getString('theme_mode'), 'dark');

    await _openThemeDialog(tester);
    expect(
      tester.widget<Semantics>(_option(ThemeMode.dark)).properties.selected,
      isTrue,
    );
    await _chooseTheme(tester, ThemeMode.system);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(ThemeModeDialog), findsNothing);
    expect(host.preferences.getString('theme_mode'), 'dark');
    expect(tester.takeException(), isNull);
  });

  testWidgets('明暗预览使用 AppTheme 的真实语义色，选项独立排列且间距至少 8dp', (tester) async {
    await _pumpSettings(tester, size: const Size(720, 1100));
    await _openThemeDialog(tester);
    Color swatchBackground(String name) {
      final finder = find.descendant(
        of: find.byType(ThemeModeDialog),
        matching: find.byKey(ValueKey('theme-swatch-$name')),
      );
      return tester
          .widget<ColoredBox>(
            find
                .descendant(of: finder, matching: find.byType(ColoredBox))
                .first,
          )
          .color;
    }

    final light = AppTheme.light();
    final dark = AppTheme.dark();
    expect(swatchBackground('light'), light.colorScheme.surface);
    expect(swatchBackground('dark'), dark.colorScheme.surface);
    expect(swatchBackground('light'), isNot(swatchBackground('dark')));
    expect(light.brightness, Brightness.light);
    expect(dark.brightness, Brightness.dark);
    expect(find.byType(MaterialApp), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(ThemeModeDialog),
        matching: find.byType(ListTile),
      ),
      findsNothing,
    );
    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      final previous = mode == ThemeMode.light
          ? ThemeMode.system
          : ThemeMode.light;
      expect(
        tester.getRect(_option(mode)).top -
            tester.getRect(_option(previous)).bottom,
        greaterThanOrEqualTo(8),
      );
    }
    for (final theme in [light, dark]) {
      expect(
        _contrast(theme.colorScheme.onSurface, theme.colorScheme.surface),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrast(
          theme.colorScheme.onSurfaceVariant,
          theme.colorScheme.surface,
        ),
        greaterThanOrEqualTo(4.5),
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('品牌和版本信息如实显示，服务商入口跳转现有路径', (tester) async {
    final host = await _pumpSettings(tester);
    expect(find.text('你的多模型 AI 对话助手'), findsNothing);
    expect(find.text('服务商与模型').hitTestable(), findsOneWidget);
    await _tapVisible(tester, find.text('服务商与模型'));
    expect(find.text('服务商配置目的页'), findsOneWidget);
    expect(
      GoRouterState.of(tester.element(find.text('服务商配置目的页'))).uri.path,
      '/settings/providers',
    );
    expect(host.router.canPop(), isTrue);

    host.router.pop();
    await tester.pumpAndSettle();
    await scrollSettingsTo(tester, find.text('关于相月'));
    expect(find.text('关于相月'), findsOneWidget);
    expect(find.text('1.0.0 预览版'), findsOneWidget);
    expect(find.textContaining('0.1.0'), findsNothing);
    await _tapVisible(tester, find.text('关于相月'));
    expect(find.text('1.0.0+1 · 开发预览版'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final scenario in [
    (size: const Size(320, 760), scale: 1.3, keyboard: 0.0),
    (size: const Size(360, 800), scale: 1.3, keyboard: 0.0),
    (size: const Size(320, 760), scale: 2.0, keyboard: 0.0),
    (size: const Size(360, 800), scale: 2.0, keyboard: 0.0),
    (size: const Size(800, 360), scale: 2.0, keyboard: 160.0),
  ]) {
    testWidgets('窄屏/键盘可滚动选择、应用和取消主题：$scenario', (tester) async {
      final host = await _pumpSettings(
        tester,
        size: scenario.size,
        scale: scenario.scale,
        keyboard: scenario.keyboard,
        initialMode: ThemeMode.light,
      );
      await _openThemeDialog(tester);
      await _chooseTheme(tester, ThemeMode.dark);
      expect(host.preferences.getString('theme_mode'), 'light');
      await _tapVisible(tester, find.byKey(const ValueKey('apply-theme')));
      expect(host.preferences.getString('theme_mode'), 'dark');
      expect(find.byType(ThemeModeDialog), findsNothing);
      expect(tester.takeException(), isNull);

      await _openThemeDialog(tester);
      await _chooseTheme(tester, ThemeMode.light);
      await _tapVisible(tester, find.text('取消'));
      expect(host.preferences.getString('theme_mode'), 'dark');
      expect(find.byType(ThemeModeDialog), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final dark in [false, true]) {
    final themeLabel = dark ? '深色（墨纸）' : '浅色（素绢）';

    testWidgets('个性化与记忆合并为单一入口并实时展示副标题与待确认徽章（$themeLabel · 320dp）', (
      tester,
    ) async {
      final host = await _pumpSettings(
        tester,
        size: const Size(320, 800),
        initialMode: dark ? ThemeMode.dark : ThemeMode.light,
        seed: (db, workspaces) async {
          await PersonalizationRepository(db).save(
            const GlobalPersonalizationSettings(
              dreaming: DreamingConfig(
                updateMode: MemoryUpdateMode.confirmBeforeUpdate,
              ),
            ),
          );
          final memoryRepo = MemoryRepository(db);
          await memoryRepo.add(
            content: '日常开发以 Flutter 为主',
            scopeType: MemoryScopeType.global,
          );
          await memoryRepo.add(
            content: '回复偏好先结论后展开',
            scopeType: MemoryScopeType.global,
          );
          await memoryRepo.add(
            content: '已停用记忆不计入活跃条数',
            scopeType: MemoryScopeType.global,
            enabled: false,
          );
          await MemoryConsolidationRepository(db).enqueueIfAbsent(
            MemoryConsolidationJob(
              id: 'job-pending-1',
              idempotencyKey: 'idem-pending-1',
              conversationId: 'conv-1',
              sourceVersionHash: 'hash-1',
              status: ConsolidationJobStatus.awaitingApproval,
              candidateOps: const [
                ConsolidationCandidateOp(
                  id: 'op-1',
                  kind: ConsolidationCandidateOpKind.create,
                  scopeType: MemoryScopeType.global,
                  content: '待确认偏好 1',
                ),
                ConsolidationCandidateOp(
                  id: 'op-2',
                  kind: ConsolidationCandidateOpKind.create,
                  scopeType: MemoryScopeType.global,
                  content: '待确认偏好 2',
                ),
              ],
              createdAt: DateTime(2026, 12, 18, 10),
            ),
          );
        },
      );

      final rowFinder = find.byKey(const ValueKey('settings-personalization'));
      await scrollSettingsTo(tester, rowFinder);
      expect(rowFinder, findsOneWidget);
      expect(find.text('个性化与记忆'), findsOneWidget);
      expect(find.text('长期记忆'), findsNothing);
      expect(find.text('整理记录'), findsNothing);
      expect(find.text('2 条记忆 · 更新前确认'), findsOneWidget);
      expect(find.text('待确认 2'), findsOneWidget);

      await tester.runAsync(() async {
        await PersonalizationRepository(
          host.db,
        ).update((current) => current.copyWith(personalizationEnabled: false));
      });
      await tester.pumpAndSettle();
      expect(find.text('已暂停 · 2 条记忆'), findsOneWidget);
      expect(find.text('待确认 2'), findsOneWidget);

      await _tapVisible(tester, rowFinder);
      expect(find.text('个性化与记忆目的页'), findsOneWidget);
      expect(
        GoRouterState.of(tester.element(find.text('个性化与记忆目的页'))).uri.path,
        '/settings/personalization',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('暂停个性化关闭时，界面状态感知、项目资料感知与设备环境感知开关均仍独立可切换（$themeLabel · 320dp）', (
      tester,
    ) async {
      late String projectId;
      final host = await _pumpSettings(
        tester,
        size: const Size(320, 800),
        initialMode: dark ? ThemeMode.dark : ThemeMode.light,
        seed: (db, workspaces) async {
          await PersonalizationRepository(db).save(
            const GlobalPersonalizationSettings(
              personalizationEnabled: false,
              uiPerceptionEnabled: true,
              projectContextEnabled: true,
              environmentContextEnabled: true,
            ),
          );
          final created = await ProjectRepository(
            db,
            workspaces,
          ).create('测试项目');
          projectId = created.id;
        },
      );

      // 1. 设置首页的「界面状态感知」开关在暂停个性化时可独立切换。
      final homeUiSwitch = find.byKey(
        const ValueKey('settings-ui-perception-switch'),
      );
      await scrollSettingsTo(tester, homeUiSwitch);
      expect(tester.widget<AppElasticSwitch>(homeUiSwitch).value, isTrue);
      expect(
        tester.widget<AppElasticSwitch>(homeUiSwitch).onChanged,
        isNotNull,
      );
      await _tapVisible(tester, homeUiSwitch);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<AppElasticSwitch>(homeUiSwitch).value, isFalse);
      late GlobalPersonalizationSettings afterHomeToggle;
      await tester.runAsync(() async {
        afterHomeToggle = await PersonalizationRepository(host.db).load();
      });
      expect(afterHomeToggle.personalizationEnabled, isFalse);
      expect(afterHomeToggle.uiPerceptionEnabled, isFalse);

      // 2. 扩展页（ExtensionsPage）的「界面状态感知」开关在暂停个性化时可独立切换。
      host.router.push('/settings/extensions');
      await tester.pumpAndSettle();
      expect(find.byType(ExtensionsPage), findsOneWidget);
      final extUiSwitch = find.byKey(
        const ValueKey('extensions-ui-perception-switch'),
      );
      await _scrollPageTo(tester, find.byType(ExtensionsPage), extUiSwitch);
      expect(tester.widget<AppElasticSwitch>(extUiSwitch).value, isFalse);
      expect(tester.widget<AppElasticSwitch>(extUiSwitch).onChanged, isNotNull);
      await _tapVisible(tester, extUiSwitch);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<AppElasticSwitch>(extUiSwitch).value, isTrue);
      expect(find.text('已开启 · 生成式界面交互状态'), findsOneWidget);
      late GlobalPersonalizationSettings afterExtToggle;
      await tester.runAsync(() async {
        afterExtToggle = await PersonalizationRepository(host.db).load();
      });
      expect(afterExtToggle.personalizationEnabled, isFalse);
      expect(afterExtToggle.uiPerceptionEnabled, isTrue);

      // 3. 项目页（ProjectPage）的「项目资料感知」开关在暂停个性化时可独立切换。
      host.router.push('/projects/$projectId');
      await tester.pumpAndSettle();
      expect(find.byType(ProjectPage), findsOneWidget);
      final projectSwitch = find.byKey(
        const ValueKey('project-context-perception-switch'),
      );
      await _scrollPageTo(tester, find.byType(ProjectPage), projectSwitch);
      expect(tester.widget<AppElasticSwitch>(projectSwitch).value, isTrue);
      expect(
        tester.widget<AppElasticSwitch>(projectSwitch).onChanged,
        isNotNull,
      );
      await _tapVisible(tester, projectSwitch);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<AppElasticSwitch>(projectSwitch).value, isFalse);
      expect(find.text('已关闭 · 对所有项目会话生效'), findsOneWidget);
      late GlobalPersonalizationSettings afterProjectToggle;
      await tester.runAsync(() async {
        afterProjectToggle = await PersonalizationRepository(host.db).load();
      });
      expect(afterProjectToggle.personalizationEnabled, isFalse);
      expect(afterProjectToggle.projectContextEnabled, isFalse);

      // 4. 环境设置页（WorkspacesPage）的「设备环境感知」开关在暂停个性化时可独立切换。
      host.router.push('/settings/workspaces');
      await tester.pumpAndSettle();
      expect(find.byType(WorkspacesPage), findsOneWidget);
      final envSwitch = find.byKey(
        const ValueKey('workspace-environment-context-switch'),
      );
      await _scrollPageTo(tester, find.byType(WorkspacesPage), envSwitch);
      expect(tester.widget<AppElasticSwitch>(envSwitch).value, isTrue);
      expect(tester.widget<AppElasticSwitch>(envSwitch).onChanged, isNotNull);
      await _tapVisible(tester, envSwitch);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<AppElasticSwitch>(envSwitch).value, isFalse);
      late GlobalPersonalizationSettings afterEnvToggle;
      await tester.runAsync(() async {
        afterEnvToggle = await PersonalizationRepository(host.db).load();
      });
      expect(afterEnvToggle.personalizationEnabled, isFalse);
      expect(afterEnvToggle.environmentContextEnabled, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('环境设置页时区只读状态行随受控时区记忆、暂停个性化与遗忘实时切换（$themeLabel · 320dp）', (
      tester,
    ) async {
      late MemoryEntry tzEntry;
      final host = await _pumpSettings(
        tester,
        size: const Size(320, 800),
        initialMode: dark ? ThemeMode.dark : ThemeMode.light,
        initialLocation: '/settings/workspaces',
        seed: (db, workspaces) async {
          await PersonalizationRepository(db).save(
            const GlobalPersonalizationSettings(
              personalizationEnabled: true,
              memoryEnabled: true,
              profileMigratedToMemory: true,
            ),
          );
        },
      );

      final tzRow = find.byKey(const ValueKey('workspace-timezone-status'));
      await _scrollPageTo(tester, find.byType(WorkspacesPage), tzRow);
      expect(tzRow, findsOneWidget);
      expect(find.text('跟随设备时区'), findsOneWidget);
      expect(find.text('档案覆盖'), findsNothing);

      // 1. 个人资料授权有效且存在受控时区记忆时，展示「个人常用时区覆盖：<值>」。
      await tester.runAsync(() async {
        tzEntry = await MemoryRepository(host.db).add(
          content: '常用时区：Asia/Tokyo',
          topic: 'timezone',
          scopeType: MemoryScopeType.global,
          legacyProfileField: 'timezone',
        );
      });
      await tester.pump();
      await tester.runAsync(() async {
        await PersonalizationRepository(host.db).update(
          (current) => current.copyWith(
            profileCompatEntryIds: {'timezone': tzEntry.id},
            profileMigratedToMemory: true,
          ),
        );
      });
      await tester.pumpAndSettle();
      expect(find.text('个人常用时区覆盖：Asia/Tokyo'), findsOneWidget);
      expect(find.text('档案覆盖'), findsOneWidget);
      expect(find.text('跟随设备时区'), findsNothing);

      // 2. 暂停个性化后立即恢复「跟随设备时区」。
      await tester.runAsync(() async {
        await PersonalizationRepository(
          host.db,
        ).update((current) => current.copyWith(personalizationEnabled: false));
      });
      await tester.pumpAndSettle();
      expect(find.text('跟随设备时区'), findsOneWidget);
      expect(find.text('档案覆盖'), findsNothing);
      expect(find.text('个人常用时区覆盖：Asia/Tokyo'), findsNothing);

      // 3. 恢复个性化后再遗忘该受控时区记忆，也应立即恢复「跟随设备时区」。
      await tester.runAsync(() async {
        await PersonalizationRepository(
          host.db,
        ).update((current) => current.copyWith(personalizationEnabled: true));
      });
      await tester.pumpAndSettle();
      expect(find.text('个人常用时区覆盖：Asia/Tokyo'), findsOneWidget);

      await tester.runAsync(() async {
        await MemoryRepository(host.db).delete(tzEntry.id, suppress: true);
      });
      await tester.pumpAndSettle();
      expect(find.text('跟随设备时区'), findsOneWidget);
      expect(find.text('档案覆盖'), findsNothing);
      expect(find.text('个人常用时区覆盖：Asia/Tokyo'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}

Finder _option(ThemeMode mode) =>
    find.byKey(ValueKey('theme-option-${mode.name}'));

Future<void> _openThemeDialog(WidgetTester tester) async {
  final context = tester.element(find.byType(SettingsPage));
  final current = ProviderScope.containerOf(context)
      .read(themeModeControllerProvider);
  unawaited(
    showAppDialog<void>(
      context: context,
      builder: (_) => ThemeModeDialog(initialMode: current),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _chooseTheme(WidgetTester tester, ThemeMode mode) async {
  await _tapVisible(
    tester,
    find.descendant(
      of: _option(mode),
      matching: find.text(themeModeLabel(mode)),
    ),
  );
  expect(tester.widget<Semantics>(_option(mode)).properties.selected, isTrue);
}

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  if (finder.hitTestable().evaluate().isNotEmpty) {
    await tester.tap(finder);
  } else {
    // 极矮视口（键盘 + 大字号 + 横屏）下元素可能高于视口，中心点永远
    // 不可见；ensureVisible 顶对齐后点击其可见顶部。
    final rect = tester.getRect(finder);
    await tester.tapAt(Offset(rect.center.dx, rect.top + 8));
  }
  await tester.pumpAndSettle();
}

double _contrast(Color foreground, Color background) {
  final a = foreground.computeLuminance();
  final b = background.computeLuminance();
  return (a > b ? a + 0.05 : b + 0.05) / (a > b ? b + 0.05 : a + 0.05);
}

Future<void> _scrollPageTo(
  WidgetTester tester,
  Finder pageFinder,
  Finder target,
) async {
  await tester.scrollUntilVisible(
    target,
    180,
    scrollable: find
        .descendant(of: pageFinder, matching: find.byType(Scrollable))
        .first,
  );
  await tester.pumpAndSettle();
}

Future<
  ({
    SharedPreferences preferences,
    ProviderContainer container,
    GoRouter router,
    AppDatabase db,
  })
>
_pumpSettings(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  double scale = 1,
  double keyboard = 0,
  ThemeMode initialMode = ThemeMode.system,
  String initialLocation = '/settings',
  Future<void> Function(AppDatabase db, WorkspaceRepository workspaces)? seed,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
  tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
  tester.view.padding = FakeViewPadding(
    top: 24,
    bottom: keyboard == 0 ? 24 : 0,
  );
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({'theme_mode': initialMode.name});
  final preferences = await SharedPreferences.getInstance();
  final tempDir = Directory.systemTemp.createTempSync('phase_settings_page');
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
  if (seed != null) {
    await tester.runAsync(() => seed(db, workspaces));
  }
  final router = GoRouter(
    initialLocation: initialLocation,
    routes: [
      GoRoute(
        path: '/settings',
        builder: (context, state) => const SettingsPage(),
      ),
      GoRoute(
        path: '/settings/appearance',
        builder: (context, state) => const SettingsAppearancePage(),
      ),
      GoRoute(
        path: '/settings/providers',
        builder: (context, state) =>
            const Scaffold(body: Center(child: Text('服务商配置目的页'))),
      ),
      GoRoute(
        path: '/settings/personalization',
        builder: (context, state) =>
            const Scaffold(body: Center(child: Text('个性化与记忆目的页'))),
      ),
      GoRoute(
        path: '/settings/extensions',
        builder: (context, state) => const ExtensionsPage(),
      ),
      GoRoute(
        path: '/settings/workspaces',
        builder: (context, state) => const WorkspacesPage(),
      ),
      GoRoute(
        path: '/projects/:id',
        builder: (context, state) =>
            ProjectPage(id: state.pathParameters['id']!),
      ),
    ],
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
        channelDriverProvider.overrideWith((ref) => FakeChannelDriver()),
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
      child: _SettingsTestApp(router: router, scale: scale),
    ),
  );
  await tester.pumpAndSettle();
  final container = ProviderScope.containerOf(
    tester.element(find.byType(MaterialApp)),
  );
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    router.dispose();
    await closeDatabaseInWidgetTest(tester, db);
  });
  return (
    preferences: preferences,
    container: container,
    router: router,
    db: db,
  );
}

class _SettingsTestApp extends ConsumerWidget {
  const _SettingsTestApp({required this.router, required this.scale});

  final GoRouter router;
  final double scale;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return MaterialApp.router(
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: ref.watch(themeModeControllerProvider),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      routerConfig: router,
    );
  }
}
