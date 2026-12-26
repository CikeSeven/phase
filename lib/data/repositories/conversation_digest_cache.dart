import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';

import '../../core/media/media_input_spec.dart';
import '../../features/chat/context/context_builder.dart';
import '../../features/generative_ui/engine/ui_history_projector.dart';
import '../../features/tools/tool_result_projection.dart';
import '../../providers/tool_result_images.dart';
import '../datasources/local/app_database.dart';
import '../datasources/local/conversation_search_fts.dart';
import '../datasources/local/memory_search_fts.dart';
import '../models/attachment.dart';
import '../models/chat_message.dart';
import '../models/chat_request.dart';
import '../models/context_summary.dart';
import '../models/conversation.dart';
import '../models/memory_entry.dart';
import '../models/message_part.dart';
import '../models/personalization.dart';
import '../models/tool_call_record.dart';
import '../models/tool_policy.dart';
import '../models/tool_source.dart';
import 'memory_repository.dart';
import 'row_mappers.dart';

/// 近期会话概览持久化缓存、活跃分支 CTE 加载、摘要指纹校验与遗忘抑制过滤。
///
/// 职责边界：
/// - 输入：`AppDatabase`、已获授权候选会话清单、调用方实时权限回调、缓存写入开关与遗忘抑制列表；
/// - 输出：按会话组织的 [ConversationDigestRecord]（结构化摘要要点、按时间正序排列的末尾原话、
///   覆盖范围标签、锚点消息 ID 与缓存命中标识），以及共享的活跃分支 CTE 查询与遗忘过滤原语；
/// - 副作用：仅在 `allowWriteCache == true` 且事务内复核源版本、分支头、标题与非临时态完全一致时
///   回填 `conversation_digests`（绝不修改 `conversations.updated_at`）。

/// 校验历史摘要中引用的目标会话是否仍获当前调用方实时授权。
typedef ConversationRecallAuthorizer = Future<bool> Function(
  Conversation target, {
  required bool requireCrossConversationSearch,
});

/// 概览缓存中保留的单条末尾可见消息原话条目（始终按时间正序存储与呈现）。
class DigestTailEntry {
  const DigestTailEntry({
    required this.messageId,
    required this.role,
    required this.text,
    this.postSummary = false,
    this.isCorrection = false,
    this.isDecisionOrOutcome = false,
  });

  final String messageId;
  final ChatRole role;
  final String text;
  final bool postSummary;
  final bool isCorrection;
  final bool isDecisionOrOutcome;

  String get speaker => role == ChatRole.user ? '用户' : '助手';

  String formatLine({int maxRunes = 140}) =>
      '$speaker：${compactDigestLine(text, maxRunes)}';

  Map<String, dynamic> toJson() => {
    'id': messageId,
    'role': role.name,
    'text': text,
    if (postSummary) 'post': true,
    if (isCorrection) 'corr': true,
    if (isDecisionOrOutcome) 'key': true,
  };

  static DigestTailEntry? fromJson(Map<String, dynamic> json) {
    final id = json['id'] as String?;
    final text = json['text'] as String?;
    final roleName = json['role'] as String?;
    if (id == null || id.isEmpty || text == null || text.trim().isEmpty) {
      return null;
    }
    final role =
        ChatRole.values.where((r) => r.name == roleName).firstOrNull ??
        ChatRole.user;
    return DigestTailEntry(
      messageId: id,
      role: role,
      text: text.trim(),
      postSummary: json['post'] as bool? ?? false,
      isCorrection: json['corr'] as bool? ?? false,
      isDecisionOrOutcome: json['key'] as bool? ?? false,
    );
  }
}

/// 单个授权会话解析出的结构化概览记录（供相关性打分与按预算裁剪组装使用）。
class ConversationDigestRecord {
  const ConversationDigestRecord({
    required this.conversation,
    required this.messageCount,
    this.summaryExcerpt,
    this.tailEntries = const [],
    this.coveredUntilLabel,
    this.anchorMessageId,
    this.usedSummary = false,
    this.usedCache = false,
    this.hasPostSummarySupplement = false,
    this.hasCorrection = false,
  });

  final Conversation conversation;
  final int messageCount;
  final String? summaryExcerpt;
  final List<DigestTailEntry> tailEntries;
  final String? coveredUntilLabel;
  final String? anchorMessageId;
  final bool usedSummary;
  final bool usedCache;
  final bool hasPostSummarySupplement;
  final bool hasCorrection;

  bool get isEmpty =>
      (summaryExcerpt == null || summaryExcerpt!.trim().isEmpty) &&
      tailEntries.isEmpty;
}

/// 近期会话轻量概览缓存服务。
class ConversationDigestCache {
  const ConversationDigestCache(this.db);

  final AppDatabase db;

  static const int _maxStoredTailEntries = 6;
  static const int _maxStoredTailEntryRunes = 280;
  static const int _maxStoredSummaryExcerptRunes = 420;
  static const int _defaultTailScanDepth = 128;
  static const int _summaryBranchMaxDepth = 10000;

  /// 计算会话标题指纹。
  static String computeTitleHash(String title) =>
      sha256.convert(utf8.encode(title.trim())).toString();

  /// 计算摘要元数据与正文指纹。
  static String computeSummaryHash(ContextSummary summary) => sha256
      .convert(
        utf8.encode(
          '${summary.id}:${summary.version}:${summary.status.name}:'
          '${summary.adoption.name}:${summary.fingerprint}:${summary.text}',
        ),
      )
      .toString();

  /// 计算摘要覆盖消息 ID 列表指纹。
  static String computeSummaryCoveredHash(List<String> coveredMessageIds) =>
      sha256.convert(utf8.encode(jsonEncode(coveredMessageIds))).toString();

  /// 计算活跃分支尾消息集合指纹：涵盖每条消息 ID、角色、完成状态、临时标记与可见内容表示
  /// （含文本、文案块、生成式 UI、界面事件与附件引用，与 [ContextBuilder] 投影口径一致）。
  static String computeTailHash(
    List<ChatMessage> tailMessages, {
    Map<String, Attachment> attachments = const {},
    Set<String> fullSourceUiMessageIds = const {},
  }) {
    final evidence = <Map<String, dynamic>>[];
    for (final msg in tailMessages) {
      final keepFull = fullSourceUiMessageIds.contains(msg.id);
      final partsEvidence = <Map<String, dynamic>>[];
      for (final part in msg.parts) {
        switch (part) {
          case TextPart(:final text, :final kind):
            if (msg.role != ChatRole.tool && text.isNotEmpty) {
              partsEvidence.add({
                'type': 'text',
                'kind': kind.name,
                'text': text,
              });
            }
          case WritingBlockPart():
            partsEvidence.add({
              'type': 'writingBlock',
              'id': part.draftId,
              'blockId': part.blockId,
              'revision': part.revision,
              'status': part.status.name,
              'title': part.title,
              'content': part.content,
              'projected': UiHistoryProjector.projectWritingBlock(
                part,
                keepFullSource: keepFull,
              ),
            });
          case GeneratedUiPart():
            partsEvidence.add({
              'type': 'generatedUi',
              'id': part.uiId,
              'blockId': part.blockId,
              'revision': part.revision,
              'status': part.status.name,
              'title': part.title,
              'summary': part.summary,
              'projected': UiHistoryProjector.projectPart(
                part,
                keepFullSource: keepFull,
              ),
            });
          case UiEventPart():
            partsEvidence.add({
              'type': 'uiEvent',
              'kind': part.kind.name,
              'summary': part.summary,
              'projected': UiHistoryProjector.projectUserEvent(part),
            });
          case ImagePart(:final attachmentId):
            final att = attachments[attachmentId];
            partsEvidence.add({
              'type': 'image',
              'attachmentId': attachmentId,
              if (att?.sha256 != null) 'sha256': att!.sha256,
              if (att != null) 'name': att.name,
            });
          case DocumentPart(:final attachmentId):
            final att = attachments[attachmentId];
            partsEvidence.add({
              'type': 'document',
              'attachmentId': attachmentId,
              if (att?.sha256 != null) 'sha256': att!.sha256,
              if (att != null) 'name': att.name,
              if (att != null) 'path': att.localPath,
            });
          case ToolCallPart(:final toolCallId):
            partsEvidence.add({'type': 'toolCall', 'id': toolCallId});
          case ToolResultPart(:final toolCallId):
            partsEvidence.add({'type': 'toolResult', 'id': toolCallId});
          case ReasoningPart():
          case RuntimeContextPart():
          case IncompleteToolCallPart():
          case ProviderPart():
            break;
        }
      }
      evidence.add({
        'id': msg.id,
        'role': msg.role.name,
        'status': msg.status.name,
        'wasTemporary': msg.wasTemporary,
        'parts': partsEvidence,
      });
    }
    return sha256.convert(utf8.encode(jsonEncode(evidence))).toString();
  }

  /// 删除指定会话的概览缓存行。
  Future<void> invalidate(String conversationId) async {
    await (db.delete(
      db.conversationDigests,
    )..where((t) => t.conversationId.equals(conversationId))).go();
  }

