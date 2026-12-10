import 'package:flutter/material.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/utils/external_web_link.dart';
import '../../core/widgets/nested_scroll_handoff.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/web_search_result.dart';
import '../../core/widgets/icons/icons.dart';

/// 巧月网页搜索与网页抓取工具面板（严格对照 Tools-Web 规格）。
class WebToolResultView extends StatelessWidget {
  const WebToolResultView({
    this.search,
    this.fetch,
    this.queries = const [],
    this.maxBodyHeight,
    this.scrollable = true,
    this.animateMaxHeight = false,
    super.key,
  });

  final WebSearchResult? search;
  final WebFetchResult? fetch;
  final List<String> queries;

  /// 滚动窗口下发的内层正文区限高；为 null 时沿用独立面板默认限高。
  final double? maxBodyHeight;
  final bool scrollable;
  final bool animateMaxHeight;

  Widget _wrapScrollBody(
    BuildContext context, {
    required double defaultMaxHeight,
    required Widget child,
    EdgeInsetsGeometry? padding,
  }) {
    final limit = maxBodyHeight ?? defaultMaxHeight;
    final area = NestedScrollArea(
      padding: padding,
      scrollable: scrollable,
      child: child,
    );
    final reduced = AppMotion.reduce(context);
    if (animateMaxHeight && !reduced) {
      return TweenAnimationBuilder<double>(
        tween: Tween<double>(end: limit),
        duration: AppMotion.clampResize,
        curve: AppMotion.rollingCurve,
        child: area,
        builder: (context, value, inner) => ConstrainedBox(
          constraints: BoxConstraints(maxHeight: value),
          child: inner,
        ),
      );
    }
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: limit),
      child: area,
    );
  }

  String _time(DateTime value) {
    final time = value.toLocal();
    String two(int number) => '$number'.padLeft(2, '0');
    return '${time.year}-${two(time.month)}-${two(time.day)} ${two(time.hour)}:${two(time.minute)}';
  }

  static String _hostOf(String url) {
    final host = Uri.tryParse(url)?.host ?? '';
    return host.replaceFirst(RegExp(r'^www\.'), '');
  }

  static String _initialOf(String url, String? title) {
    final host = _hostOf(url);
    if (host.isNotEmpty) return host.substring(0, 1).toUpperCase();
    if (title != null && title.trim().isNotEmpty) {
      return title.trim().substring(0, 1).toUpperCase();
    }
    return 'W';
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final result = search;
    final page = fetch;
    final effectiveQueries = queries.isNotEmpty
        ? queries
        : (result?.queries ?? const <String>[]);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (result != null) ...[
          Container(
            constraints: const BoxConstraints(minHeight: 34),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: qy.code,
              borderRadius: AppRadius.tagAll,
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
                      if (effectiveQueries.isNotEmpty) ...[
                        Text(
                          effectiveQueries.join('；'),
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 18 / 12.5,
                            fontWeight: FontWeight.w500,
                            color: qy.ink,
                          ),
                        ),
                        const SizedBox(height: 2),
                      ],
                      Text(
                        '${result.sources.length} 个来源 · ${_time(result.retrievedAt)}',
                        style: TextStyle(
                          fontSize: 12,
                          height: 18 / 12,
                          color: qy.ink2,
                          fontFeatures: QiaoyueTypography.tabularFeatures,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          _wrapScrollBody(
            context,
            defaultMaxHeight: 280,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (result.sources.isEmpty && result.answers.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: AppSpacing.m),
                    child: Text(
                      '没有找到匹配来源',
                      style: TextStyle(fontSize: 13, color: qy.ink2),
                    ),
                  ),
                if (result.sources.isEmpty && result.answers.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: AppSpacing.m),
                    child: Text(
                      '未返回可核实的来源',
                      style: TextStyle(fontSize: 13, color: qy.ink2),
                    ),
                  ),
                for (final (index, source) in result.sources.indexed) ...[
                  if (index > 0) const QiaoyueDashedDivider(),
                  InkWell(
                    onTap: () => openExternalWebLink(context, source.url),
                    borderRadius: AppRadius.tagAll,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Container(
                                width: 22,
                                height: 22,
                                decoration: BoxDecoration(
                                  color: qy.track,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                alignment: Alignment.center,
                                child: Text(
                                  _initialOf(source.url, source.title),
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: qy.ink,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  source.title?.isNotEmpty == true
                                      ? source.title!
                                      : _hostOf(source.url),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 14,
                                    height: 20 / 14,
                                    fontWeight: FontWeight.w600,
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
                          const SizedBox(height: 3),
                          Padding(
                            padding: const EdgeInsets.only(left: 30),
                            child: Text(
                              [
                                _hostOf(source.url).isNotEmpty
                                    ? _hostOf(source.url)
                                    : source.url,
                                if (source.publishedAt?.isNotEmpty == true)
                                  source.publishedAt!,
                              ].join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                height: 17 / 12,
                                color: qy.ink2,
                              ),
                            ),
                          ),
                          if (source.snippet?.isNotEmpty == true) ...[
                            const SizedBox(height: 4),
                            Padding(
                              padding: const EdgeInsets.only(left: 30),
                              child: Text(
                                source.snippet!,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  height: 19 / 13,
                                  color: qy.ink3,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
                for (final answer in result.answers) ...[
                  const QiaoyueDashedDivider(),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          answer.query,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: qy.ink,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          answer.text,
                          style: TextStyle(
                            fontSize: 13,
                            height: 20 / 13,
                            color: qy.ink3,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                if (result.truncated)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      '结果已截断',
                      style: TextStyle(fontSize: 12, color: qy.ink2),
                    ),
                  ),
              ],
            ),
          ),
        ],
        if (page != null) ...[
          Container(
            decoration: BoxDecoration(
              color: qy.surface,
              borderRadius: AppRadius.innerAll,
              border: Border.all(color: qy.line),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                InkWell(
                  onTap: () => openExternalWebLink(context, page.url),
                  child: Container(
                    color: qy.code,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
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
                            page.url,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: QiaoyueTypography.mono(
                              fontSize: 12,
                              height: 18,
                              color: qy.ink2,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        QiaoyueIcon(
                          QiaoyueIcons.externalOpen,
                          size: 14,
                          color: qy.ink2,
                        ),
                      ],
                    ),
                  ),
                ),
                _wrapScrollBody(
                  context,
                  defaultMaxHeight: 240,
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        page.title?.isNotEmpty == true ? page.title! : page.url,
                        style: QiaoyueTypography.serif(
                          fontSize: 16,
                          height: 24,
                          fontWeight: FontWeight.w600,
                          color: qy.ink,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'HTTP ${page.statusCode} · ${_time(page.retrievedAt)}',
                        style: TextStyle(
                          fontSize: 12,
                          height: 18 / 12,
                          color: qy.ink2,
                          fontFeatures: QiaoyueTypography.tabularFeatures,
                        ),
                      ),
                      const SizedBox(height: 10),
                      SelectionArea(
                        child: Text(
                          page.content.isEmpty ? '（空正文）' : page.content,
                          style: TextStyle(
                            fontSize: 13,
                            height: 20 / 13,
                            color: qy.ink3,
                          ),
                        ),
                      ),
                      if (page.truncated) ...[
                        const SizedBox(height: 8),
                        Text(
                          '网页正文已截断',
                          style: TextStyle(fontSize: 12, color: qy.ink2),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
