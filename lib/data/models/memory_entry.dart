/// 长期记忆模型、作用域、分类、来源追踪、派生摘要与遗忘抑制契约。
///
/// 职责边界：
/// - 输入：仓储读取的行字段或工具 / UI / 自动整理提交的结构化数据；
/// - 输出：类型化的不可变领域模型与 JSON 序列化；
/// - 副作用：无。
library;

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

/// 记忆来源类型：严格区分用户明确陈述/编辑与模型推断/自动整理。
enum MemorySourceType {
  userExplicit('用户明确陈述'),
  userEdited('用户手动编辑'),
  modelExplicitTool('对话显式记录'),
  modelInferred('模型推断'),
  consolidated('自动整理'),
  imported('外部导入');

  const MemorySourceType(this.label);

  final String label;

  /// 是否属于用户显式表达或编辑的高优先级来源。
  bool get isUserOrigin =>
      this == userExplicit || this == userEdited || this == modelExplicitTool;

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
    this.expiresAt,
    this.confirmedAt,
    this.embedding,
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
  final bool pinned;
  final DateTime? expiresAt;
  final DateTime? confirmedAt;

  /// 可选语义向量（本地或外部嵌入模型生成，用于混合检索）。
  final List<double>? embedding;

  bool isExpiredAt(DateTime now) =>
      expiresAt != null && !expiresAt!.isAfter(now);

  bool get isExpired => isExpiredAt(DateTime.now());

  bool get isUserConfirmed => confirmedAt != null || sourceType.isUserOrigin;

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
    DateTime? expiresAt,
    bool clearExpiresAt = false,
    DateTime? confirmedAt,
    bool clearConfirmedAt = false,
    List<double>? embedding,
    bool clearEmbedding = false,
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
    expiresAt: clearExpiresAt ? null : (expiresAt ?? this.expiresAt),
    confirmedAt: clearConfirmedAt ? null : (confirmedAt ?? this.confirmedAt),
    embedding: clearEmbedding ? null : (embedding ?? this.embedding),
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
  );
}

/// 基于有效条目的可重建派生记忆摘要（带来源 ID、版本与作用域，不作为独立事实库）。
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
    this.sourceModel,
  });

  final String id;
  final MemoryScopeType scopeType;
  final String? ownerId;
  final String content;
  final List<String> sourceEntryIds;
  final Map<String, int> sourceRevisions;
  final int version;
  final bool valid;
  final String? sourceModel;
  final DateTime updatedAt;
}

/// 遗忘抑制记录：防止自动整理从旧聊天来源重新生成已被用户拒绝的信息。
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

/// 记忆变更审计记录（供记忆管理界面查看演化历史）。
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
  });

  final String id;
  final String memoryId;

  /// create / update / merge / replace / enable / disable / pin / unpin / delete / suppress / import
  final String action;

  /// user / mainModel / dreaming / import
  final String actor;
  final MemoryScopeType scopeType;
  final String? ownerId;
  final int? previousRevision;
  final int? newRevision;
  final String summary;
  final DateTime createdAt;

  String get actionLabel => switch (action) {
    'create' => '新增',
    'update' => '修改',
    'merge' => '合并',
    'replace' => '替换',
    'enable' => '启用',
    'disable' => '停用',
    'pin' => '置顶',
    'unpin' => '取消置顶',
    'delete' => '删除',
    'suppress' => '遗忘抑制',
    'import' => '导入',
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
