import '../../../data/datasources/local/conversation_search_fts.dart';
import '../../../data/datasources/local/memory_search_fts.dart';
import '../../../data/models/chat_message.dart';
import '../../../data/models/memory_consolidation.dart';
import '../../../data/models/memory_entry.dart';
import '../../../data/repositories/conversation_digest_cache.dart';
import '../../../data/repositories/memory_summary_resolver.dart';

/// 后台整理单条会话的精简前文条目（仅用于理解增量代词与语境，绝不发送整段旧历史）。
class PriorContextSnippet {
  const PriorContextSnippet({
    required this.messageId,
    required this.role,
    required this.text,
  });

  final String messageId;
  final ChatRole role;
  final String text;

  Map<String, dynamic> toJson() => {
    'id': messageId,
    'role': role.name,
    'text': text,
  };
}

/// 后台增量记忆整理的上下文裁剪与多短会话安全合批决策器（纯内存只读）。
///
/// 职责边界：
/// - 从活跃分支截取检查点之前最多 2 条非临时、未被遗忘抑制的必要前文；
/// - 基于本批新增对话与压缩摘要筛选最相关的已有长期记忆，强制保留锁定与单值核心冲突候选，
///   避免每次请求无差别附带前 40 条无关已有记忆；
/// - 按「助手、项目、完整权限指纹、目标模型接收方」四一致且全非临时、短增量边界分组，
///   杜绝跨权限或临时会话混批。
abstract final class ConsolidationContextSelector {
  static const int defaultMaxExistingMemories = 14;
  static const int defaultMaxPriorMessages = 2;
  static const int defaultMaxPriorRunes = 240;
  static const int maxShortConversationMessagesForBatch = 8;
  static const int maxBatchedConversations = 6;
  static const int maxBatchedTotalMessages = 24;

  /// 从活跃分支中截取位于 [incremental] 之前的必要前文（过滤临时消息与已遗忘内容）。
  static List<PriorContextSnippet> selectPriorContextMessages({
    required List<ChatMessage> branch,
    required List<ChatMessage> incremental,
    required List<MemorySuppression> suppressions,
    String? assistantId,
    String? projectId,
    int maxMessages = defaultMaxPriorMessages,
    int maxRunesPerMessage = defaultMaxPriorRunes,
  }) {
    if (branch.isEmpty || incremental.isEmpty || maxMessages <= 0) {
      return const [];
    }
    final firstIdx = branch.indexWhere((m) => m.id == incremental.first.id);
    if (firstIdx <= 0) return const [];

    final pickedReversed = <PriorContextSnippet>[];
    for (
      var i = firstIdx - 1;
      i >= 0 && pickedReversed.length < maxMessages;
      i--
    ) {
      final msg = branch[i];
      if (msg.wasTemporary) continue;
      if (msg.status != MessageStatus.completed) continue;
      if (msg.role != ChatRole.user && msg.role != ChatRole.assistant) continue;
      final text = msg.text.trim();
      if (text.isEmpty) continue;
      if (suppressions.isNotEmpty &&
          isContentSuppressed(
            text: text,
            sourceMessageIds: [msg.id],
            suppressions: suppressions,
            currentAssistantId: assistantId,
            currentProjectId: projectId,
            targetAssistantId: assistantId,
            targetProjectId: projectId,
          )) {
        continue;
      }
      final runes = text.runes.toList(growable: false);
      final compact = runes.length <= maxRunesPerMessage
          ? text
          : '${String.fromCharCodes(runes.take(maxRunesPerMessage))}…';
      pickedReversed.add(
        PriorContextSnippet(messageId: msg.id, role: msg.role, text: compact),
      );
    }
    return pickedReversed.reversed.toList(growable: false);
  }

