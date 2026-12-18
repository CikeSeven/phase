import '../../../data/models/chat_message.dart';
import '../../../data/models/context_summary.dart';
import '../../../data/models/memory_entry.dart';
import '../../../data/repositories/conversation_digest_cache.dart';

/// 后台增量记忆整理复用长对话压缩摘要的结果。
class CompactionSummaryReuse {
  const CompactionSummaryReuse({
    required this.summaryId,
    required this.summaryVersion,
    required this.summaryText,
    required this.coveredMessageIds,
    required this.uncoveredMessages,
  });

  final String summaryId;
  final int summaryVersion;
  final String summaryText;
  final List<String> coveredMessageIds;
  final List<ChatMessage> uncoveredMessages;
}

/// 后台增量记忆整理的本地预筛与摘要复用策略（纯内存只读，零模型调用）。
///
/// 职责边界：
/// - 跳过明显无新增信息的纯寒暄、确认词与单字回应，避免空转调用模型；
/// - 对无法确定价值的短对话保持保守（返回非寒暄，允许先累积等待阈值或空闲到期），
///   绝不仅凭关键词丢掉新偏好；
/// - 主动压缩长对话后，在确保不含临时消息与遗忘抑制片段的前提下复用已生成摘要，
///   避免对同一段长历史重复付费。
abstract final class ConsolidationHeuristics {
  static const int _maxTrivialNormalizedRunes = 16;

  /// 判断单条消息正文是否属于明显无新增信息的纯寒暄、确认词或客套语。
  static bool isTrivialChitChatText(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return true;
    final normalized = trimmed
        .toLowerCase()
        .replaceAll(_trivialPunctAndSpacePattern, '')
        .trim();
    if (normalized.isEmpty) return true;
    if (normalized.runes.length > _maxTrivialNormalizedRunes) return false;
    if (_exactTrivialPhrases.contains(normalized)) return true;
    if (_pureArithmeticPattern.hasMatch(normalized)) return true;
    if (_repeatedConfirmPattern.hasMatch(normalized)) return true;
    return false;
  }

  /// 判断整批增量消息是否全部为明显无新增信息的纯寒暄/确认词。
  ///
  /// 仅当批次内所有已完成用户消息均命中纯寒暄判定，且不含任何实质用户陈述时返回 true；
  /// 若批次中无用户消息或任意一条用户消息无法确认无信息量，均保守返回 false。
  static bool isTrivialIncrementalBatch(List<ChatMessage> batch) {
    if (batch.isEmpty) return true;
    var userCount = 0;
    for (final msg in batch) {
      if (msg.role != ChatRole.user) continue;
      userCount++;
      if (!isTrivialChitChatText(msg.text)) {
        return false;
      }
    }
    return userCount > 0;
  }

