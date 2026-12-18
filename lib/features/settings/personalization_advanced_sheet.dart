import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/error/failure.dart';
import '../../core/router/settings_material_page.dart';
import '../../core/theme/app_control_style.dart';
import '../../core/widgets/app_dropdown.dart';
import '../../core/widgets/app_elastic_switch.dart';
import '../../core/widgets/app_loading_indicator.dart';
import '../../core/widgets/app_scaffold.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/memory_consolidation.dart';
import '../../data/models/model_cost.dart';
import '../../data/models/personalization.dart';
import '../../data/models/tool_policy.dart';
import '../../data/repositories/memory_consolidation_repository.dart';
import '../../data/repositories/personalization_repository.dart';
import '../../data/repositories/provider_profile_repository.dart';
import '../memory/dreaming/dreaming_scheduler.dart';
import '../memory/memory_consolidation_records_sheet.dart';
import 'model_routing_controller.dart';
import 'personalization_embedding_auth_sheet.dart';
import 'personalization_sections.dart';

/// 打开个性化高级设置页（采用设置子页转场，不依赖新增顶级路由）。
Future<void> openPersonalizationAdvanced(
  BuildContext context, {
  required GlobalPersonalizationSettings initialSettings,
  required ValueChanged<GlobalPersonalizationSettings> onPersisted,
}) => Navigator.of(context).push<void>(
  SettingsMaterialPage(
    child: PersonalizationAdvancedPage(
      initialSettings: initialSettings,
      onPersisted: onPersisted,
    ),
  ).createRoute(context),
);

/// 个性化高级设置页：读写范围、写禁令、主会话独立审批、历史回忆分控、语义检索与向量出站授权、
/// 跨服务商整理授权、每日费用 / Token 上限与上下文注入预算。
class PersonalizationAdvancedPage extends ConsumerStatefulWidget {
  const PersonalizationAdvancedPage({
    required this.initialSettings,
    required this.onPersisted,
    super.key,
  });

  final GlobalPersonalizationSettings initialSettings;
  final ValueChanged<GlobalPersonalizationSettings> onPersisted;

  @override
  ConsumerState<PersonalizationAdvancedPage> createState() =>
      _PersonalizationAdvancedPageState();
}

