import 'dart:math' as math;

import '../models/memory_entry.dart';

/// 个人摘要在只读解析阶段的来源类别（供上下文装配与调试面板区分已保存版本与本地回退）。
enum MemorySummaryOrigin {
  /// 完整命中当前作用域已保存且来源版本全部有效的摘要。
  savedValid('已保存版本'),

  /// 保留已保存摘要中来源未变的要点，仅对新增或变更的受影响条目做本地增量补齐。
  localIncrementalFallback('本地增量回退'),

  /// 尚无可用已保存要点，完全基于当前已提交事实源按稳定优先级本地生成。
  localDeterministicFallback('本地回退');

  const MemorySummaryOrigin(this.label);

  final String label;

  bool get isLocalFallback => this != savedValid;
}

/// 纯只读解析产出的有效个人摘要视图（不触发模型调用、不写库）。
class ResolvedMemorySummary {
  const ResolvedMemorySummary({
    required this.scopeType,
    required this.origin,
    required this.content,
    required this.items,
    required this.sourceEntryIds,
    required this.sourceRevisions,
    this.ownerId,
    this.summaryId,
    this.summaryVersion,
    this.sourceModel,
    this.reusedItemCount = 0,
    this.patchedItemCount = 0,
  });

  final MemoryScopeType scopeType;
  final String? ownerId;
  final MemorySummaryOrigin origin;
  final String content;
  final List<MemorySummaryItem> items;
  final List<String> sourceEntryIds;
  final Map<String, int> sourceRevisions;
  final String? summaryId;
  final int? summaryVersion;
  final String? sourceModel;
  final int reusedItemCount;
  final int patchedItemCount;

  String get versionToken {
    final revParts = [
      for (final id in sourceEntryIds) '$id@v${sourceRevisions[id] ?? 0}',
    ];
    final revSuffix = revParts.join(',');
    if (origin == MemorySummaryOrigin.savedValid &&
        summaryId != null &&
        summaryVersion != null) {
      return 's:$summaryId:v$summaryVersion';
    }
    if (summaryId != null && summaryVersion != null) {
      return 's:$summaryId:v$summaryVersion+local(${reusedItemCount}r/${patchedItemCount}p:$revSuffix)';
    }
    return 'local:${scopeType.name}:${ownerId ?? 'global'}:$revSuffix';
  }
}

/// 设置页「关于你」与聊天上下文装配共用的纯本地个人摘要解析器。
///
/// 职责边界：
/// - 输入：调用方已按各自权限过滤的已提交有效 [MemoryEntry] 列表，以及当前作用域已存储的 [MemorySummary]；
/// - 输出：带来源 ID、修订版本、适用条件与来源标注（已保存 vs 本地回退）的 [ResolvedMemorySummary]；
/// - 副作用：无（纯内存只读计算，绝不在预览、展示或装配读路径写库，不等待模型）。
abstract final class MemorySummaryResolver {
  static const int defaultMaxItems = 24;
  static const int defaultMaxCharacters = 3600;

