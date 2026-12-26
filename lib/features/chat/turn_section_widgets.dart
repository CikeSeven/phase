/// 巧月滚动窗口过程行组件集合：轮次抬头、思考预览/全文行、中段旁白行、查阅聚合行与收起过程按钮。
///
/// 输入：编译自 [compileTurnChoreography] 的扁平 [ChoreographyRow] 子类与滚动窗口状态（`inWindow` / `pinned` / `hideKnot`）。
/// 输出：严格对齐滚动窗口规范的丝线轨道行，思考与查阅在「进行中 → 已完成」瞬间零高度跳动，
/// 思考五行预览复用 [LiveThinkingWindow] 保留末行平滑步进展示，超长思考全文走固定限高虚拟化分块列表。
/// 副作用：运行中的抬头与思考行各自维护本地计时 `Timer`，离开运行态或卸载时立刻取消。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_expansion.dart';
import '../../core/widgets/content_expansion_notification.dart';
import '../../data/models/attachment.dart';
import '../tools/tool_presentation.dart';
import 'chat_markdown.dart';
import 'chat_selection_area.dart';
import 'choreography_primitives.dart';
import 'inspect_cluster_detail_sheet.dart';
import 'qiaoyue_thread_rail.dart';
import 'thinking_panel.dart';
import 'turn_choreography.dart';
import '../../core/widgets/icons/icons.dart';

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
    this.awaitingBackgroundTasks = false,
    this.animateEntrance = false,
    super.key,
  });

  final String label;
  final bool activeTurn;
  final bool awaitingBackgroundTasks;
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
        (widget.activeTurn || widget.awaitingBackgroundTasks) &&
        !widget.isError &&
        !widget.isStopped &&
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
    if (widget.activeTurn || widget.awaitingBackgroundTasks) {
      final rawElapsed = now.difference(widget.startedAt);
      // 跳过明显陈旧或跨日时钟偏移，防止静态样本或跨时区时间展示异常大分钟数。
      final safeElapsed =
          rawElapsed.isNegative || rawElapsed >= const Duration(hours: 6)
          ? (reduced ? Duration.zero : now.difference(_mountTime))
          : rawElapsed;
      if (!widget.activeTurn && widget.awaitingBackgroundTasks) {
        return '等待后台任务 · ${formatTurnClock(safeElapsed)}';
      }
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
                        style: QiaoyueTypography.mono(
                          fontSize: 12,
                          height: 22,
                          color: widget.isError ? qy.err : qy.ink2,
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

/// 巧月滚动窗口思考行（对标交互原型 `isThink`）：
///
/// - 进行中：标题行显示「思考中 · 小节标题」（无标题时「思考中…」）+ 实时 `X.X 秒`，
///   下方展开 5 行平滑步进预览窗（保留上一屏末行衔接阅读，最高 `100dp`）；
/// - 完成后（仍在窗口内）：同位退色为「小节标题 / 已思考」+ `X 秒`，继续排空末尾堆积行且零跳高；
/// - 窗口内点开（钉住）：圆结变茜色、箭头朝上、收起 5 行预览并展开完整思考（最高 `420dp`）；
/// - 展开历史过程查看时：默认收起单行，点按原地展开/收起全文。
class ProcessThinkingRow extends StatefulWidget {
  const ProcessThinkingRow({
    required this.row,
    required this.inWindow,
    required this.pinned,
    required this.animateEntrance,
    this.hideKnot = false,
    this.onTogglePin,
    super.key,
  });

  final ThinkingChoreographyRow row;
  final bool inWindow;
  final bool pinned;
  final bool hideKnot;
  final VoidCallback? onTogglePin;
  final bool animateEntrance;

  @override
  State<ProcessThinkingRow> createState() => _ProcessThinkingRowState();
}

class _ProcessThinkingRowState extends State<ProcessThinkingRow> {
  final _headerKey = GlobalKey();
  final _clock = ValueNotifier<DateTime>(DateTime.now());
  Timer? _ticker;
  bool _historyExpanded = false;

  bool get _isLive => widget.row.streaming;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant ProcessThinkingRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.row.stableId != widget.row.stableId) {
      _historyExpanded = false;
    }
    _syncTicker();
  }

  void _syncTicker() {
    final running =
        _isLive &&
        widget.row.startedAt != null &&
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

  @override
  void dispose() {
    _ticker?.cancel();
    _clock.dispose();
    super.dispose();
  }

  void _handleTap() {
    if (widget.inWindow) {
      if (_isLive) return;
      widget.onTogglePin?.call();
      return;
    }
    final ctx = _headerKey.currentContext;
    if (ctx != null) {
      ContentExpansionNotification(anchor: ctx).dispatch(context);
    }
    setState(() => _historyExpanded = !_historyExpanded);
  }

  String _liveMeta(DateTime now) {
    final started = widget.row.startedAt;
    if (started == null) return '';
    final elapsed =
        (widget.row.duration ?? Duration.zero) + now.difference(started);
    final sec = elapsed.isNegative ? 0.0 : elapsed.inMilliseconds / 1000.0;
    return '${sec.toStringAsFixed(1)} 秒';
  }

  String get _doneMeta {
    final dur = widget.row.duration;
    if (dur == null) return '';
    return formatChoreographyDuration(dur);
  }

  String get _liveTitle {
    final heading = widget.row.heading;
    if (heading != null && heading.isNotEmpty) return '思考中 · $heading';
    return '思考中…';
  }

  String get _doneTitle {
    final heading = widget.row.heading;
    if (heading != null && heading.isNotEmpty) return heading;
    return '已思考';
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final row = widget.row;
    final hasContent = row.reasoning.trim().isNotEmpty;
    final inWindow = widget.inWindow;
    final pinned = inWindow && !_isLive && widget.pinned;
    final windowCollapsed =
        inWindow && !_isLive && !pinned && row.windowCollapsed;
    final fullOpen = inWindow ? pinned : _historyExpanded;
    final peekOpen =
        hasContent && (_isLive || (inWindow && !fullOpen && !windowCollapsed));
    final canToggle = hasContent && (!inWindow || !_isLive);

    // 对齐原型箭头方向：窗口预览态朝右、点开钉住后朝上（-90°）；历史展开态朝右 ↔ 朝下（+90°）。
    final double chevronTurns;
    if (inWindow) {
      chevronTurns = pinned ? -0.25 : 0.0;
    } else {
      chevronTurns = _historyExpanded ? 0.25 : 0.0;
    }

    final knot = _isLive
        ? QiaoyueKnotKind.thinkingLive
        : pinned
        ? QiaoyueKnotKind.thinkingPinned
        : QiaoyueKnotKind.thinkingDone;

    final titleText = _isLive ? _liveTitle : _doneTitle;
    final semanticsLabel = pinned ? '已固定展开，$titleText' : titleText;

    return QiaoyueThreadRow(
      topLine: row.topLine,
      bottomLine: row.bottomLine,
      knot: knot,
      knotY: 18,
      hideKnot: widget.hideKnot,
      animateEntrance: widget.animateEntrance,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            key: _headerKey,
            button: canToggle,
            expanded: fullOpen,
            label: semanticsLabel,
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                key: ValueKey('process-thinking-toggle-${row.stableId}'),
                borderRadius: AppRadius.tagAll,
                onTap: canToggle ? _handleTap : null,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 36),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            titleText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              height: 20 / 13,
                              fontWeight: FontWeight.w500,
                              color: _isLive ? qy.accent : qy.ink3,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (_isLive)
                          ValueListenableBuilder<DateTime>(
                            valueListenable: _clock,
                            builder: (_, now, _) {
                              final meta = _liveMeta(now);
                              if (meta.isEmpty) return const SizedBox.shrink();
                              return Text(
                                meta,
                                style: QiaoyueTypography.mono(
                                  fontSize: 12,
                                  height: 20,
                                  color: qy.accent,
                                ),
                              );
                            },
                          )
                        else if (_doneMeta.isNotEmpty)
                          Text(
                            _doneMeta,
                            style: QiaoyueTypography.mono(
                              fontSize: 12,
                              height: 20,
                              color: qy.ink2,
                            ),
                          ),
                        const SizedBox(width: 4),
                        AppExpansionArrow(
                          expanded: fullOpen,
                          turnsOverride: chevronTurns,
                          color: qy.ink2,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (hasContent)
            QiaoyueCollapsible.rollingPanel(
              expanded: peekOpen,
              maintainState: false,
              builder: (context) => LiveThinkingWindow(
                key: ValueKey('process-thinking-peek-${row.stableId}'),
                text: row.reasoning,
                streaming: _isLive,
                showHeading: false,
                bottomPadding: 10,
                onTap: canToggle ? _handleTap : null,
              ),
            ),
          if (hasContent)
            QiaoyueCollapsible.rollingPanel(
              expanded: fullOpen,
              maintainState: false,
              builder: (context) => ExpandedThinkingBody(
                key: ValueKey('process-thinking-full-${row.stableId}'),
                reasoning: row.reasoning,
                streaming: _isLive,
                expanded: fullOpen,
                maxHeight: inWindow ? 420.0 : 280.0,
                padding: const EdgeInsets.only(bottom: 10),
                textStyle: TextStyle(
                  fontSize: 13,
                  height: 20 / 13,
                  color: qy.ink2,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 过程流中的历史正文行（展开总针脚历史过程后，以完整 Markdown 挂载到丝线轨道）。
class ProcessNarrationRow extends StatelessWidget {
  const ProcessNarrationRow({
    required this.row,
    required this.animateEntrance,
    this.inWindow = false,
    this.pinned = false,
    this.onTogglePin,
    super.key,
  });

  final NarrationChoreographyRow row;
  final bool animateEntrance;
  final bool inWindow;
  final bool pinned;
  final VoidCallback? onTogglePin;

  Widget _buildMarkdownBody(BuildContext context, Color color) {
    final body = ChatMarkdown(
      key: ValueKey('process-narration-markdown-${row.stableId}'),
      text: row.text,
      textColor: color,
      streaming: row.streaming,
    );
    final hasSelectionAncestor = SelectionContainer.maybeOf(context) != null;
    return hasSelectionAncestor ? body : ChatSelectionArea(child: body);
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final collapsed =
        inWindow && !row.streaming && row.windowCollapsed && !pinned;
    final isPinned = inWindow && !row.streaming && pinned;
    final compactLine = row.text.replaceAll(RegExp(r'\s+'), ' ').trim();

    Widget content;
    if (collapsed) {
      content = Semantics(
        button: onTogglePin != null,
        expanded: false,
        label: compactLine,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: ValueKey('process-narration-toggle-${row.stableId}'),
            borderRadius: AppRadius.tagAll,
            onTap: onTogglePin,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 36),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        compactLine,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          height: 20 / 13,
                          color: qy.ink2,
                        ),
                      ),
                    ),
                    if (onTogglePin != null) ...[
                      const SizedBox(width: 4),
                      AppExpansionArrow(
                        expanded: false,
                        turnsOverride: 0.0,
                        color: qy.ink2,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    } else if (isPinned) {
      content = Semantics(
        button: onTogglePin != null,
        expanded: true,
        label: '已固定展开，$compactLine',
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: ValueKey('process-narration-toggle-${row.stableId}'),
            borderRadius: AppRadius.tagAll,
            onTap: onTogglePin,
            child: Padding(
              padding: const EdgeInsets.only(top: 6, bottom: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: _buildMarkdownBody(context, qy.ink)),
                  if (onTogglePin != null) ...[
                    const SizedBox(width: 4),
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: AppExpansionArrow(
                        expanded: true,
                        turnsOverride: -0.25,
                        color: qy.ink2,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      );
    } else {
      content = Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 4),
        child: _buildMarkdownBody(context, qy.ink),
      );
    }

    return QiaoyueThreadRow(
      topLine: row.topLine,
      bottomLine: row.bottomLine,
      knot: QiaoyueKnotKind.none,
      animateEntrance: animateEntrance,
      growHeightOnEntrance: false,
      slideContentOnEntrance: false,
      child: content,
    );
  }
}

/// 巧月「查阅」只读聚合行（对标交互原型 `isCluster`）：
///
/// 运行中与完成后均维持单行 `36dp`（零高度跳动）：
/// - 运行中：放大镜图标 + 茜色「查阅中」+ 当前子项 + 茜色 `k / N`；
/// - 完成后：放大镜图标 + 「查阅」+ 聚合摘要 + `N 项` + 双叠菱形结；
/// - 展开（窗口内钉住或历史展开）：缩进 `24dp` 的 `36dp` 编号明细列表（含工具图标、指标与进入箭头），
///   点击子项弹出巧月查阅详情底板并直出该项展开面板，支持在底板内切换同组其余查阅项。
class InspectClusterRow extends StatefulWidget {
  const InspectClusterRow({
    required this.row,
    required this.attachments,
    required this.animateEntrance,
    this.inWindow = false,
    this.pinned = false,
    this.hideKnot = false,
    this.onTogglePin,
    super.key,
  });

  final ClusterChoreographyRow row;
  final Map<String, Attachment> attachments;
  final bool animateEntrance;
  final bool inWindow;
  final bool pinned;
  final bool hideKnot;
  final VoidCallback? onTogglePin;

  @override
  State<InspectClusterRow> createState() => _InspectClusterRowState();
}

class _InspectClusterRowState extends State<InspectClusterRow>
    with AutomaticKeepAliveClientMixin {
  final _headerKey = GlobalKey();
  bool _historyExpanded = false;
  bool _userToggled = false;

  @override
  bool get wantKeepAlive => _userToggled;

  void _toggle() {
    if (widget.inWindow) {
      if (widget.row.isActive) return;
      widget.onTogglePin?.call();
      return;
    }
    final ctx = _headerKey.currentContext;
    if (ctx != null) {
      ContentExpansionNotification(anchor: ctx).dispatch(context);
    }
    setState(() {
      _historyExpanded = !_historyExpanded;
      _userToggled = true;
    });
    updateKeepAlive();
  }

  void _openItemDetail(BuildContext context, int index) {
    if (index < 0 || index >= widget.row.items.length) return;
    if (widget.row.items[index].record == null) return;
    showInspectClusterDetailSheet(
      context: context,
      items: widget.row.items,
      initialIndex: index,
      attachments: widget.attachments,
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final qy = context.qy;
    final row = widget.row;
    final running = row.isActive;
    final isPinnedInWindow = widget.inWindow && !running && widget.pinned;
    final isExpanded = widget.inWindow ? isPinnedInWindow : _historyExpanded;
    final stacked = !running && row.items.length > 1;
    final canToggle = !widget.inWindow || !running;
    final currentLabel = row.activeItemLabel ?? row.lastActiveItemLabel ?? '';
    final detailText = running ? currentLabel : row.summary;
    final metaText = running
        ? '${row.activeCount} / ${row.items.length}'
        : '${row.items.length} 项';
    final semanticsLabel = isPinnedInWindow
        ? '已固定展开，查阅 ${row.summary}，${row.items.length} 项'
        : running
        ? '查阅中 $currentLabel，$metaText'
        : '查阅 ${row.summary}，${row.items.length} 项';

    return QiaoyueThreadRow(
      topLine: row.topLine,
      bottomLine: row.bottomLine,
      knot: running
          ? QiaoyueKnotKind.toolRunning
          : isPinnedInWindow
          ? QiaoyueKnotKind.toolDoneActive
          : QiaoyueKnotKind.toolDone,
      knotY: 18,
      stacked: stacked,
      accentStacked: isPinnedInWindow,
      hideKnot: widget.hideKnot,
      animateEntrance: widget.animateEntrance,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            key: _headerKey,
            button: canToggle,
            expanded: isExpanded,
            label: semanticsLabel,
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                key: ValueKey('cluster-toggle-${row.stableId}'),
                borderRadius: AppRadius.tagAll,
                onTap: canToggle ? _toggle : null,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 36),
                  child: Row(
                    children: [
                      QiaoyueIcon(
                        QiaoyueIcons.grepSearch,
                        size: 16,
                        color: qy.ink2,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        running ? '查阅中' : '查阅',
                        style: TextStyle(
                          fontSize: 13,
                          height: 20 / 13,
                          fontWeight: FontWeight.w500,
                          color: running ? qy.accent : qy.ink,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          detailText,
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
                        metaText,
                        style: QiaoyueTypography.mono(
                          fontSize: 12,
                          height: 20,
                          fontWeight: running
                              ? FontWeight.w500
                              : FontWeight.w400,
                          color: running ? qy.accent : qy.ink2,
                        ),
                      ),
                      const SizedBox(width: 4),
                      AppExpansionArrow(
                        expanded: isExpanded,
                        turnsOverride: isExpanded ? 0.25 : 0.0,
                        color: qy.ink2,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          QiaoyueCollapsible.rollingPanel(
            expanded: isExpanded,
            maintainState: false,
            builder: (context) => Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 0, 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var k = 0; k < row.items.length; k++)
                    _ClusterDetailItemRow(
                      ordinal: (k + 1).toString().padLeft(2, '0'),
                      item: row.items[k],
                      onTap: row.items[k].record == null
                          ? null
                          : () => _openItemDetail(context, k),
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

class _ClusterDetailItemRow extends StatelessWidget {
  const _ClusterDetailItemRow({
    required this.ordinal,
    required this.item,
    required this.onTap,
  });

  final String ordinal;
  final InspectClusterItem item;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final hasMetric = item.metric != null && item.metric!.isNotEmpty;
    final interactive = onTap != null;
    final semanticsLabel = hasMetric
        ? '$ordinal ${item.label}，${item.metric}'
        : '$ordinal ${item.label}';

    return Semantics(
      button: interactive,
      label: semanticsLabel,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          key: ValueKey('cluster-item-${item.toolCallId}'),
          borderRadius: AppRadius.tagAll,
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 36),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final maxMetricWidth = math.min(
                    constraints.maxWidth * 0.36,
                    math.max(0.0, constraints.maxWidth - 96.0),
                  );
                  return Row(
                    children: [
                      Text(
                        ordinal,
                        style: QiaoyueTypography.mono(
                          fontSize: 11.5,
                          height: 18,
                          color: qy.ink2,
                        ),
                      ),
                      const SizedBox(width: 6),
                      ExcludeSemantics(
                        child: QiaoyueIcon(
                          ToolPresentation.icon(item.toolName),
                          size: 14,
                          color: qy.ink2,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          item.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            height: 18 / 13,
                            color: interactive ? qy.ink3 : qy.ink2,
                          ),
                        ),
                      ),
                      if (hasMetric && maxMetricWidth > 0) ...[
                        const SizedBox(width: 8),
                        ConstrainedBox(
                          constraints: BoxConstraints(maxWidth: maxMetricWidth),
                          child: Text(
                            item.metric!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: QiaoyueTypography.mono(
                              fontSize: 12,
                              height: 18,
                              color: qy.ink2,
                            ),
                          ),
                        ),
                      ],
                      if (interactive) ...[
                        const SizedBox(width: 4),
                        ExcludeSemantics(
                          child: QiaoyueIcon(
                            QiaoyueIcons.chevronRight,
                            size: 14,
                            color: qy.ink2,
                          ),
                        ),
                      ],
                    ],
                  );
                },
              ),
            ),
          ),
        ),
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
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 36),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    QiaoyueIcon(
                      QiaoyueIcons.chevronUp,
                      size: 16,
                      color: qy.ink2,
                    ),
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
      ),
    );
  }
}

/// 后台挂起任务等待完成并自动续答时的丝线尾行，表明本大轮尚未完全结束。
class AwaitingBackgroundTasksRow extends StatelessWidget {
  const AwaitingBackgroundTasksRow({super.key});

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return QiaoyueThreadRow(
      key: const ValueKey('turn-awaiting-background-row'),
      topLine: QiaoyueLineTone.accent,
      bottomLine: QiaoyueLineTone.none,
      knot: QiaoyueKnotKind.thinkingLive,
      knotY: 16,
      animateEntrance: false,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 32),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              QiaoyueIcon(QiaoyueIcons.terminal, size: 14, color: qy.accent),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  '等待后台任务完成后继续',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    height: 20 / 13,
                    fontWeight: FontWeight.w500,
                    color: qy.ink2,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
