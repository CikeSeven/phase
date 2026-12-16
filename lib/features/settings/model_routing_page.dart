import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/error/failure.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_option_sheet.dart';
import '../../core/widgets/settings_list_motion.dart';
import '../../core/widgets/app_scaffold.dart';
import '../../core/widgets/app_sheet.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/model_routing.dart';
import '../../data/models/model_selection.dart';
import '../../data/models/profile_model.dart';
import '../../data/models/provider_profile.dart';
import '../../data/models/reasoning_effort.dart';
import '../../data/repositories/provider_profile_repository.dart';
import '../chat/chat_model_selection.dart';
import 'model_routing_controller.dart';
import '../../core/widgets/icons/icons.dart';

/// 按任务用途的模型路由设置页（摘要与标题、子代理及子代理默认轮次上限）。
///
/// 未绑定的角色显式跟随当前主对话模型；已绑定但原服务商/模型被删除或停用时，
/// 明确展示失效状态，不静默降级至其他模型。
class ModelRoutingPage extends ConsumerStatefulWidget {
  const ModelRoutingPage({super.key});

  @override
  ConsumerState<ModelRoutingPage> createState() => _ModelRoutingPageState();
}

class _ModelRoutingPageState extends ConsumerState<ModelRoutingPage> {
  static const _maxTurnPresets = <({int value, String label, String hint})>[
    (value: 0, label: '不限', hint: '默认推荐，与主对话一致，可随时手动停止'),
    (value: 30, label: '30 轮', hint: '轻中度任务安全阀，兼顾成本控制'),
    (value: 60, label: '60 轮', hint: '适合多步代码修改、测试与网页调研'),
    (value: 100, label: '100 轮', hint: '高安全阀，适合超长链路深度排查'),
  ];

  bool _saving = false;