  /// 批量读取候选会话缓存，并对缺失或版本/摘要漂移的会话按活跃分支 CTE 懒计算。
  ///
  /// - [allowWriteCache] 为 false 时（如只读预览 / `measureOnly`），绝不写入或更新任何缓存行；
  /// - 所有命中与新建片段在返回前统一执行 [suppressions] 遗忘过滤。
  Future<Map<String, ConversationDigestRecord>> resolveBatch({
    required List<Conversation> conversations,
    required String currentConversationId,
    required String? currentAssistantId,
    required String? currentProjectId,
    required MemoryAccessScope accessScope,
    required ConversationRecallAuthorizer isConversationAuthorized,
    bool allowCrossAssistant = true,
    bool allowWriteCache = true,
    int? maxColdComputes,
    DateTime? deadline,
    DateTime? now,
    List<MemorySuppression> suppressions = const [],
  }) async {
    if (conversations.isEmpty) return const {};
    final current = now ?? DateTime.now();
    final convIds = [for (final c in conversations) c.id];

    // 1. 批量读取候选会话的缓存行与摘要行（避免 N+1 全分支扫描）。
    final cachedRows = await (db.select(
      db.conversationDigests,
    )..where((t) => t.conversationId.isIn(convIds))).get();
    final cachedById = {for (final r in cachedRows) r.conversationId: r};

    final summaryRows =
        await (db.select(db.contextSummaries)
              ..where((t) => t.conversationId.isIn(convIds))
              ..orderBy([
                (t) => OrderingTerm.desc(t.createdAt),
                (t) => OrderingTerm.desc(t.id),
              ]))
            .get();
    final summariesByConvId = <String, List<ContextSummary>>{};
    for (final row in summaryRows) {
      final decoded = _summaryFromRow(row);
      if (decoded != null) {
        summariesByConvId
            .putIfAbsent(row.conversationId, () => [])
            .add(decoded);
      }
    }

    final toolCallCache = <String, ToolCallRecord?>{};
    final result = <String, ConversationDigestRecord>{};
    final misses =
        <
          ({
            Conversation conv,
            String titleHash,
            List<ContextSummary> summaries,
            String appliedSig,
            bool skipWriteBack,
          })
        >[];

    // 2. 第一轮优先消化全部缓存命中（零 CTE 扫描），确保大候选池（40~100）在热缓存下毫秒级全量参与精排。
    for (final conv in conversations) {
      final convSummaries = summariesByConvId[conv.id] ?? const [];
      final appliedSig = _appliedSummariesSignature(convSummaries);
      final titleHash = computeTitleHash(conv.title);
      final cachedRow = cachedById[conv.id];

      final cacheLookup = cachedRow == null
          ? const _CacheLookupResult.miss()
          : await _tryUseCachedRow(
              conv: conv,
              row: cachedRow,
              expectedTitleHash: titleHash,
              summaries: convSummaries,
              appliedSummarySig: appliedSig,
              currentConversationId: currentConversationId,
              currentAssistantId: currentAssistantId,
              currentProjectId: currentProjectId,
              accessScope: accessScope,
              isConversationAuthorized: isConversationAuthorized,
              toolCallCache: toolCallCache,
              suppressions: suppressions,
            );

      if (cacheLookup.hit != null) {
        if (!cacheLookup.hit!.isEmpty) result[conv.id] = cacheLookup.hit!;
        continue;
      }
      misses.add((
        conv: conv,
        titleHash: titleHash,
        summaries: convSummaries,
        appliedSig: appliedSig,
        skipWriteBack: cacheLookup.skipWriteBack,
      ));
    }

    // 3. 第二轮对未命中会话按调用方预排序执行有界活跃分支 CTE 懒计算，避免冷启动大候选池触发编排超时。
    var coldComputed = 0;
    for (final miss in misses) {
      if (maxColdComputes != null && coldComputed >= maxColdComputes) break;
      if (deadline != null &&
          coldComputed >= 4 &&
          deadline.difference(DateTime.now()).inMilliseconds < 80) {
        break;
      }
      coldComputed++;
      final computed = await _computeAndMaybeCache(
        conv: miss.conv,
        titleHash: miss.titleHash,
        summaries: miss.summaries,
        appliedSummarySig: miss.appliedSig,
        currentConversationId: currentConversationId,
        currentAssistantId: currentAssistantId,
        currentProjectId: currentProjectId,
        accessScope: accessScope,
        isConversationAuthorized: isConversationAuthorized,
        toolCallCache: toolCallCache,
        allowWriteCache: allowWriteCache && !miss.skipWriteBack,
        now: current,
        suppressions: suppressions,
      );
      if (computed != null && !computed.isEmpty) {
        result[miss.conv.id] = computed;
      }
    }

    return result;
  }

  Future<_CacheLookupResult> _tryUseCachedRow({
    required Conversation conv,
    required ConversationDigestRow row,
    required String expectedTitleHash,
    required List<ContextSummary> summaries,
    required String appliedSummarySig,
    required String currentConversationId,
    required String? currentAssistantId,
    required String? currentProjectId,
    required MemoryAccessScope accessScope,
    required ConversationRecallAuthorizer isConversationAuthorized,
    required Map<String, ToolCallRecord?> toolCallCache,
    required List<MemorySuppression> suppressions,
  }) async {
    if (row.sourceVersion != conv.digestSourceVersion) {
      return const _CacheLookupResult.miss();
    }
    if (row.branchHeadId != conv.currentMessageId) {
      return const _CacheLookupResult.miss();
    }
    if (row.titleHash != expectedTitleHash) {
      return const _CacheLookupResult.miss();
    }
    if (row.tailHash == null || row.tailHash!.isEmpty) {
      return const _CacheLookupResult.miss();
    }

    final envelope = _CachedTailEnvelope.decode(row.tailVerbatimJson);
    if (envelope == null) return const _CacheLookupResult.miss();
    if (envelope.appliedSummarySig != appliedSummarySig) {
      return const _CacheLookupResult.miss();
    }

    // 校验实时有效摘要与缓存摘要 ID / 覆盖集合 / 正文指纹完全匹配。
    Set<String> summaryCoveredIds = const {};
    if (row.validSummaryId != null) {
      final matchedSummary = summaries
          .where((s) => s.id == row.validSummaryId)
          .firstOrNull;
      if (matchedSummary == null ||
          matchedSummary.adoption != SummaryAdoption.applied ||
          matchedSummary.status != SummaryStatus.completed ||
          matchedSummary.version != 2) {
        return const _CacheLookupResult.miss();
      }
      if (computeSummaryHash(matchedSummary) != row.summaryHash ||
          computeSummaryCoveredHash(matchedSummary.coveredMessageIds) !=
              row.summaryCoveredHash) {
        return const _CacheLookupResult.miss();
      }
      // 摘要涵盖记忆或跨会话工具时，复核当前调用方实时权限与目标会话可见性。
      if (envelope.sensitiveToolCallIds.isNotEmpty) {
        for (final toolCallId in envelope.sensitiveToolCallIds) {
          final record = await _loadToolCall(toolCallId, toolCallCache);
          if (record == null) return const _CacheLookupResult.miss();
          final ok = await _isToolRecordStillAuthorized(
            record,
            currentConversationId: currentConversationId,
            currentAssistantId: currentAssistantId,
            currentProjectId: currentProjectId,
            accessScope: accessScope,
            isConversationAuthorized: isConversationAuthorized,
            toolCallCache: toolCallCache,
            visitedSources: <String>{},
          );
          if (!ok) return const _CacheLookupResult.miss();
        }
      }
      summaryCoveredIds = _collectSummaryChainCoveredIds(
        matchedSummary,
        summaries,
      );
    }

    // 读取缓存后统一应用遗忘抑制过滤：摘要命中遗忘项时放弃该缓存片段，转由懒查回退未命中原话且不覆盖公共缓存。
    final rawSummaryExcerpt = row.summaryExcerpt.trim();
    if (rawSummaryExcerpt.isNotEmpty &&
        suppressions.isNotEmpty &&
        isContentSuppressed(
          text: rawSummaryExcerpt,
          sourceMessageIds: summaryCoveredIds,
          suppressions: suppressions,
          currentAssistantId: currentAssistantId,
          currentProjectId: currentProjectId,
          targetAssistantId: conv.assistantId,
          targetProjectId: conv.projectId,
        )) {
      return const _CacheLookupResult.miss(skipWriteBack: true);
    }

    final filteredTail = _filterSuppressedTailEntries(
      envelope.tailEntries,
      suppressions: suppressions,
      currentAssistantId: currentAssistantId,
      currentProjectId: currentProjectId,
      targetAssistantId: conv.assistantId,
      targetProjectId: conv.projectId,
    );
    final usedSummary =
        row.validSummaryId != null && rawSummaryExcerpt.isNotEmpty;
    final hasPostSummary = usedSummary && filteredTail.isNotEmpty;
    final hasCorrection =
        hasPostSummary && filteredTail.any((e) => e.isCorrection);
    final anchorId =
        filteredTail.lastOrNull?.messageId ?? row.lastCompletedMessageId;

    return _CacheLookupResult.hit(
      ConversationDigestRecord(
        conversation: conv,
        messageCount: envelope.messageCount,
        summaryExcerpt: usedSummary ? rawSummaryExcerpt : null,
        tailEntries: filteredTail,
        coveredUntilLabel: usedSummary ? row.coveredUntilLabel : null,
        anchorMessageId: anchorId,
        usedSummary: usedSummary,
        usedCache: true,
        hasPostSummarySupplement: hasPostSummary,
        hasCorrection: hasCorrection,
      ),
    );
  }

