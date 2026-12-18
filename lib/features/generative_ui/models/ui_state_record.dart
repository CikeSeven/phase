import 'ui_action.dart';

/// 跨轮次版本迁移报告（如 v1 -> v2）。
class UiMigrationSummary {
  const UiMigrationSummary({
    required this.fromRevision,
    this.keptFields = const [],
    this.resetFields = const [],
    this.addedFields = const [],
    this.removedFields = const [],
  });

  final int fromRevision;
  final List<String> keptFields;
  final List<String> resetFields;
  final List<String> addedFields;
  final List<String> removedFields;

  String shortLabel({bool modifiedAfterMigration = false}) {
    final parts = <String>[];
    if (modifiedAfterMigration) {
      parts.add('已在当前版本调整');
    } else if (keptFields.isNotEmpty) {
      parts.add('沿用 v$fromRevision ${keptFields.length} 项');
    }
    if (resetFields.isNotEmpty) {
      parts.add('${resetFields.length} 项超限已重置');
    }
    if (addedFields.isNotEmpty) {
      parts.add('新增 ${addedFields.length} 项');
    }
    return parts.join(' · ');
  }

  Map<String, dynamic> toJson() => {
    'fromRevision': fromRevision,
    if (keptFields.isNotEmpty) 'keptFields': keptFields,
    if (resetFields.isNotEmpty) 'resetFields': resetFields,
    if (addedFields.isNotEmpty) 'addedFields': addedFields,
    if (removedFields.isNotEmpty) 'removedFields': removedFields,
  };

  factory UiMigrationSummary.fromJson(
    Map<String, dynamic> json,
  ) => UiMigrationSummary(
    fromRevision: (json['fromRevision'] as num?)?.toInt() ?? 1,
    keptFields: [
      for (final x in (json['keptFields'] as List? ?? const [])) x.toString(),
    ],
    resetFields: [
      for (final x in (json['resetFields'] as List? ?? const [])) x.toString(),
    ],
    addedFields: [
      for (final x in (json['addedFields'] as List? ?? const [])) x.toString(),
    ],
    removedFields: [
      for (final x in (json['removedFields'] as List? ?? const []))
        x.toString(),
    ],
  );
}

/// 绑定工具结果的只读快照，供历史重现与过期判定。
class UiDataSnapshot {
  const UiDataSnapshot({
    required this.name,
    required this.sourceId,
    required this.toolName,
    required this.sourceLabel,
    required this.capturedAt,
    required this.recordCount,
    required this.data,
    this.error,
    this.truncated = false,
    this.loading = false,
  });

  final String name;
  final String sourceId;
  final String toolName;
  final String sourceLabel;
  final DateTime capturedAt;
  final int recordCount;
  final Object? data;
  final String? error;

  /// 解析阶段触发了体积/深度/节点数/条数/长度预算上限并截断时为 true。
  final bool truncated;

  /// 当前分支工具记录仍在异步读取或工具仍在执行时的瞬态占位，不落库。
  final bool loading;

  /// 已成功冻结的快照：历史回放默认直接沿用，不再覆盖。
  bool get isResolved => !loading && error == null;

  bool isStale(DateTime now) => now.difference(capturedAt).inHours >= 24;

  String staleLabel(DateTime now) {
    final days = now.difference(capturedAt).inDays;
    if (days >= 1) return '数据快照 $days 天前';
    final hours = now.difference(capturedAt).inHours;
    if (hours >= 1) return '数据快照 $hours 小时前';
    return '';
  }

  Map<String, dynamic> toJson() => {
    'name': name,
    'sourceId': sourceId,
    'toolName': toolName,
    'sourceLabel': sourceLabel,
    'capturedAt': capturedAt.toIso8601String(),
    'recordCount': recordCount,
    'data': data,
    if (error != null) 'error': error,
    if (truncated) 'truncated': true,
  };

  factory UiDataSnapshot.fromJson(Map<String, dynamic> json) => UiDataSnapshot(
    name: json['name'] as String? ?? '',
    sourceId: json['sourceId'] as String? ?? '',
    toolName: json['toolName'] as String? ?? '',
    sourceLabel: json['sourceLabel'] as String? ?? '',
    capturedAt:
        DateTime.tryParse(json['capturedAt'] as String? ?? '') ??
        DateTime.fromMillisecondsSinceEpoch(0),
    recordCount: (json['recordCount'] as num?)?.toInt() ?? 0,
    data: json['data'],
    error: json['error'] as String?,
    truncated: json['truncated'] as bool? ?? false,
  );
}

