import 'package:flutter/material.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/icons/icons.dart';
import '../../../data/models/attachment.dart';
import '../engine/ui_component_registry.dart';
import '../engine/ui_expression_engine.dart';
import '../engine/ui_limits.dart';
import '../models/ui_document.dart';
import '../models/ui_node.dart';
import '../state/ui_block_controller.dart';
import 'ui_canvas_widget.dart';
import 'ui_chart_widgets.dart';
import 'ui_composite_widgets.dart';
import 'ui_content_widgets.dart';
import 'ui_input_widgets.dart';
import 'ui_layout_widgets.dart';
import 'ui_table_widget.dart';

/// 递归 AST 节点渲染调度器。
///
/// 职责边界：
/// - 输入：单个 [UiNode]、[UiBlockController]、附件表、动作回调、流式态与作用域
/// - 输出：原生巧月 Widget；单节点求值或校验错误自动隔离为赭色局部提示框，不拖垮整卡
/// - 副作用：流式阶段对未闭合/交互节点展示同高骨架并按 180ms 交叉淡入、420ms 轻抬编入
class UiNodeRenderer extends StatelessWidget {
  const UiNodeRenderer({
    required this.node,
    required this.controller,
    required this.actions,
    this.attachments = const {},
    this.isStreaming = false,
    this.readOnly = false,
    this.cardDepth = 0,
    this.extraScope = const {},
    this.animateWeave = false,
    super.key,
  });

  final UiNode node;
  final UiBlockController controller;
  final UiActionCallbacks actions;
  final Map<String, Attachment> attachments;
  final bool isStreaming;
  final bool readOnly;
  final int cardDepth;
  final Map<String, Object?> extraScope;
  final bool animateWeave;

  @override
  Widget build(BuildContext context) {
    final showSkeleton =
        isStreaming &&
        (!node.isClosed || node.isInteractive) &&
        !_isContainer(node.type);

    Widget content;
    if (showSkeleton) {
      content = _UiNodeSkeleton(
        key: ValueKey('skel_${node.key}'),
        height: UiComponentRegistry.estimatedHeight(node.type),
      );
    } else {
      content = _buildSafeNode(context);
    }

    if (isStreaming && !_isContainer(node.type)) {
      final reduced = AppMotion.reduce(context);
      content = AnimatedSwitcher(
        duration: reduced ? Duration.zero : AppMotion.uiSkeletonCrossfade,
        switchInCurve: Curves.easeOut,
        switchOutCurve: Curves.easeIn,
        child: KeyedSubtree(
          key: ValueKey('${node.key}_${showSkeleton ? 's' : 'r'}'),
          child: content,
        ),
      );
    }

    if (animateWeave) {
      return _UiNodeWeaveIn(key: ValueKey('weave_${node.key}'), child: content);
    }
    return content;
  }

  Widget _buildSafeNode(BuildContext context) {
    if (node.nodeError != null) {
      return UiSubtreeErrorBox(
        message: UiSubtreeErrorBox.sanitize(node.nodeError!),
      );
    }
    return uiGuardBuild(
      context,
      () => _dispatch(context),
      controller: controller,
      node: node,
    );
  }

  /// 展开同级 `<If>...</If><Else>...</Else>` 配对，避免容器出现空白间隔。
  static List<UiNode> expandChildren(
    List<UiNode> nodes,
    UiBlockController controller, {
    Map<String, Object?> extraScope = const {},
  }) {
    final out = <UiNode>[];
    for (var i = 0; i < nodes.length; i++) {
      final n = nodes[i];
      if (!isNodeVisible(n, controller, extraScope: extraScope)) {
        // If 自身被 visible=false 隐藏时跳过紧随其后的 Else
        if (n.type == 'If' &&
            i + 1 < nodes.length &&
            nodes[i + 1].type == 'Else') {
          i++;
        }
        continue;
      }
      if (n.type == 'If') {
        bool ok;
        try {
          ok = controller.evalBool(
            n.attr('test') ?? n.attr('when') ?? n.attr('condition'),
            extra: extraScope,
          );
        } on UiExprException {
          ok = false;
        } on Object {
          ok = false;
        }
        final nestedThen = <UiNode>[];
        UiNode? nestedElse;
        for (final c in n.children) {
          if (c.type == 'Else') {
            nestedElse = c;
          } else {
            nestedThen.add(c);
          }
        }
        UiNode? siblingElse;
        if (i + 1 < nodes.length && nodes[i + 1].type == 'Else') {
          siblingElse = nodes[++i];
        }
        final branch = ok
            ? nestedThen
            : (nestedElse?.children ??
                  siblingElse?.children ??
                  const <UiNode>[]);
        out.addAll(expandChildren(branch, controller, extraScope: extraScope));
      } else if (n.type == 'Else') {
        continue;
      } else {
        out.add(n);
      }
    }
    return out;
  }

  /// 求值节点公共 `visible` 属性；未声明时默认可见，求值出错时保持可见交由节点边界处理。
  static bool isNodeVisible(
    UiNode node,
    UiBlockController controller, {
    Map<String, Object?> extraScope = const {},
  }) {
    final attr = node.attr('visible');
    if (attr == null) return true;
    try {
      return controller.evalBool(attr, fallback: true, extra: extraScope);
    } on UiExprException {
      return true;
    } on Object {
      return true;
    }
  }

