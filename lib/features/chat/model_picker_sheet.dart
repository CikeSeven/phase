import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_choice_chip.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/app_option_sheet.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_motion.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/assistant.dart';
import '../../../data/models/conversation_mode.dart';
import '../../../data/models/model_selection.dart' as model;
import '../../../data/models/profile_model.dart';
import '../../../data/models/provider_profile.dart';
import '../../../data/models/reasoning_effort.dart';
import '../../../data/repositories/provider_profile_repository.dart';
import '../assistants/assistant_picker_sheet.dart';
import '../providers_config/model_budget_dialog.dart';
import '../providers_config/provider_logo.dart';
import 'chat_controller.dart';
import 'model_selection.dart';
import '../../core/widgets/icons/icons.dart';

/// 打开巧月「选择助手和模型」底板；切换后自动保存。
Future<void> showModelPickerSheet(BuildContext context) async {
  final dismissed = Completer<void>();
  final openAssistantPicker = await showAppOptionSheet<bool>(
    context: context,
    openDuration: AppMotion.modelPickerOpen,
    backgroundColor: Colors.transparent,
    builder: (context) {
      final route = ModalRoute.of(context);
      if (route == null) {
        if (!dismissed.isCompleted) dismissed.complete();
      } else {
        unawaited(
          route.completed.then((_) {
            if (!dismissed.isCompleted) dismissed.complete();
          }),
        );
      }
      return const ModelPickerSheet();
    },
  );
  if (openAssistantPicker == true && context.mounted) {
    await dismissed.future;
    if (!context.mounted) return;
    await showAssistantPickerSheet(context);
  }
}

/// 巧月「选择助手和模型」底板：横向助手选择片、搜索框、服务商分组模型行、底部对话模式 / 上下文上限 / 推理等级。
class ModelPickerSheet extends ConsumerStatefulWidget {
  const ModelPickerSheet({super.key});

  @override
  ConsumerState<ModelPickerSheet> createState() => _ModelPickerSheetState();
}

class _ModelPickerSheetState extends ConsumerState<ModelPickerSheet> {
  final _searchController = TextEditingController();
  final _searchFieldKey = GlobalKey();
  final _listController = ScrollController();

  ChatModelSelection? _initialSelection;
  String? _selectedProfileId;
  String? _selectedModel;
  ReasoningEffort _selectedEffort = ReasoningEffort.off;
  String _query = '';
  String? _saveError;
  bool _initialized = false;
  bool _editingLimits = false;
  bool _savingMode = false;
  int _saveRevision = 0;

  @override
  void initState() {
    super.initState();
    ref.listenManual(modelSelectionProvider, (_, next) {
      if (!mounted ||
          _initialized ||
          next.isLoading ||
          next.hasError ||
          !next.hasValue) {
        return;
      }
      final selection = next.value;
      setState(() {
        _initialized = true;
        _initialSelection = selection;
        _selectedProfileId = selection?.profile.id;
        _selectedModel = selection?.model;
        _selectedEffort = selection?.effort ?? ReasoningEffort.off;
      });
    }, fireImmediately: true);
  }

