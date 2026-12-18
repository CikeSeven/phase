import 'dart:convert';

import 'memory_entry.dart';
import 'token_usage.dart';

/// 异步记忆整理（Dreaming）任务状态。
enum ConsolidationJobStatus {
  queued('排队中'),
  running('整理中'),
  awaitingApproval('待审批'),
  completed('已完成'),
  failed('失败'),
  cancelled('已取消'),
  rejected('已拒绝');

  const ConsolidationJobStatus(this.label);

  final String label;

  bool get isTerminal =>
      this == completed ||
      this == failed ||
      this == cancelled ||
      this == rejected;

  static ConsolidationJobStatus fromName(String? raw) =>
      values.where((v) => v.name == raw).firstOrNull ?? queued;
}

/// 整理模型产出的结构化候选操作类型。
enum ConsolidationCandidateOpKind {
  create('新增记忆'),
  update('更新记忆'),
  replace('替换记忆'),
  merge('合并记忆'),
  disable('停用记忆'),
  rebuildSummary('更新摘要');

  const ConsolidationCandidateOpKind(this.label);

  final String label;

  static ConsolidationCandidateOpKind? tryParse(String? raw) =>
      values.where((v) => v.name == raw).firstOrNull;
}

/// 候选操作处理状态：区分待处理、已提交、用户拒绝、过期、失败与被其他编辑失效。
enum CandidateOpResolutionStatus {
  pending('待处理'),
  approved('已写入'),
  rejected('已忽略'),
  expired('已过期'),
  failed('写入失败'),
  invalidated('已失效');

  const CandidateOpResolutionStatus(this.label);

  final String label;

  static CandidateOpResolutionStatus? tryParse(String? raw) =>
      values.where((v) => v.name == raw).firstOrNull;
}

/// 整理模型输出的单条结构化候选操作；必须经过宿主校验后才能事务提交。
class ConsolidationCandidateOp {
  const ConsolidationCandidateOp({
    required this.id,
    required this.kind,
    required this.scopeType,
    this.ownerId,
    this.targetId,
    this.targetIds = const [],
    this.expectedRevision,
    this.expectedRevisions = const {},
    this.content = '',
    this.topic = '',
    this.category = MemoryCategory.fact,
    this.sourceMessageIds = const [],
    this.reason = '',
    this.confidence = 0.7,
    this.pinned = false,
    this.expiresAt,
    this.approved,
    this.resolutionStatus,
    this.resolutionDetail,
  });

  final String id;
  final ConsolidationCandidateOpKind kind;
  final MemoryScopeType scopeType;
  final String? ownerId;
  final String? targetId;
  final List<String> targetIds;
  final int? expectedRevision;
  final Map<String, int> expectedRevisions;
  final String content;
  final String topic;
  final MemoryCategory category;
  final List<String> sourceMessageIds;
  final String reason;
  final double confidence;
  final bool pinned;
  final DateTime? expiresAt;

  /// null = 待处理；true = 已批准/提交；false = 已拒绝/跳过/失败/过期。
  final bool? approved;

  /// 细分处理状态（为空时按 [approved] 兼容推断）。
  final CandidateOpResolutionStatus? resolutionStatus;

  /// 过期、失败或冲突说明（脱敏）。
  final String? resolutionDetail;

  CandidateOpResolutionStatus get effectiveStatus {
    if (resolutionStatus != null) return resolutionStatus!;
    if (approved == null) return CandidateOpResolutionStatus.pending;
    return approved!
        ? CandidateOpResolutionStatus.approved
        : CandidateOpResolutionStatus.rejected;
  }

  ConsolidationCandidateOp copyWith({
    bool? approved,
    CandidateOpResolutionStatus? resolutionStatus,
    String? resolutionDetail,
    bool clearResolutionDetail = false,
    String? content,
    String? topic,
    MemoryCategory? category,
  }) => ConsolidationCandidateOp(
    id: id,
    kind: kind,
    scopeType: scopeType,
    ownerId: ownerId,
    targetId: targetId,
    targetIds: targetIds,
    expectedRevision: expectedRevision,
    expectedRevisions: expectedRevisions,
    content: content ?? this.content,
    topic: topic ?? this.topic,
    category: category ?? this.category,
    sourceMessageIds: sourceMessageIds,
    reason: reason,
    confidence: confidence,
    pinned: pinned,
    expiresAt: expiresAt,
    approved: approved ?? this.approved,
    resolutionStatus: resolutionStatus ?? this.resolutionStatus,
    resolutionDetail: clearResolutionDetail
        ? null
        : (resolutionDetail ?? this.resolutionDetail),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'kind': kind.name,
    'scopeType': scopeType.name,
    if (ownerId != null) 'ownerId': ownerId,
    if (targetId != null) 'targetId': targetId,
    if (targetIds.isNotEmpty) 'targetIds': targetIds,
    if (expectedRevision != null) 'expectedRevision': expectedRevision,
    if (expectedRevisions.isNotEmpty) 'expectedRevisions': expectedRevisions,
    'content': content,
    if (topic.isNotEmpty) 'topic': topic,
    'category': category.name,
    'sourceMessageIds': sourceMessageIds,
    if (reason.isNotEmpty) 'reason': reason,
    'confidence': confidence,
    if (pinned) 'pinned': true,
    if (expiresAt != null) 'expiresAt': expiresAt!.toIso8601String(),
    if (approved != null) 'approved': approved,
    if (resolutionStatus != null) 'resolutionStatus': resolutionStatus!.name,
    if (resolutionDetail != null && resolutionDetail!.isNotEmpty)
      'resolutionDetail': resolutionDetail,
  };

