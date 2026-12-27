import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../data/models/message_part.dart';
import '../../../data/models/tool_call_record.dart';
import '../../../data/repositories/generated_ui_repository.dart';
import '../engine/ui_expression_engine.dart';
import '../engine/ui_tool_data_resolver.dart';
import '../engine/ui_version_migrator.dart';
import '../models/ui_action.dart';
import '../models/ui_document.dart';
import '../models/ui_node.dart';
import '../models/ui_state_record.dart';

/// 界面内组件上报的字段校验规则（与 `<state>` 声明合并生效）。
class UiFieldValidationRule {
  const UiFieldValidationRule({
    required this.name,
    this.label,
    this.requiredField = false,
    this.pattern,
    this.validationMessage,
    this.minLength,
    this.maxLength,
    this.minValue,
    this.maxValue,
  });

  final String name;
  final String? label;
  final bool requiredField;
  final String? pattern;
  final String? validationMessage;
  final int? minLength;
  final int? maxLength;
  final double? minValue;
  final double? maxValue;
}

/// 界面内受控工具调用请求。
class UiToolInvocationRequest {
  const UiToolInvocationRequest({
    required this.conversationId,
    required this.branchScopeKey,
    required this.messageId,
    required this.blockId,
    required this.uiId,
    required this.uiTitle,
    required this.revision,
    required this.actionId,
    required this.attempt,
    required this.idempotencyKey,
    required this.toolName,
    required this.arguments,
  });

  final String conversationId;
  final String branchScopeKey;
  final String messageId;
  final String blockId;
  final String uiId;
  final String uiTitle;
  final int revision;
  final String actionId;
  final int attempt;
  final String idempotencyKey;
  final String toolName;
  final Map<String, Object?> arguments;
}

/// 界面内受控工具调用结算结果。
class UiToolInvocationResult {
  const UiToolInvocationResult({
    required this.phase,
    this.summary = '',
    this.resultText,
    this.errorMessage,
    this.items = const [],
    this.toolCallId,
  });

  final UiToolActionPhase phase;
  final String summary;
  final String? resultText;
  final String? errorMessage;
  final List<UiToolItemState> items;
  final String? toolCallId;
}

/// 宿主注入的工具调用执行器回调（经由统一 ToolExecutor 与 ToolConfirmationHost）。
typedef UiToolExecutionCallback = Future<UiToolInvocationResult> Function(
  UiToolInvocationRequest request, {
  required void Function(
    UiToolActionPhase phase, {
    String? summary,
    List<UiToolItemState>? items,
  })
  onProgress,
  required void Function(VoidCallback cancel) registerCancel,
});

/// 单个生成式 UI 块的运行时状态与动作控制器。
///
/// 职责边界：
/// - 输入：解析并校验后的 [UiDocument]、持久化状态快照、当前分支工具记录与宿主回调
/// - 输出：字段值、派生计算、校验错误、表格/标签局部态、受控工具动作阶段
/// - 副作用：160ms 节流持久化状态到仓储、管理局部播放与确认倒计时定时器
class UiBlockController extends ChangeNotifier {
  UiBlockController({
    required UiDocument doc,
    required this.conversationId,
    required this.messageId,
    required this.branchScopeKey,
    required this.blockId,
    GeneratedUiStateRecord? initialRecord,
    UiDocument? replacesDoc,
    String? replacesBlockId,
    Map<String, Object?>? replacesState,
    DateTime? replacesUpdatedAt,
    Map<String, ToolCallRecord> branchToolCalls = const {},
    bool isToolDataLoading = false,
    this.onPersist,
    this.onLiveStateChanged,
    UiExpressionEngine? exprEngine,
  }) : _doc = doc,
       _expr = exprEngine ?? UiExpressionEngine(),
       _lastStateUpdatedAt = initialRecord?.updatedAt ?? replacesUpdatedAt {
    _values = Map<String, Object?>.of(doc.initialStateMap());
    if (initialRecord != null) {
      _values.addAll(initialRecord.values);
      _submitted = initialRecord.submitted;
      _submittedValues = initialRecord.submittedValues == null
          ? null
          : Map<String, Object?>.of(initialRecord.submittedValues!);
      _actionStates = {
        for (final e in initialRecord.actionStates.entries)
          e.key: e.value.settleForRestart(),
      };
      _dataSnapshots = Map<String, UiDataSnapshot>.of(
        initialRecord.dataSnapshots,
      );
      _migratedFromBlockId = initialRecord.migratedFromBlockId;
      _migrationSummary = initialRecord.migrationSummary;
    } else if (replacesDoc != null && replacesState != null) {
      final migrated = UiVersionMigrator.migrate(
        previousDoc: replacesDoc,
        previousState: replacesState,
        nextDoc: doc,
      );
      _values = Map<String, Object?>.of(migrated.state);
      _migratedFromBlockId = replacesBlockId;
      _migrationSummary = migrated.summary;
      _needsInitialPersist = true;
    }

    if (doc.dataSources.isNotEmpty) {
      final resolved = UiToolDataResolver.resolveAll(
        doc: doc,
        branchToolCalls: branchToolCalls,
        existingSnapshots: _dataSnapshots,
        isLoading: isToolDataLoading,
      );
      if (resolved.isNotEmpty) {
        _dataSnapshots = resolved;
        final hasNewlyResolved = resolved.entries.any(
          (e) =>
              e.value.isResolved &&
              !(initialRecord?.dataSnapshots[e.key]?.isResolved ?? false),
        );
        if (hasNewlyResolved) {
          _needsInitialPersist = true;
        }
      }
    }

    _recomputeDerived();
    if (_needsInitialPersist) {
      scheduleMicrotask(() {
        if (!_disposed) _persistNow();
      });
    }
  }

