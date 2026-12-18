import 'package:flutter/material.dart';

import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/utils/external_web_link.dart';
import '../../core/widgets/app_expansion.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/provider_gateway.dart';
import 'web_tool_result_view.dart';

/// 巧月服务端原生搜索卡片（承载 Responses / Codex、Anthropic / DeepSeek、Gemini、
/// OpenRouter、Qwen、智谱、Perplexity 等协议级原生搜索过程与引用来源）。
class NativeWebSearchCard extends StatefulWidget {
  const NativeWebSearchCard({
    required this.snapshot,
    required this.retrievedAt,
    this.grouped = true,
    this.initiallyExpanded = false,
    this.maxBodyHeight,
    this.scrollable = true,
    super.key,
  });

  final NativeWebSearchSnapshot snapshot;
  final DateTime retrievedAt;
  final bool grouped;
  final bool initiallyExpanded;
  final double? maxBodyHeight;
  final bool scrollable;

  @override
  State<NativeWebSearchCard> createState() => _NativeWebSearchCardState();
}

class _NativeWebSearchCardState extends State<NativeWebSearchCard> {
  late bool _expanded = widget.initiallyExpanded;

  bool get _canExpand {
    final s = widget.snapshot;
    return s.sources.isNotEmpty ||
        s.queries.isNotEmpty ||
        (s.url != null && s.url!.isNotEmpty) ||
        (s.pattern != null && s.pattern!.isNotEmpty) ||
        (s.error != null && s.error!.isNotEmpty) ||
        s.isSearching;
  }

  QiaoyueIconData get _icon => switch (widget.snapshot.action) {
    'open_page' => QiaoyueIcons.webFetch,
    'find_in_page' => QiaoyueIcons.search,
    _ => QiaoyueIcons.webSearch,
  };

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final snapshot = widget.snapshot;
    final canExpand = _canExpand;
    final showCardChrome = _expanded || snapshot.isFailed;

    final iconColor = snapshot.isSearching
        ? qy.accent
        : snapshot.isFailed
        ? qy.err
        : qy.ink2;

    final summary = snapshot.summaryTarget;
    final statusWidget = snapshot.isSearching
        ? const QiaoyueShimmerText(
            '搜索中…',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
          )
        : snapshot.isFailed
        ? Text(
            '失败',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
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
            style: TextStyle(
              fontSize: 12,
              color: qy.ink2,
              fontFeatures: QiaoyueTypography.tabularFeatures,
            ),
          );

    return Container(
      decoration: showCardChrome
          ? BoxDecoration(
              color: qy.surface,
              borderRadius: AppRadius.innerAll,
              border: Border.all(
                color: snapshot.isFailed ? qy.errBorder : qy.line,
              ),
            )
          : null,
      clipBehavior: showCardChrome ? Clip.antiAlias : Clip.none,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            onTap: canExpand
                ? () => setState(() => _expanded = !_expanded)
                : null,
            borderRadius: AppRadius.innerAll,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 36),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: showCardChrome ? 10 : 2,
                  vertical: 6,
                ),
                child: Row(
                  children: [
                    QiaoyueIcon(_icon, size: 15, color: iconColor),
                    const SizedBox(width: 8),
                    Text(
                      snapshot.titleLabel,
                      style: TextStyle(
                        fontSize: 13.5,
                        height: 19 / 13.5,
                        fontWeight: FontWeight.w500,
                        color: qy.ink,
                      ),
                    ),
                    if (summary.isNotEmpty) ...[
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          summary,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 18 / 12.5,
                            color: qy.ink2,
                          ),
                        ),
                      ),
                    ] else
                      const Spacer(),
                    const SizedBox(width: 8),
                    statusWidget,
                    if (canExpand) ...[
                      const SizedBox(width: 4),
                      AppExpansionArrow(
                        expanded: _expanded,
                        color: qy.ink2,
                        size: 15,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          if (canExpand)
            AppExpansionBody(
              expanded: _expanded,
              builder: (context) => Padding(
                padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                child: _buildExpandedBody(context, snapshot),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildExpandedBody(
    BuildContext context,
    NativeWebSearchSnapshot snapshot,
  ) {
    final qy = context.qy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (snapshot.isFailed) ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: qy.errBg,
              borderRadius: AppRadius.tagAll,
              border: Border.all(color: qy.errBorder),
            ),
            child: Text(
              snapshot.error ?? '原生搜索失败',
              style: TextStyle(
                fontSize: 12.5,
                height: 18 / 12.5,
                color: qy.err,
              ),
            ),
          ),
          if (snapshot.queries.isNotEmpty ||
              snapshot.sources.isNotEmpty ||
              snapshot.url != null)
            const SizedBox(height: 8),
        ],
        if (snapshot.action == 'find_in_page' &&
            snapshot.pattern != null &&
            snapshot.pattern!.isNotEmpty) ...[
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
          if (snapshot.url != null) const SizedBox(height: 6),
        ],
        if ((snapshot.action == 'open_page' ||
                snapshot.action == 'find_in_page') &&
            snapshot.url != null &&
            snapshot.url!.isNotEmpty) ...[
          InkWell(
            onTap: () => openExternalWebLink(context, snapshot.url!),
            borderRadius: AppRadius.tagAll,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: qy.code,
                borderRadius: AppRadius.tagAll,
              ),
              child: Row(
                children: [
                  QiaoyueIcon(QiaoyueIcons.webFetch, size: 14, color: qy.ink2),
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
          if (snapshot.sources.isNotEmpty) const SizedBox(height: 8),
        ],
        if (snapshot.isSearching && snapshot.sources.isEmpty) ...[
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
        ] else if (snapshot.action == 'search' || snapshot.sources.isNotEmpty)
          WebToolResultView(
            search: snapshot.toWebSearchResult(widget.retrievedAt),
            queries: snapshot.queries,
            maxBodyHeight: widget.maxBodyHeight,
            scrollable: widget.scrollable,
          ),
      ],
    );
  }
}
