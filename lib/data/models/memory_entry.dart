/// 长期记忆模型、作用域、分类、来源追踪、派生摘要与遗忘抑制契约。
///
/// 职责边界：
/// - 输入：仓储读取的行字段或工具 / UI / 自动整理提交的结构化数据；
/// - 输出：类型化的不可变领域模型与 JSON 序列化；
/// - 副作用：无。
library;

import 'dart:convert';

import 'memory_vector_codec.dart';

/// 旧版单枚举助手记忆范围（保留用于兼容旧数据库、既有 UI 与单测）。
enum MemoryScope {
  disabled,
  assistant,
  assistantAndGlobal;

  String get label => switch (this) {
    disabled => '关闭记忆',
    assistant => '仅此助手',
    assistantAndGlobal => '此助手与全局',
  };
}

/// 记忆条目的显式作用域类型（全局 / 助手 / 项目明确隔离）。
enum MemoryScopeType {
  global('全局'),
  assistant('助手'),
  project('项目');

  const MemoryScopeType(this.label);

  final String label;

  static MemoryScopeType fromName(String? raw) =>
      values.where((v) => v.name == raw).firstOrNull ?? global;
}

/// 生成 `memory_summaries.scope_key` 的唯一规范化键。
///
/// 固定格式 `jsonEncode([scopeType.name, ownerId])`：全局恒为 `["global",null]`，
/// 助手与项目必须提供非空 `ownerId`，避免空所有者异常归入全局或不同作用域同名 ID 冲突。
String memorySummaryScopeKey(MemoryScopeType scopeType, String? ownerId) {
  if (scopeType == MemoryScopeType.global) {
    return jsonEncode([MemoryScopeType.global.name, null]);
  }
  final normalizedOwner = ownerId?.trim();
  if (normalizedOwner == null || normalizedOwner.isEmpty) {
    throw ArgumentError.value(
      ownerId,
      'ownerId',
      '${scopeType.name} 作用域摘要必须提供非空 ownerId',
    );
  }
  return jsonEncode([scopeType.name, normalizedOwner]);
}

/// 记忆分类：区分长期事实、偏好、项目知识、共同经历与助手专属知识。
enum MemoryCategory {
  fact('长期事实'),
  preference('偏好习惯'),
  project('项目知识'),
  experience('共同经历'),
  assistantKnowledge('助手专属'),
  other('其他');

  const MemoryCategory(this.label);

  final String label;

  static MemoryCategory fromName(String? raw) =>
      values.where((v) => v.name == raw).firstOrNull ?? fact;
}

/// 记忆来源类型：严格区分用户直接录入/手改、主会话工具记录与模型推断/自动整理。
enum MemorySourceType {
  userExplicit('用户明确陈述'),
  userEdited('用户手动编辑'),
  modelExplicitTool('对话显式记录'),
  modelInferred('模型推断'),
  consolidated('自动整理'),
  imported('外部导入');

  const MemorySourceType(this.label);

  final String label;

  /// 是否为用户直接录入或手动编辑（`modelExplicitTool` 不单独作为人工批准证据）。
  bool get isUserOrigin => this == userExplicit || this == userEdited;

  static MemorySourceType fromName(String? raw) =>
      values.where((v) => v.name == raw).firstOrNull ?? userEdited;
}

/// 多来源引用记录，支持追溯到原始会话与消息。
class MemorySourceRef {
  const MemorySourceRef({
    this.conversationId,
    this.messageId,
    this.runId,
    this.excerpt,
    this.recordedAt,
  });

  final String? conversationId;
  final String? messageId;
  final String? runId;
  final String? excerpt;
  final DateTime? recordedAt;

  Map<String, dynamic> toJson() => {
    if (conversationId != null) 'conversationId': conversationId,
    if (messageId != null) 'messageId': messageId,
    if (runId != null) 'runId': runId,
    if (excerpt != null && excerpt!.isNotEmpty) 'excerpt': excerpt,
    if (recordedAt != null) 'recordedAt': recordedAt!.toIso8601String(),
  };

  factory MemorySourceRef.fromJson(Map<String, dynamic> json) =>
      MemorySourceRef(
        conversationId: json['conversationId'] as String?,
        messageId: json['messageId'] as String?,
        runId: json['runId'] as String?,
        excerpt: json['excerpt'] as String?,
        recordedAt: json['recordedAt'] is String
            ? DateTime.tryParse(json['recordedAt'] as String)
            : null,
      );