  /// 解析当前作用域的有效个人摘要；若 [activeEntries] 为空返回 null。
  static ResolvedMemorySummary? resolve({
    required MemoryScopeType scopeType,
    required List<MemoryEntry> activeEntries,
    String? ownerId,
    MemorySummary? storedSummary,
    bool Function(MemoryEntry entry)? fallbackEntryFilter,
    int maxItems = defaultMaxItems,
    int maxCharacters = defaultMaxCharacters,
  }) {
    if (activeEntries.isEmpty || maxItems <= 0 || maxCharacters <= 0) {
      return null;
    }

    final normalizedOwner = scopeType == MemoryScopeType.global
        ? null
        : ownerId?.trim();
    final entryById = {for (final entry in activeEntries) entry.id: entry};

    // 1. 已保存摘要仍完整有效且无未覆盖变更时直接复用已保存版本。
    if (storedSummary != null && storedSummary.valid) {
      if (storedSummary.structuredItems.isNotEmpty) {
        final allValid = storedSummary.structuredItems.every(
          (item) => isSummaryItemValid(item, entryById),
        );
        if (allValid) {
          final items = List<MemorySummaryItem>.unmodifiable(
            storedSummary.structuredItems,
          );
          final sourceIds = _collectOrderedSourceIds(items);
          final sourceRevs = {
            for (final id in sourceIds)
              if (entryById[id] != null) id: entryById[id]!.revision,
          };
          final rendered = renderItems(items, maxCharacters: maxCharacters);
          if (rendered.isNotEmpty) {
            return ResolvedMemorySummary(
              scopeType: scopeType,
              ownerId: normalizedOwner,
              origin: MemorySummaryOrigin.savedValid,
              content: rendered,
              items: items,
              sourceEntryIds: sourceIds,
              sourceRevisions: sourceRevs,
              summaryId: storedSummary.id,
              summaryVersion: storedSummary.version,
              sourceModel: storedSummary.sourceModel,
              reusedItemCount: items.length,
              patchedItemCount: 0,
            );
          }
        }
      } else if (storedSummary.content.trim().isNotEmpty &&
          storedSummary.sourceEntryIds.isNotEmpty &&
          _areLegacySourcesValid(storedSummary, entryById)) {
        final sourceIds = List<String>.unmodifiable(
          storedSummary.sourceEntryIds,
        );
        final sourceRevs = {
          for (final id in sourceIds)
            if (entryById[id] != null) id: entryById[id]!.revision,
        };
        return ResolvedMemorySummary(
          scopeType: scopeType,
          ownerId: normalizedOwner,
          origin: MemorySummaryOrigin.savedValid,
          content: storedSummary.content.trim(),
          items: const [],
          sourceEntryIds: sourceIds,
          sourceRevisions: sourceRevs,
          summaryId: storedSummary.id,
          summaryVersion: storedSummary.version,
          sourceModel: storedSummary.sourceModel,
          reusedItemCount: 1,
          patchedItemCount: 0,
        );
      }
    }

    // 2. 摘要缺失、过期或部分来源变动：保留仍有效的已保存要点，仅对受影响/未覆盖条目做本地增量补齐。
    final candidateItems = <MemorySummaryItem>[];
    final reusedItemIds = <String>{};
    final coveredEntryIds = <String>{};

    void addItem(MemorySummaryItem item, {required bool reused}) {
      if (item.sourceEntryIds.isEmpty) return;
      if (item.sourceEntryIds.every(coveredEntryIds.contains)) return;
      candidateItems.add(item);
      if (reused) reusedItemIds.add(item.id);
      coveredEntryIds.addAll(item.sourceEntryIds);
    }

    final validStoredItems = <MemorySummaryItem>[
      if (storedSummary != null)
        for (final item in storedSummary.structuredItems)
          if (isSummaryItemValid(item, entryById)) item,
    ];

    // 优先保证所有锁定条目完整保留原文；若旧摘要已有合法单源锁定要点则直接复用。
    for (final entry in activeEntries) {
      if (!entry.locked) continue;
      final matched = validStoredItems
          .where(
            (item) =>
                item.sourceEntryIds.length == 1 &&
                item.sourceEntryIds.first == entry.id,
          )
          .firstOrNull;
      if (matched != null) {
        addItem(matched, reused: true);
      } else {
        addItem(buildDeterministicItem(entry), reused: false);
      }
    }

    // 保留其余来源与版本未变的既有要点，避免无关写入拖累仍有效的结构化归纳。
    for (final item in validStoredItems) {
      if (item.sourceEntryIds.any(coveredEntryIds.contains)) continue;
      addItem(item, reused: true);
    }

    // 仅对受影响或尚未被覆盖的有效条目做 O(N) 分桶筛选，避免大记忆库（10,000+）触发全量 O(N log N) 正则排序。
    final targetUncoveredPool = math.max(maxItems * 2, 32);
    final rankBuckets = List<List<MemoryEntry>>.generate(6, (_) => []);
    for (final entry in activeEntries) {
      if (coveredEntryIds.contains(entry.id)) continue;
      if (fallbackEntryFilter != null && !fallbackEntryFilter(entry)) continue;
      rankBuckets[entryPriorityRank(entry)].add(entry);
    }
    var takenUncovered = 0;
    for (final bucket in rankBuckets) {
      if (bucket.isEmpty) continue;
      if (takenUncovered >= targetUncoveredPool) break;
      bucket.sort(_compareWithinSameRank);
      for (final entry in bucket) {
        addItem(buildDeterministicItem(entry), reused: false);
        takenUncovered++;
        if (takenUncovered >= targetUncoveredPool) break;
      }
    }

    candidateItems.sort((a, b) => compareSummaryItems(a, b, entryById));

    final selectedItems = <MemorySummaryItem>[];
    final buffer = StringBuffer();
    for (final item in candidateItems) {
      if (selectedItems.length >= maxItems) break;
      final line = formatItemLine(item);
      if (buffer.length + line.length + 1 > maxCharacters &&
          selectedItems.isNotEmpty) {
        continue;
      }
      if (buffer.isNotEmpty) buffer.writeln();
      buffer.write(line);
      selectedItems.add(item);
    }
    if (selectedItems.isEmpty) return null;

    var reusedCount = 0;
    var patchedCount = 0;
    for (final item in selectedItems) {
      if (reusedItemIds.contains(item.id)) {
        reusedCount++;
      } else {
        patchedCount++;
      }
    }
    final origin = reusedCount > 0
        ? MemorySummaryOrigin.localIncrementalFallback
        : MemorySummaryOrigin.localDeterministicFallback;
    final sourceIds = _collectOrderedSourceIds(selectedItems);
    final sourceRevs = {
      for (final id in sourceIds)
        if (entryById[id] != null) id: entryById[id]!.revision,
    };

    return ResolvedMemorySummary(
      scopeType: scopeType,
      ownerId: normalizedOwner,
      origin: origin,
      content: buffer.toString().trim(),
      items: List<MemorySummaryItem>.unmodifiable(selectedItems),
      sourceEntryIds: sourceIds,
      sourceRevisions: sourceRevs,
      summaryId: storedSummary?.id,
      summaryVersion: storedSummary?.version,
      sourceModel: reusedCount > 0
          ? storedSummary?.sourceModel
          : 'local-deterministic',
      reusedItemCount: reusedCount,
      patchedItemCount: patchedCount,
    );
  }

