import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_expansion.dart';
import 'chat_controller.dart';
import 'conversation_groups.dart';
import 'qiaoyue_thread_rail.dart';

/// 侧栏会话分组折展原语：提供可点击的分组标题 [ConversationGroupHeader]
/// 与支持惰性 `SliverList` 的临界阻尼折展容器 [SliverCollapsible]。
///
/// 输入：分组数据 [ConversationGroup]、展开态 [expanded]、切换回调与子 Sliver 构建器。
/// 输出：遵循巧月动效规范（起手即动、末尾缓停、中途反向连续）的分组标题与可折叠列表段。
/// 副作用：[SliverCollapsible] 持有高度与透明度动画控制器并在释放时清理渲染层句柄。
class ConversationGroupHeader extends ConsumerWidget {
  const ConversationGroupHeader({
    required this.group,
    required this.expanded,
    required this.onToggle,
    this.isFirst = false,
    super.key,
  });

  final ConversationGroup group;
  final bool expanded;
  final VoidCallback onToggle;
  final bool isFirst;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final qy = context.qy;
    // 仅在折叠态订阅组内活跃状态，避免展开态时多余重建，同时不丢失运行中与当前会话感知。
    final hasRunning =
        !expanded &&
        ref.watch(
          chatControllerProvider.select(
            (state) =>
                group.items.any((item) => state.isConversationRunning(item.id)),
          ),
        );
    final hasSelected =
        !expanded &&
        !hasRunning &&
        ref.watch(
          activeConversationProvider.select(
            (active) =>
                group.items.any((item) => item.id == active.conversationId),
          ),
        );

    final statusSuffix = hasRunning
        ? '，有运行中会话'
        : hasSelected
        ? '，包含当前会话'
        : '';

