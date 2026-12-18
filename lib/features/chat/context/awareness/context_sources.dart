import 'dart:io';

import '../../../../data/datasources/local/app_database.dart';
import '../../../../data/datasources/local/memory_search_fts.dart';
import '../../../../data/models/assistant.dart';
import '../../../../data/models/conversation_mode.dart';
import '../../../../data/models/memory_entry.dart';
import '../../../../data/models/personalization.dart';
import '../../../../data/repositories/conversation_repository.dart';
import '../../../../data/repositories/cross_conversation_queries.dart';
import '../../../../data/repositories/memory_governance.dart';
import '../../../../data/repositories/memory_repository.dart';
import '../../../../data/repositories/project_repository.dart';
import '../context_builder.dart';
import '../prompt_assembly.dart';
import 'context_awareness_models.dart';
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

/// 来源 3：用户资料与经版本校验的派生记忆摘要（25% 软预算桶）。
class UserProfileAndSummarySource implements ContextSource {
  const UserProfileAndSummarySource(this.memories);

  final MemoryRepository memories;

  @override
  ContextSourceKind get kind => ContextSourceKind.userProfileAndSummary;

  @override
  bool isEnabled(EffectiveContextPolicy policy) =>
      policy.personalizationEnabled &&
      !policy.isTemporarySession &&
      (policy.userProfileEnabled || policy.proactiveInjectionEnabled);

  @override
  Future<List<ContextCandidate>> gather(ContextGatherRequest request) async {
    final candidates = <ContextCandidate>[];
    final policy = request.policy;

    if (policy.userProfileEnabled &&
        request.globalSettings.profile.isNotEmpty) {
      final profileText = request.globalSettings.profile.toContextText();
      if (profileText.isNotEmpty) {
        final relevance = request.isOrdinaryQa ? 0.45 : 0.90;
        if (!request.isOrdinaryQa || request.explicitRecallCue) {
          candidates.add(
            ContextCandidate(
              id: 'profile:user',
              sourceKind: kind,
              bucket: ContextBudgetBucket.profileAndSummary,
              title: '用户档案',
              content: profileText,
              relevance: relevance,
              version:
                  'u:${request.globalSettings.updatedAt?.millisecondsSinceEpoch ?? 0}',
              selectionReason: '用户手动维护的基础档案',
              estimatedTokens: ContextBudget.estimateText(profileText),
              priority: 90,
            ),
          );
        }
      }
    }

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
      for (final (scopeType, ownerId, title) in scopeTargets) {
        if (request.isOrdinaryQa && !request.explicitRecallCue) continue;
        final summary = await memories.getValidSummary(
          scopeType: scopeType,
          ownerId: ownerId,
          now: request.now,
        );
        if (summary == null || summary.content.trim().isEmpty) continue;
        candidates.add(
          ContextCandidate(
            id: 'summary:${scopeType.name}:${ownerId ?? 'global'}',
            sourceKind: kind,
            bucket: ContextBudgetBucket.profileAndSummary,
            title: title,
            content: summary.content.trim(),
            relevance: scopeType == MemoryScopeType.project ? 0.86 : 0.78,
            version: 's:${summary.id}:v${summary.version}',
            selectionReason: '基于 ${summary.sourceEntryIds.length} 条有效记忆的已校验摘要',
            estimatedTokens: ContextBudget.estimateText(summary.content),
            priority: 75,
          ),
        );
      }
    }
    return candidates;
  }
}

/// 来源 4：授权长期记忆相关性检索（40% 软预算桶；权限优先，中文 FTS5 + 词元/可选向量混合排序）。
class LongTermMemorySource implements ContextSource {
  const LongTermMemorySource(this.memories);

  final MemoryRepository memories;

  @override
  ContextSourceKind get kind => ContextSourceKind.longTermMemory;

  @override
  bool isEnabled(EffectiveContextPolicy policy) =>
      policy.personalizationEnabled &&
      !policy.isTemporarySession &&
      policy.proactiveInjectionEnabled &&
      policy.canReadMemory;

