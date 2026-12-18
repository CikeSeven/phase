import 'package:flutter/material.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/utils/external_web_link.dart';
import '../../core/widgets/app_expansion.dart';
import '../../core/widgets/content_expansion_notification.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/provider_gateway.dart';
import '../chat/choreography_primitives.dart';
import '../tools/tool_card.dart';
import 'web_tool_result_view.dart';

/// 巧月服务端原生搜索卡片（承载 Responses / Codex、Anthropic / DeepSeek、Gemini、
/// OpenRouter、Qwen、智谱、Perplexity 等协议级原生搜索过程与引用来源）。
///
/// 完整对齐 [ToolCard] 的巧月三态零跳高编排（`CARD_ON ↔ CARD_FLAT ↔ CARD_OFF`）：
/// 运行中抬升为圆角 `14` 卡片，窗口预览态退框保留 `108dp` 预览不跳高，
/// 窗口最旧位收起为单行，点按可钉住扩至 `420dp`，挤出时播放两拍收起动效。
class NativeWebSearchCard extends StatefulWidget {
  const NativeWebSearchCard({
    required this.snapshot,
    required this.retrievedAt,
    this.grouped = true,
    this.initiallyExpanded = false,
    this.isActive,
    this.displayMode = ToolCardDisplayMode.standalone,
    this.onTogglePinned,
    this.maxBodyHeight,
    this.scrollable = true,
    super.key,
  });

  final NativeWebSearchSnapshot snapshot;
  final DateTime retrievedAt;
  final bool grouped;
  final bool initiallyExpanded;

  /// 由上层回合编排下发的真实活跃态；未传时回落至 [NativeWebSearchSnapshot.isSearching]。
  final bool? isActive;

  /// 滚动窗口编排模式；默认 [ToolCardDisplayMode.standalone]。
  final ToolCardDisplayMode displayMode;

  /// 滚动窗口内点按已完成搜索卡片标题时触发，用于切换钉住态（`108dp ↔ 420dp`）。
  final VoidCallback? onTogglePinned;
  final double? maxBodyHeight;
  final bool scrollable;

  /// 当前快照是否具备可展开展示的结构化详情或运行占位。
  static bool hasBodyContentFor(
    NativeWebSearchSnapshot snapshot, {
    bool? isSearching,
  }) {
    final searching = isSearching ?? snapshot.isSearching;
    return searching ||
        snapshot.sources.isNotEmpty ||
        snapshot.queries.isNotEmpty ||
        (snapshot.url != null && snapshot.url!.isNotEmpty) ||
        (snapshot.pattern != null && snapshot.pattern!.isNotEmpty) ||
        (snapshot.error != null && snapshot.error!.isNotEmpty);
  }

  /// 计算结中心纵坐标：与 [ToolCallCard.knotYFor] 一致，保证 `CARD_ON ↔ CARD_FLAT`
  /// 结位零偏移，以及珠子飞入针脚行时从菱形结正中心起飞。
  static double knotYFor({
    required bool isSearching,
    required bool hasBodyContent,
    required ToolCardDisplayMode displayMode,
  }) {
    if (displayMode == ToolCardDisplayMode.windowPreview ||
        displayMode == ToolCardDisplayMode.windowPinned) {
      return (isSearching || hasBodyContent) ? 25.0 : 18.0;
    }
    if (displayMode == ToolCardDisplayMode.windowCollapsed) {
      return isSearching ? 25.0 : 18.0;
    }
    if (displayMode == ToolCardDisplayMode.windowClosing) return 18.0;
    return isSearching ? 23.0 : 18.0;
  }

  @override
  State<NativeWebSearchCard> createState() => _NativeWebSearchCardState();
}

class _NativeWebSearchCardState extends State<NativeWebSearchCard> {
  final _headerKey = GlobalKey();
  late bool _expanded = widget.initiallyExpanded;

  bool get _isSearching => widget.isActive ?? widget.snapshot.isSearching;

  bool get _canExpand => NativeWebSearchCard.hasBodyContentFor(
    widget.snapshot,
    isSearching: _isSearching,
  );

  bool get _inRollingWindow =>
      widget.displayMode != ToolCardDisplayMode.standalone;

