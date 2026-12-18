import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/error/failure.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_elastic_switch.dart';
import '../../core/widgets/app_empty_state.dart';
import '../../core/widgets/app_loading_indicator.dart';
import '../../core/widgets/app_scaffold.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/personalization.dart';
import '../../data/repositories/memory_consolidation_repository.dart';
import '../../data/repositories/personalization_repository.dart';
import '../assistants/assistant_model_sheet.dart';
import '../memory/dreaming/dreaming_scheduler.dart';
import '../memory/memory_consolidation_records_sheet.dart';
import 'personalization_sections.dart';

/// 巧月「个性化」全局设置页（路由 `/settings/personalization`）。
///
/// 职责边界：
/// - 输入：加密库中的 [GlobalPersonalizationSettings]；
/// - 输出：用户档案、全局偏好与自定义指令、默认记忆策略、跨会话参考、预算及自动记忆整理配置；
/// - 副作用：保存至 `personalization_configs`，关闭自动整理时立即取消待运行整理任务。
class PersonalizationPage extends ConsumerStatefulWidget {
  const PersonalizationPage({super.key});

  @override
  ConsumerState<PersonalizationPage> createState() =>
      _PersonalizationPageState();
}

class _PersonalizationPageState extends ConsumerState<PersonalizationPage> {
  final _nicknameController = TextEditingController();
  final _occupationController = TextEditingController();
  final _locationController = TextEditingController();
  final _timezoneController = TextEditingController();
  final _aboutController = TextEditingController();
  final _notesController = TextEditingController();
  final _instructionsController = TextEditingController();
  final _languageController = TextEditingController();
  final _styleNotesController = TextEditingController();
  final _customBudgetController = TextEditingController();