    return Padding(
      padding: EdgeInsets.fromLTRB(10, isFirst ? 2 : 8, 10, 2),
      child: Semantics(
        button: true,
        expanded: expanded,
        excludeSemantics: true,
        label: '${group.label}，${group.items.length} 个会话$statusSuffix',
        child: Material(
          type: MaterialType.transparency,
          borderRadius: AppRadius.innerAll,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: ValueKey('conversation-group-header-${group.id}'),
            borderRadius: AppRadius.innerAll,
            onTap: onToggle,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 32),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        group.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          height: 18 / 12,
                          fontWeight: FontWeight.w600,
                          color: qy.ink2,
                        ),
                      ),
                    ),
                    if (hasRunning) ...[
                      const SizedBox(width: 6),
                      const ExcludeSemantics(child: QiaoyueLiveDiamondBadge()),
                    ] else if (hasSelected) ...[
                      const SizedBox(width: 6),
                      ExcludeSemantics(
                        child: Container(
                          key: ValueKey(
                            'conversation-group-selected-${group.id}',
                          ),
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(
                            color: qy.accent,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(width: 6),
                    Text(
                      '${group.items.length}',
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 16 / 11.5,
                        fontWeight: FontWeight.w500,
                        color: qy.ink2,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(width: 4),
                    ExcludeSemantics(
                      child: AppExpansionArrow(
                        expanded: expanded,
                        color: qy.ink2,
                        size: 14,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 支持惰性子 Sliver 的临界阻尼折展容器。
///
/// 展开与收起均通过 `animateTo` / `animateBack` 正向套用 [AppMotion.criticalCurve]，
/// 保证起手即动、末尾缓停且中途反向连续不跳变；完全收起后卸载子 Sliver 释放节点开销。
class SliverCollapsible extends StatefulWidget {
  const SliverCollapsible({
    required this.expanded,
    required this.sliverBuilder,
    this.duration = AppMotion.expansionOpen,
    this.fadeDuration = AppMotion.effects,
    super.key,
  });

  final bool expanded;
  final WidgetBuilder sliverBuilder;
  final Duration duration;
  final Duration fadeDuration;

  @override
  State<SliverCollapsible> createState() => _SliverCollapsibleState();
}

class _SliverCollapsibleState extends State<SliverCollapsible>
    with TickerProviderStateMixin {
  late final AnimationController _size = AnimationController(
    vsync: this,
    duration: widget.duration,
    reverseDuration: widget.duration,
    value: widget.expanded ? 1.0 : 0.0,
  );
  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: widget.fadeDuration,
    reverseDuration: widget.fadeDuration,
    value: widget.expanded ? 1.0 : 0.0,
  );
  late final Listenable _motion = Listenable.merge([_size, _fade]);
  late bool _mountedChild = widget.expanded;
  bool _reduced = false;

  @override
  void initState() {
    super.initState();
    _size.addStatusListener(_handleStatusChanged);
  }

  void _handleStatusChanged(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && !widget.expanded && mounted) {
      if (_mountedChild) {
        setState(() => _mountedChild = false);
      }
    }
  }

  void _jumpTo(bool expanded) {
    final target = expanded ? 1.0 : 0.0;
    _size.value = target;
    _fade.value = target;
  }

  void _animateTo(bool expanded) {
    if (expanded) {
      _size.animateTo(1.0, curve: AppMotion.criticalCurve);
      _fade.animateTo(1.0, curve: Curves.easeOut);
    } else {
      _size.animateBack(0.0, curve: AppMotion.criticalCurve);
      _fade.animateBack(0.0, curve: Curves.easeOut);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = AppMotion.reduce(context);
    if (_reduced) {
      _jumpTo(widget.expanded);
      _mountedChild = widget.expanded;
    }
  }

  @override
  void didUpdateWidget(covariant SliverCollapsible oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.duration != oldWidget.duration) {
      _size
        ..duration = widget.duration
        ..reverseDuration = widget.duration;
    }
    if (widget.fadeDuration != oldWidget.fadeDuration) {
      _fade
        ..duration = widget.fadeDuration
        ..reverseDuration = widget.fadeDuration;
    }
    if (widget.expanded) {
      _mountedChild = true;
    }
    if (widget.expanded == oldWidget.expanded) return;
    if (_reduced) {
      _jumpTo(widget.expanded);
      _mountedChild = widget.expanded;
    } else {
      _animateTo(widget.expanded);
    }
  }

  @override
  void dispose() {
    _size
      ..removeStatusListener(_handleStatusChanged)
      ..dispose();
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_mountedChild && !widget.expanded && _size.value <= 0.001) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }

    final childSliver = _mountedChild
        ? widget.sliverBuilder(context)
        : const SliverToBoxAdapter(child: SizedBox.shrink());

    return AnimatedBuilder(
      animation: _motion,
      child: childSliver,
      builder: (context, child) {
        final sizeFactor = _reduced
            ? (widget.expanded ? 1.0 : 0.0)
            : _size.value;
        final opacity = _reduced ? (widget.expanded ? 1.0 : 0.0) : _fade.value;
        return _SliverCollapsibleRenderObjectWidget(
          sizeFactor: sizeFactor,
          opacity: opacity,
          interactive: widget.expanded,
          sliver: child!,
        );
      },
    );
  }
}

class _SliverCollapsibleRenderObjectWidget
    extends SingleChildRenderObjectWidget {
  const _SliverCollapsibleRenderObjectWidget({
    required this.sizeFactor,
    required this.opacity,
    required this.interactive,
    required Widget sliver,
  }) : super(child: sliver);

  final double sizeFactor;
  final double opacity;
  final bool interactive;

  @override
  _RenderSliverCollapsible createRenderObject(BuildContext context) =>
      _RenderSliverCollapsible(sizeFactor, opacity, interactive);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderSliverCollapsible renderObject,
  ) {
    renderObject
      ..sizeFactor = sizeFactor
      ..opacity = opacity
      ..interactive = interactive;
  }
}

class _RenderSliverCollapsible extends RenderProxySliver {
  _RenderSliverCollapsible(this._sizeFactor, this._opacity, this._interactive);

  double _sizeFactor;
  double _opacity;
  bool _interactive;
  final LayerHandle<ClipRectLayer> _clipLayer = LayerHandle<ClipRectLayer>();
  final LayerHandle<OpacityLayer> _opacityLayer = LayerHandle<OpacityLayer>();

  // 长分组超出一屏时在起手收起瞬间锁存当前视口可见高度，避免动画前段在视口外空缩。
  double? _transitionBaseExtent;
  double _lastExpandedPaintExtent = 0;

  set sizeFactor(double value) {
    if (_sizeFactor == value) return;
    final wasSettledOpen = _sizeFactor >= 0.999;
    final wasSettledClosed = _sizeFactor <= 0.001;
    final isSettled = value >= 0.999 || value <= 0.001;
    _sizeFactor = value;
    if (isSettled) {
      _transitionBaseExtent = null;
    } else if (wasSettledOpen) {
      _transitionBaseExtent = _lastExpandedPaintExtent > 0
          ? _lastExpandedPaintExtent
          : null;
    } else if (wasSettledClosed) {
      _transitionBaseExtent = null;
    }
    markNeedsLayout();
  }

  set opacity(double value) {
    if (_opacity == value) return;
    final hadOpacityLayer = _opacity > 0.001 && _opacity < 0.999;
    final needsOpacityLayer = value > 0.001 && value < 0.999;
    _opacity = value;
    if (hadOpacityLayer != needsOpacityLayer) {
      markNeedsCompositingBitsUpdate();
    }
    markNeedsPaint();
  }

  set interactive(bool value) {
    if (_interactive == value) return;
    _interactive = value;
    markNeedsSemanticsUpdate();
  }

  @override
  bool get alwaysNeedsCompositing =>
      child != null && _opacity > 0.001 && _opacity < 0.999;

  @override
  void performLayout() {
    final sliver = child;
    if (sliver == null) {
      geometry = SliverGeometry.zero;
      return;
    }

    final constraints = this.constraints;
    if (_sizeFactor <= 0.001) {
      sliver.layout(constraints, parentUsesSize: true);
      geometry = SliverGeometry.zero;
      return;
    }

    sliver.layout(constraints, parentUsesSize: true);
    final cg = sliver.geometry!;

    if (_sizeFactor >= 0.999) {
      _lastExpandedPaintExtent = cg.paintExtent;
      geometry = cg;
      return;
    }

    final viewport = constraints.viewportMainAxisExtent;
    var baseExtent = cg.scrollExtent;
    if (viewport > 0 && baseExtent > viewport) {
      final locked = _transitionBaseExtent;
      baseExtent = locked != null
          ? math.min(baseExtent, math.max(locked, 120.0))
          : viewport;
    }

    final scaledExtent = baseExtent * _sizeFactor;
    final paintExtent = math.min(
      calculatePaintOffset(constraints, from: 0, to: scaledExtent),
      cg.paintExtent,
    );
    final cacheExtent = math.min(
      calculateCacheOffset(constraints, from: 0, to: scaledExtent),
      cg.cacheExtent,
    );
    geometry = SliverGeometry(
      scrollExtent: scaledExtent,
      paintExtent: paintExtent,
      layoutExtent: paintExtent,
      maxPaintExtent: scaledExtent,
      cacheExtent: cacheExtent,
      hasVisualOverflow: cg.hasVisualOverflow || scaledExtent < cg.scrollExtent,
    );
  }

  @override
  bool hitTestChildren(
    SliverHitTestResult result, {
    required double mainAxisPosition,
    required double crossAxisPosition,
  }) {
    if (!_interactive || _sizeFactor <= 0.001) return false;
    final geo = geometry;
    if (geo == null || mainAxisPosition > geo.paintExtent) return false;
    return super.hitTestChildren(
      result,
      mainAxisPosition: mainAxisPosition,
      crossAxisPosition: crossAxisPosition,
    );
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (!_interactive || _sizeFactor <= 0.001) return;
    super.visitChildrenForSemantics(visitor);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final sliver = child;
    final geo = geometry;
    if (sliver == null ||
        geo == null ||
        !geo.visible ||
        geo.paintExtent <= 0 ||
        _opacity <= 0.001) {
      _clipLayer.layer = null;
      _opacityLayer.layer = null;
      return;
    }

    if (_sizeFactor >= 0.999 && _opacity >= 0.999) {
      _clipLayer.layer = null;
      _opacityLayer.layer = null;
      context.paintChild(sliver, offset);
      return;
    }

    final clipRect = switch (constraints.axis) {
      Axis.vertical => Rect.fromLTWH(
        0,
        0,
        constraints.crossAxisExtent,
        geo.paintExtent,
      ),
      Axis.horizontal => Rect.fromLTWH(
        0,
        0,
        geo.paintExtent,
        constraints.crossAxisExtent,
      ),
    };
    final alpha = (_opacity.clamp(0.0, 1.0) * 255).round();

    _clipLayer.layer = context.pushClipRect(
      needsCompositing,
      offset,
      clipRect,
      (clipContext, clipOffset) {
        if (alpha >= 255) {
          _opacityLayer.layer = null;
          clipContext.paintChild(sliver, clipOffset);
        } else {
          _opacityLayer.layer = clipContext.pushOpacity(
            clipOffset,
            alpha,
            (opacityContext, opacityOffset) =>
                opacityContext.paintChild(sliver, opacityOffset),
            oldLayer: _opacityLayer.layer,
          );
        }
      },
      oldLayer: _clipLayer.layer,
    );
  }

  @override
  void dispose() {
    _clipLayer.layer = null;
    _opacityLayer.layer = null;
    super.dispose();
  }
}
