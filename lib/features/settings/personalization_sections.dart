import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_control_style.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_dropdown.dart';
import '../../core/widgets/app_elastic_switch.dart';
import '../../core/widgets/app_loading_indicator.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/memory_consolidation.dart';
import '../../data/models/model_cost.dart';
import '../../data/models/personalization.dart';
import '../../data/models/tool_policy.dart';
import '../../data/repositories/memory_consolidation_repository.dart';

String memoryWriteApprovalLabel(ToolPolicy policy) => switch (policy) {
  ToolPolicy.allow => '自动允许',
  ToolPolicy.ask => '写入前确认',
  ToolPolicy.deny => '禁止模型写入',
};

/// 长期记忆默认策略分区（总开关、读写范围、写入审批、主动注入与管理入口）。
class PersonalizationMemoryPolicySection extends StatelessWidget {
  const PersonalizationMemoryPolicySection({
    required this.settings,
    required this.enabled,
    required this.onChanged,
    required this.onManageMemories,
    super.key,
  });

  final GlobalPersonalizationSettings settings;
  final bool enabled;
  final ValueChanged<GlobalPersonalizationSettings> onChanged;
  final VoidCallback onManageMemories;

  @override
  Widget build(BuildContext context) {
    final memoryActive = enabled && settings.memoryEnabled;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const QiaoyueSectionHeader(title: '长期记忆默认策略'),
        const SizedBox(height: 8),
        QiaoyueGroupedCard(
          children: [
            QiaoyueSettingsRow(
              key: const ValueKey('personalization-memory-enabled'),
              icon: QiaoyueIcons.memory,
              title: '启用长期记忆',
              subtitle: '作为全部助手与会话的长期记忆总上限',
              showChevron: false,
              trailing: AppElasticSwitch(
                value: settings.memoryEnabled,
                onChanged: enabled
                    ? (v) => onChanged(settings.copyWith(memoryEnabled: v))
                    : null,
              ),
              onTap: enabled
                  ? () => onChanged(
                      settings.copyWith(memoryEnabled: !settings.memoryEnabled),
                    )
                  : null,
            ),
            QiaoyueSettingsRow(
              key: const ValueKey('personalization-proactive-injection'),
              icon: QiaoyueIcons.prompt,
              title: '主动记忆注入',
              subtitle: '按本轮话题自动检索相关记忆并附带临时快照',
              showChevron: false,
              trailing: AppElasticSwitch(
                value: settings.proactiveInjectionEnabled,
                onChanged: memoryActive
                    ? (v) => onChanged(
                        settings.copyWith(proactiveInjectionEnabled: v),
                      )
                    : null,
              ),
              onTap: memoryActive
                  ? () => onChanged(
                      settings.copyWith(
                        proactiveInjectionEnabled:
                            !settings.proactiveInjectionEnabled,
                      ),
                    )
                  : null,
            ),
            QiaoyueSettingsRow(
              key: const ValueKey('personalization-semantic-hybrid'),
              icon: QiaoyueIcons.search,
              title: '混合语义检索',
              subtitle: '结合关键词与语义相似度排序，提高中文召回质量',
              showChevron: false,
              trailing: AppElasticSwitch(
                value: settings.semanticHybridEnabled,
                onChanged: memoryActive
                    ? (v) =>
                          onChanged(settings.copyWith(semanticHybridEnabled: v))
                    : null,
              ),
              onTap: memoryActive
                  ? () => onChanged(
                      settings.copyWith(
                        semanticHybridEnabled: !settings.semanticHybridEnabled,
                      ),
                    )
                  : null,
            ),
            QiaoyueSettingsRow(
              key: const ValueKey('personalization-open-memories'),
              icon: QiaoyueIcons.database,
              title: '管理长期记忆',
              subtitle: '查看、置顶、编辑记忆、摘要与遗忘抑制记录',
              onTap: onManageMemories,
            ),
          ],
        ),
        const SizedBox(height: 14),
        const QiaoyueFieldLabel('默认读取范围上限'),
        AppDropdown<MemoryAccessScope>(
          key: const ValueKey('personalization-read-scope'),
          label: '默认读取范围上限',
          value: settings.memoryReadScope,
          options: {for (final s in MemoryAccessScope.values) s: s.label},
          onChanged: memoryActive
              ? (v) => onChanged(settings.copyWith(memoryReadScope: v))
              : null,
        ),
        const SizedBox(height: 12),
        const QiaoyueFieldLabel('默认写入范围上限'),
        AppDropdown<MemoryAccessScope>(
          key: const ValueKey('personalization-write-scope'),
          label: '默认写入范围上限',
          value: settings.memoryWriteScope,
          options: {for (final s in MemoryAccessScope.values) s: s.label},
          onChanged: memoryActive
              ? (v) => onChanged(settings.copyWith(memoryWriteScope: v))
              : null,
        ),
        const SizedBox(height: 12),
        const QiaoyueFieldLabel('写入审批策略'),
        AppDropdown<ToolPolicy>(
          key: const ValueKey('personalization-write-approval'),
          label: '写入审批策略',
          value: settings.memoryWriteApproval,
          options: {
            for (final p in ToolPolicy.values) p: memoryWriteApprovalLabel(p),
          },
          onChanged: memoryActive
              ? (v) => onChanged(settings.copyWith(memoryWriteApproval: v))
              : null,
        ),
      ],
    );
  }
}