  Future<ConversationDigestRecord?> _computeAndMaybeCache({
    required Conversation conv,
    required String titleHash,
    required List<ContextSummary> summaries,
    required String appliedSummarySig,
    required String currentConversationId,
    required String? currentAssistantId,
    required String? currentProjectId,
    required MemoryAccessScope accessScope,
    required ConversationRecallAuthorizer isConversationAuthorized,
    required Map<String, ToolCallRecord?> toolCallCache,
    required bool allowWriteCache,
    required DateTime now,
    required List<MemorySuppression> suppressions,
  }) async {
    final hasAppliedSummaries = summaries.any(
      (s) => s.adoption == SummaryAdoption.applied,
    );
    final branchRows = await loadActiveBranchRows(
      db,
      conversationId: conv.id,
      headMessageId: conv.currentMessageId,
      maxDepth: hasAppliedSummaries
          ? _summaryBranchMaxDepth
          : _defaultTailScanDepth,
    );
    if (branchRows.isEmpty) return null;

    final branchMessages = [for (final r in branchRows) messageFromRow(r)];
    final fullSourceUiIds = _computeFullSourceUiMessageIds(branchMessages);

    // 批量加载尾消息与摘要覆盖消息引用的附件，供指纹对齐与多模态摘要复算使用。
    final attachmentIds = <String>{};
    for (final m in branchMessages) {
      for (final p in m.parts) {
        if (p is ImagePart) {
          attachmentIds.add(p.attachmentId);
        } else if (p is DocumentPart) {
          attachmentIds.add(p.attachmentId);
        }
      }
    }

    // 校验活跃分支有效已采用摘要（完全对齐 ContextBuilder / HistoryResolver 指纹）。
    final summaryCheck = hasAppliedSummaries
        ? await _findValidActiveBranchSummary(
            summaries: summaries,
            branchMessages: branchMessages,
            fullSourceUiMessageIds: fullSourceUiIds,
            currentConversationId: currentConversationId,
            currentAssistantId: currentAssistantId,
            currentProjectId: currentProjectId,
            accessScope: accessScope,
            isConversationAuthorized: isConversationAuthorized,
            toolCallCache: toolCallCache,
            initialAttachmentIds: attachmentIds,
          )
        : const _SummaryValidationResult.none();

    final visibleMessages = <({ChatMessage message, String text})>[];
    for (final msg in branchMessages) {
      if (msg.wasTemporary) continue;
      if (msg.status != MessageStatus.completed) continue;
      if (msg.role != ChatRole.user && msg.role != ChatRole.assistant) continue;
      final text = extractIndexableMessageText(
        role: msg.role,
        status: msg.status,
        parts: msg.parts,
      ).trim();
      if (text.isEmpty) continue;
      visibleMessages.add((message: msg, text: text));
    }

    final activeSummary = summaryCheck.summary;
    final coveredIds = summaryCheck.coveredIds;

    // 计算未应用遗忘过滤前的规范概览，用于条件写入缓存（避免将某调用方私有抑制固化进公共缓存）。
    final String rawSummaryExcerpt;
    final String? rawCoveredLabel;
    final List<DigestTailEntry> rawTailEntries;
    final List<ChatMessage> tailHashMessages;

    if (activeSummary != null) {
      rawSummaryExcerpt = extractStructuredSummaryExcerpt(
        activeSummary.text,
        maxRunes: _maxStoredSummaryExcerptRunes,
      );
      final coveredVisibleCount = visibleMessages
          .where((v) => coveredIds.contains(v.message.id))
          .length;
      final coveredCount = coveredVisibleCount > 0
          ? coveredVisibleCount
          : coveredIds.length;
      rawCoveredLabel = '摘要覆盖至前 $coveredCount 条';

      final postVisible = [
        for (final v in visibleMessages)
          if (!coveredIds.contains(v.message.id)) v,
      ];
      rawTailEntries = _selectPostSummaryTailEntries(
        postVisible,
        summaryExcerpt: rawSummaryExcerpt,
        maxEntries: _maxStoredTailEntries,
      );
      final tailSource = postVisible.isNotEmpty ? postVisible : visibleMessages;
      tailHashMessages = [
        for (final v
            in tailSource.length <= _maxStoredTailEntries
                ? tailSource
                : tailSource.sublist(tailSource.length - _maxStoredTailEntries))
          v.message,
      ];
    } else {
      rawSummaryExcerpt = '';
      rawCoveredLabel = null;
      final picked = _selectTailVerbatimEntries(
        visibleMessages,
        maxEntries: _maxStoredTailEntries,
      );
      rawTailEntries = picked.entries;
      tailHashMessages = picked.messages;
    }

    final lastCompletedId = visibleMessages.lastOrNull?.message.id;
    final attachmentsForTail = await _loadAttachmentsByIds(
      _collectMessageAttachmentIds(tailHashMessages),
    );
    final tailHash = computeTailHash(
      tailHashMessages,
      attachments: attachmentsForTail,
      fullSourceUiMessageIds: fullSourceUiIds,
    );

    // 仅当允许写缓存、非因调用方作用域差异驳回摘要、且结果非空时，执行事务内条件回填。
    if (allowWriteCache &&
        !summaryCheck.rejectedByLiveAuthOnly &&
        (rawSummaryExcerpt.isNotEmpty || rawTailEntries.isNotEmpty)) {
      final envelope = _CachedTailEnvelope(
        messageCount: visibleMessages.length,
        appliedSummarySig: appliedSummarySig,
        sensitiveToolCallIds: summaryCheck.sensitiveToolCallIds,
        tailEntries: rawTailEntries,
      );
      await _writeCacheConditionally(
        expectedConv: conv,
        expectedTitleHash: titleHash,
        lastCompletedMessageId: lastCompletedId,
        validSummaryId: activeSummary?.id,
        summaryCoveredHash: activeSummary == null
            ? null
            : computeSummaryCoveredHash(activeSummary.coveredMessageIds),
        summaryHash: activeSummary == null
            ? null
            : computeSummaryHash(activeSummary),
        tailHash: tailHash,
        summaryExcerpt: rawSummaryExcerpt,
        tailVerbatimJson: envelope.encode(),
        coveredUntilLabel: rawCoveredLabel,
        now: now,
      );
    }

    // 针对本次读取应用遗忘抑制过滤：摘要命中时弃用整段摘要，转回未命中的有效原话。
    var finalUsedSummary =
        activeSummary != null && rawSummaryExcerpt.isNotEmpty;
    String? finalSummaryExcerpt = finalUsedSummary ? rawSummaryExcerpt : null;
    String? finalCoveredLabel = finalUsedSummary ? rawCoveredLabel : null;
    List<DigestTailEntry> finalTailEntries;

    if (finalUsedSummary &&
        suppressions.isNotEmpty &&
        isContentSuppressed(
          text: rawSummaryExcerpt,
          sourceMessageIds: coveredIds,
          suppressions: suppressions,
          currentAssistantId: currentAssistantId,
          currentProjectId: currentProjectId,
          targetAssistantId: conv.assistantId,
          targetProjectId: conv.projectId,
        )) {
      finalUsedSummary = false;
      finalSummaryExcerpt = null;
      finalCoveredLabel = null;
      // 摘要命中遗忘抑制：直接从全部分支可见消息（过滤遗忘项后）按末尾向前选取原话。
      final safeVisible = [
        for (final v in visibleMessages)
          if (!isContentSuppressed(
            text: v.text,
            sourceMessageIds: [v.message.id],
            suppressions: suppressions,
            currentAssistantId: currentAssistantId,
            currentProjectId: currentProjectId,
            targetAssistantId: conv.assistantId,
            targetProjectId: conv.projectId,
          ))
            v,
      ];
      finalTailEntries = _selectTailVerbatimEntries(
        safeVisible,
        maxEntries: _maxStoredTailEntries,
      ).entries;
    } else {
      finalTailEntries = _filterSuppressedTailEntries(
        rawTailEntries,
        suppressions: suppressions,
        currentAssistantId: currentAssistantId,
        currentProjectId: currentProjectId,
        targetAssistantId: conv.assistantId,
        targetProjectId: conv.projectId,
      );
      // 无有效摘要且末尾条目全部命中抑制时，尝试在更早未命中抑制的可见消息中回填有效原话。
      if (!finalUsedSummary &&
          finalTailEntries.isEmpty &&
          suppressions.isNotEmpty &&
          visibleMessages.length > rawTailEntries.length) {
        final safeVisible = [
          for (final v in visibleMessages)
            if (!isContentSuppressed(
              text: v.text,
              sourceMessageIds: [v.message.id],
              suppressions: suppressions,
              currentAssistantId: currentAssistantId,
              currentProjectId: currentProjectId,
              targetAssistantId: conv.assistantId,
              targetProjectId: conv.projectId,
            ))
              v,
        ];
        finalTailEntries = _selectTailVerbatimEntries(
          safeVisible,
          maxEntries: _maxStoredTailEntries,
        ).entries;
      }
    }

    if (!finalUsedSummary && finalTailEntries.isEmpty) return null;

    final hasPostSummary = finalUsedSummary && finalTailEntries.isNotEmpty;
    final hasCorrection =
        hasPostSummary && finalTailEntries.any((e) => e.isCorrection);
    final anchorId =
        finalTailEntries.lastOrNull?.messageId ??
        (finalUsedSummary ? lastCompletedId : null);

    return ConversationDigestRecord(
      conversation: conv,
      messageCount: visibleMessages.length,
      summaryExcerpt: finalSummaryExcerpt,
      tailEntries: finalTailEntries,
      coveredUntilLabel: finalCoveredLabel,
      anchorMessageId: anchorId,
      usedSummary: finalUsedSummary,
      usedCache: false,
      hasPostSummarySupplement: hasPostSummary,
      hasCorrection: hasCorrection,
    );
  }

  /// 条件回填缓存：事务内复核会话仍非临时、版本号与分支头未漂移且未撤权，否则静默丢弃。
  Future<bool> _writeCacheConditionally({
    required Conversation expectedConv,
    required String expectedTitleHash,
    required String? lastCompletedMessageId,
    required String? validSummaryId,
    required String? summaryCoveredHash,
    required String? summaryHash,
    required String tailHash,
    required String summaryExcerpt,
    required String tailVerbatimJson,
    required String? coveredUntilLabel,
    required DateTime now,
  }) {
    return db.transaction(() async {
      final live = await (db.select(
        db.conversations,
      )..where((t) => t.id.equals(expectedConv.id))).getSingleOrNull();
      if (live == null) return false;
      if (live.isTemporary) return false;
      if (live.digestSourceVersion != expectedConv.digestSourceVersion) {
        return false;
      }
      if (live.currentMessageId != expectedConv.currentMessageId) {
        return false;
      }
      if (computeTitleHash(live.title) != expectedTitleHash) {
        return false;
      }
      final liveConv = conversationFromRow(live);
      final policy = liveConv.sessionContextPolicy;
      if (policy != null &&
          (policy.personalizationDisabled ||
              policy.disableConversationRecall)) {
        return false;
      }
      await db
          .into(db.conversationDigests)
          .insertOnConflictUpdate(
            ConversationDigestsCompanion(
              conversationId: Value(expectedConv.id),
              branchHeadId: Value(expectedConv.currentMessageId),
              lastCompletedMessageId: Value(lastCompletedMessageId),
              validSummaryId: Value(validSummaryId),
              summaryCoveredHash: Value(summaryCoveredHash),
              summaryHash: Value(summaryHash),
              tailHash: Value(tailHash),
              titleHash: Value(expectedTitleHash),
              sourceVersion: Value(expectedConv.digestSourceVersion),
              summaryExcerpt: Value(summaryExcerpt),
              tailVerbatimJson: Value(tailVerbatimJson),
              coveredUntilLabel: Value(coveredUntilLabel),
              updatedAt: Value(now),
            ),
          );
      return true;
    });
  }

