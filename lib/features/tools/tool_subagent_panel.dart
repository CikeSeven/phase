import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/tool_call_record.dart';
import '../chat/choreography_primitives.dart';
import '../execution/execution_controller.dart';
import '../subagent/subagent_live_tracker.dart';
import 'subagent_tool_presentation.dart';
import 'tool_executor.dart';
import 'tool_presentation.dart';
import 'tool_subagent_live_view.dart';

/// `delegate_task` 工具的巧月结构化面板与共享子代理容器原语。
///
/// 输入：单条 `delegate_task` [ToolCallRecord]、窗口预览态标记 [previewMode]、
/// 可选运行占位、复制回调及测试覆盖快照。
/// 输出：覆盖待确认预览、运行中实时视图、已完成/部分完成/已取消结构化面板与失败诊断横幅；
/// 在滚动窗口预览态保持零嵌套滚动与完整边框（避免外层 108dp 截断或劫持聊天列表滑动），
/// 在展开/钉住/确认底板态使用带越界滚动透传的 [SubagentScrollArea]。
/// 副作用：运行态订阅 [subAgentLiveTrackerProvider] 与 [executionControllerProvider]。
class ToolSubagentPanel extends StatelessWidget {
  const ToolSubagentPanel({
    required this.record,
    this.runningPlaceholder,
    this.previewMode = false,
    this.animateMaxHeight = false,
    this.onCopy,
    this.liveSnapshotOverride,
    this.childConfirmationOverride,
    super.key,
  });

  final ToolCallRecord record;
  final Widget? runningPlaceholder;

  /// 是否处于消息生成中的滚动窗口预览态；预览态收紧内部展示行数并禁用嵌套垂直滚动，
  /// 保证外框底边完整、且手指落在卡片上可直接流畅滑动外层聊天列表。
  final bool previewMode;

  /// 是否在限高切换（`windowPreview ↔ windowPinned`）时播放 320ms 平滑过渡。
  final bool animateMaxHeight;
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
      return _SubagentConfirmationPreview(
        recordId: record.id,
        data: data,
        previewMode: previewMode,
      );
    }

    if (ToolPresentation.isInFlight(record.status) && !data.hasResult) {
      if (liveSnapshot != null) {
        final childConfirm =
            activeConfirmation != null &&
                activeConfirmation.record.runId == liveSnapshot.childRunId
            ? activeConfirmation
            : null;
        return SubagentLiveView(
          recordId: record.id,
          snapshot: liveSnapshot,
          childConfirmation: childConfirm,
          previewMode: previewMode,
          animateMaxHeight: animateMaxHeight,
        );
      }
      return runningPlaceholder ??
          _SubagentConfirmationPreview(
            recordId: record.id,
            data: data,
            previewMode: previewMode,
          );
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
            previewMode: previewMode,
          ),
          if (data.steps.isNotEmpty || data.modelDisplayLabel.isNotEmpty) ...[
            const SizedBox(height: 8),
            _SubagentCompletedView(
              recordId: record.id,
              data: data,
              previewMode: previewMode,
              animateMaxHeight: animateMaxHeight,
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
      animateMaxHeight: animateMaxHeight,
      onCopy: onCopy,
    );
  }
}