  @override
  Future<List<ContextCandidate>> gather(ContextGatherRequest request) async {
    final query = request.retrievalQuery.trim();
    final minScore = request.explicitRecallCue
        ? 0.14
        : (request.isOrdinaryQa ? 0.58 : 0.24);

    final hits = query.isEmpty
        ? const <ScoredMemoryHit>[]
        : await memories.searchScored(
            query,
            scope: request.policy.memoryReadScope,
            assistantId: request.assistant?.id,
            projectId: request.projectId,
            useSemanticHybrid: request.policy.semanticHybridEnabled,
            maxCharacters: 12000,
            maxResults: 16,
            minScore: minScore,
            now: request.now,
          );

    final byId = <String, ContextCandidate>{};
    final entryById = <String, MemoryEntry>{};
    for (final hit in hits) {
      final entry = hit.entry;
      entryById[entry.id] = entry;
      final scopeLabel = switch (entry.scopeType) {
        MemoryScopeType.global => '全局',
        MemoryScopeType.assistant => '助手',
        MemoryScopeType.project => '项目',
      };
      final line =
          '- [$scopeLabel·${entry.category.label}·v${entry.revision}] ${entry.content}';
      byId[entry.id] = ContextCandidate(
        id: 'memory:${entry.id}',
        sourceKind: kind,
        bucket: ContextBudgetBucket.longTermMemory,
        title: '$scopeLabel记忆（${entry.category.label}）',
        content: line,
        relevance: hit.score,
        version: 'm:${entry.id}:v${entry.revision}',
        selectionReason: hit.matchedByFts
            ? '中文全文索引命中'
            : (hit.semanticScore != null ? '语义混合检索命中' : '关键词与词元相关命中'),
        estimatedTokens: ContextBudget.estimateText(line),
        priority: _memoryPriority(entry),
      );
    }

    // 非普通通用问答时，补充同作用域已置顶的长期记忆（避免遗漏用户明确置顶的关键约束）。
    if (!request.isOrdinaryQa) {
      final authorized = await memories.listAuthorized(
        scope: request.policy.memoryReadScope,
        assistantId: request.assistant?.id,
        projectId: request.projectId,
        now: request.now,
      );
      for (final entry in authorized) {
        if (!entry.pinned || byId.containsKey(entry.id)) continue;
        entryById[entry.id] = entry;
        final scopeLabel = entry.scopeType.label;
        final line =
            '- [$scopeLabel·${entry.category.label}·置顶·v${entry.revision}] ${entry.content}';
        byId[entry.id] = ContextCandidate(
          id: 'memory:${entry.id}',
          sourceKind: kind,
          bucket: ContextBudgetBucket.longTermMemory,
          title: '置顶$scopeLabel记忆',
          content: line,
          relevance: 0.72,
          version: 'm:${entry.id}:v${entry.revision}',
          selectionReason: '用户置顶记忆',
          estimatedTokens: ContextBudget.estimateText(line),
          priority: 95,
        );
      }
    }

    // L3 冲突仲裁：同分类下用户明确维护的记忆优先于模型推断/自动整理条目，抑制被覆盖的推断项。
    final explicitEntries = [
      for (final entry in entryById.values)
        if (_isExplicitlyMaintained(entry)) entry,
    ];
    if (explicitEntries.isNotEmpty) {
      byId.removeWhere((id, _) {
        final entry = entryById[id];
        if (entry == null || !_isModelInferred(entry)) return false;
        return explicitEntries.any(
          (explicit) =>
              explicit.id != entry.id &&
              explicit.category == entry.category &&
              lexicalSemanticSimilarity(explicit.content, entry.content) >=
                  0.55,
        );
      });
    }

    return byId.values.toList();
  }

  static bool _isExplicitlyMaintained(MemoryEntry entry) =>
      entry.pinned ||
      entry.sourceType == MemorySourceType.userExplicit ||
      entry.sourceType == MemorySourceType.userEdited;

  static bool _isModelInferred(MemoryEntry entry) =>
      entry.sourceType == MemorySourceType.modelInferred ||
      entry.sourceType == MemorySourceType.consolidated;

  static int _memoryPriority(MemoryEntry entry) {
    if (entry.pinned) return 95;
    if (entry.sourceType == MemorySourceType.userExplicit ||
        entry.sourceType == MemorySourceType.userEdited) {
      return 80;
    }
    if (entry.isUserConfirmed) return 65;
    if (_isModelInferred(entry)) return 30;
    return 45;
  }
}

/// 来源 5：近期其他授权会话相关摘要（20% 软预算桶）。
class RecentConversationsSource implements ContextSource {
  const RecentConversationsSource(this.db);

  final AppDatabase db;

  @override
  ContextSourceKind get kind => ContextSourceKind.recentConversations;

  @override
  bool isEnabled(EffectiveContextPolicy policy) =>
      policy.personalizationEnabled &&
      !policy.isTemporarySession &&
      policy.recentConversationsEnabled;

