import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/error/failure.dart';
import '../../core/router/settings_material_page.dart';
import '../../core/widgets/app_elastic_switch.dart';
import '../../core/widgets/app_empty_state.dart';
import '../../core/widgets/app_loading_indicator.dart';
import '../../core/widgets/app_scaffold.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/personalization.dart';
import '../../data/repositories/memory_consolidation_repository.dart';
import '../../data/repositories/memory_repository.dart';
import '../../data/repositories/personalization_repository.dart';
import '../memory/dreaming/dreaming_scheduler.dart';
import '../memory/memories_page.dart';
import 'personalization_about_you_card.dart';
import 'personalization_advanced_sheet.dart';
import 'personalization_sections.dart';

/// 巧月「个性化」全局设置首页（路由 `/settings/personalization`）。
///
/// 职责边界：
/// - 输入：加密库中的 [GlobalPersonalizationSettings] 与全局记忆事实源；
/// - 输出：精简 5 块核心配置（暂停个性化、自定义指令与基础风格、记忆与历史聊天核心开关、「关于你」结构化卡片、管理记忆与高级设置入口）；
/// - 副作用：通过 [PersonalizationRepository.update] 局部持久化，并在收紧/关闭权限时立即触发整理、向量与调试撤权联动。
class PersonalizationPage extends ConsumerStatefulWidget {
  const PersonalizationPage({super.key});

  @override
  ConsumerState<PersonalizationPage> createState() =>
      _PersonalizationPageState();
}

class _PersonalizationPageState extends ConsumerState<PersonalizationPage> {
  final _instructionsController = TextEditingController();