  /// 对齐 [ContextBuilder] / [HistoryResolver] 的摘要有效性核验：
  /// - 完整支持 `ImagePart` / `DocumentPart` / `GeneratedUiPart` / `WritingBlockPart` /
  ///   `UiEventPart` / `TextPartKind.progress`；
  /// - 严格排除覆盖了任何 `wasTemporary == true` 消息的摘要；
  /// - 复核覆盖区间内工具调用（记忆、跨会话与 `read_history`）的实时授权。
  Future<_SummaryValidationResult> _findValidActiveBranchSummary({
    required List<ContextSummary> summaries,
    required List<ChatMessage> branchMessages,
    required Set<String> fullSourceUiMessageIds,
    required String currentConversationId,
    required String? currentAssistantId,
    required String? currentProjectId,
    required MemoryAccessScope accessScope,
    required ConversationRecallAuthorizer isConversationAuthorized,
    required Map<String, ToolCallRecord?> toolCallCache,
    required Set<String> initialAttachmentIds,
  }) async {
    final appliedCandidates = [
      for (final s in summaries)
        if (s.adoption == SummaryAdoption.applied) s,
    ];
    if (appliedCandidates.isEmpty) {
      return const _SummaryValidationResult.none();
    }

    final branchIds = [for (final m in branchMessages) m.id];
    final branchById = {for (final m in branchMessages) m.id: m};
    final progressContext = _ProgressProjectionContext.fromBranch(
      branchMessages,
    );

    // 批量预加载工具调用记录与附件（包含工具产物图片附件）。
    final neededToolIds = <String>{};
    for (final msg in branchMessages) {
      for (final part in msg.parts) {
        if (part is ToolCallPart) {
          neededToolIds.add(part.toolCallId);
        } else if (part is ToolResultPart) {
          neededToolIds.add(part.toolCallId);
        }
      }
    }
    await _preloadToolCalls(neededToolIds, toolCallCache);

    final allAttachmentIds = {...initialAttachmentIds};
    for (final id in neededToolIds) {
      final record = toolCallCache[id];
      if (record != null) {
        allAttachmentIds.addAll(record.artifacts);
      }
    }
    final attachments = await _loadAttachmentsByIds(allAttachmentIds);
    final attachmentTextCache = <String, String?>{};

    // 预先计算工具结果映射（与 HistoryResolver 口径一致）。
    final toolResultByCallId = <String, ResolvedToolResult>{};
    for (final msg in branchMessages) {
      for (final part in msg.parts) {
        if (part is! ToolResultPart) continue;
        final record = toolCallCache[part.toolCallId];
        final callId = record?.providerCallId;
        if (record == null || callId == null) continue;
        toolResultByCallId[part.toolCallId] = _buildResolvedToolResult(
          record,
          fallbackText: msg.text.isNotEmpty ? msg.text : null,
          attachments: attachments,
        );
      }
    }

    Future<({String fingerprint, List<String> sensitiveToolCallIds})?>
    resolveAndFingerprint(
      List<String> orderedIds, {
      required bool foldOlderProgressWithProviderData,
    }) async {
      final resolved = <ResolvedMessage>[];
      final sensitiveIds = <String>{};
      for (final id in orderedIds) {
        final msg = branchById[id];
        if (msg == null) return null;
        final interrupted =
            msg.role == ChatRole.assistant &&
            (msg.status == MessageStatus.failed ||
                msg.status == MessageStatus.cancelled);
        final isOlderCompletedProgress = progressContext
            .isOlderCompletedProgressTurn(msg);
        final parts = <ResolvedPart>[];
        final missingResults = <ResolvedToolCall, ToolCallRecord>{};

        for (final part in msg.parts) {
          switch (part) {
            case TextPart(:final text, :final kind):
              if (msg.role != ChatRole.tool && text.isNotEmpty) {
                final keepProviderReplay =
                    !foldOlderProgressWithProviderData &&
                    !interrupted &&
                    part.providerData != null;
                if (kind == TextPartKind.progress &&
                    isOlderCompletedProgress &&
                    !keepProviderReplay) {
                  final compact = text.trim().replaceAll(RegExp(r'\s+'), ' ');
                  final brief = compact.length > 48
                      ? '${compact.substring(0, 48)}…'
                      : compact;
                  parts.add(ResolvedText('[阶段进度：$brief]'));
                } else {
                  parts.add(ResolvedText(text));
                }
              }
            case RuntimeContextPart(:final text):
              if (msg.role == ChatRole.system) {
                parts.add(ResolvedText(text));
              }
            case ReasoningPart(:final publicText, :final providerData):
              if (interrupted) break;
              if (publicText.isNotEmpty || providerData != null) {
                parts.add(
                  ResolvedReasoning(publicText, providerData: providerData),
                );
              }
            case ImagePart(:final attachmentId):
              final attachment = attachments[attachmentId];
              if (attachment != null) {
                parts.add(
                  ResolvedText(
                    formatAttachedImageTag(
                      id: attachment.id,
                      name: attachment.name,
                    ),
                  ),
                );
                parts.add(ResolvedImage(attachment));
              }
            case DocumentPart(:final attachmentId):
              final attachment = attachments[attachmentId];
              if (attachment != null && attachment.isAudio) {
                parts.add(ResolvedAudio(attachment));
              } else if (attachment != null && attachment.isVideo) {
                parts.add(ResolvedVideo(attachment));
              } else {
                final text = await _resolveNonImageAttachment(
                  attachment,
                  attachmentTextCache,
                );
                if (text != null) parts.add(ResolvedText(text));
              }
            case ToolCallPart(:final toolCallId):
              final record = toolCallCache[toolCallId];
              final callId = record?.providerCallId;
              if (record == null || callId == null) return null;
              if (_isSensitiveSummaryTool(record)) {
                sensitiveIds.add(record.id);
              }
              final call = ResolvedToolCall(
                recordId: record.id,
                isMcp: record.source?.kind == ToolSourceKind.mcp,
                callId: callId,
                toolName: record.toolName,
                arguments: record.arguments,
                originalArgumentsJson: record.originalArgumentsJson,
              );
              parts.add(call);
              if (!toolResultByCallId.containsKey(toolCallId)) {
                missingResults[call] = record;
              }
            case ToolResultPart(:final toolCallId):
              final record = toolCallCache[toolCallId];
              final result = toolResultByCallId[toolCallId];
              if (record == null || result == null) return null;
              if (_isSensitiveSummaryTool(record)) {
                sensitiveIds.add(record.id);
              }
              parts.add(result);
            case GeneratedUiPart():
              if (msg.role == ChatRole.tool) break;
              final projected = UiHistoryProjector.projectPart(
                part,
                keepFullSource: fullSourceUiMessageIds.contains(msg.id),
              );
              if (projected.isNotEmpty) parts.add(ResolvedText(projected));
            case WritingBlockPart():
              if (msg.role == ChatRole.tool) break;
              final projected = UiHistoryProjector.projectWritingBlock(
                part,
                keepFullSource: fullSourceUiMessageIds.contains(msg.id),
              );
              if (projected.isNotEmpty) parts.add(ResolvedText(projected));
            case UiEventPart():
              if (msg.role == ChatRole.tool) break;
              final projected = UiHistoryProjector.projectUserEvent(part);
              if (projected.isNotEmpty) parts.add(ResolvedText(projected));
            case IncompleteToolCallPart():
            case ProviderPart():
              break;
          }
        }
        if (parts.isEmpty) continue;
        resolved.add(
          ResolvedMessage(
            role: msg.role,
            sourceMessageId: msg.id,
            parts: parts,
            runtimeContextSections: {
              if (msg.role == ChatRole.system)
                for (final part in msg.parts.whereType<RuntimeContextPart>())
                  part.section,
            },
          ),
        );
        if (missingResults.isNotEmpty) {
          resolved.add(
            ResolvedMessage(
              role: ChatRole.tool,
              sourceMessageId: msg.id,
              parts: [
                for (final entry in missingResults.entries)
                  ResolvedToolResult(
                    recordId: entry.value.id,
                    status: entry.value.status.name,
                    closed: !const {
                      ToolCallStatus.prepared,
                      ToolCallStatus.awaitingConfirmation,
                      ToolCallStatus.executing,
                    }.contains(entry.value.status),
                    isUncertainOutcome: entry.value.hasUncertainOutcome,
                    callId: entry.key.callId,
                    artifactIds: entry.value.artifacts,
                    content: toolResultText(
                      entry.value,
                      fallback: '调用未返回完整结果（尚未执行或运行已中断）。',
                    ),
                    isError: entry.value.status != ToolCallStatus.succeeded,
                  ),
              ],
            ),
          );
        }
      }
      final projected = projectToolResultMedia(
        projectVisualToolImages(resolved),
      );
      return (
        fingerprint: const ContextBuilder().fingerprint(projected),
        sensitiveToolCallIds: sensitiveIds.toList(growable: false),
      );
    }

    Future<({Set<String> coveredIds, Set<String> sensitiveToolIds})?>
    validateStructure(ContextSummary summary, Set<String> visited) async {
      if (!visited.add(summary.id) ||
          summary.version != 2 ||
          summary.status != SummaryStatus.completed ||
          summary.text.trim().isEmpty ||
          summary.coveredMessageIds.isEmpty ||
          summary.fingerprint.trim().isEmpty) {
        return null;
      }
      final coveredSet = summary.coveredMessageIds.toSet();
      final matchedInOrder = <String>[];
      for (final id in branchIds) {
        if (coveredSet.contains(id)) matchedInOrder.add(id);
      }
      if (matchedInOrder.length != summary.coveredMessageIds.length) {
        return null;
      }
      for (var i = 0; i < matchedInOrder.length; i++) {
        if (matchedInOrder[i] != summary.coveredMessageIds[i]) return null;
        if (branchById[matchedInOrder[i]]?.wasTemporary ?? false) return null;
      }

      var fpResult = await resolveAndFingerprint(
        matchedInOrder,
        foldOlderProgressWithProviderData: true,
      );
      if (fpResult == null || fpResult.fingerprint != summary.fingerprint) {
        // 若存在带 providerData 的历史进度消息（同模型回放未折叠），尝试保留原进度文本复算一次。
        final hasProviderProgress = matchedInOrder.any((id) {
          final m = branchById[id];
          return m != null &&
              m.parts.any(
                (p) =>
                    p is TextPart &&
                    p.kind == TextPartKind.progress &&
                    p.providerData != null,
              );
        });
        if (!hasProviderProgress) return null;
        fpResult = await resolveAndFingerprint(
          matchedInOrder,
          foldOlderProgressWithProviderData: false,
        );
        if (fpResult == null || fpResult.fingerprint != summary.fingerprint) {
          return null;
        }
      }

      final sensitive = fpResult.sensitiveToolCallIds.toSet();
      final parentId = summary.parentSummaryId;
      if (parentId != null) {
        final parent = summaries.where((s) => s.id == parentId).firstOrNull;
        if (parent == null) return null;
        final parentRes = await validateStructure(parent, visited);
        if (parentRes == null ||
            parentRes.coveredIds.any(coveredSet.contains)) {
          return null;
        }
        coveredSet.addAll(parentRes.coveredIds);
        sensitive.addAll(parentRes.sensitiveToolIds);
      }

      // 覆盖区间不可只涵盖同一工具调用组的一半（对齐 ContextBuilder.coverage 约束）。
      final callMsgByToolId = <String, String>{};
      final resultMsgByToolId = <String, String>{};
      for (final msg in branchMessages) {
        for (final part in msg.parts) {
          if (part is ToolCallPart) {
            callMsgByToolId[part.toolCallId] = msg.id;
          } else if (part is ToolResultPart) {
            resultMsgByToolId[part.toolCallId] = msg.id;
          }
        }
      }
      for (final id in coveredSet) {
        final msg = branchById[id];
        if (msg == null) continue;
        for (final part in msg.parts) {
          if (part is ToolCallPart) {
            final resMsgId = resultMsgByToolId[part.toolCallId];
            if (resMsgId != null && !coveredSet.contains(resMsgId)) {
              return null;
            }
          } else if (part is ToolResultPart) {
            final callMsgId = callMsgByToolId[part.toolCallId];
            if (callMsgId != null && !coveredSet.contains(callMsgId)) {
              return null;
            }
          }
        }
      }

      return (coveredIds: coveredSet, sensitiveToolIds: sensitive);
    }

    var sawLiveAuthRejection = false;
    for (final summary in appliedCandidates) {
      final structured = await validateStructure(summary, <String>{});
      if (structured == null) continue;

      var allToolsAuthorized = true;
      for (final toolId in structured.sensitiveToolIds) {
        final record = await _loadToolCall(toolId, toolCallCache);
        if (record == null) {
          allToolsAuthorized = false;
          break;
        }
        final fallbackMsg = record.resultMessageId == null
            ? null
            : branchById[record.resultMessageId!];
        final authorized = await _isToolRecordStillAuthorized(
          record,
          fallbackText: fallbackMsg?.text.isNotEmpty == true
              ? fallbackMsg!.text
              : null,
          currentConversationId: currentConversationId,
          currentAssistantId: currentAssistantId,
          currentProjectId: currentProjectId,
          accessScope: accessScope,
          isConversationAuthorized: isConversationAuthorized,
          toolCallCache: toolCallCache,
          visitedSources: <String>{},
        );
        if (!authorized) {
          allToolsAuthorized = false;
          break;
        }
      }
      if (!allToolsAuthorized) {
        sawLiveAuthRejection = true;
        continue;
      }
      return _SummaryValidationResult(
        summary: summary,
        coveredIds: structured.coveredIds,
        sensitiveToolCallIds: structured.sensitiveToolIds.toList(
          growable: false,
        ),
        rejectedByLiveAuthOnly: false,
      );
    }

    return _SummaryValidationResult(
      summary: null,
      coveredIds: const {},
      sensitiveToolCallIds: const [],
      rejectedByLiveAuthOnly: sawLiveAuthRejection,
    );
  }