  final String conversationId;
  final String messageId;
  final String branchScopeKey;
  final String blockId;
  final Future<void> Function(GeneratedUiStateRecord record)? onPersist;
  final void Function(GeneratedUiStateRecord record)? onLiveStateChanged;
  final UiExpressionEngine _expr;

  UiDocument _doc;
  late Map<String, Object?> _values;
  Map<String, Object?> _computed = const {};
  final Map<String, String> _fieldErrors = {};
  final Map<String, UiFieldValidationRule> _registeredRules = {};
  // 运行期求值与渲染诊断（不触发 notifyListeners，避免 build 期间重入；供「查看描述 -> 诊断」检视）。
  final Map<String, UiDiagnostic> _runtimeDiagnostics = {};

  bool _submitted = false;
  Map<String, Object?>? _submittedValues;
  Map<String, UiToolActionState> _actionStates = {};
  Map<String, UiDataSnapshot> _dataSnapshots = {};
  String? _migratedFromBlockId;
  UiMigrationSummary? _migrationSummary;
  bool _modifiedAfterMigration = false;
  bool _needsInitialPersist = false;
  bool _disposed = false;
  bool _dirtyPending = false;
  DateTime? _lastStateUpdatedAt;

  // 局部非持久化视图态（Tab、手风琴、表格筛选/排序/分页、Canvas 交互激活）
  final Map<String, int> _tabIndices = {};
  final Map<String, bool> _accordionOpen = {};
  final Map<String, String> _tableFilters = {};
  final Map<String, String?> _tableSortCol = {};
  final Map<String, bool> _tableSortAsc = {};
  final Map<String, int> _tablePages = {};
  final Set<String> _engagedCanvases = {};

  // 局部播放定时器（场景 ⑦ 单位圆动画等）
  Timer? _playTimer;
  String? _playingField;
  Timer? _persistTimer;

  // 倒计时与取消回调按 (actionId, attempt) 严格隔离，防止旧 attempt 收尾误伤新 attempt。
  final Map<(String actionId, int attempt), Timer> _countdownTimers = {};
  final Map<(String actionId, int attempt), VoidCallback> _cancelCallbacks = {};

  UiDocument get doc => _doc;
  List<UiDiagnostic> get allDiagnostics => [
    ..._doc.diagnostics,
    ..._runtimeDiagnostics.values,
  ];
  Map<String, Object?> get values => Map.unmodifiable(_values);
  Map<String, Object?> get computed => Map.unmodifiable(_computed);
  Map<String, String> get fieldErrors => Map.unmodifiable(_fieldErrors);
  bool get submitted => _submitted;
  Map<String, Object?>? get submittedValues =>
      _submittedValues == null ? null : Map.unmodifiable(_submittedValues!);
  Map<String, UiToolActionState> get actionStates =>
      Map.unmodifiable(_actionStates);
  Map<String, UiDataSnapshot> get dataSnapshots =>
      Map.unmodifiable(_dataSnapshots);
  UiMigrationSummary? get migrationSummary => _migrationSummary;
  bool get modifiedAfterMigration => _modifiedAfterMigration;
  bool get isPlaying => _playTimer != null && _playTimer!.isActive;
  String? get playingField => _playingField;

  bool get hasAnyConfirmingAction => _actionStates.values.any(
    (a) => a.phase == UiToolActionPhase.awaitingConfirmation,
  );

  bool get hasAnyRunningAction =>
      _actionStates.values.any((a) => a.phase == UiToolActionPhase.running);

  /// 当前被用户调整过的状态字段名集合。
  Set<String> get adjustedFieldNames {
    final result = <String>{};
    for (final decl in _doc.states) {
      final cur = _values[decl.name];
      if (!_valuesEqual(cur, decl.initial)) {
        result.add(decl.name);
      }
    }
    return result;
  }

  int get adjustedCount => adjustedFieldNames.length;

  /// 流式构建阶段增量更新 AST：补入新声明的默认字段，不覆盖用户已改值。
  void updateDocument(
    UiDocument nextDoc, {
    Map<String, ToolCallRecord> branchToolCalls = const {},
    bool isToolDataLoading = false,
  }) {
    _doc = nextDoc;
    _runtimeDiagnostics.clear();
    for (final decl in nextDoc.states) {
      _values.putIfAbsent(decl.name, () => decl.initial);
    }
    var newlyResolved = false;
    if (nextDoc.dataSources.isNotEmpty) {
      final nextSnapshots = UiToolDataResolver.resolveAll(
        doc: nextDoc,
        branchToolCalls: branchToolCalls,
        existingSnapshots: _dataSnapshots,
        isLoading: isToolDataLoading,
      );
      newlyResolved = nextSnapshots.entries.any(
        (e) =>
            e.value.isResolved && !(_dataSnapshots[e.key]?.isResolved ?? false),
      );
      _dataSnapshots = nextSnapshots;
    }
    _recomputeDerived();
    notifyListeners();
    if (newlyResolved) _persistNow();
  }