  bool get _isWindowPinned =>
      widget.displayMode == ToolCardDisplayMode.windowPinned;

  bool get _allowInnerScroll =>
      widget.scrollable &&
      widget.displayMode != ToolCardDisplayMode.windowCollapsed &&
      widget.displayMode != ToolCardDisplayMode.windowClosing;

  double get _effectiveMaxBodyHeight =>
      widget.maxBodyHeight ??
      switch (widget.displayMode) {
        ToolCardDisplayMode.standalone => 240.0,
        ToolCardDisplayMode.windowPreview ||
        ToolCardDisplayMode.windowCollapsed ||
        ToolCardDisplayMode.windowClosing => 108.0,
        ToolCardDisplayMode.windowPinned => 420.0,
      };

  bool get _isBodyOpen => switch (widget.displayMode) {
    ToolCardDisplayMode.standalone => _isSearching || _expanded,
    ToolCardDisplayMode.windowPreview => _isSearching || _canExpand,
    ToolCardDisplayMode.windowCollapsed => _isSearching,
    ToolCardDisplayMode.windowPinned => _canExpand,
    ToolCardDisplayMode.windowClosing => false,
  };

  QiaoyueIconData get _icon => switch (widget.snapshot.action) {
    'open_page' => QiaoyueIcons.webFetch,
    'find_in_page' => QiaoyueIcons.search,
    _ => QiaoyueIcons.webSearch,
  };

  String get _searchingLabel => switch (widget.snapshot.action) {
    'open_page' => '打开中…',
    'find_in_page' => '查找中…',
    _ => '搜索中…',
  };

