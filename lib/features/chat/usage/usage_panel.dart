import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/app_option_sheet.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/datasources/local/model_catalog_cache.dart';
import '../../../data/models/generation_speed.dart';
import '../../../data/models/model_catalog.dart';
import '../../../data/models/model_cost.dart';
import '../../../data/models/model_request_record.dart';
import '../../../data/models/token_usage.dart';
import '../../../data/repositories/agent_run_repository.dart';
import '../../../data/repositories/model_request_repository.dart';
import '../../../data/repositories/provider_profile_repository.dart';
import '../../../core/widgets/icons/icons.dart';
import '../context/context_debug_sheet.dart';

String cacheRateLabel(double? rate) => rate == null
    ? '不适用'
    : '${(math.min(1000, (rate * 1000).floor()) / 10).toStringAsFixed(1)}%';

String usageFieldLabel(UsageField field) => switch (field) {
  UsageField.promptTokens => '输入总量',
  UsageField.uncachedInputTokens => '普通输入',
  UsageField.cacheReadTokens => '缓存读取',
  UsageField.cacheWriteTokens => '缓存写入',
  UsageField.outputTokens => '输出（含推理）',
  UsageField.reasoningTokens => '推理子项',
  UsageField.totalTokens => '总消耗',
};

String requestPurposeLabel(ModelRequestPurpose purpose) => switch (purpose) {
  ModelRequestPurpose.chat => '主聊天',
  ModelRequestPurpose.contextSummary => '历史摘要',
  ModelRequestPurpose.turnPrefixSummary => '任务前缀摘要',
  ModelRequestPurpose.conversationTitle => '会话标题',
  ModelRequestPurpose.subagent => '子代理',
  ModelRequestPurpose.memoryConsolidation => '自动记忆整理',
  ModelRequestPurpose.memoryEmbedding => '记忆向量',
};

String requestStatusLabel(ModelRequestStatus status) => switch (status) {
  ModelRequestStatus.prepared => '准备中（未请求）',
  ModelRequestStatus.running => '进行中',
  ModelRequestStatus.completed => '完成',
  ModelRequestStatus.failed => '失败',
  ModelRequestStatus.cancelled => '已停止',
  ModelRequestStatus.interrupted => '已中断',
};

QiaoyuePillTone _requestStatusTone(ModelRequestStatus status) =>
    switch (status) {
      ModelRequestStatus.completed => QiaoyuePillTone.ready,
      ModelRequestStatus.running ||
      ModelRequestStatus.prepared => QiaoyuePillTone.progress,
      ModelRequestStatus.failed ||
      ModelRequestStatus.interrupted => QiaoyuePillTone.warning,
      ModelRequestStatus.cancelled => QiaoyuePillTone.neutral,
    };

String costTotalsSummaryLabel(RequestCostTotals cost) {
  if (cost.requestCount == 0) return '预估费用：未提供';
  if (cost.totalUsd == null) {
    if (cost.unknownPriceRequests > 0) {
      return '预估费用：未知（目录无单价）';
    }
    return '预估费用：未提供';
  }
  final formatted = formatUsdCost(cost.totalUsd!);
  if (cost.isComplete) {
    return '预估费用：$formatted（目录参考价）';
  }
  final suffix = <String>[];
  if (cost.unknownPriceRequests > 0) {
    suffix.add('${cost.unknownPriceRequests} 次未知单价');
  }
  if (cost.missingUsageRequests > 0) {
    suffix.add('${cost.missingUsageRequests} 次用量未提供');
  }
  final detail = suffix.isEmpty ? '' : ' · ${suffix.join('，')}';
  return '已估算费用：$formatted · 覆盖 ${cost.pricedRequests}/${cost.requestCount} 次$detail';
}

String costCompactValueLabel(RequestCostTotals cost) {
  if (cost.requestCount == 0) return '未提供';
  if (cost.totalUsd == null) {
    return cost.unknownPriceRequests > 0 ? '未知' : '未提供';
  }
  final formatted = formatUsdCost(cost.totalUsd!);
  if (cost.isComplete) return formatted;
  return '$formatted（部分）';
}

