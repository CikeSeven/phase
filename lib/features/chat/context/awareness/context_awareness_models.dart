import '../../../../data/models/assistant.dart';
import '../../../../data/models/chat_message.dart';
import '../../../../data/models/chat_request.dart';
import '../../../../data/models/memory_entry.dart';
import '../../../../data/models/personalization.dart';
import '../../../../data/models/workspace.dart';
import '../../../memory/memory_retrieval_service.dart';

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

/// 单条候选或来源的装配决策状态（供调试面板清晰区分入选、过滤、冲突与复用）。
enum ContextTraceStatus {
  selected('已入选'),
  disabled('未启用'),
  notSearched('未检索'),
  belowThreshold('低于阈值'),
  scopeMismatch('作用域不符'),
  conflict('冲突淘汰'),
  deduplicated('重复去重'),
  timeout('超时跳过'),
  budgetTrimmed('预算裁剪'),
  snapshotReused('复用快照');

  const ContextTraceStatus(this.label);
  final String label;
}

/// 单个上下文候选片段：携带稳定去重 ID、版本、相关度、消歧元数据与估算 Token。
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
    this.memoryEntryId,
    this.sourceEntryIds = const [],
    this.memoryTopic,
    this.memoryCondition,
    this.memoryScopeType,
    this.memoryOwnerId,
    this.memorySourcePriority,
    this.isLocked = false,
    this.isUserConfirmed = false,
    this.memoryConfirmedAt,
    this.memoryRevision,
    this.memoryUpdatedAt,
    this.digestSegment,
    this.coverageLabel,
    this.sourceRef,
    this.usedCache = false,
    this.traceMetadata = const {},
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

  /// 同分打破权重（如用户档案、当前项目指令、置顶记忆；不作为冲突覆写规则）。
  final int priority;
  final bool isSensitive;

  /// 长期记忆统一消歧元数据（仅记忆来源填充）。
  final String? memoryEntryId;

  /// 该候选聚合引用的底层记忆条目 ID 列表（核心信息、个人摘要与单条记忆均填充，用于跨层去重与调试归因）。
  final List<String> sourceEntryIds;

  /// 该候选覆盖的全部底层记忆条目 ID 集合。
  Set<String> get effectiveSourceEntryIds => {
    if (memoryEntryId != null && memoryEntryId!.isNotEmpty) memoryEntryId!,
    for (final id in sourceEntryIds)
      if (id.isNotEmpty) id,
  };
  final String? memoryTopic;
  final String? memoryCondition;
  final MemoryScopeType? memoryScopeType;
  final String? memoryOwnerId;
  final int? memorySourcePriority;
  final bool isLocked;
  final bool isUserConfirmed;
  final DateTime? memoryConfirmedAt;
  final int? memoryRevision;
  final DateTime? memoryUpdatedAt;

  /// 近期会话与溯源脱敏元数据（`'overview'` / `'verbatim'` / `'mixed'`）。
  final String? digestSegment;
  final String? coverageLabel;
  final String? sourceRef;
  final bool usedCache;

  /// 附加脱敏诊断字段（绝不含用户正文、向量或密钥）。
  final Map<String, dynamic> traceMetadata;

  ContextCandidate copyWith({
    String? content,
    int? estimatedTokens,
    String? selectionReason,
    double? relevance,
    int? priority,
    Map<String, dynamic>? traceMetadata,
  }) => ContextCandidate(
    id: id,
    sourceKind: sourceKind,
    bucket: bucket,
    title: title,
    content: content ?? this.content,
    relevance: relevance ?? this.relevance,
    version: version,
    selectionReason: selectionReason ?? this.selectionReason,
    estimatedTokens: estimatedTokens ?? this.estimatedTokens,
    priority: priority ?? this.priority,
    isSensitive: isSensitive,
    memoryEntryId: memoryEntryId,
    sourceEntryIds: sourceEntryIds,
    memoryTopic: memoryTopic,
    memoryCondition: memoryCondition,
    memoryScopeType: memoryScopeType,
    memoryOwnerId: memoryOwnerId,
    memorySourcePriority: memorySourcePriority,
    isLocked: isLocked,
    isUserConfirmed: isUserConfirmed,
    memoryConfirmedAt: memoryConfirmedAt,
    memoryRevision: memoryRevision,
    memoryUpdatedAt: memoryUpdatedAt,
    digestSegment: digestSegment,
    coverageLabel: coverageLabel,
    sourceRef: sourceRef,
    usedCache: usedCache,
    traceMetadata: traceMetadata ?? this.traceMetadata,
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
    ContextTraceStatus? status,
    this.winnerId,
    this.metadata = const {},
  }) : status =
           status ??
           (selected
               ? ContextTraceStatus.selected
               : ContextTraceStatus.budgetTrimmed);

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
  final ContextTraceStatus status;

  /// 冲突或去重淘汰时指向获选条目 ID。
  final String? winnerId;

  /// 仅存脱敏统计元数据（如 `digestSegment`、`coverageLabel`、`scoringPath`、`fallbackReason`）。
  final Map<String, dynamic> metadata;

  ContextTraceItem copyWith({
    bool? selected,
    bool? truncated,
    String? reason,
    ContextTraceStatus? status,
    String? winnerId,
    Map<String, dynamic>? metadata,
  }) => ContextTraceItem(
    candidateId: candidateId,
    sourceKind: sourceKind,
    bucket: bucket,
    title: title,
    version: version,
    estimatedTokens: estimatedTokens,
    relevance: relevance,
    selected: selected ?? this.selected,
    truncated: truncated ?? this.truncated,
    reason: reason ?? this.reason,
    status: status ?? this.status,
    winnerId: winnerId ?? this.winnerId,
    metadata: metadata ?? this.metadata,
  );

  Map<String, dynamic> toSafeJson() => {
    'id': candidateId,
    'source': sourceKind.name,
    'bucket': bucket.name,
    'version': version,
    'tokens': estimatedTokens,
    'relevance': double.parse(relevance.toStringAsFixed(3)),
    'selected': selected,
    'status': status.name,
    if (truncated) 'truncated': true,
    if (winnerId != null && winnerId!.isNotEmpty) 'winnerId': winnerId,
    'reason': reason,
    if (metadata.isNotEmpty) 'metadata': metadata,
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
    this.isSelfInfoQuery = false,
    this.isPureChitChat = false,
    this.snapshotReused = false,
    this.executionIntent = 'actualSend',
    this.isLocalEstimate = false,
    this.retrievalPath,
    this.vectorFallbackReason,
    this.cacheHits = 0,
  });

  final DateTime assembledAt;
  final String snapshotVersion;
  final String authorizationFingerprint;
  final bool isTemporarySession;
  final bool personalizationEnabled;
  final bool isOrdinaryQa;
  final bool isSelfInfoQuery;
  final bool isPureChitChat;
  final bool explicitRecallCue;
  final bool snapshotReused;
  final String executionIntent;
  final bool isLocalEstimate;
  final String? retrievalPath;
  final String? vectorFallbackReason;
  final int cacheHits;
  final ContextBudgetAllocation budget;
  final List<ContextTraceItem> traces;
  final Map<ContextSourceKind, String> sourceErrors;
  final int durationMs;

  List<ContextTraceItem> get selectedTraces =>
      traces.where((t) => t.selected).toList();

  List<ContextTraceItem> get skippedTraces =>
      traces.where((t) => !t.selected).toList();

  ContextAssemblyDiagnostics copyWith({
    DateTime? assembledAt,
    bool? snapshotReused,
    String? executionIntent,
    bool? isLocalEstimate,
    List<ContextTraceItem>? traces,
    int? durationMs,
  }) => ContextAssemblyDiagnostics(
    assembledAt: assembledAt ?? this.assembledAt,
    snapshotVersion: snapshotVersion,
    authorizationFingerprint: authorizationFingerprint,
    isTemporarySession: isTemporarySession,
    personalizationEnabled: personalizationEnabled,
    isOrdinaryQa: isOrdinaryQa,
    isSelfInfoQuery: isSelfInfoQuery,
    isPureChitChat: isPureChitChat,
    explicitRecallCue: explicitRecallCue,
    snapshotReused: snapshotReused ?? this.snapshotReused,
    executionIntent: executionIntent ?? this.executionIntent,
    isLocalEstimate: isLocalEstimate ?? this.isLocalEstimate,
    retrievalPath: retrievalPath,
    vectorFallbackReason: vectorFallbackReason,
    cacheHits: cacheHits,
    budget: budget,
    traces: traces ?? this.traces,
    sourceErrors: sourceErrors,
    durationMs: durationMs ?? this.durationMs,
  );

  /// 生成仅含来源类型、版本、Token 估算与决策原因的脱敏元数据（绝不含用户正文）。
  Map<String, dynamic> toSafeMetadataJson() => {
    'snapshotVersion': snapshotVersion,
    'authFingerprint': authorizationFingerprint,
    'isTemporarySession': isTemporarySession,
    'personalizationEnabled': personalizationEnabled,
    'isOrdinaryQa': isOrdinaryQa,
    'isSelfInfoQuery': isSelfInfoQuery,
    'isPureChitChat': isPureChitChat,
    'explicitRecallCue': explicitRecallCue,
    'snapshotReused': snapshotReused,
    'executionIntent': executionIntent,
    'isLocalEstimate': isLocalEstimate,
    if (retrievalPath != null) 'retrievalPath': retrievalPath,
    if (vectorFallbackReason != null)
      'vectorFallbackReason': vectorFallbackReason,
    'cacheHits': cacheHits,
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
    this.executionIntent = RetrievalExecutionIntent.actualSend,
    this.minimalUserQuery = '',
    this.isSelfInfoQuery = false,
    this.isPureChitChat = false,
    this.hasTopicShift = false,
    this.mentionsEnvironment = false,
    this.bucketBudgets = const {},
    this.deadline,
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
  final String minimalUserQuery;
  final Set<String> entities;
  final bool isOrdinaryQa;
  final bool isSelfInfoQuery;
  final bool isPureChitChat;
  final bool explicitRecallCue;
  final bool hasTopicShift;
  final bool mentionsEnvironment;
  final RetrievalExecutionIntent executionIntent;
  final Map<ContextBudgetBucket, int> bucketBudgets;
  final DateTime? deadline;
  final DateTime now;

  /// 仅含当前用户原话的最小查询文本（用于获准的远端向量查询，不拼项目名与历史提示）。
  String get effectiveMinimalQuery => minimalUserQuery.trim().isNotEmpty
      ? minimalUserQuery.trim()
      : queryText.trim();
}

