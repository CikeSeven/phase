import 'ui_node.dart';

/// 生成式 UI 容器形态（对齐设计稿规范 01）。
enum UiForm {
  /// 行内形态：无方结、无框，直接落在画布，适合关键数字、迷你图、选项。
  inline,

  /// 面板形态：surface 底 + 1dp line + 圆角 14 + 左侧方结，无独立头部与动作脚。
  panel,

  /// 卡片形态：完整界面，可选 Serif 头部、版本与动作脚。
  card,
}

UiForm uiFormFromName(String? raw, {UiForm fallback = UiForm.card}) =>
    switch (raw?.trim().toLowerCase()) {
      'inline' => UiForm.inline,
      'panel' => UiForm.panel,
      'card' => UiForm.card,
      _ => fallback,
    };

/// 局部状态字段类型。
enum UiStateType { string, number, boolean, list, object }

UiStateType uiStateTypeFromName(String? raw, Object? initial) {
  switch (raw?.trim().toLowerCase()) {
    case 'number' || 'num' || 'int' || 'double' || 'float':
      return UiStateType.number;
    case 'bool' || 'boolean':
      return UiStateType.boolean;
    case 'list' || 'array':
      return UiStateType.list;
    case 'object' || 'map':
      return UiStateType.object;
    case 'string' || 'text' || 'enum':
      return UiStateType.string;
  }
  if (initial is num) return UiStateType.number;
  if (initial is bool) return UiStateType.boolean;
  if (initial is List) return UiStateType.list;
  if (initial is Map) return UiStateType.object;
  return UiStateType.string;
}

/// 局部状态变量声明。
class UiStateDecl {
  const UiStateDecl({
    required this.name,
    required this.type,
    required this.initial,
    this.min,
    this.max,
    this.step,
    this.options = const [],
    this.perceive,
    this.unit,
    this.requiredField = false,
    this.pattern,
    this.validationMessage,
    this.isNew = false,
  });

  final String name;
  final UiStateType type;
  final Object? initial;
  final double? min;
  final double? max;
  final double? step;
  final List<String> options;

  /// 非空即声明为「可感知状态」，携带给用户和模型看的语义名。
  final String? perceive;
  final String? unit;
  final bool requiredField;
  final String? pattern;
  final String? validationMessage;
  final bool isNew;

  bool get isPerceivable => perceive != null && perceive!.trim().isNotEmpty;
}

/// 只读结构化工具/产物数据绑定声明。
class UiDataDecl {
  const UiDataDecl({required this.name, required this.source, this.field});

  final String name;

  /// 引用格式：`tool:<toolCallId>`、`tool:latest:<toolName>`、`artifact:<id>`。
  final String source;

  /// 可选只读字段路径（如 `rows`、`items.records`）。
  final String? field;
}

/// 派生计算字段声明，可随状态感知快照以「派生」标注附给模型。
class UiComputedDecl {
  const UiComputedDecl({
    required this.name,
    required this.expr,
    this.label,
    this.unit,
    this.perceive,
  });

  final String name;
  final String expr;
  final String? label;
  final String? unit;
  final String? perceive;

  bool get isPerceivable => perceive != null && perceive!.trim().isNotEmpty;
}

enum UiDiagnosticSeverity { info, warning, error }

/// 解析或校验阶段产生的诊断条目，供「查看描述」只读检视。
class UiDiagnostic {
  const UiDiagnostic({
    required this.severity,
    required this.message,
    this.nodeKey,
    this.code,
  });

  final UiDiagnosticSeverity severity;
  final String message;
  final String? nodeKey;
  final String? code;
}

/// 解析并校验后的生成式 UI 完整文档 AST。
class UiDocument {
  const UiDocument({
    required this.version,
    required this.id,
    required this.form,
    required this.rawSource,
    this.title,
    this.revision = 1,
    this.baseRevision,
    this.states = const [],
    this.dataSources = const [],
    this.computeds = const [],
    this.children = const [],
    this.fallback = '',
    this.diagnostics = const [],
    this.nodeCount = 0,
    this.isComplete = true,
    this.fatalError,
    this.unsupportedVersion = false,
  });

  final int version;
  final String id;
  final UiForm form;
  final String? title;
  final int revision;
  final int? baseRevision;
  final List<UiStateDecl> states;
  final List<UiDataDecl> dataSources;
  final List<UiComputedDecl> computeds;
  final List<UiNode> children;
  final String fallback;
  final List<UiDiagnostic> diagnostics;
  final String rawSource;
  final int nodeCount;
  final bool isComplete;
  final String? fatalError;
  final bool unsupportedVersion;

  bool get hasFatalError => fatalError != null || unsupportedVersion;

  UiStateDecl? stateByName(String name) {
    for (final s in states) {
      if (s.name == name) return s;
    }
    return null;
  }

  Map<String, Object?> initialStateMap() => {
    for (final s in states) s.name: s.initial,
  };
}