  factory ConsolidationCandidateOp.fromJson(Map<String, dynamic> json) =>
      ConsolidationCandidateOp(
        id: json['id'] as String? ?? '',
        kind:
            ConsolidationCandidateOpKind.tryParse(json['kind'] as String?) ??
            ConsolidationCandidateOpKind.create,
        scopeType: MemoryScopeType.fromName(json['scopeType'] as String?),
        ownerId: json['ownerId'] as String?,
        targetId: json['targetId'] as String?,
        targetIds: [
          for (final item in json['targetIds'] as List? ?? const [])
            if (item is String) item,
        ],
        expectedRevision: (json['expectedRevision'] as num?)?.toInt(),
        expectedRevisions: {
          for (final entry
              in (json['expectedRevisions'] as Map? ?? const {}).entries)
            if (entry.key is String && entry.value is num)
              entry.key as String: (entry.value as num).toInt(),
        },
        content: json['content'] as String? ?? '',
        topic: json['topic'] as String? ?? '',
        category: MemoryCategory.fromName(json['category'] as String?),
        sourceMessageIds: [
          for (final item in json['sourceMessageIds'] as List? ?? const [])
            if (item is String) item,
        ],
        reason: json['reason'] as String? ?? '',
        confidence: ((json['confidence'] as num?)?.toDouble() ?? 0.7).clamp(
          0.0,
          1.0,
        ),
        pinned: json['pinned'] as bool? ?? false,
        expiresAt: json['expiresAt'] is String
            ? DateTime.tryParse(json['expiresAt'] as String)
            : null,
        approved: json['approved'] as bool?,
        resolutionStatus: CandidateOpResolutionStatus.tryParse(
          json['resolutionStatus'] as String?,
        ),
        resolutionDetail: json['resolutionDetail'] as String?,
      );
}

/// 每个会话的增量整理持久化检查点与待整理/重试调度状态。
class MemoryConsolidationCheckpoint {
  const MemoryConsolidationCheckpoint({
    required this.conversationId,
    required this.messageCount,
    required this.versionHash,
    required this.updatedAt,
    this.lastMessageId,
    this.lastMessageAt,
    this.pendingLastMessageId,
    this.pendingMessageCount = 0,
    this.dueAt,
    this.lastActivityAt,
    this.failedBatchHash,
    this.consecutiveFailures = 0,
    this.nextRetryAt,
    this.lastFailureReason,
  });

  final String conversationId;
  final String? lastMessageId;
  final DateTime? lastMessageAt;
  final int messageCount;
  final String versionHash;
  final String? pendingLastMessageId;
  final int pendingMessageCount;
  final DateTime? dueAt;
  final DateTime? lastActivityAt;
  final String? failedBatchHash;
  final int consecutiveFailures;
  final DateTime? nextRetryAt;
  final String? lastFailureReason;
  final DateTime updatedAt;

  bool get hasPendingWork => pendingLastMessageId != null || dueAt != null;

  bool isInRetryCooldown(DateTime now) =>
      nextRetryAt != null && nextRetryAt!.isAfter(now);

  MemoryConsolidationCheckpoint copyWith({
    String? lastMessageId,
    DateTime? lastMessageAt,
    int? messageCount,
    String? versionHash,
    String? pendingLastMessageId,
    bool clearPendingLastMessageId = false,
    int? pendingMessageCount,
    DateTime? dueAt,
    bool clearDueAt = false,
    DateTime? lastActivityAt,
    String? failedBatchHash,
    bool clearFailureState = false,
    int? consecutiveFailures,
    DateTime? nextRetryAt,
    String? lastFailureReason,
    DateTime? updatedAt,
  }) => MemoryConsolidationCheckpoint(
    conversationId: conversationId,
    lastMessageId: lastMessageId ?? this.lastMessageId,
    lastMessageAt: lastMessageAt ?? this.lastMessageAt,
    messageCount: messageCount ?? this.messageCount,
    versionHash: versionHash ?? this.versionHash,
    pendingLastMessageId: clearPendingLastMessageId
        ? null
        : (pendingLastMessageId ?? this.pendingLastMessageId),
    pendingMessageCount: pendingMessageCount ?? this.pendingMessageCount,
    dueAt: clearDueAt ? null : (dueAt ?? this.dueAt),
    lastActivityAt: lastActivityAt ?? this.lastActivityAt,
    failedBatchHash: clearFailureState
        ? null
        : (failedBatchHash ?? this.failedBatchHash),
    consecutiveFailures: clearFailureState
        ? 0
        : (consecutiveFailures ?? this.consecutiveFailures),
    nextRetryAt: clearFailureState ? null : (nextRetryAt ?? this.nextRetryAt),
    lastFailureReason: clearFailureState
        ? null
        : (lastFailureReason ?? this.lastFailureReason),
    updatedAt: updatedAt ?? this.updatedAt,
  );
}

