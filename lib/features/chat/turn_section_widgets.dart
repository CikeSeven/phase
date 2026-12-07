/// 巧月滚动窗口过程行组件集合：轮次抬头、思考预览/全文行、中段旁白行、查阅聚合行与收起过程按钮。
///
/// 输入：编译自 [compileTurnChoreography] 的扁平 [ChoreographyRow] 子类与滚动窗口状态（`inWindow` / `pinned` / `hideKnot`）。
/// 输出：严格对齐滚动窗口规范的丝线轨道行，思考与查阅在「进行中 → 已完成」瞬间零高度跳动，
/// 思考三行预览采用 O(1) 尾部切片与顶部 20dp 渐隐遮罩，超长思考全文走固定限高虚拟化分块列表。
/// 副作用：运行中的抬头与思考行各自维护本地计时 `Timer`，离开运行态或卸载时立刻取消。
library;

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
///   下方展开 3 行底对齐渐隐预览窗（`60dp`，顶部 `20dp` 渐隐）；
/// - 完成后（仍在窗口内）：同位退色为「小节标题 / 已思考」+ `X 秒`，预览窗保持展开不跳高；
/// - 窗口内点开（钉住）：圆结变茜色、箭头朝上、收起 3 行预览并展开完整思考（最高 `420dp`）；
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
    final fullOpen = inWindow ? pinned : _historyExpanded;
    final peekOpen = hasContent && (_isLive || (inWindow && !fullOpen));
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
    final peekSource = row.body.isNotEmpty ? row.body : row.reasoning;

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
              builder: (context) => Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: _ThinkingThreeLinePeek(
                  key: ValueKey('process-thinking-peek-${row.stableId}'),
                  text: peekSource,
                  onTap: canToggle ? _handleTap : null,
                ),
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

/// 思考三行底对齐预览窗：固定最多显示 3 行（默认 60dp，随系统字号缩放），
/// 顶部 `20dp` 渐隐遮罩，并仅截取末尾 480 字保证超长思考流式 O(1) 渲染。
class _ThinkingThreeLinePeek extends StatelessWidget {
  const _ThinkingThreeLinePeek({required this.text, this.onTap, super.key});

  static const int _maxPreviewChars = 480;

  final String text;
  final VoidCallback? onTap;

  static String _tailSlice(String raw) {
    if (raw.length <= _maxPreviewChars) return raw;
    var start = raw.length - _maxPreviewChars;
    if (start > 0 &&
        start < raw.length &&
        (raw.codeUnitAt(start) & 0xFC00) == 0xDC00) {
      start++;
    }
    return raw.substring(start);
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final scaler = MediaQuery.textScalerOf(context);
    final lineHeight = scaler.scale(13) * (20 / 13);
    final maxHeight = (lineHeight * 3).ceilToDouble();
    final clipped = _tailSlice(text);

    // reverse: true 使溢出内容天然底对齐，且不足 3 行时自动贴合实际行高，零额外滚动控制器开销。
    Widget view = ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (bounds) {
          if (bounds.height <= lineHeight * 1.5) {
            return const LinearGradient(colors: [Colors.black, Colors.black])
                .createShader(bounds);
          }
          final fadeStop = (20.0 / bounds.height).clamp(0.08, 0.55);
          return LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            stops: [0.0, fadeStop, 1.0],
            colors: const [Colors.transparent, Colors.black, Colors.black],
          ).createShader(bounds);
        },
        child: SingleChildScrollView(
          reverse: true,
          primary: false,
          physics: const NeverScrollableScrollPhysics(),
          child: SizedBox(
            width: double.infinity,
            child: Text(
              clipped,
              style: TextStyle(fontSize: 13, height: 20 / 13, color: qy.ink2),
            ),
          ),
        ),
      ),
    );

    if (onTap != null) {
      view = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: view,
      );
    }
    return view;
  }
}

/// 过程流中的过渡旁白行（若有中段说明文本时挂载到丝线轨道）。
class ProcessNarrationRow extends StatelessWidget {
  const ProcessNarrationRow({
    required this.row,
    required this.animateEntrance,
    super.key,
  });

  final NarrationChoreographyRow row;
  final bool animateEntrance;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return QiaoyueThreadRow(
      topLine: row.topLine,
      bottomLine: row.bottomLine,
      knot: QiaoyueKnotKind.none,
      animateEntrance: animateEntrance,
      child: Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 4),
        child: StreamingFadeText(
          text: row.text,
          streaming: row.streaming,
          style: TextStyle(fontSize: 14, height: 22 / 14, color: qy.ink3),
        ),
      ),
    );
  }
}

/// 巧月「查阅」只读聚合行（对标交互原型 `isCluster`）：
///
/// 运行中与完成后均维持单行 `36dp`（零高度跳动）：
/// - 运行中：放大镜图标 + 茜色「查阅中」+ 当前子项 + 茜色 `k / N`；
/// - 完成后：放大镜图标 + 「查阅」+ 聚合摘要 + `N 项` + 双叠菱形结；
/// - 展开（窗口内钉住或历史展开）：缩进 `24dp` 的 `01 / 02` 编号明细列表，点击任意子项弹出详情底板。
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
                      Icon(LucideIcons.search, size: 16, color: qy.ink2),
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
                          : () => _openItemDetail(context, row.items[k]),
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
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: AppRadius.tagAll,
        onTap: onTap,
        child: SizedBox(
          height: 28,
          child: Row(
            children: [
              Text(
                ordinal,
                style: QiaoyueTypography.mono(
                  fontSize: 12,
                  height: 18,
                  color: qy.ink3,
                ),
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
              if (item.metric != null && item.metric!.isNotEmpty) ...[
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