  /// 当前分支工具记录或异步加载状态更新时刷新尚未冻结的 `<data>` 快照；
  /// 已成功冻结的历史快照保持不变，确保历史回放一致性并避免重复解析。
  void syncBranchToolCalls(
    Map<String, ToolCallRecord> branchToolCalls, {
    bool isLoading = false,
  }) {
    if (_disposed || _doc.dataSources.isEmpty) return;
    final allResolved = _doc.dataSources.every(
      (decl) => _dataSnapshots[decl.name]?.isResolved ?? false,
    );
    if (allResolved) return;

    final nextSnapshots = UiToolDataResolver.resolveAll(
      doc: _doc,
      branchToolCalls: branchToolCalls,
      existingSnapshots: _dataSnapshots,
      isLoading: isLoading,
    );
    if (_snapshotsEquivalent(_dataSnapshots, nextSnapshots)) return;

    final newlyResolved = nextSnapshots.entries.any(
      (e) =>
          e.value.isResolved && !(_dataSnapshots[e.key]?.isResolved ?? false),
    );
    _dataSnapshots = nextSnapshots;
    _recomputeDerived();
    notifyListeners();
    if (newlyResolved) _persistNow();
  }

  /// 从外部仓储变更同步（例如跨区域同步），正在本地拖动防抖时不覆盖。
  void syncExternalRecord(GeneratedUiStateRecord record) {
    if (_dirtyPending) return;
    var changed = false;
    if (record.submitted != _submitted) {
      _submitted = record.submitted;
      _submittedValues = record.submittedValues == null
          ? null
          : Map<String, Object?>.of(record.submittedValues!);
      changed = true;
    }
    for (final entry in record.values.entries) {
      if (!_valuesEqual(_values[entry.key], entry.value)) {
        _values[entry.key] = entry.value;
        changed = true;
      }
    }
    for (final entry in record.dataSnapshots.entries) {
      final local = _dataSnapshots[entry.key];
      if (entry.value.isResolved && !(local?.isResolved ?? false)) {
        _dataSnapshots[entry.key] = entry.value;
        changed = true;
      }
    }
    if (changed) {
      _recomputeDerived();
      notifyListeners();
    }
  }

  /// 构造求值作用域：状态值 + 派生计算 + 只读数据快照 + 局部循环变量。
  Map<String, Object?> buildScope([Map<String, Object?> extra = const {}]) => {
    ..._values,
    ..._computed,
    for (final e in _dataSnapshots.entries) e.key: e.value.data,
    ...extra,
  };

  /// 安全求值节点属性；出错时抛 [UiExprException] 供调用方做子树错误隔离。
  Object? evalAttr(UiAttrValue? attr, {Map<String, Object?> extra = const {}}) {
    if (attr == null) return null;
    switch (attr) {
      case UiLiteralValue(:final value):
        return value;
      case UiExprValue(:final expr):
        return _expr.evaluate(expr, buildScope(extra));
      case UiTemplateValue(:final parts):
        final scope = buildScope(extra);
        final buf = StringBuffer();
        for (final part in parts) {
          switch (part) {
            case UiTemplateText(:final text):
              buf.write(text);
            case UiTemplateExpr(:final expr):
              final val = _expr.evaluate(expr, scope);
              buf.write(formatValue(val));
          }
        }
        return buf.toString();
    }
  }

  String evalString(
    UiAttrValue? attr, {
    String fallback = '',
    Map<String, Object?> extra = const {},
  }) {
    final val = evalAttr(attr, extra: extra);
    if (val == null) return fallback;
    return formatValue(val);
  }

  double? evalNum(UiAttrValue? attr, {Map<String, Object?> extra = const {}}) {
    final val = evalAttr(attr, extra: extra);
    if (val is num) return val.toDouble();
    if (val is String) return double.tryParse(val.trim());
    return null;
  }

  bool evalBool(
    UiAttrValue? attr, {
    bool fallback = false,
    Map<String, Object?> extra = const {},
  }) {
    final val = evalAttr(attr, extra: extra);
    if (val == null) return fallback;
    if (val is bool) return val;
    if (val is num) return val != 0 && val.isFinite;
    if (val is String) {
      final low = val.trim().toLowerCase();
      if (low == 'true' || low == '1') return true;
      if (low == 'false' || low == '0' || low.isEmpty) return false;
      return true;
    }
    if (val is List) return val.isNotEmpty;
    if (val is Map) return val.isNotEmpty;
    return fallback;
  }

  /// 有目标时对象本身是字段值；无目标的对象则是用同一个旧作用域求出的整批更新。
  void applySet(UiNode node, {Map<String, Object?> extra = const {}}) {
    final target = node.literalString('target') ?? node.literalString('bind');
    try {
      final value = evalAttr(node.attr('value'), extra: extra);
      if (target != null && target.isNotEmpty) {
        final reset = node.resetOnSet;
        _setFields({target: value, ?reset?.name: reset?.initial});
      } else if (value is Map<String, Object?> &&
          value.keys.every((name) => _doc.stateByName(name) != null)) {
        _setFields(value);
      } else {
        throw const UiExprException('批量赋值需要已声明的状态字段');
      }
    } on UiExprException catch (e) {
      // 点击发生在组件构建边界之外。求值失败保留整份旧状态，并记录到卡片诊断。
      recordRuntimeDiagnostic(
        UiDiagnostic(
          severity: UiDiagnosticSeverity.error,
          message: '赋值失败：${e.message}',
          nodeKey: node.key,
          code: 'runtime_set_error',
        ),
      );
    }
  }