  Future<ToolCallRecord?> _loadToolCall(
    String id,
    Map<String, ToolCallRecord?> cache,
  ) async {
    if (cache.containsKey(id)) return cache[id];
    final row = await (db.select(
      db.toolCalls,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    final record = row == null ? null : toolCallFromRow(row);
    cache[id] = record;
    return record;
  }

  Future<void> _preloadToolCalls(
    Set<String> ids,
    Map<String, ToolCallRecord?> cache,
  ) async {
    final missing = [
      for (final id in ids)
        if (!cache.containsKey(id)) id,
    ];
    if (missing.isEmpty) return;
    final rows = await (db.select(
      db.toolCalls,
    )..where((t) => t.id.isIn(missing))).get();
    for (final row in rows) {
      cache[row.id] = toolCallFromRow(row);
    }
    for (final id in missing) {
      cache.putIfAbsent(id, () => null);
    }
  }

  Future<Map<String, Attachment>> _loadAttachmentsByIds(Set<String> ids) async {
    if (ids.isEmpty) return const {};
    final rows = await (db.select(
      db.attachments,
    )..where((t) => t.id.isIn(ids))).get();
    return {for (final row in rows) row.id: attachmentFromRow(row)};
  }

  Future<bool> _isToolRecordStillAuthorized(
    ToolCallRecord record, {
    String? fallbackText,
    required String currentConversationId,
    required String? currentAssistantId,
    required String? currentProjectId,
    required MemoryAccessScope accessScope,
    required ConversationRecallAuthorizer isConversationAuthorized,
    required Map<String, ToolCallRecord?> toolCallCache,
    required Set<String> visitedSources,
  }) async {
    if (record.source?.kind == ToolSourceKind.mcp) return true;
    final name = record.toolName;
    final content = record.result ?? fallbackText;
    if (_summaryMemoryToolNames.contains(name)) {
      if (accessScope == MemoryAccessScope.none) return false;
      if (content == null || content.isEmpty) return true;
      if (name == 'read_memory') {
        return !_summaryReadMemoryExceedsScope(
          content,
          accessScope,
          assistantId: currentAssistantId,
          projectId: currentProjectId,
        );
      }
      return !_summaryMemoryMutationExceedsScope(
        content,
        accessScope,
        assistantId: currentAssistantId,
        projectId: currentProjectId,
      );
    }
    if (_summaryCrossConvToolNames.contains(name)) {
      final extracted = _extractSummaryReferencedConversations(
        name,
        content ?? '',
        record.arguments,
      );
      if (extracted.unverifiable) return false;
      for (final targetId in extracted.ids) {
        final row = await (db.select(
          db.conversations,
        )..where((t) => t.id.equals(targetId))).getSingleOrNull();
        if (row == null) return false;
        final conv = conversationFromRow(row);
        if (targetId == currentConversationId) {
          if (conv.isTemporary) return false;
          continue;
        }
        final allowed = await isConversationAuthorized(
          conv,
          requireCrossConversationSearch: false,
        );
        if (!allowed) return false;
      }
      return true;
    }
    if (name == 'read_history') {
      final decoded = _tryDecodeJsonMap(content);
      if (decoded == null || decoded['historicalData'] != true) return true;
      final sourceId =
          decoded['sourceId'] is String &&
              (decoded['sourceId'] as String).trim().isNotEmpty
          ? (decoded['sourceId'] as String).trim()
          : (record.arguments['sourceId'] is String &&
                    (record.arguments['sourceId'] as String).trim().isNotEmpty
                ? (record.arguments['sourceId'] as String).trim()
                : null);
      if (sourceId == null || !visitedSources.add(sourceId)) return false;
      final underlyingTool = await _loadToolCall(sourceId, toolCallCache);
      if (underlyingTool != null) {
        return _isToolRecordStillAuthorized(
          underlyingTool,
          currentConversationId: currentConversationId,
          currentAssistantId: currentAssistantId,
          currentProjectId: currentProjectId,
          accessScope: accessScope,
          isConversationAuthorized: isConversationAuthorized,
          toolCallCache: toolCallCache,
          visitedSources: visitedSources,
        );
      }
      final msgRow = await (db.select(
        db.messages,
      )..where((t) => t.id.equals(sourceId))).getSingleOrNull();
      if (msgRow != null) {
        final msg = messageFromRow(msgRow);
        for (final part in msg.parts.whereType<ToolResultPart>()) {
          final tr = await _loadToolCall(part.toolCallId, toolCallCache);
          if (tr == null) return false;
          if (!await _isToolRecordStillAuthorized(
            tr,
            fallbackText: msg.text,
            currentConversationId: currentConversationId,
            currentAssistantId: currentAssistantId,
            currentProjectId: currentProjectId,
            accessScope: accessScope,
            isConversationAuthorized: isConversationAuthorized,
            toolCallCache: toolCallCache,
            visitedSources: visitedSources,
          )) {
            return false;
          }
        }
        return true;
      }
      final inner = decoded['content'] is String
          ? _tryDecodeJsonMap(decoded['content'] as String)
          : null;
      return inner != null && inner['type'] == 'generated_ui';
    }
    return true;
  }
}

/// 用 SQLite 递归 CTE 从 `headMessageId` 回溯当前活跃分支消息（按从旧到新正序返回，避免拉取废弃分支）。
Future<List<MessageRow>> loadActiveBranchRows(
  AppDatabase db, {
  required String conversationId,
  required String? headMessageId,
  int maxDepth = 128,
}) async {
  if (headMessageId == null || headMessageId.isEmpty || maxDepth <= 0) {
    return const [];
  }
  final depthLimit = maxDepth - 1;
  final rows = await db
      .customSelect(
        'WITH RECURSIVE active_branch(id, parent_id, depth) AS ('
        '  SELECT m.id, m.parent_id, 0 '
        '  FROM messages m '
        '  WHERE m.id = ? AND m.conversation_id = ? '
        '  UNION ALL '
        '  SELECT p.id, p.parent_id, ab.depth + 1 '
        '  FROM messages p '
        '  JOIN active_branch ab ON p.id = ab.parent_id '
        '  WHERE p.conversation_id = ? '
        '    AND p.id != ab.id '
        '    AND ab.depth < ? '
        ') '
        'SELECT '
        '  m.id, '
        '  m.conversation_id, '
        '  m.parent_id, '
        '  m.branch_id, '
        '  m.run_id, '
        '  m.role, '
        '  m.status, '
        '  m.parts_json, '
        '  m.model_label, '
        '  m.thinking_duration_ms, '
        '  m.was_temporary, '
        '  m.created_at '
        'FROM active_branch ab '
        'JOIN messages m ON m.id = ab.id '
        'ORDER BY ab.depth DESC '
        'LIMIT ?',
        variables: [
          Variable.withString(headMessageId),
          Variable.withString(conversationId),
          Variable.withString(conversationId),
          Variable.withInt(depthLimit),
          Variable.withInt(maxDepth),
        ],
        readsFrom: {db.messages},
      )
      .get();
  if (rows.isEmpty) return const [];
  final mapped = <MessageRow>[];
  final seen = <String>{};
  for (final row in rows) {
    final msgRow = db.messages.map(row.data);
    if (seen.add(msgRow.id)) {
      mapped.add(msgRow);
    }
  }
  return mapped;
}

/// 读取当前库中全部遗忘抑制记录（供跨会话概览、全文搜索与有界回读统一过滤使用）。
Future<List<MemorySuppression>> loadAllMemorySuppressions(
  AppDatabase db,
) async {
  final rows = await (db.select(
    db.memorySuppressions,
  )..orderBy([(t) => OrderingTerm.desc(t.createdAt)])).get();
  if (rows.isEmpty) return const [];
  return [for (final r in rows) _decodeSuppressionRow(r)];
}

/// 判断给定文本或来源消息 ID 是否命中当前作用域生效的遗忘抑制记录。
///
/// 采用与 `MemoryGovernanceX` / `MemoryRepository.findMatchingSuppressionsTx` 一致的
/// 指纹、来源消息 ID 与语义词元召回口径，并避免单字通用应答（如「好的」）误触发抑制。
bool isContentSuppressed({
  required String text,
  Iterable<String> sourceMessageIds = const [],
  required List<MemorySuppression> suppressions,
  String? currentAssistantId,
  String? currentProjectId,
  String? targetAssistantId,
  String? targetProjectId,
}) {
  if (suppressions.isEmpty) return false;
  final trimmed = text.trim();
  if (trimmed.isEmpty && sourceMessageIds.isEmpty) return false;

  final candidateFingerprint = trimmed.isEmpty
      ? ''
      : suppressionFingerprintFor(trimmed);
  final candidateTokens = trimmed.isEmpty
      ? const <String>{}
      : extractSemanticTokens(trimmed);
  final candidateSources = {
    for (final id in sourceMessageIds)
      if (id.trim().isNotEmpty) id.trim(),
  };

  for (final item in suppressions) {
    final scopeApplies = switch (item.scopeType) {
      MemoryScopeType.global => true,
      MemoryScopeType.assistant =>
        item.ownerId != null &&
            (item.ownerId == currentAssistantId ||
                item.ownerId == targetAssistantId),
      MemoryScopeType.project =>
        item.ownerId != null &&
            (item.ownerId == currentProjectId ||
                item.ownerId == targetProjectId),
    };
    if (!scopeApplies) continue;

    if (candidateFingerprint.isNotEmpty &&
        item.fingerprint == candidateFingerprint) {
      return true;
    }

    final itemKeywords = item.keywords.toSet();
    final common = _countCommonTokens(candidateTokens, itemKeywords);
    final keywordRecall = itemKeywords.isEmpty
        ? 0.0
        : common / itemKeywords.length;
    final hasSourceOverlap =
        candidateSources.isNotEmpty &&
        item.sourceMessageIds.any(candidateSources.contains);

    if (hasSourceOverlap && (keywordRecall >= 0.25 || itemKeywords.isEmpty)) {
      return true;
    }
    if (keywordRecall >= 0.55) {
      return true;
    }
    // 候选片段本身较短但高度重合遗忘事实核心词元（至少 3 个词元且占比 >= 75%）同样拦截。
    if (candidateTokens.length >= 3 &&
        common >= 3 &&
        common / candidateTokens.length >= 0.75) {
      return true;
    }
  }
  return false;
}

/// 从结构化 8 段摘要中按优先级提取目标、决策/修正、完成结果与待办要点；
/// 非结构化自由摘要在超长时兼顾开头与结尾结论，避免粗暴截断前 240 字丢掉结论。
String extractStructuredSummaryExcerpt(String rawText, {int maxRunes = 320}) {
  final trimmed = rawText.trim();
  if (trimmed.isEmpty) return '';
  final sections = _parseStructuredSummarySections(trimmed);
  if (sections.length < 2) {
    return _compactWithConclusion(trimmed, maxRunes);
  }

  // 优先级：最近修正/约束与关键决策 > 当前目标 > 已完成与待办 > 下一步 > 对象版本 > 警示项。
  const priorityOrder = [
    '已确认约束与最近修正',
    '阻塞与关键决策',
    '当前目标',
    '已完成与待办',
    '下一步',
    '当前对象与版本',
    '已取消事项',
    '状态不明的外部操作',
  ];

  final activeSections = <({String key, String body})>[];
  for (final key in priorityOrder) {
    final body = sections[key];
    if (body == null || _isTrivialEmptySection(body)) continue;
    activeSections.add((key: key, body: body));
  }
  if (activeSections.isEmpty) {
    return _compactWithConclusion(trimmed, maxRunes);
  }

  final parts = <String>[];
  var remaining = maxRunes;
  for (var i = 0; i < activeSections.length && remaining >= 24; i++) {
    final sec = activeSections[i];
    final leftCount = activeSections.length - i;
    final prefix = '[${sec.key}] ';
    final prefixRunes = prefix.runes.length + (parts.isEmpty ? 0 : 1);
    if (remaining <= prefixRunes + 8) break;
    // 前 4 个高优先级段落分配更高单段份额，保证决定/修正/结论完整呈现。
    final fairShare = ((remaining - prefixRunes) / leftCount).ceil();
    final targetBodyRunes = i < 4
        ? math.min(remaining - prefixRunes, math.max(fairShare, 72))
        : math.min(remaining - prefixRunes, math.max(fairShare, 40));
    final body = compactDigestLine(sec.body, targetBodyRunes);
    if (body.isEmpty) continue;
    parts.add('$prefix$body');
    remaining -= prefixRunes + body.runes.length;
  }

  if (parts.isEmpty) {
    return _compactWithConclusion(trimmed, maxRunes);
  }
  return parts.join('；');
}

/// 压缩文本为单行并按 rune 边界安全截断，避免切碎 UTF-16 代理对。
String compactDigestLine(String raw, int maxRunes) {
  final single = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (maxRunes <= 0) return '';
  final runes = single.runes.toList(growable: false);
  if (runes.length <= maxRunes) return single;
  if (maxRunes <= 1) return '…';
  return '${String.fromCharCodes(runes.take(maxRunes - 1))}…';
}

/// 判断文本是否包含明确更正/改选/推翻旧决定的信号。
bool hasDigestCorrectionCue(String text) =>
    _correctionCuePattern.hasMatch(text);

/// 判断文本是否包含明确决定、完成结果或待办信号。
bool hasDigestDecisionOrOutcomeCue(String text) =>
    _decisionOutcomeCuePattern.hasMatch(text);

// --- 内部辅助实现 ---

const _summaryMemoryToolNames = {
  'read_memory',
  'write_memory',
  'update_memory',
  'delete_memory',
};

const _summaryCrossConvToolNames = {'search_history', 'read_conversation'};

bool _isSensitiveSummaryTool(ToolCallRecord record) {
  if (record.source?.kind == ToolSourceKind.mcp) return false;
  return _summaryMemoryToolNames.contains(record.toolName) ||
      _summaryCrossConvToolNames.contains(record.toolName) ||
      record.toolName == 'read_history';
}

class _CacheLookupResult {
  const _CacheLookupResult.hit(ConversationDigestRecord this.hit)
    : skipWriteBack = false;

  const _CacheLookupResult.miss({this.skipWriteBack = false}) : hit = null;

  final ConversationDigestRecord? hit;
  final bool skipWriteBack;
}

class _SummaryValidationResult {
  const _SummaryValidationResult({
    required this.summary,
    required this.coveredIds,
    required this.sensitiveToolCallIds,
    required this.rejectedByLiveAuthOnly,
  });

  const _SummaryValidationResult.none()
    : summary = null,
      coveredIds = const {},
      sensitiveToolCallIds = const [],
      rejectedByLiveAuthOnly = false;

  final ContextSummary? summary;
  final Set<String> coveredIds;
  final List<String> sensitiveToolCallIds;
  final bool rejectedByLiveAuthOnly;
}

class _CachedTailEnvelope {
  const _CachedTailEnvelope({
    required this.messageCount,
    required this.appliedSummarySig,
    required this.sensitiveToolCallIds,
    required this.tailEntries,
  });

  final int messageCount;
  final String appliedSummarySig;
  final List<String> sensitiveToolCallIds;
  final List<DigestTailEntry> tailEntries;

  String encode() => jsonEncode({
    'v': 1,
    'mc': messageCount,
    'as': appliedSummarySig,
    if (sensitiveToolCallIds.isNotEmpty) 'st': sensitiveToolCallIds,
    'tail': [for (final e in tailEntries) e.toJson()],
  });

  static _CachedTailEnvelope? decode(String raw) {
    if (raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic> || decoded['v'] != 1) return null;
      final tailRaw = decoded['tail'];
      final entries = <DigestTailEntry>[];
      if (tailRaw is List) {
        for (final item in tailRaw) {
          if (item is Map) {
            final parsed = DigestTailEntry.fromJson(
              Map<String, dynamic>.from(item),
            );
            if (parsed != null) entries.add(parsed);
          }
        }
      }
      final sensitiveRaw = decoded['st'];
      final sensitive = [
        if (sensitiveRaw is List)
          for (final id in sensitiveRaw)
            if (id is String && id.isNotEmpty) id,
      ];
      return _CachedTailEnvelope(
        messageCount: (decoded['mc'] as num?)?.toInt() ?? entries.length,
        appliedSummarySig: decoded['as'] as String? ?? '',
        sensitiveToolCallIds: sensitive,
        tailEntries: entries,
      );
    } on FormatException {
      return null;
    }
  }
}

class _ProgressProjectionContext {
  const _ProgressProjectionContext({
    required this.answeredRunIds,
    required this.completedAssistantTailIds,
    required this.latestAnsweredRunId,
  });