  @override
  Future<List<ContextCandidate>> gather(ContextGatherRequest request) async {
    if (request.isOrdinaryQa && !request.explicitRecallCue) return const [];
    final digests = await listRecentAuthorizedDigests(
      db,
      currentConversationId: request.conversationId,
      currentAssistantId: request.assistant?.id,
      currentProjectId: request.projectId,
      accessScope: request.policy.memoryReadScope,
      query: request.retrievalQuery,
      limit: request.policy.recentConversationLimit,
      lookbackDays: request.policy.lookbackDays,
      now: request.now,
    );

    final minScore = request.explicitRecallCue ? 0.05 : 0.18;
    final candidates = <ContextCandidate>[];
    for (final digest in digests) {
      if (digest.matchedScore < minScore) continue;
      final date = _formatDate(digest.updatedAt);
      final line =
          '- 「${digest.conversation.title}」（$date，会话 ${digest.conversation.id}）：${digest.summaryText}';
      candidates.add(
        ContextCandidate(
          id: 'recent_conv:${digest.conversation.id}',
          sourceKind: kind,
          bucket: ContextBudgetBucket.recentConversations,
          title: '近期会话「${digest.conversation.title}」',
          content: line,
          relevance: digest.matchedScore,
          version:
              'c:${digest.conversation.id}:${digest.updatedAt.millisecondsSinceEpoch}',
          selectionReason: request.explicitRecallCue
              ? '显式跨会话延续检索'
              : '近期授权会话主题相关',
          estimatedTokens: ContextBudget.estimateText(line),
          priority: 50,
        ),
      );
    }
    return candidates;
  }
}

/// 来源 7：当前项目资料与项目级指令（15% 软预算桶）。
class ProjectContextSource implements ContextSource {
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
  Future<List<ContextCandidate>> gather(ContextGatherRequest request) async {
    final projectId = request.projectId;
    if (projectId == null || projectId.isEmpty) return const [];
    final project = await projects.get(projectId);
    if (project == null) return const [];

    final candidates = <ContextCandidate>[];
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
    if (lines.length <= 1) return const [];

    final text = lines.join('\n');
    candidates.add(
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
      ),
    );
    return candidates;
  }
}

/// 来源 8：按需宿主观察（日期、时区与工作区摘要，共享 15% 软预算桶；默认避免分钟级抖动破坏提示词前缀缓存）。
class HostEnvironmentSource implements ContextSource {
  const HostEnvironmentSource();

  static final _timeOrEnvCue = RegExp(
    r'(今天|昨天|明天|后天|前天|本周|下周|上周|本月|下月|今年|去年|明年|周几|星期|日期|几号|几点|现在时间|当前时间|时区|日程|截止|倒计时|提醒|系统|平台|设备|工作区|today|tomorrow|yesterday|date|time|timezone|weekday|schedule|deadline|calendar|platform|workspace)',
    caseSensitive: false,
  );

  static final _exactClockCue = RegExp(
    r'(几点|现在时间|当前时间|几点钟|what time|current time)',
    caseSensitive: false,
  );

  @override
  ContextSourceKind get kind => ContextSourceKind.hostEnvironment;

  @override
  bool isEnabled(EffectiveContextPolicy policy) =>
      policy.environmentContextEnabled;

  @override
  Future<List<ContextCandidate>> gather(ContextGatherRequest request) async {
    final query = request.queryText.trim();
    final hasCue = query.isNotEmpty && _timeOrEnvCue.hasMatch(query);
    if (!hasCue) {
      return const [];
    }

    final local = request.now.toLocal();
    final offset = local.timeZoneOffset;
    final sign = offset.isNegative ? '-' : '+';
    final hh = offset.inHours.abs().toString().padLeft(2, '0');
    final mm = (offset.inMinutes.abs() % 60).toString().padLeft(2, '0');
    final deviceTz = '${local.timeZoneName} (UTC$sign$hh:$mm)';
    final profileTimezone = request.policy.userProfileEnabled
        ? request.globalSettings.profile.timezone.trim()
        : '';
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
    return [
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
    ];
  }
}

/// 来源 9：生成式 UI 当前相关状态（#43 端口适配，共享动态预算）。
class GenerativeUiStateSource implements ContextSource {
  const GenerativeUiStateSource(this.provider);

  final UiPerceptionContextProvider provider;

  @override
  ContextSourceKind get kind => ContextSourceKind.generativeUiState;

  @override
  bool isEnabled(EffectiveContextPolicy policy) => policy.uiPerceptionEnabled;

  @override
  Future<List<ContextCandidate>> gather(ContextGatherRequest request) async {
    final fields = await provider.snapshotFor(
      conversationId: request.conversationId,
      query: request.queryText,
    );
    return [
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
          ),
    ];
  }
}

String _formatDate(DateTime dt) {
  final local = dt.toLocal();
  return '${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')}';
}
