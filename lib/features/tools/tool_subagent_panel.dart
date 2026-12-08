import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/tool_call_record.dart';
import '../chat/tool_confirmation_host.dart';
import '../execution/execution_controller.dart';
import '../subagent/subagent_live_tracker.dart';
import 'subagent_tool_presentation.dart';
import 'tool_call_display.dart';
import 'tool_executor.dart';
import 'tool_presentation.dart';

/// `delegate_task` 工具的巧月结构化面板。
///
/// 覆盖四态：
/// - 待确认预览（按 `record.arguments` 展示档案、轮次上限与任务目标，不出现原始 JSON）；
/// - 运行中实时视图（从 [SubAgentLiveTracker] 展示当前轮次、路由模型、步骤列表与子工具行内确认条）；
/// - 已完成 / 部分完成 / 已取消结构化面板（档案、模型、轮次/步数/耗时、步骤轨迹与总结正文）；
/// - 失败诊断横幅（若已执行部分步骤同时保留轨迹与部分总结）。
class ToolSubagentPanel extends StatelessWidget {
  const ToolSubagentPanel({
    required this.record,
    this.runningPlaceholder,
    this.previewMode = false,
    this.onCopy,
    this.liveSnapshotOverride,
    this.childConfirmationOverride,
    super.key,
  });

  final ToolCallRecord record;
  final Widget? runningPlaceholder;
  final bool previewMode;
  final void Function(String text, String label)? onCopy;

  /// 测试注入实时轨迹快照，覆盖 Riverpod 状态。
  final SubAgentLiveSnapshot? liveSnapshotOverride;

  /// 测试注入子工具待确认请求，覆盖 Riverpod 状态。
  final ToolConfirmationRequest? childConfirmationOverride;

  @override
  Widget build(BuildContext context) {
    final hasScope =
        context.findAncestorWidgetOfExactType<UncontrolledProviderScope>() !=
        null;
    if (!hasScope ||
        (liveSnapshotOverride != null && childConfirmationOverride != null)) {
      return _buildBody(
        context,
        liveSnapshot: liveSnapshotOverride,
        activeConfirmation: childConfirmationOverride,
      );
    }
    return Consumer(
      builder: (context, ref, _) {
        final liveSnapshot =
            liveSnapshotOverride ??
            ref.watch(subAgentLiveTrackerProvider.select((m) => m[record.id]));
        final activeConfirmation =
            childConfirmationOverride ??
            ref.watch(
              executionControllerProvider.select((s) => s.confirmation),
            );
        return _buildBody(
          context,
          liveSnapshot: liveSnapshot,
          activeConfirmation: activeConfirmation,
        );
      },
    );
  }

  Widget _buildBody(
    BuildContext context, {
    required SubAgentLiveSnapshot? liveSnapshot,
    required ToolConfirmationRequest? activeConfirmation,
  }) {
    final data = SubAgentCardViewModel.fromRecord(record);

    if (record.status == ToolCallStatus.awaitingConfirmation) {
      return _SubagentConfirmationPreview(recordId: record.id, data: data);
    }

    if (ToolPresentation.isInFlight(record.status) && !data.hasResult) {
      if (liveSnapshot != null) {
        final childConfirm =
            activeConfirmation != null &&
                activeConfirmation.record.runId == liveSnapshot.childRunId
            ? activeConfirmation
            : null;
        return _SubagentLiveView(
          recordId: record.id,
          snapshot: liveSnapshot,
          childConfirmation: childConfirm,
          previewMode: previewMode,
        );
      }
      return runningPlaceholder ??
          _SubagentConfirmationPreview(recordId: record.id, data: data);
    }

    if (record.status == ToolCallStatus.failed || data.isFailed) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _SubagentErrorBanner(
            recordId: record.id,
            message:
                data.error ??
                (data.summary.isNotEmpty ? data.summary : '子任务执行失败'),
          ),
          if (data.steps.isNotEmpty || data.modelDisplayLabel.isNotEmpty) ...[
            const SizedBox(height: 8),
            _SubagentCompletedView(
              recordId: record.id,
              data: data,
              previewMode: previewMode,
              onCopy: onCopy,
              hideErrorSummary:
                  data.error != null && data.summary == data.error,
            ),
          ],
        ],
      );
    }

    return _SubagentCompletedView(
      recordId: record.id,
      data: data,
      previewMode: previewMode,
      onCopy: onCopy,
    );
  }
}

