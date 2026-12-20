import 'dart:io';
import 'dart:math' as math;

import '../../../../data/datasources/local/app_database.dart';
import '../../../../data/models/assistant.dart';
import '../../../../data/models/conversation_mode.dart';
import '../../../../data/models/memory_entry.dart';
import '../../../../data/models/personalization.dart';
import '../../../../data/repositories/conversation_repository.dart';
import '../../../../data/repositories/cross_conversation_queries.dart';
import '../../../../data/repositories/memory_governance.dart';
import '../../../../data/repositories/memory_repository.dart';
import '../../../../data/repositories/memory_summary_resolver.dart';
import '../../../../data/repositories/project_repository.dart';
import '../../../memory/memory_retrieval_service.dart';
import '../context_builder.dart';
import '../prompt_assembly.dart';
import 'context_awareness_models.dart';
import 'context_query_builder.dart';
import 'memory_disambiguator.dart';
import 'ui_perception_port.dart';

/// 构造稳定系统前缀（共享对话规范 + 当前模式文案 + 助手身份/人格/提示词 + 全局显式指令与风格偏好）。
///
/// 职责边界：
/// - 统一委托给 [PromptAssembler.assemble]，确保预览、发送与调试口径一致；
/// - 切换底层模型时助手身份与人格保持不变；助手设置 `styleOverride` 时仅覆盖全局交流风格；
/// - 临时会话或关闭个性化时自动剥离全局用户指令与全局风格偏好。
String buildStablePersonalizationPrefix({
  required Assistant? assistant,
  required GlobalPersonalizationSettings globalSettings,
  required EffectiveContextPolicy policy,
  ConversationMode conversationMode = ConversationMode.agent,
  String fallbackSystemPrompt = '',
}) {
  return PromptAssembler.assemble(
    conversationMode: conversationMode,
    assistant: assistant,
    globalSettings: globalSettings,
    policy: policy,
    fallbackSystemPrompt: fallbackSystemPrompt,
  ).text;
}

/// 剥离先前由 [buildStablePersonalizationPrefix] 拼入的全局用户指令与风格段，避免收紧权限后残留在回退提示词中。
String stripUserPersonalizationSections(String prompt) {
  final trimmed = prompt.trim();
  final idxInstructions = trimmed.indexOf('\n\n[用户自定义指令]\n');
  final idxStyle = trimmed.indexOf('\n\n[用户交流风格偏好]\n');
  var cut = trimmed.length;
  if (idxInstructions >= 0 && idxInstructions < cut) cut = idxInstructions;
  if (idxStyle >= 0 && idxStyle < cut) cut = idxStyle;
  if (cut < trimmed.length) {
    return trimmed.substring(0, cut).trim();
  }
  if (trimmed.startsWith('[用户自定义指令]\n') || trimmed.startsWith('[用户交流风格偏好]\n')) {
    return '';
  }
  return trimmed;
}

/// 层 1（核心信息）与层 2（个人摘要）：始终按授权提供精炼核心信息与结构化摘要，不受普通问答拦截。
class UserProfileAndSummarySource implements DetailedContextSource {
  const UserProfileAndSummarySource(this.memories);

  final MemoryRepository memories;

  @override
  ContextSourceKind get kind => ContextSourceKind.userProfileAndSummary;

  @override
  bool isEnabled(EffectiveContextPolicy policy) =>
      policy.personalizationEnabled &&
      !policy.isTemporarySession &&
      (policy.userProfileEnabled ||
          (policy.proactiveInjectionEnabled && policy.canReadMemory));

  @override
  Future<List<ContextCandidate>> gather(ContextGatherRequest request) async =>
      (await gatherDetailed(request)).candidates;