  /// 检查当前活跃分支是否存在可安全复用的已生成长对话压缩摘要，覆盖本批部分或全部增量消息。
  ///
  /// 安全门控：
  /// - 仅在摘要覆盖本批至少 2 条增量消息时复用；
  /// - 若被覆盖消息区间内存在任意临时消息或命中遗忘抑制的消息，拒绝复用摘要以免泄漏受限内容。
  static CompactionSummaryReuse? selectCompactionSummaryForIncremental({
    required List<ContextSummary> summaries,
    required List<ChatMessage> branch,
    required List<ChatMessage> incremental,
    required List<MemorySuppression> suppressions,
    String? assistantId,
    String? projectId,
  }) {
    if (summaries.isEmpty || branch.isEmpty || incremental.length < 2) {
      return null;
    }

    final validActiveSummaries = [
      for (final s in summaries)
        if (s.status == SummaryStatus.completed &&
            s.adoption == SummaryAdoption.applied &&
            s.text.trim().isNotEmpty &&
            s.coveredMessageIds.isNotEmpty)
          s,
    ];
    if (validActiveSummaries.isEmpty) return null;

    // 优先取覆盖范围最新的有效活跃摘要。
    validActiveSummaries.sort((a, b) {
      final createdDiff = b.createdAt.compareTo(a.createdAt);
      if (createdDiff != 0) return createdDiff;
      return b.version.compareTo(a.version);
    });

    final byId = {for (final s in summaries) s.id: s};
    final branchById = {for (final m in branch) m.id: m};
    final incrementalIds = {for (final m in incremental) m.id};

    Set<String> collectChainCoveredIds(ContextSummary root) {
      final ids = <String>{};
      final visited = <String>{};
      ContextSummary? cursor = root;
      while (cursor != null && visited.add(cursor.id)) {
        ids.addAll(cursor.coveredMessageIds);
        final parentId = cursor.parentSummaryId;
        cursor = parentId == null ? null : byId[parentId];
      }
      return ids;
    }

    for (final summary in validActiveSummaries) {
      final coveredAllIds = collectChainCoveredIds(summary);
      if (coveredAllIds.isEmpty) continue;
      // 摘要所覆盖的源消息须仍位于当前活跃分支上，避免复用到历史废分支的摘要。
      if (coveredAllIds.any((id) => !branchById.containsKey(id))) continue;

      // 安全复核：被该摘要覆盖的任意源消息若包含临时消息或命中遗忘抑制，绝不复用该摘要文本。
      var hasRestrictedSource = false;
      for (final id in coveredAllIds) {
        final msg = branchById[id];
        if (msg == null) continue;
        if (msg.wasTemporary) {
          hasRestrictedSource = true;
          break;
        }
        if (suppressions.isNotEmpty &&
            isContentSuppressed(
              text: msg.text,
              sourceMessageIds: [msg.id],
              suppressions: suppressions,
              currentAssistantId: assistantId,
              currentProjectId: projectId,
              targetAssistantId: assistantId,
              targetProjectId: projectId,
            )) {
          hasRestrictedSource = true;
          break;
        }
      }
      if (hasRestrictedSource) continue;

      final coveredIncremental = <String>[];
      final uncovered = <ChatMessage>[];
      for (final msg in incremental) {
        if (coveredAllIds.contains(msg.id)) {
          coveredIncremental.add(msg.id);
        } else {
          uncovered.add(msg);
        }
      }
      if (coveredIncremental.length < 2) continue;
      if (coveredIncremental.any((id) => !incrementalIds.contains(id))) {
        continue;
      }

      return CompactionSummaryReuse(
        summaryId: summary.id,
        summaryVersion: summary.version,
        summaryText: summary.text.trim(),
        coveredMessageIds: List<String>.unmodifiable(coveredIncremental),
        uncoveredMessages: List<ChatMessage>.unmodifiable(uncovered),
      );
    }
    return null;
  }
}

final _trivialPunctAndSpacePattern = RegExp(
  r'[\s\u3000.,!?。，！？、；;：:~～…\-—_()'
  r'（）【】\[\]「」『』"'
  "'"
  r']+',
);

final _pureArithmeticPattern = RegExp(r'^\d{1,3}[+\-*/]\d{1,3}=?$');

final _repeatedConfirmPattern = RegExp(
  r'^(?:嗯+|哦+|好+|哈+|呵+|嘿+|ok+|yes+|yep+|thx+|thanks+|hi+|hello+|hey+)$',
);

const _exactTrivialPhrases = <String>{
  '你好',
  '您好',
  '嗨',
  '哈喽',
  '在吗',
  '在不在',
  '早',
  '早安',
  '早上好',
  '中午好',
  '下午好',
  '晚上好',
  '晚安',
  '好的',
  '好哒',
  '好滴',
  '好嘞',
  '好呀',
  '好啊',
  '行',
  '行吧',
  '可以',
  '收到',
  '了解',
  '明白了',
  '明白',
  '知道了',
  '知道',
  '懂了',
  '没问题',
  '谢谢',
  '多谢',
  '感谢',
  '谢谢你',
  '不客气',
  '辛苦了',
  '再见',
  '拜拜',
  '嗯嗯',
  '喔',
  '噢',
  '哈哈',
  '哈哈哈',
  '测试',
  'test',
  'ping',
  'okay',
  'sure',
  'gotit',
  'cool',
  'nice',
  'great',
  'thankyou',
  'bye',
  'byebye',
  'goodmorning',
  'goodnight',
};