  void setField(
    String name,
    Object? value, {
    bool clampNumeric = true,
    bool persist = true,
  }) => _setFields({name: value}, clampNumeric: clampNumeric, persist: persist);

  /// 一次动作只发布一个完整快照，避免切题时用旧答案判新题，或把中间状态写入历史。
  void _setFields(
    Map<String, Object?> updates, {
    bool clampNumeric = true,
    bool persist = true,
  }) {
    if (_submitted) return;
    var changed = false;
    for (final MapEntry(key: name, value: value) in updates.entries) {
      final next = clampNumeric ? _normalizeField(name, value) : value;
      if (_valuesEqual(_values[name], next)) continue;
      _values[name] = next;
      _fieldErrors.remove(name);
      changed = true;
    }
    if (!changed) return;
    if (_migrationSummary != null) {
      _modifiedAfterMigration = true;
    }
    _recomputeDerived();
    notifyListeners();
    if (persist) {
      _lastStateUpdatedAt = DateTime.now();
      onLiveStateChanged?.call(buildStateRecord());
      _schedulePersist();
    }
  }

  Object? _normalizeField(String name, Object? value) {
    final decl = _doc.stateByName(name);
    if (decl == null || decl.type != UiStateType.number) return value;
    final number = value is num
        ? value.toDouble()
        : double.tryParse(value?.toString().trim() ?? '');
    if (number == null || !number.isFinite) return value;
    double clamp(double v) {
      if (decl.min != null && v < decl.min!) return decl.min!;
      if (decl.max != null && v > decl.max!) return decl.max!;
      return v;
    }

    final clamped = clamp(number);
    final step = decl.step;
    if (step == null || step <= 0) return clamped;
    final base = decl.min ?? 0.0;
    final steps = ((clamped - base) / step).round();
    // 对齐步长后可能超过不整除的上界，同时消除 IEEE 754 尾数漂移。
    return clamp(double.parse((base + steps * step).toStringAsPrecision(10)));
  }

  /// 恢复所有局部字段到当前版本默认值。
  void resetToInitial() {
    if (_submitted) return;
    pausePlayback();
    _values = Map<String, Object?>.of(_doc.initialStateMap());
    _fieldErrors.clear();
    _modifiedAfterMigration = false;
    _lastStateUpdatedAt = DateTime.now();
    _recomputeDerived();
    notifyListeners();
    onLiveStateChanged?.call(buildStateRecord());
    _persistNow();
  }

  /// 注册表单字段的额外校验规则（由输入框组件在构建时同步）。
  void registerValidationRule(UiFieldValidationRule rule) {
    _registeredRules[rule.name] = rule;
  }

  /// 校验所有必填与格式约束；返回是否通过。
  bool validateForSubmit() {
    _fieldErrors.clear();
    final checked = <String>{};

    for (final decl in _doc.states) {
      checked.add(decl.name);
      final extra = _registeredRules[decl.name];
      final err = _validateSingleField(
        value: _values[decl.name],
        requiredField: decl.requiredField || (extra?.requiredField ?? false),
        pattern: extra?.pattern ?? decl.pattern,
        validationMessage: extra?.validationMessage ?? decl.validationMessage,
        minLength: extra?.minLength,
        maxLength: extra?.maxLength,
        minValue: extra?.minValue ?? decl.min,
        maxValue: extra?.maxValue ?? decl.max,
      );
      if (err != null) _fieldErrors[decl.name] = err;
    }

    for (final entry in _registeredRules.entries) {
      if (checked.contains(entry.key)) continue;
      final rule = entry.value;
      final err = _validateSingleField(
        value: _values[rule.name],
        requiredField: rule.requiredField,
        pattern: rule.pattern,
        validationMessage: rule.validationMessage,
        minLength: rule.minLength,
        maxLength: rule.maxLength,
        minValue: rule.minValue,
        maxValue: rule.maxValue,
      );
      if (err != null) _fieldErrors[rule.name] = err;
    }

    notifyListeners();
    return _fieldErrors.isEmpty;
  }

  /// 提交表单并冻结为只读键值回执，返回可供 [UiEventPart] 使用的结构化字段列表。
  List<UiEventField> markSubmitted() {
    pausePlayback();
    _submitted = true;
    _submittedValues = Map<String, Object?>.of(_values);
    _fieldErrors.clear();
    _lastStateUpdatedAt = DateTime.now();
    notifyListeners();
    onLiveStateChanged?.call(buildStateRecord());
    _persistNow();
    return buildSubmittedFields();
  }

  /// 组装当前表单字段的结构化键值列表（供冻结视图与用户消息回显）。
  List<UiEventField> buildSubmittedFields() {
    final source = _submittedValues ?? _values;
    final fields = <UiEventField>[];
    for (final decl in _doc.states) {
      final raw = source[decl.name];
      if (raw == null) continue;
      final text = _formatWithUnit(raw, decl.unit);
      if (text.isEmpty) continue;
      final rule = _registeredRules[decl.name];
      final label = decl.perceive ?? rule?.label ?? decl.name;
      fields.add(UiEventField(label: label, value: text));
    }
    return fields;
  }

  /// 刷新绑定工具数据快照（如点按「刷新数据」）。
  void refreshDataSources(Map<String, ToolCallRecord> branchToolCalls) {
    if (_doc.dataSources.isEmpty) return;
    _dataSnapshots = UiToolDataResolver.resolveAll(
      doc: _doc,
      branchToolCalls: branchToolCalls,
    );
    _recomputeDerived();
    notifyListeners();
    _persistNow();
  }