  @override
  Future<ContextSourceResult> gatherDetailed(
    ContextGatherRequest request,
  ) async {
    final candidates = <ContextCandidate>[];
    final earlyTraces = <ContextTraceItem>[];
    final policy = request.policy;
    final coreEntries = <MemoryEntry>[];
    final authorizedByScope = <(MemoryScopeType, String?), List<MemoryEntry>>{};
    final blockedProfileEntryIds = <String>{};
    var recordedProfileDisabledTrace = false;

    void indexAuthorizedEntry(MemoryEntry entry) {
      final normalizedOwner = entry.scopeType == MemoryScopeType.global
          ? null
          : entry.ownerId?.trim();
      (authorizedByScope[(entry.scopeType, normalizedOwner)] ??= []).add(entry);
    }

    // 层 1：收集获准的核心信息条目（称呼、档案、稳定偏好与锁定/置顶约束），同时按作用域索引授权条目供层 2 摘要共用。
    if (policy.legacyProfileCompatOnly) {
      // 旧档案可用但全局记忆未开放：只沿兼容通道读取已迁移字段，绝不开放全局记忆搜索。
      final compat = await memories.listLegacyProfileCompatEntries(
        request.globalSettings.profileCompatEntryIds,
        now: request.now,
      );
      coreEntries.addAll(compat.values);

      if (policy.proactiveInjectionEnabled && policy.canReadMemory) {
        final scoped = await memories.listAuthorized(
          scope: policy.memoryReadScope,
          assistantId: request.assistant?.id,
          projectId: request.projectId,
          now: request.now,
        );
        for (final entry in scoped) {
          if (entry.legacyProfileField != null) continue;
          indexAuthorizedEntry(entry);
          if (_isCoreMemoryEntry(entry)) coreEntries.add(entry);
        }
      }
    } else if (policy.proactiveInjectionEnabled && policy.canReadMemory) {
      final authorized = await memories.listAuthorized(
        scope: policy.memoryReadScope,
        assistantId: request.assistant?.id,
        projectId: request.projectId,
        now: request.now,
      );
      for (final entry in authorized) {
        if (!policy.userProfileEnabled && entry.legacyProfileField != null) {
          blockedProfileEntryIds.add(entry.id);
          if (!recordedProfileDisabledTrace) {
            recordedProfileDisabledTrace = true;
            earlyTraces.add(
              const ContextTraceItem(
                candidateId: 'policy:userProfile',
                sourceKind: ContextSourceKind.userProfileAndSummary,
                bucket: ContextBudgetBucket.profileAndSummary,
                title: '个人资料字段',
                version: 'policy',
                estimatedTokens: 0,
                relevance: 0.0,
                selected: false,
                status: ContextTraceStatus.disabled,
                reason: '当前策略未授权使用个人资料字段',
              ),
            );
          }
          continue;
        }
        indexAuthorizedEntry(entry);
        if (_isCoreMemoryEntry(entry)) {
          coreEntries.add(entry);
        }
      }
    } else if (policy.userProfileEnabled &&
        request.globalSettings.profileCompatEntryIds.isNotEmpty) {
      final compat = await memories.listLegacyProfileCompatEntries(
        request.globalSettings.profileCompatEntryIds,
        now: request.now,
      );
      coreEntries.addAll(compat.values);
    }

    final disambiguatedCore = coreEntries.isEmpty
        ? const EntryDisambiguationResult(kept: [], droppedTraces: [])
        : MemoryDisambiguator.disambiguateEntries(coreEntries);
    earlyTraces.addAll(disambiguatedCore.droppedTraces);

    final orderedCore = [...disambiguatedCore.kept]..sort(_compareCoreEntries);
    final maxCoreCount = request.isPureChitChat ? 4 : 8;
    final selectedCore = orderedCore.take(maxCoreCount).toList(growable: false);
    final coreEntryIds = {for (final entry in selectedCore) entry.id};
    // 纯闲聊节流时，被层 1 主动限流截掉的同层核心条目不从层 2 摘要绕道塞回。
    final summaryDedupCoreIds = request.isPureChitChat
        ? {for (final entry in orderedCore) entry.id}
        : coreEntryIds;

    final coreLines = <String>[];
    var hasNickname = false;
    for (final entry in selectedCore) {
      if (_isNicknameEntry(entry)) hasNickname = true;
      coreLines.add(
        '- [${_coreEntryLabel(entry)}·#${entry.id}] ${entry.content.trim()}',
      );
    }

    // 兼容尚未迁移到长期记忆的旧版 UserProfile（迁移完成后严禁从旧配置回填原文）。
    final useLegacyUnmigratedProfile =
        policy.userProfileEnabled &&
        !request.globalSettings.profileMigratedToMemory &&
        request.globalSettings.profile.isNotEmpty;
    if (useLegacyUnmigratedProfile) {
      final profile = request.globalSettings.profile;
      final profileText = profile.toContextText().trim();
      if (profileText.isNotEmpty) {
        if (profile.nickname.trim().isNotEmpty) hasNickname = true;
        coreLines.insert(0, profileText);
      }
    }

    if (coreLines.isNotEmpty) {
      if (hasNickname) {
        coreLines.add('（提示：仅在合适时自然使用称呼，闲聊无需反复称呼。）');
      }
      final coreContent = coreLines.join('\n');
      final coreVersionParts = [
        if (useLegacyUnmigratedProfile)
          'u:${request.globalSettings.updatedAt?.millisecondsSinceEpoch ?? 0}',
        for (final entry in selectedCore) '${entry.id}@v${entry.revision}',
      ];
      final relevance = request.isSelfInfoQuery
          ? 0.98
          : (request.isPureChitChat ? 0.72 : 0.92);
      candidates.add(
        ContextCandidate(
          id: 'profile:user',
          sourceKind: kind,
          bucket: ContextBudgetBucket.profileAndSummary,
          title: '核心信息',
          content: coreContent,
          relevance: relevance,
          version: coreVersionParts.isEmpty
              ? 'core:0'
              : 'core:${coreVersionParts.join(',')}',
          selectionReason: selectedCore.isNotEmpty
              ? '获准的核心档案与锁定/置顶约束'
              : '用户基础档案',
          estimatedTokens: ContextBudget.estimateText(coreContent),
          priority: 96,
          sourceEntryIds: coreEntryIds.toList(growable: false),
          sourceRef: coreEntryIds.isEmpty
              ? 'profile:legacy'
              : 'core:${coreEntryIds.length}',
          traceMetadata: {
            if (coreEntryIds.isNotEmpty)
              'sourceEntryIds': coreEntryIds.toList(growable: false),
          },
        ),
      );
    }

    // 层 2：个人摘要（与「关于你」共用纯本地增量回退逻辑；主动注入或读取关闭时绝不绕过限制）。
    // 全局、助手、项目各自独立维护，不写库、不等待模型，跳过已被核心信息完整覆盖的要点。
    if (policy.proactiveInjectionEnabled && policy.canReadMemory) {
      final scopeTargets = <(MemoryScopeType, String?, String)>[
        if (policy.memoryReadScope.allowsAssistant &&
            request.assistant?.id != null)
          (MemoryScopeType.assistant, request.assistant!.id, '当前助手记忆摘要'),
        if (policy.memoryReadScope.allowsProject && request.projectId != null)
          (MemoryScopeType.project, request.projectId, '当前项目记忆摘要'),
        if (policy.memoryReadScope.allowsGlobal)
          (MemoryScopeType.global, null, '全局记忆摘要'),
      ];
      var remainingChitChatSummarySlots = request.isPureChitChat
          ? math.max(0, maxCoreCount - selectedCore.length)
          : null;
      for (final (scopeType, ownerId, title) in scopeTargets) {
        if (remainingChitChatSummarySlots != null &&
            remainingChitChatSummarySlots <= 0) {
          break;
        }
        final normalizedOwner = scopeType == MemoryScopeType.global
            ? null
            : ownerId?.trim();
        final rawScopeEntries =
            authorizedByScope[(scopeType, normalizedOwner)] ?? const [];
        if (rawScopeEntries.isEmpty) continue;

        // 本地回退摘要仅自动纳入当前作用域的稳定背景：
        // - 全局作用域只主动带入锁定/置顶/档案/偏好/已确认核心事实，避免把专题项目笔记或零散随记无差别注入无关话题（如切题 Steer）；
        // - 项目/助手作用域在非纯闲聊时额外包含同作用域的 project / assistantKnowledge 稳定背景。
        bool fallbackFilter(MemoryEntry entry) {
          if (MemorySummaryResolver.entryPriorityRank(entry) <= 2) return true;
          if (request.isPureChitChat) return false;
          return switch (scopeType) {
            MemoryScopeType.project => entry.category == MemoryCategory.project,
            MemoryScopeType.assistant =>
              entry.category == MemoryCategory.assistantKnowledge,
            MemoryScopeType.global => false,
          };
        }

        final storedSummary = await memories.getStoredSummary(
          scopeType: scopeType,
          ownerId: normalizedOwner,
        );
        final resolved = MemorySummaryResolver.resolve(
          scopeType: scopeType,
          ownerId: normalizedOwner,
          activeEntries: rawScopeEntries,
          storedSummary: storedSummary,
          fallbackEntryFilter: fallbackFilter,
          maxItems:
              remainingChitChatSummarySlots ??
              MemorySummaryResolver.defaultMaxItems,
        );
        if (resolved == null || resolved.content.trim().isEmpty) continue;

        final summaryCandidateId =
            'summary:${scopeType.name}:${normalizedOwner ?? 'global'}';
        final rendered = _renderResolvedSummary(
          resolved: resolved,
          candidateId: summaryCandidateId,
          title: title,
          userProfileEnabled: policy.userProfileEnabled,
          blockedProfileEntryIds: blockedProfileEntryIds,
          coreEntryIds: summaryDedupCoreIds,
          earlyTraces: earlyTraces,
        );
        if (rendered == null || rendered.text.isEmpty) continue;
        if (remainingChitChatSummarySlots != null) {
          remainingChitChatSummarySlots = math.max(
            0,
            remainingChitChatSummarySlots - rendered.lineCount,
          );
        }

        final relevance = switch (scopeType) {
          MemoryScopeType.project => request.isPureChitChat ? 0.62 : 0.86,
          MemoryScopeType.assistant => request.isPureChitChat ? 0.60 : 0.82,
          MemoryScopeType.global => request.isPureChitChat ? 0.58 : 0.78,
        };
        final selectionReason = switch (resolved.origin) {
          MemorySummaryOrigin.savedValid =>
            '已保存摘要（基于 ${rendered.sourceEntryIds.length} 条有效记忆）',
          MemorySummaryOrigin.localIncrementalFallback =>
            '本地增量回退摘要（保留 ${resolved.reusedItemCount} 条有效要点，补齐 ${resolved.patchedItemCount} 条受影响记忆）',
          MemorySummaryOrigin.localDeterministicFallback =>
            '本地回退摘要（基于 ${rendered.sourceEntryIds.length} 条已提交记忆实时生成）',
        };
        final sourceRef =
            resolved.summaryId != null && resolved.summaryVersion != null
            ? 'summary:${resolved.summaryId}@v${resolved.summaryVersion}'
            : 'summary:local:${scopeType.name}:${normalizedOwner ?? 'global'}';
        candidates.add(
          ContextCandidate(
            id: summaryCandidateId,
            sourceKind: kind,
            bucket: ContextBudgetBucket.profileAndSummary,
            title: title,
            content: rendered.text,
            relevance: relevance,
            version: resolved.versionToken,
            selectionReason: selectionReason,
            estimatedTokens: ContextBudget.estimateText(rendered.text),
            priority: 75,
            sourceEntryIds: rendered.sourceEntryIds,
            memoryScopeType: scopeType,
            memoryOwnerId: normalizedOwner,
            sourceRef: sourceRef,
            traceMetadata: {
              'summaryOrigin': resolved.origin.name,
              'summarySourceLabel': resolved.origin.label,
              'reusedItemCount': resolved.reusedItemCount,
              'patchedItemCount': resolved.patchedItemCount,
              if (rendered.sourceEntryIds.isNotEmpty)
                'sourceEntryIds': rendered.sourceEntryIds,
            },
          ),
        );
      }
    }

    return ContextSourceResult(
      candidates: candidates,
      earlyTraces: earlyTraces,
    );
  }