String requestCostLabel(
  RequestCostEstimate estimate,
) => switch (estimate.status) {
  CostEstimateStatus.estimated =>
    '${formatUsdCost(estimate.totalUsd!)}'
        '${estimate.appliedTierAbove == null ? '' : '（>${_formatTierTokens(estimate.appliedTierAbove!)} 阶梯价）'}',
  CostEstimateStatus.unknownPrice => '未知（目录无该模型单价）',
  CostEstimateStatus.missingUsage => '未提供',
};

String _formatTierTokens(int tokens) {
  if (tokens >= 1000 && tokens % 1000 == 0) return '${tokens ~/ 1000}K';
  return '$tokens';
}

Future<void> showUsageSheet(
  BuildContext context, {
  required String conversationId,
  String? runId,
  Map<String, String> presetIdByProfileId = const {},
}) => showAppOptionSheet<void>(
  context: context,
  backgroundColor: Colors.transparent,
  builder: (context) => AppSheet(
    title: '用量与费用',
    child: ListView(
      padding: const EdgeInsets.fromLTRB(0, AppSpacing.xs, 0, AppSpacing.xl),
      children: [
        UsagePanel(
          conversationId: conversationId,
          runId: runId,
          presetIdByProfileId: presetIdByProfileId,
        ),
      ],
    ),
  ),
);

class UsagePanel extends ConsumerStatefulWidget {
  const UsagePanel({
    required this.conversationId,
    this.runId,
    this.presetIdByProfileId = const {},
    super.key,
  });
  final String conversationId;
  final String? runId;
  final Map<String, String> presetIdByProfileId;
  @override
  ConsumerState<UsagePanel> createState() => _UsagePanelState();
}

