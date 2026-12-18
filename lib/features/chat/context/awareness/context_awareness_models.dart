import '../../../../data/models/assistant.dart';
import '../../../../data/models/chat_message.dart';
import '../../../../data/models/chat_request.dart';
import '../../../../data/models/personalization.dart';
import '../../../../data/models/workspace.dart';

/// 主动上下文感知的 9 类统一来源（对应设计方案 §4）。
enum ContextSourceKind {
  assistantIdentity('助手身份与人格'),
  userInstructions('用户全局指令'),
  userProfileAndSummary('用户资料与记忆摘要'),
  longTermMemory('长期记忆'),
  recentConversations('近期其他会话'),
  crossConversationHistory('跨会话历史'),
  projectContext('项目资料与指令'),
  hostEnvironment('时间、时区与工作区'),
  generativeUiState('生成式 UI 状态');

  const ContextSourceKind(this.label);
  final String label;
}

/// 额外个性化上下文的 4 个软预算桶（初始软配比 25% / 40% / 20% / 15%，桶间可借用余额）。
enum ContextBudgetBucket {
  profileAndSummary('用户资料与摘要'),
  longTermMemory('相关长期记忆'),
  recentConversations('近期会话'),
  projectAndEnvironment('项目、环境与界面');

  const ContextBudgetBucket(this.label);
  final String label;
}

/// 单个上下文候选片段：携带稳定去重 ID、版本、相关度与估算 Token。
class ContextCandidate {
  const ContextCandidate({
    required this.id,
    required this.sourceKind,
    required this.bucket,
    required this.title,
    required this.content,
    required this.relevance,
    required this.version,
    required this.selectionReason,
    required this.estimatedTokens,
    this.priority = 0,
    this.isSensitive = true,
  });

  final String id;
  final ContextSourceKind sourceKind;
  final ContextBudgetBucket bucket;

  /// 用于调试面板展示的简短非敏感标题。
  final String title;

  /// 实际注入到请求快照的正文。
  final String content;

  /// 归一化相关度得分（越高越优先保留）。
  final double relevance;

  /// 版本标记（如记忆 revision、摘要版本或更新时间哈希），用于快照变更检测与失效。
  final String version;
  final String selectionReason;
  final int estimatedTokens;

  /// 同分打破权重（如用户档案、当前项目指令、置顶记忆）。
  final int priority;
  final bool isSensitive;

  ContextCandidate copyWith({
    String? content,
    int? estimatedTokens,
    String? selectionReason,
  }) => ContextCandidate(
    id: id,
    sourceKind: sourceKind,
    bucket: bucket,
    title: title,
    content: content ?? this.content,
    relevance: relevance,
    version: version,
    selectionReason: selectionReason ?? this.selectionReason,
    estimatedTokens: estimatedTokens ?? this.estimatedTokens,
    priority: priority,
    isSensitive: isSensitive,
  );
}

/// 单条候选的装配决策轨迹（供请求调试面板与非敏感诊断元数据使用）。
class ContextTraceItem {
  const ContextTraceItem({
    required this.candidateId,
    required this.sourceKind,
    required this.bucket,
    required this.title,
    required this.version,
    required this.estimatedTokens,
    required this.relevance,
    required this.selected,
    required this.reason,
    this.truncated = false,
  });

  final String candidateId;
  final ContextSourceKind sourceKind;
  final ContextBudgetBucket bucket;
  final String title;
  final String version;
  final int estimatedTokens;
  final double relevance;
  final bool selected;
  final bool truncated;
  final String reason;

  Map<String, dynamic> toSafeJson() => {
    'id': candidateId,
    'source': sourceKind.name,
    'bucket': bucket.name,
    'version': version,
    'tokens': estimatedTokens,
    'relevance': double.parse(relevance.toStringAsFixed(3)),
    'selected': selected,
    if (truncated) 'truncated': true,
    'reason': reason,
  };
}

/// 本次请求的额外个性化预算分配明细。
class ContextBudgetAllocation {
  const ContextBudgetAllocation({
    required this.effectiveInputWindow,
    required this.availableRemainingTokens,
    required this.totalBudgetTokens,
    required this.usedTokens,
    required this.bucketBudgets,
    required this.bucketUsed,
    required this.borrowedTokens,
  });

  static const empty = ContextBudgetAllocation(
    effectiveInputWindow: 0,
    availableRemainingTokens: 0,
    totalBudgetTokens: 0,
    usedTokens: 0,
    bucketBudgets: {},
    bucketUsed: {},
    borrowedTokens: 0,
  );