  @override
  bool operator ==(Object other) =>
      other is MemorySourceRef &&
      other.conversationId == conversationId &&
      other.messageId == messageId &&
      other.runId == runId &&
      other.excerpt == excerpt;

  @override
  int get hashCode => Object.hash(conversationId, messageId, runId, excerpt);
}

class MemoryEntry {
  const MemoryEntry({
    required this.id,
    required this.content,
    required this.createdAt,
    required this.updatedAt,
    this.assistantId,
    this.sourceMessageId,
    this.sourceRunId,
    this.enabled = true,
    MemoryScopeType? scopeType,
    String? ownerId,
    this.category = MemoryCategory.fact,
    this.sourceType = MemorySourceType.userEdited,
    this.sources = const [],
    this.revision = 1,
    this.pinned = false,
    this.locked = false,
    this.topic = '',
    this.legacyProfileField,
    this.legacyConfirmationUnknown = false,
    this.expiresAt,
    this.confirmedAt,
    this.embedding,
    this.embeddingModelKey,
    this.embeddingDim,
    this.embeddingContentHash,
    this.embeddingUpdatedAt,
  }) : scopeType =
           scopeType ??
           (assistantId == null
               ? MemoryScopeType.global
               : MemoryScopeType.assistant),
       ownerId = ownerId ?? assistantId;

  final String id;
  final String content;

  /// 兼容旧字段：仅在 assistant 作用域时等于 ownerId，全局/项目作用域为 null。
  final String? assistantId;
  final String? sourceMessageId;
  final String? sourceRunId;
  final bool enabled;
  final DateTime createdAt;
  final DateTime updatedAt;

  /// 显式作用域与归属 ID（global → null；assistant → assistantId；project → projectId）。
  final MemoryScopeType scopeType;
  final String? ownerId;
  final MemoryCategory category;
  final MemorySourceType sourceType;

  /// 多来源引用；兼容保留 [sourceMessageId] 与 [sourceRunId]。
  final List<MemorySourceRef> sources;

  /// 乐观锁版本号，每次修改单调递增。
  final int revision;

  /// 置顶仅影响展示与预算优先级，不作为写保护锁。
  final bool pinned;

  /// 独立写保护锁：锁定后后台自动整理无权覆盖、合并或改写。
  final bool locked;

  /// 主题标签（用于「关于你」结构化分组及同维度单值消歧，如 `称呼`、`职业`、`回复偏好`）。
  final String topic;

  /// 若由旧版 `UserProfile` 迁移而来，记录原字段名（`nickname/occupation/location/timezone/aboutUser/notes`）。
  final String? legacyProfileField;

  /// v26 升级中来源不明的旧工具写入时间戳标记：不计作人工确认，但后台整理仍保护旧事实。
  final bool legacyConfirmationUnknown;

  final DateTime? expiresAt;
  final DateTime? confirmedAt;

  /// 可选稠密语义向量（由 `embedding_blob` 小端 Float32 解码）。
  final List<double>? embedding;
  final String? embeddingModelKey;
  final int? embeddingDim;
  final String? embeddingContentHash;
  final DateTime? embeddingUpdatedAt;

  bool isExpiredAt(DateTime now) =>
      expiresAt != null && !expiresAt!.isAfter(now);

  bool get isExpired => isExpiredAt(DateTime.now());

  /// 确认仅属于当前事实版本：用户直接录入/手改或明确批准（排除来源不明的 v26 旧时间戳）。
  bool get isUserConfirmed =>
      !legacyConfirmationUnknown &&
      (confirmedAt != null || sourceType.isUserOrigin);

  /// 后台整理保护边界：锁定、人工已确认或 v26 来源不明旧事实均不得被后台静默覆写。
  bool get isProtectedFromBackgroundOverwrite =>
      locked || isUserConfirmed || legacyConfirmationUnknown;

  /// 当前正文与主题对应的规范化向量输入指纹。
  String get canonicalEmbeddingContentHash =>
      computeMemoryEmbeddingContentHash(content: content, topic: topic);

  /// 校验当前缓存向量是否完整匹配目标向量空间与当前正文。
  bool hasValidEmbeddingFor({required String modelKey, required int dim}) =>
      isMemoryVectorUsableInSpace(
        vector: embedding,
        entryModelKey: embeddingModelKey,
        entryDim: embeddingDim,
        entryContentHash: embeddingContentHash,
        expectedContentHash: canonicalEmbeddingContentHash,
        expectedModelKey: modelKey,
        expectedDim: dim,
      );