/// 单个生成式 UI 块在某分支下的持久化交互状态记录。
class GeneratedUiStateRecord {
  const GeneratedUiStateRecord({
    required this.id,
    required this.conversationId,
    required this.messageId,
    required this.branchScopeKey,
    required this.uiId,
    required this.blockId,
    required this.revision,
    this.values = const {},
    this.submitted = false,
    this.submittedValues,
    this.actionStates = const {},
    this.dataSnapshots = const {},
    this.migratedFromBlockId,
    this.migrationSummary,
    required this.updatedAt,
  });

  final String id;
  final String conversationId;
  final String messageId;
  final String branchScopeKey;
  final String uiId;
  final String blockId;
  final int revision;
  final Map<String, Object?> values;
  final bool submitted;
  final Map<String, Object?>? submittedValues;
  final Map<String, UiToolActionState> actionStates;
  final Map<String, UiDataSnapshot> dataSnapshots;
  final String? migratedFromBlockId;
  final UiMigrationSummary? migrationSummary;
  final DateTime updatedAt;

  GeneratedUiStateRecord copyWith({
    Map<String, Object?>? values,
    bool? submitted,
    Map<String, Object?>? submittedValues,
    Map<String, UiToolActionState>? actionStates,
    Map<String, UiDataSnapshot>? dataSnapshots,
    String? migratedFromBlockId,
    UiMigrationSummary? migrationSummary,
    DateTime? updatedAt,
  }) => GeneratedUiStateRecord(
    id: id,
    conversationId: conversationId,
    messageId: messageId,
    branchScopeKey: branchScopeKey,
    uiId: uiId,
    blockId: blockId,
    revision: revision,
    values: values ?? this.values,
    submitted: submitted ?? this.submitted,
    submittedValues: submittedValues ?? this.submittedValues,
    actionStates: actionStates ?? this.actionStates,
    dataSnapshots: dataSnapshots ?? this.dataSnapshots,
    migratedFromBlockId: migratedFromBlockId ?? this.migratedFromBlockId,
    migrationSummary: migrationSummary ?? this.migrationSummary,
    updatedAt: updatedAt ?? this.updatedAt,
  );
}

/// 界面进入输入栏状态感知的原因标签（规范 08）。
enum UiPerceptionReason {
  manual,
  manualExcluded,
  relevant,
  recent,
  unrelated,
  budgetTrimmed,
  staleSnapshot,
}

String perceptionReasonLabel(UiPerceptionReason reason) => switch (reason) {
  UiPerceptionReason.manual => '你选的',
  UiPerceptionReason.manualExcluded => '已移除',
  UiPerceptionReason.relevant => '与问题相关',
  UiPerceptionReason.recent => '最近调整',
  UiPerceptionReason.unrelated => '与问题无关',
  UiPerceptionReason.budgetTrimmed => '因篇幅未带',
  UiPerceptionReason.staleSnapshot => '快照较旧',
};

/// 单个可感知字段快照。
class UiPerceivedField {
  const UiPerceivedField({
    required this.name,
    required this.label,
    required this.currentText,
    this.initialText,
    this.derived = false,
    this.excluded = false,
  });

  final String name;
  final String label;
  final String? initialText;
  final String currentText;
  final bool derived;
  final bool excluded;

  bool get changed => initialText != null && initialText != currentText;
}

/// 单个活跃界面的感知状态视图模型（驱动输入栏芯片与锚点浮层）。
class UiPerceivedBlock {
  const UiPerceivedBlock({
    required this.uiId,
    required this.blockId,
    required this.messageId,
    required this.title,
    required this.formLabel,
    required this.revision,
    this.replacedRevision,
    required this.reason,
    required this.included,
    required this.fields,
    this.submitted = false,
    this.staleLabel,
    required this.updatedAt,
  });

  final String uiId;
  final String blockId;
  final String messageId;
  final String title;
  final String formLabel;
  final int revision;
  final int? replacedRevision;
  final UiPerceptionReason reason;
  final bool included;
  final List<UiPerceivedField> fields;
  final bool submitted;
  final String? staleLabel;
  final DateTime updatedAt;

  String get versionBadge {
    if (replacedRevision != null) return 'v$revision · 替换 v$replacedRevision';
    if (revision > 1) return 'v$revision';
    return formLabel;
  }

  int get activeFieldCount =>
      fields.where((f) => !f.derived && !f.excluded).length;
}

/// 用户点击发送那一刻冻结的多界面状态快照。
class UiFrozenSnapshot {
  const UiFrozenSnapshot({
    required this.frozenAt,
    required this.blocks,
    required this.observationText,
    required this.uiCount,
    required this.fieldCount,
  });

  final DateTime frozenAt;
  final List<UiPerceivedBlock> blocks;
  final String observationText;
  final int uiCount;
  final int fieldCount;

  bool get isEmpty => uiCount == 0 || observationText.isEmpty;
}
