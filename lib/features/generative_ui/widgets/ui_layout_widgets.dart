import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../models/ui_node.dart';
import '../state/ui_block_controller.dart';

/// 容器级响应断点（规范 01：按宿主容器宽度而非屏幕宽度判定）。
enum UiBreakpoint { compact, regular, expanded }

class UiLayoutMetrics {
  const UiLayoutMetrics({
    required this.width,
    required this.textScale,
    required this.breakpoint,
  });

  final double width;
  final double textScale;
  final UiBreakpoint breakpoint;

  factory UiLayoutMetrics.of(BuildContext context, double maxWidth) {
    final w = maxWidth.isFinite ? maxWidth : MediaQuery.sizeOf(context).width;
    final scale = math.max(
      1.0,
      MediaQuery.textScalerOf(context).scale(14) / 14,
    );
    final bp = w < 360
        ? UiBreakpoint.compact
        : (w < 600 ? UiBreakpoint.regular : UiBreakpoint.expanded);
    return UiLayoutMetrics(width: w, textScale: scale, breakpoint: bp);
  }

  /// 计算 Grid 自适应列数：`clamp(1..maxCols, floor((inner + gap) / (minItem * textScale + gap)))`。
  int gridColumns({
    required double minItemWidth,
    required double gap,
    int? explicitCols,
    int maxCols = 4,
  }) {
    final autoCols = ((width + gap) / (minItemWidth * textScale + gap))
        .floor()
        .clamp(1, maxCols);
    if (explicitCols != null && explicitCols > 0) {
      return math.min(explicitCols, autoCols).clamp(1, maxCols);
    }
    return autoCols;
  }

  /// 成对并行区（`pair="true"`）在不足 expanded 或字号 ≥ 1.5x 时自动转为纵排。
  bool get shouldStackPair =>
      breakpoint != UiBreakpoint.expanded || textScale >= 1.5;
}

typedef UiNodeChildBuilder = Widget Function(
  UiNode child, {
  int cardDepthOverride,
});

/// 渲染布局容器原语：`Row` / `Column` / `Wrap` / `Grid` / `Card` / `Divider` / `Spacer` / `AspectRatio`。
class UiLayoutNodeWidget extends StatelessWidget {
  const UiLayoutNodeWidget({
    required this.node,
    required this.controller,
    required this.buildChild,
    this.cardDepth = 0,
    this.extraScope = const {},
    super.key,
  });

  final UiNode node;
  final UiBlockController controller;
  final UiNodeChildBuilder buildChild;
  final int cardDepth;
  final Map<String, Object?> extraScope;

  static double _resolveGap(double? raw, {double fallback = 10}) {
    if (raw == null) return fallback;
    if (raw >= 1 && raw <= 4) return raw * 4.0;
    return raw.clamp(0.0, 40.0);
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final gap = _resolveGap(node.literalNum('gap'));
    final visibleChildren = _expandVisible(node.children);

    switch (node.type) {
      case 'Column':
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: _crossAxis(node.literalString('align')),
          children: _withVerticalGap(visibleChildren, gap),
        );

      case 'Row':
        final isPair = node.literalBool('pair');
        final wrap = node.literalBool('wrap');
        final justify = _mainAxis(node.literalString('justify'));
        final cross = _crossAxis(
          node.literalString('align'),
          fallback: CrossAxisAlignment.center,
        );
        return LayoutBuilder(
          builder: (context, constraints) {
            final metrics = UiLayoutMetrics.of(context, constraints.maxWidth);
            if (isPair && metrics.shouldStackPair) {
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: _withVerticalGap(visibleChildren, gap),
              );
            }
            if (wrap) {
              return Wrap(
                spacing: gap,
                runSpacing: gap,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [for (final c in visibleChildren) buildChild(c)],
              );
            }
            final hasFlex = visibleChildren.any(
              (c) =>
                  c.literalNum('flex') != null ||
                  c.type == 'Spacer' ||
                  isPair ||
                  c.type == 'Stat' ||
                  c.type == 'Input' ||
                  c.type == 'Select' ||
                  c.type == 'Column' ||
                  c.type == 'Card',
            );
            return Row(
              mainAxisAlignment: justify,
              crossAxisAlignment: cross,
              children: [
                for (var i = 0; i < visibleChildren.length; i++) ...[
                  if (i > 0) SizedBox(width: gap),
                  if (visibleChildren[i].type == 'Spacer')
                    const Spacer()
                  else if (hasFlex &&
                      _shouldExpandInRow(visibleChildren[i], isPair))
                    Expanded(
                      flex:
                          (visibleChildren[i].literalNum('flex')?.round() ?? 1)
                              .clamp(1, 12),
                      child: buildChild(visibleChildren[i]),
                    )
                  else
                    Flexible(
                      fit: FlexFit.loose,
                      child: buildChild(visibleChildren[i]),
                    ),
                ],
              ],
            );
          },
        );