  /// 兼容返回所有可回读的来源引用列表。
  List<MemorySourceRef> get effectiveSources {
    if (sources.isNotEmpty) return sources;
    if (sourceMessageId != null || sourceRunId != null) {
      return [
        MemorySourceRef(
          messageId: sourceMessageId,
          runId: sourceRunId,
          recordedAt: createdAt,
        ),
      ];
    }
    return const [];
  }

  String? get primaryConversationId => sources
      .where((s) => s.conversationId != null)
      .firstOrNull
      ?.conversationId;

  /// 面向撤销日志的最小业务快照（不含向量与索引数据）。
  Map<String, dynamic> toSnapshotJson() => {
    'id': id,
    'content': content,
    'scopeType': scopeType.name,
    if (ownerId != null) 'ownerId': ownerId,
    if (assistantId != null) 'assistantId': assistantId,
    'category': category.name,
    'sourceType': sourceType.name,
    if (sourceMessageId != null) 'sourceMessageId': sourceMessageId,
    if (sourceRunId != null) 'sourceRunId': sourceRunId,
    'sources': [for (final s in sources) s.toJson()],
    'revision': revision,
    'pinned': pinned,
    'locked': locked,
    if (topic.isNotEmpty) 'topic': topic,
    if (legacyProfileField != null) 'legacyProfileField': legacyProfileField,
    if (legacyConfirmationUnknown) 'legacyConfirmationUnknown': true,
    if (expiresAt != null) 'expiresAt': expiresAt!.toIso8601String(),
    if (confirmedAt != null) 'confirmedAt': confirmedAt!.toIso8601String(),
    'enabled': enabled,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
  };

  factory MemoryEntry.fromSnapshotJson(Map<String, dynamic> json) {
    final scopeType = MemoryScopeType.fromName(json['scopeType'] as String?);
    final ownerId = json['ownerId'] as String?;
    final assistantId =
        json['assistantId'] as String? ??
        (scopeType == MemoryScopeType.assistant ? ownerId : null);
    final now = DateTime.now();
    return MemoryEntry(
      id: json['id'] as String? ?? '',
      content: json['content'] as String? ?? '',
      scopeType: scopeType,
      ownerId: ownerId,
      assistantId: assistantId,
      category: MemoryCategory.fromName(json['category'] as String?),
      sourceType: MemorySourceType.fromName(json['sourceType'] as String?),
      sourceMessageId: json['sourceMessageId'] as String?,
      sourceRunId: json['sourceRunId'] as String?,
      sources: [
        for (final item in json['sources'] as List? ?? const [])
          if (item is Map<String, dynamic>) MemorySourceRef.fromJson(item),
      ],
      revision: (json['revision'] as num?)?.toInt() ?? 1,
      pinned: json['pinned'] as bool? ?? false,
      locked: json['locked'] as bool? ?? false,
      topic: json['topic'] as String? ?? '',
      legacyProfileField: json['legacyProfileField'] as String?,
      legacyConfirmationUnknown:
          json['legacyConfirmationUnknown'] as bool? ?? false,
      expiresAt: json['expiresAt'] is String
          ? DateTime.tryParse(json['expiresAt'] as String)
          : null,
      confirmedAt: json['confirmedAt'] is String
          ? DateTime.tryParse(json['confirmedAt'] as String)
          : null,
      enabled: json['enabled'] as bool? ?? true,
      createdAt: json['createdAt'] is String
          ? (DateTime.tryParse(json['createdAt'] as String) ?? now)
          : now,
      updatedAt: json['updatedAt'] is String
          ? (DateTime.tryParse(json['updatedAt'] as String) ?? now)
          : now,
    );
  }

