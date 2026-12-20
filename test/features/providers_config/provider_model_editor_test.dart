import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/widgets/app_dialog.dart';
import 'package:phase/core/widgets/app_dropdown.dart';
import 'package:phase/data/datasources/local/model_catalog_cache.dart';
import 'package:phase/data/models/model_catalog.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/reasoning_effort.dart';
import 'package:phase/features/providers_config/provider_model_dialog.dart';
import 'package:phase/features/providers_config/provider_model_editor.dart';
import 'package:phase/features/providers_config/provider_ui.dart';

import 'provider_test_harness.dart';

/// 编辑器的目录感知：命中 models.dev 显示目录值，未命中回退本地默认；
/// 目录值只进提示与校验基线，绝不回写用户输入。
void main() {
  late Directory cacheDir;

  setUp(() {
    cacheDir = Directory.systemTemp.createTempSync('phase_model_editor');
  });

  tearDown(() {
    if (cacheDir.existsSync()) cacheDir.deleteSync(recursive: true);
  });

  Future<void> pumpEditor(
    WidgetTester tester, {
    required List<ProfileModel> models,
    required void Function(ProfileModel) onModelChanged,
    String presetId = 'anthropic',
    ModelCatalog? catalog,
    ModelCatalog Function()? readCatalog,
    Future<ModelCatalog> Function()? loadCatalog,
    bool settle = true,
    Size size = const Size(420, 2400),
    double scale = 1,
    ThemeData? theme,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          modelCatalogCacheProvider.overrideWith(
            (ref) async => ModelCatalogCache(cacheDir),
          ),
          if (catalog != null || readCatalog != null || loadCatalog != null)
            modelCatalogProvider.overrideWith(
              (ref) async => loadCatalog != null
                  ? await loadCatalog()
                  : readCatalog?.call() ?? catalog!,
            ),
        ],
        child: MaterialApp(
          theme: theme ?? AppTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: Scaffold(
            body: CustomScrollView(
              slivers: [
                ProviderModelEditor(
                  presetId: presetId,
                  models: models,
                  enabled: true,
                  onAdd: () {},
                  onModelChanged: onModelChanged,
                  onRemove: (_) {},
                ),
              ],
            ),
          ),
        ),
      ),
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ProviderModelEditor)),
    );
    if (settle) {
      await pumpProviderUntil(
        tester,
        () => !container.read(modelCatalogProvider).isLoading,
      );
    }
  }

  Finder dialogDropdown(String label) => find.descendant(
    of: find.byType(AppDialog),
    matching: find.byWidgetPredicate(
      (widget) => widget is AppDropdown<String> && widget.label == label,
    ),
  );

  Finder customInput(String label) => find.descendant(
    of: find.byType(AppDialog),
    matching: find.byWidgetPredicate(
      (widget) =>
          widget is TextField && widget.decoration?.hintText == '输入自定义$label',
    ),
  );

  Future<void> openLimits(WidgetTester tester, String modelId) async {
    final pill = keyed('model-limits-$modelId');
    await tester.ensureVisible(pill);
    await tester.pump();
    await tester.tap(pill);
    await tester.pumpAndSettle();
    expect(find.byType(AppDialog), findsOneWidget);
  }

  Future<void> selectChoice(
    WidgetTester tester,
    String label,
    String optionText,
  ) async {
    final dropdown = dialogDropdown(label);
    await tester.ensureVisible(dropdown);
    await tester.pump();
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    final option = find.widgetWithText(MenuItemButton, optionText);
    await tester.ensureVisible(option);
    await tester.pump();
    await tester.tap(option);
    await tester.pumpAndSettle();
  }

  Future<void> enterCustom(
    WidgetTester tester,
    String label,
    String text, {
    bool selectCustomFirst = true,
  }) async {
    if (selectCustomFirst) {
      await selectChoice(tester, label, '自定义');
    }
    final input = customInput(label);
    await tester.ensureVisible(input);
    await tester.pump();
    await tester.enterText(input, text);
    await tester.pump();
  }

  Future<void> tapDialogButton(
    WidgetTester tester,
    String label, {
    bool settle = true,
  }) async {
    final button = find.descendant(
      of: find.byType(AppDialog),
      matching: find.text(label),
    );
    await tester.ensureVisible(button);
    await tester.pump();
    await tester.tap(button);
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
  }

  testWidgets('命中内置快照显示 models.dev 提示，未命中回退本地默认', (tester) async {
    await pumpEditor(
      tester,
      models: const [
        ProfileModel(id: 'claude-haiku-4-5'),
        ProfileModel(id: 'my-private-model'),
      ],
      onModelChanged: (_) {},
    );

    expect(find.text('200K 上下文'), findsOneWidget);
    expect(find.text('128K 上下文'), findsOneWidget);

    await openLimits(tester, 'claude-haiku-4-5');
    expect(find.text('自动 · 200,000'), findsOneWidget);
    expect(find.text('目录输出上限 64,000 token，用于上下文预留'), findsOneWidget);
    await tapDialogButton(tester, '取消');

    await openLimits(tester, 'my-private-model');
    expect(find.text('自动 · 128,000（本地默认）'), findsOneWidget);
    expect(find.textContaining('目录输出上限'), findsNothing);
    await tapDialogButton(tester, '取消');
  });

  testWidgets('校验按目录窗口判定边界，窗口足够时放行', (tester) async {
    const entry = ModelCatalogEntry(contextWindow: 8192, maxOutputTokens: 4096);
    final catalog = ModelCatalog(
      providers: {
        'anthropic': {'haiku-mini': entry},
      },
    );
    final changed = <ProfileModel>[];
    await pumpEditor(
      tester,
      models: const [ProfileModel(id: 'haiku-mini')],
      onModelChanged: changed.add,
      catalog: catalog,
    );

    await openLimits(tester, 'haiku-mini');
    expect(find.text('自动 · 8,192'), findsOneWidget);

    // 目录窗口 8192：输出上限 7168 只差 1024，不足 1024 → 报错且不落值。
    await enterCustom(tester, '输出上限', '7168');
    await tapDialogButton(tester, '保存');
    expect(find.text('上下文窗口须比输出预留多出 1,024 token 以上'), findsOneWidget);
    expect(changed, isEmpty);

    // 输出上限 1000：8192 > 2024 → 放行；窗口留空时按目录值参与校验。
    await enterCustom(tester, '输出上限', '1000', selectCustomFirst: false);
    await tapDialogButton(tester, '保存');
    expect(find.byType(AppDialog), findsNothing);
    expect(changed.single.maxOutputTokens, 1000);
    expect(changed.single.contextWindow, isNull);
  });

  testWidgets('目录值只作提示，绝不回写用户输入', (tester) async {
    const entry = ModelCatalogEntry(contextWindow: 8192, maxOutputTokens: 4096);
    final catalog = ModelCatalog(
      providers: {
        'anthropic': {'haiku-mini': entry},
      },
    );
    final changed = <ProfileModel>[];
    await pumpEditor(
      tester,
      models: const [ProfileModel(id: 'haiku-mini')],
      onModelChanged: changed.add,
      catalog: catalog,
    );

    await openLimits(tester, 'haiku-mini');
    await enterCustom(tester, '上下文窗口', '50000');
    expect(find.text('自动 · 协议默认'), findsOneWidget);
    expect(find.text('目录输出上限 4,096 token，用于上下文预留'), findsOneWidget);
    await tapDialogButton(tester, '保存');
    expect(changed.single.contextWindow, 50000);
    expect(changed.single.maxOutputTokens, isNull);
  });

  testWidgets('刷新目录只更新提示，不改变手填草稿或触发保存', (tester) async {
    var catalog = const ModelCatalog(
      providers: {
        'anthropic': {
          'm': ModelCatalogEntry(contextWindow: 200000, maxOutputTokens: 64000),
        },
      },
    );
    final changed = <ProfileModel>[];
    await pumpEditor(
      tester,
      models: const [ProfileModel(id: 'm')],
      readCatalog: () => catalog,
      onModelChanged: changed.add,
    );
    await openLimits(tester, 'm');
    await enterCustom(tester, '上下文窗口', '123456');
    expect(find.text('目录输出上限 64,000 token，用于上下文预留'), findsOneWidget);

    catalog = const ModelCatalog(
      providers: {
        'anthropic': {
          'm': ModelCatalogEntry(contextWindow: 300000, maxOutputTokens: 8192),
        },
      },
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ProviderModelEditor)),
    );
    container.invalidate(modelCatalogProvider);
    await tester.pumpAndSettle();
    expect(find.text('目录输出上限 8,192 token，用于上下文预留'), findsOneWidget);
    expect(
      tester.widget<TextField>(customInput('上下文窗口')).controller!.text,
      '123456',
    );
    expect(changed, isEmpty);
  });

  testWidgets('自定义服务商跨目录匹配同名模型，未收录模型回退本地默认', (tester) async {
    final changed = <ProfileModel>[];
    await pumpEditor(
      tester,
      presetId: 'custom',
      models: const [
        ProfileModel(id: 'claude-haiku-4-5'),
        ProfileModel(id: 'custom-unlisted'),
      ],
      catalog: const ModelCatalog(
        providers: {
          'anthropic': {
            'claude-haiku-4-5': ModelCatalogEntry(
              contextWindow: 200000,
              maxOutputTokens: 64000,
            ),
          },
        },
      ),
      onModelChanged: changed.add,
    );
    await openLimits(tester, 'claude-haiku-4-5');
    expect(find.text('自动 · 200,000'), findsOneWidget);
    expect(find.text('目录输出上限 64,000 token，用于上下文预留'), findsOneWidget);
    await enterCustom(tester, '输出上限', '64000');
    await tapDialogButton(tester, '保存');
    expect(changed.single.contextWindow, isNull);
    expect(changed.single.maxOutputTokens, 64000);

    await openLimits(tester, 'custom-unlisted');
    expect(find.text('自动 · 128,000（本地默认）'), findsOneWidget);
    expect(find.textContaining('目录输出上限'), findsNothing);
    await tapDialogButton(tester, '取消');
  });

  testWidgets('目录加载期间提交也等待真实目录校验，不用临时默认误放行', (tester) async {
    final gate = Completer<ModelCatalog>();
    final changed = <ProfileModel>[];
    await pumpEditor(
      tester,
      models: const [ProfileModel(id: 'm')],
      loadCatalog: () => gate.future,
      settle: false,
      onModelChanged: changed.add,
    );
    await openLimits(tester, 'm');
    await enterCustom(tester, '输出上限', '10000');
    await tapDialogButton(tester, '保存', settle: false);
    expect(changed, isEmpty);
    gate.complete(
      const ModelCatalog(
        providers: {
          'anthropic': {
            'm': ModelCatalogEntry(contextWindow: 8192, maxOutputTokens: 4096),
          },
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('上下文窗口须比输出预留多出 1,024 token 以上'), findsOneWidget);
    expect(changed, isEmpty);
    await enterCustom(tester, '输出上限', '1000', selectCustomFirst: false);
    await tapDialogButton(tester, '保存');
    expect(changed.single.maxOutputTokens, 1000);
  });

  for (final dark in [false, true]) {
    testWidgets('目录提示在 320dp / 2x 字号 ${dark ? '深色' : '浅色'} 下可编辑且无溢出', (
      tester,
    ) async {
      final changed = <ProfileModel>[];
      await pumpEditor(
        tester,
        models: const [ProfileModel(id: 'm')],
        size: const Size(320, 640),
        scale: 2,
        theme: dark ? AppTheme.dark() : AppTheme.light(),
        catalog: const ModelCatalog(
          providers: {
            'anthropic': {
              'm': ModelCatalogEntry(
                contextWindow: 200000,
                maxOutputTokens: 64000,
              ),
            },
          },
        ),
        onModelChanged: changed.add,
      );
      expect(tester.takeException(), isNull);
      await openLimits(tester, 'm');
      await selectChoice(tester, '输出上限', '8,192');
      await tapDialogButton(tester, '保存');
      expect(changed.last.maxOutputTokens, 8192);
      expect(changed.last.contextWindow, isNull);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      '音频与视频能力标签与添加弹窗在 320dp / 2x 字号 ${dark ? '深色' : '浅色'} 下可切换且无溢出',
      (tester) async {
        final changed = <ProfileModel>[];
        await pumpEditor(
          tester,
          models: const [
            ProfileModel(id: 'gemini-3-pro-preview-very-long-model-id'),
          ],
          size: const Size(320, 720),
          scale: 2,
          theme: dark ? AppTheme.dark() : AppTheme.light(),
          onModelChanged: changed.add,
        );

        final audioTag = keyed('audio-gemini-3-pro-preview-very-long-model-id');
        final videoTag = keyed('video-gemini-3-pro-preview-very-long-model-id');
        await tester.ensureVisible(audioTag);
        await tester.tap(audioTag);
        await tester.pump();
        expect(changed.last.supportsAudio, isTrue);

        await tester.ensureVisible(videoTag);
        await tester.tap(videoTag);
        await tester.pump();
        expect(changed.last.supportsVideo, isTrue);
        expect(tester.takeException(), isNull);

        ProfileModel? created;
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [
              modelCatalogProvider.overrideWith(
                (_) async => ModelCatalog.empty,
              ),
            ],
            child: MaterialApp(
              theme: dark ? AppTheme.dark() : AppTheme.light(),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: const TextScaler.linear(2)),
                child: child!,
              ),
              home: Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: FilledButton(
                      onPressed: () async {
                        created = await showAppDialog<ProfileModel>(
                          context: context,
                          builder: (_) =>
                              ProviderModelDialog(containsId: (_) => false),
                        );
                      },
                      child: const Text('open'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        await tester.enterText(keyed('new-model-id'), 'gemini-2.5-flash');
        final newAudio = keyed('new-model-audio');
        final newVideo = keyed('new-model-video');
        await tester.ensureVisible(newAudio);
        await tester.tap(newAudio);
        await tester.pump();
        await tester.ensureVisible(newVideo);
        await tester.tap(newVideo);
        await tester.pump();
        final confirm = keyed('confirm-add-model');
        await tester.ensureVisible(confirm);
        await tester.tap(confirm);
        await tester.pumpAndSettle();

        expect(created?.id, 'gemini-2.5-flash');
        expect(created?.supportsAudio, isTrue);
        expect(created?.supportsVideo, isTrue);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '推理开关与推理等级范围编辑（含目录默认、至少保留一档、恢复默认与长非连续范围）在 320dp / 2x 字号 ${dark ? '深色' : '浅色'} 下无溢出',
      (tester) async {
        const testCatalog = ModelCatalog(
          providers: {
            'openai': {
              'gpt-5': ModelCatalogEntry(
                reasoningEfforts: [
                  ReasoningEffort.low,
                  ReasoningEffort.medium,
                  ReasoningEffort.high,
                ],
              ),
              'gpt-5-mini': ModelCatalogEntry(
                reasoningEfforts: [
                  ReasoningEffort.low,
                  ReasoningEffort.medium,
                  ReasoningEffort.high,
                ],
              ),
            },
          },
        );
        var models = const [
          ProfileModel(
            id: 'gpt-5',
            supportsReasoning: true,
            reasoningEfforts: [
              ReasoningEffort.off,
              ReasoningEffort.low,
              ReasoningEffort.high,
              ReasoningEffort.xhigh,
              ReasoningEffort.max,
            ],
          ),
        ];
        await pumpEditor(
          tester,
          presetId: 'openai',
          catalog: testCatalog,
          models: models,
          size: const Size(320, 720),
          scale: 2,
          theme: dark ? AppTheme.dark() : AppTheme.light(),
          onModelChanged: (updated) => models = [updated],
        );

        // 非连续长摘要「关/低/高/超高/最高」在窄屏大字号下无溢出。
        expect(find.text('关/低/高/超高/最高'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // 打开推理等级范围弹窗：先恢复目录默认（低/中/高），再验证至少保留一档拦截。
        final rangeButton = keyed('model-reasoning-efforts-gpt-5');
        await tester.ensureVisible(rangeButton);
        await tester.tap(rangeButton);
        await tester.pumpAndSettle();

        await tester.ensureVisible(keyed('reset-reasoning-efforts'));
        await tester.tap(keyed('reset-reasoning-efforts'));
        await tester.pumpAndSettle();
        // 恢复默认后「恢复默认」按钮收起；取消低/中仅留高，再点高触发至少保留一档校验。
        expect(keyed('reset-reasoning-efforts'), findsNothing);
        for (final name in const ['low', 'medium']) {
          final chip = keyed('reasoning-effort-option-$name');
          await tester.ensureVisible(chip);
          await tester.tap(chip);
          await tester.pump();
        }
        final highChip = keyed('reasoning-effort-option-high');
        await tester.ensureVisible(highChip);
        await tester.tap(highChip);
        await tester.pump();
        expect(find.text('至少保留一个推理等级'), findsOneWidget);

        await tester.ensureVisible(keyed('confirm-reasoning-efforts'));
        await tester.tap(keyed('confirm-reasoning-efforts'));
        await tester.pumpAndSettle();
        expect(models.single.reasoningEfforts, const [ReasoningEffort.high]);

        // 关闭再开启推理能力开关。
        final reasoningTag = keyed('reasoning-gpt-5');
        await tester.ensureVisible(reasoningTag);
        await tester.tap(reasoningTag);
        await tester.pump();
        expect(models.single.supportsReasoning, isFalse);

        // 添加模型弹窗输入 gpt-5-mini 自动应用目录推理范围（低/中/高），未修改提交时存 null。
        ProfileModel? created;
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [
              modelCatalogProvider.overrideWith((_) async => testCatalog),
            ],
            child: MaterialApp(
              theme: dark ? AppTheme.dark() : AppTheme.light(),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: const TextScaler.linear(2)),
                child: child!,
              ),
              home: Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: FilledButton(
                      onPressed: () async {
                        created = await showAppDialog<ProfileModel>(
                          context: context,
                          builder: (_) => ProviderModelDialog(
                            presetId: 'openai',
                            containsId: (_) => false,
                          ),
                        );
                      },
                      child: const Text('open-gpt'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('open-gpt'));
        await tester.pumpAndSettle();
        await tester.enterText(keyed('new-model-id'), 'gpt-5-mini');
        await tester.pump();
        // 未自定义修改直接提交：应保持跟随目录默认（reasoningEfforts == null）。
        final confirm = keyed('confirm-add-model');
        await tester.ensureVisible(confirm);
        await tester.tap(confirm);
        await tester.pumpAndSettle();
        expect(created?.id, 'gpt-5-mini');
        expect(created?.reasoningEfforts, isNull);
        expect(
          created?.effectiveReasoningEfforts(
            catalogEfforts: testCatalog.lookupReasoningEfforts(
              'openai',
              'gpt-5-mini',
            ),
          ),
          const [
            ReasoningEffort.low,
            ReasoningEffort.medium,
            ReasoningEffort.high,
          ],
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('添加模型弹窗在${dark ? '深色' : '浅色'}主题下按目录实时匹配图片/音频/视频/推理并尊重手动切换', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 760);
      addTearDown(tester.view.reset);

      const modalitiesCatalog = ModelCatalog(
        providers: {
          'google': {
            'gemini-2.5-pro': ModelCatalogEntry(
              reasoningEfforts: [ReasoningEffort.low, ReasoningEffort.high],
              inputModalities: ModelInputModalities(
                image: true,
                audio: true,
                video: true,
              ),
            ),
          },
          'deepseek': {
            'deepseek-v4-pro': ModelCatalogEntry(
              reasoningEfforts: [],
              inputModalities: ModelInputModalities(
                image: false,
                audio: false,
                video: false,
              ),
            ),
          },
          'openai': {
            'gpt-6.3-astra': ModelCatalogEntry(
              reasoningEfforts: [ReasoningEffort.medium, ReasoningEffort.high],
              inputModalities: ModelInputModalities(
                image: true,
                audio: true,
                video: false,
              ),
            ),
          },
        },
      );

      ProfileModel? created;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            modelCatalogProvider.overrideWith((_) async => modalitiesCatalog),
          ],
          child: MaterialApp(
            theme: dark ? AppTheme.dark() : AppTheme.light(),
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: FilledButton(
                    onPressed: () async {
                      created = await showAppDialog<ProfileModel>(
                        context: context,
                        builder: (_) => ProviderModelDialog(
                          presetId: 'custom',
                          containsId: (_) => false,
                        ),
                      );
                    },
                    child: const Text('open-modalities'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('open-modalities'));
      await tester.pumpAndSettle();

      bool chipSelected(String key) =>
          tester.widget<CapabilityChip>(keyed(key)).selected;

      // 输入 gemini-2.5-pro：图片/音频/视频/推理全部自动亮起。
      await tester.enterText(keyed('new-model-id'), 'gemini-2.5-pro');
      await tester.pump();
      expect(chipSelected('new-model-reasoning'), isTrue);
      expect(chipSelected('new-model-images'), isTrue);
      expect(chipSelected('new-model-audio'), isTrue);
      expect(chipSelected('new-model-video'), isTrue);

      // 改为纯文本非推理模型 deepseek-v4-pro：四项未触碰开关全部自动同步关闭。
      await tester.enterText(keyed('new-model-id'), 'deepseek-v4-pro');
      await tester.pump();
      expect(chipSelected('new-model-reasoning'), isFalse);
      expect(chipSelected('new-model-images'), isFalse);
      expect(chipSelected('new-model-audio'), isFalse);
      expect(chipSelected('new-model-video'), isFalse);

      // 手动打开「视频」后，再改为 gpt-6.3-astra：
      // 图片/音频/推理跟随目录开启，但手动改过的「视频」保持开启不被覆盖。
      final videoChip = keyed('new-model-video');
      await tester.ensureVisible(videoChip);
      await tester.tap(videoChip);
      await tester.pump();
      expect(chipSelected('new-model-video'), isTrue);

      await tester.enterText(keyed('new-model-id'), 'gpt-6.3-astra');
      await tester.pump();
      expect(chipSelected('new-model-reasoning'), isTrue);
      expect(chipSelected('new-model-images'), isTrue);
      expect(chipSelected('new-model-audio'), isTrue);
      expect(chipSelected('new-model-video'), isTrue);

      final confirm = keyed('confirm-add-model');
      await tester.ensureVisible(confirm);
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(created?.id, 'gpt-6.3-astra');
      expect(created?.supportsReasoning, isTrue);
      expect(created?.supportsImages, isTrue);
      expect(created?.supportsAudio, isTrue);
      expect(created?.supportsVideo, isTrue);
      expect(tester.takeException(), isNull);
    });
  }
}