class _UsagePanelState extends ConsumerState<UsagePanel> {
  bool _session = false;
  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final records = ref.watch(
      conversationRequestsProvider(widget.conversationId),
    );
    return records.when(
      loading: () => const Center(child: AppLoadingIndicator()),
      error: (e, _) => QiaoyueStatusBanner(
        icon: QiaoyueIcons.error,
        title: e is Failure ? e.userMessage : '读取用量失败',
        tone: QiaoyuePillTone.warning,
      ),
      data: (all) {
        final runs =
            ref.watch(conversationRunsProvider(widget.conversationId)).value ??
            const [];
        final parentByRunId = {
          for (final run in runs)
            if (run.parentRunId != null) run.id: run.parentRunId!,
        };
        String rootRunIdOf(String id) {
          var current = id;
          final visited = <String>{};
          while (parentByRunId.containsKey(current) && visited.add(current)) {
            current = parentByRunId[current]!;
          }
          return current;
        }

        final targetRootRunId = widget.runId != null
            ? rootRunIdOf(widget.runId!)
            : all
                  .where((r) => r.isActual && r.runId != null)
                  .map((r) => rootRunIdOf(r.runId!))
                  .firstOrNull;
        final session = _session || targetRootRunId == null;
        final visible = session
            ? all
            : all
                  .where(
                    (r) =>
                        r.runId != null &&
                        rootRunIdOf(r.runId!) == targetRootRunId,
                  )
                  .toList();
        final totals = RequestUsageTotals(visible);
        final catalog =
            ref.watch(modelCatalogProvider).value ?? ModelCatalog.empty;
        final loadedProfiles =
            ref.watch(providerProfilesProvider).value ?? const [];
        final mergedPresets = <String, String>{
          for (final profile in loadedProfiles) profile.id: profile.presetId,
          ...widget.presetIdByProfileId,
        };
        final costTotals = summarizeRequestCosts(
          totals,
          catalog: catalog,
          presetIdByProfileId: mergedPresets,
        );
        final summaryCount = totals.requests
            .where(
              (r) =>
                  r.purpose == ModelRequestPurpose.contextSummary ||
                  r.purpose == ModelRequestPurpose.turnPrefixSummary ||
                  r.purpose == ModelRequestPurpose.conversationTitle,
            )
            .length;
        final subagentCount = totals.requests
            .where((r) => r.purpose == ModelRequestPurpose.subagent)
            .length;
        final cacheCount = totals.cacheRequests.length;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            QiaoyueSegmentedControl<bool>(
              value: session,
              options: [
                (value: false, label: widget.runId == null ? '本次运行' : '所属运行'),
                const (value: true, label: '整个会话'),
              ],
              onChanged: (value) {
                if (!value && targetRootRunId == null) return;
                setState(() => _session = value);
              },
            ),
            const SizedBox(height: 12),
            Text(
              '已报告用量 · ${totals.requestCount} 次实际请求'
              '（摘要/标题 $summaryCount 次'
              '${subagentCount > 0 ? ' · 子代理 $subagentCount 次' : ''}）',
              style: TextStyle(
                fontSize: 13.5,
                height: 20 / 13.5,
                fontWeight: FontWeight.w600,
                color: qy.ink,
                fontFeatures: QiaoyueTypography.tabularFeatures,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '仅统计有请求记录的已报告用量；升级前档案与继承记录不计入。',
              style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink2),
            ),
            if (totals.includesPending) ...[
              const SizedBox(height: 8),
              const QiaoyueStatusBanner(
                icon: QiaoyueIcons.pending,
                title: '包含进行中请求，统计尚未收口',
                tone: QiaoyuePillTone.progress,
              ),
            ],
            const SizedBox(height: 12),
            if (totals.requestCount == 0)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  '此范围尚无请求计量记录',
                  style: TextStyle(fontSize: 13, color: qy.ink2),
                ),
              ),
            QiaoyueGroupedCard(
              children: [
                for (final field in UsageField.values)
                  Builder(
                    builder: (context) {
                      final metric = totals.metric(field);
                      final detail =
                          '${metric.knownRequests == 0 ? '未提供' : metric.tokens}'
                          '${metric.unknownRequests == 0 ? '' : ' · ${metric.unknownRequests} 次请求未提供'}';
                      return Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 9,
                        ),
                        child: Text(
                          '${usageFieldLabel(field)}：$detail',
                          style: TextStyle(
                            fontSize: 13,
                            height: 18 / 13,
                            color: qy.ink,
                            fontFeatures: QiaoyueTypography.tabularFeatures,
                          ),
                        ),
                      );
                    },
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 9,
                  ),
                  child: Text(
                    cacheCount == 0
                        ? '缓存命中率：未提供'
                        : '${totals.completeCacheCoverage ? '缓存命中率' : '已报告请求命中率'}：${cacheRateLabel(totals.cacheHitRate)} · 覆盖 $cacheCount/${totals.requestCount} 次',
                    style: TextStyle(
                      fontSize: 13,
                      height: 18 / 13,
                      fontWeight: FontWeight.w500,
                      color: qy.ink,
                      fontFeatures: QiaoyueTypography.tabularFeatures,
                    ),
                  ),
                ),
                Padding(
                  key: const ValueKey('usage-estimated-cost'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 9,
                  ),
                  child: Text(
                    costTotalsSummaryLabel(costTotals),
                    style: TextStyle(
                      fontSize: 13,
                      height: 18 / 13,
                      fontWeight: FontWeight.w600,
                      color: qy.ink,
                      fontFeatures: QiaoyueTypography.tabularFeatures,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              '费用按 models.dev 目录单价估算（美元），未知单价标注为「未知」，实际以服务商账单为准。',
              style: TextStyle(
                fontSize: 11.5,
                height: 17 / 11.5,
                color: qy.ink2,
              ),
            ),
            const SizedBox(height: 10),
            for (final purpose in [
              ModelRequestPurpose.chat,
              ModelRequestPurpose.subagent,
              ModelRequestPurpose.contextSummary,
              ModelRequestPurpose.turnPrefixSummary,
              ModelRequestPurpose.conversationTitle,
              ModelRequestPurpose.memoryConsolidation,
            ])
              if (totals.requests.any((r) => r.purpose == purpose))
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    '${requestPurposeLabel(purpose)}：${totals.requests.where((r) => r.purpose == purpose).length} 次请求',
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 18 / 12.5,
                      color: qy.ink2,
                      fontFeatures: QiaoyueTypography.tabularFeatures,
                    ),
                  ),
                ),
            const SizedBox(height: 12),
            QiaoyueGroupedCard(
              children: [
                QiaoyueSettingsRow(
                  key: const ValueKey('open-context-debug-sheet'),
                  icon: QiaoyueIcons.logs,
                  title: '上下文调试',
                  subtitle: '查看最近装配来源、预算分桶与自动整理统计',
                  onTap: () => showContextDebugSheet(
                    context,
                    conversationId: widget.conversationId,
                  ),
                ),
              ],
            ),
            if (visible.isNotEmpty) ...[
              const SizedBox(height: 12),
              const QiaoyueSectionHeader(title: '请求明细'),
              const SizedBox(height: 8),
              for (final record in visible) ...[
                RequestUsageTile(
                  record: record,
                  costEstimate: record.isActual
                      ? costTotals.byRequestId[record.id]
                      : null,
                ),
                const SizedBox(height: 8),
              ],
            ],
          ],
        );
      },
    );
  }
}

