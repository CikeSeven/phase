import 'package:flutter/material.dart';

import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/content_expansion_notification.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/tool_call_record.dart';
import '../chat/tool_confirmation_host.dart';
import '../subagent/subagent_live_tracker.dart';
import 'subagent_tool_presentation.dart';
import 'tool_call_display.dart';
import 'tool_executor.dart';
import 'tool_presentation.dart';
import 'tool_subagent_panel.dart';
import '../../core/widgets/icons/icons.dart';

/// 子代理运行中实时轨迹面板与嵌入子工具行内确认条。
///
/// 输入：父工具调用 ID [recordId]、来自 `SubAgentLiveTracker` 的实时快照 [snapshot]、
/// 滚动窗口预览态 [previewMode] 与可选的活跃子工具确认请求 [childConfirmation]。
/// 输出：预览态默认仅展示最新 4 条步骤（零嵌套垂直滚动，确保手指落卡片上可直接滑动外层消息列表），
/// 支持按需原地展开全部步骤（启用带越界滚动透传与自动跟底的 [SubagentScrollArea]）。
/// 副作用：嵌入确认条向 [ToolConfirmationHost] 登记当前可见的子工具确认 ID。
class SubagentLiveView extends StatefulWidget {
  const SubagentLiveView({
    required this.recordId,
    required this.snapshot,
    required this.previewMode,
    this.animateMaxHeight = false,
    this.childConfirmation,
    super.key,
  });

  final String recordId;
  final SubAgentLiveSnapshot snapshot;
  final ToolConfirmationRequest? childConfirmation;
  final bool previewMode;
  final bool animateMaxHeight;

  @override
  State<SubagentLiveView> createState() => _SubagentLiveViewState();
}

class _SubagentLiveViewState extends State<SubagentLiveView> {
  static const int _previewStepLimit = 4;

  final GlobalKey _stepsToggleKey = GlobalKey();
  bool _showAllSteps = false;

  void _setShowAllSteps(bool expanded) {
    ContentExpansionNotification(
      anchor: _stepsToggleKey.currentContext ?? context,
    ).dispatch(context);
    setState(() => _showAllSteps = expanded);
  }

