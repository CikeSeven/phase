import 'ui_document.dart';

/// 节点属性值：严格区分字面量与模型声明的受限表达式，外部数据绝不二次求值。
sealed class UiAttrValue {
  const UiAttrValue();
}

/// 静态字面量属性值。
class UiLiteralValue extends UiAttrValue {
  const UiLiteralValue(this.value);
  final Object? value;
}

/// 受限表达式属性值（如 `value={pmt(rate/1200, years*12, amount*10000)}`）。
class UiExprValue extends UiAttrValue {
  const UiExprValue(this.expr);
  final String expr;
}

/// 模板插值片段（混合静态文本与受限表达式）。
sealed class UiTemplatePart {
  const UiTemplatePart();
}

class UiTemplateText extends UiTemplatePart {
  const UiTemplateText(this.text);
  final String text;
}

class UiTemplateExpr extends UiTemplatePart {
  const UiTemplateExpr(this.expr);
  final String expr;
}

/// 含 `{expr}` 插值的字符串属性值。
class UiTemplateValue extends UiAttrValue {
  const UiTemplateValue(this.parts);
  final List<UiTemplatePart> parts;
}

/// 类型化 AST 组件节点。
class UiNode {
  const UiNode({
    required this.key,
    required this.type,
    this.attrs = const {},
    this.children = const [],
    this.textContent,
    this.sourceOffset = 0,
    this.isInteractive = false,
    this.isClosed = true,
    this.nodeError,
    this.resetOnSet,
    this.diagnostics = const [],
  });

  /// 稳定节点 key（优先显式 key，否则按路径生成），保障流式更新与列表重排不丢状态。
  final String key;

  /// 注册表组件类型名（如 `Row`、`Slider`、`Canvas`、`DataTable`）。
  final String type;

  final Map<String, UiAttrValue> attrs;
  final List<UiNode> children;
  final String? textContent;
  final int sourceOffset;

  /// 是否为交互控件；流式未闭合前交互控件以同高骨架占位防止误点。
  final bool isInteractive;

  /// 该节点自身标签是否已完整闭合。
  final bool isClosed;

  /// 单节点局部校验错误；非空时该子树独立降级为赭色提示条。
  final String? nodeError;

  /// 旧版循环题切换索引时要一并恢复初值的选择字段，由校验器从同分支的清除动作确定。
  final UiStateDecl? resetOnSet;

  final List<UiDiagnostic> diagnostics;

  UiAttrValue? attr(String name) => attrs[name];

  String? literalString(String name) {
    final v = attrs[name];
    if (v is UiLiteralValue) {
      final raw = v.value;
      return raw?.toString();
    }
    return null;
  }

  bool literalBool(String name, {bool fallback = false}) {
    final v = attrs[name];
    if (v is UiLiteralValue) {
      final raw = v.value;
      if (raw is bool) return raw;
      if (raw is String) {
        if (raw == 'true' || raw == '1') return true;
        if (raw == 'false' || raw == '0') return false;
      }
    }
    return fallback;
  }

  double? literalNum(String name) {
    final v = attrs[name];
    if (v is UiLiteralValue) {
      final raw = v.value;
      if (raw is num) return raw.toDouble();
      if (raw is String) return double.tryParse(raw.trim());
    }
    return null;
  }

  UiNode copyWith({
    String? key,
    String? type,
    Map<String, UiAttrValue>? attrs,
    List<UiNode>? children,
    String? textContent,
    bool? isInteractive,
    bool? isClosed,
    String? nodeError,
    UiStateDecl? resetOnSet,
    List<UiDiagnostic>? diagnostics,
  }) => UiNode(
    key: key ?? this.key,
    type: type ?? this.type,
    attrs: attrs ?? this.attrs,
    children: children ?? this.children,
    textContent: textContent ?? this.textContent,
    sourceOffset: sourceOffset,
    isInteractive: isInteractive ?? this.isInteractive,
    isClosed: isClosed ?? this.isClosed,
    nodeError: nodeError ?? this.nodeError,
    resetOnSet: resetOnSet ?? this.resetOnSet,
    diagnostics: diagnostics ?? this.diagnostics,
  );
}
