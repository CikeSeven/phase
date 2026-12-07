import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_expansion.dart';
import '../../core/widgets/app_option_sheet.dart';
import '../../core/widgets/content_expansion_notification.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/attachment.dart';
import '../tools/resolved_tool_card.dart';
import 'choreography_primitives.dart';
import 'qiaoyue_thread_rail.dart';
import 'thinking_panel.dart';
import 'tool_artifact_viewer.dart';
import 'turn_choreography.dart';

/// 巧月助手轮次抬头（对标原型 `.r-head` + `.hrow`）。
///
/// 运行中实时跳动 `第 N 步 · M:SS`；停止/中断/完成后切换终态文案。
class TurnHeaderRow extends StatefulWidget {
  const TurnHeaderRow({
    required this.label,
    required this.activeTurn,
    required this.isError,
    required this.isStopped,
    required this.stepCount,
    required this.startedAt,
    required this.totalDuration,
    required this.bottomLine,
    this.animateEntrance = false,
    super.key,
  });

  final String label;
  final bool activeTurn;
  final bool isError;
  final bool isStopped;
  final int stepCount;
  final DateTime startedAt;
  final Duration? totalDuration;
  final QiaoyueLineTone bottomLine;
  final bool animateEntrance;

  @override
  State<TurnHeaderRow> createState() => _TurnHeaderRowState();
}