  factory _ProgressProjectionContext.fromBranch(List<ChatMessage> messages) {
    final answeredRunIds = <String>{};
    final completedAssistantTailIds = <String>{};
    for (var i = messages.length - 1; i >= 0; i--) {
      final m = messages[i];
      if (m.role != ChatRole.assistant) continue;
      final hasAnswer = m.parts.any(
        (p) =>
            p is TextPart &&
            p.kind == TextPartKind.answer &&
            p.text.trim().isNotEmpty,
      );
      if (hasAnswer && m.runId != null) {
        answeredRunIds.add(m.runId!);
      }
      if (completedAssistantTailIds.length < 2) {
        completedAssistantTailIds.add(m.id);
      }
    }
    final latestAnsweredRunId = messages.reversed
        .where(
          (m) =>
              m.role == ChatRole.assistant &&
              m.runId != null &&
              answeredRunIds.contains(m.runId),
        )
        .map((m) => m.runId)
        .firstOrNull;
    return _ProgressProjectionContext(
      answeredRunIds: answeredRunIds,
      completedAssistantTailIds: completedAssistantTailIds,
      latestAnsweredRunId: latestAnsweredRunId,
    );
  }

  final Set<String> answeredRunIds;
  final Set<String> completedAssistantTailIds;
  final String? latestAnsweredRunId;