/// 跨会话参考、主动上下文来源与动态预算分区。
class PersonalizationRecallAndSourcesSection extends StatelessWidget {
  const PersonalizationRecallAndSourcesSection({
    required this.settings,
    required this.enabled,
    required this.customBudgetController,
    required this.onChanged,
    super.key,
  });

  final GlobalPersonalizationSettings settings;
  final bool enabled;
  final TextEditingController customBudgetController;
  final ValueChanged<GlobalPersonalizationSettings> onChanged;

  @override
  Widget build(BuildContext context) {
    final recall = settings.recall;
    final budget = settings.budget;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const QiaoyueSectionHeader(title: '历史会话参考与感知来源'),
        const SizedBox(height: 8),
        QiaoyueGroupedCard(
          children: [
            QiaoyueSettingsRow(
              key: const ValueKey('personalization-recent-conversations'),
              icon: QiaoyueIcons.conversation,
              title: '注入近期会话摘要',
              subtitle: '独立于长期记忆，仅包含已授权的常规会话',
              showChevron: false,
              trailing: AppElasticSwitch(
                value: recall.recentConversationsEnabled,
                onChanged: enabled
                    ? (v) => onChanged(
                        settings.copyWith(
                          recall: recall.copyWith(
                            recentConversationsEnabled: v,
                          ),
                        ),
                      )
                    : null,
              ),
              onTap: enabled
                  ? () => onChanged(
                      settings.copyWith(
                        recall: recall.copyWith(
                          recentConversationsEnabled:
                              !recall.recentConversationsEnabled,
                        ),
                      ),
                    )
                  : null,
            ),
            QiaoyueSettingsRow(
              key: const ValueKey('personalization-cross-conv-search'),
              icon: QiaoyueIcons.history,
              title: '允许按需检索跨会话历史',
              subtitle: '向模型提供 search_history 与 read_conversation 工具',
              showChevron: false,
              trailing: AppElasticSwitch(
                value: recall.crossConversationSearchEnabled,
                onChanged: enabled
                    ? (v) => onChanged(
                        settings.copyWith(
                          recall: recall.copyWith(
                            crossConversationSearchEnabled: v,
                          ),
                        ),
                      )
                    : null,
              ),
              onTap: enabled
                  ? () => onChanged(
                      settings.copyWith(
                        recall: recall.copyWith(
                          crossConversationSearchEnabled:
                              !recall.crossConversationSearchEnabled,
                        ),
                      ),
                    )
                  : null,
            ),
            QiaoyueSettingsRow(
              icon: QiaoyueIcons.project,
              title: '项目指令与资料感知',
              subtitle: '在项目会话中注入项目说明与项目规范',
              showChevron: false,
              trailing: AppElasticSwitch(
                value: settings.projectContextEnabled,
                onChanged: enabled
                    ? (v) =>
                          onChanged(settings.copyWith(projectContextEnabled: v))
                    : null,
              ),
              onTap: enabled
                  ? () => onChanged(
                      settings.copyWith(
                        projectContextEnabled: !settings.projectContextEnabled,
                      ),
                    )
                  : null,
            ),
            QiaoyueSettingsRow(
              icon: QiaoyueIcons.localTime,
              title: '时间、时区与工作区感知',
              subtitle: '提供当前时间、时区与工作区状态摘要',
              showChevron: false,
              trailing: AppElasticSwitch(
                value: settings.environmentContextEnabled,
                onChanged: enabled
                    ? (v) => onChanged(
                        settings.copyWith(environmentContextEnabled: v),
                      )
                    : null,
              ),
              onTap: enabled
                  ? () => onChanged(
                      settings.copyWith(
                        environmentContextEnabled:
                            !settings.environmentContextEnabled,
                      ),
                    )
                  : null,
            ),
            QiaoyueSettingsRow(
              icon: QiaoyueIcons.widget,
              title: '生成式界面状态感知',
              subtitle: '接入当前交互视图状态（无可用视图时自动跳过）',
              showChevron: false,
              trailing: AppElasticSwitch(
                value: settings.uiPerceptionEnabled,
                onChanged: enabled
                    ? (v) =>
                          onChanged(settings.copyWith(uiPerceptionEnabled: v))
                    : null,
              ),
              onTap: enabled
                  ? () => onChanged(
                      settings.copyWith(
                        uiPerceptionEnabled: !settings.uiPerceptionEnabled,
                      ),
                    )
                  : null,
            ),
            QiaoyueSettingsRow(
              key: const ValueKey('personalization-auto-budget'),
              icon: QiaoyueIcons.gauge,
              title: '动态上下文预算',
              subtitle: '按有效输入窗口 10% 自适应（2048–32768 token）',
              showChevron: false,
              trailing: AppElasticSwitch(
                value: budget.autoBudget,
                onChanged: enabled
                    ? (v) => onChanged(
                        settings.copyWith(
                          budget: budget.copyWith(autoBudget: v),
                        ),
                      )
                    : null,
              ),
              onTap: enabled
                  ? () => onChanged(
                      settings.copyWith(
                        budget: budget.copyWith(autoBudget: !budget.autoBudget),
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
                    label: '近期会话条数',
                    value: _closestOption(
                      recall.recentConversationLimit,
                      const [3, 5, 8, 12],
                    ),
                    options: const {3: '3 条', 5: '5 条', 8: '8 条', 12: '12 条'},
                    onChanged: enabled
                        ? (v) => onChanged(
                            settings.copyWith(
                              recall: recall.copyWith(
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
                    label: '历史回溯天数',
                    value: _closestOption(recall.lookbackDays, const [
                      7,
                      14,
                      30,
                      90,
                      180,
                    ]),
                    options: const {
                      7: '7 天',
                      14: '14 天',
                      30: '30 天',
                      90: '90 天',
                      180: '180 天',
                    },
                    onChanged: enabled
                        ? (v) => onChanged(
                            settings.copyWith(
                              recall: recall.copyWith(lookbackDays: v),
                            ),
                          )
                        : null,
                  ),
                ],
              ),
            ),
          ],
        ),
        if (!budget.autoBudget) ...[
          const SizedBox(height: 12),
          const QiaoyueFieldLabel('自定义预算上限（token）'),
          TextFormField(
            key: const ValueKey('personalization-custom-budget'),
            controller: customBudgetController,
            enabled: enabled,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(hintText: '建议 2048–32768'),
            onChanged: (raw) {
              final parsed = int.tryParse(raw.trim());
              onChanged(
                settings.copyWith(
                  budget: budget.copyWith(
                    customMaxTokens: parsed,
                    clearCustomMaxTokens: parsed == null,
                  ),
                ),
              );
            },
          ),
        ],
      ],
    );
  }
}