  ({String text, List<String> sourceEntryIds, int lineCount})?
  _renderResolvedSummary({
    required ResolvedMemorySummary resolved,
    required String candidateId,
    required String title,
    required bool userProfileEnabled,
    required Set<String> blockedProfileEntryIds,
    required Set<String> coreEntryIds,
    required List<ContextTraceItem> earlyTraces,
  }) {
    final baseMeta = <String, dynamic>{
      'summaryOrigin': resolved.origin.name,
      'summarySourceLabel': resolved.origin.label,
      if (resolved.sourceEntryIds.isNotEmpty)
        'sourceEntryIds': resolved.sourceEntryIds,
    };

    if (resolved.items.isNotEmpty) {
      final keptLines = <String>[];
      final keptSourceIds = <String>[];
      final seenSourceIds = <String>{};
      var skippedByCore = 0;
      var skippedByProfilePolicy = 0;
      for (final item in resolved.items) {
        final text = item.text.trim();
        if (text.isEmpty) continue;
        if (!userProfileEnabled &&
            item.sourceEntryIds.any(blockedProfileEntryIds.contains)) {
          skippedByProfilePolicy++;
          continue;
        }
        if (item.sourceEntryIds.isNotEmpty &&
            item.sourceEntryIds.every(coreEntryIds.contains)) {
          skippedByCore++;
          continue;
        }
        keptLines.add(MemorySummaryResolver.formatItemLine(item));
        for (final id in item.sourceEntryIds) {
          if (seenSourceIds.add(id)) keptSourceIds.add(id);
        }
      }
      if (skippedByProfilePolicy > 0) {
        earlyTraces.add(
          ContextTraceItem(
            candidateId: '$candidateId:profile_filtered',
            sourceKind: kind,
            bucket: ContextBudgetBucket.profileAndSummary,
            title: '$title（个人资料项）',
            version: resolved.versionToken,
            estimatedTokens: 0,
            relevance: 0.0,
            selected: false,
            status: ContextTraceStatus.disabled,
            reason: '已过滤未获个人资料授权的摘要要点',
            metadata: baseMeta,
          ),
        );
      }
      if (keptLines.isEmpty) {
        if (skippedByCore > 0) {
          earlyTraces.add(
            ContextTraceItem(
              candidateId: candidateId,
              sourceKind: kind,
              bucket: ContextBudgetBucket.profileAndSummary,
              title: title,
              version: resolved.versionToken,
              estimatedTokens: 0,
              relevance: 0.0,
              selected: false,
              status: ContextTraceStatus.deduplicated,
              winnerId: 'profile:user',
              reason: '摘要要点均已包含在核心信息中，避免重复注入',
              metadata: baseMeta,
            ),
          );
        }
        return null;
      }
      return (
        text: keptLines.join('\n'),
        sourceEntryIds: keptSourceIds,
        lineCount: keptLines.length,
      );
    }

    // 兼容无结构化要点的旧摘要文本。
    if (!userProfileEnabled &&
        resolved.sourceEntryIds.any(blockedProfileEntryIds.contains)) {
      earlyTraces.add(
        ContextTraceItem(
          candidateId: candidateId,
          sourceKind: kind,
          bucket: ContextBudgetBucket.profileAndSummary,
          title: title,
          version: resolved.versionToken,
          estimatedTokens: 0,
          relevance: 0.0,
          selected: false,
          status: ContextTraceStatus.disabled,
          reason: '摘要包含未获个人资料授权的来源，已按策略跳过',
          metadata: baseMeta,
        ),
      );
      return null;
    }
    if (resolved.sourceEntryIds.isNotEmpty &&
        resolved.sourceEntryIds.every(coreEntryIds.contains)) {
      earlyTraces.add(
        ContextTraceItem(
          candidateId: candidateId,
          sourceKind: kind,
          bucket: ContextBudgetBucket.profileAndSummary,
          title: title,
          version: resolved.versionToken,
          estimatedTokens: 0,
          relevance: 0.0,
          selected: false,
          status: ContextTraceStatus.deduplicated,
          winnerId: 'profile:user',
          reason: '摘要来源均已包含在核心信息中，避免重复注入',
          metadata: baseMeta,
        ),
      );
      return null;
    }
    return (
      text: resolved.content.trim(),
      sourceEntryIds: resolved.sourceEntryIds,
      lineCount: 1,
    );
  }

