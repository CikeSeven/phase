import '../models/ui_document.dart';
import '../models/ui_node.dart';
import 'ui_component_registry.dart';
import 'ui_expression_engine.dart';
import 'ui_limits.dart';

/// 生成式 UI AST 严格校验器（对齐规范 02 / 03 与 Issue #43 §7）。
///
/// 策略：
/// - 版本不支持或无有效结构：整块降级为纯文本摘要。
/// - 未知属性：宽容丢弃并记入诊断列表（供「查看描述」查看），不让整块失败。
/// - 未知组件、安全违规输入（如密码类型）或表达式语法错误：局部子树隔离子错误。
class UiValidator {
  UiValidator({UiExpressionEngine? expressionEngine})
    : _expr = expressionEngine ?? UiExpressionEngine();

  final UiExpressionEngine _expr;

  UiDocument validate(UiDocument doc) {
    if (doc.hasFatalError) return doc;
    final diagnostics = List<UiDiagnostic>.of(doc.diagnostics);

    // 1. 校验派生表达式语法
    for (final c in doc.computeds) {
      final err = _expr.validateSyntax(c.expr);
      if (err != null) {
        diagnostics.add(
          UiDiagnostic(
            severity: UiDiagnosticSeverity.warning,
            message: '派生字段 ${c.name} 表达式无效：$err',
            code: 'invalid_computed_expr',
          ),
        );
      }
    }

    // 2. 递归校验节点树
    final validatedChildren = <UiNode>[
      for (final child in doc.children)
        _validateNode(
          child,
          doc: doc,
          diagnostics: diagnostics,
          depth: 0,
          subCardDepth: 0,
        ),
    ];

    if (doc.isComplete && validatedChildren.isEmpty) {
      return UiDocument(
        version: doc.version,
        id: doc.id,
        form: doc.form,
        title: doc.title,
        revision: doc.revision,
        baseRevision: doc.baseRevision,
        states: doc.states,
        dataSources: doc.dataSources,
        computeds: doc.computeds,
        children: const [],
        fallback: doc.fallback,
        diagnostics: diagnostics,
        rawSource: doc.rawSource,
        nodeCount: doc.nodeCount,
        isComplete: doc.isComplete,
        fatalError: '界面缺少可渲染组件',
      );
    }

    return UiDocument(
      version: doc.version,
      id: doc.id,
      form: doc.form,
      title: doc.title,
      revision: doc.revision,
      baseRevision: doc.baseRevision,
      states: doc.states,
      dataSources: doc.dataSources,
      computeds: doc.computeds,
      children: validatedChildren,
      fallback: doc.fallback,
      diagnostics: diagnostics,
      rawSource: doc.rawSource,
      nodeCount: doc.nodeCount,
      isComplete: doc.isComplete,
    );
  }