/// 持久化的异步整理任务记录（支持幂等键、重启恢复、审批挂起与独立用量统计）。
class MemoryConsolidationJob {
  const MemoryConsolidationJob({
    required this.id,
    required this.idempotencyKey,
    required this.conversationId,
    required this.sourceVersionHash,
    required this.status,
    required this.createdAt,
    this.assistantId,
    this.projectId,
    this.scopeSnapshot = const {},
    this.messageIds = const [],
    this.candidateOps = const [],
    this.modelProfileId,
    this.modelId,
    this.usage,
    this.latencyMs,
    this.estimatedCostUsd,
    this.errorMessage,
    this.startedAt,
    this.finishedAt,
  });

  final String id;
  final String idempotencyKey;
  final String conversationId;
  final String? assistantId;
  final String? projectId;
  final Map<String, dynamic> scopeSnapshot;
  final List<String> messageIds;
  final String sourceVersionHash;
  final ConsolidationJobStatus status;
  final List<ConsolidationCandidateOp> candidateOps;
  final String? modelProfileId;
  final String? modelId;
  final TokenUsage? usage;
  final int? latencyMs;
  final double? estimatedCostUsd;
  final String? errorMessage;
  final DateTime createdAt;
  final DateTime? startedAt;
  final DateTime? finishedAt;

  static const claimTokenKey = '_claimToken';

  String? get claimToken => scopeSnapshot[claimTokenKey] as String?;

  List<ConsolidationCandidateOp> get pendingOps =>
      candidateOps.where((op) => op.approved == null).toList();

  MemoryConsolidationJob copyWith({
    Map<String, dynamic>? scopeSnapshot,
    List<String>? messageIds,
    String? sourceVersionHash,
    ConsolidationJobStatus? status,
    List<ConsolidationCandidateOp>? candidateOps,
    String? modelProfileId,
    String? modelId,
    TokenUsage? usage,
    int? latencyMs,
    double? estimatedCostUsd,
    String? errorMessage,
    bool clearErrorMessage = false,
    DateTime? startedAt,
    DateTime? finishedAt,
  }) => MemoryConsolidationJob(
    id: id,
    idempotencyKey: idempotencyKey,
    conversationId: conversationId,
    assistantId: assistantId,
    projectId: projectId,
    scopeSnapshot: scopeSnapshot ?? this.scopeSnapshot,
    messageIds: messageIds ?? this.messageIds,
    sourceVersionHash: sourceVersionHash ?? this.sourceVersionHash,
    status: status ?? this.status,
    candidateOps: candidateOps ?? this.candidateOps,
    modelProfileId: modelProfileId ?? this.modelProfileId,
    modelId: modelId ?? this.modelId,
    usage: usage ?? this.usage,
    latencyMs: latencyMs ?? this.latencyMs,
    estimatedCostUsd: estimatedCostUsd ?? this.estimatedCostUsd,
    errorMessage: clearErrorMessage
        ? null
        : (errorMessage ?? this.errorMessage),
    createdAt: createdAt,
    startedAt: startedAt ?? this.startedAt,
    finishedAt: finishedAt ?? this.finishedAt,
  );
}

/// 自动整理运行统计（独立于主聊天用量展示，用于设置页与调试面板）。
class MemoryConsolidationStats {
  const MemoryConsolidationStats({
    this.totalJobs = 0,
    this.completedJobs = 0,
    this.failedJobs = 0,
    this.runningJobs = 0,
    this.queuedJobs = 0,
    this.pendingApprovalJobs = 0,
    this.pendingCandidateOps = 0,
    this.todayPromptTokens = 0,
    this.todayOutputTokens = 0,
    this.todayEstimatedCostUsd = 0.0,
    this.totalEstimatedCostUsd = 0.0,
    this.averageLatencyMs,
    this.lastRunAt,
  });

  final int totalJobs;
  final int completedJobs;
  final int failedJobs;
  final int runningJobs;
  final int queuedJobs;
  final int pendingApprovalJobs;
  final int pendingCandidateOps;
  final int todayPromptTokens;
  final int todayOutputTokens;
  final double todayEstimatedCostUsd;
  final double totalEstimatedCostUsd;
  final int? averageLatencyMs;
  final DateTime? lastRunAt;

  int get activeJobs => runningJobs + queuedJobs;
  int get todayTotalTokens => todayPromptTokens + todayOutputTokens;
}

String encodeCandidateOps(List<ConsolidationCandidateOp> ops) =>
    jsonEncode([for (final op in ops) op.toJson()]);

List<ConsolidationCandidateOp> decodeCandidateOps(String raw) {
  if (raw.isEmpty) return const [];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return const [];
    return [
      for (final item in decoded)
        if (item is Map<String, dynamic>)
          ConsolidationCandidateOp.fromJson(item),
    ];
  } on FormatException {
    return const [];
  }
}
