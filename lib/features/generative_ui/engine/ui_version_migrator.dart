import '../models/ui_document.dart';
import '../models/ui_state_record.dart';

/// 跨轮次版本迁移结果。
class UiMigrationResult {
  const UiMigrationResult({required this.state, required this.summary});

  final Map<String, Object?> state;
  final UiMigrationSummary summary;
}

/// 跨轮次 UI 版本取代与兼容状态迁移器（对齐设计稿场景 ⑧ 与规范 08）。
///
/// 按字段名、类型与约束逐项搬运旧版状态：
/// - 兼容且满足范围/枚举约束：保留旧值
/// - 类型或约束不兼容：重置为新版默认值并记录
/// - 新增字段：采用新版默认值并记录
/// - 移除字段：记录移除并不再注入后续上下文
abstract final class UiVersionMigrator {
  /// 校验 [next] 是否合法地取代 [previous]。
  static bool canSupersede({
    required UiDocument previous,
    required UiDocument next,
  }) {
    if (previous.id != next.id) return false;
    if (next.revision <= previous.revision) return false;
    if (next.baseRevision != null && next.baseRevision != previous.revision) {
      return false;
    }
    return true;
  }

  /// 将旧版 [previousState] 迁移到新版 [nextDoc]。
  static UiMigrationResult migrate({
    required UiDocument previousDoc,
    required Map<String, Object?> previousState,
    required UiDocument nextDoc,
  }) {
    final nextState = <String, Object?>{};
    final kept = <String>[];
    final reset = <String>[];
    final added = <String>[];
    final nextNames = <String>{};

    for (final field in nextDoc.states) {
      nextNames.add(field.name);
      final prevDecl = previousDoc.stateByName(field.name);
      final hadPrev = previousState.containsKey(field.name) || prevDecl != null;

      if (field.isNew || !hadPrev) {
        nextState[field.name] = field.initial;
        added.add(field.name);
        continue;
      }

      final prevVal = previousState.containsKey(field.name)
          ? previousState[field.name]
          : prevDecl?.initial;

      if (_isCompatible(field, prevVal)) {
        nextState[field.name] = _normalize(field, prevVal);
        kept.add(field.name);
      } else {
        nextState[field.name] = field.initial;
        reset.add(field.name);
      }
    }

    final removed = <String>[
      for (final old in previousDoc.states)
        if (!nextNames.contains(old.name)) old.name,
    ];

    return UiMigrationResult(
      state: nextState,
      summary: UiMigrationSummary(
        fromRevision: previousDoc.revision,
        keptFields: kept,
        resetFields: reset,
        addedFields: added,
        removedFields: removed,
      ),
    );
  }

  static bool _isCompatible(UiStateDecl decl, Object? value) {
    if (value == null) return !decl.requiredField;
    switch (decl.type) {
      case UiStateType.number:
        final n = value is num
            ? value.toDouble()
            : double.tryParse(value.toString().trim());
        if (n == null || !n.isFinite) return false;
        if (decl.min != null && n < decl.min!) return false;
        if (decl.max != null && n > decl.max!) return false;
        return true;
      case UiStateType.boolean:
        return value is bool;
      case UiStateType.string:
        if (value is! String && value is! num && value is! bool) return false;
        final s = value.toString();
        if (decl.options.isNotEmpty && !decl.options.contains(s)) return false;
        return true;
      case UiStateType.list:
        return value is List;
      case UiStateType.object:
        return value is Map;
    }
  }

  static Object? _normalize(UiStateDecl decl, Object? value) {
    if (value == null) return decl.initial;
    return switch (decl.type) {
      UiStateType.number =>
        value is num ? value.toDouble() : double.parse(value.toString().trim()),
      UiStateType.boolean => value as bool,
      UiStateType.string => value.toString(),
      UiStateType.list => List<Object?>.of(value as List),
      UiStateType.object => Map<String, Object?>.of((value as Map).cast()),
    };
  }
}