  /// 校验单条已保存摘要要点的所有来源条目均有效、启用且修订版本一致。
  static bool isSummaryItemValid(
    MemorySummaryItem item,
    Map<String, MemoryEntry> activeById,
  ) {
    final text = item.text.trim();
    if (text.isEmpty || item.sourceEntryIds.isEmpty) return false;
    for (final id in item.sourceEntryIds) {
      final entry = activeById[id];
      if (entry == null || !entry.enabled) return false;
      final expectedRev = item.sourceRevisions[id];
      if (expectedRev != null && entry.revision != expectedRev) return false;
    }
    return true;
  }

  /// 为单条事实源生成本地确定性结构化摘要要点，保留主题、适用条件、来源 ID 与版本。
  static MemorySummaryItem buildDeterministicItem(MemoryEntry entry) {
    final cleanText = entry.content.replaceAll(RegExp(r'\s+'), ' ').trim();
    return MemorySummaryItem(
      id: entry.id,
      topic: resolveEntryTopic(entry),
      text: cleanText,
      condition: extractMemoryCondition(cleanText),
      sourceEntryIds: [entry.id],
      sourceRevisions: {entry.id: entry.revision},
    );
  }

  /// 统一渲染结构化摘要要点行（携带主题与适用条件）。
  static String formatItemLine(MemorySummaryItem item) {
    final topic = item.topic.trim().isEmpty ? '其他' : item.topic.trim();
    final cond = item.condition?.trim();
    final text = item.text.replaceAll(RegExp(r'\s+'), ' ').trim();
    final label = (cond != null && cond.isNotEmpty) ? '$topic·$cond' : topic;
    return '- [$label] $text';
  }

  /// 在字符预算内将结构化要点渲染为多行摘要正文。
  static String renderItems(
    List<MemorySummaryItem> items, {
    int maxCharacters = defaultMaxCharacters,
  }) {
    final buffer = StringBuffer();
    for (final item in items) {
      final line = formatItemLine(item);
      if (buffer.length + line.length + 1 > maxCharacters &&
          buffer.isNotEmpty) {
        continue;
      }
      if (buffer.isNotEmpty) buffer.writeln();
      buffer.write(line);
    }
    return buffer.toString().trim();
  }

