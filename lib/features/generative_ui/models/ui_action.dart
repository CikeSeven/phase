import 'dart:convert';

import '../engine/ui_limits.dart';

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

extension UiToolActionPhaseX on UiToolActionPhase {
  bool get isBusy =>
      this == UiToolActionPhase.awaitingConfirmation ||
      this == UiToolActionPhase.running;

  bool get isTerminal => switch (this) {
    UiToolActionPhase.succeeded ||
    UiToolActionPhase.partialSuccess ||
    UiToolActionPhase.failed ||
    UiToolActionPhase.cancelled ||
    UiToolActionPhase.rejected ||
    UiToolActionPhase.timedOut ||
    UiToolActionPhase.incomplete => true,
    UiToolActionPhase.idle ||
    UiToolActionPhase.awaitingConfirmation ||
    UiToolActionPhase.running => false,
  };
}

/// 界面内工具调用的持久化参数快照校验与脱敏边界。
///
/// 若参数含敏感凭据字段/明文密钥、不可 JSON 序列化或超过体积上限，
/// 绝不落库明文且不构造残缺参数，而是标记 `retryable = false` 以禁用恢复后重试。
abstract final class UiToolArgumentsSnapshot {
  static const _sensitiveKeyFragments = <String>{
    'password',
    'passwd',
    'secret',
    'token',
    'apikey',
    'authorization',
    'cookie',
    'credential',
    'privatekey',
    'passcode',
    'pin',
    'cvv',
    'sessionid',
  };

  static final _sensitiveValuePattern = RegExp(
    r'(?:^|\s)(?:Bearer|Basic)\s+[A-Za-z0-9._~+/=-]{8,}|-----BEGIN [A-Z ]*PRIVATE KEY-----|://[^/\s:@]+:[^/\s@]+@',
    caseSensitive: false,
  );

  static ({Map<String, Object?>? snapshot, bool retryable}) sanitize(
    Map<String, Object?> raw,
  ) {
    final normalized = _cloneSafeMap(raw, depth: 0);
    if (normalized == null) {
      return (snapshot: null, retryable: false);
    }
    try {
      final bytes = utf8.encode(jsonEncode(normalized)).length;
      if (bytes > UiResourceLimits.maxToolActionArgsBytes) {
        return (snapshot: null, retryable: false);
      }
    } on Object {
      return (snapshot: null, retryable: false);
    }
    return (snapshot: normalized, retryable: true);
  }

  static bool _isSensitiveKey(String key) {
    final normalized = key.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    if (normalized.isEmpty) return false;
    for (final fragment in _sensitiveKeyFragments) {
      if (normalized == fragment ||
          (fragment.length >= 5 && normalized.contains(fragment))) {
        return true;
      }
    }
    return false;
  }

  static bool _isSensitiveStringValue(String value) =>
      _sensitiveValuePattern.hasMatch(value);

  static Map<String, Object?>? _cloneSafeMap(
    Map<Object?, Object?> input, {
    required int depth,
  }) {
    if (depth > UiResourceLimits.maxToolDataDepth) return null;
    final out = <String, Object?>{};
    for (final entry in input.entries) {
      if (entry.key is! String) return null;
      final key = entry.key! as String;
      if (_isSensitiveKey(key)) return null;
      final cloned = _cloneSafeValue(entry.value, depth: depth + 1);
      if (identical(cloned, _unsafeSentinel)) return null;
      out[key] = cloned;
    }
    return Map<String, Object?>.unmodifiable(out);
  }

  static const _unsafeSentinel = Object();

  static Object? _cloneSafeValue(Object? value, {required int depth}) {
    if (value == null || value is bool || value is int) return value;
    if (value is double) return value.isFinite ? value : _unsafeSentinel;
    if (value is String) {
      if (_isSensitiveStringValue(value)) return _unsafeSentinel;
      return value;
    }
    if (value is List) {
      if (depth > UiResourceLimits.maxToolDataDepth) return _unsafeSentinel;
      final out = <Object?>[];
      for (final item in value) {
        final cloned = _cloneSafeValue(item, depth: depth + 1);
        if (identical(cloned, _unsafeSentinel)) return _unsafeSentinel;
        out.add(cloned);
      }
      return List<Object?>.unmodifiable(out);
    }
    if (value is Map) {
      final cloned = _cloneSafeMap(value, depth: depth);
      return cloned ?? _unsafeSentinel;
    }
    return _unsafeSentinel;
  }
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
    this.arguments,
    this.retryable = false,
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

  /// 经校验且不含敏感凭据的不可变参数快照；无法安全恢复时为 null。
  final Map<String, Object?>? arguments;

  /// 是否具备可可靠重放的参数快照；为 false 时恢复后禁用重试而非静默传 `{}`。
  final bool retryable;
  final DateTime? updatedAt;

  bool get isBusy => phase.isBusy;
  bool get isTerminal => phase.isTerminal;
  bool get canRetry => retryable && arguments != null;

  /// 重启恢复时若上次仍停留在等待确认或执行中，规范 07 要求标记为未完成。
  UiToolActionState settleForRestart() {
    if (!isBusy) return this;
    return copyWith(
      phase: UiToolActionPhase.incomplete,
      clearCountdown: true,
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
    Map<String, Object?>? arguments,
    bool clearArguments = false,
    bool? retryable,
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
    arguments: clearArguments ? null : (arguments ?? this.arguments),
    retryable: retryable ?? this.retryable,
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
    if (retryable && arguments != null) 'arguments': arguments,
    if (retryable && arguments != null) 'retryable': true,
    if (updatedAt != null) 'updatedAt': updatedAt!.toIso8601String(),
  };

  factory UiToolActionState.fromJson(Map<String, dynamic> json) {
    final rawArgs = json['arguments'];
    final sanitized = rawArgs is Map
        ? UiToolArgumentsSnapshot.sanitize({
            for (final entry in rawArgs.entries)
              entry.key.toString(): entry.value,
          })
        : (snapshot: null, retryable: false);
    final persistedRetryable =
        (json['retryable'] as bool? ?? (rawArgs is Map)) &&
        sanitized.retryable &&
        sanitized.snapshot != null;

    return UiToolActionState(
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
      arguments: persistedRetryable ? sanitized.snapshot : null,
      retryable: persistedRetryable,
      updatedAt: json['updatedAt'] is String
          ? DateTime.tryParse(json['updatedAt'] as String)
          : null,
    );
  }
}