  Widget _dispatch(BuildContext context) {
    if (!isNodeVisible(node, controller, extraScope: extraScope)) {
      return const SizedBox.shrink();
    }
    switch (node.type) {
      case 'If':
        final ok = controller.evalBool(
          node.attr('test') ?? node.attr('when') ?? node.attr('condition'),
          extra: extraScope,
        );
        final branchChildren = <UiNode>[];
        UiNode? elseNode;
        for (final c in node.children) {
          if (c.type == 'Else') {
            elseNode = c;
          } else {
            branchChildren.add(c);
          }
        }
        final active = ok
            ? branchChildren
            : (elseNode?.children ?? const <UiNode>[]);
        if (active.isEmpty) return const SizedBox.shrink();
        if (active.length == 1) return _childWidget(active.first);
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < active.length; i++) ...[
              if (i > 0) const SizedBox(height: 10),
              _childWidget(active[i]),
            ],
          ],
        );

      case 'Else':
        return const SizedBox.shrink();

      case 'ForEach':
        final raw = controller.evalAttr(node.attr('items'), extra: extraScope);
        if (raw is! List || raw.isEmpty) return const SizedBox.shrink();
        final itemVar = node.literalString('as') ?? 'item';
        final idxVar = node.literalString('indexAs') ?? 'index';
        final gap = (node.literalNum('gap') ?? 8).clamp(0.0, 32.0);
        final truncated = raw.length > UiResourceLimits.maxCollectionItems;
        final count = truncated
            ? UiResourceLimits.maxCollectionItems
            : raw.length;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < count; i++) ...[
              if (i > 0) SizedBox(height: gap),
              for (var c = 0; c < node.children.length; c++) ...[
                if (c > 0) SizedBox(height: gap),
                _childWidget(
                  node.children[c],
                  extraOverride: {...extraScope, itemVar: raw[i], idxVar: i},
                ),
              ],
            ],
            if (truncated) ...[
              const SizedBox(height: 6),
              Text(
                '仅展示前 $count 项（共 ${raw.length} 项）',
                style: QiaoyueTypography.mono(
                  fontSize: 11,
                  height: 16,
                  color: context.qy.ink2,
                ),
              ),
            ],
          ],
        );

      case 'Row' ||
          'Column' ||
          'Wrap' ||
          'Grid' ||
          'Card' ||
          'Divider' ||
          'Spacer' ||
          'AspectRatio':
        return UiLayoutNodeWidget(
          node: node,
          controller: controller,
          cardDepth: cardDepth,
          extraScope: extraScope,
          buildChild: (c, {cardDepthOverride = -1}) => _childWidget(
            c,
            cardDepthOverride: cardDepthOverride >= 0
                ? cardDepthOverride
                : cardDepth,
          ),
        );

      case 'Text' ||
          'Stat' ||
          'Markdown' ||
          'Math' ||
          'Code' ||
          'Badge' ||
          'Icon' ||
          'ColorPreview' ||
          'Progress' ||
          'Sparkline' ||
          'KeyValue' ||
          'Link' ||
          'Image' ||
          'Gallery':
        return UiContentNodeWidget(
          node: node,
          controller: controller,
          attachments: attachments,
          extraScope: extraScope,
        );

      case 'Slider' ||
          'Button' ||
          'Action' ||
          'Segmented' ||
          'Choice' ||
          'Chips' ||
          'Select' ||
          'Input' ||
          'Textarea' ||
          'Checkbox' ||
          'Switch' ||
          'RadioGroup':
        return UiInputNodeWidget(
          node: node,
          controller: controller,
          actions: actions,
          readOnly: readOnly,
          extraScope: extraScope,
        );

      case 'DataTable' || 'Table':
        return UiDataTableWidget(
          node: node,
          controller: controller,
          extraScope: extraScope,
        );

      case 'BarChart':
        return UiBarChartWidget(
          node: node,
          controller: controller,
          extraScope: extraScope,
        );

      case 'LineChart':
        return UiLineChartWidget(
          node: node,
          controller: controller,
          extraScope: extraScope,
        );

      case 'PieChart':
        return UiPieChartWidget(
          node: node,
          controller: controller,
          extraScope: extraScope,
        );

      case 'Heatmap':
        return UiHeatmapWidget(
          node: node,
          controller: controller,
          extraScope: extraScope,
        );

      case 'Canvas':
        return UiCanvasWidget(
          node: node,
          controller: controller,
          extraScope: extraScope,
        );

      case 'Accordion' ||
          'Collapsible' ||
          'Tabs' ||
          'Carousel' ||
          'DatePicker' ||
          'DateRangePicker' ||
          'Tooltip' ||
          'Popover':
        return UiCompositeNodeWidget(
          node: node,
          controller: controller,
          readOnly: readOnly,
          extraScope: extraScope,
          buildChild: (c, {cardDepthOverride = -1}) => _childWidget(
            c,
            cardDepthOverride: cardDepthOverride >= 0
                ? cardDepthOverride
                : cardDepth,
          ),
        );

      case 'Tab':
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < node.children.length; i++) ...[
              if (i > 0) const SizedBox(height: 10),
              _childWidget(node.children[i]),
            ],
          ],
        );

      default:
        return const UiSubtreeErrorBox(message: '不支持的组件');
    }
  }

  Widget _childWidget(
    UiNode child, {
    int? cardDepthOverride,
    Map<String, Object?>? extraOverride,
  }) => UiNodeRenderer(
    key: ValueKey(child.key),
    node: child,
    controller: controller,
    actions: actions,
    attachments: attachments,
    isStreaming: isStreaming,
    readOnly: readOnly,
    cardDepth: cardDepthOverride ?? cardDepth,
    extraScope: extraOverride ?? extraScope,
  );

  static bool _isContainer(String type) => const {
    'Row',
    'Column',
    'Wrap',
    'Grid',
    'Card',
    'If',
    'Else',
    'ForEach',
    'Tabs',
    'Tab',
    'Accordion',
    'Collapsible',
    'AspectRatio',
  }.contains(type);
}