  bool isOlderCompletedProgressTurn(ChatMessage msg) =>
      msg.role == ChatRole.assistant &&
      !completedAssistantTailIds.contains(msg.id) &&
      msg.runId != null &&
      msg.runId != latestAnsweredRunId &&
      answeredRunIds.contains(msg.runId);
}

Set<String> _computeFullSourceUiMessageIds(List<ChatMessage> messages) {
  final uiAssistantIds = [
    for (final message in messages)
      if (message.role == ChatRole.assistant &&
          message.parts.any(
            (p) => p is GeneratedUiPart || p is WritingBlockPart,
          ))
        message.id,
  ];
  if (uiAssistantIds.length <=
      UiHistoryProjector.defaultFullSourceTailAssistants) {
    return uiAssistantIds.toSet();
  }
  return uiAssistantIds
      .sublist(
        uiAssistantIds.length -
            UiHistoryProjector.defaultFullSourceTailAssistants,
      )
      .toSet();
}

ResolvedToolResult _buildResolvedToolResult(
  ToolCallRecord record, {
  required String? fallbackText,
  required Map<String, Attachment> attachments,
}) {
  final hasImages =
      (record.source?.kind != ToolSourceKind.mcp &&
          const {
            'read_file',
            'video_read',
            'generate_image',
            'browser',
            'delegate_task',
          }.contains(record.toolName)) ||
      visualOperationTools.contains(record.toolName) ||
      record.source?.kind == ToolSourceKind.mcp;
  final hasMedia =
      (record.source?.kind != ToolSourceKind.mcp &&
          const {
            'read_file',
            'video_read',
            'delegate_task',
            'generate_video',
          }.contains(record.toolName)) ||
      record.source?.kind == ToolSourceKind.mcp;
  return ResolvedToolResult(
    recordId: record.id,
    status: record.status.name,
    closed: !const {
      ToolCallStatus.prepared,
      ToolCallStatus.awaitingConfirmation,
      ToolCallStatus.executing,
    }.contains(record.status),
    isUncertainOutcome: record.hasUncertainOutcome,
    callId: record.providerCallId!,
    visualImageTurnId:
        record.source?.kind != ToolSourceKind.mcp &&
            (visualOperationTools.contains(record.toolName) ||
                record.toolName == 'browser')
        ? record.assistantMessageId
        : null,
    images: hasImages
        ? [
            for (final id in record.artifacts)
              if (attachments[id]?.isImage == true) attachments[id]!,
          ]
        : const [],
    audios: hasMedia
        ? [
            for (final id in record.artifacts)
              if (attachments[id]?.isAudio == true) attachments[id]!,
          ]
        : const [],
    videos: hasMedia
        ? [
            for (final id in record.artifacts)
              if (attachments[id]?.isVideo == true) attachments[id]!,
          ]
        : const [],
    content: toolResultText(record, fallback: fallbackText),
    artifactIds: record.artifacts,
    isError: record.status != ToolCallStatus.succeeded,
  );
}

Future<String?> _resolveNonImageAttachment(
  Attachment? attachment,
  Map<String, String?> cache,
) async {
  if (attachment == null) return null;
  if (cache.containsKey(attachment.id)) return cache[attachment.id];
  if (attachment.isPathReference) {
    final tag = attachment.isVideo
        ? 'attached_video'
        : attachment.isAudio
        ? 'attached_audio'
        : 'attached_file';
    final sizeLabel = _formatAttachmentSize(attachment.size);
    final value =
        '<$tag name="${_xmlEscape(attachment.name)}" '
        'path="${_xmlEscape(attachment.localPath)}" '
        'mime="${_xmlEscape(attachment.mimeType)}" '
        'size="$sizeLabel" />';
    cache[attachment.id] = value;
    return value;
  }
  final error = attachment.extractionError;
  if (error != null) {
    final value = '【附件「${attachment.name}」未能提取文字：$error】';
    cache[attachment.id] = value;
    return value;
  }
  final path = attachment.extractedTextPath ?? attachment.localPath;
  try {
    final content = await File(path).readAsString();
    cache[attachment.id] = content;
    return content;
  } on FileSystemException {
    final value = '【附件「${attachment.name}」无法读取】';
    cache[attachment.id] = value;
    return value;
  } on FormatException {
    final value = '【附件「${attachment.name}」不是可读取的 UTF-8 文本】';
    cache[attachment.id] = value;
    return value;
  }
}

String _xmlEscape(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('"', '&quot;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');

String _formatAttachmentSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

Set<String> _collectMessageAttachmentIds(List<ChatMessage> messages) {
  final ids = <String>{};
  for (final msg in messages) {
    for (final part in msg.parts) {
      if (part is ImagePart) {
        ids.add(part.attachmentId);
      } else if (part is DocumentPart) {
        ids.add(part.attachmentId);
      }
    }
  }
  return ids;
}

/// 从活跃分支末尾向前选取有效消息，再按时间正序返回（根治正向截断丢末尾 3 条问题）。
({List<DigestTailEntry> entries, List<ChatMessage> messages})
_selectTailVerbatimEntries(
  List<({ChatMessage message, String text})> visibleMessages, {
  required int maxEntries,
}) {
  if (visibleMessages.isEmpty || maxEntries <= 0) {
    return (entries: const [], messages: const []);
  }
  final selectedReversed = <({ChatMessage message, DigestTailEntry entry})>[];
  for (final item in visibleMessages.reversed) {
    final compact = compactDigestLine(
      item.text,
      ConversationDigestCache._maxStoredTailEntryRunes,
    );
    if (compact.isEmpty) continue;
    selectedReversed.add((
      message: item.message,
      entry: DigestTailEntry(
        messageId: item.message.id,
        role: item.message.role,
        text: compact,
        postSummary: false,
        isCorrection: hasDigestCorrectionCue(compact),
        isDecisionOrOutcome: hasDigestDecisionOrOutcomeCue(compact),
      ),
    ));
    if (selectedReversed.length >= maxEntries) break;
  }
  final ordered = selectedReversed.reversed.toList(growable: false);
  return (
    entries: [for (final item in ordered) item.entry],
    messages: [for (final item in ordered) item.message],
  );
}

/// 提取摘要覆盖边界之后的未压缩有效消息：
/// 末尾向前选取、优先保留更正/决定/结果/待办，去重与摘要高度重复的非更正消息，并按时间正序返回。
List<DigestTailEntry> _selectPostSummaryTailEntries(
  List<({ChatMessage message, String text})> postVisible, {
  required String summaryExcerpt,
  required int maxEntries,
}) {
  if (postVisible.isEmpty || maxEntries <= 0) return const [];
  final normSummary = _normalizeCompact(summaryExcerpt);
  final candidates = <DigestTailEntry>[];

  for (final item in postVisible) {
    final compact = compactDigestLine(
      item.text,
      ConversationDigestCache._maxStoredTailEntryRunes,
    );
    if (compact.isEmpty) continue;
    final isCorrection = hasDigestCorrectionCue(compact);
    final isKey = isCorrection || hasDigestDecisionOrOutcomeCue(compact);
    if (!isCorrection &&
        _isRedundantWithSummary(compact, summaryExcerpt, normSummary)) {
      continue;
    }
    candidates.add(
      DigestTailEntry(
        messageId: item.message.id,
        role: item.message.role,
        text: compact,
        postSummary: true,
        isCorrection: isCorrection,
        isDecisionOrOutcome: isKey,
      ),
    );
  }
  if (candidates.length <= maxEntries) return candidates;

  // 超出条目上限时：固定保留最新 2 条（通常为最新用户原话与助手确认），其余名额优先给更正与决定/结果。
  final pickedIndices = <int>{};
  for (
    var i = candidates.length - 1;
    i >= 0 && pickedIndices.length < math.min(2, maxEntries);
    i--
  ) {
    pickedIndices.add(i);
  }
  for (
    var i = candidates.length - 1;
    i >= 0 && pickedIndices.length < maxEntries;
    i--
  ) {
    if (candidates[i].isCorrection) pickedIndices.add(i);
  }
  for (
    var i = candidates.length - 1;
    i >= 0 && pickedIndices.length < maxEntries;
    i--
  ) {
    if (candidates[i].isDecisionOrOutcome) pickedIndices.add(i);
  }
  for (
    var i = candidates.length - 1;
    i >= 0 && pickedIndices.length < maxEntries;
    i--
  ) {
    pickedIndices.add(i);
  }
  final sortedIndices = pickedIndices.toList()..sort();
  return [for (final idx in sortedIndices) candidates[idx]];
}

bool _isRedundantWithSummary(
  String candidateText,
  String summaryExcerpt,
  String normSummary,
) {
  if (normSummary.isEmpty) return false;
  final normCand = _normalizeCompact(candidateText);
  if (normCand.length >= 8 && normSummary.contains(normCand)) {
    return true;
  }
  return lexicalSemanticSimilarity(candidateText, summaryExcerpt) >= 0.72;
}

String _normalizeCompact(String raw) =>
    raw.toLowerCase().replaceAll(RegExp(r'[\s，。；：、！？,.!?;:\-\[\]()（）]+'), '');

List<DigestTailEntry> _filterSuppressedTailEntries(
  List<DigestTailEntry> entries, {
  required List<MemorySuppression> suppressions,
  required String? currentAssistantId,
  required String? currentProjectId,
  required String? targetAssistantId,
  required String? targetProjectId,
}) {
  if (entries.isEmpty || suppressions.isEmpty) return entries;
  return [
    for (final e in entries)
      if (!isContentSuppressed(
        text: e.text,
        sourceMessageIds: [e.messageId],
        suppressions: suppressions,
        currentAssistantId: currentAssistantId,
        currentProjectId: currentProjectId,
        targetAssistantId: targetAssistantId,
        targetProjectId: targetProjectId,
      ))
        e,
  ];
}

ContextSummary? _summaryFromRow(ContextSummaryRow r) {
  try {
    final checkpoint = jsonDecode(r.checkpointJson) as Map<String, dynamic>;
    return ContextSummary(
      id: r.id,
      conversationId: r.conversationId,
      runId: r.runId,
      branchEndId: r.branchEndId,
      coveredMessageIds: (jsonDecode(r.coveredIdsJson) as List).cast<String>(),
      fingerprint: r.fingerprint,
      sourceModel: r.sourceModel,
      version: r.version,
      status: SummaryStatus.values.byName(r.status),
      text: r.content,
      createdAt: r.createdAt,
      parentSummaryId: checkpoint['parentSummaryId'] as String?,
      jobId: checkpoint['summaryJobId'] as String?,
      firstKeptMessageId: checkpoint['firstKeptMessageId'] as String?,
      sourceGeneration: checkpoint['sourceGeneration'] as String? ?? 'original',
      resultingGeneration: checkpoint['resultingGeneration'] as String?,
      adoption: SummaryAdoption.values.byName(
        checkpoint['adoption'] as String? ?? 'pending',
      ),
      beforeTokens: checkpoint['beforeTokens'] as int?,
      afterTokens: checkpoint['afterTokens'] as int?,
      targetTokens: checkpoint['targetTokens'] as int?,
      reason: checkpoint['reason'] as String?,
      taskStateCheckpoint: checkpoint['taskState'] is Map
          ? Map<String, dynamic>.from(checkpoint['taskState'] as Map)
          : null,
    );
  } on Object {
    return null;
  }
}

String _appliedSummariesSignature(List<ContextSummary> summaries) {
  final applied = [
    for (final s in summaries)
      if (s.adoption == SummaryAdoption.applied)
        '${s.id}:${s.status.name}:${s.version}:${s.fingerprint}:${s.text.length}',
  ];
  if (applied.isEmpty) return '';
  return sha256
      .convert(utf8.encode(applied.join('|')))
      .toString()
      .substring(0, 24);
}

Set<String> _collectSummaryChainCoveredIds(
  ContextSummary summary,
  List<ContextSummary> summaries,
) {
  final ids = <String>{};
  final visited = <String>{};
  ContextSummary? cursor = summary;
  while (cursor != null && visited.add(cursor.id)) {
    ids.addAll(cursor.coveredMessageIds);
    final parentId = cursor.parentSummaryId;
    cursor = parentId == null
        ? null
        : summaries.where((s) => s.id == parentId).firstOrNull;
  }
  return ids;
}

MemorySuppression _decodeSuppressionRow(MemorySuppressionRow r) {
  List<String> decodeList(String raw) {
    if (raw.isEmpty || raw == '[]') return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return [
          for (final item in decoded)
            if (item is String) item,
        ];
      }
    } on FormatException {
      return const [];
    }
    return const [];
  }