  static String resolveEntryTopic(MemoryEntry entry) {
    final trimmed = entry.topic.trim();
    if (trimmed.isNotEmpty) return trimmed;
    return switch (entry.legacyProfileField) {
      'nickname' => '称呼',
      'occupation' => '职业',
      'location' => '所在地',
      'timezone' => '常用时区',
      'aboutUser' => '关于你',
      'notes' => '补充资料',
      _ => switch (entry.category) {
        MemoryCategory.preference => '偏好习惯',
        MemoryCategory.fact => '核心事实',
        MemoryCategory.project => '项目知识',
        MemoryCategory.experience => '共同经历',
        MemoryCategory.assistantKnowledge => '助手专属',
        MemoryCategory.other => '其他',
      },
    };
  }

  static int entryPriorityRank(MemoryEntry entry) {
    if (entry.locked) return 0;
    final normalizedTopic = _normalizeTopicKey(resolveEntryTopic(entry));
    if (entry.legacyProfileField != null ||
        entry.pinned ||
        entry.category == MemoryCategory.preference ||
        _stablePreferenceTopics.contains(normalizedTopic)) {
      return entry.isUserConfirmed || entry.pinned ? 1 : 2;
    }
    if (entry.isUserConfirmed && entry.category == MemoryCategory.fact) {
      return 2;
    }
    if (entry.isUserConfirmed) return 3;
    if (entry.category == MemoryCategory.fact ||
        entry.category == MemoryCategory.project ||
        entry.category == MemoryCategory.assistantKnowledge) {
      return 4;
    }
    return 5;
  }

  static int compareEntryPriority(MemoryEntry a, MemoryEntry b) {
    final rankDiff = entryPriorityRank(a).compareTo(entryPriorityRank(b));
    if (rankDiff != 0) return rankDiff;
    if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
    if (a.isUserConfirmed != b.isUserConfirmed) {
      return a.isUserConfirmed ? -1 : 1;
    }
    return b.updatedAt.compareTo(a.updatedAt);
  }

  static int compareSummaryItems(
    MemorySummaryItem a,
    MemorySummaryItem b,
    Map<String, MemoryEntry> entryById,
  ) {
    final rankDiff = _summaryItemPriorityRank(
      a,
      entryById,
    ).compareTo(_summaryItemPriorityRank(b, entryById));
    if (rankDiff != 0) return rankDiff;
    final aPinned = a.sourceEntryIds.any((id) => entryById[id]?.pinned == true);
    final bPinned = b.sourceEntryIds.any((id) => entryById[id]?.pinned == true);
    if (aPinned != bPinned) return aPinned ? -1 : 1;
    return _latestSourceUpdatedAt(
      b,
      entryById,
    ).compareTo(_latestSourceUpdatedAt(a, entryById));
  }

  /// 提取规范化适用条件（如「架构评审」「写代码」）；平时/默认语境返回 null。
  static String? extractMemoryCondition(
    String rawContent, {
    String? explicitCondition,
  }) {
    final explicit = explicitCondition?.trim();
    if (explicit != null && explicit.isNotEmpty) {
      final normExplicit = _normalizeConditionKey(explicit);
      if (normExplicit != null) return normExplicit;
    }

    final content = stripInjectedMemoryLinePrefix(rawContent);
    if (content.isEmpty) return null;

    for (final pattern in _conditionPatterns) {
      final match = pattern.firstMatch(content);
      if (match != null) {
        final key = _normalizeConditionKey(match.group(1) ?? '');
        if (key != null) return key;
      }
    }
    return null;
  }

  /// 剥离主动注入行首元数据前缀（如 `- [全局·长期事实·#m12·v2] `）。
  static String stripInjectedMemoryLinePrefix(String raw) {
    final trimmed = raw.trim();
    final match = _injectedLinePrefixPattern.firstMatch(trimmed);
    if (match != null) {
      return trimmed.substring(match.end).trim();
    }
    return trimmed;
  }

  static bool _areLegacySourcesValid(
    MemorySummary summary,
    Map<String, MemoryEntry> entryById,
  ) {
    for (final id in summary.sourceEntryIds) {
      final entry = entryById[id];
      if (entry == null || !entry.enabled) return false;
      final expectedRev = summary.sourceRevisions[id];
      if (expectedRev != null && entry.revision != expectedRev) return false;
    }
    return true;
  }

  static List<String> _collectOrderedSourceIds(List<MemorySummaryItem> items) {
    final seen = <String>{};
    final result = <String>[];
    for (final item in items) {
      for (final id in item.sourceEntryIds) {
        if (seen.add(id)) result.add(id);
      }
    }
    return List<String>.unmodifiable(result);
  }