class _SubagentPanelFrame extends StatelessWidget {
  const _SubagentPanelFrame({
    required this.header,
    required this.children,
    this.panelKey,
  });

  final Key? panelKey;
  final Widget header;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      key: panelKey,
      decoration: BoxDecoration(
        color: qy.code,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            child: header,
          ),
          for (final child in children) ...[
            const QiaoyueDashedDivider(),
            child,
          ],
        ],
      ),
    );
  }
}

class _SubagentConfirmationPreview extends StatelessWidget {
  const _SubagentConfirmationPreview({
    required this.recordId,
    required this.data,
  });

  final String recordId;
  final SubAgentCardViewModel data;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return _SubagentPanelFrame(
      panelKey: ValueKey('subagent-preview-$recordId'),
      header: Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          QiaoyueStatusPill(
            label: data.profileLabel,
            tone: QiaoyuePillTone.progress,
            showDot: false,
          ),
          if (data.requestedMaxTurns != null && data.requestedMaxTurns! > 0)
            Text(
              '上限 ${data.requestedMaxTurns} 轮',
              style: QiaoyueTypography.mono(
                fontSize: 11.5,
                height: 16,
                color: qy.ink2,
              ),
            ),
        ],
      ),
      children: [
        if (data.task.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '任务目标',
                  style: TextStyle(
                    fontSize: 12,
                    height: 16 / 12,
                    fontWeight: FontWeight.w600,
                    color: qy.ink2,
                  ),
                ),
                const SizedBox(height: 4),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 140),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      data.task,
                      style: TextStyle(
                        fontSize: 13,
                        height: 19 / 13,
                        color: qy.ink,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        if (data.extraContext != null && data.extraContext!.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 9, 12, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '补充背景',
                  style: TextStyle(
                    fontSize: 12,
                    height: 16 / 12,
                    fontWeight: FontWeight.w600,
                    color: qy.ink2,
                  ),
                ),
                const SizedBox(height: 4),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 100),
                  child: SingleChildScrollView(
                    child: Text(
                      data.extraContext!,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 18 / 12.5,
                        color: qy.ink2,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _SubagentLiveView extends StatelessWidget {
  const _SubagentLiveView({
    required this.recordId,
    required this.snapshot,
    required this.previewMode,
    this.childConfirmation,
  });

  final String recordId;
  final SubAgentLiveSnapshot snapshot;
  final ToolConfirmationRequest? childConfirmation;
  final bool previewMode;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final modelText = snapshot.profileName.isNotEmpty
        ? '${snapshot.profileName} · ${snapshot.modelLabel}'
        : snapshot.modelLabel;
    final turnText = snapshot.turn > 0
        ? (snapshot.maxTurns > 0
              ? '第 ${snapshot.turn}/${snapshot.maxTurns} 轮'
              : '第 ${snapshot.turn} 轮')
        : snapshot.stage;

    return _SubagentPanelFrame(
      panelKey: ValueKey('subagent-live-$recordId'),
      header: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              QiaoyueStatusPill(
                label: subagentProfileLabel(snapshot.profile.id),
                tone: QiaoyuePillTone.progress,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  modelText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: QiaoyueTypography.mono(
                    fontSize: 11.5,
                    height: 16,
                    color: qy.ink2,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                turnText,
                maxLines: 1,
                style: QiaoyueTypography.mono(
                  fontSize: 11.5,
                  height: 16,
                  fontWeight: FontWeight.w600,
                  color: qy.accent,
                ),
              ),
            ],
          ),
          if (snapshot.stage.isNotEmpty && snapshot.turn > 0) ...[
            const SizedBox(height: 4),
            Text(
              snapshot.stage,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, height: 16 / 12, color: qy.ink2),
            ),
          ],
        ],
      ),
      children: [
        if (snapshot.steps.isNotEmpty)
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: previewMode ? 104 : 180),
            child: ListView.separated(
              shrinkWrap: true,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              itemCount: snapshot.steps.length,
              separatorBuilder: (_, _) => const SizedBox(height: 6),
              itemBuilder: (context, index) {
                final step = snapshot.steps[index];
                final isRunning = ToolPresentation.isInFlight(step.status);
                final isFailed = step.status == ToolCallStatus.failed;
                return _SubagentStepRow(
                  icon: isRunning
                      ? LucideIcons.loaderCircle
                      : isFailed
                      ? LucideIcons.circleAlert
                      : LucideIcons.circleCheck,
                  iconColor: isFailed
                      ? qy.err
                      : isRunning
                      ? qy.accent
                      : qy.ink2,
                  label: step.label,
                  detail: sanitizeSubagentText(step.detail),
                  statusText: ToolPresentation.statusLabel(step.status),
                  statusColor: isFailed
                      ? qy.err
                      : isRunning
                      ? qy.accent
                      : qy.ink3,
                );
              },
            ),
          ),
        if (snapshot.liveTextTail.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 9),
            child: Text(
              sanitizeSubagentText(snapshot.liveTextTail),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, height: 17 / 12, color: qy.ink2),
            ),
          ),
        if (childConfirmation != null)
          _SubagentChildConfirmStrip(request: childConfirmation!),
      ],
    );
  }
}

