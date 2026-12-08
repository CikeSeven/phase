import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/highlighted_query_text.dart';
import '../../data/models/chat_message.dart';
import '../../data/models/conversation_search_result.dart';

/// 巧月会话全文搜索结果行：展示高亮标题、可选项目标牌、极简时间及正文命中片段。
///
/// 输入：单条 [ConversationSearchHit]、搜索词 [query]、选中状态及点击回调。
/// 输出：合规触区（≥ 44dp）的浅/深色自适应搜索结果行；副作用：无。
class ConversationSearchResultTile extends StatelessWidget {
  const ConversationSearchResultTile({
    required this.hit,
    required this.query,
    required this.selected,
    required this.onTap,
    this.showProjectBadge = true,
    this.trailingAction,
    this.onLongPress,
    super.key,
  });

  final ConversationSearchHit hit;
  final String query;
  final bool selected;
  final bool showProjectBadge;
  final VoidCallback onTap;
  final Widget? trailingAction;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final conv = hit.conversation;
    final hasSnippet = hit.hasMessageMatch;
    final rolePrefix = switch (hit.matchedMessageRole) {
      ChatRole.user => '你：',
      ChatRole.assistant => '相月：',
      _ => '',
    };

    return Material(
      color: selected ? qy.sel : Colors.transparent,
      borderRadius: AppRadius.innerAll,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: ValueKey('conversation-search-hit-${conv.id}'),
        onTap: onTap,
        onLongPress: onLongPress,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              10,
              hasSnippet ? 8 : (trailingAction != null ? 2 : 10),
              trailingAction != null ? 2 : 10,
              hasSnippet ? 8 : (trailingAction != null ? 2 : 10),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    if (selected) ...[
                      ExcludeSemantics(
                        child: Container(
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(
                            color: qy.accent,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                    ] else if (conv.pinned) ...[
                      Icon(LucideIcons.pin, size: 12, color: qy.ink2),
                      const SizedBox(width: 5),
                    ],
                    Expanded(
                      child: HighlightedQueryText(
                        text: conv.title,
                        query: query,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          height: 20 / 14,
                          fontWeight: FontWeight.w500,
                          color: qy.ink,
                        ),
                      ),
                    ),
                    if (showProjectBadge && hit.projectName != null) ...[
                      const SizedBox(width: 6),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 80),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: qy.tag,
                            borderRadius: AppRadius.tagAll,
                          ),
                          child: Text(
                            hit.projectName!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10.5,
                              height: 14 / 10.5,
                              fontWeight: FontWeight.w500,
                              color: qy.ink3,
                            ),
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(width: 6),
                    Text(
                      _compactTime(hit.matchedAt),
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 16 / 11.5,
                        color: qy.ink2,
                        fontFeatures: QiaoyueTypography.tabularFeatures,
                      ),
                    ),
                    ?trailingAction,
                  ],
                ),
                if (hasSnippet) ...[
                  const SizedBox(height: 4),
                  Padding(
                    padding: EdgeInsets.only(
                      right: trailingAction != null ? 8 : 0,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (rolePrefix.isNotEmpty)
                              Text(
                                rolePrefix,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  height: 18 / 12.5,
                                  fontWeight: FontWeight.w500,
                                  color: qy.ink3,
                                ),
                              ),
                            Expanded(
                              child: HighlightedQueryText(
                                text: hit.snippet!,
                                query: query,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  height: 18 / 12.5,
                                  color: qy.ink2,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (hit.matchCount > 1) ...[
                          const SizedBox(height: 3),
                          Text(
                            '${hit.matchCount} 条消息命中',
                            style: QiaoyueTypography.mono(
                              fontSize: 10.5,
                              height: 14,
                              color: qy.ink3,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  static String _compactTime(DateTime time) {
    final local = time.toLocal();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final date = DateTime(local.year, local.month, local.day);
    final diffDays = today.difference(date).inDays;
    if (diffDays == 0) {
      final hh = local.hour.toString().padLeft(2, '0');
      final mm = local.minute.toString().padLeft(2, '0');
      return '$hh:$mm';
    }
    if (diffDays == 1) return '昨天';
    if (local.year == now.year) return '${local.month}/${local.day}';
    return '${local.year}/${local.month}/${local.day}';
  }
}