  @override
  void didUpdateWidget(covariant SubagentLiveView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.recordId != widget.recordId) {
      _showAllSteps = false;
    }
  }

  Widget _buildStepColumn(QiaoyueColors qy, List<SubAgentLiveStep> steps) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < steps.length; i++) ...[
            if (i > 0) const SizedBox(height: 6),
            _buildStepRow(qy, steps[i]),
          ],
        ],
      );

  Widget _buildStepRow(QiaoyueColors qy, SubAgentLiveStep step) {
    final isRunning = ToolPresentation.isInFlight(step.status);
    final isFailed = step.status == ToolCallStatus.failed;
    return SubagentStepRow(
      running: isRunning,
      icon: isRunning
          ? QiaoyueIcons.running
          : isFailed
          ? QiaoyueIcons.error
          : QiaoyueIcons.success,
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
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final snapshot = widget.snapshot;
    final modelText = snapshot.profileName.isNotEmpty
        ? '${snapshot.profileName} · ${snapshot.modelLabel}'
        : snapshot.modelLabel;
    final turnText = snapshot.turn > 0
        ? (snapshot.maxTurns > 0
              ? '第 ${snapshot.turn}/${snapshot.maxTurns} 轮'
              : '第 ${snapshot.turn} 轮')
        : snapshot.stage;
    final showStageLine =
        (snapshot.stage.isNotEmpty && snapshot.turn > 0) ||
        snapshot.steps.isNotEmpty;
    final hasOverflowSteps = snapshot.steps.length > _previewStepLimit;
    final useCompactPreviewSteps = widget.previewMode && !_showAllSteps;
    final visiblePreviewSteps = hasOverflowSteps
        ? snapshot.steps.sublist(snapshot.steps.length - _previewStepLimit)
        : snapshot.steps;
    final scrollTriggerKey = snapshot.steps.isEmpty
        ? 0
        : Object.hash(
            snapshot.steps.length,
            snapshot.steps.last.callId,
            snapshot.steps.last.status,
          );

    return SubagentPanelFrame(
      panelKey: ValueKey('subagent-live-${widget.recordId}'),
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
          if (showStageLine) ...[
            const SizedBox(height: 4),
            Row(
              children: [
                if (snapshot.stage.isNotEmpty && snapshot.turn > 0)
                  Expanded(
                    child: Text(
                      snapshot.stage,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        height: 16 / 12,
                        color: qy.ink2,
                      ),
                    ),
                  )
                else
                  const Spacer(),
                if (snapshot.steps.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Text(
                    '已执行 ${snapshot.steps.length} 步',
                    maxLines: 1,
                    style: QiaoyueTypography.mono(
                      fontSize: 11,
                      height: 16,
                      color: qy.ink3,
                    ),
                  ),
                ],
              ],
            ),
          ],
        ],
      ),
      children: [
        if (snapshot.steps.isNotEmpty)
          if (useCompactPreviewSteps)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (hasOverflowSteps) ...[
                    _LiveStepsOverflowBar(
                      key: _stepsToggleKey,
                      recordId: widget.recordId,
                      expanded: false,
                      hiddenCount: snapshot.steps.length - _previewStepLimit,
                      totalCount: snapshot.steps.length,
                      onToggle: () => _setShowAllSteps(true),
                    ),
                    const SizedBox(height: 4),
                  ],
                  _buildStepColumn(qy, visiblePreviewSteps),
                ],
              ),
            )
          else
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.previewMode && hasOverflowSteps)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
                    child: _LiveStepsOverflowBar(
                      key: _stepsToggleKey,
                      recordId: widget.recordId,
                      expanded: true,
                      hiddenCount: snapshot.steps.length - _previewStepLimit,
                      totalCount: snapshot.steps.length,
                      onToggle: () => _setShowAllSteps(false),
                    ),
                  ),
                SubagentScrollArea(
                  maxHeight: 200,
                  animateMaxHeight: widget.animateMaxHeight,
                  autoFollowTail: true,
                  scrollTriggerKey: scrollTriggerKey,
                  scrollKey: ValueKey('subagent-live-steps-${widget.recordId}'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  child: _buildStepColumn(qy, snapshot.steps),
                ),
              ],
            ),
        if (snapshot.liveTextTail.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 9),
            child: Text(
              sanitizeSubagentText(snapshot.liveTextTail),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, height: 17 / 12, color: qy.ink2),
            ),
          ),
        if (widget.childConfirmation != null)
          _SubagentChildConfirmStrip(request: widget.childConfirmation!),
      ],
    );
  }
}

class _LiveStepsOverflowBar extends StatelessWidget {
  const _LiveStepsOverflowBar({
    required this.recordId,
    required this.expanded,
    required this.hiddenCount,
    required this.totalCount,
    required this.onToggle,
    super.key,
  });

  final String recordId;
  final bool expanded;
  final int hiddenCount;
  final int totalCount;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Semantics(
      button: true,
      expanded: expanded,
      child: InkWell(
        key: ValueKey('subagent-live-steps-toggle-$recordId'),
        borderRadius: BorderRadius.circular(6),
        onTap: onToggle,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 34),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  expanded ? '全部 $totalCount 步' : '已省略较早 $hiddenCount 步',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: QiaoyueTypography.mono(
                    fontSize: 11,
                    height: 15,
                    color: qy.ink3,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                expanded ? '仅看最近' : '查看全部',
                style: TextStyle(
                  fontSize: 11.5,
                  height: 15 / 11.5,
                  fontWeight: FontWeight.w500,
                  color: qy.accent,
                ),
              ),
              const SizedBox(width: 2),
              QiaoyueIcon(
                expanded ? QiaoyueIcons.chevronUp : QiaoyueIcons.chevronDown,
                size: 13,
                color: qy.accent,
              ),
            ],
          ),
        ),
      ),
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
              QiaoyueAnimatedIcon.loop(
                QiaoyueMotions.awaitConfirm,
                size: 14,
                color: qy.accent,
              ),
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