  Future<void> _saveRole(ModelRoutingRole role, ModelSelection? next) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await ref
          .read(modelRoutingControllerProvider.notifier)
          .setRoleModel(role, next);
    } catch (error) {
      if (!mounted) return;
      _showError(error is Failure ? error.userMessage : '模型路由保存失败');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _saveMaxTurns(int value) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await ref
          .read(modelRoutingControllerProvider.notifier)
          .setSubagentDefaultMaxTurns(value);
    } catch (error) {
      if (!mounted) return;
      _showError(error is Failure ? error.userMessage : '默认轮次上限保存失败');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _showError(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(buildAppSnackBar(content: Text(message)));
  }

  Future<void> _openModelPicker(
    ModelRoutingRole role,
    ModelRoutingConfig routing,
    List<ProviderProfile> profiles,
  ) async {
    final current = routing.bindingFor(role);
    final chosen = await showAppOptionSheet<_ModelPickerChoice>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => _ModelRolePickerSheet(
        role: role,
        current: current,
        profiles: profiles,
      ),
    );
    if (chosen == null || !mounted) return;
    if (chosen.followMain) {
      await _saveRole(role, null);
      return;
    }
    final profile = chosen.profile!;
    final model = chosen.model!;
    final described = describeChatModelSelection(
      profile: profile,
      model: model.id,
      effort: current?.reasoningEffort ?? ReasoningEffort.off,
    );
    // 切换模型时按目标模型能力重算思考强度，不支持推理时自动归零。
    final clampedEffort = described.supportsReasoning
        ? described.effort
        : ReasoningEffort.off;
    await _saveRole(
      role,
      ModelSelection(
        profileId: profile.id,
        modelId: model.id,
        reasoningEffort: clampedEffort,
      ),
    );
  }

  Future<void> _openEffortPicker(
    ModelRoutingRole role,
    ModelSelection binding,
  ) async {
    final chosen = await showAppOptionSheet<ReasoningEffort>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => _ReasoningEffortSheet(
        title: '${role.label}思考强度',
        current: binding.reasoningEffort,
      ),
    );
    if (chosen == null || !mounted) return;
    await _saveRole(role, binding.copyWith(reasoningEffort: chosen));
  }

  Future<void> _openMaxTurnsPicker(int current) async {
    final chosen = await showAppOptionSheet<int>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        final qy = sheetContext.qy;
        return AppSheet(
          title: '子代理轮次安全阀',
          subtitle: '默认不限（与主对话一致），可按需设置高安全阀；仍受父任务剩余预算约束',
          scrollableChild: false,
          fitContent: true,
          child: QiaoyueGroupedCard(
            children: [
              for (final preset in _maxTurnPresets)
                QiaoyueSettingsRow(
                  key: ValueKey('subagent-max-turns-${preset.value}'),
                  icon: QiaoyueIcons.repeat,
                  title: preset.label,
                  subtitle: preset.hint,
                  showChevron: false,
                  trailing: current == preset.value
                      ? QiaoyueIcon(
                          QiaoyueIcons.confirm,
                          size: 18,
                          color: qy.accent,
                        )
                      : null,
                  onTap: () => Navigator.of(sheetContext).pop(preset.value),
                ),
            ],
          ),
        );
      },
    );
    if (chosen == null || !mounted) return;
    await _saveMaxTurns(chosen);
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final routing = ref.watch(modelRoutingControllerProvider);
    final profiles = ref.watch(providerProfilesProvider).value ?? const [];

    final summaryResolved = resolveModelRole(
      role: ModelRoutingRole.summaryAndTitle,
      routing: routing,
      profiles: profiles,
    );
    final subagentResolved = resolveModelRole(
      role: ModelRoutingRole.subagent,
      routing: routing,
      profiles: profiles,
    );

    return AppScaffold(
      title: '模型路由',
      body: settingsListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          const QiaoyueSectionHeader(title: '摘要与标题'),
          const SizedBox(height: 8),
          _RoleRoutingCard(
            role: ModelRoutingRole.summaryAndTitle,
            icon: QiaoyueIcons.summarize,
            resolved: summaryResolved,
            saving: _saving,
            onPickModel: () => unawaited(
              _openModelPicker(
                ModelRoutingRole.summaryAndTitle,
                routing,
                profiles,
              ),
            ),
            onPickEffort: (binding) => unawaited(
              _openEffortPicker(ModelRoutingRole.summaryAndTitle, binding),
            ),
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              '用于上下文压缩与首轮自动标题。',
              style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink2),
            ),
          ),
          const SizedBox(height: 20),
          const QiaoyueSectionHeader(title: '子代理'),
          const SizedBox(height: 8),
          _RoleRoutingCard(
            role: ModelRoutingRole.subagent,
            icon: QiaoyueIcons.subagent,
            resolved: subagentResolved,
            saving: _saving,
            showToolCapabilityWarning: true,
            onPickModel: () => unawaited(
              _openModelPicker(ModelRoutingRole.subagent, routing, profiles),
            ),
            onPickEffort: (binding) => unawaited(
              _openEffortPicker(ModelRoutingRole.subagent, binding),
            ),
            extraRows: [
              QiaoyueSettingsRow(
                key: const ValueKey('routing-subagent-max-turns'),
                icon: QiaoyueIcons.repeat,
                title: '轮次安全阀',
                trailingText: routing.subagentDefaultMaxTurns == 0
                    ? '不限'
                    : '${routing.subagentDefaultMaxTurns} 轮',
                onTap: _saving
                    ? null
                    : () => unawaited(
                        _openMaxTurnsPicker(routing.subagentDefaultMaxTurns),
                      ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              '委派子任务默认使用此模型，失效时不静默切换。',
              style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink2),
            ),
          ),
        ],
      ),
    );
  }
}

class _RoleRoutingCard extends StatelessWidget {
  const _RoleRoutingCard({
    required this.role,
    required this.icon,
    required this.resolved,
    required this.saving,
    required this.onPickModel,
    required this.onPickEffort,
    this.showToolCapabilityWarning = false,
    this.extraRows = const [],
  });

  final ModelRoutingRole role;
  final QiaoyueIconData icon;
  final ResolvedModelRole resolved;
  final bool saving;
  final VoidCallback onPickModel;
  final ValueChanged<ModelSelection> onPickEffort;
  final bool showToolCapabilityWarning;
  final List<Widget> extraRows;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final selection = resolved.selection;
    final binding = resolved.configuredBinding;
    final matchedModel = selection?.profile.models
        .where((m) => m.id == selection.model)
        .firstOrNull;
    final modelDisplayName = matchedModel?.label ?? selection?.model ?? '';