  static int _summaryItemPriorityRank(
    MemorySummaryItem item,
    Map<String, MemoryEntry> entryById,
  ) {
    var best = 5;
    for (final id in item.sourceEntryIds) {
      final entry = entryById[id];
      if (entry == null) continue;
      final rank = entryPriorityRank(entry);
      if (rank < best) best = rank;
    }
    return best;
  }

  static DateTime _latestSourceUpdatedAt(
    MemorySummaryItem item,
    Map<String, MemoryEntry> entryById,
  ) {
    DateTime? latest;
    for (final id in item.sourceEntryIds) {
      final entry = entryById[id];
      if (entry == null) continue;
      if (latest == null || entry.updatedAt.isAfter(latest)) {
        latest = entry.updatedAt;
      }
    }
    return latest ?? DateTime.fromMillisecondsSinceEpoch(0);
  }
}

const _stablePreferenceTopics = <String>{
  '称呼',
  '昵称',
  '姓名',
  '名字',
  '职业',
  '身份',
  '所在地',
  '城市',
  '地区',
  '常用时区',
  '时区',
  'nickname',
  'name',
  'occupation',
  'location',
  'timezone',
  '关于你',
  '关于我',
  '偏好',
  '偏好习惯',
  '回复偏好',
  '交流风格',
  '语言偏好',
  '核心事实',
  'aboutuser',
  'preference',
};

int _compareWithinSameRank(MemoryEntry a, MemoryEntry b) {
  if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
  if (a.isUserConfirmed != b.isUserConfirmed) {
    return a.isUserConfirmed ? -1 : 1;
  }
  return b.updatedAt.compareTo(a.updatedAt);
}

String _normalizeTopicKey(String raw) {
  final trimmed = raw.trim().toLowerCase();
  if (!trimmed.contains(' ') && !trimmed.contains('\t')) return trimmed;
  return trimmed.replaceAll(' ', '').replaceAll('\t', '');
}

String? _normalizeConditionKey(String raw) {
  var cleaned = raw
      .trim()
      .toLowerCase()
      .replaceAll(_conditionPunctAndSpacePattern, '')
      .replaceAll(RegExp(r'^(?:在|当|做|写|进行|处理|针对|对于|关于)'), '');
  if (cleaned.isEmpty) return null;
  if (_defaultConditionKeywords.contains(cleaned)) return null;
  if (cleaned.length > 24) {
    cleaned = String.fromCharCodes(cleaned.runes.take(24));
  }
  return cleaned;
}

final _conditionPunctAndSpacePattern = RegExp(
  r'[\s\u3000.,!?。，！？、；;：:~～…\-"'
  "'"
  r'()（）【】\[\]「」『』]+',
);

final _injectedLinePrefixPattern = RegExp(r'^-\s*\[[^\]]+\]\s*');

final _conditionPatterns = <RegExp>[
  RegExp(r'在([\u4e00-\u9fffA-Za-z0-9_-]{1,16}(?:项目|仓库|模块|环境|系统|团队)?)中'),
  RegExp(
    r'(?:在|当|做|写|进行|处理)?([\u4e00-\u9fffA-Za-z0-9_-]{2,14})(?:时|的时候|期间|场景下?|阶段|模式下?)',
  ),
  RegExp(r'^(?:针对|对于)([\u4e00-\u9fffA-Za-z0-9_-]{2,12})'),
  RegExp(
    r'\b(?:when|during|while|for|in)\s+([a-z0-9][a-z0-9_-]{1,20}(?:\s+[a-z0-9_-]{1,14})?)',
    caseSensitive: false,
  ),
  RegExp(
    r'(架构评审|代码审查|代码评审|需求评审|技术方案|方案评审|写代码|编码|调试|排障|线上故障|紧急情况|紧急|写文档|写报告|周报|日报|汇报|开会|会议|面试|翻译|头脑风暴|code review|architecture review|debugging|coding|writing docs|incident|urgent)',
    caseSensitive: false,
  ),
];

const _defaultConditionKeywords = <String>{
  '平时',
  '通常',
  '一般',
  '默认',
  '常规',
  '日常',
  '大多数情况',
  '大多情况',
  '一般情况',
  'normally',
  'usually',
  'default',
  'bydefault',
  'general',
  'ingeneral',
};