  static bool _isCoreMemoryEntry(MemoryEntry entry) =>
      entry.legacyProfileField != null ||
      entry.locked ||
      entry.pinned ||
      _isNicknameEntry(entry) ||
      _isIdentityTopicOrContent(entry);

  static bool _isNicknameEntry(MemoryEntry entry) {
    if (entry.legacyProfileField == 'nickname') return true;
    final topic = entry.topic.trim().toLowerCase();
    if (topic == '称呼' ||
        topic == '名字' ||
        topic == '姓名' ||
        topic == '昵称' ||
        topic == 'name' ||
        topic == 'nickname') {
      return true;
    }
    return MemoryDisambiguator.inferSingleValuedDimension(
          entry.content,
          topic: entry.topic,
          legacyProfileField: entry.legacyProfileField,
        ) ==
        '称呼';
  }

  static bool _isIdentityTopicOrContent(MemoryEntry entry) {
    final topic = entry.topic.trim().toLowerCase();
    if (topic == '职业' ||
        topic == '身份' ||
        topic == '所在地' ||
        topic == '关于我' ||
        topic == '自我介绍' ||
        topic == '常用时区') {
      return true;
    }
    final dim = MemoryDisambiguator.inferSingleValuedDimension(
      entry.content,
      topic: entry.topic,
      legacyProfileField: entry.legacyProfileField,
    );
    return dim == '称呼' || dim == '职业' || dim == '所在地';
  }

  static int _compareCoreEntries(MemoryEntry a, MemoryEntry b) {
    int rank(MemoryEntry e) {
      if (_isNicknameEntry(e)) return 0;
      if (e.legacyProfileField != null) return 1;
      if (e.locked) return 2;
      if (e.pinned) return 3;
      return 4;
    }

    final rDiff = rank(a).compareTo(rank(b));
    if (rDiff != 0) return rDiff;
    final prioDiff = MemoryDisambiguator.sourcePriorityOf(b)
        .compareTo(MemoryDisambiguator.sourcePriorityOf(a));
    if (prioDiff != 0) return prioDiff;
    return b.updatedAt.compareTo(a.updatedAt);
  }

  static String _coreEntryLabel(MemoryEntry entry) {
    if (_isNicknameEntry(entry)) return '称呼';
    if (entry.topic.trim().isNotEmpty) return entry.topic.trim();
    if (entry.legacyProfileField != null) {
      return switch (entry.legacyProfileField) {
        'occupation' => '职业',
        'location' => '所在地',
        'timezone' => '常用时区',
        'aboutUser' => '关于用户',
        'notes' => '补充资料',
        _ => entry.category.label,
      };
    }
    if (entry.locked) return '锁定约束';
    if (entry.pinned) return '置顶';
    return entry.category.label;
  }
}

/// 层 4：授权长期记忆相关性检索（40% 软预算桶；统一委托 [MemoryRetrievalService] 并经 [MemoryDisambiguator] 消歧）。
class LongTermMemorySource implements DetailedContextSource {
  const LongTermMemorySource(this.memories, {this.retrievalService});

  final MemoryRepository memories;
  final MemoryRetrievalService? retrievalService;

  @override
  ContextSourceKind get kind => ContextSourceKind.longTermMemory;

  @override
  bool isEnabled(EffectiveContextPolicy policy) =>
      policy.personalizationEnabled &&
      !policy.isTemporarySession &&
      policy.proactiveInjectionEnabled &&
      policy.canReadMemory;

  @override
  Future<List<ContextCandidate>> gather(ContextGatherRequest request) async =>
      (await gatherDetailed(request)).candidates;