  // ── 局部播放（Canvas 动画 / 单位圆等）──

  void togglePlay({
    required String stateName,
    double step = 2,
    double? min,
    double? max,
    int intervalMs = 33,
    bool disableAnimations = false,
  }) {
    if (isPlaying && _playingField == stateName) {
      pausePlayback();
      return;
    }
    if (disableAnimations) {
      // 降低动效模式不启动持续轮询动画，改为单步推进
      stepField(stateName, delta: step * 5, min: min, max: max);
      return;
    }
    pausePlayback();
    final decl = _doc.stateByName(stateName);
    final lo = min ?? decl?.min ?? 0;
    final hi = max ?? decl?.max ?? 360;
    _playingField = stateName;
    _playTimer = Timer.periodic(
      Duration(milliseconds: intervalMs.clamp(16, 1000)),
      (_) {
        if (_disposed) {
          pausePlayback();
          return;
        }
        final cur = (_values[stateName] as num?)?.toDouble() ?? lo;
        var next = cur + step;
        if (next > hi) next = lo + (next - hi);
        if (next < lo) next = hi - (lo - next);
        setField(stateName, next, clampNumeric: false, persist: false);
      },
    );
    notifyListeners();
  }

  void pausePlayback() {
    if (_playTimer != null) {
      _playTimer!.cancel();
      _playTimer = null;
      _playingField = null;
      if (!_disposed) {
        notifyListeners();
        _schedulePersist();
      }
    }
  }

  void stepField(
    String stateName, {
    required double delta,
    double? min,
    double? max,
  }) {
    final decl = _doc.stateByName(stateName);
    final lo = min ?? decl?.min ?? 0;
    final hi = max ?? decl?.max ?? 360;
    final cur = (_values[stateName] as num?)?.toDouble() ?? lo;
    var next = cur + delta;
    if (next > hi) next = lo + (next - hi);
    if (next < lo) next = hi - (lo - next);
    setField(stateName, next, clampNumeric: false);
  }

  // ── 界面内受控工具调用生命周期（严格对齐规范 07）──

  UiToolActionState actionStateOf(String actionId, String toolName) =>
      _actionStates[actionId] ??
      UiToolActionState(actionId: actionId, toolName: toolName);

  /// 当前动作是否具备可可靠重放的持久化参数快照。
  bool canRetryToolAction(String actionId) {
    final cur = _actionStates[actionId];
    return cur != null && !cur.isBusy && cur.canRetry;
  }

  /// 按持久化参数快照重试已结束的界面内工具动作；无法可靠恢复参数时直接忽略，不静默传 `{}`。
  Future<void> retryToolAction({
    required String actionId,
    required UiToolExecutionCallback executor,
    bool requiresConfirmation = true,
  }) async {
    final cur = _actionStates[actionId];
    if (cur == null || cur.isBusy || !cur.canRetry) return;
    await triggerToolAction(
      actionId: actionId,
      toolName: cur.toolName,
      arguments: cur.arguments!,
      executor: executor,
      initialItems: cur.items,
      requiresConfirmation: requiresConfirmation,
    );
  }

