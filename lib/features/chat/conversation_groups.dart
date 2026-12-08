import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../data/models/conversation.dart';

part 'conversation_groups.g.dart';

/// 侧栏会话分组数据：包含稳定的折叠标识 [id]、分组标题 [label] 与组内会话列表。
class ConversationGroup {
  const ConversationGroup({
    required this.id,
    required this.label,
    required this.items,
  });

  final String id;
  final String label;
  final List<Conversation> items;
}

/// 将会话按置顶与细化时间区间分组，空分组自动省略。
///
/// 输入：已按时间倒序排列的会话列表 [items] 与可选基准时间 [now]。
/// 输出：按「置顶 → 今天 → 昨天 → 最近 7 天 → 最近 30 天 → 更早各月份（倒序）」排列的非空分组列表。
/// 副作用：无纯函数副作用，全部日期边界按本地自然日零点计算以规避夏令时偏移。
List<ConversationGroup> groupConversations(
  List<Conversation> items, {
  DateTime? now,
}) {
  if (items.isEmpty) return const [];

  final localNow = (now ?? DateTime.now()).toLocal();
  final todayStart = DateTime(localNow.year, localNow.month, localNow.day);
  final yesterdayStart = DateTime(
    localNow.year,
    localNow.month,
    localNow.day - 1,
  );
  final last7DaysStart = DateTime(
    localNow.year,
    localNow.month,
    localNow.day - 7,
  );
  final last30DaysStart = DateTime(
    localNow.year,
    localNow.month,
    localNow.day - 30,
  );

  final pinned = <Conversation>[];
  final today = <Conversation>[];
  final yesterday = <Conversation>[];
  final last7Days = <Conversation>[];
  final last30Days = <Conversation>[];
  final byMonth = <(int year, int month), List<Conversation>>{};

  for (final item in items) {
    if (item.pinned) {
      pinned.add(item);
      continue;
    }
    final updated = item.updatedAt.toLocal();
    if (!updated.isBefore(todayStart)) {
      today.add(item);
    } else if (!updated.isBefore(yesterdayStart)) {
      yesterday.add(item);
    } else if (!updated.isBefore(last7DaysStart)) {
      last7Days.add(item);
    } else if (!updated.isBefore(last30DaysStart)) {
      last30Days.add(item);
    } else {
      byMonth
          .putIfAbsent((updated.year, updated.month), () => <Conversation>[])
          .add(item);
    }
  }

  final groups = <ConversationGroup>[
    if (pinned.isNotEmpty)
      ConversationGroup(id: 'pinned', label: '置顶', items: pinned),
    if (today.isNotEmpty)
      ConversationGroup(id: 'today', label: '今天', items: today),
    if (yesterday.isNotEmpty)
      ConversationGroup(id: 'yesterday', label: '昨天', items: yesterday),
    if (last7Days.isNotEmpty)
      ConversationGroup(id: 'last7Days', label: '最近 7 天', items: last7Days),
    if (last30Days.isNotEmpty)
      ConversationGroup(id: 'last30Days', label: '最近 30 天', items: last30Days),
  ];

  if (byMonth.isNotEmpty) {
    final sortedKeys = byMonth.keys.toList()
      ..sort((a, b) {
        final yearCmp = b.$1.compareTo(a.$1);
        return yearCmp != 0 ? yearCmp : b.$2.compareTo(a.$2);
      });
    for (final key in sortedKeys) {
      final (year, month) = key;
      final paddedMonth = month.toString().padLeft(2, '0');
      final label = year == localNow.year ? '$month月' : '$year年$month月';
      groups.add(
        ConversationGroup(
          id: 'month-$year-$paddedMonth',
          label: label,
          items: byMonth[key]!,
        ),
      );
    }
  }

  return groups;
}

/// 侧栏会话分组折叠状态控制器。
///
/// 保持于应用内存生命周期内，关闭再重开侧栏或切换「聊天 / 项目」标签时保留用户已折叠的分组。
@Riverpod(keepAlive: true)
class SidebarCollapsedGroupsController
    extends _$SidebarCollapsedGroupsController {
  @override
  Set<String> build() => const <String>{};

  void toggle(String groupId) {
    final next = Set<String>.of(state);
    if (!next.remove(groupId)) {
      next.add(groupId);
    }
    state = Set<String>.unmodifiable(next);
  }

  void setCollapsed(String groupId, {required bool collapsed}) {
    final alreadyCollapsed = state.contains(groupId);
    if (alreadyCollapsed == collapsed) return;
    final next = Set<String>.of(state);
    if (collapsed) {
      next.add(groupId);
    } else {
      next.remove(groupId);
    }
    state = Set<String>.unmodifiable(next);
  }
}