  final int effectiveInputWindow;
  final int availableRemainingTokens;
  final int totalBudgetTokens;
  final int usedTokens;
  final Map<ContextBudgetBucket, int> bucketBudgets;
  final Map<ContextBudgetBucket, int> bucketUsed;
  final int borrowedTokens;

  Map<String, dynamic> toJson() => {
    'effectiveInputWindow': effectiveInputWindow,
    'availableRemainingTokens': availableRemainingTokens,
    'totalBudgetTokens': totalBudgetTokens,
    'usedTokens': usedTokens,
    'borrowedTokens': borrowedTokens,
    'bucketUsed': {
      for (final entry in bucketUsed.entries) entry.key.name: entry.value,
    },
  };
}

/// 一次主动上下文装配的完整诊断结果（不含敏感正文，可安全写入请求快照与调试面板）。
class ContextAssemblyDiagnostics {
  const ContextAssemblyDiagnostics({
    required this.assembledAt,
    required this.snapshotVersion,
    required this.authorizationFingerprint,
    required this.isTemporarySession,
    required this.personalizationEnabled,
    required this.isOrdinaryQa,
    required this.explicitRecallCue,
    required this.budget,
    required this.traces,
    required this.sourceErrors,
    required this.durationMs,
  });

  final DateTime assembledAt;
  final String snapshotVersion;
  final String authorizationFingerprint;
  final bool isTemporarySession;
  final bool personalizationEnabled;
  final bool isOrdinaryQa;
  final bool explicitRecallCue;
  final ContextBudgetAllocation budget;
  final List<ContextTraceItem> traces;
  final Map<ContextSourceKind, String> sourceErrors;
  final int durationMs;

  List<ContextTraceItem> get selectedTraces =>
      traces.where((t) => t.selected).toList();

  List<ContextTraceItem> get skippedTraces =>
      traces.where((t) => !t.selected).toList();

  /// 生成仅含来源类型、版本、Token 估算与决策原因的脱敏元数据（绝不含用户正文）。
  Map<String, dynamic> toSafeMetadataJson() => {
    'snapshotVersion': snapshotVersion,
    'authFingerprint': authorizationFingerprint,
    'isTemporarySession': isTemporarySession,
    'personalizationEnabled': personalizationEnabled,
    'isOrdinaryQa': isOrdinaryQa,
    'explicitRecallCue': explicitRecallCue,
    'durationMs': durationMs,
    'budget': budget.toJson(),
    'selectedCount': selectedTraces.length,
    'skippedCount': skippedTraces.length,
    'traces': [for (final t in traces) t.toSafeJson()],
    if (sourceErrors.isNotEmpty)
      'sourceErrors': {
        for (final entry in sourceErrors.entries) entry.key.name: entry.value,
      },
  };
}

/// 上下文编排器的输出结果：稳定系统前缀 + 单条有版本的临时动态上下文快照 + 诊断信息。
class ContextAssemblySnapshot {
  const ContextAssemblySnapshot({
    required this.stableSystemPrompt,
    required this.diagnostics,
    this.dynamicMessage,
  });

  final String stableSystemPrompt;

  /// 临时动态上下文消息：不持久化到 `messages` 表，不进入滚动摘要，每次请求按最新授权重新投影。
  final ResolvedMessage? dynamicMessage;
  final ContextAssemblyDiagnostics diagnostics;
}

/// 传递给每个 [ContextSource] 的不可变采集输入。
class ContextGatherRequest {
  const ContextGatherRequest({
    required this.conversationId,
    required this.policy,
    required this.globalSettings,
    required this.queryText,
    required this.retrievalQuery,
    required this.entities,
    required this.isOrdinaryQa,
    required this.explicitRecallCue,
    required this.now,
    this.assistant,
    this.projectId,
    this.projectName,
    this.workspace,
    this.recentMessages = const [],
  });

  final String conversationId;
  final EffectiveContextPolicy policy;
  final GlobalPersonalizationSettings globalSettings;
  final Assistant? assistant;
  final String? projectId;
  final String? projectName;
  final WorkspaceSnapshot? workspace;
  final List<ChatMessage> recentMessages;
  final String queryText;
  final String retrievalQuery;
  final Set<String> entities;
  final bool isOrdinaryQa;
  final bool explicitRecallCue;
  final DateTime now;
}

/// 统一上下文来源接口：可插拔注册进 `ContextOrchestrator`。
abstract interface class ContextSource {
  ContextSourceKind get kind;

  /// 是否在当前授权策略下启用该来源（权限过滤优先于检索执行）。
  bool isEnabled(EffectiveContextPolicy policy);

  /// 采集当前轮次的候选片段（失败或超时由编排器统一捕获回退，不阻塞主聊天）。
  Future<List<ContextCandidate>> gather(ContextGatherRequest request);
}