  /// 触发一次受控工具调用（同动作在等待确认/执行中禁止重复提交）。
  Future<void> triggerToolAction({
    required String actionId,
    required String toolName,
    required Map<String, Object?> arguments,
    required UiToolExecutionCallback executor,
    List<UiToolItemState> initialItems = const [],
    bool requiresConfirmation = true,
  }) async {
    final prev = actionStateOf(actionId, toolName);
    if (prev.isBusy) return;

    final nextAttempt = prev.attempt + 1;
    final idempotencyKey =
        '$conversationId:$branchScopeKey:$blockId:$actionId:r${_doc.revision}:a$nextAttempt';
    final expectedRevision = _doc.revision;
    final expectedBranch = branchScopeKey;
    final sanitizedArgs = UiToolArgumentsSnapshot.sanitize(arguments);

    final state = UiToolActionState(
      actionId: actionId,
      toolName: toolName,
      attempt: nextAttempt,
      idempotencyKey: idempotencyKey,
      phase: requiresConfirmation
          ? UiToolActionPhase.awaitingConfirmation
          : UiToolActionPhase.running,
      confirmationLeftSeconds: requiresConfirmation ? 60 : null,
      summary: requiresConfirmation ? '待确认' : '执行中',
      items: initialItems,
      arguments: sanitizedArgs.snapshot,
      retryable: sanitizedArgs.retryable,
      updatedAt: DateTime.now(),
    );
    _actionStates[actionId] = state;
    notifyListeners();
    _persistNow();

    if (requiresConfirmation) {
      _startConfirmationCountdown(
        actionId,
        nextAttempt,
        expectedRevision: expectedRevision,
        expectedBranch: expectedBranch,
      );
    }

    final request = UiToolInvocationRequest(
      conversationId: conversationId,
      branchScopeKey: branchScopeKey,
      messageId: messageId,
      blockId: blockId,
      uiId: _doc.id,
      uiTitle: _doc.title?.trim().isNotEmpty == true
          ? _doc.title!.trim()
          : _doc.id,
      revision: _doc.revision,
      actionId: actionId,
      attempt: nextAttempt,
      idempotencyKey: idempotencyKey,
      toolName: toolName,
      arguments: Map<String, Object?>.unmodifiable(
        Map<String, Object?>.of(arguments),
      ),
    );

    try {
      final result = await executor(
        request,
        onProgress: (phase, {summary, items}) {
          if (!_isAttemptActive(
            actionId: actionId,
            attempt: nextAttempt,
            expectedRevision: expectedRevision,
            expectedBranch: expectedBranch,
          )) {
            return;
          }
          // 禁止回退到 idle 或从 running 退回 awaitingConfirmation
          if (phase == UiToolActionPhase.idle) return;
          final cur = _actionStates[actionId]!;
          if (cur.phase == UiToolActionPhase.running &&
              phase == UiToolActionPhase.awaitingConfirmation) {
            return;
          }
          if (phase != UiToolActionPhase.awaitingConfirmation) {
            _stopConfirmationCountdown(actionId, nextAttempt);
          }
          if (phase.isTerminal) {
            _removeCancelCallback(actionId, nextAttempt);
          }
          _actionStates[actionId] = cur.copyWith(
            phase: phase,
            clearCountdown: phase != UiToolActionPhase.awaitingConfirmation,
            summary: summary ?? cur.summary,
            items: items ?? cur.items,
            updatedAt: DateTime.now(),
          );
          notifyListeners();
          if (phase.isTerminal) _persistNow();
        },
        registerCancel: (cancel) {
          if (!_isAttemptActive(
            actionId: actionId,
            attempt: nextAttempt,
            expectedRevision: expectedRevision,
            expectedBranch: expectedBranch,
          )) {
            // 若在注册前已取消或已被新 attempt 取代，立即补发取消，不覆盖新 attempt 句柄。
            cancel();
            return;
          }
          _cancelCallbacks[(actionId, nextAttempt)] = cancel;
        },
      );

      // 仅清理属于本次 (actionId, nextAttempt) 的句柄，绝不影响新 attempt。
      _stopConfirmationCountdown(actionId, nextAttempt);
      _removeCancelCallback(actionId, nextAttempt);
      if (!_isAttemptActive(
        actionId: actionId,
        attempt: nextAttempt,
        expectedRevision: expectedRevision,
        expectedBranch: expectedBranch,
      )) {
        return;
      }

      final cur = _actionStates[actionId]!;
      final settledPhase = result.phase.isTerminal
          ? result.phase
          : UiToolActionPhase.failed;
      _actionStates[actionId] = cur.copyWith(
        phase: settledPhase,
        clearCountdown: true,
        summary: result.summary,
        resultText: result.resultText,
        errorMessage: result.errorMessage,
        clearError: result.errorMessage == null,
        items: result.items.isNotEmpty ? result.items : cur.items,
        updatedAt: DateTime.now(),
      );
      notifyListeners();
      _persistNow();
    } on Exception catch (e) {
      _stopConfirmationCountdown(actionId, nextAttempt);
      _removeCancelCallback(actionId, nextAttempt);
      if (!_isAttemptActive(
        actionId: actionId,
        attempt: nextAttempt,
        expectedRevision: expectedRevision,
        expectedBranch: expectedBranch,
      )) {
        return;
      }
      final cur = _actionStates[actionId]!;
      _actionStates[actionId] = cur.copyWith(
        phase: UiToolActionPhase.failed,
        clearCountdown: true,
        summary: '执行失败',
        errorMessage: e.toString(),
        updatedAt: DateTime.now(),
      );
      notifyListeners();
      _persistNow();
    }
  }

  /// 取消当前待确认或执行中的界面内工具动作。
  void cancelToolAction(String actionId) {
    final cur = _actionStates[actionId];
    if (cur == null || !cur.isBusy || cur.isTerminal) return;
    final attempt = cur.attempt;
    _stopConfirmationCountdown(actionId, attempt);
    final cancel = _removeCancelCallback(actionId, attempt);
    // 先落终态再触发外部 cancel，避免同步重入的 onProgress 反向覆盖 cancelled。
    _actionStates[actionId] = cur.copyWith(
      phase: UiToolActionPhase.cancelled,
      clearCountdown: true,
      summary: '已取消',
      items: [
        for (final item in cur.items)
          if (item.outcome == UiToolItemOutcome.running ||
              item.outcome == UiToolItemOutcome.queued)
            item.copyWith(outcome: UiToolItemOutcome.cancelled, note: '已取消')
          else
            item,
      ],
      updatedAt: DateTime.now(),
    );
    notifyListeners();
    _persistNow();
    cancel?.call();
  }

  /// 标记该工具结果已通过「让相月看看」同步给模型，持久化防止重复发送。
  void markToolActionContinued(String actionId) {
    final cur = _actionStates[actionId];
    if (cur == null || cur.continued) return;
    _actionStates[actionId] = cur.copyWith(
      continued: true,
      updatedAt: DateTime.now(),
    );
    notifyListeners();
    _persistNow();
  }

  // ── 局部复合控件状态 ──

  int tabIndexOf(String key, {int fallback = 0}) =>
      _tabIndices[key] ?? fallback;

  void setTabIndex(String key, int index) {
    if (_tabIndices[key] == index) return;
    _tabIndices[key] = index;
    notifyListeners();
  }

  bool accordionOpenOf(String key, {bool fallback = false}) =>
      _accordionOpen[key] ?? fallback;

  void toggleAccordion(String key, {bool fallback = false}) {
    _accordionOpen[key] = !accordionOpenOf(key, fallback: fallback);
    notifyListeners();
  }

