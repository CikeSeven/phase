import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/core/theme/app_motion.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/theme/frosted_surface.dart';
import 'package:phase/core/theme/qiaoyue_colors.dart';
import 'package:phase/core/widgets/app_sheet.dart';
import 'package:phase/core/widgets/qiaoyue_motion.dart';
import 'package:phase/core/widgets/qiaoyue_primitives.dart';
import 'package:phase/data/datasources/local/model_catalog_cache.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/assistant.dart';
import 'package:phase/data/models/conversation_mode.dart';
import 'package:phase/data/models/model_catalog.dart';
import 'package:phase/data/models/model_selection.dart' as model;
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/reasoning_effort.dart';
import 'package:phase/data/repositories/provider_profile_repository.dart';
import 'package:phase/features/chat/chat_controller.dart';
import 'package:phase/features/chat/model_picker_sheet.dart';
import 'package:phase/features/chat/model_selection.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/memory_assistants.dart';

final _profiles = [
  ProviderProfile(
    id: 'daily',
    name: '日常',
    protocol: ApiProtocol.openaiCompletions,
    baseUrl: 'https://example.com/v1',
    models: const [
      ProfileModel(id: 'chat-basic'),
      ProfileModel(id: 'think-model', supportsReasoning: true),
    ],
    createdAt: DateTime(2026),
  ),
  ProviderProfile(
    id: 'workspace',
    name: '工作空间',
    protocol: ApiProtocol.openaiCompletions,
    baseUrl: 'https://example.com/v1',
    models: const [ProfileModel(id: 'think-model', supportsReasoning: true)],
    createdAt: DateTime(2026),
  ),
];

const _initialValues = <String, Object>{
  'last_profile_id': 'daily',
  'last_model': 'chat-basic',
  'last_reasoning_effort': 'low',
};

