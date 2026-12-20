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
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/app_option_sheet.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_motion.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../data/datasources/local/model_catalog_cache.dart';
import '../../data/models/model_catalog.dart';
import '../../../data/models/assistant.dart';
import '../../../data/models/conversation_mode.dart';
import '../../../data/models/profile_model.dart';
import '../../../data/models/provider_profile.dart';
import '../../../data/models/reasoning_effort.dart';
import '../../../data/repositories/provider_profile_repository.dart';
import '../assistants/assistant_picker_sheet.dart';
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

/// 巧月「选择助手和模型」底板：标题右侧 `Chat / Agent` 滑块、横向助手选择片、搜索框、服务商分组模型行、底部推理等级五档分段器。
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
  bool _modelSaveFailed = false;
  bool _effortSaveFailed = false;
  bool _initialized = false;
  bool _savingMode = false;
  int _modelRevision = 0;
  int _effortRevision = 0;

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
    final catalog = ref.watch(modelCatalogProvider).value;
    final entries = _entriesFor(profiles.value ?? const []);
    final selected = _selectedEntry(entries);
    final selectedEfforts = _effortsFor(selected, catalog);

    return AppSheet(
      title: '选择助手和模型',
      titleTrailing: conversationMode == null
          ? null
          : ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 128),
              child: QiaoyueSegmentedControl<ConversationMode>(
                key: const ValueKey('model-picker-conversation-mode'),
                height: 36,
                value: conversationMode,
                options: [
                  for (final mode in ConversationMode.values)
                    (value: mode, label: mode.label),
                ],
                onChanged: _savingMode ? null : _selectConversationMode,
              ),
            ),
      contentPadding: EdgeInsets.zero,
      footer:
          _initialized &&
              !profiles.hasError &&
              (selectedEfforts.isNotEmpty || _saveError != null)
          ? _buildFooter(selectedEfforts)
          : null,
      footerMaxHeightFactor: 0.42,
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
              reasoningEfforts:
                  initial.supportsReasoning &&
                      initial.supportedReasoningEfforts.isNotEmpty
                  ? initial.supportedReasoningEfforts
                  : null,
              supportsImages: initial.supportsImages,
              supportsAudio: initial.supportsAudio,
              supportsVideo: initial.supportsVideo,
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
    final modelRevBefore = _modelRevision;
    final effortRevBefore = _effortRevision;
    try {
      await ref
          .read(chatControllerProvider.notifier)
          .selectAssistant(assistant.id);
      if (!mounted ||
          _modelRevision != modelRevBefore ||
          _effortRevision != effortRevBefore) {
        return;
      }
      final selection = await ref.read(modelSelectionProvider.future);
      if (!mounted ||
          _modelRevision != modelRevBefore ||
          _effortRevision != effortRevBefore) {
        return;
      }
      setState(() {
        _initialSelection = selection;
        _selectedProfileId = selection?.profile.id;
        _selectedModel = selection?.model;
        _selectedEffort = selection?.effort ?? ReasoningEffort.off;
        _modelSaveFailed = false;
        _effortSaveFailed = false;
        _saveError = null;
      });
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
      if (m.supportsAudio) '音频',
      if (m.supportsVideo) '视频',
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

  List<ReasoningEffort> _effortsFor(
    _PickerEntry? entry,
    ModelCatalog? catalog,
  ) {
    final model = entry?.model;
    if (model == null) return const <ReasoningEffort>[];
    return model.effectiveReasoningEfforts(
      catalogEfforts: catalog?.lookupReasoningEfforts(
        entry!.profile.presetId,
        model.id,
      ),
    );
  }

  Widget _buildFooter(List<ReasoningEffort> supportedEfforts) {
    final qy = context.qy;
    final showReasoning = supportedEfforts.isNotEmpty;
    final effectiveEffort = clampReasoningEffort(
      _selectedEffort,
      supportedEfforts,
    );
    return Column(
      key: const ValueKey('model-picker-footer'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (showReasoning) ...[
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
                effectiveEffort.label,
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
            value: effectiveEffort,
            options: [
              for (final effort in supportedEfforts)
                (value: effort, label: effort.label),
            ],
            onChanged: _chooseEffort,
          ),
        ],
        if (_saveError != null) ...[
          if (showReasoning) const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  _saveError!,
                  style: TextStyle(fontSize: 12.5, color: qy.err),
                ),
              ),
              TextButton(onPressed: _retryFailedSave, child: const Text('重试')),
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
    final profileId = entry.profile.id;
    final modelId = entry.model!.id;
    final storedEffort = ref
        .read(modelSelectionProvider.notifier)
        .effortFor(profileId: profileId, modelId: modelId);
    final effort = clampReasoningEffort(
      storedEffort,
      _effortsFor(entry, ref.read(modelCatalogProvider).value),
    );
    // 切换模型时递增推理修订号，丢弃前一个模型尚未完成的推理保存错误提示。
    _effortRevision++;
    setState(() {
      _selectedProfileId = profileId;
      _selectedModel = modelId;
      _selectedEffort = effort;
      _modelSaveFailed = false;
      _effortSaveFailed = false;
      _saveError = null;
    });
    await _persistChanges(saveModel: true, saveEffort: false);
  }

  Future<void> _chooseEffort(ReasoningEffort effort) async {
    final retryModel = _modelSaveFailed;
    setState(() {
      _selectedEffort = effort;
      _saveError = null;
    });
    await _persistChanges(saveModel: retryModel, saveEffort: true);
  }

  Future<void> _retryFailedSave() => _persistChanges(
    saveModel: _modelSaveFailed,
    saveEffort: _effortSaveFailed,
  );

  void _openConfiguration([String? profileId]) {
    final router = GoRouter.of(context);
    Navigator.of(context).pop();
    router.push(
      profileId == null
          ? '/settings/providers'
          : '/settings/providers/${Uri.encodeComponent(profileId)}',
    );
  }

  Future<void> _persistChanges({
    required bool saveModel,
    required bool saveEffort,
  }) async {
    final profileId = _selectedProfileId;
    final modelId = _selectedModel;
    if (profileId == null || modelId == null || (!saveModel && !saveEffort)) {
      return;
    }
    final effort = _selectedEffort;
    final modelRev = saveModel ? ++_modelRevision : null;
    final effortRev = saveEffort ? ++_effortRevision : null;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _saveError = null);
    final notifier = ref.read(modelSelectionProvider.notifier);

    Object? modelError;
    if (saveModel) {
      try {
        await notifier.selectModel(profileId: profileId, modelId: modelId);
      } catch (error) {
        modelError = error;
      }
    }

    Object? effortError;
    if (saveEffort) {
      if (modelError != null) {
        effortError = modelError;
      } else {
        try {
          await notifier.setReasoningEffort(
            profileId: profileId,
            modelId: modelId,
            effort: effort,
          );
        } catch (error) {
          effortError = error;
        }
      }
    }

    final modelRelevant = modelRev != null && modelRev == _modelRevision;
    final effortRelevant = effortRev != null && effortRev == _effortRevision;
    if (!modelRelevant && !effortRelevant) return;

    if (modelRelevant) _modelSaveFailed = modelError != null;
    if (effortRelevant) _effortSaveFailed = effortError != null;

    final failure =
        (modelRelevant ? modelError : null) ??
        (effortRelevant ? effortError : null);
    if (failure == null) {
      if (mounted && !_modelSaveFailed && !_effortSaveFailed) {
        setState(() => _saveError = null);
      }
      return;
    }

    final message = failure is Failure
        ? '未能完整保存选择：${failure.userMessage}'
        : '未能完整保存选择，重试。';
    if (mounted) {
      setState(() => _saveError = message);
    } else if (messenger.mounted) {
      messenger.showSnackBar(buildAppSnackBar(content: Text(message)));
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