  @override
  Future<ContextSourceResult> gatherDetailed(
    ContextGatherRequest request,
  ) async {
    final isPreviewOrMeasure =
        request.executionIntent == RetrievalExecutionIntent.preview ||
        request.executionIntent == RetrievalExecutionIntent.measureOnly;

    // 纯闲聊减少额外详细检索（仍保留层 1 核心信息），明确记 notSearched 供调试追踪。
    if (request.isPureChitChat &&
        !request.isSelfInfoQuery &&
        !request.explicitRecallCue) {
      return ContextSourceResult(
        earlyTraces: const [
          ContextTraceItem(
            candidateId: 'source:longTermMemory',
            sourceKind: ContextSourceKind.longTermMemory,
            bucket: ContextBudgetBucket.longTermMemory,
            title: '长期记忆详细检索',
            version: 'skipped',
            estimatedTokens: 0,
            relevance: 0.0,
            selected: false,
            status: ContextTraceStatus.notSearched,
            reason: '纯闲聊轮次跳过详细检索（保留核心信息）',
          ),
        ],
        retrievalPath: MemoryRetrievalScoringPath.ftsAndLexical.name,
        vectorFallbackReason: isPreviewOrMeasure
            ? MemoryVectorFallbackReason.previewLocalOnly.name
            : MemoryVectorFallbackReason.none.name,
        isLocalEstimate: isPreviewOrMeasure,
      );
    }

    final query = request.retrievalQuery.trim();
    final minimalQuery = request.effectiveMinimalQuery;
    final minScore = (request.isSelfInfoQuery || request.explicitRecallCue)
        ? 0.10
        : (request.isOrdinaryQa ? 0.45 : 0.20);

    final service =
        retrievalService ?? MemoryRetrievalService(memories: memories);
    final vectorTimeout = _computeVectorTimeout(request.deadline);

    final MemoryRetrievalResult? retrievalResult = query.isEmpty
        ? null
        : await service.search(
            query: query,
            minimalVectorQuery: minimalQuery.isEmpty ? null : minimalQuery,
            scope: request.policy.memoryReadScope,
            policy: request.policy,
            globalSettings: request.globalSettings,
            assistantId: request.assistant?.id,
            projectId: request.projectId,
            maxCharacters: 12000,
            maxResults: 16,
            minScore: minScore,
            intent: request.executionIntent,
            vectorTimeout: vectorTimeout,
            now: request.now,
          );

    final earlyTraces = <ContextTraceItem>[];
    final scoringPathName =
        retrievalResult?.scoringPath.name ??
        MemoryRetrievalScoringPath.ftsAndLexical.name;
    final fallbackReason = retrievalResult?.vectorFallbackReason;
    final fallbackReasonName = fallbackReason?.name;

    if (retrievalResult != null) {
      var unauthorizedFilteredCount = 0;
      for (final filtered in retrievalResult.filtered) {
        if (!filtered.authorized) {
          unauthorizedFilteredCount++;
          continue;
        }
        earlyTraces.add(
          ContextTraceItem(
            candidateId: 'memory:${filtered.id}',
            sourceKind: kind,
            bucket: ContextBudgetBucket.longTermMemory,
            title: '${filtered.scopeType.label}记忆',
            version: 'filtered',
            estimatedTokens: 0,
            relevance: filtered.score,
            selected: false,
            status: _mapFilteredStatus(filtered.reasonCode),
            reason: filtered.reason,
            metadata: {
              'scope': filtered.scopeType.name,
              'reasonCode': filtered.reasonCode,
              'scoringPath': scoringPathName,
              if (fallbackReason != null &&
                  fallbackReason != MemoryVectorFallbackReason.none)
                'fallbackReason': fallbackReason.name,
            },
          ),
        );
      }
      if (unauthorizedFilteredCount > 0) {
        // 未授权数据只记策略原因，绝不暴露 ID、数量明细之外的上下文或任何正文内容。
        earlyTraces.add(
          const ContextTraceItem(
            candidateId: 'policy:memory:unauthorized',
            sourceKind: ContextSourceKind.longTermMemory,
            bucket: ContextBudgetBucket.longTermMemory,
            title: '未授权作用域记忆',
            version: 'policy',
            estimatedTokens: 0,
            relevance: 0.0,
            selected: false,
            status: ContextTraceStatus.scopeMismatch,
            reason: '存在当前授权范围之外的记忆，已按作用域策略过滤',
          ),
        );
      }
    }

    final byId = <String, ContextCandidate>{};
    final hits = retrievalResult?.hits ?? const <ScoredMemoryHit>[];
    var recordedProfileDisabledTrace = false;
    for (final hit in hits) {
      final entry = hit.entry;
      if (!request.policy.userProfileEnabled &&
          entry.legacyProfileField != null) {
        if (!recordedProfileDisabledTrace) {
          recordedProfileDisabledTrace = true;
          earlyTraces.add(
            const ContextTraceItem(
              candidateId: 'policy:memory:userProfile',
              sourceKind: ContextSourceKind.longTermMemory,
              bucket: ContextBudgetBucket.longTermMemory,
              title: '个人资料记忆',
              version: 'policy',
              estimatedTokens: 0,
              relevance: 0.0,
              selected: false,
              status: ContextTraceStatus.disabled,
              reason: '当前策略未授权使用个人资料字段',
            ),
          );
        }
        continue;
      }
      final reason =
          hit.semanticScore != null &&
              retrievalResult?.scoringPath ==
                  MemoryRetrievalScoringPath.hybridVectorFts
          ? '向量与全文混合检索命中'
          : (hit.matchedByFts ? '中文全文索引命中' : '关键词与词元相关命中');
      byId[entry.id] = _buildMemoryCandidate(
        entry,
        relevance: hit.score,
        selectionReason: reason,
        scoringPath: scoringPathName,
        fallbackReason: fallbackReasonName,
      );
    }

    // 自指问句补充所有称呼/身份/档案主题已授权记忆；非普通问答补充置顶/锁定约束。
    final needsSupplement =
        request.isSelfInfoQuery ||
        (!request.isOrdinaryQa && !request.isPureChitChat);
    if (needsSupplement) {
      final authorized = await memories.listAuthorized(
        scope: request.policy.memoryReadScope,
        assistantId: request.assistant?.id,
        projectId: request.projectId,
        now: request.now,
      );
      for (final entry in authorized) {
        if (byId.containsKey(entry.id)) continue;
        if (!request.policy.userProfileEnabled &&
            entry.legacyProfileField != null) {
          continue;
        }
        if (request.isSelfInfoQuery && _isSelfInfoMemory(entry)) {
          byId[entry.id] = _buildMemoryCandidate(
            entry,
            relevance: 0.85,
            selectionReason: '自指身份与档案主题低门槛补充命中',
            scoringPath: scoringPathName,
            fallbackReason: fallbackReasonName,
          );
        } else if (!request.isOrdinaryQa && (entry.pinned || entry.locked)) {
          byId[entry.id] = _buildMemoryCandidate(
            entry,
            relevance: 0.72,
            selectionReason: entry.locked ? '用户锁定约束记忆' : '用户置顶记忆',
            scoringPath: scoringPathName,
            fallbackReason: fallbackReasonName,
          );
        }
      }

      // 旧档案兼容模式下若发起自指问句，仍仅读取兼容档案字段。
      if (request.isSelfInfoQuery &&
          request.policy.legacyProfileCompatOnly &&
          request.policy.userProfileEnabled) {
        final compat = await memories.listLegacyProfileCompatEntries(
          request.globalSettings.profileCompatEntryIds,
          now: request.now,
        );
        for (final entry in compat.values) {
          if (byId.containsKey(entry.id)) continue;
          byId[entry.id] = _buildMemoryCandidate(
            entry,
            relevance: 0.88,
            selectionReason: '旧档案兼容通道自指命中',
            scoringPath: scoringPathName,
            fallbackReason: fallbackReasonName,
          );
        }
      }
    }

    // 统一去重与单值冲突消歧（保留不同适用条件偏好，消除单值冲突并记录 winnerId）。
    final disambiguated = MemoryDisambiguator.disambiguateCandidates(
      byId.values.toList(),
    );
    earlyTraces.addAll(disambiguated.droppedTraces);

    return ContextSourceResult(
      candidates: disambiguated.kept,
      earlyTraces: earlyTraces,
      retrievalPath: scoringPathName,
      vectorFallbackReason: fallbackReasonName,
      cacheHits: (retrievalResult?.usedVectorCache ?? false) ? 1 : 0,
      isLocalEstimate:
          isPreviewOrMeasure ||
          fallbackReason == MemoryVectorFallbackReason.previewLocalOnly,
    );
  }