class _TurnHeaderRowState extends State<TurnHeaderRow> {
  final _clock = ValueNotifier<DateTime>(DateTime.now());
  late final DateTime _mountTime = DateTime.now();
  Timer? _ticker;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant TurnHeaderRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncTicker();
  }

  void _syncTicker() {
    final running =
        widget.activeTurn &&
        !AppMotion.reduce(context) &&
        TickerMode.valuesOf(context).enabled;
    if (!running) {
      _ticker?.cancel();
      _ticker = null;
      return;
    }
    _clock.value = DateTime.now();
    _ticker ??= Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (mounted) _clock.value = DateTime.now();
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _clock.dispose();
    super.dispose();
  }

  String? _metaText(DateTime now, {required bool reduced}) {
    if (widget.isError) return '已中断';
    if (widget.isStopped) return '已停止';
    if (widget.activeTurn) {
      final rawElapsed = now.difference(widget.startedAt);
      // 跳过明显陈旧或跨日时钟偏移，防止静态样本或跨时区时间展示异常大分钟数。
      final safeElapsed =
          rawElapsed.isNegative || rawElapsed >= const Duration(hours: 6)
          ? (reduced ? Duration.zero : now.difference(_mountTime))
          : rawElapsed;
      if (widget.stepCount > 0) {
        return '第 ${widget.stepCount} 步 · ${formatTurnClock(safeElapsed)}';
      }
      return '第 1 步 · ${formatTurnClock(safeElapsed)}';
    }
    final dur = widget.totalDuration;
    if (dur != null && dur.inMilliseconds >= 100) {
      if (dur.inSeconds >= 1) {
        return '用时 ${formatChoreographyDuration(dur)}';
      }
      return '用时 ${(dur.inMilliseconds / 1000).toStringAsFixed(1)} 秒';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final reduced = AppMotion.reduce(context);
    final mutedStart = widget.isError || widget.isStopped;

    return QiaoyueThreadRow(
      topLine: QiaoyueLineTone.none,
      bottomLine: widget.bottomLine,
      knot: mutedStart
          ? QiaoyueKnotKind.startMuted
          : QiaoyueKnotKind.startAccent,
      knotY: 11,
      animateEntrance: widget.animateEntrance,
      growHeightOnEntrance: false,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 32),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final maxMetaWidth = math.max(0.0, constraints.maxWidth - 48.0);
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: QiaoyueTypography.serif(
                      fontSize: 14,
                      height: 22,
                      fontWeight: FontWeight.w600,
                      color: qy.ink,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                ValueListenableBuilder<DateTime>(
                  valueListenable: _clock,
                  builder: (_, now, _) {
                    final meta = _metaText(now, reduced: reduced);
                    if (meta == null) return const SizedBox.shrink();
                    return ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: maxMetaWidth),
                      child: Text(
                        meta,
                        key: const ValueKey('turn-header-meta'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          height: 22 / 12,
                          color: widget.isError ? qy.err : qy.ink2,
                          fontFeatures: QiaoyueTypography.tabularFeatures,
                        ),
                      ),
                    );
                  },
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// 编排段落抬头（对标原型 `.r-hdr` + `.hdr`）：
/// 思考中显示微光「思考中… X.X 秒」与 4 行标题锚定步进预览窗（标题整行与预览区均可点按展开）；
/// 旁白到达后以 14px 三级墨色逐词淡入，思考收起为与工具卡片同宽可点击的「已思考 N 秒」行。
class ChoreographySectionHeader extends StatefulWidget {
  const ChoreographySectionHeader({
    required this.section,
    required this.animateEntrance,
    super.key,
  });

  final ChoreographySection section;
  final bool animateEntrance;

  @override
  State<ChoreographySectionHeader> createState() =>
      _ChoreographySectionHeaderState();
}

class _ChoreographySectionHeaderState extends State<ChoreographySectionHeader> {
  final _thinkingHeaderKey = GlobalKey();
  final _clock = ValueNotifier<DateTime>(DateTime.now());
  Timer? _ticker;
  bool _thinkingOpen = false;
  bool _userToggled = false;

  bool get _thinkingLive => widget.section.thinkingStreaming;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant ChoreographySectionHeader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.section.stableId != widget.section.stableId) {
      _thinkingOpen = false;
      _userToggled = false;
    }
    _syncTicker();
  }

  void _syncTicker() {
    final running =
        _thinkingLive &&
        widget.section.thinkingStartedAt != null &&
        !AppMotion.reduce(context) &&
        TickerMode.valuesOf(context).enabled;
    if (!running) {
      _ticker?.cancel();
      _ticker = null;
      return;
    }
    _clock.value = DateTime.now();
    _ticker ??= Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (mounted) _clock.value = DateTime.now();
    });
  }

  void _toggleThinking() {
    final ctx = _thinkingHeaderKey.currentContext;
    if (ctx != null) {
      ContentExpansionNotification(anchor: ctx).dispatch(context);
    }
    setState(() {
      _thinkingOpen = !_thinkingOpen;
      _userToggled = true;
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _clock.dispose();
    super.dispose();
  }

  String _liveThinkingLabel(DateTime now) {
    final started = widget.section.thinkingStartedAt;
    if (started == null) return '思考中…';
    final elapsed =
        (widget.section.thinkingDuration ?? Duration.zero) +
        now.difference(started);
    final sec = elapsed.isNegative ? 0.0 : elapsed.inMilliseconds / 1000.0;
    return '思考中… ${sec.toStringAsFixed(1)} 秒';
  }

  String get _doneThinkingLabel {
    final dur = widget.section.thinkingDuration;
    if (dur == null) return '已思考';
    final sec = math.max(1, (dur.inMilliseconds / 1000).round());
    return '已思考 $sec 秒';
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final reduced = AppMotion.reduce(context);
    final section = widget.section;
    final hasNarration =
        section.narration != null && section.narration!.trim().isNotEmpty;
    final hasThinking =
        section.thinking != null && section.thinking!.trim().isNotEmpty;
    final showThinkingHeader = hasThinking || (!hasNarration && _thinkingLive);
    final showLivePeek =
        _thinkingLive && !_thinkingOpen && !_userToggled && hasThinking;

    final compactThinking = hasNarration;
    final headerHeight = compactThinking ? 28.0 : 36.0;
    final labelSize = compactThinking ? 12.0 : 13.0;
    final labelLineHeight = compactThinking ? 18.0 : 20.0;
    final labelStyle = TextStyle(
      fontSize: labelSize,
      height: labelLineHeight / labelSize,
      fontWeight: _thinkingLive && !compactThinking
          ? FontWeight.w500
          : FontWeight.w400,
      color: _thinkingLive ? qy.accent : qy.ink2,
      fontFeatures: QiaoyueTypography.tabularFeatures,
    );

    return QiaoyueThreadRow(
      topLine: section.headerTopLine,
      bottomLine: section.headerBottomLine,
      knot: section.headerActive
          ? QiaoyueKnotKind.thinkingLive
          : QiaoyueKnotKind.thinkingDone,
      knotY: 19,
      animateEntrance: widget.animateEntrance,
      child: Padding(
        padding: EdgeInsets.only(
          top: hasNarration ? 8 : 1,
          bottom: hasNarration ? 4 : 3,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (hasNarration)
              StreamingFadeText(
                text: section.narration!,
                streaming: section.narrationStreaming,
                style: TextStyle(fontSize: 14, height: 22 / 14, color: qy.ink3),
              ),
            if (showThinkingHeader)
              Semantics(
                key: _thinkingHeaderKey,
                button: hasThinking,
                expanded: _thinkingOpen,
                child: InkWell(
                  key: ValueKey('section-thinking-toggle-${section.stableId}'),
                  borderRadius: AppRadius.tagAll,
                  onTap: hasThinking ? _toggleThinking : null,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: headerHeight),
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        vertical: compactThinking ? 4 : 6,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: _thinkingLive
                                ? ValueListenableBuilder<DateTime>(
                                    valueListenable: _clock,
                                    builder: (_, now, _) => QiaoyueShimmerText(
                                      _liveThinkingLabel(now),
                                      style: labelStyle,
                                    ),
                                  )
                                : Text(_doneThinkingLabel, style: labelStyle),
                          ),
                          const SizedBox(width: 8),
                          AnimatedOpacity(
                            opacity: hasThinking ? 1 : 0,
                            duration: reduced
                                ? Duration.zero
                                : AppMotion.lineColorFade,
                            child: AppExpansionArrow(
                              expanded: _thinkingOpen,
                              color: _thinkingLive ? qy.accent : qy.ink2,
                              size: compactThinking ? 14 : 16,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            if (hasThinking)
              QiaoyueCollapsible.thinkingPreview(
                expanded: showLivePeek,
                builder: (context) => LiveThinkingWindow(
                  text: section.thinking!,
                  streaming: _thinkingLive,
                  onTap: _toggleThinking,
                ),
              ),
            if (hasThinking)
              QiaoyueCollapsible.toolBody(
                expanded: _thinkingOpen,
                builder: (context) => ExpandedThinkingBody(
                  reasoning: section.thinking!,
                  streaming: _thinkingLive,
                  expanded: _thinkingOpen,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 巧月「查阅」只读聚合行（对标原型 `kind: 'cluster'` + `.cur` + `.lst` + `.stk`）。
///
/// 运行中显示茜色呼吸菱形、`查阅` 扫光文案、右侧 `N 项` 与下方实时当前项（`.cur`）；
/// 完成后呈现双叠菱形结，可展开浏览 28dp 明细列表，点击任意子项弹出完整工具详情底板。
class InspectClusterRow extends StatefulWidget {
  const InspectClusterRow({
    required this.row,
    required this.attachments,
    required this.animateEntrance,
    super.key,
  });

  final ClusterChoreographyRow row;
  final Map<String, Attachment> attachments;
  final bool animateEntrance;

  @override
  State<InspectClusterRow> createState() => _InspectClusterRowState();
}

class _InspectClusterRowState extends State<InspectClusterRow>
    with AutomaticKeepAliveClientMixin {
  final _headerKey = GlobalKey();
  bool _expanded = false;
  bool _userToggled = false;

  @override
  bool get wantKeepAlive => _userToggled;

  void _toggle() {
    final ctx = _headerKey.currentContext;
    if (ctx != null) {
      ContentExpansionNotification(anchor: ctx).dispatch(context);
    }
    setState(() {
      _expanded = !_expanded;
      _userToggled = true;
    });
    updateKeepAlive();
  }

  static IconData _iconForKind(InspectKind kind) => switch (kind) {
    InspectKind.read => LucideIcons.fileText,
    InspectKind.list => LucideIcons.folderOpen,
    InspectKind.grep || InspectKind.find => LucideIcons.search,
    InspectKind.info => LucideIcons.clock,
    InspectKind.memory => LucideIcons.bookmark,
    InspectKind.history => LucideIcons.history,
    InspectKind.skill => LucideIcons.bookOpen,
    InspectKind.mcpSearch => LucideIcons.search,
    InspectKind.tasks => LucideIcons.listChecks,
    InspectKind.apps => LucideIcons.smartphone,
  };

  void _openItemDetail(BuildContext context, InspectClusterItem item) {
    final record = item.record;
    if (record == null) return;
    showAppOptionSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.78,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.page,
              0,
              AppSpacing.page,
              AppSpacing.l,
            ),
            child: ResolvedToolCard(
              record: record,
              artifacts: [
                for (final id in record.artifacts)
                  if (widget.attachments[id] != null) widget.attachments[id]!,
              ],
              onOpenArtifact: (a) => showToolArtifact(context, a),
              onOpenImage: (a, tag) =>
                  showToolArtifact(context, a, heroTag: tag),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final qy = context.qy;
    final row = widget.row;
    final running = row.isActive;
    final stacked = !running && row.items.length > 1;
    final currentLabel = row.activeItemLabel ?? row.lastActiveItemLabel ?? '';

    return QiaoyueThreadRow(
      topLine: row.topLine,
      bottomLine: row.bottomLine,
      knot: running ? QiaoyueKnotKind.toolRunning : QiaoyueKnotKind.toolDone,
      knotY: 18,
      stacked: stacked,
      animateEntrance: widget.animateEntrance,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            key: _headerKey,
            button: true,
            expanded: _expanded,
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                key: ValueKey('cluster-toggle-${row.stableId}'),
                borderRadius: AppRadius.tagAll,
                onTap: _toggle,
                child: SizedBox(
                  height: 36,
                  child: Row(
                    children: [
                      Icon(
                        LucideIcons.bookOpen,
                        size: 16,
                        color: running ? qy.accent : qy.ink2,
                      ),
                      const SizedBox(width: 8),
                      if (running)
                        QiaoyueShimmerText(
                          '查阅',
                          style: TextStyle(
                            fontSize: 13,
                            height: 20 / 13,
                            fontWeight: FontWeight.w500,
                            color: qy.accent,
                          ),
                        )
                      else
                        Text(
                          '查阅',
                          style: TextStyle(
                            fontSize: 13,
                            height: 20 / 13,
                            fontWeight: FontWeight.w500,
                            color: qy.ink,
                          ),
                        ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          row.summary,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            height: 20 / 13,
                            color: qy.ink2,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${row.items.length} 项',
                        style: TextStyle(
                          fontSize: 12,
                          height: 16 / 12,
                          fontWeight: running
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: running ? qy.accent : qy.ink2,
                          fontFeatures: QiaoyueTypography.tabularFeatures,
                        ),
                      ),
                      const SizedBox(width: 4),
                      AppExpansionArrow(expanded: _expanded, color: qy.ink2),
                    ],
                  ),
                ),
              ),
            ),
          ),
          QiaoyueCollapsible(
            expanded: running && row.activeItemLabel != null,
            builder: (context) => Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                currentLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink2),
              ),
            ),
          ),
          QiaoyueCollapsible.toolBody(
            expanded: _expanded,
            builder: (context) => Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final item in row.items)
                    Material(
                      type: MaterialType.transparency,
                      child: InkWell(
                        borderRadius: AppRadius.tagAll,
                        onTap: item.record == null
                            ? null
                            : () => _openItemDetail(context, item),
                        child: SizedBox(
                          height: 28,
                          child: Row(
                            children: [
                              Icon(
                                _iconForKind(item.kind),
                                size: 14,
                                color: item.isRunning ? qy.accent : qy.ink2,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  item.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    height: 18 / 12,
                                    color: qy.ink2,
                                  ),
                                ),
                              ),
                              if (item.metric != null &&
                                  item.metric!.isNotEmpty) ...[
                                const SizedBox(width: 8),
                                Text(
                                  item.metric!,
                                  style: QiaoyueTypography.mono(
                                    fontSize: 12,
                                    height: 18,
                                    color: qy.ink2,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 展开历史过程后底部出现的「收起过程」按钮行（对标原型 `showCollapse`）。
class CollapseProcessRow extends StatelessWidget {
  const CollapseProcessRow({
    required this.onCollapse,
    required this.hasBelow,
    super.key,
  });

  final VoidCallback onCollapse;
  final bool hasBelow;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return QiaoyueThreadRow(
      topLine: QiaoyueLineTone.thread,
      bottomLine: hasBelow ? QiaoyueLineTone.thread : QiaoyueLineTone.none,
      knot: QiaoyueKnotKind.none,
      child: Align(
        alignment: Alignment.centerLeft,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: const ValueKey('turn-collapse-process'),
            borderRadius: AppRadius.tagAll,
            onTap: onCollapse,
            child: SizedBox(
              height: 36,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(LucideIcons.chevronUp, size: 16, color: qy.ink2),
                  const SizedBox(width: 6),
                  Text(
                    '收起过程',
                    style: TextStyle(
                      fontSize: 13,
                      height: 20 / 13,
                      color: qy.ink2,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