  String tableFilterOf(String key) => _tableFilters[key] ?? '';
  void setTableFilter(String key, String value) {
    _tableFilters[key] = value;
    _tablePages[key] = 0;
    notifyListeners();
  }

  String? tableSortColOf(String key) => _tableSortCol[key];
  bool tableSortAscOf(String key) => _tableSortAsc[key] ?? true;
  void toggleTableSort(String key, String column) {
    if (_tableSortCol[key] == column) {
      _tableSortAsc[key] = !(_tableSortAsc[key] ?? true);
    } else {
      _tableSortCol[key] = column;
      _tableSortAsc[key] = true;
    }
    notifyListeners();
  }

  int tablePageOf(String key) => _tablePages[key] ?? 0;
  void setTablePage(String key, int page) {
    _tablePages[key] = page;
    notifyListeners();
  }

  bool isCanvasEngaged(String key) => _engagedCanvases.contains(key);
  void setCanvasEngaged(String key, bool engaged) {
    final changed = engaged
        ? _engagedCanvases.add(key)
        : _engagedCanvases.remove(key);
    if (changed) notifyListeners();
  }

  // ── 内部工具方法 ──

  /// 仅当控制器未释放、文档修订与分支匹配、且目标 `(actionId, attempt)` 仍处于非终态活跃期时返回 true。
  bool _isAttemptActive({
    required String actionId,
    required int attempt,
    required int expectedRevision,
    required String expectedBranch,
  }) {
    if (_disposed) return false;
    if (_doc.revision != expectedRevision) return false;
    if (branchScopeKey != expectedBranch) return false;
    final cur = _actionStates[actionId];
    if (cur == null || cur.attempt != attempt) return false;
    return cur.isBusy && !cur.isTerminal;
  }