  MemoryEntry copyWith({
    String? content,
    bool? enabled,
    MemoryScopeType? scopeType,
    String? ownerId,
    bool clearOwnerId = false,
    String? assistantId,
    bool clearAssistantId = false,
    MemoryCategory? category,
    MemorySourceType? sourceType,
    List<MemorySourceRef>? sources,
    int? revision,
    bool? pinned,
    bool? locked,
    String? topic,
    String? legacyProfileField,
    bool clearLegacyProfileField = false,
    bool? legacyConfirmationUnknown,
    DateTime? expiresAt,
    bool clearExpiresAt = false,
    DateTime? confirmedAt,
    bool clearConfirmedAt = false,
    List<double>? embedding,
    bool clearEmbedding = false,
    String? embeddingModelKey,
    int? embeddingDim,
    String? embeddingContentHash,
    DateTime? embeddingUpdatedAt,
    DateTime? updatedAt,
  }) => MemoryEntry(
    id: id,
    content: content ?? this.content,
    assistantId: clearAssistantId ? null : (assistantId ?? this.assistantId),
    sourceMessageId: sourceMessageId,
    sourceRunId: sourceRunId,
    enabled: enabled ?? this.enabled,
    scopeType: scopeType ?? this.scopeType,
    ownerId: clearOwnerId ? null : (ownerId ?? this.ownerId),
    category: category ?? this.category,
    sourceType: sourceType ?? this.sourceType,
    sources: sources ?? this.sources,
    revision: revision ?? this.revision,
    pinned: pinned ?? this.pinned,
    locked: locked ?? this.locked,
    topic: topic ?? this.topic,
    legacyProfileField: clearLegacyProfileField
        ? null
        : (legacyProfileField ?? this.legacyProfileField),
    legacyConfirmationUnknown:
        legacyConfirmationUnknown ?? this.legacyConfirmationUnknown,
    expiresAt: clearExpiresAt ? null : (expiresAt ?? this.expiresAt),
    confirmedAt: clearConfirmedAt ? null : (confirmedAt ?? this.confirmedAt),
    embedding: clearEmbedding ? null : (embedding ?? this.embedding),
    embeddingModelKey: clearEmbedding
        ? null
        : (embeddingModelKey ?? this.embeddingModelKey),
    embeddingDim: clearEmbedding ? null : (embeddingDim ?? this.embeddingDim),
    embeddingContentHash: clearEmbedding
        ? null
        : (embeddingContentHash ?? this.embeddingContentHash),
    embeddingUpdatedAt: clearEmbedding
        ? null
        : (embeddingUpdatedAt ?? this.embeddingUpdatedAt),
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
  );
}

/// 个人摘要中的单条结构化主题要点（绑定底层 `MemoryEntry` ID 与版本，锁定状态以当前来源条目为准）。
class MemorySummaryItem {
  const MemorySummaryItem({
    required this.id,
    required this.topic,
    required this.text,
    required this.sourceEntryIds,
    required this.sourceRevisions,
    this.condition,
  });

  final String id;
  final String topic;
  final String text;
  final String? condition;
  final List<String> sourceEntryIds;
  final Map<String, int> sourceRevisions;

  bool get isSingleSource => sourceEntryIds.length == 1;

  Map<String, dynamic> toJson() => {
    'id': id,
    'topic': topic,
    'text': text,
    if (condition != null && condition!.trim().isNotEmpty)
      'condition': condition!.trim(),
    'sourceEntryIds': sourceEntryIds,
    'sourceRevisions': sourceRevisions,
  };

  factory MemorySummaryItem.fromJson(Map<String, dynamic> json) =>
      MemorySummaryItem(
        id: json['id'] as String? ?? '',
        topic: json['topic'] as String? ?? '其他',
        text: json['text'] as String? ?? '',
        condition: (json['condition'] as String?)?.trim(),
        sourceEntryIds: [
          for (final item in json['sourceEntryIds'] as List? ?? const [])
            if (item is String && item.isNotEmpty) item,
        ],
        sourceRevisions: {
          for (final entry
              in (json['sourceRevisions'] as Map? ?? const {}).entries)
            if (entry.key is String && entry.value is num)
              entry.key as String: (entry.value as num).toInt(),
        },
      );

  @override
  bool operator ==(Object other) =>
      other is MemorySummaryItem &&
      other.id == id &&
      other.topic == topic &&
      other.text == text &&
      other.condition == condition &&
      jsonEncode(other.sourceEntryIds) == jsonEncode(sourceEntryIds) &&
      jsonEncode(other.sourceRevisions) == jsonEncode(sourceRevisions);

  @override
  int get hashCode => Object.hash(
    id,
    topic,
    text,
    condition,
    jsonEncode(sourceEntryIds),
    jsonEncode(sourceRevisions),
  );
}