  GlobalPersonalizationSettings _initial =
      const GlobalPersonalizationSettings();
  GlobalPersonalizationSettings _draft = const GlobalPersonalizationSettings();
  bool _loading = true;
  bool _saving = false;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _instructionsController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final repo = await ref.read(personalizationRepositoryProvider.future);
      final loaded = await repo.load();
      if (!mounted) return;
      _initial = loaded;
      _draft = loaded;
      _instructionsController.text = loaded.preferences.customInstructions;
      setState(() => _loading = false);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loadError = error is Failure ? error.userMessage : '读取个性化配置失败';
        _loading = false;
      });
    }
  }

  GlobalPersonalizationSettings get _currentSettings => _draft.copyWith(
    preferences: _draft.preferences.copyWith(
      customInstructions: _instructionsController.text.trim(),
    ),
  );

  int get _dirtyCount {
    final cur = _currentSettings;
    var count = 0;
    if (cur.personalizationEnabled != _initial.personalizationEnabled) count++;
    if (cur.preferences != _initial.preferences) count++;
    if (cur.memoryEnabled != _initial.memoryEnabled) count++;
    if (cur.recall.recentConversationsEnabled !=
            _initial.recall.recentConversationsEnabled ||
        cur.recall.crossConversationSearchEnabled !=
            _initial.recall.crossConversationSearchEnabled) {
      count++;
    }
    if (cur.dreaming.updateMode != _initial.dreaming.updateMode ||
        cur.dreaming.migratedFromBlockedAutoWrite !=
            _initial.dreaming.migratedFromBlockedAutoWrite) {
      count++;
    }
    return count;
  }

  bool get _hasChanges => _dirtyCount > 0;

  void _discard() {
    _draft = _initial;
    _instructionsController.text = _initial.preferences.customInstructions;
    setState(() {});
  }

  Future<void> _confirmLeave() async {
    final leave = await showQiaoyueConfirmDialog(
      context: context,
      title: '放弃未保存的更改？',
      message: '已修改 $_dirtyCount 项设置，离开后不会保存。',
      confirmLabel: '放弃更改',
      cancelLabel: '继续编辑',
      danger: true,
      outlinedDanger: true,
    );
    if (leave && mounted) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _save() async {
    if (_saving || _loading || _loadError != null) return;
    FocusScope.of(context).unfocus();
    setState(() => _saving = true);
    try {
      final repo = await ref.read(personalizationRepositoryProvider.future);
      final next = _currentSettings;
      final previous = _initial;
      // 仅写回首页管理的字段，保留由其他页面维护的独立感知开关与高级配置。
      final saved = await repo.update(
        (cur) => cur.copyWith(
          personalizationEnabled: next.personalizationEnabled,
          preferences: cur.preferences.copyWith(
            customInstructions: next.preferences.customInstructions,
            preferredLanguage: next.preferences.preferredLanguage,
            verbosity: next.preferences.verbosity,
            tone: next.preferences.tone,
          ),
          memoryEnabled: next.memoryEnabled,
          recall: cur.recall.copyWith(
            recentConversationsEnabled: next.recall.recentConversationsEnabled,
            crossConversationSearchEnabled:
                next.recall.crossConversationSearchEnabled,
          ),
          dreaming: cur.dreaming.copyWith(
            updateMode: next.dreaming.updateMode,
            migratedFromBlockedAutoWrite:
                next.dreaming.migratedFromBlockedAutoWrite,
          ),
        ),
      );
      await applyPersonalizationRevocationSideEffects(
        ref,
        previous: previous,
        saved: saved,
      );
      if (!mounted) return;
      _initial = saved;
      _draft = saved;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(
              saved.personalizationEnabled ? '已保存个性化设置' : '已暂停个性化，原有记忆仍保留',
            ),
          ),
        );
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '保存个性化设置失败'),
          ),
        );
    }
  }

  Future<void> _applyAutoUpdateMigration({required bool switchToAuto}) async {
    try {
      final repo = await ref.read(personalizationRepositoryProvider.future);
      final saved = await repo.update(
        (cur) => cur.copyWith(
          dreaming: cur.dreaming.copyWith(
            updateMode: switchToAuto
                ? MemoryUpdateMode.autoUpdate
                : cur.dreaming.updateMode,
            migratedFromBlockedAutoWrite: false,
          ),
        ),
      );
      if (!mounted) return;
      setState(() {
        _initial = _initial.copyWith(dreaming: saved.dreaming);
        _draft = _draft.copyWith(dreaming: saved.dreaming);
      });
      if (switchToAuto) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(buildAppSnackBar(content: const Text('已切换为自动更新')));
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '切换更新方式失败'),
          ),
        );
    }
  }

  void _syncAdvancedPersisted(GlobalPersonalizationSettings saved) {
    if (!mounted) return;
    setState(() {
      _initial = _mergeAdvancedFields(_initial, saved);
      _draft = _mergeAdvancedFields(_draft, saved);
    });
  }

  GlobalPersonalizationSettings _mergeAdvancedFields(
    GlobalPersonalizationSettings target,
    GlobalPersonalizationSettings source,
  ) => target.copyWith(
    memoryReadScope: source.memoryReadScope,
    memoryWriteScope: source.memoryWriteScope,
    memoryWriteDisabled: source.memoryWriteDisabled,
    proactiveInjectionEnabled: source.proactiveInjectionEnabled,
    memoryWriteApproval: source.memoryWriteApproval,
    recall: source.recall,
    semanticHybridEnabled: source.semanticHybridEnabled,
    embeddingAuthorization: source.embeddingAuthorization,
    budget: source.budget,
    dreaming: target.dreaming.copyWith(
      allowCrossProvider: source.dreaming.allowCrossProvider,
      messageThreshold: source.dreaming.messageThreshold,
      idleMinutes: source.dreaming.idleMinutes,
      dailyCostLimitUsd: source.dreaming.dailyCostLimitUsd,
      dailyTokenLimit: source.dreaming.dailyTokenLimit,
    ),
  );

  void _openMemories() {
    final router = GoRouter.maybeOf(context);
    if (router != null) {
      router.push('/settings/memories');
    } else {
      Navigator.of(context).push<void>(
        SettingsMaterialPage(child: const MemoriesPage()).createRoute(context),
      );
    }
  }

  void _openAdvanced() {
    unawaited(
      openPersonalizationAdvanced(
        context,
        initialSettings: _currentSettings,
        onPersisted: _syncAdvancedPersisted,
      ),
    );
  }

  String _advancedSubtitle(GlobalPersonalizationSettings s) {
    final parts = <String>[
      if (s.memoryWriteDisabled) '写入禁令已开',
      if (!s.proactiveInjectionEnabled) '主动注入已关',
      s.semanticHybridEnabled ? '语义检索开' : '仅本地检索',
      if (s.embeddingAuthorization.authorized) '向量已授权',
    ];
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final enabled = _draft.personalizationEnabled;
    final paused = !enabled;
    final memoriesCount = ref.watch(memoriesProvider).value?.length ?? 0;
    final stats = ref.watch(memoryConsolidationStatsProvider).value;
    final pendingApprovals = stats?.pendingCandidateOps ?? 0;
    final dreamingRunning =
        ref.watch(isDreamingRunningProvider) || (stats?.activeJobs ?? 0) > 0;

    return PopScope(
      canPop: _saving || !_hasChanges,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_saving && _hasChanges) {
          unawaited(_confirmLeave());
        }
      },
      child: AppScaffold(
        title: '个性化',
        actions: [
          if (!_loading && _loadError == null)
            IconButton(
              key: const ValueKey('save-personalization'),
              tooltip: _saving ? '正在保存个性化' : '保存个性化',
              onPressed: _saving ? null : _save,
              icon: _saving
                  ? const AppLoadingIndicator.small(semanticsLabel: '正在保存个性化')
                  : const QiaoyueIcon(QiaoyueIcons.confirm),
            ),
        ],
        bottomBar: !_loading && _loadError == null && _hasChanges
            ? QiaoyueSaveBar(
                dirtyCount: _dirtyCount,
                saving: _saving,
                onDiscard: _discard,
                onSave: _saving ? null : _save,
              )
            : null,
        body: _loading
            ? const Center(
                child: AppLoadingIndicator(semanticsLabel: '正在读取个性化'),
              )
            : _loadError != null
            ? AppEmptyState(
                icon: QiaoyueIcons.error,
                title: '无法读取个性化配置',
                message: _loadError!,
                action: FilledButton(onPressed: _load, child: const Text('重试')),
              )
            : SingleChildScrollView(
                key: const ValueKey('personalization-scroll'),
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // 1. 暂停个性化
                    QiaoyueGroupedCard(
                      children: [
                        QiaoyueSettingsRow(
                          key: const ValueKey('personalization-master-toggle'),
                          icon: QiaoyueIcons.pause,
                          title: '暂停个性化',
                          subtitle: paused ? '已暂停 · 原有记忆与指令仍保留' : null,
                          showChevron: false,
                          trailing: AppElasticSwitch(
                            value: paused,
                            onChanged: (nextPaused) => setState(
                              () => _draft = _draft.copyWith(
                                personalizationEnabled: !nextPaused,
                              ),
                            ),
                          ),
                          onTap: () => setState(
                            () => _draft = _draft.copyWith(
                              personalizationEnabled: paused,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    // 2. 自定义指令与可选基础风格
                    PersonalizationStyleSection(
                      instructionsController: _instructionsController,
                      preferences: _draft.preferences,
                      enabled: enabled,
                      onInstructionsChanged: () => setState(() {}),
                      onPreferencesChanged: (prefs) => setState(
                        () => _draft = _draft.copyWith(preferences: prefs),
                      ),
                    ),
                    const SizedBox(height: 22),
                    // 3. 长期记忆与历史聊天核心开关
                    PersonalizationMemoryCoreSection(
                      settings: _draft,
                      enabled: enabled,
                      onChanged: (next) => setState(() => _draft = next),
                      onSwitchToAutoUpdate: () => unawaited(
                        _applyAutoUpdateMigration(switchToAuto: true),
                      ),
                      onDismissMigrationBanner: () => unawaited(
                        _applyAutoUpdateMigration(switchToAuto: false),
                      ),
                    ),
                    const SizedBox(height: 22),
                    // 4. 「关于你」结构化主题卡片
                    PersonalizationAboutYouCard(
                      enabled: enabled && _draft.memoryEnabled,
                      onOpenAllMemories: _openMemories,
                    ),
                    const SizedBox(height: 22),
                    // 5. 入口区：管理记忆与高级设置
                    QiaoyueGroupedCard(
                      children: [
                        QiaoyueSettingsRow(
                          key: const ValueKey('personalization-open-memories'),
                          icon: QiaoyueIcons.database,
                          title: '管理记忆',
                          subtitle: memoriesCount > 0
                              ? '$memoriesCount 条记忆'
                              : '查看、审核、撤销与导入导出',
                          trailing: pendingApprovals > 0
                              ? QiaoyueStatusPill(
                                  label: '待处理 $pendingApprovals',
                                  tone: QiaoyuePillTone.progress,
                                )
                              : dreamingRunning
                              ? const QiaoyueStatusPill(
                                  label: '整理中',
                                  tone: QiaoyuePillTone.progress,
                                )
                              : null,
                          onTap: _openMemories,
                        ),
                        QiaoyueSettingsRow(
                          key: const ValueKey('personalization-open-advanced'),
                          icon: QiaoyueIcons.modelParams,
                          title: '高级设置',
                          subtitle: _advancedSubtitle(_draft),
                          onTap: _openAdvanced,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}