/// 节点编入动效：420ms 回弹弹簧自下 6dp 轻抬 + 200ms 缓出淡入（规范 04）。
class _UiNodeWeaveIn extends StatefulWidget {
  const _UiNodeWeaveIn({required this.child, super.key});
  final Widget child;

  @override
  State<_UiNodeWeaveIn> createState() => _UiNodeWeaveInState();
}

class _UiNodeWeaveInState extends State<_UiNodeWeaveIn>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: AppMotion.uiNodeWeave,
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (AppMotion.reduce(context)) {
      _ctrl.value = 1;
      _started = true;
    } else if (!_started) {
      _started = true;
      _ctrl.forward();
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (AppMotion.reduce(context)) return widget.child;
    return AnimatedBuilder(
      animation: _ctrl,
      child: widget.child,
      builder: (context, child) {
        final raw = _ctrl.value;
        final opacity = Curves.easeOut.transform(
          (raw / (200 / 420)).clamp(0.0, 1.0),
        );
        final lift = 6.0 * (1 - AppMotion.bounceCurve.transform(raw));
        return Opacity(
          opacity: opacity,
          child: Transform.translate(offset: Offset(0, lift), child: child),
        );
      },
    );
  }
}

/// 流式未闭合节点的同高骨架占位条，避免骨架替换实体控件时高度跳动。
class _UiNodeSkeleton extends StatelessWidget {
  const _UiNodeSkeleton({required this.height, super.key});
  final double height;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      height: height,
      decoration: BoxDecoration(
        color: qy.track,
        borderRadius: AppRadius.innerAll,
      ),
    );
  }
}

/// 子组件渲染隔离边界：捕获求值期 [UiExprException] 及意外异常，降级为脱敏局部提示，
/// 并将原始原因写入运行期诊断（供「查看描述 -> 诊断」检视）。
Widget uiGuardBuild(
  BuildContext context,
  Widget Function() builder, {
  UiBlockController? controller,
  UiNode? node,
}) {
  try {
    final widget = builder();
    if (controller != null && node != null && widget is! UiSubtreeErrorBox) {
      controller.clearNodeRuntimeDiagnostic(node.key);
    }
    return widget;
  } on UiExprException catch (e) {
    if (controller != null && node != null) {
      controller.recordRuntimeDiagnostic(
        UiDiagnostic(
          severity: UiDiagnosticSeverity.error,
          message: '${node.type} 求值失败：${e.message}',
          nodeKey: node.key,
          code: 'runtime_expr_error',
        ),
      );
    }
    return const UiSubtreeErrorBox();
  } on Object catch (e) {
    if (controller != null && node != null) {
      controller.recordRuntimeDiagnostic(
        UiDiagnostic(
          severity: UiDiagnosticSeverity.error,
          message: '${node.type} 渲染失败：$e',
          nodeKey: node.key,
          code: 'runtime_render_error',
        ),
      );
    }
    return const UiSubtreeErrorBox();
  }
}

class UiSubtreeErrorBox extends StatelessWidget {
  const UiSubtreeErrorBox({this.message = '部分内容暂未能渲染', super.key});
  final String message;

  /// 对向用户展示的错误文案脱敏，屏蔽内部标签名与词法/语法细节（诊断页仍保留原文）。
  static String sanitize(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '部分内容暂未能渲染';
    if (trimmed.startsWith('不支持的组件') || trimmed.startsWith('未知组件')) {
      return '不支持的组件';
    }
    if (trimmed.contains('不支持密钥') ||
        trimmed.contains('不支持的链接协议') ||
        trimmed.contains('嵌套超出上限')) {
      return trimmed;
    }
    return '部分内容暂未能渲染';
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: qy.errBg,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.errBorder),
      ),
      child: Row(
        children: [
          QiaoyueIcon(QiaoyueIcons.warning, size: 14, color: qy.err),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              message,
              style: TextStyle(fontSize: 12, height: 17 / 12, color: qy.err),
            ),
          ),
        ],
      ),
    );
  }
}