/// 基于有效条目的可重建派生记忆摘要（带来源 ID、版本、作用域键与结构化要点，不作为独立事实库）。
class MemorySummary {
  const MemorySummary({
    required this.id,
    required this.scopeType,
    required this.content,
    required this.sourceEntryIds,
    required this.sourceRevisions,
    required this.version,
    required this.valid,
    required this.updatedAt,
    this.ownerId,
    this.scopeKey,
    this.structuredItems = const [],
    this.sourceModel,
  });

  final String id;
  final MemoryScopeType scopeType;
  final String? ownerId;
  final String? scopeKey;
  final String content;
  final List<String> sourceEntryIds;
  final Map<String, int> sourceRevisions;
  final List<MemorySummaryItem> structuredItems;
  final int version;
  final bool valid;
  final String? sourceModel;
  final DateTime updatedAt;

  String get effectiveScopeKey => (scopeKey != null && scopeKey!.isNotEmpty)
      ? scopeKey!
      : memorySummaryScopeKey(scopeType, ownerId);
}

/// 遗忘抑制记录：防止自动整理与写入从旧聊天来源重新生成已被用户拒绝的信息。
///
/// 保持最小化且可由用户随时查看与删除；不承诺清除已发送至第三方 API 的历史请求。
class MemorySuppression {
  const MemorySuppression({
    required this.id,
    required this.scopeType,
    required this.fingerprint,
    required this.topicLabel,
    required this.createdAt,
    this.ownerId,
    this.keywords = const [],
    this.sourceMessageIds = const [],
  });

  final String id;
  final MemoryScopeType scopeType;
  final String? ownerId;
  final String fingerprint;
  final String topicLabel;
  final List<String> keywords;
  final List<String> sourceMessageIds;
  final DateTime createdAt;
}

/// 记忆变更审计与可撤销快照记录（供记忆管理界面查看演化历史与精准撤销）。
class MemoryChangeLog {
  const MemoryChangeLog({
    required this.id,
    required this.memoryId,
    required this.action,
    required this.actor,
    required this.scopeType,
    required this.summary,
    required this.createdAt,
    this.ownerId,
    this.previousRevision,
    this.newRevision,
    this.batchId,
    this.operationId,
    this.beforeSnapshot,
    this.afterSnapshot,
    this.suppressionId,
    this.undoExpiresAt,
    this.undoneAt,
  });

  final String id;
  final String memoryId;

  /// create / update / merge / replace / enable / disable / pin / unpin / lock / unlock / delete / suppress / import / undo / purge
  final String action;

  /// user / mainModel / dreaming / import
  final String actor;
  final MemoryScopeType scopeType;
  final String? ownerId;
  final int? previousRevision;
  final int? newRevision;
  final String summary;
  final DateTime createdAt;
  final String? batchId;
  final String? operationId;
  final Map<String, dynamic>? beforeSnapshot;
  final Map<String, dynamic>? afterSnapshot;
  final String? suppressionId;
  final DateTime? undoExpiresAt;
  final DateTime? undoneAt;

  bool get isUndone => undoneAt != null;

  bool get hasSnapshot => beforeSnapshot != null || afterSnapshot != null;

  bool isUndoableAt(DateTime now) =>
      !isUndone &&
      action != 'undo' &&
      action != 'purge' &&
      operationId != null &&
      operationId!.isNotEmpty &&
      hasSnapshot &&
      (undoExpiresAt == null || undoExpiresAt!.isAfter(now));

  String get actionLabel => switch (action) {
    'create' => '新增',
    'update' => '修改',
    'merge' => '合并',
    'replace' => '替换',
    'enable' => '启用',
    'disable' => '停用',
    'pin' => '置顶',
    'unpin' => '取消置顶',
    'lock' => '锁定',
    'unlock' => '取消锁定',
    'delete' => '删除',
    'suppress' => '遗忘抑制',
    'import' => '导入',
    'undo' => '撤销',
    'purge' => '彻底清除',
    _ => action,
  };

  String get actorLabel => switch (actor) {
    'user' => '用户',
    'mainModel' => '主对话',
    'dreaming' => '自动整理',
    'import' => '导入',
    _ => actor,
  };
}

/// 写入前的重复/冲突检测结果。
class MemoryConflictMatch {
  const MemoryConflictMatch({
    required this.entry,
    required this.similarity,
    required this.isExactDuplicate,
  });

  final MemoryEntry entry;
  final double similarity;
  final bool isExactDuplicate;
}