  UiNode _validateNode(
    UiNode node, {
    required UiDocument doc,
    required List<UiDiagnostic> diagnostics,
    required int depth,
    required int subCardDepth,
  }) {
    if (depth > UiResourceLimits.maxTreeDepth) {
      diagnostics.add(
        UiDiagnostic(
          severity: UiDiagnosticSeverity.error,
          message: '组件树深度超出上限',
          nodeKey: node.key,
          code: 'depth_limit',
        ),
      );
      return node.copyWith(nodeError: '布局嵌套超出上限');
    }

    final spec = UiComponentRegistry.lookup(node.type);
    if (spec == null) {
      diagnostics.add(
        UiDiagnostic(
          severity: UiDiagnosticSeverity.error,
          message: '未知组件：${node.type}',
          nodeKey: node.key,
          code: 'unknown_component',
        ),
      );
      return node.copyWith(nodeError: '不支持的组件');
    }

    // 规范 02：Card 内最多再套一层子卡片，Inline/Panel 不套卡
    var nextSubCardDepth = subCardDepth;
    if (spec.name == 'Card') {
      if (doc.form != UiForm.card ||
          subCardDepth >= UiResourceLimits.maxSubCardDepth) {
        diagnostics.add(
          UiDiagnostic(
            severity: UiDiagnosticSeverity.warning,
            message: '子卡片嵌套受限，已平铺展开',
            nodeKey: node.key,
            code: 'card_nesting_flattened',
          ),
        );
      }
      nextSubCardDepth++;
    }

    // 过滤未知属性并校验表达式语法
    final cleanAttrs = <String, UiAttrValue>{};
    String? nodeError;
    for (final entry in node.attrs.entries) {
      final attrName = entry.key;
      final attrVal = entry.value;
      if (!UiComponentRegistry.isAllowedAttr(spec, attrName)) {
        diagnostics.add(
          UiDiagnostic(
            severity: UiDiagnosticSeverity.warning,
            message: '${spec.name} 忽略未知属性 $attrName',
            nodeKey: node.key,
            code: 'unknown_attr',
          ),
        );
        continue;
      }

      // 安全规则：禁止密码/凭据类输入
      if ((spec.name == 'Input' || spec.name == 'Textarea') &&
          (attrName == 'inputType' || attrName == 'type')) {
        final rawType = attrVal is UiLiteralValue
            ? attrVal.value?.toString().trim().toLowerCase()
            : null;
        if (rawType != null &&
            UiResourceLimits.forbiddenInputTypes.contains(rawType)) {
          diagnostics.add(
            UiDiagnostic(
              severity: UiDiagnosticSeverity.error,
              message: '已拦截敏感凭据输入类型：$rawType',
              nodeKey: node.key,
              code: 'forbidden_input_type',
            ),
          );
          nodeError = '此输入不支持密钥或口令收集';
          continue;
        }
      }

      // 安全规则：禁止 OpenUrl / Link 使用非 http(s) 协议
      if ((spec.name == 'Link' ||
              spec.name == 'Button' ||
              spec.name == 'Action') &&
          (attrName == 'url' || attrName == 'href')) {
        if (attrVal is UiLiteralValue && attrVal.value is String) {
          final uri = Uri.tryParse((attrVal.value as String).trim());
          if (uri != null &&
              uri.hasScheme &&
              !UiResourceLimits.allowedUrlSchemes.contains(
                uri.scheme.toLowerCase(),
              )) {
            diagnostics.add(
              UiDiagnostic(
                severity: UiDiagnosticSeverity.error,
                message: '已拦截不支持的链接协议：${uri.scheme}',
                nodeKey: node.key,
                code: 'disallowed_url_scheme',
              ),
            );
            nodeError = '不支持的链接协议';
            continue;
          }
        }
      }

      // 字符串属性长度上限
      if (attrVal is UiLiteralValue &&
          attrVal.value is String &&
          (attrVal.value as String).length > UiResourceLimits.maxStringLength) {
        diagnostics.add(
          UiDiagnostic(
            severity: UiDiagnosticSeverity.warning,
            message: '${spec.name}.$attrName 超出长度上限已截断',
            nodeKey: node.key,
            code: 'string_truncated',
          ),
        );
        cleanAttrs[attrName] = UiLiteralValue(
          (attrVal.value as String).substring(
            0,
            UiResourceLimits.maxStringLength,
          ),
        );
        continue;
      }

      // 表达式语法预检
      if (attrVal is UiExprValue) {
        final err = _expr.validateSyntax(attrVal.expr);
        if (err != null) {
          diagnostics.add(
            UiDiagnostic(
              severity: UiDiagnosticSeverity.error,
              message: '${spec.name}.$attrName 表达式错误：$err',
              nodeKey: node.key,
              code: 'invalid_expr',
            ),
          );
          nodeError ??= '部分内容暂未能渲染';
        }
      } else if (attrVal is UiTemplateValue) {
        for (final part in attrVal.parts) {
          if (part is UiTemplateExpr) {
            final err = _expr.validateSyntax(part.expr);
            if (err != null) {
              diagnostics.add(
                UiDiagnostic(
                  severity: UiDiagnosticSeverity.error,
                  message: '${spec.name}.$attrName 模板表达式错误：$err',
                  nodeKey: node.key,
                  code: 'invalid_expr',
                ),
              );
              nodeError ??= '部分内容暂未能渲染';
            }
          }
        }
      }

      cleanAttrs[attrName] = attrVal;
    }

    // Canvas 矢量图元数量保护
    var rawChildren = node.children;
    if (spec.name == 'Canvas' &&
        rawChildren.length > UiResourceLimits.maxCanvasPrimitives) {
      diagnostics.add(
        UiDiagnostic(
          severity: UiDiagnosticSeverity.warning,
          message: '画布图元超出上限，已截断至 ${UiResourceLimits.maxCanvasPrimitives} 个',
          nodeKey: node.key,
          code: 'canvas_primitive_limit',
        ),
      );
      rawChildren = rawChildren.sublist(
        0,
        UiResourceLimits.maxCanvasPrimitives,
      );
    }

    final validKids = <UiNode>[
      for (final kid in rawChildren)
        _validateNode(
          kid,
          doc: doc,
          diagnostics: diagnostics,
          depth: depth + 1,
          subCardDepth: nextSubCardDepth,
        ),
    ];

    if ((spec.name, cleanAttrs['test']) case ('If', UiExprValue(:final expr))) {
      _linkLegacyQuizReset(doc, expr, validKids);
    }

    return node.copyWith(
      type: spec.name,
      attrs: cleanAttrs,
      children: validKids,
      isInteractive: spec.isInteractive,
      nodeError: nodeError,
    );
  }

  // 旧版 set 只能修改一个字段。仅兼容同一答后分支中成对出现的显式清除和
  // 循环切题动作，且题号须关联答案数组；不按题目文案、变量名或界面 id 猜测。
  static void _linkLegacyQuizReset(
    UiDocument doc,
    String test,
    List<UiNode> children,
  ) {
    final actions = children.where(
      (n) =>
          n.nodeError == null &&
          (n.type == 'Button' || n.type == 'Action') &&
          (n.literalString('action') ?? n.literalString('kind')) == 'set',
    );
    final guard = test.replaceAll(_spaces, '');
    if (!guard.endsWith('!=-1')) return;
    final field = guard.substring(0, guard.length - '!=-1'.length);
    final choice = doc.stateByName(field);
    if (choice == null || choice.initial != -1) return;
    final canClear = actions.any(
      (n) =>
          n.literalString('target') == field &&
          n.literalNum('value') == choice.initial,
    );
    if (!canClear) return;

    for (final action in actions) {
      final index = action.literalString('target');
      if (index == null || index == field) continue;
      final state = doc.stateByName(index);
      final max = state?.max;
      if (state?.min != 0 || max == null || !max.isFinite) continue;
      final step = action.attr('value');
      if (step is! UiExprValue ||
          step.expr.replaceAll(_spaces, '') !=
              '($index+1)%${max.toInt() + 1}') {
        continue;
      }
      final indexed = doc.computeds.any((c) {
        final lookup = c.expr.replaceAll(_spaces, '');
        return lookup.startsWith('at([') && lookup.endsWith('],$index)');
      });
      if (indexed) {
        children[children.indexOf(action)] = action.copyWith(
          resetOnSet: choice,
        );
      }
    }
  }

  static final _spaces = RegExp(r'\s+');
}