void main() {
  testWidgets('模型面板无确认按钮行，选中高亮并切换模型与推理后自动保存', (tester) async {
    final host = await _pumpHost(tester);
    await _openPicker(tester);
    expect(find.text('选择助手和模型'), findsOneWidget);
    final route = ModalRoute.of(tester.element(find.byType(ModelPickerSheet)))!;
    expect(route.transitionDuration, AppMotion.modelPickerOpen);
    expect(route.reverseTransitionDuration, AppMotion.sheetClose);
    expect(find.text('取消'), findsNothing);
    expect(find.text('确认选择'), findsNothing);
    expect(_confirm, findsNothing);
    expect(tester.widget<AppSheet>(find.byType(AppSheet)).subtitle, isNull);
    expect(
      find.byKey(const ValueKey(('provider-group', 'daily'))),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('model-picker-limits')), findsNothing);
    expect(find.text('上下文与输出上限'), findsNothing);
    expect(find.byKey(const ValueKey('model-picker-footer')), findsNothing);
    final selectedContainer = tester.widget<AnimatedContainer>(
      find.descendant(
        of: _option('daily', 'chat-basic'),
        matching: find.byType(AnimatedContainer),
      ),
    );
    final qy = tester.element(_option('daily', 'chat-basic')).qy;
    expect((selectedContainer.decoration! as BoxDecoration).color, qy.sel);
    expect(
      tester
          .widget<QiaoyueBounceCheck>(
            find.descendant(
              of: _option('daily', 'chat-basic'),
              matching: find.byType(QiaoyueBounceCheck),
            ),
          )
          .selected,
      isTrue,
    );
    for (final phrase in ['确认后用于对话', '确认前不会更改', '先选择一个模型']) {
      expect(find.textContaining(phrase), findsNothing);
    }
    final optionHeight = tester.getSize(_option('daily', 'think-model')).height;
    await _chooseModel(tester, 'daily', 'think-model');
    expect(find.byKey(const ValueKey('model-picker-footer')), findsOneWidget);
    expect(
      tester.getSize(_option('daily', 'think-model')).height,
      optionHeight,
    );
    await _setEffort(tester, ReasoningEffort.high);
    expect(host.preferences.getString('last_model'), 'think-model');
    expect(
      _storedEffort(host.preferences, 'daily', 'think-model'),
      ReasoningEffort.high,
    );
  });

  testWidgets('模型与推理立即保存且按模型独立绑定，切换模型自动恢复各自上次的推理等级', (tester) async {
    final host = await _pumpHost(tester);
    await _openPicker(tester);
    expect(
      tester
          .widget<Semantics>(_option('daily', 'chat-basic'))
          .properties
          .selected,
      isTrue,
    );
    expect(_effortSlider, findsNothing);

    await _chooseModel(tester, 'daily', 'think-model');
    expect(find.byKey(const ValueKey('model-picker-footer')), findsOneWidget);
    expect(find.byType(ModelPickerSheet), findsOneWidget);
    expect(host.preferences.getString('last_model'), 'think-model');
    // 初始 last_reasoning_effort=low 归属旧模型 daily/chat-basic，切到 daily/think-model 默认关。
    expect(_selectedEffort(tester), ReasoningEffort.off);
    await _setEffort(tester, ReasoningEffort.high);
    expect(
      _storedEffort(host.preferences, 'daily', 'think-model'),
      ReasoningEffort.high,
    );
    expect(
      host.container.read(modelSelectionProvider).value!.model,
      'think-model',
    );
    expect(
      host.container.read(modelSelectionProvider).value!.effort,
      ReasoningEffort.high,
    );

    await _tapVisible(tester, find.byTooltip('关闭'));
    expect(find.byType(ModelPickerSheet), findsNothing);
    expect(host.preferences.getString('last_model'), 'think-model');
    expect(
      _storedEffort(host.preferences, 'daily', 'think-model'),
      ReasoningEffort.high,
    );

    // 重开看到 daily/think-model 仍为 high；切到 workspace/think-model 自动切为关并可独立设置 medium。
    await _openPicker(tester);
    expect(_selectedEffort(tester), ReasoningEffort.high);
    await _chooseModel(tester, 'workspace', 'think-model');
    expect(_selectedEffort(tester), ReasoningEffort.off);
    await _setEffort(tester, ReasoningEffort.medium);
    expect(
      _storedEffort(host.preferences, 'workspace', 'think-model'),
      ReasoningEffort.medium,
    );
    // 切回 daily/think-model 自动恢复上次选择的 high；再切到 workspace/think-model 自动恢复 medium。
    await _chooseModel(tester, 'daily', 'think-model');
    expect(_selectedEffort(tester), ReasoningEffort.high);
    await _chooseModel(tester, 'workspace', 'think-model');
    expect(_selectedEffort(tester), ReasoningEffort.medium);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(ModelPickerSheet), findsNothing);
    expect(host.preferences.getString('last_profile_id'), 'workspace');
    expect(host.preferences.getString('last_model'), 'think-model');
    await _openPicker(tester);
    expect(
      tester
          .widget<Semantics>(_option('workspace', 'think-model'))
          .properties
          .selected,
      isTrue,
    );
    expect(_selectedEffort(tester), ReasoningEffort.medium);
    await _tapVisible(tester, find.byTooltip('关闭'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('推理等级与助手解耦：忽略历史助手残留等级，按目标模型独立记忆', (tester) async {
    final host = await _pumpHost(
      tester,
      assistants: [
        Assistant(
          id: 'custom-assistant',
          name: '指定模型',
          systemPrompt: '',
          defaultModelSelection: const model.ModelSelection(
            profileId: 'daily',
            modelId: 'think-model',
            // 模拟老版本助手残留字段：不再影响模型推理等级。
            reasoningEffort: ReasoningEffort.medium,
          ),
          createdAt: DateTime(2026),
        ),
      ],
    );
    await _openPicker(tester);
    final selected = host.container.read(modelSelectionProvider).value!;
    expect(selected.profile.id, 'daily');
    expect(selected.model, 'think-model');
    expect(selected.effort, ReasoningEffort.off);

    await _setEffort(tester, ReasoningEffort.low);
    expect(
      _storedEffort(host.preferences, 'daily', 'think-model'),
      ReasoningEffort.low,
    );

    await _chooseModel(tester, 'workspace', 'think-model');
    expect(_selectedEffort(tester), ReasoningEffort.off);
    await _setEffort(tester, ReasoningEffort.high);
    final updated = host.container.read(modelSelectionProvider).value!;
    expect(updated.profile.id, 'workspace');
    expect(updated.model, 'think-model');
    expect(updated.effort, ReasoningEffort.high);
    expect(host.preferences.getString('last_profile_id'), 'workspace');
    await _tapVisible(tester, find.byTooltip('关闭'));
    await _openPicker(tester);
    expect(_selectedEffort(tester), ReasoningEffort.high);
    await _chooseModel(tester, 'daily', 'think-model');
    expect(_selectedEffort(tester), ReasoningEffort.low);
    await _tapVisible(tester, find.byTooltip('关闭'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('面板内切换不同默认模型的助手自动同步对应模型及其推理等级，只调推理不锁死草稿模型', (tester) async {
    final host = await _pumpHost(
      tester,
      assistants: [
        Assistant(
          id: 'default-assistant',
          name: '相月',
          systemPrompt: '',
          createdAt: DateTime(2026),
        ),
        Assistant(
          id: 'think-assistant',
          name: '思考专家',
          systemPrompt: '',
          defaultModelSelection: const model.ModelSelection(
            profileId: 'workspace',
            modelId: 'think-model',
          ),
          createdAt: DateTime(2026, 2),
        ),
        Assistant(
          id: 'daily-assistant',
          name: '日常专家',
          systemPrompt: '',
          defaultModelSelection: const model.ModelSelection(
            profileId: 'daily',
            modelId: 'think-model',
          ),
          createdAt: DateTime(2026, 3),
        ),
      ],
    );
    final settings = host.container.read(settingsStorageProvider);
    await settings.writeModelReasoningEffort(
      profileId: 'workspace',
      model: 'think-model',
      effort: ReasoningEffort.medium,
    );
    await settings.writeModelReasoningEffort(
      profileId: 'daily',
      model: 'think-model',
      effort: ReasoningEffort.low,
    );
    host.container.invalidate(modelSelectionProvider);
    await tester.pumpAndSettle();

    await _openPicker(tester);
    expect(
      tester
          .widget<Semantics>(_option('daily', 'chat-basic'))
          .properties
          .selected,
      isTrue,
    );

    await _tapVisible(
      tester,
      find.descendant(
        of: find.byKey(const ValueKey('model-picker-assistant')),
        matching: find.text('思考专家'),
      ),
    );
    expect(_selectedEffort(tester), ReasoningEffort.medium);
    expect(
      tester
          .widget<Semantics>(_option('workspace', 'think-model'))
          .properties
          .selected,
      isTrue,
    );

    // 仅调整当前模型的推理等级，不应把新会话锁定为草稿覆盖模型。
    await _setEffort(tester, ReasoningEffort.high);
    final updated = await host.container.read(modelSelectionProvider.future);
    expect(updated!.profile.id, 'workspace');
    expect(updated.model, 'think-model');
    expect(updated.effort, ReasoningEffort.high);

    // 继续切换到「日常专家」，应切到 daily/think-model 并自动带出其上次的 low。
    await _tapVisible(
      tester,
      find.descendant(
        of: find.byKey(const ValueKey('model-picker-assistant')),
        matching: find.text('日常专家'),
      ),
    );
    expect(_selectedEffort(tester), ReasoningEffort.low);
    expect(
      tester
          .widget<Semantics>(_option('daily', 'think-model'))
          .properties
          .selected,
      isTrue,
    );

    // 切回「思考专家」，自动带回 workspace/think-model 的 high。
    await _tapVisible(
      tester,
      find.descendant(
        of: find.byKey(const ValueKey('model-picker-assistant')),
        matching: find.text('思考专家'),
      ),
    );
    expect(_selectedEffort(tester), ReasoningEffort.high);
    await _tapVisible(tester, find.byTooltip('关闭'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('推理等级统一为全部五个，不按模型收窄', (tester) async {
    final host = await _pumpHost(
      tester,
      profiles: [
        ProviderProfile(
          protocol: ApiProtocol.openaiCompletions,
          createdAt: DateTime(2026),
          id: 'daily',
          name: '日常',
          baseUrl: 'https://example.com/v1',
          models: [ProfileModel(id: 'thinker', supportsReasoning: true)],
        ),
      ],
      values: const {
        'last_profile_id': 'daily',
        'last_model': 'thinker',
        'last_reasoning_effort': 'high',
      },
    );

    // 旧版全局推理等级兼容迁移到该模型，不降级。
    expect(
      host.container.read(modelSelectionProvider).value!.effort,
      ReasoningEffort.high,
    );

    await _openPicker(tester);
    // 分段器统一提供 关+五个等级。
    expect(_selectedEffort(tester), ReasoningEffort.high);
    expect(tester.widget<Text>(_effortLabel).data, ReasoningEffort.high.label);
    final control = tester.widget<QiaoyueSegmentedControl<ReasoningEffort>>(
      _effortSlider,
    );
    expect(
      control.options.map((option) => option.value).toList(),
      ReasoningEffort.values,
    );

    await _setEffort(tester, ReasoningEffort.off);
    expect(_selectedEffort(tester), ReasoningEffort.off);
    expect(tester.widget<Text>(_effortLabel).data, ReasoningEffort.off.label);
    expect(
      _storedEffort(host.preferences, 'daily', 'thinker'),
      ReasoningEffort.off,
    );

    await _setEffort(tester, ReasoningEffort.max);
    expect(_selectedEffort(tester), ReasoningEffort.max);
    expect(tester.widget<Text>(_effortLabel).data, ReasoningEffort.max.label);
    expect(
      _storedEffort(host.preferences, 'daily', 'thinker'),
      ReasoningEffort.max,
    );
  });

  testWidgets('当前选中模型在列表中清晰展示且空间足够时不提前截断', (tester) async {
    await _pumpHost(
      tester,
      profiles: [
        ProviderProfile(
          protocol: ApiProtocol.openaiCompletions,
          createdAt: DateTime(2026),
          id: 'daily',
          name: '日常',
          baseUrl: 'https://example.com/v1',
          models: [ProfileModel(id: 'gpt-5-mini')],
        ),
      ],
      values: const {'last_profile_id': 'daily', 'last_model': 'gpt-5-mini'},
    );
    await _openPicker(tester);
    final idText = find.descendant(
      of: _option('daily', 'gpt-5-mini'),
      matching: find.text('gpt-5-mini'),
    );
    expect(idText, findsOneWidget);
    final paragraph = tester.renderObject<RenderParagraph>(idText);
    expect(paragraph.didExceedMaxLines, isFalse);
    expect(
      tester
          .widget<Semantics>(_option('daily', 'gpt-5-mini'))
          .properties
          .selected,
      isTrue,
    );
  });

  testWidgets('未勾选启用的模型不出现在选择列表，搜索也不返回', (tester) async {
    await _pumpHost(
      tester,
      profiles: [
        ProviderProfile(
          protocol: ApiProtocol.openaiCompletions,
          createdAt: DateTime(2026),
          id: 'daily',
          name: '日常',
          baseUrl: 'https://example.com/v1',
          models: [
            ProfileModel(id: 'enabled-model'),
            ProfileModel(id: 'disabled-model', enabled: false),
          ],
        ),
      ],
      values: const {'last_profile_id': 'daily', 'last_model': 'enabled-model'},
    );

    await _openPicker(tester);
    expect(_option('daily', 'enabled-model'), findsOneWidget);
    expect(_option('daily', 'disabled-model'), findsNothing);

    // 搜索也搜不到未启用的模型。
    await tester.enterText(_search, 'disabled');
    await tester.pumpAndSettle();
    expect(find.text('没有找到模型'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('默认模型被停用时，派生选择回退到第一个启用的模型', (tester) async {
    final host = await _pumpHost(
      tester,
      profiles: [
        ProviderProfile(
          protocol: ApiProtocol.openaiCompletions,
          createdAt: DateTime(2026),
          id: 'daily',
          name: '日常',
          baseUrl: 'https://example.com/v1',
          defaultModel: 'disabled-default',
          models: [
            ProfileModel(id: 'enabled-model'),
            ProfileModel(id: 'disabled-default', enabled: false),
          ],
        ),
      ],
      values: const {},
    );
    expect(
      host.container.read(modelSelectionProvider).value!.model,
      'enabled-model',
    );
  });

  testWidgets('多服务商在同一分组列表中惰性滚动，点选模型后才保存选择', (tester) async {
    final host = await _pumpHost(
      tester,
      profiles: [
        ProviderProfile(
          protocol: ApiProtocol.openaiCompletions,
          createdAt: DateTime(2026),
          id: 'daily',
          name: '日常',
          baseUrl: 'https://example.com/v1',
          defaultModel: 'daily-000',
          models: [
            for (var i = 0; i < 40; i++)
              ProfileModel(id: 'daily-${i.toString().padLeft(3, '0')}'),
          ],
        ),
        ProviderProfile(
          protocol: ApiProtocol.openaiCompletions,
          createdAt: DateTime(2026),
          id: 'workspace',
          name: '工作空间',
          baseUrl: 'https://example.com/v1',
          models: [ProfileModel(id: 'work-pro')],
        ),
      ],
      values: const {'last_profile_id': 'daily', 'last_model': 'daily-000'},
    );
    await _openPicker(tester);
    // 所有模型在同一个列表里，分组标题隔开；工作空间的模型默认在屏幕外。
    expect(_option('daily', 'daily-000'), findsOneWidget);
    expect(_option('workspace', 'work-pro').hitTestable(), findsNothing);

    await tester.scrollUntilVisible(
      _option('workspace', 'work-pro'),
      300,
      scrollable: _modelScrollable,
      maxScrolls: 30,
    );
    await tester.pumpAndSettle();
    // 滚动到工作空间分组但未点击，仍保留原模型。
    expect(
      find.byKey(const ValueKey(('provider-group', 'workspace'))),
      findsOneWidget,
    );
    expect(_option('workspace', 'work-pro').hitTestable(), findsOneWidget);
    expect(host.preferences.getString('last_model'), 'daily-000');

    // 直接点模型才保存选择。
    await _chooseModel(tester, 'workspace', 'work-pro');
    expect(host.preferences.getString('last_profile_id'), 'workspace');
    expect(host.preferences.getString('last_model'), 'work-pro');
    expect(tester.takeException(), isNull);
  });

  testWidgets('同名服务商与模型以 ID 区分，同面板切换推理并自动持久化', (tester) async {
    final host = await _pumpHost(
      tester,
      profiles: _profiles
          .map((profile) => profile.copyWith(name: '同名服务商'))
          .toList(),
    );
    await _openPicker(tester);
    await _chooseModel(tester, 'workspace', 'think-model');
    final selected = tester.widget<Semantics>(
      _option('workspace', 'think-model'),
    );
    expect(selected.properties.selected, isTrue);
    await _setEffort(tester, ReasoningEffort.high);
    expect(find.byType(ModelPickerSheet), findsOneWidget);
    expect(host.preferences.getString('last_profile_id'), 'workspace');
    expect(host.preferences.getString('last_model'), 'think-model');
    expect(
      _storedEffort(host.preferences, 'workspace', 'think-model'),
      ReasoningEffort.high,
    );
    final selection = await host.container.read(modelSelectionProvider.future);
    expect(selection!.profile.id, 'workspace');
    expect(selection.model, 'think-model');
    expect(selection.effort, ReasoningEffort.high);
    expect(tester.takeException(), isNull);
  });

  testWidgets('未设置推理时保留关的默认值，不支持推理的模型不显示控件且不覆盖其他模型记录', (tester) async {
    final host = await _pumpHost(
      tester,
      values: const {'last_profile_id': 'daily', 'last_model': 'chat-basic'},
    );
    await _openPicker(tester);
    await _chooseModel(tester, 'daily', 'think-model');
    expect(find.byKey(const ValueKey('model-picker-footer')), findsOneWidget);
    expect(_selectedEffort(tester), ReasoningEffort.off);
    await _setEffort(tester, ReasoningEffort.medium);
    await _chooseModel(tester, 'daily', 'chat-basic');
    expect(_effortSlider, findsNothing);
    expect(host.preferences.getString('last_model'), 'chat-basic');
    expect(
      _storedEffort(host.preferences, 'daily', 'think-model'),
      ReasoningEffort.medium,
    );
    expect(
      _storedEffort(host.preferences, 'daily', 'chat-basic'),
      ReasoningEffort.off,
    );
    await _chooseModel(tester, 'daily', 'think-model');
    expect(_selectedEffort(tester), ReasoningEffort.medium);
    expect(tester.takeException(), isNull);
  });

  testWidgets('候选为空时保留有效手动模型，推理设置仍可自动保存', (tester) async {
    const manualId = 'manual-reasoner-not-in-remote-list';
    final host = await _pumpHost(
      tester,
      profiles: [
        ProviderProfile(
          protocol: ApiProtocol.openaiCompletions,
          createdAt: DateTime(2026),
          id: 'manual',
          name: '手动配置',
          baseUrl: 'https://example.com/v1',
        ),
      ],
      values: const {
        'last_profile_id': 'manual',
        'last_model': manualId,
        'last_reasoning_effort': 'off',
      },
    );
    await _openPicker(tester);
    await _chooseModel(tester, 'manual', manualId);
    expect(
      find.descendant(
        of: _option('manual', manualId),
        matching: find.text('手动'),
      ),
      findsOneWidget,
    );
    expect(find.text('暂无模型'), findsNothing);
    expect(_selectedEffort(tester), ReasoningEffort.off);
    await _setEffort(tester, ReasoningEffort.medium);
    expect(host.preferences.getString('last_model'), manualId);
    expect(
      _storedEffort(host.preferences, 'manual', manualId),
      ReasoningEffort.medium,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('数百候选惰性构建，支持模型 ID、服务商名称和服务商 ID 搜索', (tester) async {
    final host = await _pumpHost(
      tester,
      profiles: [
        ProviderProfile(
          protocol: ApiProtocol.openaiCompletions,
          createdAt: DateTime(2026),
          id: 'many',
          name: '模型仓库',
          baseUrl: 'https://example.com/v1',
          models: List.generate(
            600,
            (index) =>
                ProfileModel(id: 'model-${index.toString().padLeft(3, '0')}'),
          ),
        ),
        ProviderProfile(
          protocol: ApiProtocol.openaiCompletions,
          createdAt: DateTime(2026),
          id: 'provider-research',
          name: '研究空间',
          baseUrl: 'https://example.com/v1',
          models: [ProfileModel(id: 'research-only')],
        ),
      ],
      values: const {},
    );
    await _openPicker(tester);
    expect(_option('many', 'model-599'), findsNothing);
    expect(_modelOptions.evaluate().length, inInclusiveRange(1, 19));

    await tester.enterText(_search, 'MODEL-599');
    await tester.pumpAndSettle();
    await _chooseModel(tester, 'many', 'model-599');
    expect(_option('many', 'model-001'), findsNothing);
    expect(host.preferences.getString('last_model'), 'model-599');

    await tester.enterText(_search, '研究空间');
    await tester.pumpAndSettle();
    expect(_option('provider-research', 'research-only'), findsOneWidget);
    expect(_option('many', 'model-599'), findsNothing);
    await tester.enterText(_search, 'provider-research');
    await tester.pumpAndSettle();
    expect(_option('provider-research', 'research-only'), findsOneWidget);

    await tester.enterText(_search, 'no-matching-model');
    await tester.pumpAndSettle();
    expect(find.text('没有找到模型'), findsOneWidget);
    await _tapVisible(tester, find.byTooltip('清除搜索'));
    await tester.scrollUntilVisible(
      _option('many', 'model-040'),
      400,
      scrollable: _modelScrollable,
      maxScrolls: 30,
    );
    await tester.pumpAndSettle();
    expect(_option('many', 'model-040'), findsOneWidget);
    expect(_modelOptions.evaluate().length, inInclusiveRange(1, 19));
    expect(host.preferences.getString('last_model'), 'model-599');
    expect(tester.takeException(), isNull);
  });

  testWidgets('键盘拉起触发面板紧凑分支切换时搜索框保持焦点可继续输入', (tester) async {
    await _pumpHost(tester);
    await _openPicker(tester);
    await tester.tap(_search);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<EditableText>(
            find.descendant(of: _search, matching: find.byType(EditableText)),
          )
          .focusNode
          .hasFocus,
      isTrue,
    );

    // 模拟英文键盘拉起：可用高度骤减，面板从固定列表切到紧凑滚动分支。
    tester.view.viewInsets = const FakeViewPadding(bottom: 480);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<EditableText>(
            find.descendant(of: _search, matching: find.byType(EditableText)),
          )
          .focusNode
          .hasFocus,
      isTrue,
    );
    await tester.enterText(_search, 'think');
    await tester.pumpAndSettle();
    expect(find.text('think'), findsOneWidget);
    expect(_option('daily', 'think-model'), findsOneWidget);

    // 键盘收回后面板切回固定分支，焦点与已输入内容仍保留。
    tester.view.viewInsets = const FakeViewPadding(bottom: 24);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<EditableText>(
            find.descendant(of: _search, matching: find.byType(EditableText)),
          )
          .focusNode
          .hasFocus,
      isTrue,
    );
    expect(find.text('think'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('无服务商时引导至真实配置路径', (tester) async {
    final host = await _pumpHost(tester, profiles: const [], values: const {});
    await _openPicker(tester);
    expect(find.text('暂无服务商'), findsOneWidget);
    expect(_confirm, findsNothing);
    await _tapVisible(tester, find.text('去配置服务商'));
    expect(find.text('服务商配置目的页'), findsOneWidget);
    expect(
      GoRouterState.of(tester.element(find.text('服务商配置目的页'))).uri.path,
      '/settings/providers',
    );
    expect(host.router.canPop(), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('单个服务商无模型时直接进入该服务商编辑页', (tester) async {
    final host = await _pumpHost(
      tester,
      profiles: [
        ProviderProfile(
          protocol: ApiProtocol.openaiCompletions,
          createdAt: DateTime(2026),
          id: 'empty-profile',
          name: '等待配置模型的服务商',
          baseUrl: 'https://example.com/v1',
        ),
      ],
      values: const {},
    );
    await _openPicker(tester);
    expect(_confirm, findsNothing);
    await _tapVisible(tester, find.text('配置模型'));
    expect(find.text('编辑服务商 empty-profile'), findsOneWidget);
    expect(
      GoRouterState.of(tester.element(find.text('编辑服务商 empty-profile')))
          .uri
          .path,
      '/settings/providers/empty-profile',
    );
    expect(host.router.canPop(), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('加载错误展示用户文案，点击重试重新读取本地列表', (tester) async {
    var attempts = 0;
    await _pumpHost(
      tester,
      profileStream: () {
        attempts++;
        return attempts == 1
            ? Stream.error(const NetworkFailure('internal diagnostic'))
            : Stream.value(_profiles);
      },
    );
    await _openPicker(tester);
    expect(find.text('无法加载模型'), findsOneWidget);
    expect(find.text('网络连接失败，请检查网络后重试'), findsOneWidget);
    expect(find.textContaining('internal diagnostic'), findsNothing);
    await _tapVisible(tester, find.text('重试'));
    expect(attempts, greaterThanOrEqualTo(2));
    expect(_option('daily', 'chat-basic'), findsOneWidget);
    expect(find.text('无法加载模型'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final failingPart in ['model', 'effort']) {
    testWidgets('$failingPart 持久化失败不关闭面板，重试完成两项保存', (tester) async {
      late _ControlledSettings storage;
      final host = await _pumpHost(
        tester,
        settings: (preferences) => storage = _ControlledSettings(preferences)
          ..failModel = failingPart == 'model'
          ..failEffort = failingPart == 'effort',
      );
      await _openPicker(tester);
      await _chooseModel(tester, 'workspace', 'think-model');
      await _setEffort(tester, ReasoningEffort.high);
      expect(find.byType(ModelPickerSheet), findsOneWidget);
      expect(find.text('未能完整保存选择，重试。'), findsOneWidget);
      expect(find.textContaining('private diagnostic'), findsNothing);
      expect(
        _storedEffort(host.preferences, 'workspace', 'think-model'),
        ReasoningEffort.off,
      );
      if (failingPart == 'model') {
        expect(host.preferences.getString('last_model'), 'chat-basic');
      }
      storage
        ..failModel = false
        ..failEffort = false;
      await _tapVisible(tester, find.text('重试'));
      expect(find.byType(ModelPickerSheet), findsOneWidget);
      expect(find.text('未能完整保存选择，重试。'), findsNothing);
      expect(host.preferences.getString('last_profile_id'), 'workspace');
      expect(host.preferences.getString('last_model'), 'think-model');
      expect(
        _storedEffort(host.preferences, 'workspace', 'think-model'),
        ReasoningEffort.high,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('自动保存不改变布局和控件外观，可连续选择并关闭后完成最后一次写入', (tester) async {
    final gate = Completer<void>();
    late _ControlledSettings storage;
    final host = await _pumpHost(
      tester,
      values: const {
        'last_profile_id': 'daily',
        'last_model': 'think-model',
        'last_reasoning_effort': 'low',
      },
      settings: (preferences) => storage = _ControlledSettings(preferences)
        ..modelGate = gate
        ..effortGate = gate,
    );
    await _openPicker(tester);
    final landmarks = [
      find.byTooltip('关闭'),
      _search,
      find.byKey(const ValueKey('model-list')),
      _effortSlider,
    ];
    final before = landmarks.map(tester.getRect).toList();
    await _setEffort(tester, ReasoningEffort.high);
    expect(landmarks.map(tester.getRect).toList(), before);
    expect(
      tester
          .widget<QiaoyueSegmentedControl<ReasoningEffort>>(_effortSlider)
          .onChanged,
      isNotNull,
    );
    expect(
      tester
          .widget<TextField>(
            find.descendant(of: _search, matching: find.byType(TextField)),
          )
          .enabled,
      isNot(false),
    );
    expect(find.text('保存中…'), findsNothing);
    expect(
      _storedEffort(host.preferences, 'daily', 'think-model'),
      ReasoningEffort.low,
    );
    expect(storage.effortWrites, 1);
    expect(storage.modelWrites, 0);

    await _chooseModel(tester, 'workspace', 'think-model');
    expect(_selectedEffort(tester), ReasoningEffort.off);
    await _setEffort(tester, ReasoningEffort.max);
    // 队列仍阻塞在首次推理写入：尚未开始第二项落盘，但 UI 已切换并可切回读取待提交的 high。
    expect(storage.modelWrites, 0);
    expect(_selectedEffort(tester), ReasoningEffort.max);
    expect(
      tester
          .widget<Semantics>(_option('workspace', 'think-model'))
          .properties
          .selected,
      isTrue,
    );
    expect(landmarks.map(tester.getRect).toList(), before);
    var resolved = false;
    final selection = host.container.read(modelSelectionProvider.future).then((
      value,
    ) {
      resolved = true;
      return value;
    });
    await _tapVisible(tester, find.byTooltip('关闭'));
    expect(find.byType(ModelPickerSheet), findsNothing);
    expect(resolved, isFalse);
    gate.complete();
    await tester.pumpAndSettle();
    expect(storage.modelWrites, 1);
    expect(storage.effortWrites, 2);
    expect(host.preferences.getString('last_profile_id'), 'workspace');
    expect(
      _storedEffort(host.preferences, 'daily', 'think-model'),
      ReasoningEffort.high,
    );
    expect(
      _storedEffort(host.preferences, 'workspace', 'think-model'),
      ReasoningEffort.max,
    );
    expect((await selection)!.effort, ReasoningEffort.max);
    await _openPicker(tester);
    expect(_selectedEffort(tester), ReasoningEffort.max);
    await _chooseModel(tester, 'daily', 'think-model');
    expect(_selectedEffort(tester), ReasoningEffort.high);
    expect(tester.takeException(), isNull);
  });

  testWidgets('较早写入失败后继续保存最新选择，不用过期错误覆盖当前界面', (tester) async {
    final gate = Completer<void>();
    late _ControlledSettings storage;
    final host = await _pumpHost(
      tester,
      settings: (preferences) => storage = _ControlledSettings(preferences)
        ..modelGate = gate
        ..failModelWrites = 1,
    );
    await _openPicker(tester);
    await _chooseModel(tester, 'daily', 'think-model');
    expect(find.byKey(const ValueKey('model-picker-footer')), findsOneWidget);
    await _chooseModel(tester, 'workspace', 'think-model');
    await _setEffort(tester, ReasoningEffort.high);
    gate.complete();
    await tester.pumpAndSettle();
    expect(storage.modelWrites, 2);
    expect(storage.effortWrites, 1);
    expect(find.textContaining('未能完整保存选择'), findsNothing);
    expect(host.preferences.getString('last_profile_id'), 'workspace');
    expect(
      _storedEffort(host.preferences, 'workspace', 'think-model'),
      ReasoningEffort.high,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('关闭面板后的保存失败仍显示安全错误提示', (tester) async {
    final gate = Completer<void>();
    await _pumpHost(
      tester,
      settings: (preferences) => _ControlledSettings(preferences)
        ..modelGate = gate
        ..failModel = true,
    );
    await _openPicker(tester);
    await _chooseModel(tester, 'daily', 'think-model');
    expect(find.byKey(const ValueKey('model-picker-footer')), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(ModelPickerSheet), findsNothing);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('未能完整保存选择，重试。'), findsOneWidget);
    expect(find.textContaining('private diagnostic'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('异步保存期间销毁应用，不使用失效的 WidgetRef 或导航上下文', (tester) async {
    final gate = Completer<void>();
    late _ControlledSettings storage;
    await _pumpHost(
      tester,
      settings: (preferences) =>
          storage = _ControlledSettings(preferences)..modelGate = gate,
    );
    await _openPicker(tester);
    await _chooseModel(tester, 'daily', 'think-model');
    expect(find.byKey(const ValueKey('model-picker-footer')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    gate.complete();
    await tester.pumpAndSettle();
    expect(storage.effortWrites, 0);
    expect(tester.takeException(), isNull);
  });

  for (final scenario in [
    (size: const Size(320, 760), scale: 1.3, keyboard: 0.0, dark: false),
    (size: const Size(360, 800), scale: 1.3, keyboard: 0.0, dark: true),
    (size: const Size(320, 760), scale: 2.0, keyboard: 0.0, dark: true),
    (size: const Size(360, 800), scale: 2.0, keyboard: 0.0, dark: false),
    (size: const Size(800, 360), scale: 2.0, keyboard: 160.0, dark: true),
  ]) {
    testWidgets('长 ID 窄屏/键盘可搜索并自动保存：$scenario', (tester) async {
      final longId = 'custom-thinker-${'very-long-model-id-' * 8}';
      final host = await _pumpHost(
        tester,
        size: scenario.size,
        scale: scenario.scale,
        keyboard: scenario.keyboard,
        dark: scenario.dark,
        profiles: [
          ProviderProfile(
            protocol: ApiProtocol.openaiCompletions,
            createdAt: DateTime(2026),
            id: 'long-provider-id-${'identifier-' * 8}',
            name: '需要完整区分的超长服务商名称与工作空间名称',
            baseUrl: 'https://example.com/v1',
            models: [
              const ProfileModel(id: 'chat-basic'),
              ProfileModel(id: longId, supportsReasoning: true),
            ],
          ),
        ],
        values: const {},
      );
      await _openPicker(tester);
      expect(tester.takeException(), isNull);
      final surface = find
          .descendant(
            of: find.byType(AppSheet),
            matching: find.byType(FrostedSurface),
          )
          .first;
      expect(
        tester.getRect(surface).bottom,
        lessThanOrEqualTo(scenario.size.height - scenario.keyboard + 0.01),
      );
      await tester.ensureVisible(_search);
      await tester.enterText(_search, 'custom-thinker');
      await tester.pumpAndSettle();
      final profileId = 'long-provider-id-${'identifier-' * 8}';
      await _chooseModel(tester, profileId, longId);
      final modelText = tester.widget<Text>(
        find.descendant(
          of: _option(profileId, longId),
          matching: find.text(longId),
        ),
      );
      expect(modelText.maxLines, 2);
      expect(modelText.overflow, TextOverflow.ellipsis);
      await _setEffort(tester, ReasoningEffort.high);
      expect(find.byType(ModelPickerSheet), findsOneWidget);
      expect(host.preferences.getString('last_model'), longId);
      expect(
        _storedEffort(host.preferences, profileId, longId),
        ReasoningEffort.high,
      );
      await _tapVisible(tester, find.byTooltip('关闭'));
      expect(find.byType(ModelPickerSheet), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final dark in [false, true]) {
    testWidgets('在助手和模型弹出面板内切换 Chat / Agent 对话模式（${dark ? '深色' : '浅色'}）', (
      tester,
    ) async {
      final host = await _pumpHost(tester, dark: dark);
      await _openPicker(tester);
      final modeSegment = find.byKey(
        const ValueKey('model-picker-conversation-mode'),
      );
      expect(modeSegment, findsOneWidget);
      expect(find.text('对话模式'), findsNothing);
      expect(find.text(ConversationMode.agent.description), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('model-picker-footer')),
          matching: modeSegment,
        ),
        findsNothing,
      );
      expect(
        tester
            .widget<QiaoyueSegmentedControl<ConversationMode>>(modeSegment)
            .value,
        ConversationMode.agent,
      );

      final chatOption = find.descendant(
        of: modeSegment,
        matching: find.text('Chat'),
      );
      await _tapVisible(tester, chatOption);
      expect(
        host.container.read(conversationModeProvider).value,
        ConversationMode.chat,
      );
      expect(
        tester
            .widget<QiaoyueSegmentedControl<ConversationMode>>(modeSegment)
            .value,
        ConversationMode.chat,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('对话模式运行中切换提示下次回复生效，保存失败给出安全提示', (tester) async {
    var shouldFail = false;
    await _pumpHost(
      tester,
      chatControllerOverride: () => _StubModeChatController(
        onSetMode: (mode) async {
          if (shouldFail) throw const OperationFailure('切换对话模式失败');
          return true;
        },
      ),
    );
    await _openPicker(tester);
    final modeSegment = find.byKey(
      const ValueKey('model-picker-conversation-mode'),
    );
    await _tapVisible(
      tester,
      find.descendant(of: modeSegment, matching: find.text('Chat')),
    );
    expect(find.text('已切换为 Chat，下次回复生效'), findsOneWidget);

    shouldFail = true;
    await _tapVisible(
      tester,
      find.descendant(of: modeSegment, matching: find.text('Chat')),
    );
    expect(find.text('切换对话模式失败'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final dark in [false, true]) {
    testWidgets('目录推理范围与自定义推理范围在分段器同步生效且 320dp 2x ${dark ? '深色' : '浅色'}无溢出', (
      tester,
    ) async {
      final gptProfiles = [
        ProviderProfile(
          id: 'openai',
          name: 'OpenAI',
          protocol: ApiProtocol.openaiResponses,
          baseUrl: 'https://api.openai.com/v1',
          presetId: 'openai',
          models: const [
            ProfileModel(id: 'gpt-5', supportsReasoning: true),
            ProfileModel(
              id: 'custom-range-model',
              supportsReasoning: true,
              reasoningEfforts: [
                ReasoningEffort.off,
                ReasoningEffort.medium,
                ReasoningEffort.high,
              ],
            ),
          ],
          createdAt: DateTime(2026),
        ),
      ];
      const catalog = ModelCatalog(
        providers: {
          'openai': {
            'gpt-5': ModelCatalogEntry(
              reasoningEfforts: [
                ReasoningEffort.low,
                ReasoningEffort.medium,
                ReasoningEffort.high,
              ],
            ),
          },
        },
      );
      final host = await _pumpHost(
        tester,
        profiles: gptProfiles,
        catalog: catalog,
        values: const {
          'last_profile_id': 'openai',
          'last_model': 'gpt-5',
          'last_reasoning_effort': 'off',
        },
        size: const Size(320, 720),
        scale: 2,
        dark: dark,
      );
      await _openPicker(tester);

      // 目录声明 GPT-5 仅支持 低/中/高，历史 off 自动落到 low。
      final gptControl = tester
          .widget<QiaoyueSegmentedControl<ReasoningEffort>>(_effortSlider);
      expect(gptControl.options.map((o) => o.value).toList(), const [
        ReasoningEffort.low,
        ReasoningEffort.medium,
        ReasoningEffort.high,
      ]);
      expect(gptControl.value, ReasoningEffort.low);
      expect(tester.widget<Text>(_effortLabel).data, ReasoningEffort.low.label);
      expect(
        host.container.read(modelSelectionProvider).value?.effort,
        ReasoningEffort.low,
      );

      await _setEffort(tester, ReasoningEffort.high);
      expect(
        _storedEffort(host.preferences, 'openai', 'gpt-5'),
        ReasoningEffort.high,
      );

      // 切到自定义 3 档模型，仅展示 关 / 中 / 高。
      await _chooseModel(tester, 'openai', 'custom-range-model');
      final customControl = tester
          .widget<QiaoyueSegmentedControl<ReasoningEffort>>(_effortSlider);
      expect(customControl.options.map((o) => o.value).toList(), const [
        ReasoningEffort.off,
        ReasoningEffort.medium,
        ReasoningEffort.high,
      ]);
      expect(customControl.value, ReasoningEffort.off);
      await _setEffort(tester, ReasoningEffort.high);
      expect(
        _storedEffort(host.preferences, 'openai', 'custom-range-model'),
        ReasoningEffort.high,
      );
      expect(tester.takeException(), isNull);
    });
  }
}

Finder get _search => find.byKey(const ValueKey('model-search'));
Finder get _modelOptions => find.descendant(
  of: find.byKey(const ValueKey('model-list')),
  matching: find.byType(InkWell),
);
Finder get _confirm => find.byKey(const ValueKey('confirm-model-selection'));
Finder get _modelScrollable => find
    .descendant(
      of: find.byKey(const ValueKey('model-list')),
      matching: find.byType(Scrollable),
    )
    .first;
Finder _option(String profileId, String modelId) =>
    find.byKey(ValueKey(('model-option', profileId, modelId)));
Finder get _effortSlider =>
    find.byKey(const ValueKey('reasoning-effort-slider'));
Finder get _effortLabel => find.byKey(const ValueKey('reasoning-effort-label'));

ReasoningEffort _selectedEffort(WidgetTester tester) => tester
    .widget<QiaoyueSegmentedControl<ReasoningEffort>>(_effortSlider)
    .value;

/// 点击推理分段器中的目标档位。
Future<void> _setEffort(WidgetTester tester, ReasoningEffort effort) async {
  final target = find.descendant(
    of: _effortSlider,
    matching: find.text(effort.label),
  );
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _openPicker(WidgetTester tester) async {
  await tester.tap(find.text('打开模型'));
  await tester.pumpAndSettle();
}

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  expect(finder.hitTestable(), findsOneWidget);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _chooseModel(
  WidgetTester tester,
  String profileId,
  String modelId,
) async {
  final option = _option(profileId, modelId);
  await tester.scrollUntilVisible(
    option,
    160,
    scrollable: _modelScrollable,
    maxScrolls: 30,
  );
  await tester.pumpAndSettle();
  await _tapVisible(
    tester,
    find.descendant(of: option, matching: find.text(modelId)),
  );
}

Future<
  ({
    SharedPreferences preferences,
    ProviderContainer container,
    GoRouter router,
  })
>
_pumpHost(
  WidgetTester tester, {
  List<ProviderProfile>? profiles,
  List<Assistant>? assistants,
  ModelCatalog catalog = ModelCatalog.empty,
  Map<String, Object> values = _initialValues,
  Stream<List<ProviderProfile>> Function()? profileStream,
  SettingsStorage Function(SharedPreferences)? settings,
  ChatController Function()? chatControllerOverride,
  Size size = const Size(390, 844),
  double scale = 1,
  double keyboard = 0,
  bool dark = false,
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
  SharedPreferences.setMockInitialValues(values);
  final preferences = await SharedPreferences.getInstance();
  final storage = settings?.call(preferences);
  final router = GoRouter(
    routes: [
      GoRoute(path: '/', builder: (context, state) => const _PickerHost()),
      GoRoute(
        path: '/settings/providers',
        builder: (context, state) =>
            const Scaffold(body: Center(child: Text('服务商配置目的页'))),
        routes: [
          GoRoute(
            path: ':id',
            builder: (context, state) => Scaffold(
              body: Center(child: Text('编辑服务商 ${state.pathParameters['id']}')),
            ),
          ),
        ],
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWith((ref) => preferences),
        modelCatalogProvider.overrideWith((ref) async => catalog),
        assistantRepositoryProvider.overrideWith(
          (ref) => MemoryAssistants(assistants),
        ),
        providerProfilesProvider.overrideWith(
          (ref) => profileStream?.call() ?? Stream.value(profiles ?? _profiles),
        ),
        if (storage != null)
          settingsStorageProvider.overrideWith((ref) => storage),
        if (chatControllerOverride != null)
          chatControllerProvider.overrideWith(chatControllerOverride),
      ],
      child: MaterialApp.router(
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        routerConfig: router,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (
    preferences: preferences,
    container: ProviderScope.containerOf(
      tester.element(find.byType(_PickerHost)),
    ),
    router: router,
  );
}

class _PickerHost extends ConsumerWidget {
  const _PickerHost();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(modelSelectionProvider);
    return Scaffold(
      body: Center(
        child: FilledButton(
          onPressed: () => showModelPickerSheet(context),
          child: const Text('打开模型'),
        ),
      ),
    );
  }
}

class _StubModeChatController extends ChatController {
  _StubModeChatController({required this.onSetMode});

  final Future<bool> Function(ConversationMode mode) onSetMode;

  @override
  Future<bool> setConversationMode(ConversationMode mode) => onSetMode(mode);
}

ReasoningEffort _storedEffort(
  SharedPreferences preferences,
  String profileId,
  String modelId,
) =>
    SettingsStorage(preferences)
        .readModelReasoningEffort(profileId: profileId, model: modelId);

class _ControlledSettings extends SettingsStorage {
  _ControlledSettings(super.preferences);

  bool failModel = false;
  bool failEffort = false;
  int effortWrites = 0;
  int modelWrites = 0;
  int failModelWrites = 0;
  Completer<void>? modelGate;
  Completer<void>? effortGate;

  @override
  Future<void> writeLastModelSelection({
    required String profileId,
    required String model,
  }) async {
    modelWrites++;
    await modelGate?.future;
    if (failModelWrites > 0) {
      failModelWrites--;
      throw StateError('private diagnostic');
    }
    if (failModel) throw StateError('private diagnostic');
    await super.writeLastModelSelection(profileId: profileId, model: model);
  }

  @override
  Future<void> writeModelReasoningEffort({
    required String profileId,
    required String model,
    required ReasoningEffort effort,
  }) async {
    effortWrites++;
    await effortGate?.future;
    if (failEffort) throw StateError('private diagnostic');
    await super.writeModelReasoningEffort(
      profileId: profileId,
      model: model,
      effort: effort,
    );
  }
}