  @override
  void dispose() {
    _searchController.dispose();
    _listController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final profiles = ref.watch(providerProfilesProvider);
    final selection = _initialized ? null : ref.watch(modelSelectionProvider);
    final active = ref.watch(activeConversationProvider);
    final assistants =
        ref.watch(assistantsProvider).value ?? const <Assistant>[];
    final currentAssistant = ref.watch(currentAssistantProvider(active));
    final conversationMode = ref.watch(conversationModeProvider).value;
    final hasProfiles = profiles.value?.isNotEmpty ?? false;
    final entries = _entriesFor(profiles.value ?? const []);
    final selected = _selectedEntry(entries);

    return AppSheet(
      title: '选择助手和模型',
      contentPadding: EdgeInsets.zero,
      footer:
          _initialized &&
              !profiles.hasError &&
              hasProfiles &&
              (selected != null ||
                  _saveError != null ||
                  conversationMode != null)
          ? _buildFooter(selected, conversationMode)
          : null,
      footerMaxHeightFactor: 0.45,
      child: profiles.when(
        data: (profiles) {
          if (profiles.isEmpty) {
            return AppEmptyState(
              icon: QiaoyueIcons.cloud,
              title: '暂无服务商',
              message: '添加服务商并启用模型后即可在此切换',
              action: FilledButton.icon(
                style: AppControlStyle.inkPrimary(context, compact: true),
                onPressed: () => _openConfiguration(),
                icon: const QiaoyueIcon(QiaoyueIcons.add, size: 17),
                label: const Text('去配置服务商'),
              ),
            );
          }
          if (!_initialized) {
            if (selection?.error case final error?) {
              return _buildLoadError(error);
            }
            return _loading();
          }
          return _buildModels(entries, assistants, currentAssistant);
        },
        loading: _loading,
        error: (error, _) => _buildLoadError(error),
      ),
    );
  }

  List<_PickerEntry> _entriesFor(List<ProviderProfile> profiles) {
    final entries = <_PickerEntry>[];
    for (final profile in profiles) {
      final models = <String, ProfileModel>{};
      for (final model in profile.enabledModels) {
        if (model.enabled) models.putIfAbsent(model.id, () => model);
      }
      final initial = _initialSelection;
      String? manualModel;
      if (initial != null &&
          initial.profile.id == profile.id &&
          !models.containsKey(initial.model)) {
        manualModel = initial.model;
        models[initial.model] =
            profile.models
                .where((model) => model.id == initial.model)
                .firstOrNull ??
            ProfileModel(
              id: initial.model,
              supportsReasoning: initial.supportsReasoning,
              supportsImages: initial.supportsImages,
              supportsTools: initial.supportsTools,
            );
      }
      if (models.isEmpty) {
        entries.add((profile: profile, model: null, manual: false));
      } else {
        for (final model in models.values) {
          entries.add((
            profile: profile,
            model: model,
            manual: model.id == manualModel,
          ));
        }
      }
    }
    return entries;
  }

  _PickerEntry? _selectedEntry(List<_PickerEntry> entries) {
    for (final entry in entries) {
      if (entry.model != null &&
          entry.profile.id == _selectedProfileId &&
          entry.model!.id == _selectedModel) {
        return entry;
      }
    }
    return null;
  }