  return MemorySuppression(
    id: r.id,
    scopeType: MemoryScopeType.fromName(r.scopeType),
    ownerId: r.ownerId,
    fingerprint: r.fingerprint,
    topicLabel: r.topicLabel,
    keywords: decodeList(r.keywordsJson),
    sourceMessageIds: decodeList(r.sourceMessageIdsJson),
    createdAt: r.createdAt,
  );
}

int _countCommonTokens(Set<String> a, Set<String> b) {
  if (a.isEmpty || b.isEmpty) return 0;
  var count = 0;
  for (final token in a) {
    if (b.contains(token)) count++;
  }
  return count;
}

Map<String, String> _parseStructuredSummarySections(String raw) {
  final result = <String, StringBuffer>{};
  String? currentKey;

  for (final rawLine in raw.split(RegExp(r'\r?\n'))) {
    final line = rawLine.trim();
    if (line.isEmpty) continue;
    final headerMatch = _matchSummarySectionHeader(line);
    if (headerMatch != null) {
      currentKey = headerMatch.canonicalKey;
      final buf = result.putIfAbsent(currentKey, StringBuffer.new);
      if (headerMatch.inlineBody.isNotEmpty) {
        if (buf.isNotEmpty) buf.write('；');
        buf.write(headerMatch.inlineBody);
      }
    } else if (currentKey != null) {
      final cleaned = line.replaceFirst(RegExp(r'^[-*•]\s+'), '').trim();
      if (cleaned.isEmpty) continue;
      final buf = result[currentKey]!;
      if (buf.isNotEmpty) buf.write('；');
      buf.write(cleaned);
    }
  }

  return {
    for (final entry in result.entries)
      if (entry.value.toString().trim().isNotEmpty)
        entry.key: entry.value.toString().trim(),
  };
}

({String canonicalKey, String inlineBody})? _matchSummarySectionHeader(
  String line,
) {
  var stripped = line
      .replaceFirst(RegExp(r'^#{1,6}\s*'), '')
      .replaceFirst(RegExp(r'^(?:\d+[.、)）]|[-*•])\s*'), '')
      .trim();
  stripped = stripped.replaceAll('**', '').replaceAll('__', '').trim();

  for (final entry in _summarySectionAliases.entries) {
    for (final alias in entry.value) {
      if (stripped == alias) {
        return (canonicalKey: entry.key, inlineBody: '');
      }
      if (stripped.startsWith('$alias：') || stripped.startsWith('$alias:')) {
        final body = stripped.substring(alias.length + 1).trim();
        return (canonicalKey: entry.key, inlineBody: body);
      }
    }
  }
  return null;
}

const Map<String, List<String>> _summarySectionAliases = {
  '当前目标': ['当前目标', '核心目标', '目标'],
  '当前对象与版本': ['当前对象与版本', '当前对象', '对象与版本'],
  '已确认约束与最近修正': ['已确认约束与最近修正', '已确认约束', '最近修正', '约束与修正'],
  '已完成与待办': ['已完成与待办', '进展与待办', '已完成', '待办'],
  '已取消事项': ['已取消事项', '已取消'],
  '状态不明的外部操作': ['状态不明的外部操作', '状态不明'],
  '阻塞与关键决策': ['阻塞与关键决策', '关键决策', '关键结论', '决策与结论', '决策', '结论'],
  '下一步': ['下一步', '后续步骤', '后续计划'],
};

bool _isTrivialEmptySection(String body) {
  final normalized = body.trim().toLowerCase().replaceAll(
    RegExp(r'[。.;；:：\-\s]'),
    '',
  );
  return normalized.isEmpty ||
      const {'无', '暂无', '没有', '无变化', 'none', 'na', 'n/a'}.contains(normalized);
}

String _compactWithConclusion(String raw, int maxRunes) {
  final single = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
  final runes = single.runes.toList(growable: false);
  if (runes.length <= maxRunes) return single;
  if (maxRunes <= 24) return compactDigestLine(single, maxRunes);
  // 自由文本超长时保留前 65% 主干 + 后 30% 结论，防止截断尾部最终结论。
  final headCount = ((maxRunes - 3) * 0.65).floor();
  final tailCount = (maxRunes - 3) - headCount;
  final head = String.fromCharCodes(runes.take(headCount)).trimRight();
  final tail = String.fromCharCodes(runes.sublist(runes.length - tailCount))
      .trimLeft();
  return '$head … $tail';
}

final _correctionCuePattern = RegExp(
  r'(改成|改选|改用|改为|换成|换用|不再使用|不再用|不用.{0,12}改|放弃.{0,12}改'
  r'|更正|纠正|修正|推翻|作废|改方案|最新决定|重新决定|改主意|撤销原方案'
  r'|\b(?:instead|switch\s+to|changed?\s+to|no\s+longer|override|actually\s+use)\b)',
  caseSensitive: false,
);

final _decisionOutcomeCuePattern = RegExp(
  r'(决定|确定|拍板|采用|定为|最终|结论|确认|已完成|完成了|已修复|已合并|搞定|通过|待办|下一步|接下来|计划'
  r'|\b(?:decided|confirmed|done|completed|next\s+step|todo)\b)',
  caseSensitive: false,
);

// --- 摘要内嵌工具权限校验辅助 ---

Map<String, dynamic>? _tryDecodeJsonMap(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  try {
    final decoded = jsonDecode(raw);
    return decoded is Map<String, dynamic> ? decoded : null;
  } on FormatException {
    return null;
  }
}

bool _summaryScopeOwnerAllowed(
  String? scope,
  String? ownerId,
  MemoryAccessScope allowed, {
  required String? assistantId,
  required String? projectId,
}) => switch (scope) {
  'global' => allowed.allowsGlobal && (ownerId == null || ownerId.isEmpty),
  'assistant' =>
    allowed.allowsAssistant &&
        assistantId != null &&
        ownerId != null &&
        ownerId == assistantId,
  'project' =>
    allowed.allowsProject &&
        projectId != null &&
        ownerId != null &&
        ownerId == projectId,
  _ => false,
};

bool _summaryReadMemoryExceedsScope(
  String raw,
  MemoryAccessScope allowed, {
  required String? assistantId,
  required String? projectId,
}) {
  final headerPattern = RegExp(r'\[记忆 [^\]]+；范围 ([^；\]]+)');
  final matches = headerPattern.allMatches(raw).toList();
  for (final match in matches) {
    final label = match.group(1)?.trim() ?? '';
    if (label == '全局') {
      if (!allowed.allowsGlobal) return true;
    } else if (label.startsWith('项目:')) {
      final owner = label.substring('项目:'.length).trim();
      if (!allowed.allowsProject ||
          owner.isEmpty ||
          projectId == null ||
          owner != projectId) {
        return true;
      }
    } else if (label.isNotEmpty) {
      if (!allowed.allowsAssistant ||
          label == '助手' ||
          assistantId == null ||
          label != assistantId) {
        return true;
      }
    } else {
      return true;
    }
  }
  if (matches.isNotEmpty) return false;
  final decoded = _tryDecodeJsonMap(raw);
  if (decoded != null) {
    final items = decoded['memories'] ?? decoded['items'];
    if (items is List) {
      for (final item in items) {
        if (item is! Map) return true;
        final scope = (item['scopeType'] ?? item['scope']) as String?;
        final ownerId = (item['ownerId'] ?? item['assistantId']) as String?;
        if (!_summaryScopeOwnerAllowed(
          scope,
          ownerId,
          allowed,
          assistantId: assistantId,
          projectId: projectId,
        )) {
          return true;
        }
      }
      return false;
    }
  }
  return raw.contains('[记忆 ') || raw.startsWith('匹配的记忆');
}

bool _summaryMemoryMutationExceedsScope(
  String raw,
  MemoryAccessScope allowed, {
  required String? assistantId,
  required String? projectId,
}) {
  final decoded = _tryDecodeJsonMap(raw);
  if (decoded == null) return false;
  final scope = (decoded['scope'] ?? decoded['scopeType']) as String?;
  final ownerId = (decoded['ownerId'] ?? decoded['assistantId']) as String?;
  final conflicts = decoded['conflicts'];
  if (conflicts is List) {
    for (final item in conflicts) {
      if (item is! Map) continue;
      final hasContent =
          item['content'] is String &&
          (item['content'] as String).trim().isNotEmpty;
      final cScope = (item['scope'] ?? item['scopeType'] ?? scope) as String?;
      final cOwner =
          (item['ownerId'] ?? item['assistantId'] ?? ownerId) as String?;
      if ((hasContent || cScope != null) &&
          !_summaryScopeOwnerAllowed(
            cScope,
            cOwner,
            allowed,
            assistantId: assistantId,
            projectId: projectId,
          )) {
        return true;
      }
    }
  }
  final hasTopContent =
      decoded['content'] is String &&
      (decoded['content'] as String).trim().isNotEmpty;
  if ((hasTopContent || scope != null) &&
      !_summaryScopeOwnerAllowed(
        scope,
        ownerId,
        allowed,
        assistantId: assistantId,
        projectId: projectId,
      )) {
    return true;
  }
  return false;
}

({Set<String> ids, bool unverifiable}) _extractSummaryReferencedConversations(
  String toolName,
  String raw,
  Map<String, dynamic> arguments,
) {
  final ids = <String>{};
  final argConv = arguments['conversationId'];
  if (toolName == 'read_conversation' &&
      argConv is String &&
      argConv.trim().isNotEmpty) {
    ids.add(argConv.trim());
  }
  final decoded = _tryDecodeJsonMap(raw);
  if (decoded == null) return (ids: ids, unverifiable: false);
  if (toolName == 'read_conversation') {
    final direct = decoded['conversationId'];
    if (direct is String && direct.trim().isNotEmpty) {
      ids.add(direct.trim());
    } else if (decoded['content'] is String) {
      final inner = _tryDecodeJsonMap(decoded['content'] as String);
      final nested = inner?['conversationId'];
      if (nested is String && nested.trim().isNotEmpty) {
        ids.add(nested.trim());
      }
    }
    final hasData =
        decoded['historicalData'] == true ||
        decoded['messages'] is List ||
        decoded['content'] is String;
    return (ids: ids, unverifiable: hasData && ids.isEmpty);
  }
  if (toolName == 'search_history') {
    final hits = decoded['hits'];
    if (hits is List) {
      for (final hit in hits) {
        if (hit is! Map) return (ids: ids, unverifiable: true);
        final cid = hit['conversationId'];
        if (cid is String && cid.trim().isNotEmpty) {
          ids.add(cid.trim());
        } else {
          return (ids: ids, unverifiable: true);
        }
      }
    }
  }
  return (ids: ids, unverifiable: false);
}