  GlobalPersonalizationSettings _initial =
      const GlobalPersonalizationSettings();
  GlobalPersonalizationSettings _draft = const GlobalPersonalizationSettings();
  bool _loading = true;
  bool _saving = false;
  bool _startingDreaming = false;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _nicknameController.dispose();
    _occupationController.dispose();
    _locationController.dispose();
    _timezoneController.dispose();
    _aboutController.dispose();
    _notesController.dispose();
    _instructionsController.dispose();
    _languageController.dispose();
    _styleNotesController.dispose();
    _customBudgetController.dispose();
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
      _applyLoaded(loaded);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loadError = error is Failure ? error.userMessage : '读取个性化配置失败';
        _loading = false;
      });
    }
  }

  void _applyLoaded(GlobalPersonalizationSettings settings) {
    _initial = settings;
    _draft = settings;
    _syncControllers(settings);
    setState(() => _loading = false);
  }

  void _syncControllers(GlobalPersonalizationSettings s) {
    _nicknameController.text = s.profile.nickname;
    _occupationController.text = s.profile.occupation;
    _locationController.text = s.profile.location;
    _timezoneController.text = s.profile.timezone;
    _aboutController.text = s.profile.aboutUser;
    _notesController.text = s.profile.notes;
    _instructionsController.text = s.preferences.customInstructions;
    _languageController.text = s.preferences.preferredLanguage;
    _styleNotesController.text = s.preferences.styleNotes;
    _customBudgetController.text = s.budget.customMaxTokens?.toString() ?? '';
  }

  GlobalPersonalizationSettings get _currentSettings => _draft.copyWith(
    profile: UserProfile(
      nickname: _nicknameController.text.trim(),
      occupation: _occupationController.text.trim(),
      location: _locationController.text.trim(),
      timezone: _timezoneController.text.trim(),
      aboutUser: _aboutController.text.trim(),
      notes: _notesController.text.trim(),
    ),
    preferences: _draft.preferences.copyWith(
      customInstructions: _instructionsController.text.trim(),
      preferredLanguage: _languageController.text.trim(),
      styleNotes: _styleNotesController.text.trim(),
    ),
  );

  int get _dirtyCount {
    final cur = _currentSettings;
    var count = 0;
    if (cur.personalizationEnabled != _initial.personalizationEnabled) count++;
    if (cur.profile != _initial.profile) count++;
    if (cur.preferences != _initial.preferences) count++;
    if (cur.memoryEnabled != _initial.memoryEnabled) count++;
    if (cur.memoryReadScope != _initial.memoryReadScope) count++;
    if (cur.memoryWriteScope != _initial.memoryWriteScope) count++;
    if (cur.memoryWriteApproval != _initial.memoryWriteApproval) count++;
    if (cur.proactiveInjectionEnabled != _initial.proactiveInjectionEnabled) {
      count++;
    }
    if (cur.semanticHybridEnabled != _initial.semanticHybridEnabled) count++;
    if (cur.recall != _initial.recall) count++;
    if (cur.projectContextEnabled != _initial.projectContextEnabled) count++;
    if (cur.environmentContextEnabled != _initial.environmentContextEnabled) {
      count++;
    }
    if (cur.uiPerceptionEnabled != _initial.uiPerceptionEnabled) count++;
    if (cur.budget != _initial.budget) count++;
    if (cur.dreaming != _initial.dreaming) count++;
    return count;
  }

  bool get _hasChanges => _dirtyCount > 0;

  void _discard() {
    _draft = _initial;
    _syncControllers(_initial);
    setState(() {});
  }

  Future<void> _confirmLeave() async {
    final leave = await showQiaoyueConfirmDialog(
      context: context,
      title: '放弃未保存的更改？',
      message: '已修改 $_dirtyCount 项配置，离开后不会保存。',
      confirmLabel: '放弃',
      cancelLabel: '继续编辑',
      danger: true,
    );
    if (leave && mounted) {
      context.pop();
    }
  }

  Future<void> _save() async {
    if (_saving || _loading || _loadError != null) return;
    FocusScope.of(context).unfocus();
    setState(() => _saving = true);
    try {
      final repo = await ref.read(personalizationRepositoryProvider.future);
      final next = _currentSettings;
      final saved = await repo.save(next);
      // 关闭总开关、长期记忆或自动整理时，立即取消尚未完成的自动整理排队任务。
      final turnedOffDreaming =
          (_initial.dreaming.enabled && !saved.dreaming.enabled) ||
          (_initial.personalizationEnabled && !saved.personalizationEnabled) ||
          (_initial.memoryEnabled && !saved.memoryEnabled);
      if (turnedOffDreaming) {
        final consolidationRepo = await ref.read(
          memoryConsolidationRepositoryProvider.future,
        );
        await consolidationRepo.cancelPendingJobs(reason: '自动记忆整理已关闭');
        if (ref.exists(dreamingSchedulerProvider)) {
          final scheduler = ref.read(dreamingSchedulerProvider).asData?.value;
          await scheduler?.onDreamingDisabled();
        }
      }
      if (!mounted) return;
      _initial = saved;
      _draft = saved;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(
              saved.personalizationEnabled ? '已保存个性化设置' : '已暂停个性化，已保存资料与记忆仍保留',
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

  Future<void> _pickDreamingModel() async {
    final picked = await showAssistantModelSheet(
      context,
      current: _draft.dreaming.modelSelection,
    );
    if (picked == null || !mounted) return;
    setState(() {
      _draft = _draft.copyWith(
        dreaming: _draft.dreaming.copyWith(modelSelection: picked),
      );
    });
  }

  Future<void> _runDreamingNow() async {
    if (_startingDreaming || ref.read(isDreamingRunningProvider)) return;
    if (_hasChanges) {
      await _save();
      if (!mounted || _hasChanges) return;
    }
    setState(() => _startingDreaming = true);
    try {
      final scheduler = await ref.read(dreamingSchedulerProvider.future);
      final summary = await scheduler.triggerManual();
      if (!mounted) return;
      ref.invalidate(memoryConsolidationStatsProvider);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(content: Text(summary.message ?? '已完成自动记忆整理')),
        );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '执行自动整理失败'),
          ),
        );
    } finally {
      if (mounted) setState(() => _startingDreaming = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final enabled = _draft.personalizationEnabled;
    final dreamingRunning =
        _startingDreaming || ref.watch(isDreamingRunningProvider);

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
                    QiaoyueGroupedCard(
                      children: [
                        QiaoyueSettingsRow(
                          key: const ValueKey('personalization-master-toggle'),
                          icon: QiaoyueIcons.assistant,
                          title: '启用个性化',
                          subtitle: '关闭后暂停向模型注入个人资料、指令、记忆与跨会话参考，不删除已保存数据',
                          showChevron: false,
                          trailing: AppElasticSwitch(
                            value: enabled,
                            onChanged: (v) => setState(
                              () => _draft = _draft.copyWith(
                                personalizationEnabled: v,
                              ),
                            ),
                          ),
                          onTap: () => setState(
                            () => _draft = _draft.copyWith(
                              personalizationEnabled: !enabled,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    const QiaoyueSectionHeader(title: '用户资料'),
                    const SizedBox(height: 8),
                    const QiaoyueFieldLabel('称呼'),
                    TextField(
                      key: const ValueKey('personalization-nickname'),
                      controller: _nicknameController,
                      enabled: enabled,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(hintText: '希望助手怎么称呼你'),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              const QiaoyueFieldLabel('职业或角色'),
                              TextField(
                                controller: _occupationController,
                                enabled: enabled,
                                onChanged: (_) => setState(() {}),
                                decoration: const InputDecoration(
                                  hintText: '如 Flutter 工程师',
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              const QiaoyueFieldLabel('所在地区'),
                              TextField(
                                controller: _locationController,
                                enabled: enabled,
                                onChanged: (_) => setState(() {}),
                                decoration: const InputDecoration(
                                  hintText: '如 上海 / 东京',
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    const QiaoyueFieldLabel('常用时区'),
                    TextField(
                      controller: _timezoneController,
                      enabled: enabled,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        hintText: '留空跟随设备时区，如 Asia/Shanghai',
                      ),
                    ),
                    const SizedBox(height: 12),
                    const QiaoyueFieldLabel('关于我'),
                    TextField(
                      key: const ValueKey('personalization-about'),
                      controller: _aboutController,
                      enabled: enabled,
                      minLines: 2,
                      maxLines: 5,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        hintText: '长期背景、技术栈或工作习惯（由你维护，自动整理不会覆盖）',
                      ),
                    ),
                    const SizedBox(height: 12),
                    const QiaoyueFieldLabel('补充备注'),
                    TextField(
                      controller: _notesController,
                      enabled: enabled,
                      minLines: 2,
                      maxLines: 4,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        hintText: '可选，其他稳定参考信息',
                      ),
                    ),
                    const SizedBox(height: 22),
                    const QiaoyueSectionHeader(title: '全局偏好与自定义指令'),
                    const SizedBox(height: 8),
                    const QiaoyueFieldLabel('全局指令'),
                    TextField(
                      key: const ValueKey('personalization-instructions'),
                      controller: _instructionsController,
                      enabled: enabled,
                      minLines: 3,
                      maxLines: 8,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        hintText: '希望所有常规会话共同遵循的长期规则，进入稳定系统前缀',
                      ),
                    ),
                    const SizedBox(height: 12),
                    const QiaoyueFieldLabel('首选交流语言'),
                    TextField(
                      controller: _languageController,
                      enabled: enabled,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        hintText: '留空跟随当前输入语言，如 简体中文',
                      ),
                    ),
                    const SizedBox(height: 12),
                    const QiaoyueFieldLabel('回复详略'),
                    QiaoyueSegmentedControl<ResponseVerbosity>(
                      value: _draft.preferences.verbosity,
                      options: [
                        for (final v in ResponseVerbosity.values)
                          (value: v, label: v.label),
                      ],
                      onChanged: enabled
                          ? (v) => setState(
                              () => _draft = _draft.copyWith(
                                preferences: _draft.preferences.copyWith(
                                  verbosity: v,
                                ),
                              ),
                            )
                          : null,
                    ),
                    const SizedBox(height: 12),
                    const QiaoyueFieldLabel('交流语气'),
                    QiaoyueSegmentedControl<CommunicationTone>(
                      value: _draft.preferences.tone,
                      options: [
                        for (final t in CommunicationTone.values)
                          (value: t, label: t.label),
                      ],
                      onChanged: enabled
                          ? (t) => setState(
                              () => _draft = _draft.copyWith(
                                preferences: _draft.preferences.copyWith(
                                  tone: t,
                                ),
                              ),
                            )
                          : null,
                    ),
                    const SizedBox(height: 12),
                    const QiaoyueFieldLabel('表达风格补充'),
                    TextField(
                      controller: _styleNotesController,
                      enabled: enabled,
                      minLines: 2,
                      maxLines: 4,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        hintText: '如 优先用列表对比权衡、少用客套开场',
                      ),
                    ),
                    const SizedBox(height: 22),
                    PersonalizationMemoryPolicySection(
                      settings: _draft,
                      enabled: enabled,
                      onChanged: (next) => setState(() => _draft = next),
                      onManageMemories: () =>
                          context.push('/settings/memories'),
                    ),
                    const SizedBox(height: 22),
                    PersonalizationRecallAndSourcesSection(
                      settings: _draft,
                      enabled: enabled,
                      customBudgetController: _customBudgetController,
                      onChanged: (next) => setState(() => _draft = next),
                    ),
                    const SizedBox(height: 22),
                    PersonalizationDreamingSection(
                      settings: _draft,
                      enabled: enabled,
                      runningNow: dreamingRunning,
                      onChanged: (next) => setState(() => _draft = next),
                      onPickModel: _pickDreamingModel,
                      onClearModel: () => setState(
                        () => _draft = _draft.copyWith(
                          dreaming: _draft.dreaming.copyWith(
                            clearModelSelection: true,
                          ),
                        ),
                      ),
                      onRunNow: () => unawaited(_runDreamingNow()),
                      onOpenRecords: () => unawaited(
                        showMemoryConsolidationRecordsSheet(context),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      '所有个人资料、长期记忆与整理任务均存储在本地加密数据库中；单个助手或会话仅可在此上限内进一步收紧权限。',
                      style: TextStyle(
                        fontSize: 12,
                        height: 18 / 12,
                        color: qy.ink2,
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}