  void _toggle() {
    if (_isSearching ||
        !_canExpand ||
        widget.displayMode == ToolCardDisplayMode.windowClosing) {
      return;
    }
    if (_inRollingWindow && widget.onTogglePinned != null) {
      widget.onTogglePinned!();
      return;
    }
    final ctx = _headerKey.currentContext;
    if (ctx != null) {
      ContentExpansionNotification(anchor: ctx).dispatch(context);
    }
    setState(() => _expanded = !_expanded);
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final reduced = AppMotion.reduce(context);
    final snapshot = widget.snapshot;
    final elevated = _isSearching;
    final inWindow = _inRollingWindow;
    final isClosing = widget.displayMode == ToolCardDisplayMode.windowClosing;
    final isWindowCollapsed =
        widget.displayMode == ToolCardDisplayMode.windowCollapsed;
    final isPinned = _isWindowPinned;
    final canExpand = _canExpand;
    final isOpen = _isBodyOpen;
    final useWindowCardGeometry =
        inWindow && !isClosing && !isWindowCollapsed && (elevated || canExpand);

    final iconColor = elevated
        ? qy.accent
        : snapshot.isFailed
        ? qy.err
        : qy.ink2;

    final double? chevronTurns = inWindow
        ? (elevated
              ? 0.0
              : isClosing || isWindowCollapsed
              ? 0.0
              : isPinned
              ? -0.25
              : 0.25)
        : null;
    final canTapHeader = !elevated && !isClosing && canExpand;
    final summary = snapshot.summaryTarget;

    final statusWidget = elevated
        ? QiaoyueShimmerText(
            _searchingLabel,
            style: const TextStyle(
              fontSize: 12,
              height: 16 / 12,
              fontWeight: FontWeight.w600,
            ),
          )
        : snapshot.isFailed
        ? Text(
            '已失败',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              height: 16 / 12,
              fontWeight: FontWeight.w600,
              color: qy.err,
            ),
          )
        : Text(
            snapshot.sources.isNotEmpty
                ? '${snapshot.sources.length} 个来源'
                : switch (snapshot.action) {
                    'open_page' => '已打开',
                    'find_in_page' => '已查找',
                    _ => '已完成',
                  },
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              height: 16 / 12,
              color: qy.ink2,
              fontFeatures: QiaoyueTypography.tabularFeatures,
            ),
          );

    final header = Semantics(
      key: _headerKey,
      button: canTapHeader,
      expanded: inWindow ? isPinned : isOpen,
      hint: isPinned ? '已固定展开，再次点按取消固定' : null,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: AppRadius.tagAll,
          onTap: canTapHeader ? _toggle : null,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 36),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final maxStatusWidth = (constraints.maxWidth - 72.0).clamp(
                    0.0,
                    double.infinity,
                  );
                  return Row(
                    children: [
                      TweenAnimationBuilder<Color?>(
                        tween: ColorTween(end: iconColor),
                        duration: reduced
                            ? Duration.zero
                            : const Duration(milliseconds: 240),
                        curve: Curves.easeOut,
                        builder: (_, color, _) => QiaoyueIcon(
                          _icon,
                          size: 16,
                          color: color ?? iconColor,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: LayoutBuilder(
                          builder: (context, innerConstraints) {
                            final hasSummary = summary.isNotEmpty;
                            final titleMaxWidth =
                                (innerConstraints.maxWidth -
                                        (hasSummary ? 8.0 : 0.0))
                                    .clamp(0.0, double.infinity);
                            return Row(
                              children: [
                                ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxWidth: titleMaxWidth,
                                  ),
                                  child: Text(
                                    snapshot.titleLabel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13,
                                      height: 18 / 13,
                                      fontWeight: elevated && !inWindow
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                      color: qy.ink,
                                    ),
                                  ),
                                ),
                                if (hasSummary) ...[
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      summary,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 13,
                                        height: 18 / 13,
                                        color: qy.ink2,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            );
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      ConstrainedBox(
                        constraints: BoxConstraints(maxWidth: maxStatusWidth),
                        child: statusWidget,
                      ),
                      if (canExpand || elevated) ...[
                        const SizedBox(width: 4),
                        AnimatedOpacity(
                          opacity: elevated ? 0 : 1,
                          duration: reduced
                              ? Duration.zero
                              : const Duration(milliseconds: 160),
                          curve: Curves.easeOut,
                          child: AppExpansionArrow(
                            expanded: isOpen,
                            turnsOverride: chevronTurns,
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

    final bodyPadding = inWindow
        ? const EdgeInsets.fromLTRB(0, 2, 0, 6)
        : EdgeInsets.only(top: elevated ? 6 : 4, bottom: elevated ? 0 : 8);

    final body = canExpand
        ? (inWindow
              ? QiaoyueCollapsible.rollingPanel(
                  expanded: isOpen,
                  maintainState: false,
                  builder: (context) => Padding(
                    padding: bodyPadding,
                    child: _buildExpandedBody(
                      context,
                      snapshot,
                      searching: elevated,
                      inWindow: inWindow,
                    ),
                  ),
                )
              : QiaoyueCollapsible.toolBody(
                  expanded: isOpen,
                  builder: (context) => Padding(
                    padding: bodyPadding,
                    child: _buildExpandedBody(
                      context,
                      snapshot,
                      searching: elevated,
                      inWindow: inWindow,
                    ),
                  ),
                ))
        : const SizedBox.shrink();

    // 滚动窗口内 CARD_ON（14,4,14,10）↔ CARD_FLAT（0,4,0,10）上下留白恒定（零跳高），
    // 被挤出窗口或进入最旧收起位切为 CARD_OFF（0,0）；独立卡片仅运行态抬升。
    final EdgeInsetsGeometry cardMargin;
    final EdgeInsetsGeometry cardPadding;
    if (inWindow) {
      if (useWindowCardGeometry) {
        cardMargin = const EdgeInsets.fromLTRB(0, 2, 0, 8);
        cardPadding = elevated
            ? const EdgeInsets.fromLTRB(14, 4, 14, 10)
            : const EdgeInsets.fromLTRB(0, 4, 0, 10);
      } else {
        cardMargin = EdgeInsets.zero;
        cardPadding = EdgeInsets.zero;
      }
    } else {
      cardMargin = elevated
          ? const EdgeInsets.only(bottom: 6)
          : EdgeInsets.zero;
      cardPadding = elevated
          ? const EdgeInsets.fromLTRB(14, 3, 14, 14)
          : EdgeInsets.zero;
    }

    return AnimatedContainer(
      duration: reduced ? Duration.zero : AppMotion.toolCardBody,
      curve: inWindow ? AppMotion.rollingCurve : AppMotion.toolCardBodyCurve,
      margin: cardMargin,
      padding: cardPadding,
      decoration: BoxDecoration(
        color: elevated && !isClosing ? qy.surface : Colors.transparent,
        borderRadius: AppRadius.cardAll,
        border: Border.all(
          color: elevated && !isClosing ? qy.line : Colors.transparent,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [header, body],
      ),
    );
  }

  Widget _buildExpandedBody(
    BuildContext context,
    NativeWebSearchSnapshot snapshot, {
    required bool searching,
    required bool inWindow,
  }) {
    final qy = context.qy;
    final hasUrlTile =
        (snapshot.action == 'open_page' || snapshot.action == 'find_in_page') &&
        snapshot.url != null &&
        snapshot.url!.isNotEmpty;
    final hasPatternTile =
        snapshot.action == 'find_in_page' &&
        snapshot.pattern != null &&
        snapshot.pattern!.isNotEmpty;
    final hasSources = snapshot.sources.isNotEmpty;
    final hasSearchSummaryOnly =
        !searching &&
        !hasSources &&
        snapshot.action == 'search' &&
        snapshot.queries.isNotEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (snapshot.isFailed) ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: qy.errBg,
              borderRadius: AppRadius.innerAll,
              border: Border.all(color: qy.errBorder),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: QiaoyueIcon(
                    QiaoyueIcons.error,
                    size: 15,
                    color: qy.err,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    snapshot.error ?? '原生搜索失败',
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 18 / 12.5,
                      color: qy.err,
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (hasPatternTile ||
              hasUrlTile ||
              hasSources ||
              hasSearchSummaryOnly ||
              searching)
            const SizedBox(height: 8),
        ],
        if (hasPatternTile) ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: qy.code,
              borderRadius: AppRadius.tagAll,
            ),
            child: Text(
              '查找关键词：${snapshot.pattern!}',
              style: TextStyle(
                fontSize: 12.5,
                height: 18 / 12.5,
                color: qy.ink,
              ),
            ),
          ),
          if (hasUrlTile || hasSources || searching) const SizedBox(height: 6),
        ],
        if (hasUrlTile) ...[
          Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: () => openExternalWebLink(context, snapshot.url!),
              borderRadius: AppRadius.innerAll,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: qy.code,
                  borderRadius: AppRadius.innerAll,
                ),
                child: Row(
                  children: [
                    QiaoyueIcon(
                      QiaoyueIcons.webFetch,
                      size: 14,
                      color: qy.ink2,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        snapshot.url!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: QiaoyueTypography.mono(
                          fontSize: 12,
                          height: 17,
                          color: qy.ink,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    QiaoyueIcon(
                      QiaoyueIcons.externalOpen,
                      size: 13,
                      color: qy.ink2,
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (hasSources || searching) const SizedBox(height: 8),
        ],
        if (searching && !hasSources) ...[
          if (snapshot.queries.isNotEmpty) ...[
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final q in snapshot.queries)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: qy.code,
                      borderRadius: AppRadius.tagAll,
                    ),
                    child: Text(
                      q,
                      style: TextStyle(
                        fontSize: 12,
                        height: 17 / 12,
                        color: qy.ink,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
          ],
          const QiaoyueSkeletonBars(lines: 2),
        ] else if (hasSources)
          WebToolResultView(
            search: snapshot.toWebSearchResult(widget.retrievedAt),
            queries: snapshot.queries,
            maxBodyHeight: _effectiveMaxBodyHeight,
            scrollable: _allowInnerScroll,
            animateMaxHeight: inWindow,
          )
        else if (hasSearchSummaryOnly)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: qy.code,
              borderRadius: AppRadius.innerAll,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: QiaoyueIcon(
                    QiaoyueIcons.webSearch,
                    size: 14,
                    color: qy.ink2,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        snapshot.queries.join('；'),
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 18 / 12.5,
                          fontWeight: FontWeight.w500,
                          color: qy.ink,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '服务端已完成检索',
                        style: TextStyle(
                          fontSize: 12,
                          height: 17 / 12,
                          color: qy.ink2,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
