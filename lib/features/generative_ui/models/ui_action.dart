/// 四类动作分级（对齐设计稿规范 07）。
enum UiActionCategory {
  /// 本地动作：滑块、筛选、排序、展开、本地播放、重置。
  local,

  /// 宿主动作：复制、打开链接、预览图片、查看工具卡。
  host,

  /// 工具调用：经 ToolExecutor + 权限审批，结果原位更新。
  toolCall,

  /// 模型续答：提交表单、后续选项、「让相月看看」。
  modelFollowup,
}

/// 动作具体类型。
enum UiActionKind {
  set,
  reset,
  play,
  pause,
  step,
  copy,
  openUrl,
  submit,
  followup,
  toolCall,
  refreshData,
  viewTool,
}

UiActionKind? uiActionKindFromName(String? raw) =>
    switch (raw?.trim().toLowerCase()) {
      'set' || 'local' => UiActionKind.set,
      'reset' => UiActionKind.reset,
      'play' || 'toggleplay' => UiActionKind.play,
      'pause' => UiActionKind.pause,
      'step' => UiActionKind.step,
      'copy' => UiActionKind.copy,
      'openurl' || 'open_url' || 'url' || 'link' => UiActionKind.openUrl,
      'submit' => UiActionKind.submit,
      'followup' || 'follow_up' || 'ask' => UiActionKind.followup,
      'toolcall' || 'tool_call' || 'tool' => UiActionKind.toolCall,
      'refresh' || 'refreshdata' || 'refresh_data' => UiActionKind.refreshData,
      'viewtool' || 'view_tool' => UiActionKind.viewTool,
      _ => null,
    };

UiActionCategory categoryForActionKind(UiActionKind kind) => switch (kind) {
  UiActionKind.set ||
  UiActionKind.reset ||
  UiActionKind.play ||
  UiActionKind.pause ||
  UiActionKind.step => UiActionCategory.local,
  UiActionKind.copy ||
  UiActionKind.openUrl ||
  UiActionKind.viewTool => UiActionCategory.host,
  UiActionKind.toolCall ||
  UiActionKind.refreshData => UiActionCategory.toolCall,
  UiActionKind.submit ||
  UiActionKind.followup => UiActionCategory.modelFollowup,
};

/// 界面内异步工具调用生命周期阶段（规范 07）。
enum UiToolActionPhase {
  idle,
  awaitingConfirmation,
  running,
  succeeded,
  partialSuccess,
  failed,
  cancelled,
  rejected,
  timedOut,
  incomplete,
}

/// 批量工具调用中单条子项的状态。
enum UiToolItemOutcome {
  pending,
  queued,
  running,
  succeeded,
  failed,
  cancelled,
  skipped,
}

/// 界面内工具调用的单个执行项状态（如依赖安装列表的每个包）。
class UiToolItemState {
  const UiToolItemState({
    required this.id,
    required this.label,
    this.meta = '',
    this.progress = 0,
    this.outcome = UiToolItemOutcome.pending,
    this.note,
  });

  final String id;
  final String label;
  final String meta;
  final double progress;
  final UiToolItemOutcome outcome;
  final String? note;

  UiToolItemState copyWith({
    String? meta,
    double? progress,
    UiToolItemOutcome? outcome,
    String? note,
    bool clearNote = false,
  }) => UiToolItemState(
    id: id,
    label: label,
    meta: meta ?? this.meta,
    progress: progress ?? this.progress,
    outcome: outcome ?? this.outcome,
    note: clearNote ? null : (note ?? this.note),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'label': label,
    if (meta.isNotEmpty) 'meta': meta,
    if (progress > 0) 'progress': progress,
    'outcome': outcome.name,
    if (note != null) 'note': note,
  };

  factory UiToolItemState.fromJson(Map<String, dynamic> json) =>
      UiToolItemState(
        id: json['id'] as String? ?? '',
        label: json['label'] as String? ?? '',
        meta: json['meta'] as String? ?? '',
        progress: (json['progress'] as num?)?.toDouble() ?? 0,
        outcome: UiToolItemOutcome.values.firstWhere(
          (v) => v.name == json['outcome'],
          orElse: () => UiToolItemOutcome.pending,
        ),
        note: json['note'] as String?,
      );
}