/// 异步自动记忆整理（Dreaming）配置与统计分区。
class PersonalizationDreamingSection extends ConsumerWidget {
  const PersonalizationDreamingSection({
    required this.settings,
    required this.enabled,
    required this.runningNow,
    required this.onChanged,
    required this.onPickModel,
    required this.onClearModel,
    required this.onRunNow,
    required this.onOpenRecords,
    super.key,
  });

  final GlobalPersonalizationSettings settings;
  final bool enabled;
  final bool runningNow;
  final ValueChanged<GlobalPersonalizationSettings> onChanged;
  final VoidCallback onPickModel;
  final VoidCallback onClearModel;
  final VoidCallback onRunNow;
  final VoidCallback onOpenRecords;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final qy = context.qy;
    final dreaming = settings.dreaming;
    final active = enabled && settings.memoryEnabled;
    final dreamingActive = active && dreaming.enabled;
    final stats = ref.watch(memoryConsolidationStatsProvider).value;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const QiaoyueSectionHeader(title: '自动记忆整理'),
        const SizedBox(height: 8),
        QiaoyueGroupedCard(
          children: [
            QiaoyueSettingsRow(
              key: const ValueKey('personalization-dreaming-enabled'),
              icon: QiaoyueIcons.summarize,
              title: '开启自动记忆整理',
              subtitle: '在空闲或累计新消息后按检查点增量沉淀记忆与摘要',
              showChevron: false,
              trailing: AppElasticSwitch(
                value: dreaming.enabled,
                onChanged: active
                    ? (v) => onChanged(
                        settings.copyWith(
                          dreaming: dreaming.copyWith(enabled: v),
                        ),
                      )
                    : null,
              ),
              onTap: active
                  ? () => onChanged(
                      settings.copyWith(
                        dreaming: dreaming.copyWith(enabled: !dreaming.enabled),
                      ),
                    )
                  : null,
            ),
            QiaoyueSettingsRow(
              key: const ValueKey('personalization-dreaming-model'),
              icon: QiaoyueIcons.cloud,
              title: '整理模型',
              subtitle: '留空时沿用原会话同服务商模型',
              showChevron: false,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    constraints: const BoxConstraints(
                      minHeight: 30,
                      maxWidth: 150,
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: qy.code,
                      borderRadius: AppRadius.tagAll,
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      dreaming.modelSelection?.modelId ?? '同服务商默认',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: qy.ink,
                      ),
                    ),
                  ),
                  if (dreaming.modelSelection != null) ...[
                    const SizedBox(width: 4),
                    InkWell(
                      onTap: dreamingActive ? onClearModel : null,
                      borderRadius: BorderRadius.circular(14),
                      child: Padding(
                        padding: const EdgeInsets.all(6),
                        child: QiaoyueIcon(
                          QiaoyueIcons.close,
                          size: 14,
                          color: qy.ink2,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              onTap: dreamingActive ? onPickModel : null,
            ),
            QiaoyueSettingsRow(
              key: const ValueKey('personalization-dreaming-cross-provider'),
              icon: QiaoyueIcons.route,
              title: '允许跨服务商传输历史',
              subtitle: '关闭时不同服务商的整理模型不会接收其他服务商的对话增量',
              showChevron: false,
              trailing: AppElasticSwitch(
                value: dreaming.allowCrossProvider,
                onChanged: dreamingActive
                    ? (v) => onChanged(
                        settings.copyWith(
                          dreaming: dreaming.copyWith(allowCrossProvider: v),
                        ),
                      )
                    : null,
              ),
              onTap: dreamingActive
                  ? () => onChanged(
                      settings.copyWith(
                        dreaming: dreaming.copyWith(
                          allowCrossProvider: !dreaming.allowCrossProvider,
                        ),
                      ),
                    )
                  : null,
            ),
          ],
        ),
        const SizedBox(height: 12),
        const QiaoyueFieldLabel('自动整理写入策略'),
        AppDropdown<DreamingWritePolicy>(
          label: '自动整理写入策略',
          value: dreaming.writePolicy,
          options: {for (final p in DreamingWritePolicy.values) p: p.label},
          onChanged: dreamingActive
              ? (v) => onChanged(
                  settings.copyWith(
                    dreaming: dreaming.copyWith(writePolicy: v),
                  ),
                )
              : null,
        ),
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
                    value: _closestOption(dreaming.messageThreshold, const [
                      10,
                      20,
                      40,
                      80,
                    ]),
                    options: const {
                      10: '10 条',
                      20: '20 条',
                      40: '40 条',
                      80: '80 条',
                    },
                    onChanged: dreamingActive
                        ? (v) => onChanged(
                            settings.copyWith(
                              dreaming: dreaming.copyWith(messageThreshold: v),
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
                    value: _closestOption(dreaming.idleMinutes, const [
                      5,
                      10,
                      30,
                      60,
                    ]),
                    options: const {
                      5: '5 分钟',
                      10: '10 分钟',
                      30: '30 分钟',
                      60: '60 分钟',
                    },
                    onChanged: dreamingActive
                        ? (v) => onChanged(
                            settings.copyWith(
                              dreaming: dreaming.copyWith(idleMinutes: v),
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
        const QiaoyueFieldLabel('每日参考费用上限'),
        AppDropdown<double>(
          label: '每日参考费用上限',
          value: _closestDoubleOption(dreaming.dailyCostLimitUsd, const [
            0.2,
            0.5,
            1.0,
            5.0,
            0.0,
          ]),
          options: {
            0.2: r'$0.20 / 天',
            0.5: r'$0.50 / 天',
            1.0: r'$1.00 / 天',
            5.0: r'$5.00 / 天',
            0.0: '不限费用',
          },
          onChanged: dreamingActive
              ? (v) => onChanged(
                  settings.copyWith(
                    dreaming: dreaming.copyWith(dailyCostLimitUsd: v),
                  ),
                )
              : null,
        ),
        const SizedBox(height: 12),
        QiaoyueGroupedCard(
          children: [
            QiaoyueSettingsRow(
              key: const ValueKey('personalization-dreaming-records'),
              icon: QiaoyueIcons.logs,
              title: '整理记录',
              subtitle: _recordsSubtitle(stats, runningNow: runningNow),
              trailing: _recordsTrailingPill(stats, runningNow: runningNow),
              onTap: onOpenRecords,
            ),
          ],
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          key: const ValueKey('personalization-run-dreaming-now'),
          style: AppControlStyle.secondaryOutlined(context),
          onPressed: dreamingActive && !runningNow ? onRunNow : null,
          icon: runningNow
              ? const AppLoadingIndicator.small()
              : const QiaoyueIcon(QiaoyueIcons.refresh, size: 16),
          label: Text(
            runningNow
                ? ((stats?.queuedJobs ?? 0) > 0
                      ? '正在整理…（排队 ${stats!.queuedJobs}）'
                      : '正在整理…')
                : '立即整理',
          ),
        ),
      ],
    );
  }
}

String _recordsSubtitle(
  MemoryConsolidationStats? stats, {
  required bool runningNow,
}) {
  if (stats == null || stats.totalJobs == 0) {
    return runningNow ? '正在检查增量消息并执行整理…' : '查看每次整理的状态、详情与未完成原因';
  }
  final prefix = runningNow ? '正在整理中 · ' : '';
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

int _closestOption(int value, List<int> options) {
  if (options.contains(value)) return value;
  var best = options.first;
  for (final item in options) {
    if ((item - value).abs() < (best - value).abs()) best = item;
  }
  return best;
}

double _closestDoubleOption(double value, List<double> options) {
  for (final item in options) {
    if ((item - value).abs() < 0.001) return item;
  }
  return options[1];
}