  void _startConfirmationCountdown(
    String actionId,
    int attempt, {
    required int expectedRevision,
    required String expectedBranch,
  }) {
    _stopConfirmationCountdown(actionId, attempt);
    final key = (actionId, attempt);
    _countdownTimers[key] = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!_isAttemptActive(
        actionId: actionId,
        attempt: attempt,
        expectedRevision: expectedRevision,
        expectedBranch: expectedBranch,
      )) {
        timer.cancel();
        if (identical(_countdownTimers[key], timer)) {
          _countdownTimers.remove(key);
        }
        return;
      }
      final cur = _actionStates[actionId]!;
      if (cur.phase != UiToolActionPhase.awaitingConfirmation) {
        timer.cancel();
        if (identical(_countdownTimers[key], timer)) {
          _countdownTimers.remove(key);
        }
        return;
      }
      final left = (cur.confirmationLeftSeconds ?? 1) - 1;
      if (left <= 0) {
        timer.cancel();
        if (identical(_countdownTimers[key], timer)) {
          _countdownTimers.remove(key);
        }
        final cancel = _removeCancelCallback(actionId, attempt);
        _actionStates[actionId] = cur.copyWith(
          phase: UiToolActionPhase.timedOut,
          clearCountdown: true,
          summary: '确认超时',
          updatedAt: DateTime.now(),
        );
        notifyListeners();
        _persistNow();
        cancel?.call();
      } else {
        _actionStates[actionId] = cur.copyWith(confirmationLeftSeconds: left);
        notifyListeners();
      }
    });
  }

  void _stopConfirmationCountdown(String actionId, int attempt) {
    _countdownTimers.remove((actionId, attempt))?.cancel();
  }

  VoidCallback? _removeCancelCallback(String actionId, int attempt) =>
      _cancelCallbacks.remove((actionId, attempt));

  /// 记录运行期求值/渲染诊断（按节点与错误码去重，不通知重建，避免 build 阶段重入）。
  void recordRuntimeDiagnostic(UiDiagnostic diagnostic) {
    final key = '${diagnostic.nodeKey ?? ''}|${diagnostic.code ?? ''}';
    if (!_runtimeDiagnostics.containsKey(key) &&
        _runtimeDiagnostics.length >= 64) {
      return;
    }
    _runtimeDiagnostics[key] = diagnostic;
  }

  /// 节点重新成功渲染时清除该节点先前的运行期错误诊断。
  void clearNodeRuntimeDiagnostic(String nodeKey) {
    if (_runtimeDiagnostics.isEmpty) return;
    _runtimeDiagnostics.removeWhere((_, d) => d.nodeKey == nodeKey);
  }

  void _recomputeDerived() {
    _runtimeDiagnostics.removeWhere(
      (_, d) => d.code == 'runtime_computed_error',
    );
    if (_doc.computeds.isEmpty) {
      _computed = const {};
      return;
    }
    final next = <String, Object?>{};
    final scope = <String, Object?>{
      ..._values,
      for (final e in _dataSnapshots.entries) e.key: e.value.data,
    };
    for (final comp in _doc.computeds) {
      try {
        final val = _expr.evaluate(comp.expr, scope);
        next[comp.name] = val;
        scope[comp.name] = val;
      } on UiExprException catch (e) {
        next[comp.name] = null;
        recordRuntimeDiagnostic(
          UiDiagnostic(
            severity: UiDiagnosticSeverity.warning,
            message: '派生字段 ${comp.name} 求值失败：${e.message}',
            nodeKey: '${_doc.id}/computed:${comp.name}',
            code: 'runtime_computed_error',
          ),
        );
      }
    }
    _computed = next;
  }

  /// 构造当前内存中的状态快照记录，保留最后一次真实编辑时间戳，避免延迟落库伪造新改动。
  GeneratedUiStateRecord buildStateRecord() => GeneratedUiStateRecord(
    id: GeneratedUiRepository.recordId(
      conversationId: conversationId,
      branchScopeKey: branchScopeKey,
      blockId: blockId,
    ),
    conversationId: conversationId,
    messageId: messageId,
    branchScopeKey: branchScopeKey,
    uiId: _doc.id,
    blockId: blockId,
    revision: _doc.revision,
    values: Map<String, Object?>.of(_values),
    submitted: _submitted,
    submittedValues: _submittedValues == null
        ? null
        : Map<String, Object?>.of(_submittedValues!),
    actionStates: Map<String, UiToolActionState>.of(_actionStates),
    dataSnapshots: {
      for (final entry in _dataSnapshots.entries)
        if (!entry.value.loading) entry.key: entry.value,
    },
    migratedFromBlockId: _migratedFromBlockId,
    migrationSummary: _migrationSummary,
    updatedAt: _lastStateUpdatedAt ?? DateTime.now(),
  );

  /// 立即刷出尚未落库的节流变更（用于拖动条刚结束即点选项/发送按钮时避免防抖竞态）。
  GeneratedUiStateRecord flushPendingPersist() {
    final record = buildStateRecord();
    if (_dirtyPending) {
      _persistNow();
    }
    return record;
  }

  void _schedulePersist() {
    _dirtyPending = true;
    _persistTimer?.cancel();
    _persistTimer = Timer(const Duration(milliseconds: 160), () {
      _dirtyPending = false;
      if (!_disposed) _persistNow();
    });
  }

  void _persistNow() {
    _persistTimer?.cancel();
    _dirtyPending = false;
    final persist = onPersist;
    if (persist == null) return;
    final record = buildStateRecord();
    unawaited(persist(record));
  }

  static bool _snapshotsEquivalent(
    Map<String, UiDataSnapshot> a,
    Map<String, UiDataSnapshot> b,
  ) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      final other = b[entry.key];
      if (other == null) return false;
      final s = entry.value;
      if (s.sourceId != other.sourceId ||
          s.toolName != other.toolName ||
          s.sourceLabel != other.sourceLabel ||
          s.recordCount != other.recordCount ||
          s.error != other.error ||
          s.truncated != other.truncated ||
          s.loading != other.loading) {
        return false;
      }
    }
    return true;
  }

  static String? _validateSingleField({
    required Object? value,
    required bool requiredField,
    String? pattern,
    String? validationMessage,
    int? minLength,
    int? maxLength,
    double? minValue,
    double? maxValue,
  }) {
    final isEmpty =
        value == null ||
        (value is String && value.trim().isEmpty) ||
        (value is List && value.isEmpty);
    if (requiredField && isEmpty) {
      return validationMessage ?? '必填项';
    }
    if (isEmpty) return null;
    if (minValue != null || maxValue != null) {
      final numVal = value is num
          ? value.toDouble()
          : double.tryParse(value.toString().trim());
      if (numVal != null && numVal.isFinite) {
        if (minValue != null && numVal < minValue) {
          return validationMessage ?? '不能小于 ${formatValue(minValue)}';
        }
        if (maxValue != null && numVal > maxValue) {
          return validationMessage ?? '不能大于 ${formatValue(maxValue)}';
        }
      }
    }
    final text = value.toString().trim();
    if (minLength != null && text.length < minLength) {
      return validationMessage ?? '至少 $minLength 个字符';
    }
    if (maxLength != null && text.length > maxLength) {
      return validationMessage ?? '不超过 $maxLength 个字符';
    }
    if (pattern != null && pattern.isNotEmpty) {
      try {
        if (!RegExp(pattern).hasMatch(text)) {
          return validationMessage ?? '格式不符';
        }
      } on FormatException {
        return null;
      }
    }
    return null;
  }

  static String formatValue(Object? value) {
    if (value == null) return '';
    if (value is bool) return value ? '是' : '否';
    if (value is num) {
      if (!value.isFinite) return '—';
      if (value is int) return value.toString();
      if (value == value.truncateToDouble() && value.abs() < 1e12) {
        return value.truncate().toString();
      }
      return value.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
    }
    if (value is List) return value.map(formatValue).join('、');
    return value.toString();
  }

  static String _formatWithUnit(Object? value, String? unit) {
    final base = formatValue(value);
    if (unit == null || unit.isEmpty || base.isEmpty) return base;
    if (base.endsWith(unit)) return base;
    final sep = unit == '%' || unit == '°' ? '' : ' ';
    return '$base$sep$unit';
  }

  static bool _valuesEqual(Object? a, Object? b) {
    if (a == b) return true;
    if (a is num && b is num) return (a - b).abs() < 1e-9;
    if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (!_valuesEqual(a[i], b[i])) return false;
      }
      return true;
    }
    return a?.toString() == b?.toString();
  }

  @override
  void dispose() {
    _disposed = true;
    _playTimer?.cancel();
    for (final t in _countdownTimers.values) {
      t.cancel();
    }
    _countdownTimers.clear();
    final cancels = _cancelCallbacks.values.toList(growable: false);
    _cancelCallbacks.clear();
    for (final cancel in cancels) {
      cancel();
    }
    if (_dirtyPending) {
      _persistNow();
    } else {
      _persistTimer?.cancel();
    }
    super.dispose();
  }
}