  Widget _buildModels(
    List<_PickerEntry> entries,
    List<Assistant> assistants,
    Assistant? currentAssistant,
  ) {
    final qy = context.qy;
    final query = _query.trim().toLowerCase();
    final searching = query.isNotEmpty;
    final groups = <String, List<_PickerEntry>>{};
    for (final entry in entries) {
      if (!searching ||
          (entry.model != null &&
              _entryMatches(entry.profile, entry.model, query))) {
        groups.putIfAbsent(entry.profile.id, () => []).add(entry);
      }
    }
    final visibleProfiles = [
      for (final group in groups.values) group.first.profile,
    ];

    final items = <Object>[];
    for (final profile in visibleProfiles) {
      items.add(profile);
      items.addAll(groups[profile.id]!);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (assistants.isNotEmpty)
          SizedBox(
            height: 44,
            child: ListView.separated(
              key: const ValueKey('model-picker-assistant'),
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.l),
              itemCount: assistants.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final assistant = assistants[index];
                final isSelected = assistant.id == currentAssistant?.id;
                return Center(
                  child: AppChoiceChip(
                    label: assistant.name,
                    selected: isSelected,
                    onSelected: (_) => _selectAssistant(assistant),
                  ),
                );
              },
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(AppSpacing.l, 8, AppSpacing.l, 10),
          child: KeyedSubtree(
            key: const ValueKey('model-search'),
            child: QiaoyueSearchBar(
              key: _searchFieldKey,
              controller: _searchController,
              hintText: '搜索模型或服务商',
              onChanged: (value) => setState(() => _query = value),
            ),
          ),
        ),
        Expanded(
          child: items.isEmpty
              ? AppEmptyState(
                  icon: QiaoyueIcons.searchX,
                  title: '没有找到模型',
                  message: '尝试更换关键词或清除搜索条件',
                  action: OutlinedButton(
                    style: AppControlStyle.secondaryOutlined(
                      context,
                      compact: true,
                    ),
                    onPressed: _clearSearch,
                    child: const Text('清除搜索'),
                  ),
                )
              : ListView.builder(
                  key: const ValueKey('model-list'),
                  controller: _listController,
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.l,
                    0,
                    AppSpacing.l,
                    AppSpacing.l,
                  ),
                  itemCount: items.length,
                  itemBuilder: (context, index) {
                    final item = items[index];
                    final delay = index < AppMotion.listStaggerMax
                        ? Duration(milliseconds: 40 + index * 24)
                        : Duration.zero;
                    if (item is ProviderProfile) {
                      return QiaoyueReveal(
                        key: ValueKey(('provider-group', item.id)),
                        kind: QiaoyueRevealKind.up,
                        delay: delay,
                        animate: !searching && index < AppMotion.listStaggerMax,
                        child: _buildProviderHeading(item, qy),
                      );
                    }
                    final entry = item as _PickerEntry;
                    return QiaoyueReveal(
                      key: ValueKey((entry.profile.id, entry.model?.id)),
                      kind: QiaoyueRevealKind.up,
                      delay: delay,
                      animate: !searching && index < AppMotion.listStaggerMax,
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: entry.model == null
                            ? _buildUnconfiguredProfile(entry.profile)
                            : _buildModelOption(entry),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Future<void> _selectAssistant(Assistant assistant) async {
    try {
      await ref
          .read(chatControllerProvider.notifier)
          .selectAssistant(assistant.id);
    } on Failure catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: Text(error.userMessage)));
    }
  }

  Widget _buildProviderHeading(ProviderProfile profile, QiaoyueColors qy) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 12, 2, 6),
      child: Semantics(
        header: true,
        child: Row(
          children: [
            ProviderLogo(presetId: profile.presetId, size: 20, logoSize: 13),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                profile.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 18 / 12.5,
                  fontWeight: FontWeight.w600,
                  color: qy.ink2,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildModelOption(_PickerEntry entry) {
    final qy = context.qy;
    final m = entry.model!;
    final selected =
        entry.profile.id == _selectedProfileId && m.id == _selectedModel;
    final tags = <String>[
      if (m.supportsTools) '工具',
      if (m.supportsReasoning) '推理',
      if (m.supportsImages) '图片',
      if (entry.manual) '手动',
    ];

    final reduced = AppMotion.reduce(context);
    return Semantics(
      key: ValueKey(('model-option', entry.profile.id, m.id)),
      selected: selected,
      button: true,
      label: entry.profile.name,
      child: AnimatedContainer(
        duration: reduced ? Duration.zero : AppMotion.colorTransition,
        curve: Curves.easeOut,
        decoration: BoxDecoration(
          color: selected ? qy.sel : Colors.transparent,
          borderRadius: AppRadius.controlAll,
        ),
        clipBehavior: Clip.antiAlias,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: () => _choose(entry),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 56),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 9,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            m.id,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14.5,
                              height: 20 / 14.5,
                              fontWeight: selected
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                              color: qy.ink,
                            ),
                          ),
                          if (tags.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              children: [
                                for (final tag in tags)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 1.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: qy.tag,
                                      borderRadius: AppRadius.tagAll,
                                    ),
                                    child: Text(
                                      tag,
                                      style: TextStyle(
                                        fontSize: 11,
                                        height: 15 / 11,
                                        color: qy.ink3,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    QiaoyueBounceCheck(
                      selected: selected,
                      color: qy.accent,
                      size: 18,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildUnconfiguredProfile(ProviderProfile profile) {
    final qy = context.qy;
    return Padding(
      key: ValueKey(('empty-profile', profile.id)),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: Row(
        children: [
          Text('暂无已启用模型', style: TextStyle(fontSize: 13, color: qy.ink2)),
          const Spacer(),
          TextButton(
            onPressed: () => _openConfiguration(profile.id),
            style: TextButton.styleFrom(foregroundColor: qy.accent),
            child: const Text('配置模型'),
          ),
        ],
      ),
    );
  }

  Widget _buildFooter(
    _PickerEntry? selected,
    ConversationMode? conversationMode,
  ) {
    final qy = context.qy;
    final m = selected?.model;
    return Column(
      key: const ValueKey('model-picker-footer'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (conversationMode != null) ...[
          Row(
            children: [
              Text(
                '对话模式',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: qy.ink2,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  conversationMode.description,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: TextStyle(fontSize: 12, color: qy.ink3),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          QiaoyueSegmentedControl<ConversationMode>(
            key: const ValueKey('model-picker-conversation-mode'),
            height: 40,
            value: conversationMode,
            options: [
              for (final mode in ConversationMode.values)
                (value: mode, label: mode.label),
            ],
            onChanged: _savingMode ? null : _selectConversationMode,
          ),
          if (selected != null && m != null) const SizedBox(height: 8),
        ],
        if (selected != null && m != null)
          InkWell(
            key: const ValueKey('model-picker-limits'),
            borderRadius: AppRadius.innerAll,
            onTap: () => _editLimits(selected.profile, m),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  QiaoyueIcon(
                    QiaoyueIcons.modelParams,
                    size: 16,
                    color: qy.ink2,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '上下文与输出上限',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w500,
                            color: qy.ink,
                          ),
                        ),
                        Text(
                          _modelLimitsSummary(m),
                          style: TextStyle(
                            fontSize: 12,
                            color: qy.ink2,
                            fontFeatures: QiaoyueTypography.tabularFeatures,
                          ),
                        ),
                      ],
                    ),
                  ),
                  QiaoyueIcon(
                    QiaoyueIcons.chevronRight,
                    size: 16,
                    color: qy.ink2,
                  ),
                ],
              ),
            ),
          ),
        if (m?.supportsReasoning == true) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              Text(
                '推理等级',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: qy.ink2,
                ),
              ),
              const Spacer(),
              Text(
                _selectedEffort.label,
                key: const ValueKey('reasoning-effort-label'),
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: qy.accent,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          QiaoyueSegmentedControl<ReasoningEffort>(
            key: const ValueKey('reasoning-effort-slider'),
            height: 40,
            value: _selectedEffort,
            options: [
              for (final effort in ReasoningEffort.values)
                (value: effort, label: effort.label),
            ],
            onChanged: (effort) {
              setState(() {
                _selectedEffort = effort;
                _saveError = null;
              });
              _autoSaveSelection();
            },
          ),
        ],
        if (_saveError != null) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  _saveError!,
                  style: TextStyle(fontSize: 12.5, color: qy.err),
                ),
              ),
              TextButton(
                onPressed: _autoSaveSelection,
                child: const Text('重试'),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Future<void> _selectConversationMode(ConversationMode mode) async {
    if (_savingMode) return;
    final current = ref.read(conversationModeProvider).value;
    if (current == mode) return;
    setState(() => _savingMode = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final runningNow = await ref
          .read(chatControllerProvider.notifier)
          .setConversationMode(mode);
      if (runningNow && messenger.mounted) {
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(
            buildAppSnackBar(content: Text('已切换为 ${mode.label}，下次回复生效')),
          );
      }
    } catch (error) {
      if (messenger.mounted) {
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(
            buildAppSnackBar(
              content: Text(
                error is Failure ? error.userMessage : '切换对话模式失败，请重试',
              ),
            ),
          );
      }
    } finally {
      if (mounted) setState(() => _savingMode = false);
    }
  }

  String _modelLimitsSummary(ProfileModel model) {
    final format = MaterialLocalizations.of(context).formatDecimal;
    final window = model.contextWindow;
    final output = model.maxOutputTokens;
    return '上下文 ${window == null ? '自动' : format(window)} · '
        '输出 ${output == null ? '自动' : format(output)}';
  }

  Future<void> _editLimits(ProviderProfile profile, ProfileModel model) async {
    if (_editingLimits) return;
    _editingLimits = true;
    final repository = ref.read(providerProfileRepositoryProvider.future);
    try {
      await showAppDialog<ModelBudgetOverride>(
        context: context,
        barrierDismissible: false,
        builder: (context) => ModelBudgetDialog(
          presetId: profile.presetId,
          model: model,
          onSave: (draft) async => (await repository).saveModelParameters(
            profileId: profile.id,
            model: model,
            contextWindow: draft.contextWindow,
            maxOutputTokens: draft.maxOutputTokens,
            temperature: draft.temperature,
            topP: draft.topP,
            extraBody: draft.extraBody,
          ),
        ),
      );
    } finally {
      _editingLimits = false;
    }
  }

  Widget _buildLoadError(Object error) {
    return AppEmptyState(
      icon: QiaoyueIcons.error,
      title: '无法加载模型',
      message: error is Failure ? error.userMessage : '读取本地配置失败，重试。',
      action: FilledButton.icon(
        style: AppControlStyle.inkPrimary(context, compact: true),
        onPressed: () {
          ref.invalidate(providerProfilesProvider);
          ref.invalidate(modelSelectionProvider);
        },
        icon: const QiaoyueIcon(QiaoyueIcons.retry, size: 16),
        label: const Text('重试'),
      ),
    );
  }

  Widget _loading() =>
      const Center(child: AppLoadingIndicator(semanticsLabel: '正在加载模型'));

  void _clearSearch() {
    _searchController.clear();
    setState(() => _query = '');
  }

  Future<void> _choose(_PickerEntry entry) async {
    FocusScope.of(context).unfocus();
    setState(() {
      _selectedProfileId = entry.profile.id;
      _selectedModel = entry.model!.id;
      _saveError = null;
    });
    await _autoSaveSelection();
  }

  void _openConfiguration([String? profileId]) {
    final router = GoRouter.of(context);
    Navigator.of(context).pop();
    router.push(
      profileId == null
          ? '/settings/providers'
          : '/settings/providers/${Uri.encodeComponent(profileId)}',
    );
  }

  Future<void> _autoSaveSelection() async {
    final profileId = _selectedProfileId;
    final modelId = _selectedModel;
    if (profileId == null || modelId == null) return;
    final revision = ++_saveRevision;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _saveError = null);
    try {
      await ref
          .read(modelSelectionProvider.notifier)
          .saveSelection(
            model.ModelSelection(
              profileId: profileId,
              modelId: modelId,
              reasoningEffort: _selectedEffort,
            ),
          );
    } catch (error) {
      if (revision != _saveRevision) return;
      final message = error is Failure
          ? '未能完整保存选择：${error.userMessage}'
          : '未能完整保存选择，重试。';
      if (mounted) {
        setState(() => _saveError = message);
      } else if (messenger.mounted) {
        messenger.showSnackBar(buildAppSnackBar(content: Text(message)));
      }
    }
  }
}

typedef _PickerEntry = ({
  ProviderProfile profile,
  ProfileModel? model,
  bool manual,
});

bool _entryMatches(ProviderProfile profile, ProfileModel? model, String query) {
  return profile.name.toLowerCase().contains(query) ||
      profile.id.toLowerCase().contains(query) ||
      (model?.id.toLowerCase().contains(query) ?? false);
}