/// 嵌入运行中子代理面板内的子工具待确认条：复用 [ToolConfirmationHost] 动作并登记视口可见性。
class _SubagentChildConfirmStrip extends StatefulWidget {
  const _SubagentChildConfirmStrip({required this.request});

  final ToolConfirmationRequest request;

  @override
  State<_SubagentChildConfirmStrip> createState() =>
      _SubagentChildConfirmStripState();
}

class _SubagentChildConfirmStripState
    extends State<_SubagentChildConfirmStrip> {
  void Function(String? toolCallId)? _reportVisibleCard;
  String? _submittedId;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reportVisibleCard = ToolConfirmationHost.inlineCardReporterOf(
      context,
      this,
    );
    _reportVisibleCard?.call(widget.request.record.id);
  }

  @override
  void didUpdateWidget(covariant _SubagentChildConfirmStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.request.record.id != widget.request.record.id) {
      _submittedId = null;
      _reportVisibleCard?.call(widget.request.record.id);
    }
  }

  @override
  void dispose() {
    _reportVisibleCard?.call(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final record = widget.request.record;
    final actions = ToolConfirmationHost.actionsOf(context);
    final busy = _submittedId == record.id || actions == null;
    final label = ToolPresentation.recordLabel(record);
    final detail =
        ToolCallDisplay.description(record) ?? ToolCallDisplay.detail(record);

    void submit(bool Function() run) {
      if (busy) return;
      if (run()) {
        setState(() => _submittedId = record.id);
      }
    }

    return Container(
      key: ValueKey('subagent-child-confirm-${record.id}'),
      color: qy.halo.withValues(alpha: 0.45),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(LucideIcons.hand, size: 14, color: qy.accent),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '子任务待确认 · $label',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 17 / 12.5,
                    fontWeight: FontWeight.w600,
                    color: qy.ink,
                  ),
                ),
              ),
            ],
          ),
          if (detail != null && detail.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              sanitizeSubagentText(detail),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: QiaoyueTypography.mono(
                fontSize: 11.5,
                height: 16,
                color: qy.ink2,
              ),
            ),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TextButton(
                key: ValueKey('subagent-confirm-detail-${record.id}'),
                onPressed: busy ? null : actions.openSheet,
                style: TextButton.styleFrom(
                  foregroundColor: qy.ink2,
                  minimumSize: const Size(44, AppControlStyle.compactHeight),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  textStyle: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                child: const Text('详情'),
              ),
              OutlinedButton(
                key: ValueKey('subagent-confirm-reject-${record.id}'),
                onPressed: busy
                    ? null
                    : () =>
                          submit(() => actions.reject(record.runId, record.id)),
                style: AppControlStyle.secondaryOutlined(context, compact: true)
                    .copyWith(
                      padding: const WidgetStatePropertyAll(
                        EdgeInsets.symmetric(horizontal: 12),
                      ),
                    ),
                child: const Text('拒绝'),
              ),
              FilledButton(
                key: ValueKey('subagent-confirm-allow-${record.id}'),
                onPressed: busy
                    ? null
                    : () => submit(
                        () => actions.allowOnce(record.runId, record.id),
                      ),
                style: AppControlStyle.madderConfirm(context, compact: true)
                    .copyWith(
                      padding: const WidgetStatePropertyAll(
                        EdgeInsets.symmetric(horizontal: 12),
                      ),
                    ),
                child: const Text('允许一次'),
              ),
              if (widget.request.applicationOperationsForRun)
                OutlinedButton(
                  key: ValueKey('subagent-confirm-allow-run-${record.id}'),
                  onPressed: busy
                      ? null
                      : () => submit(
                          () => actions.allowForRun(record.runId, record.id),
                        ),
                  style:
                      AppControlStyle.secondaryOutlined(
                        context,
                        compact: true,
                      ).copyWith(
                        padding: const WidgetStatePropertyAll(
                          EdgeInsets.symmetric(horizontal: 12),
                        ),
                      ),
                  child: const Text('本轮均允许'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SubagentCompletedView extends StatelessWidget {
  const _SubagentCompletedView({
    required this.recordId,
    required this.data,
    required this.previewMode,
    this.onCopy,
    this.hideErrorSummary = false,
  });

  final String recordId;
  final SubAgentCardViewModel data;
  final bool previewMode;
  final void Function(String text, String label)? onCopy;
  final bool hideErrorSummary;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final metrics = <String>[
      if (data.turns > 0) '${data.turns} 轮',
      if (data.toolCount > 0) '${data.toolCount} 步',
      if (data.failedToolCount > 0) '${data.failedToolCount} 项失败',
      if (data.durationLabel != null) data.durationLabel!,
    ].join(' · ');

    final showSummary = !hideErrorSummary && data.summary.isNotEmpty;
    final copyPayload = showSummary ? data.summary : null;

    return _SubagentPanelFrame(
      panelKey: ValueKey('subagent-result-$recordId'),
      header: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              QiaoyueStatusPill(
                label: data.profileLabel,
                tone: data.isPartial
                    ? QiaoyuePillTone.warning
                    : data.isCancelled
                    ? QiaoyuePillTone.neutral
                    : QiaoyuePillTone.ready,
                showDot: false,
              ),
              if (data.isPartial || data.isCancelled) ...[
                const SizedBox(width: 6),
                QiaoyueStatusPill(
                  label: data.statusLabel,
                  tone: data.isPartial
                      ? QiaoyuePillTone.warning
                      : QiaoyuePillTone.neutral,
                  showDot: true,
                ),
              ],
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  data.modelDisplayLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: QiaoyueTypography.mono(
                    fontSize: 11.5,
                    height: 16,
                    color: qy.ink2,
                  ),
                ),
              ),
              if (copyPayload != null && onCopy != null)
                IconButton(
                  key: ValueKey('subagent-copy-$recordId'),
                  tooltip: '复制总结',
                  constraints: const BoxConstraints(
                    minWidth: 32,
                    minHeight: 32,
                  ),
                  padding: EdgeInsets.zero,
                  visualDensity: VisualDensity.compact,
                  icon: Icon(LucideIcons.copy, size: 14, color: qy.ink2),
                  onPressed: () => onCopy!(copyPayload, '复制总结'),
                ),
            ],
          ),
          if (metrics.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              metrics,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: QiaoyueTypography.mono(
                fontSize: 11.5,
                height: 16,
                color: qy.ink3,
              ),
            ),
          ],
        ],
      ),
      children: [
        if (data.steps.isNotEmpty)
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: previewMode ? 100 : 180),
            child: ListView.separated(
              shrinkWrap: true,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              itemCount: data.steps.length,
              separatorBuilder: (_, _) => const SizedBox(height: 6),
              itemBuilder: (context, index) {
                final step = data.steps[index];
                return _SubagentStepRow(
                  icon: step.isFailed
                      ? LucideIcons.circleAlert
                      : step.isMuted
                      ? LucideIcons.circleX
                      : LucideIcons.circleCheck,
                  iconColor: step.isFailed ? qy.err : qy.ink2,
                  label: step.label,
                  detail: step.detail,
                  statusText: step.statusLabel,
                  statusColor: step.isFailed ? qy.err : qy.ink3,
                );
              },
            ),
          ),
        if (showSummary)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: previewMode ? 120 : 220),
              child: SingleChildScrollView(
                child: SelectableText(
                  data.summary,
                  key: ValueKey('subagent-summary-$recordId'),
                  style: TextStyle(
                    fontSize: 13,
                    height: 19 / 13,
                    color: qy.ink,
                  ),
                ),
              ),
            ),
          ),
        if (data.summaryArtifactId != null ||
            (data.usage != null && data.usage!.totalTokens > 0))
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            child: Wrap(
              spacing: 10,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (data.summaryArtifactId != null)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(LucideIcons.paperclip, size: 12, color: qy.ink2),
                      const SizedBox(width: 4),
                      Text(
                        '完整报告已保存为附件',
                        style: TextStyle(fontSize: 11.5, color: qy.ink2),
                      ),
                    ],
                  ),
                if (data.usage != null && data.usage!.totalTokens > 0)
                  Text(
                    '请求 ${data.usage!.requestCount} 次 · ${_formatTokens(data.usage!.totalTokens)} tokens',
                    style: QiaoyueTypography.mono(
                      fontSize: 11,
                      height: 15,
                      color: qy.ink3,
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  static String _formatTokens(int count) {
    if (count < 1000) return '$count';
    return '${(count / 1000).toStringAsFixed(1)}k';
  }
}

class _SubagentStepRow extends StatelessWidget {
  const _SubagentStepRow({
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.detail,
    required this.statusText,
    required this.statusColor,
  });

  final IconData icon;
  final Color iconColor;
  final String label;
  final String detail;
  final String statusText;
  final Color statusColor;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Row(
      children: [
        Icon(icon, size: 13, color: iconColor),
        const SizedBox(width: 6),
        Flexible(
          flex: detail.isEmpty ? 1 : 0,
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              height: 16 / 12,
              fontWeight: FontWeight.w500,
              color: qy.ink,
            ),
          ),
        ),
        if (detail.isNotEmpty) ...[
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              detail,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: QiaoyueTypography.mono(
                fontSize: 11.5,
                height: 16,
                color: qy.ink2,
              ),
            ),
          ),
        ],
        const SizedBox(width: 6),
        Text(
          statusText,
          maxLines: 1,
          style: QiaoyueTypography.mono(
            fontSize: 11,
            height: 16,
            color: statusColor,
          ),
        ),
      ],
    );
  }
}

class _SubagentErrorBanner extends StatelessWidget {
  const _SubagentErrorBanner({required this.recordId, required this.message});

  final String recordId;
  final String message;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      key: ValueKey('subagent-error-$recordId'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: qy.errBg,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.err.withValues(alpha: 0.28)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(LucideIcons.circleAlert, size: 15, color: qy.err),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: SelectableText(
              message,
              style: TextStyle(fontSize: 13, height: 18 / 13, color: qy.err),
            ),
          ),
        ],
      ),
    );
  }
}