/// 单一上下文来源的详细采集结果：包含入选候选、早期过滤轨迹与脱敏检索统计。
class ContextSourceResult {
  const ContextSourceResult({
    this.candidates = const [],
    this.earlyTraces = const [],
    this.retrievalPath,
    this.vectorFallbackReason,
    this.cacheHits = 0,
    this.isLocalEstimate = false,
  });

  static const empty = ContextSourceResult();

  final List<ContextCandidate> candidates;
  final List<ContextTraceItem> earlyTraces;
  final String? retrievalPath;
  final String? vectorFallbackReason;
  final int cacheHits;
  final bool isLocalEstimate;
}

/// 统一上下文来源接口：可插拔注册进 `ContextOrchestrator`。
abstract interface class ContextSource {
  ContextSourceKind get kind;

  /// 是否在当前授权策略下启用该来源（权限过滤优先于检索执行）。
  bool isEnabled(EffectiveContextPolicy policy);

  /// 采集当前轮次的候选片段（失败或超时由编排器统一捕获回退，不阻塞主聊天）。
  Future<List<ContextCandidate>> gather(ContextGatherRequest request);
}

/// 支持上报早期过滤原因与检索统计的扩展上下文来源接口（与旧 [ContextSource] 完全兼容）。
abstract interface class DetailedContextSource implements ContextSource {
  Future<ContextSourceResult> gatherDetailed(ContextGatherRequest request);
}

extension ContextSourceGatherDetailed on ContextSource {
  /// 统一详细采集入口：实现 [DetailedContextSource] 时直接返回详细结果，否则兼容包装 [gather]。
  Future<ContextSourceResult> gatherDetailed(
    ContextGatherRequest request,
  ) async {
    final self = this;
    if (self is DetailedContextSource) {
      return self.gatherDetailed(request);
    }
    final candidates = await gather(request);
    return ContextSourceResult(candidates: candidates);
  }
}
