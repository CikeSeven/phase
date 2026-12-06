import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/app_option_sheet.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/model_request_record.dart';
import '../../../data/models/token_usage.dart';
import '../../../data/repositories/model_request_repository.dart';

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

Future<void> showUsageSheet(
  BuildContext context, {
  required String conversationId,
  required String runId,
}) => showAppOptionSheet<void>(
  context: context,
  backgroundColor: Colors.transparent,
  builder: (context) => AppSheet(
    title: '用量',
    child: ListView(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.page,
        AppSpacing.xs,
        AppSpacing.page,
        AppSpacing.xl,
      ),
      children: [UsagePanel(conversationId: conversationId, runId: runId)],
    ),
  ),
);

class UsagePanel extends ConsumerStatefulWidget {
  const UsagePanel({required this.conversationId, this.runId, super.key});
  final String conversationId;
  final String? runId;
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
        icon: LucideIcons.circleAlert,
        title: e is Failure ? e.userMessage : '读取用量失败',
        tone: QiaoyuePillTone.warning,
      ),
      data: (all) {
        final runId =
            widget.runId ??
            all.where((r) => r.isActual && r.runId != null).firstOrNull?.runId;
        final session = _session || runId == null;
        final visible = session
            ? all
            : all.where((r) => r.runId == runId).toList();
        final totals = RequestUsageTotals(visible);
        final summaryCount = totals.requests
            .where((r) => r.purpose != ModelRequestPurpose.chat)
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
                if (!value && runId == null) return;
                setState(() => _session = value);
              },
            ),
            const SizedBox(height: 12),
            Text(
              '已报告用量 · ${totals.requestCount} 次实际请求（摘要/标题 $summaryCount 次）',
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
              '仅统计有请求记录的已报告用量；升级前档案与继承记录不计入。不代表当前窗口占用或账单金额。',
              style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink2),
            ),
            if (totals.includesPending) ...[
              const SizedBox(height: 8),
              const QiaoyueStatusBanner(
                icon: LucideIcons.clock,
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
              ],
            ),
            const SizedBox(height: 10),
            for (final purpose in [
              ModelRequestPurpose.chat,
              ModelRequestPurpose.contextSummary,
              ModelRequestPurpose.turnPrefixSummary,
              ModelRequestPurpose.conversationTitle,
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
            if (visible.isNotEmpty) ...[
              const SizedBox(height: 12),
              const QiaoyueSectionHeader(title: '请求明细'),
              const SizedBox(height: 8),
              for (final record in visible) ...[
                RequestUsageTile(record: record),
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
  const RequestUsageTile({required this.record, super.key});
  final ModelRequestRecord record;
  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.cardAll,
        border: Border.all(color: qy.line),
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
            '${record.requestedModelId}${record.isInherited ? ' · 继承记录，不计本会话消耗' : ''}',
            style: TextStyle(fontSize: 12, height: 17 / 12, color: qy.ink2),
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
            if (!record.usageComplete)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '用量未完整收口；缺失项不视为零消耗',
                  style: TextStyle(fontSize: 12, color: qy.err),
                ),
              ),
            if (record.usage?.hasUnexplainedTotal == true)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '服务端总数已保留；明细不完整，已知分项不能解释总量',
                  style: TextStyle(fontSize: 12, color: qy.err),
                ),
              ),
            const SizedBox(height: 6),
            SelectableText(
              '请求 ${record.id}${record.originRequestId == null ? '' : '\n继承来源 ${record.originRequestId}'}',
              style: QiaoyueTypography.mono(
                fontSize: 11.5,
                height: 17,
                color: qy.ink2,
                tabular: false,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