  ContextCandidate _buildMemoryCandidate(
    MemoryEntry entry, {
    required double relevance,
    required String selectionReason,
    required String scoringPath,
    String? fallbackReason,
  }) {
    final scopeLabel = entry.scopeType.label;
    final tagParts = <String>[
      scopeLabel,
      entry.category.label,
      if (entry.locked) '锁定' else if (entry.pinned) '置顶',
      '#${entry.id}',
      'v${entry.revision}',
    ];
    final line = '- [${tagParts.join('·')}] ${entry.content.trim()}';
    final condition = MemoryDisambiguator.extractCondition(entry.content);
    final topic = entry.topic.trim().isNotEmpty
        ? entry.topic.trim()
        : MemoryDisambiguator.inferSingleValuedDimension(
            entry.content,
            legacyProfileField: entry.legacyProfileField,
          );
    return ContextCandidate(
      id: 'memory:${entry.id}',
      sourceKind: kind,
      bucket: ContextBudgetBucket.longTermMemory,
      title: '$scopeLabel记忆（${entry.category.label}）',
      content: line,
      relevance: relevance,
      version: 'm:${entry.id}:v${entry.revision}',
      selectionReason: selectionReason,
      estimatedTokens: ContextBudget.estimateText(line),
      priority: _memoryPriority(entry),
      memoryEntryId: entry.id,
      sourceEntryIds: [entry.id],
      memoryTopic: topic,
      memoryCondition: condition,
      memoryScopeType: entry.scopeType,
      memoryOwnerId: entry.ownerId,
      memorySourcePriority: MemoryDisambiguator.sourcePriorityOf(entry),
      isLocked: entry.locked,
      isUserConfirmed: entry.isUserConfirmed,
      memoryConfirmedAt: entry.confirmedAt,
      memoryRevision: entry.revision,
      memoryUpdatedAt: entry.updatedAt,
      sourceRef: 'memory:${entry.id}@v${entry.revision}',
      traceMetadata: {
        'scoringPath': scoringPath,
        'sourceEntryIds': [entry.id],
        if (fallbackReason != null && fallbackReason != 'none')
          'fallbackReason': fallbackReason,
        'condition': ?condition,
      },
    );
  }

  /// 计算留给远端向量查询的安全时间预算：`min(450ms, remainingMs - 150ms)`，确保超时只降级向量分支。
  static Duration _computeVectorTimeout(DateTime? deadline) {
    if (deadline == null) return const Duration(milliseconds: 450);
    final remainingMs = deadline.difference(DateTime.now()).inMilliseconds;
    final availableForVector = remainingMs - 150;
    if (availableForVector < 50) return Duration.zero;
    return Duration(milliseconds: math.min(450, availableForVector));
  }

  static ContextTraceStatus _mapFilteredStatus(String reasonCode) =>
      switch (reasonCode) {
        'belowThreshold' => ContextTraceStatus.belowThreshold,
        'scopeMismatch' || 'unauthorized' => ContextTraceStatus.scopeMismatch,
        'conflict' => ContextTraceStatus.conflict,
        'deduplicated' => ContextTraceStatus.deduplicated,
        'notSearched' => ContextTraceStatus.notSearched,
        'timeout' => ContextTraceStatus.timeout,
        _ => ContextTraceStatus.disabled,
      };

  static bool _isSelfInfoMemory(MemoryEntry entry) {
    if (entry.legacyProfileField != null) return true;
    final topic = entry.topic.trim().toLowerCase();
    if (_selfInfoTopics.contains(topic)) return true;
    final dim = MemoryDisambiguator.inferSingleValuedDimension(
      entry.content,
      topic: entry.topic,
      legacyProfileField: entry.legacyProfileField,
    );
    return dim == '称呼' || dim == '职业' || dim == '所在地' || dim == '常用时区';
  }

  static int _memoryPriority(MemoryEntry entry) {
    if (entry.locked) return 98;
    if (entry.pinned) return 95;
    if (entry.sourceType == MemorySourceType.userExplicit ||
        entry.sourceType == MemorySourceType.userEdited) {
      return 80;
    }
    if (entry.isUserConfirmed) return 65;
    if (entry.sourceType == MemorySourceType.modelInferred ||
        entry.sourceType == MemorySourceType.consolidated) {
      return 30;
    }
    return 45;
  }

  static const _selfInfoTopics = <String>{
    '称呼',
    '名字',
    '姓名',
    '昵称',
    'name',
    'nickname',
    '职业',
    '身份',
    '岗位',
    'occupation',
    '所在地',
    '地区',
    '城市',
    'location',
    '常用时区',
    '时区',
    'timezone',
    '关于我',
    '自我介绍',
    '个人档案',
    'about',
  };
}

/// 层 3：近期其他授权会话概览（20% 软预算桶；独立于长期记忆开关，普通问答与短追问均可提供精简概览）。
class RecentConversationsSource implements DetailedContextSource {
  const RecentConversationsSource(this.db, {this.memories});

  final AppDatabase db;
  final MemoryRepository? memories;

  @override
  ContextSourceKind get kind => ContextSourceKind.recentConversations;

  @override
  bool isEnabled(EffectiveContextPolicy policy) =>
      policy.personalizationEnabled &&
      !policy.isTemporarySession &&
      policy.recentConversationsEnabled;

  @override
  Future<List<ContextCandidate>> gather(ContextGatherRequest request) async =>
      (await gatherDetailed(request)).candidates;