/// 界面内工具调用的完整生命周期记录（持久化并用于幂等与重启恢复）。
class UiToolActionState {
  const UiToolActionState({
    required this.actionId,
    required this.toolName,
    this.attempt = 0,
    this.idempotencyKey = '',
    this.phase = UiToolActionPhase.idle,
    this.confirmationLeftSeconds,
    this.summary = '',
    this.resultText,
    this.errorMessage,
    this.items = const [],
    this.continued = false,
    this.updatedAt,
  });

  final String actionId;
  final String toolName;
  final int attempt;
  final String idempotencyKey;
  final UiToolActionPhase phase;
  final int? confirmationLeftSeconds;
  final String summary;
  final String? resultText;
  final String? errorMessage;
  final List<UiToolItemState> items;
  final bool continued;
  final DateTime? updatedAt;

  bool get isBusy =>
      phase == UiToolActionPhase.awaitingConfirmation ||
      phase == UiToolActionPhase.running;

  /// 重启恢复时若上次仍停留在等待确认或执行中，规范 07 要求标记为未完成。
  UiToolActionState settleForRestart() {
    if (!isBusy) return this;
    return copyWith(
      phase: UiToolActionPhase.incomplete,
      confirmationLeftSeconds: null,
      summary: '上次执行未完成',
      items: [
        for (final item in items)
          if (item.outcome == UiToolItemOutcome.running ||
              item.outcome == UiToolItemOutcome.queued)
            item.copyWith(outcome: UiToolItemOutcome.cancelled, note: '未完成')
          else
            item,
      ],
    );
  }

  UiToolActionState copyWith({
    int? attempt,
    String? idempotencyKey,
    UiToolActionPhase? phase,
    int? confirmationLeftSeconds,
    bool clearCountdown = false,
    String? summary,
    String? resultText,
    String? errorMessage,
    bool clearError = false,
    List<UiToolItemState>? items,
    bool? continued,
    DateTime? updatedAt,
  }) => UiToolActionState(
    actionId: actionId,
    toolName: toolName,
    attempt: attempt ?? this.attempt,
    idempotencyKey: idempotencyKey ?? this.idempotencyKey,
    phase: phase ?? this.phase,
    confirmationLeftSeconds: clearCountdown
        ? null
        : (confirmationLeftSeconds ?? this.confirmationLeftSeconds),
    summary: summary ?? this.summary,
    resultText: resultText ?? this.resultText,
    errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    items: items ?? this.items,
    continued: continued ?? this.continued,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  Map<String, dynamic> toJson() => {
    'actionId': actionId,
    'toolName': toolName,
    'attempt': attempt,
    'idempotencyKey': idempotencyKey,
    'phase': phase.name,
    if (summary.isNotEmpty) 'summary': summary,
    if (resultText != null) 'resultText': resultText,
    if (errorMessage != null) 'errorMessage': errorMessage,
    if (items.isNotEmpty) 'items': [for (final item in items) item.toJson()],
    if (continued) 'continued': true,
    if (updatedAt != null) 'updatedAt': updatedAt!.toIso8601String(),
  };

  factory UiToolActionState.fromJson(Map<String, dynamic> json) =>
      UiToolActionState(
        actionId: json['actionId'] as String? ?? '',
        toolName: json['toolName'] as String? ?? '',
        attempt: (json['attempt'] as num?)?.toInt() ?? 0,
        idempotencyKey: json['idempotencyKey'] as String? ?? '',
        phase: UiToolActionPhase.values.firstWhere(
          (v) => v.name == json['phase'],
          orElse: () => UiToolActionPhase.idle,
        ),
        summary: json['summary'] as String? ?? '',
        resultText: json['resultText'] as String?,
        errorMessage: json['errorMessage'] as String?,
        items: [
          for (final item in (json['items'] as List? ?? const []))
            if (item is Map<String, dynamic>) UiToolItemState.fromJson(item),
        ],
        continued: json['continued'] as bool? ?? false,
        updatedAt: json['updatedAt'] is String
            ? DateTime.tryParse(json['updatedAt'] as String)
            : null,
      );
}