  /// 基于本批增量对话（及可选压缩摘要）挑选最相关的已有长期记忆，避免无脑附带前 40 条旧记忆。
  ///
  /// - 已有记忆总量不超过 [maxMemories] 时直接全量保留（保证小库零遗漏）；
  /// - 超出时按「必留锁定条目（保护不绕过）+ 命中核心单值维度 + 增量词元相关度 Top-K」精准筛选。
  static List<MemoryEntry> selectRelevantExistingMemories({
    required List<MemoryEntry> existingMemories,
    required List<ChatMessage> incrementalMessages,
    String? compactionSummaryText,
    int maxMemories = defaultMaxExistingMemories,
  }) {
    if (existingMemories.isEmpty || maxMemories <= 0) return const [];
    if (existingMemories.length <= maxMemories) {
      return List<MemoryEntry>.unmodifiable(existingMemories);
    }

    final queryBuffer = StringBuffer();
    if (compactionSummaryText != null &&
        compactionSummaryText.trim().isNotEmpty) {
      queryBuffer.writeln(compactionSummaryText.trim());
    }
    for (final msg in incrementalMessages) {
      final text = msg.text.trim();
      if (text.isNotEmpty) queryBuffer.writeln(text);
    }
    final queryText = queryBuffer.toString().trim();
    final queryTerms = extractNaturalQueryTerms(queryText);
    final queryLower = queryText.toLowerCase();

    final selected = <MemoryEntry>[];
    final selectedIds = <String>{};

    void take(MemoryEntry entry) {
      if (selected.length >= maxMemories) return;
      if (selectedIds.add(entry.id)) selected.add(entry);
    }

    // 1. 优先保留锁定条目（防止模型看不见锁定义而新建同义绕过条目），最多占 6 个槽位。
    final locked = [
      for (final m in existingMemories)
        if (m.locked) m,
    ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    for (final entry in locked.take(6)) {
      take(entry);
    }

    // 2. 增量对话提及单值核心身份/风格维度时，保留同维度已有条目以便执行 update/replace 而非重复 create。
    final touchedCoreDimensions = _detectTouchedDimensions(queryLower);
    if (touchedCoreDimensions.isNotEmpty) {
      for (final entry in existingMemories) {
        if (selected.length >= maxMemories) break;
        if (selectedIds.contains(entry.id)) continue;
        final topic = MemorySummaryResolver.resolveEntryTopic(entry)
            .toLowerCase();
        if (touchedCoreDimensions.any(topic.contains)) {
          take(entry);
        }
      }
    }

    // 3. 其余按增量文本与记忆正文/主题的局部相关性得分选取，只纳入真正相关条目。
    final scored = <({MemoryEntry entry, double score})>[];
    for (final entry in existingMemories) {
      if (selectedIds.contains(entry.id)) continue;
      final combined = '${entry.topic} ${entry.content}'.trim();
      var score = 0.0;
      if (queryText.isNotEmpty) {
        final sim = lexicalSemanticSimilarity(queryText, combined);
        final lower = combined.toLowerCase();
        var termHits = 0;
        for (final term in queryTerms) {
          if (lower.contains(term.toLowerCase())) termHits++;
        }
        final coverage = queryTerms.isEmpty
            ? 0.0
            : termHits / queryTerms.length;
        score = sim * 0.65 + coverage * 0.45;
      }
      if (entry.pinned) score += 0.04;
      if (score >= 0.06) {
        scored.add((entry: entry, score: score));
      }
    }
    scored.sort((a, b) {
      final diff = b.score.compareTo(a.score);
      if (diff.abs() > 1e-6) return diff;
      return b.entry.updatedAt.compareTo(a.entry.updatedAt);
    });
    for (final item in scored) {
      if (selected.length >= maxMemories) break;
      take(item.entry);
    }

    return List<MemoryEntry>.unmodifiable(selected);
  }

  /// 生成安全合批桶键：要求助手、项目、完整授权指纹与目标模型提示全部一致，才具备合批候选资格。
  ///
  /// 实际发包前还须复核实时解析的目标模型接收方（profileId + modelId + 跨服务商授权）一致且全部非临时。
  static String? shortBatchGroupKey(MemoryConsolidationJob job) {
    if (job.messageIds.isEmpty ||
        job.messageIds.length > maxShortConversationMessagesForBatch) {
      return null;
    }
    final authFp = _extractAuthFingerprint(job.scopeSnapshot);
    if (authFp == null || authFp.isEmpty) return null;
    return '${job.assistantId ?? ''}|${job.projectId ?? ''}|'
        '${job.modelProfileId ?? ''}|${job.modelId ?? ''}|$authFp';
  }

  /// 将一批排队任务按四一致短会话前提分组；不满足合批条件的任务保持单会话独立执行。
  static List<List<MemoryConsolidationJob>> groupQueuedJobsForExecution(
    List<MemoryConsolidationJob> queued,
  ) {
    if (queued.length <= 1) {
      return [
        for (final j in queued) [j],
      ];
    }
    final groups = <List<MemoryConsolidationJob>>[];
    final used = <String>{};

    for (var i = 0; i < queued.length; i++) {
      final seed = queued[i];
      if (!used.add(seed.id)) continue;

      final seedKey = shortBatchGroupKey(seed);
      if (seedKey == null) {
        groups.add([seed]);
        continue;
      }

      final bucket = <MemoryConsolidationJob>[seed];
      final seenConvs = <String>{seed.conversationId};
      var totalMsgs = seed.messageIds.length;

      for (var j = i + 1; j < queued.length; j++) {
        if (bucket.length >= maxBatchedConversations) break;
        final cand = queued[j];
        if (used.contains(cand.id)) continue;
        // 同一会话的两条任务绝不合批，须串行推进检查点。
        if (seenConvs.contains(cand.conversationId)) continue;
        if (shortBatchGroupKey(cand) != seedKey) continue;
        if (totalMsgs + cand.messageIds.length > maxBatchedTotalMessages) {
          continue;
        }
        used.add(cand.id);
        seenConvs.add(cand.conversationId);
        totalMsgs += cand.messageIds.length;
        bucket.add(cand);
      }
      groups.add(bucket);
    }
    return groups;
  }

  static String? _extractAuthFingerprint(Map<String, dynamic> scopeSnapshot) {
    if (scopeSnapshot.isEmpty) return null;
    // 基于冻结权限快照核心安全字段生成严格一致键，避免因 _claimToken 等运行字段扰动。
    final parts = <String>[
      'p:${scopeSnapshot['personalizationEnabled']}',
      't:${scopeSnapshot['isTemporarySession']}',
      'r:${scopeSnapshot['memoryReadScope']}',
      'w:${scopeSnapshot['memoryWriteScope']}',
      'wd:${scopeSnapshot['memoryWriteDisabled']}',
      'bu:${scopeSnapshot['backgroundUpdateMode']}',
      'ac:${scopeSnapshot['autoConsolidationEnabled']}',
      'up:${scopeSnapshot['userProfileEnabled']}',
      'cp:${scopeSnapshot['conversationPrivacyEnabled'] == true}',
    ];
    return parts.join('|');
  }

  static Set<String> _detectTouchedDimensions(String lowerQuery) {
    final dims = <String>{};
    if (RegExp(r'(叫我|称呼|名字|昵称|姓名|call me|name)').hasMatch(lowerQuery)) {
      dims.addAll(const ['称呼', '名字', '昵称', 'name']);
    }
    if (RegExp(r'(职业|岗位|工作|我是做|工程师|设计师|occupation)').hasMatch(lowerQuery)) {
      dims.addAll(const ['职业', '身份', '岗位']);
    }
    if (RegExp(r'(住在|所在地|城市|时区|timezone|location)').hasMatch(lowerQuery)) {
      dims.addAll(const ['所在地', '常用时区', '时区']);
    }
    if (RegExp(r'(简短|详细|偏好|风格|语言|评审|以后都|回复)').hasMatch(lowerQuery)) {
      dims.addAll(const ['偏好', '回复', '风格', '语言']);
    }
    return dims;
  }
}