  @override
  Future<ContextSourceResult> gatherDetailed(
    ContextGatherRequest request,
  ) async {
    final allowWriteCache =
        request.executionIntent == RetrievalExecutionIntent.actualSend ||
        request.executionIntent == RetrievalExecutionIntent.toolCall;
    // 40/100 是候选池规模；实际发送条数与预算由相关性、查询类型和编排器分桶预算按需决定，不设最低填充量。
    final candidateLimit = request.policy.recentConversationLimit;
    final bucketBudget =
        request.bucketBudgets[ContextBudgetBucket.recentConversations] ?? 3200;
    final isLightChitChat =
        request.isPureChitChat && !request.explicitRecallCue;
    final isBroadContinuation =
        request.explicitRecallCue &&
        _broadConversationRecallPattern.hasMatch(request.queryText);
    final effectiveBudget = isLightChitChat
        ? math.min(bucketBudget, 320)
        : bucketBudget;
    final maxOutputCount = isLightChitChat
        ? math.min(2, candidateLimit)
        : (request.isSelfInfoQuery && !request.explicitRecallCue)
        ? math.min(candidateLimit, 6)
        : math.min(candidateLimit, 16);
    final recencyFloorCount = isLightChitChat
        ? math.min(1, candidateLimit)
        : (request.isSelfInfoQuery && !request.explicitRecallCue) ||
              request.isOrdinaryQa
        ? 1
        : 2;
    final suppressions = await (memories ?? MemoryRepository(db))
        .listSuppressions();

    final digests = await listRecentAuthorizedDigests(
      db,
      currentConversationId: request.conversationId,
      currentAssistantId: request.assistant?.id,
      currentProjectId: request.projectId,
      accessScope: request.policy.memoryReadScope,
      query: request.retrievalQuery,
      limit: candidateLimit,
      maxOutputCount: maxOutputCount,
      recencyFloorCount: recencyFloorCount,
      expandRecencyWhenNoTopicMatch: isBroadContinuation,
      lookbackDays: request.policy.lookbackDays,
      allowCrossAssistant: true,
      currentConversationPrivacyEnabled:
          request.policy.conversationPrivacyEnabled,
      allowWriteCache: allowWriteCache,
      includeLowLexicalRecency: true,
      maxTokenBudget: effectiveBudget,
      suppressions: suppressions,
      deadline: request.deadline,
      now: request.now,
    );

    final candidates = <ContextCandidate>[];
    final earlyTraces = <ContextTraceItem>[];
    var cacheHits = 0;

    for (final digest in digests) {
      if (digest.usedCache) cacheHits++;
      final digestSegment = _resolveDigestSegment(digest);
      final date = _formatDate(digest.updatedAt);
      final segmentTag = switch (digestSegment) {
        'overview' => '概览',
        'mixed' => '概览+近期原话',
        _ => '近期原话',
      };
      final coverage = digest.coveredUntilLabel?.trim();
      final coveragePart = (coverage != null && coverage.isNotEmpty)
          ? '，$coverage'
          : '';
      final line =
          '- 「${digest.conversation.title}」（$date，$segmentTag$coveragePart，会话 ${digest.conversation.id}）：${digest.summaryText}';
      final anchorId = digest.anchorMessageId ?? 'none';
      final version =
          'c:${digest.conversation.id}:v${digest.conversation.digestSourceVersion}:a:$anchorId:${digest.updatedAt.millisecondsSinceEpoch}';
      final sourceRef = digest.anchorMessageId != null
          ? 'conversation:${digest.conversation.id}#${digest.anchorMessageId}'
          : 'conversation:${digest.conversation.id}';

      candidates.add(
        ContextCandidate(
          id: 'recent_conv:${digest.conversation.id}',
          sourceKind: kind,
          bucket: ContextBudgetBucket.recentConversations,
          title: '近期会话「${digest.conversation.title}」',
          content: line,
          relevance: digest.matchedScore,
          version: version,
          selectionReason: request.explicitRecallCue
              ? '显式跨会话延续检索'
              : (digestSegment == 'mixed' ? '近期会话摘要与后续原话补全' : '近期授权会话概览'),
          estimatedTokens: ContextBudget.estimateText(line),
          priority: 50,
          digestSegment: digestSegment,
          coverageLabel: (coverage != null && coverage.isNotEmpty)
              ? coverage
              : null,
          sourceRef: sourceRef,
          usedCache: digest.usedCache,
          traceMetadata: {
            'digestSegment': digestSegment,
            if (coverage != null && coverage.isNotEmpty)
              'coverageLabel': coverage,
            'usedCache': digest.usedCache,
            'sourceRef': sourceRef,
          },
        ),
      );
    }

    final isLocalEstimate = !allowWriteCache && cacheHits < digests.length;
    return ContextSourceResult(
      candidates: candidates,
      earlyTraces: earlyTraces,
      cacheHits: cacheHits,
      isLocalEstimate: isLocalEstimate,
    );
  }

  static String _resolveDigestSegment(RecentConversationDigest digest) {
    if (digest.usedSummary &&
        (digest.hasPostSummarySupplement ||
            digest.tailVerbatimLines.isNotEmpty)) {
      return 'mixed';
    }
    if (digest.usedSummary) return 'overview';
    return 'verbatim';
  }

  /// 仅当显式回忆指向历史会话延续（如「继续上次」「之前聊过」）时，允许在无词面命中时按预算展开更多近期会话。
  static final RegExp _broadConversationRecallPattern = RegExp(
    r'(继续上次|继续那个|上次|之前|刚才|回顾|最近聊|我们讨论|聊过|说过|还记得)',
  );
}

/// 来源 7：当前项目资料与项目级指令（15% 软预算桶）。
class ProjectContextSource implements DetailedContextSource {
  const ProjectContextSource({
    required this.projects,
    required this.conversations,
  });

  final ProjectRepository projects;
  final ConversationRepository conversations;

  @override
  ContextSourceKind get kind => ContextSourceKind.projectContext;

  @override
  bool isEnabled(EffectiveContextPolicy policy) => policy.projectContextEnabled;

  @override
  Future<List<ContextCandidate>> gather(ContextGatherRequest request) async =>
      (await gatherDetailed(request)).candidates;

  @override
  Future<ContextSourceResult> gatherDetailed(
    ContextGatherRequest request,
  ) async {
    final projectId = request.projectId;
    if (projectId == null || projectId.isEmpty) {
      return ContextSourceResult.empty;
    }
    final project = await projects.get(projectId);
    if (project == null) return ContextSourceResult.empty;

    final lines = <String>[
      '当前项目：${project.name}',
      if (project.description.trim().isNotEmpty)
        '项目说明：${project.description.trim()}',
      if (project.instructions.trim().isNotEmpty)
        '项目指令：${project.instructions.trim()}',
    ];
    final attachments = await conversations.availableAttachmentsFor(
      request.conversationId,
    );
    final projectFiles = attachments
        .where((a) => a.projectId == projectId)
        .take(10)
        .map((a) => a.name)
        .toList();
    if (projectFiles.isNotEmpty) {
      lines.add('项目资料：${projectFiles.join('、')}');
    }
    if (lines.length <= 1) return ContextSourceResult.empty;

    final text = lines.join('\n');
    return ContextSourceResult(
      candidates: [
        ContextCandidate(
          id: 'project:${project.id}',
          sourceKind: kind,
          bucket: ContextBudgetBucket.projectAndEnvironment,
          title: '项目「${project.name}」上下文',
          content: text,
          relevance: 0.92,
          version: 'p:${project.id}:${text.length}',
          selectionReason: '当前会话归属项目配置与资料索引',
          estimatedTokens: ContextBudget.estimateText(text),
          priority: 92,
          sourceRef: 'project:${project.id}',
        ),
      ],
    );
  }
}

/// 来源 8：按需宿主观察（日期、时区与工作区摘要；个人常用时区覆盖仅在 `userProfileEnabled` 时从受控来源读取）。
class HostEnvironmentSource implements DetailedContextSource {
  const HostEnvironmentSource({this.memories});

  final MemoryRepository? memories;

  static final _exactClockCue = RegExp(
    r'(几点|现在时间|当前时间|几点钟|what time|current time)',
    caseSensitive: false,
  );

  static final _timezonePrefixPattern = RegExp(
    r'^(?:用户)?(?:常用)?时区\s*[:：是为]\s*',
  );

  @override
  ContextSourceKind get kind => ContextSourceKind.hostEnvironment;