      case 'Wrap':
        final runGap = _resolveGap(node.literalNum('runGap'), fallback: gap);
        return Wrap(
          spacing: gap,
          runSpacing: runGap,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [for (final c in visibleChildren) buildChild(c)],
        );

      case 'Grid':
        final minItem =
            (node.literalNum('minItem') ?? node.literalNum('minWidth') ?? 130)
                .clamp(72.0, 360.0);
        final explicitCols =
            (node.literalNum('cols') ?? node.literalNum('columns'))?.round();
        return LayoutBuilder(
          builder: (context, constraints) {
            final metrics = UiLayoutMetrics.of(context, constraints.maxWidth);
            final cols = metrics.gridColumns(
              minItemWidth: minItem,
              gap: gap,
              explicitCols: explicitCols,
            );
            final children = visibleChildren;
            final rowCount = (children.length / cols).ceil();
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var r = 0; r < rowCount; r++) ...[
                  if (r > 0) SizedBox(height: gap),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (var c = 0; c < cols; c++) ...[
                        if (c > 0) SizedBox(width: gap),
                        Expanded(
                          child: r * cols + c < children.length
                              ? buildChild(children[r * cols + c])
                              : const SizedBox.shrink(),
                        ),
                      ],
                    ],
                  ),
                ],
              ],
            );
          },
        );

      case 'Card':
        // 规范 01：卡片最多嵌套一层；超层自动平铺为虚线分组，不堆套娃边框
        final subTitle = controller.evalString(
          node.attr('title'),
          extra: extraScope,
        );
        final inner = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (subTitle.isNotEmpty) ...[
              Text(
                subTitle,
                style: TextStyle(
                  fontSize: 13,
                  height: 18 / 13,
                  fontWeight: FontWeight.w600,
                  color: qy.ink2,
                ),
              ),
              const SizedBox(height: 8),
            ],
            ..._withVerticalGap(
              visibleChildren,
              gap,
              cardDepthOverride: cardDepth + 1,
            ),
          ],
        );
        if (cardDepth >= 1) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: inner,
          );
        }
        return Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: qy.bg,
            borderRadius: AppRadius.controlAll,
            border: Border.all(color: qy.line),
          ),
          child: inner,
        );

      case 'Divider':
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: const QiaoyueDashedDivider(),
        );

      case 'Spacer':
        final size = (node.literalNum('size') ?? 8).clamp(2.0, 48.0);
        return SizedBox(width: size, height: size);

      case 'AspectRatio':
        final ratio = (node.literalNum('ratio') ?? 16 / 9).clamp(0.3, 4.0);
        final child = visibleChildren.isEmpty
            ? const SizedBox.shrink()
            : buildChild(visibleChildren.first);
        return AspectRatio(aspectRatio: ratio, child: child);

      default:
        return const SizedBox.shrink();
    }
  }

  List<UiNode> _expandVisible(List<UiNode> nodes) {
    final out = <UiNode>[];
    for (var i = 0; i < nodes.length; i++) {
      final n = nodes[i];
      if (n.type == 'If') {
        final ok = controller.evalBool(
          n.attr('test') ?? n.attr('when') ?? n.attr('condition'),
          extra: extraScope,
        );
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
        out.addAll(_expandVisible(branch));
      } else if (n.type == 'Else') {
        continue;
      } else {
        out.add(n);
      }
    }
    return out;
  }

  List<Widget> _withVerticalGap(
    List<UiNode> children,
    double gap, {
    int? cardDepthOverride,
  }) => [
    for (var i = 0; i < children.length; i++) ...[
      if (i > 0) SizedBox(height: gap),
      buildChild(
        children[i],
        cardDepthOverride: cardDepthOverride ?? cardDepth,
      ),
    ],
  ];

  static bool _shouldExpandInRow(UiNode child, bool isPair) {
    if (child.literalNum('flex') != null) return true;
    if (isPair) return true;
    return switch (child.type) {
      'Stat' ||
      'Input' ||
      'Textarea' ||
      'Select' ||
      'Column' ||
      'Card' ||
      'Progress' ||
      'Slider' => true,
      _ => false,
    };
  }

  static CrossAxisAlignment _crossAxis(
    String? raw, {
    CrossAxisAlignment fallback = CrossAxisAlignment.stretch,
  }) => switch (raw?.trim().toLowerCase()) {
    'start' || 'left' || 'top' => CrossAxisAlignment.start,
    'center' || 'middle' => CrossAxisAlignment.center,
    'end' || 'right' || 'bottom' => CrossAxisAlignment.end,
    'stretch' => CrossAxisAlignment.stretch,
    _ => fallback,
  };

  static MainAxisAlignment _mainAxis(String? raw) =>
      switch (raw?.trim().toLowerCase()) {
        'center' => MainAxisAlignment.center,
        'end' || 'right' => MainAxisAlignment.end,
        'between' || 'space-between' => MainAxisAlignment.spaceBetween,
        'around' || 'space-around' => MainAxisAlignment.spaceAround,
        'evenly' => MainAxisAlignment.spaceEvenly,
        _ => MainAxisAlignment.start,
      };
}