/// 子代理结构化面板共享外框：圆角 10、`1dp line` 描边、`code` 底色与虚线分区。
class SubagentPanelFrame extends StatelessWidget {
  const SubagentPanelFrame({
    required this.header,
    required this.children,
    this.panelKey,
    super.key,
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

/// 子代理面板专用的受限高垂直滚动区，防止内层卡片劫持外层聊天消息列表滚动。
///
/// 策略：
/// - 持有独立 [ScrollController] 并显式设 `primary: false`，避免多区块争抢 `PrimaryScrollController`；
/// - 使用 [ClampingScrollPhysics]（非 `AlwaysScrollableScrollPhysics`）：内容未超限高时不接管手势，
///   由外层消息列表原生响应拖动与惯性；
/// - 内容可滚且到达顶部/底部边界继续拖动时，将 [OverscrollNotification] 实时移交给外层垂直
///   [Scrollable]，并关闭内层拉伸光晕避免文字变形。
class SubagentScrollArea extends StatefulWidget {
  const SubagentScrollArea({
    required this.maxHeight,
    required this.child,
    this.animateMaxHeight = false,
    this.padding = EdgeInsets.zero,
    this.autoFollowTail = false,
    this.scrollTriggerKey,
    this.scrollKey,
    super.key,
  });

  final double maxHeight;
  final Widget child;
  final bool animateMaxHeight;
  final EdgeInsetsGeometry padding;

  /// 运行态全量步骤列表在新增步骤时自动跟底；用户主动回滚时暂停，滑回底部恢复。
  final bool autoFollowTail;
  final Object? scrollTriggerKey;
  final Key? scrollKey;

  @override
  State<SubagentScrollArea> createState() => _SubagentScrollAreaState();
}

class _SubagentScrollAreaState extends State<SubagentScrollArea> {
  final ScrollController _controller = ScrollController();
  bool _followTail = true;
  bool _scrollToEndScheduled = false;
  double _pendingOverscroll = 0;

  @override
  void initState() {
    super.initState();
    if (widget.autoFollowTail) {
      _scheduleScrollToEnd();
    }
  }

  @override
  void didUpdateWidget(covariant SubagentScrollArea oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.autoFollowTail && !oldWidget.autoFollowTail) {
      _followTail = true;
      _scheduleScrollToEnd();
    } else if (widget.autoFollowTail &&
        _followTail &&
        widget.scrollTriggerKey != oldWidget.scrollTriggerKey) {
      _scheduleScrollToEnd();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _scheduleScrollToEnd() {
    if (!mounted || !widget.autoFollowTail || _scrollToEndScheduled) return;
    _scrollToEndScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollToEndScheduled = false;
      if (!mounted || !widget.autoFollowTail || !_followTail) return;
      if (!_controller.hasClients) return;
      final pos = _controller.position;
      if (!pos.hasContentDimensions) return;
      if ((pos.maxScrollExtent - pos.pixels).abs() > 0.5) {
        pos.jumpTo(pos.maxScrollExtent);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  bool _handleScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is ScrollStartNotification ||
        notification is ScrollEndNotification) {
      _pendingOverscroll = 0;
    }
    if (widget.autoFollowTail) {
      if (notification is UserScrollNotification &&
          notification.direction != ScrollDirection.idle) {
        _followTail = false;
      } else if (notification is ScrollEndNotification) {
        _followTail = notification.metrics.extentAfter <= 1;
      }
    }
    if (notification is! OverscrollNotification) return false;
    // 高刷屏慢速拖动时单帧 overscroll 可能低于外层 ChatTranscript 的 0.5dp 方向判定阈值，
    // 累计满 1dp 再整段移交，既不丢失子像素位移，也确保外层可靠识别回滚手势并解除跟底。
    _pendingOverscroll += notification.overscroll;
    if (_pendingOverscroll.abs() < 1.0) return false;
    // State.context 位于内层 SingleChildScrollView 外部，查找结果即为外层聊天垂直列表。
    final outer = Scrollable.maybeOf(context, axis: Axis.vertical)?.position;
    if (outer == null || !outer.hasContentDimensions) {
      _pendingOverscroll = 0;
      return false;
    }
    final delta = _pendingOverscroll;
    _pendingOverscroll = 0;
    final target = (outer.pixels + delta).clamp(
      outer.minScrollExtent,
      outer.maxScrollExtent,
    );
    if ((target - outer.pixels).abs() > 0.5) {
      outer.jumpTo(target);
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final scrollView = NotificationListener<ScrollNotification>(
      onNotification: _handleScroll,
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(overscroll: false),
        child: RawScrollbar(
          controller: _controller,
          thumbColor: qy.ink3.withValues(alpha: 0.35),
          radius: const Radius.circular(3),
          thickness: 3,
          crossAxisMargin: 2,
          child: SingleChildScrollView(
            key: widget.scrollKey,
            controller: _controller,
            primary: false,
            physics: const ClampingScrollPhysics(),
            padding: widget.padding,
            child: SizedBox(width: double.infinity, child: widget.child),
          ),
        ),
      ),
    );
    if (widget.animateMaxHeight) {
      return AnimatedMaxHeightBox(
        maxHeight: widget.maxHeight,
        child: scrollView,
      );
    }
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: widget.maxHeight),
      child: scrollView,
    );
  }
}

/// 子代理单步工具调用摘要行。
class SubagentStepRow extends StatelessWidget {
  const SubagentStepRow({
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.detail,
    required this.statusText,
    required this.statusColor,
    super.key,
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

class _SubagentConfirmationPreview extends StatelessWidget {
  const _SubagentConfirmationPreview({
    required this.recordId,
    required this.data,
    required this.previewMode,
  });

  final String recordId;
  final SubAgentCardViewModel data;
  final bool previewMode;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final taskStyle = TextStyle(fontSize: 13, height: 19 / 13, color: qy.ink);
    final contextStyle = TextStyle(
      fontSize: 12.5,
      height: 18 / 12.5,
      color: qy.ink2,
    );

    return SubagentPanelFrame(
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
                if (previewMode)
                  Text(
                    data.task,
                    maxLines: 6,
                    overflow: TextOverflow.ellipsis,
                    style: taskStyle,
                  )
                else
                  SubagentScrollArea(
                    maxHeight: 160,
                    scrollKey: ValueKey('subagent-preview-task-$recordId'),
                    child: SelectionArea(
                      child: Text(data.task, style: taskStyle),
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
                if (previewMode)
                  Text(
                    data.extraContext!,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: contextStyle,
                  )
                else
                  SubagentScrollArea(
                    maxHeight: 110,
                    scrollKey: ValueKey('subagent-preview-context-$recordId'),
                    child: SelectionArea(
                      child: Text(data.extraContext!, style: contextStyle),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

class _SubagentCompletedView extends StatelessWidget {
  const _SubagentCompletedView({
    required this.recordId,
    required this.data,
    required this.previewMode,
    required this.animateMaxHeight,
    this.onCopy,
    this.hideErrorSummary = false,
  });

  static const int _previewStepLimit = 3;

  final String recordId;
  final SubAgentCardViewModel data;
  final bool previewMode;
  final bool animateMaxHeight;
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
    final summaryStyle = TextStyle(
      fontSize: 13,
      height: 19 / 13,
      color: qy.ink,
    );

    Widget buildStepList(List<SubAgentCardStep> steps) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < steps.length; i++) ...[
          if (i > 0) const SizedBox(height: 6),
          SubagentStepRow(
            icon: steps[i].isFailed
                ? LucideIcons.circleAlert
                : steps[i].isMuted
                ? LucideIcons.circleX
                : LucideIcons.circleCheck,
            iconColor: steps[i].isFailed ? qy.err : qy.ink2,
            label: steps[i].label,
            detail: steps[i].detail,
            statusText: steps[i].statusLabel,
            statusColor: steps[i].isFailed ? qy.err : qy.ink3,
          ),
        ],
      ],
    );

    return SubagentPanelFrame(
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
          if (previewMode)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (data.steps.length > _previewStepLimit) ...[
                    Text(
                      '已省略较早 ${data.steps.length - _previewStepLimit} 步 · 点标题展开全部',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: QiaoyueTypography.mono(
                        fontSize: 11,
                        height: 15,
                        color: qy.ink3,
                      ),
                    ),
                    const SizedBox(height: 6),
                  ],
                  buildStepList(
                    data.steps.length > _previewStepLimit
                        ? data.steps.sublist(
                            data.steps.length - _previewStepLimit,
                          )
                        : data.steps,
                  ),
                ],
              ),
            )
          else
            SubagentScrollArea(
              maxHeight: 180,
              animateMaxHeight: animateMaxHeight,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              scrollKey: ValueKey('subagent-steps-scroll-$recordId'),
              child: buildStepList(data.steps),
            ),
        if (showSummary)
          if (previewMode)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              child: Text(
                data.summary,
                key: ValueKey('subagent-summary-$recordId'),
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: summaryStyle,
              ),
            )
          else
            SubagentScrollArea(
              maxHeight: 240,
              animateMaxHeight: animateMaxHeight,
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              scrollKey: ValueKey('subagent-summary-scroll-$recordId'),
              child: SelectionArea(
                child: Text(
                  data.summary,
                  key: ValueKey('subagent-summary-$recordId'),
                  style: summaryStyle,
                ),
              ),
            ),
        if (data.summaryArtifactId != null ||
            _formatUsageSummary(data.usage) != null)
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
                if (_formatUsageSummary(data.usage) case final usageText?)
                  Text(
                    usageText,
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

  static String? _formatUsageSummary(SubAgentCardUsage? usage) {
    if (usage == null) return null;
    final parts = <String>[
      if (usage.requestCount > 0) '请求 ${usage.requestCount} 次',
      if (usage.totalTokens > 0) '${_formatTokens(usage.totalTokens)} tokens',
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  static String _formatTokens(int count) {
    if (count < 1000) return '$count';
    return '${(count / 1000).toStringAsFixed(1)}k';
  }
}

class _SubagentErrorBanner extends StatelessWidget {
  const _SubagentErrorBanner({
    required this.recordId,
    required this.message,
    required this.previewMode,
  });

  final String recordId;
  final String message;
  final bool previewMode;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final text = Text(
      message,
      style: TextStyle(fontSize: 13, height: 18 / 13, color: qy.err),
    );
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
          Expanded(child: previewMode ? text : SelectionArea(child: text)),
        ],
      ),
    );
  }
}