class RequestUsageTile extends StatelessWidget {
  const RequestUsageTile({required this.record, this.costEstimate, super.key});
  final ModelRequestRecord record;
  final RequestCostEstimate? costEstimate;

  String _subtitleText() {
    var base =
        '${record.requestedModelId}${record.isInherited ? ' · 继承记录，不计本会话消耗' : ''}';
    final tps = record.timing?.tokensPerSecond;
    if (tps != null) {
      base = '$base · ${formatTokensPerSecond(tps)}';
    }
    final est = costEstimate;
    if (est == null) return base;
    return switch (est.status) {
      CostEstimateStatus.estimated => '$base · ${formatUsdCost(est.totalUsd!)}',
      CostEstimateStatus.unknownPrice => '$base · 费用未知',
      CostEstimateStatus.missingUsage => base,
    };
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Material(
      color: qy.surface,
      shape: RoundedRectangleBorder(
        borderRadius: AppRadius.cardAll,
        side: BorderSide(color: qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          key: PageStorageKey('request-${record.id}'),
          tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
          iconColor: qy.ink2,
          collapsedIconColor: qy.ink2,
          title: Row(
            children: [
              Expanded(
                child: Text(
                  '${requestPurposeLabel(record.purpose)} · ${requestStatusLabel(record.status)}',
                  style: TextStyle(
                    fontSize: 14,
                    height: 20 / 14,
                    fontWeight: FontWeight.w500,
                    color: qy.ink,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              QiaoyueStatusPill(
                label: requestStatusLabel(record.status),
                tone: _requestStatusTone(record.status),
              ),
            ],
          ),
          subtitle: Text(
            _subtitleText(),
            style: TextStyle(
              fontSize: 12,
              height: 17 / 12,
              color: qy.ink2,
              fontFeatures: QiaoyueTypography.tabularFeatures,
            ),
          ),
          childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const QiaoyueDashedDivider(),
            const SizedBox(height: 10),
            Text(
              '${record.createdAt.toLocal()} · 尝试 ${record.attemptIndex}',
              style: QiaoyueTypography.mono(
                fontSize: 11.5,
                height: 17,
                color: qy.ink2,
              ),
            ),
            if (record.responseModelId case final model?)
              Text(
                '服务端模型：$model',
                style: TextStyle(fontSize: 12.5, color: qy.ink2),
              ),
            const SizedBox(height: 6),
            for (final field in UsageField.values)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 1.5),
                child: Text(
                  '${usageFieldLabel(field)}：${record.usage?.value(field) ?? '未提供'}'
                  '${record.usage?.source(field) == UsageSource.derived ? '（可靠推导）' : ''}'
                  '${record.usage?.invalidFields.contains(field) == true ? '（字段异常）' : ''}',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 18 / 12.5,
                    color: qy.ink3,
                    fontFeatures: QiaoyueTypography.tabularFeatures,
                  ),
                ),
              ),
            const SizedBox(height: 4),
            Text(
              record.usage?.value(UsageField.promptTokens) == null ||
                      record.usage?.value(UsageField.cacheReadTokens) == null
                  ? '缓存命中率：未提供'
                  : '缓存命中率：${cacheRateLabel(record.usage?.cacheHitRate)}',
              style: TextStyle(
                fontSize: 12.5,
                height: 18 / 12.5,
                color: qy.ink,
                fontFeatures: QiaoyueTypography.tabularFeatures,
              ),
            ),
            if (costEstimate case final est?) ...[
              const SizedBox(height: 3),
              Text(
                '预估费用：${requestCostLabel(est)}',
                style: TextStyle(
                  fontSize: 12.5,
                  height: 18 / 12.5,
                  fontWeight: FontWeight.w500,
                  color: qy.ink,
                  fontFeatures: QiaoyueTypography.tabularFeatures,
                ),
              ),
              if (est.isEstimated)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    [
                      '输入 ${formatUsdCost(est.inputUsd!)}',
                      if ((est.cacheReadUsd ?? 0) > 0)
                        '缓存读 ${formatUsdCost(est.cacheReadUsd!)}',
                      if ((est.cacheWriteUsd ?? 0) > 0)
                        '缓存写 ${formatUsdCost(est.cacheWriteUsd!)}',
                      '输出 ${formatUsdCost(est.outputUsd!)}',
                    ].join(' · '),
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 17 / 11.5,
                      color: qy.ink2,
                      fontFeatures: QiaoyueTypography.tabularFeatures,
                    ),
                  ),
                ),
            ],
            if (record.timing case final timing?) ...[
              if (timing.tokensPerSecond case final tps?)
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Text(
                    '生成速度：${formatTokensPerSecond(tps)}'
                    '（${timing.tokenSource == OutputTokenSource.reported ? '服务端用量' : '本地估算'} · '
                    '${timing.durationBasis == GenerationDurationBasis.decode ? '纯解码' : '整请求'}）',
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 18 / 12.5,
                      fontWeight: FontWeight.w500,
                      color: qy.ink,
                      fontFeatures: QiaoyueTypography.tabularFeatures,
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  [
                    if (timing.firstTokenLatencyMs case final ttft?)
                      '首字延迟 ${formatSpeedDuration(ttft)}',
                    '${timing.durationBasis == GenerationDurationBasis.decode ? '解码耗时' : '请求耗时'} ${formatSpeedDuration(timing.effectiveDurationMs)}',
                  ].join(' · '),
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 17 / 11.5,
                    color: qy.ink2,
                    fontFeatures: QiaoyueTypography.tabularFeatures,
                  ),
                ),
              ),
            ],
            if (!record.usageComplete)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '用量统计不完整，部分字段缺失',
                  style: TextStyle(fontSize: 12, color: qy.err),
                ),
              ),
            if (record.usage?.hasUnexplainedTotal == true)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '已保留服务端总数，部分分项明细缺失',
                  style: TextStyle(fontSize: 12, color: qy.err),
                ),
              ),
            const SizedBox(height: 6),
            // 避免 SelectableText 内部 Scrollable 复用外层 ExpansionTile 的 PageStorageKey(bool)。
            SelectionArea(
              child: Text(
                '请求 ${record.id}${record.originRequestId == null ? '' : '\n继承来源 ${record.originRequestId}'}',
                style: QiaoyueTypography.mono(
                  fontSize: 11.5,
                  height: 17,
                  color: qy.ink2,
                  tabular: false,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