class _PersonalizationAdvancedPageState
    extends ConsumerState<PersonalizationAdvancedPage> {
  late GlobalPersonalizationSettings _initial = widget.initialSettings;
  late GlobalPersonalizationSettings _draft = widget.initialSettings;
  late final _customBudgetController = TextEditingController(
    text: widget.initialSettings.budget.customMaxTokens?.toString() ?? '',
  );
  bool _saving = false;
  bool _startingDreaming = false;

  @override
  void dispose() {
    _customBudgetController.dispose();
    super.dispose();
  }

  int get _dirtyCount {
    var count = 0;
    if (_draft.memoryReadScope != _initial.memoryReadScope) count++;
    if (_draft.memoryWriteScope != _initial.memoryWriteScope) count++;
    if (_draft.memoryWriteDisabled != _initial.memoryWriteDisabled) count++;
    if (_draft.proactiveInjectionEnabled !=
        _initial.proactiveInjectionEnabled) {
      count++;
    }
    if (_draft.memoryWriteApproval != _initial.memoryWriteApproval) count++;
    if (_draft.recall != _initial.recall) count++;
    if (_draft.semanticHybridEnabled != _initial.semanticHybridEnabled) count++;
    if (_draft.dreaming != _initial.dreaming) count++;
    if (_draft.budget != _initial.budget) count++;
    return count;
  }

  bool get _hasChanges => _dirtyCount > 0;

  void _discard() {
    setState(() {
      _draft = _initial;
      _customBudgetController.text =
          _initial.budget.customMaxTokens?.toString() ?? '';
    });
  }

  Future<void> _confirmLeave() async {
    final leave = await showQiaoyueConfirmDialog(
      context: context,
      title: '放弃未保存的更改？',
      message: '已修改 $_dirtyCount 项高级设置，离开后不会保存。',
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
    if (_saving) return;
    FocusScope.of(context).unfocus();
    setState(() => _saving = true);
    try {
      final repo = await ref.read(personalizationRepositoryProvider.future);
      final previous = _initial;
      final saved = await repo.update(
        (cur) => cur.copyWith(
          memoryReadScope: _draft.memoryReadScope,
          memoryWriteScope: _draft.memoryWriteScope,
          memoryWriteDisabled: _draft.memoryWriteDisabled,
          proactiveInjectionEnabled: _draft.proactiveInjectionEnabled,
          memoryWriteApproval: _draft.memoryWriteApproval,
          recall: _draft.recall,
          semanticHybridEnabled: _draft.semanticHybridEnabled,
          dreaming: cur.dreaming.copyWith(
            allowCrossProvider: _draft.dreaming.allowCrossProvider,
            messageThreshold: _draft.dreaming.messageThreshold,
            idleMinutes: _draft.dreaming.idleMinutes,
            dailyCostLimitUsd: _draft.dreaming.dailyCostLimitUsd,
            dailyTokenLimit: _draft.dreaming.dailyTokenLimit,
          ),
          budget: _draft.budget,
        ),
      );
      await applyPersonalizationRevocationSideEffects(
        ref,
        previous: previous,
        saved: saved,
      );
      if (!mounted) return;
      setState(() {
        _initial = saved;
        _draft = saved;
        _saving = false;
      });
      widget.onPersisted(saved);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: const Text('已保存高级设置')));
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '保存高级设置失败'),
          ),
        );
    }
  }

  /// 向量出站授权的授予与撤销立即持久化，确保回填与撤权当下生效且递增 configVersion。
  Future<void> _persistEmbeddingAuth(
    EmbeddingOutboundAuthorization nextAuth, {
    required String feedback,
  }) async {
    try {
      final repo = await ref.read(personalizationRepositoryProvider.future);
      final previous = _initial;
      final saved = await repo.update(
        (cur) => cur.copyWith(embeddingAuthorization: nextAuth),
      );
      await applyPersonalizationRevocationSideEffects(
        ref,
        previous: previous,
        saved: saved,
      );
      if (!mounted) return;
      setState(() {
        _initial = _initial.copyWith(
          embeddingAuthorization: saved.embeddingAuthorization,
        );
        _draft = _draft.copyWith(
          embeddingAuthorization: saved.embeddingAuthorization,
        );
      });
      widget.onPersisted(saved);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: Text(feedback)));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '更新向量授权失败'),
          ),
        );
    }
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
    final enabled = _draft.personalizationEnabled;
    final memoryActive = enabled && _draft.memoryEnabled;
    final canWrite = memoryActive && !_draft.memoryWriteDisabled;
    final dreamingActive =
        canWrite && _draft.dreaming.updateMode != MemoryUpdateMode.explicitOnly;
    final routing = ref.watch(modelRoutingControllerProvider);
    final profiles = ref.watch(providerProfilesProvider).value ?? const [];
    final stats = ref.watch(memoryConsolidationStatsProvider).value;
    final dreamingRunning =
        _startingDreaming || ref.watch(isDreamingRunningProvider);

    final limitOptions = _withCurrentIntOption(
      _draft.recall.recentConversationLimit,
      const {
        1: '1 个',
        3: '3 个',
        5: '5 个',
        8: '8 个',
        10: '10 个',
        12: '12 个',
        15: '15 个',
        20: '20 个',
      },
      suffix: ' 个',
    );
    final lookbackOptions = _withCurrentIntOption(
      _draft.recall.lookbackDays,
      const {
        7: '7 天',
        14: '14 天',
        30: '30 天',
        90: '90 天',
        180: '180 天',
        365: '365 天',
      },
      suffix: ' 天',
    );
    final msgThresholdOptions = _withCurrentIntOption(
      _draft.dreaming.messageThreshold,
      const {10: '10 条', 20: '20 条', 40: '40 条', 80: '80 条'},
      suffix: ' 条',
    );
    final idleOptions = _withCurrentIntOption(
      _draft.dreaming.idleMinutes,
      const {5: '5 分钟', 10: '10 分钟', 30: '30 分钟', 60: '60 分钟'},
      suffix: ' 分钟',
    );
    final dailyTokenOptions = _withCurrentIntOption(
      _draft.dreaming.dailyTokenLimit,
      const {
        0: '不限',
        20000: '20,000',
        50000: '50,000',
        100000: '100,000',
        300000: '300,000',
      },
      suffix: '',
    );

    return PopScope(
      canPop: _saving || !_hasChanges,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_saving && _hasChanges) {
          unawaited(_confirmLeave());
        }
      },
      child: AppScaffold(
        title: '高级设置',
        actions: [
          if (_hasChanges)
            IconButton(
              key: const ValueKey('save-personalization-advanced'),
              tooltip: _saving ? '正在保存' : '保存高级设置',
              onPressed: _saving ? null : _save,
              icon: _saving
                  ? const AppLoadingIndicator.small(semanticsLabel: '正在保存')
                  : const QiaoyueIcon(QiaoyueIcons.confirm),
            ),
        ],
        bottomBar: _hasChanges
            ? QiaoyueSaveBar(
                dirtyCount: _dirtyCount,
                saving: _saving,
                onDiscard: _discard,
                onSave: _saving ? null : _save,
              )
            : null,
        body: SingleChildScrollView(
          key: const ValueKey('personalization-advanced-scroll'),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const QiaoyueSectionHeader(title: '记忆读写与主会话审批'),
              const SizedBox(height: 8),
              QiaoyueGroupedCard(
                children: [
                  QiaoyueSettingsRow(
                    key: const ValueKey('personalization-write-disabled'),
                    icon: QiaoyueIcons.permissionAlert,
                    danger: _draft.memoryWriteDisabled,
                    title: '全局写入禁令',
                    subtitle: '同时阻止主会话记忆写入工具与后台自动整理',
                    showChevron: false,
                    trailing: AppElasticSwitch(
                      value: _draft.memoryWriteDisabled,
                      onChanged: memoryActive
                          ? (v) => setState(
                              () => _draft = _draft.copyWith(
                                memoryWriteDisabled: v,
                              ),
                            )
                          : null,
                    ),
                    onTap: memoryActive
                        ? () => setState(
                            () => _draft = _draft.copyWith(
                              memoryWriteDisabled: !_draft.memoryWriteDisabled,
                            ),
                          )
                        : null,
                  ),
                  QiaoyueSettingsRow(
                    key: const ValueKey('personalization-proactive-injection'),
                    icon: QiaoyueIcons.prompt,
                    title: '主动记忆注入',
                    showChevron: false,
                    trailing: AppElasticSwitch(
                      value: _draft.proactiveInjectionEnabled,
                      onChanged: memoryActive
                          ? (v) => setState(
                              () => _draft = _draft.copyWith(
                                proactiveInjectionEnabled: v,
                              ),
                            )
                          : null,
                    ),
                    onTap: memoryActive
                        ? () => setState(
                            () => _draft = _draft.copyWith(
                              proactiveInjectionEnabled:
                                  !_draft.proactiveInjectionEnabled,
                            ),
                          )
                        : null,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              const QiaoyueFieldLabel('读取范围上限'),
              AppDropdown<MemoryAccessScope>(
                key: const ValueKey('personalization-read-scope'),
                label: '读取范围上限',
                value: _draft.memoryReadScope,
                options: {for (final s in MemoryAccessScope.values) s: s.label},
                onChanged: memoryActive
                    ? (v) => setState(
                        () => _draft = _draft.copyWith(memoryReadScope: v),
                      )
                    : null,
              ),
              const SizedBox(height: 12),
              const QiaoyueFieldLabel('写入范围上限'),
              AppDropdown<MemoryAccessScope>(
                key: const ValueKey('personalization-write-scope'),
                label: '写入范围上限',
                value: _draft.memoryWriteScope,
                options: {for (final s in MemoryAccessScope.values) s: s.label},
                onChanged: canWrite
                    ? (v) => setState(
                        () => _draft = _draft.copyWith(memoryWriteScope: v),
                      )
                    : null,
              ),
              const SizedBox(height: 12),
              const QiaoyueFieldLabel('主会话写入工具审批'),
              AppDropdown<ToolPolicy>(
                key: const ValueKey('personalization-write-approval'),
                label: '主会话写入工具审批',
                value: _draft.memoryWriteApproval,
                options: {
                  for (final p in ToolPolicy.values)
                    p: memoryWriteApprovalLabel(p),
                },
                onChanged: canWrite
                    ? (v) => setState(
                        () => _draft = _draft.copyWith(memoryWriteApproval: v),
                      )
                    : null,
              ),
              const SizedBox(height: 22),
              const QiaoyueSectionHeader(title: '历史聊天参考分控'),
              const SizedBox(height: 8),
              QiaoyueGroupedCard(
                children: [
                  QiaoyueSettingsRow(
                    key: const ValueKey('personalization-recent-conversations'),
                    icon: QiaoyueIcons.conversation,
                    title: '注入近期会话概览',
                    showChevron: false,
                    trailing: AppElasticSwitch(
                      value: _draft.recall.recentConversationsEnabled,
                      onChanged: enabled
                          ? (v) => setState(
                              () => _draft = _draft.copyWith(
                                recall: _draft.recall.copyWith(
                                  recentConversationsEnabled: v,
                                ),
                              ),
                            )
                          : null,
                    ),
                    onTap: enabled
                        ? () => setState(
                            () => _draft = _draft.copyWith(
                              recall: _draft.recall.copyWith(
                                recentConversationsEnabled:
                                    !_draft.recall.recentConversationsEnabled,
                              ),
                            ),
                          )
                        : null,
                  ),
                  QiaoyueSettingsRow(
                    key: const ValueKey('personalization-cross-conv-search'),
                    icon: QiaoyueIcons.history,
                    title: '跨会话检索工具',
                    showChevron: false,
                    trailing: AppElasticSwitch(
                      value: _draft.recall.crossConversationSearchEnabled,
                      onChanged: enabled
                          ? (v) => setState(
                              () => _draft = _draft.copyWith(
                                recall: _draft.recall.copyWith(
                                  crossConversationSearchEnabled: v,
                                ),
                              ),
                            )
                          : null,
                    ),
                    onTap: enabled
                        ? () => setState(
                            () => _draft = _draft.copyWith(
                              recall: _draft.recall.copyWith(
                                crossConversationSearchEnabled: !_draft
                                    .recall
                                    .crossConversationSearchEnabled,
                              ),
                            ),
                          )
                        : null,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const QiaoyueFieldLabel('近期会话条数'),
                        AppDropdown<int>(
                          key: const ValueKey('personalization-recall-limit'),
                          label: '近期会话条数',
                          value: _draft.recall.recentConversationLimit,
                          options: limitOptions,
                          onChanged: enabled
                              ? (v) => setState(
                                  () => _draft = _draft.copyWith(
                                    recall: _draft.recall.copyWith(
                                      recentConversationLimit: v,
                                    ),
                                  ),
                                )
                              : null,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const QiaoyueFieldLabel('历史回溯天数'),
                        AppDropdown<int>(
                          key: const ValueKey('personalization-recall-days'),
                          label: '历史回溯天数',
                          value: _draft.recall.lookbackDays,
                          options: lookbackOptions,
                          onChanged: enabled
                              ? (v) => setState(
                                  () => _draft = _draft.copyWith(
                                    recall: _draft.recall.copyWith(
                                      lookbackDays: v,
                                    ),
                                  ),
                                )
                              : null,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 22),
              EmbeddingAuthorizationSection(
                settings: _draft,
                enabled: enabled,
                routing: routing,
                profiles: profiles,
                onToggleSemanticHybrid: (v) => setState(
                  () => _draft = _draft.copyWith(semanticHybridEnabled: v),
                ),
                onOpenModelRouting: () =>
                    GoRouter.maybeOf(context)?.push('/settings/model-routing'),
                onAuthorizationSaved: (nextAuth) => unawaited(
                  _persistEmbeddingAuth(nextAuth, feedback: '已保存向量服务出站授权'),
                ),
                onAuthorizationRevoked: () => unawaited(
                  _persistEmbeddingAuth(
                    _draft.embeddingAuthorization.revoke(),
                    feedback: '已撤销向量出站授权，已保留本地词元检索',
                  ),
                ),
              ),
              const SizedBox(height: 22),
              const QiaoyueSectionHeader(title: '后台整理与注入预算'),
              const SizedBox(height: 8),
              QiaoyueGroupedCard(
                children: [
                  QiaoyueSettingsRow(
                    key: const ValueKey(
                      'personalization-dreaming-cross-provider',
                    ),
                    icon: QiaoyueIcons.route,
                    title: '后台整理跨服务商授权',
                    subtitle: '允许将对话增量发送至与主会话不同的整理模型服务商',
                    showChevron: false,
                    trailing: AppElasticSwitch(
                      value: _draft.dreaming.allowCrossProvider,
                      onChanged: dreamingActive
                          ? (v) => setState(
                              () => _draft = _draft.copyWith(
                                dreaming: _draft.dreaming.copyWith(
                                  allowCrossProvider: v,
                                ),
                              ),
                            )
                          : null,
                    ),
                    onTap: dreamingActive
                        ? () => setState(
                            () => _draft = _draft.copyWith(
                              dreaming: _draft.dreaming.copyWith(
                                allowCrossProvider:
                                    !_draft.dreaming.allowCrossProvider,
                              ),
                            ),
                          )
                        : null,
                  ),
                  QiaoyueSettingsRow(
                    key: const ValueKey('personalization-auto-budget'),
                    icon: QiaoyueIcons.gauge,
                    title: '自动注入预算',
                    subtitle: '按有效输入窗口 10% 自适应（2048–32768 token）',
                    showChevron: false,
                    trailing: AppElasticSwitch(
                      value: _draft.budget.autoBudget,
                      onChanged: enabled
                          ? (v) => setState(
                              () => _draft = _draft.copyWith(
                                budget: _draft.budget.copyWith(autoBudget: v),
                              ),
                            )
                          : null,
                    ),
                    onTap: enabled
                        ? () => setState(
                            () => _draft = _draft.copyWith(
                              budget: _draft.budget.copyWith(
                                autoBudget: !_draft.budget.autoBudget,
                              ),
                            ),
                          )
                        : null,
                  ),
                ],
              ),
              if (!_draft.budget.autoBudget) ...[
                const SizedBox(height: 12),
                const QiaoyueFieldLabel('自定义注入预算（token）'),
                TextFormField(
                  key: const ValueKey('personalization-custom-budget'),
                  controller: _customBudgetController,
                  enabled: enabled,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(hintText: '建议 2048–32768'),
                  onChanged: (raw) {
                    final parsed = int.tryParse(raw.trim());
                    setState(() {
                      _draft = _draft.copyWith(
                        budget: _draft.budget.copyWith(
                          customMaxTokens: parsed,
                          clearCustomMaxTokens: parsed == null,
                        ),
                      );
                    });
                  },
                ),
              ],
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const QiaoyueFieldLabel('消息触发阈值'),
                        AppDropdown<int>(
                          label: '消息触发阈值',
                          value: _draft.dreaming.messageThreshold,
                          options: msgThresholdOptions,
                          onChanged: dreamingActive
                              ? (v) => setState(
                                  () => _draft = _draft.copyWith(
                                    dreaming: _draft.dreaming.copyWith(
                                      messageThreshold: v,
                                    ),
                                  ),
                                )
                              : null,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const QiaoyueFieldLabel('空闲触发时长'),
                        AppDropdown<int>(
                          label: '空闲触发时长',
                          value: _draft.dreaming.idleMinutes,
                          options: idleOptions,
                          onChanged: dreamingActive
                              ? (v) => setState(
                                  () => _draft = _draft.copyWith(
                                    dreaming: _draft.dreaming.copyWith(
                                      idleMinutes: v,
                                    ),
                                  ),
                                )
                              : null,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const QiaoyueFieldLabel('每日费用上限'),
                        AppDropdown<double>(
                          label: '每日费用上限',
                          value: _closestCostOption(
                            _draft.dreaming.dailyCostLimitUsd,
                          ),
                          options: {
                            0.2: r'$0.20 / 天',
                            0.5: r'$0.50 / 天',
                            1.0: r'$1.00 / 天',
                            5.0: r'$5.00 / 天',
                            0.0: '不限费用',
                          },
                          onChanged: dreamingActive
                              ? (v) => setState(
                                  () => _draft = _draft.copyWith(
                                    dreaming: _draft.dreaming.copyWith(
                                      dailyCostLimitUsd: v,
                                    ),
                                  ),
                                )
                              : null,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const QiaoyueFieldLabel('每日 Token 上限'),
                        AppDropdown<int>(
                          key: const ValueKey(
                            'personalization-dreaming-token-limit',
                          ),
                          label: '每日 Token 上限',
                          value: _draft.dreaming.dailyTokenLimit,
                          options: dailyTokenOptions,
                          onChanged: dreamingActive
                              ? (v) => setState(
                                  () => _draft = _draft.copyWith(
                                    dreaming: _draft.dreaming.copyWith(
                                      dailyTokenLimit: v,
                                    ),
                                  ),
                                )
                              : null,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              QiaoyueGroupedCard(
                children: [
                  QiaoyueSettingsRow(
                    key: const ValueKey('personalization-dreaming-records'),
                    icon: QiaoyueIcons.logs,
                    title: '整理记录',
                    subtitle: _recordsSubtitle(
                      stats,
                      runningNow: dreamingRunning,
                    ),
                    trailing: _recordsTrailingPill(
                      stats,
                      runningNow: dreamingRunning,
                    ),
                    onTap: () =>
                        unawaited(showMemoryConsolidationRecordsSheet(context)),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                key: const ValueKey('personalization-run-dreaming-now'),
                style: AppControlStyle.secondaryOutlined(context),
                onPressed: dreamingActive && !dreamingRunning
                    ? () => unawaited(_runDreamingNow())
                    : null,
                icon: dreamingRunning
                    ? const AppLoadingIndicator.small()
                    : const QiaoyueIcon(QiaoyueIcons.refresh, size: 16),
                label: Text(
                  dreamingRunning
                      ? ((stats?.queuedJobs ?? 0) > 0
                            ? '正在整理…（排队 ${stats!.queuedJobs}）'
                            : '正在整理…')
                      : '立即整理',
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Map<int, String> _withCurrentIntOption(
  int current,
  Map<int, String> base, {
  required String suffix,
}) {
  if (base.containsKey(current)) return base;
  final merged = <int, String>{...base, current: '$current$suffix'};
  final sortedKeys = merged.keys.toList()..sort();
  return {for (final k in sortedKeys) k: merged[k]!};
}

double _closestCostOption(double value) {
  const options = [0.2, 0.5, 1.0, 5.0, 0.0];
  for (final item in options) {
    if ((item - value).abs() < 0.001) return item;
  }
  return 0.5;
}

String _recordsSubtitle(
  MemoryConsolidationStats? stats, {
  required bool runningNow,
}) {
  if (stats == null || stats.totalJobs == 0) {
    return runningNow ? '正在执行整理…' : '暂无整理记录';
  }
  final prefix = runningNow ? '整理中 · ' : '';
  return '$prefix完成 ${stats.completedJobs} · 失败 ${stats.failedJobs} · '
      '待审 ${stats.pendingCandidateOps} 条 · '
      '今日 ${stats.todayTotalTokens} token（约 ${formatUsdCost(stats.todayEstimatedCostUsd)}）';
}

Widget? _recordsTrailingPill(
  MemoryConsolidationStats? stats, {
  required bool runningNow,
}) {
  if (runningNow || (stats?.activeJobs ?? 0) > 0) {
    return const QiaoyueStatusPill(
      label: '整理中',
      tone: QiaoyuePillTone.progress,
    );
  }
  if ((stats?.pendingCandidateOps ?? 0) > 0) {
    return QiaoyueStatusPill(
      label: '待审 ${stats!.pendingCandidateOps}',
      tone: QiaoyuePillTone.progress,
    );
  }
  if ((stats?.failedJobs ?? 0) > 0) {
    return QiaoyueStatusPill(
      label: '失败 ${stats!.failedJobs}',
      tone: QiaoyuePillTone.warning,
    );
  }
  return null;
}