  @override
  bool isEnabled(EffectiveContextPolicy policy) =>
      policy.environmentContextEnabled;

  @override
  Future<List<ContextCandidate>> gather(ContextGatherRequest request) async =>
      (await gatherDetailed(request)).candidates;

  @override
  Future<ContextSourceResult> gatherDetailed(
    ContextGatherRequest request,
  ) async {
    final query = request.queryText.trim();
    final hasCue =
        request.mentionsEnvironment || hasEnvironmentContextCue(query);
    if (!hasCue) {
      return const ContextSourceResult(
        earlyTraces: [
          ContextTraceItem(
            candidateId: 'source:hostEnvironment',
            sourceKind: ContextSourceKind.hostEnvironment,
            bucket: ContextBudgetBucket.projectAndEnvironment,
            title: '日期与宿主环境',
            version: 'skipped',
            estimatedTokens: 0,
            relevance: 0.0,
            selected: false,
            status: ContextTraceStatus.notSearched,
            reason: '本轮提问未涉及时间或宿主环境',
          ),
        ],
      );
    }

    final local = request.now.toLocal();
    final offset = local.timeZoneOffset;
    final sign = offset.isNegative ? '-' : '+';
    final hh = offset.inHours.abs().toString().padLeft(2, '0');
    final mm = (offset.inMinutes.abs() % 60).toString().padLeft(2, '0');
    final deviceTz = '${local.timeZoneName} (UTC$sign$hh:$mm)';
    final profileTimezone = await _resolveProfileTimezone(request);

    final weekdays = const ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    final weekday = weekdays[(local.weekday - 1).clamp(0, 6)];
    final datePart =
        '${local.year}-${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')} $weekday';
    final needsClock = query.isNotEmpty && _exactClockCue.hasMatch(query);
    final timeSummary = needsClock
        ? '$datePart ${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}'
        : datePart;

    final parts = <String>[
      '当前设备日期：$timeSummary（$deviceTz）',
      if (profileTimezone.isNotEmpty && profileTimezone != deviceTz)
        '用户常用时区：$profileTimezone',
      '运行平台：${Platform.operatingSystem}',
      if (request.workspace != null && request.projectId != null)
        '当前工作区：${request.workspace!.name}',
    ];
    final text = parts.join('；');
    final versionTag = needsClock
        ? 'env:${local.year}${local.month}${local.day}${local.hour}${local.minute}:$deviceTz:$profileTimezone'
        : 'env:${local.year}${local.month}${local.day}:$deviceTz:$profileTimezone';
    return ContextSourceResult(
      candidates: [
        ContextCandidate(
          id: 'env:host',
          sourceKind: kind,
          bucket: ContextBudgetBucket.projectAndEnvironment,
          title: '日期与宿主环境',
          content: text,
          relevance: 0.68,
          version: versionTag,
          selectionReason: '本轮提问涉及时间或环境',
          estimatedTokens: ContextBudget.estimateText(text),
          priority: 55,
          isSensitive: profileTimezone.isNotEmpty,
        ),
      ],
    );
  }

  /// 仅在 `policy.userProfileEnabled == true` 时读取个人常用时区；迁移后只读受控记忆，遗忘后自动不再覆盖。
  Future<String> _resolveProfileTimezone(ContextGatherRequest request) async {
    final policy = request.policy;
    if (!policy.userProfileEnabled || policy.isTemporarySession) {
      return '';
    }
    final repo = memories;
    if (repo != null) {
      final timezoneEntries = <MemoryEntry>[];
      if (policy.legacyProfileCompatOnly) {
        final compat = await repo.listLegacyProfileCompatEntries(
          request.globalSettings.profileCompatEntryIds,
          now: request.now,
        );
        final tzEntry = compat['timezone'];
        if (tzEntry != null) timezoneEntries.add(tzEntry);
      } else if (policy.canReadMemory) {
        final authorized = await repo.listAuthorized(
          scope: policy.memoryReadScope,
          assistantId: request.assistant?.id,
          projectId: request.projectId,
          now: request.now,
        );
        for (final entry in authorized) {
          final topic = entry.topic.trim().toLowerCase();
          if (entry.legacyProfileField == 'timezone' ||
              topic == '常用时区' ||
              topic == '时区' ||
              topic == 'timezone') {
            timezoneEntries.add(entry);
          }
        }
      }
      if (timezoneEntries.isNotEmpty) {
        final kept = MemoryDisambiguator.disambiguateEntries(timezoneEntries)
            .kept;
        if (kept.isNotEmpty) {
          return _extractTimezoneValue(kept.first.content);
        }
      }
      // 已完成迁移到记忆事实源时，记忆中无条目即表示已清除/遗忘，绝不回读旧 profile。
      if (request.globalSettings.profileMigratedToMemory) {
        return '';
      }
    }
    if (request.globalSettings.profileMigratedToMemory) {
      return '';
    }
    return request.globalSettings.profile.timezone.trim();
  }

  static String _extractTimezoneValue(String raw) =>
      raw.trim().replaceFirst(_timezonePrefixPattern, '').trim();
}

/// 来源 9：生成式 UI 当前相关状态（#43 端口适配，共享动态预算）。
class GenerativeUiStateSource implements DetailedContextSource {
  const GenerativeUiStateSource(this.provider);

  final UiPerceptionContextProvider provider;

  @override
  ContextSourceKind get kind => ContextSourceKind.generativeUiState;

  @override
  bool isEnabled(EffectiveContextPolicy policy) => policy.uiPerceptionEnabled;

  @override
  Future<List<ContextCandidate>> gather(ContextGatherRequest request) async =>
      (await gatherDetailed(request)).candidates;

  @override
  Future<ContextSourceResult> gatherDetailed(
    ContextGatherRequest request,
  ) async {
    final fields = await provider.snapshotFor(
      conversationId: request.conversationId,
      query: request.queryText,
    );
    return ContextSourceResult(
      candidates: [
        for (final field in fields)
          if (field.summaryText.trim().isNotEmpty)
            ContextCandidate(
              id: 'ui:${field.id}',
              sourceKind: kind,
              bucket: ContextBudgetBucket.projectAndEnvironment,
              title: '${field.widgetType} · ${field.label}',
              content: '- [${field.label}] ${field.summaryText.trim()}',
              relevance: field.relevance,
              version: 'ui:${field.id}:${field.version}',
              selectionReason: '当前会话界面组件状态快照',
              estimatedTokens: ContextBudget.estimateText(field.summaryText),
              priority: 70,
              sourceRef: 'ui:${field.id}@${field.version}',
            ),
      ],
    );
  }
}

String _formatDate(DateTime dt) {
  final local = dt.toLocal();
  return '${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')}';
}