    final String? subtitle;
    final QiaoyueStatusPill pill;
    switch (resolved.status) {
      case ModelRoleResolutionStatus.followingMain:
        subtitle = null;
        pill = const QiaoyueStatusPill(
          label: '跟随主模型',
          tone: QiaoyuePillTone.neutral,
          showDot: false,
        );
      case ModelRoleResolutionStatus.resolved:
        subtitle = '${selection!.profile.name} · $modelDisplayName';
        pill = const QiaoyueStatusPill(
          label: '已指定',
          tone: QiaoyuePillTone.ready,
          showDot: false,
        );
      case ModelRoleResolutionStatus.unavailable:
        subtitle = resolved.unavailableReason ?? '所选模型不可用，请重新选择';
        pill = const QiaoyueStatusPill(
          label: '已失效',
          tone: QiaoyuePillTone.warning,
        );
    }

    final showReasoningRow =
        resolved.isResolved &&
        selection != null &&
        selection.supportsReasoning &&
        binding != null;

    final showToolsWarning =
        showToolCapabilityWarning &&
        resolved.isResolved &&
        selection != null &&
        !selection.supportsTools;

    return QiaoyueGroupedCard(
      children: [
        QiaoyueSettingsRow(
          key: ValueKey('routing-role-${role.name}'),
          icon: icon,
          title: '执行模型',
          subtitle: subtitle,
          trailing: pill,
          onTap: saving ? null : onPickModel,
        ),
        if (resolved.isResolved && selection != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    _CapabilityChip(
                      label: selection.supportsTools ? '支持工具' : '不支持工具',
                      active: selection.supportsTools,
                      warning: showToolsWarning,
                    ),
                    _CapabilityChip(
                      label: selection.supportsImages ? '支持视觉' : '纯文本',
                      active: selection.supportsImages,
                    ),
                    _CapabilityChip(
                      label: selection.supportsReasoning ? '支持思考' : '常规输出',
                      active: selection.supportsReasoning,
                    ),
                  ],
                ),
                if (showToolsWarning) ...[
                  const SizedBox(height: 8),
                  Container(
                    key: ValueKey('routing-no-tools-warning-${role.name}'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: qy.errBg,
                      borderRadius: AppRadius.innerAll,
                      border: Border.all(color: qy.err.withValues(alpha: 0.25)),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 1),
                          child: QiaoyueIcon(
                            QiaoyueIcons.warning,
                            size: 14,
                            color: qy.err,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '当前模型未启用工具能力，委派需要调用工具的子任务时将无法正常执行。',
                            style: TextStyle(
                              fontSize: 12,
                              height: 17 / 12,
                              color: qy.err,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        if (resolved.isUnavailable)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
            child: Container(
              key: ValueKey('routing-unavailable-${role.name}'),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: qy.errBg,
                borderRadius: AppRadius.innerAll,
                border: Border.all(color: qy.err.withValues(alpha: 0.25)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: QiaoyueIcon(
                      QiaoyueIcons.error,
                      size: 14,
                      color: qy.err,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '${resolved.unavailableReason ?? '原模型配置已失效'}。点按上方条目重新选择，或恢复「跟随主对话模型」。',
                      style: TextStyle(
                        fontSize: 12,
                        height: 17 / 12,
                        color: qy.err,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (showReasoningRow)
          QiaoyueSettingsRow(
            key: ValueKey('routing-effort-${role.name}'),
            icon: QiaoyueIcons.reasoning,
            title: '思考强度',
            subtitle: '按目标模型能力单独配置',
            trailingText: binding.reasoningEffort.label,
            onTap: saving ? null : () => onPickEffort(binding),
          ),
        ...extraRows,
      ],
    );
  }
}

class _CapabilityChip extends StatelessWidget {
  const _CapabilityChip({
    required this.label,
    required this.active,
    this.warning = false,
  });

  final String label;
  final bool active;
  final bool warning;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final bg = warning
        ? qy.errBg
        : active
        ? qy.readyBg
        : qy.track;
    final fg = warning
        ? qy.err
        : active
        ? qy.ready
        : qy.ink2;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(11),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11.5,
          height: 15 / 11.5,
          fontWeight: FontWeight.w600,
          color: fg,
        ),
      ),
    );
  }
}

class _ModelPickerChoice {
  const _ModelPickerChoice.followMain()
    : followMain = true,
      profile = null,
      model = null;

  const _ModelPickerChoice.model({
    required ProviderProfile this.profile,
    required ProfileModel this.model,
  }) : followMain = false;

  final bool followMain;
  final ProviderProfile? profile;
  final ProfileModel? model;
}

class _ModelRolePickerSheet extends StatelessWidget {
  const _ModelRolePickerSheet({
    required this.role,
    required this.current,
    required this.profiles,
  });

  final ModelRoutingRole role;
  final ModelSelection? current;
  final List<ProviderProfile> profiles;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final groups = <({ProviderProfile profile, List<ProfileModel> models})>[
      for (final profile in profiles)
        if (profile.models.any((m) => m.enabled))
          (
            profile: profile,
            models: profile.models.where((m) => m.enabled).toList(),
          ),
    ];

    return AppSheet(
      title: '选择${role.label}模型',
      subtitle: role.subtitle,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          QiaoyueGroupedCard(
            children: [
              QiaoyueSettingsRow(
                key: const ValueKey('routing-pick-follow-main'),
                icon: QiaoyueIcons.link,
                title: '跟随主对话模型',
                subtitle: '自动使用当前对话所选模型',
                showChevron: false,
                trailing: current == null
                    ? QiaoyueIcon(
                        QiaoyueIcons.confirm,
                        size: 18,
                        color: qy.accent,
                      )
                    : null,
                onTap: () =>
                    Navigator.of(context)
                        .pop(const _ModelPickerChoice.followMain()),
              ),
            ],
          ),
          if (groups.isEmpty) ...[
            const SizedBox(height: 14),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                '暂无已启用的服务商模型，请先在「服务商与模型」中添加或启用模型。',
                style: TextStyle(fontSize: 13, height: 19 / 13, color: qy.ink2),
              ),
            ),
          ] else ...[
            for (final group in groups) ...[
              const SizedBox(height: 14),
              QiaoyueSectionHeader(title: group.profile.name),
              const SizedBox(height: 6),
              QiaoyueGroupedCard(
                children: [
                  for (final model in group.models)
                    _ModelOptionRow(
                      profile: group.profile,
                      model: model,
                      selected:
                          current?.profileId == group.profile.id &&
                          current?.modelId == model.id,
                      onTap: () => Navigator.of(context).pop(
                        _ModelPickerChoice.model(
                          profile: group.profile,
                          model: model,
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ],
          const SizedBox(height: 16),
        ],
      ),
    );
  }
}

class _ModelOptionRow extends StatelessWidget {
  const _ModelOptionRow({
    required this.profile,
    required this.model,
    required this.selected,
    required this.onTap,
  });

  final ProviderProfile profile;
  final ProfileModel model;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final caps = <String>[
      if (model.supportsTools) '工具',
      if (model.supportsImages) '视觉',
      if (model.supportsReasoning) '思考',
    ].join(' · ');
    final subtitle = caps.isEmpty ? model.id : '${model.id} · $caps';
    return InkWell(
      key: ValueKey('routing-option-${profile.id}-${model.id}'),
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 54),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      model.label,
                      maxLines: 1,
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
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: QiaoyueTypography.mono(
                        fontSize: 11.5,
                        height: 16,
                        color: qy.ink2,
                      ),
                    ),
                  ],
                ),
              ),
              if (selected) ...[
                const SizedBox(width: 8),
                QiaoyueIcon(QiaoyueIcons.confirm, size: 18, color: qy.accent),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ReasoningEffortSheet extends StatelessWidget {
  const _ReasoningEffortSheet({required this.title, required this.current});

  final String title;
  final ReasoningEffort current;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return AppSheet(
      title: title,
      scrollableChild: false,
      fitContent: true,
      child: QiaoyueGroupedCard(
        children: [
          for (final effort in ReasoningEffort.values)
            QiaoyueSettingsRow(
              key: ValueKey('routing-effort-option-${effort.name}'),
              icon: QiaoyueIcons.reasoning,
              title: effort.label,
              showChevron: false,
              trailing: current == effort
                  ? QiaoyueIcon(
                      QiaoyueIcons.confirm,
                      size: 18,
                      color: qy.accent,
                    )
                  : null,
              onTap: () => Navigator.of(context).pop(effort),
            ),
        ],
      ),
    );
  }
}
