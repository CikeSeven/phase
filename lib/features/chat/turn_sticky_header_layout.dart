/// 巧月每回合顶部固定针脚行布局与阅读区编排协调作用域。
///
/// 输入：[ChatTranscriptChoreographyScope] 提供的顶部吸顶偏移、飞行珠子控制器、解除钉住版本号
/// 与钉住锚点注册回调；[TurnStickyHeaderLayout] 接收 [header]（抬头 + 针脚行）与 [body]（正文步骤）。
/// 输出：
/// - `RenderTurnStickyHeaderLayout` 在绘制与命中阶段按视口实时位置将 [header] 贴顶吸住，
///   吸顶期间绘制 `1dp line` 底边线，随整轮内容滚走而自然推出；
/// - 滚动全程零组件重建、零二次布局，并同步更新 `applyPaintTransform` 保证针脚 `GlobalKey` 坐标精确。
/// 副作用：监听宿主 `ScrollPosition` 与顶部偏移监听器的变化，仅吸顶偏移实际变化时标记重绘。
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'turn_bead_flight.dart';

/// 聊天阅读区向各助手回合提供的滚动窗口编排协调接口。
class ChatTranscriptChoreographyScope extends InheritedWidget {
  const ChatTranscriptChoreographyScope({
    required this.stickyTopInset,
    required this.beadController,
    required this.releasePinsEpoch,
    required this.onPinUpdated,
    required this.onPinCleared,
    required this.onRequestFollow,
    required super.child,
    super.key,
  });

  /// 顶栏 + 动态运行横幅的总高度（相对阅读区视口顶部），吸顶针脚行贴在此高度下方。
  final ValueListenable<double> stickyTopInset;

  /// 阅读区共享的飞行珠子叠加层控制器。
  final TurnBeadFlightController beadController;

  /// 用户滑回底部（≤ 6dp）或点按「回到底部」时递增，通知活跃回合解除全部钉住并恢复跟随。
  final ValueListenable<int> releasePinsEpoch;

  /// 通知阅读区当前活跃回合的钉住锚点与可选的 900ms 滚入可视区目标。
  final void Function({
    required String turnId,
    required int earliestPinIndex,
    required GlobalKey anchorRowKey,
    required GlobalKey? stickyHeaderKey,
    GlobalKey? revealRowKey,
  })
  onPinUpdated;

  /// 通知阅读区当前活跃回合已清空全部钉住行。
  final void Function(String turnId, {required bool resumeFollow}) onPinCleared;

  /// 窗口内容状态变更或折展期间请求阅读区保持贴底对齐。
  final VoidCallback onRequestFollow;

  static ChatTranscriptChoreographyScope? maybeOf(
    BuildContext context,
  ) => context
      .dependOnInheritedWidgetOfExactType<ChatTranscriptChoreographyScope>();

  @override
  bool updateShouldNotify(
    covariant ChatTranscriptChoreographyScope oldWidget,
  ) =>
      !identical(oldWidget.stickyTopInset, stickyTopInset) ||
      !identical(oldWidget.beadController, beadController) ||
      !identical(oldWidget.releasePinsEpoch, releasePinsEpoch);
}

/// 单回合顶部吸顶布局：将 [header] 固定在阅读区顶边，[body] 在其下方滚动并随本回合整体滚走。
class TurnStickyHeaderLayout extends MultiChildRenderObjectWidget {
  TurnStickyHeaderLayout({
    required Widget header,
    required Widget body,
    required this.stickyEnabled,
    required this.dividerColor,
    this.stickyTopInset,
    super.key,
  }) : super(children: [header, body]);

  final bool stickyEnabled;
  final Color dividerColor;
  final ValueListenable<double>? stickyTopInset;

  @override
  RenderTurnStickyHeaderLayout createRenderObject(BuildContext context) {
    final scrollable = Scrollable.maybeOf(context);
    final viewport = scrollable?.context.findRenderObject();
    return RenderTurnStickyHeaderLayout(
      stickyEnabled: stickyEnabled,
      dividerColor: dividerColor,
      scrollPosition: scrollable?.position,
      viewportBox: viewport is RenderBox ? viewport : null,
      stickyTopInset: stickyTopInset,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderTurnStickyHeaderLayout renderObject,
  ) {
    final scrollable = Scrollable.maybeOf(context);
    final viewport = scrollable?.context.findRenderObject();
    renderObject
      ..stickyEnabled = stickyEnabled
      ..dividerColor = dividerColor
      ..scrollPosition = scrollable?.position
      ..viewportBox = viewport is RenderBox ? viewport : null
      ..stickyTopInset = stickyTopInset;
  }
}

class _StickyChildParentData extends ContainerBoxParentData<RenderBox> {}

/// 在绘制与命中阶段完成吸顶偏移计算，避免滚动期间触发布局或重建。
class RenderTurnStickyHeaderLayout extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _StickyChildParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _StickyChildParentData> {
  RenderTurnStickyHeaderLayout({
    required this._stickyEnabled,
    required this._dividerColor,
    required this._scrollPosition,
    required this._viewportBox,
    required this._stickyTopInset,
  });

  bool _stickyEnabled;
  Color _dividerColor;
  ScrollPosition? _scrollPosition;
  RenderBox? _viewportBox;
  ValueListenable<double>? _stickyTopInset;

  double _headerHeight = 0;
  double _paintedStickyOffset = 0;

  /// 最近一帧实际绘制的吸顶偏移量（`> 1.0` 表示当前处于吸顶状态）。
  @visibleForTesting
  double get debugStickyOffset => _paintedStickyOffset;

  set stickyEnabled(bool value) {
    if (_stickyEnabled == value) return;
    _stickyEnabled = value;
    markNeedsPaint();
  }

  set dividerColor(Color value) {
    if (_dividerColor == value) return;
    _dividerColor = value;
    if (_paintedStickyOffset > 0.5) markNeedsPaint();
  }

  set scrollPosition(ScrollPosition? value) {
    if (identical(_scrollPosition, value)) return;
    if (attached) _scrollPosition?.removeListener(_onExternalChange);
    _scrollPosition = value;
    if (attached) _scrollPosition?.addListener(_onExternalChange);
    markNeedsPaint();
  }

  set viewportBox(RenderBox? value) {
    if (identical(_viewportBox, value)) return;
    _viewportBox = value;
    markNeedsPaint();
  }

  set stickyTopInset(ValueListenable<double>? value) {
    if (identical(_stickyTopInset, value)) return;
    if (attached) _stickyTopInset?.removeListener(_onExternalChange);
    _stickyTopInset = value;
    if (attached) _stickyTopInset?.addListener(_onExternalChange);
    markNeedsPaint();
  }

  void _onExternalChange() {
    if (!attached || !_stickyEnabled || !hasSize) return;
    final next = _computeStickyOffset();
    if ((next - _paintedStickyOffset).abs() > 0.25 ||
        (next > 0 && _paintedStickyOffset == 0) ||
        (next == 0 && _paintedStickyOffset > 0)) {
      markNeedsPaint();
    }
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _scrollPosition?.addListener(_onExternalChange);
    _stickyTopInset?.addListener(_onExternalChange);
  }

  @override
  void detach() {
    _scrollPosition?.removeListener(_onExternalChange);
    _stickyTopInset?.removeListener(_onExternalChange);
    super.detach();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _StickyChildParentData) {
      child.parentData = _StickyChildParentData();
    }
  }

  @override
  void performLayout() {
    final header = firstChild;
    final body = header == null ? null : childAfter(header);
    if (header == null || body == null) {
      size = constraints.smallest;
      _headerHeight = 0;
      _paintedStickyOffset = 0;
      return;
    }

    final childConstraints = BoxConstraints(
      minWidth: constraints.minWidth,
      maxWidth: constraints.maxWidth,
    );
    header.layout(childConstraints, parentUsesSize: true);
    body.layout(childConstraints, parentUsesSize: true);

    _headerHeight = header.size.height;
    (header.parentData! as _StickyChildParentData).offset = Offset.zero;
    (body.parentData! as _StickyChildParentData).offset = Offset(
      0,
      _headerHeight,
    );

    final width = constraints.constrainWidth(
      math.max(header.size.width, body.size.width),
    );
    final height = constraints.constrainHeight(
      _headerHeight + body.size.height,
    );
    size = Size(width, height);
  }

  double _computeStickyOffset() {
    if (!_stickyEnabled || !attached || !hasSize) return 0.0;
    final header = firstChild;
    final body = header == null ? null : childAfter(header);
    if (header == null || body == null) return 0.0;
    final viewport = _viewportBox;
    if (viewport == null || !viewport.attached || !viewport.hasSize) {
      return 0.0;
    }
    try {
      final transform = getTransformTo(viewport);
      final topInViewport = MatrixUtils.transformPoint(
        transform,
        Offset.zero,
      ).dy;
      if (!topInViewport.isFinite) return 0.0;
      final stickTop = _stickyTopInset?.value ?? 0.0;
      final maxStick = math.max(0.0, body.size.height);
      return (stickTop - topInViewport).clamp(0.0, maxStick);
    } catch (_) {
      return 0.0;
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final header = firstChild;
    final body = header == null ? null : childAfter(header);
    if (header == null || body == null) return;

    final stickyOffset = _computeStickyOffset();
    _paintedStickyOffset = stickyOffset;
    (header.parentData! as _StickyChildParentData).offset = Offset(
      0,
      stickyOffset,
    );
    (body.parentData! as _StickyChildParentData).offset = Offset(
      0,
      _headerHeight,
    );

    // 先画正文，再在顶层画吸顶抬头与针脚行，保证滚过的步骤内容被实色背景自然遮挡。
    context.paintChild(body, offset + Offset(0, _headerHeight));
    context.paintChild(header, offset + Offset(0, stickyOffset));

    if (stickyOffset > 1.0 && _headerHeight > 0) {
      final alphaFactor = ((stickyOffset - 1.0) / 4.0).clamp(0.0, 1.0);
      final lineY = offset.dy + stickyOffset + _headerHeight - 0.5;
      final paint = Paint()
        ..color = _dividerColor.withValues(alpha: _dividerColor.a * alphaFactor)
        ..strokeWidth = 1.0;
      context.canvas.drawLine(
        Offset(offset.dx, lineY),
        Offset(offset.dx + size.width, lineY),
        paint,
      );
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final header = firstChild;
    final body = header == null ? null : childAfter(header);
    if (header == null || body == null) return false;

    final headerOffset = Offset(0, _paintedStickyOffset);
    final hitHeader = result.addWithPaintOffset(
      offset: headerOffset,
      position: position,
      hitTest: (result, transformed) =>
          header.hitTest(result, position: transformed),
    );
    if (hitHeader) return true;

    final bodyOffset = Offset(0, _headerHeight);
    return result.addWithPaintOffset(
      offset: bodyOffset,
      position: position,
      hitTest: (result, transformed) =>
          body.hitTest(result, position: transformed),
    );
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    final data = child.parentData! as _StickyChildParentData;
    transform.translateByDouble(data.offset.dx, data.offset.dy, 0, 1);
  }

  @override
  double computeMinIntrinsicWidth(double height) {
    final header = firstChild;
    final body = header == null ? null : childAfter(header);
    if (header == null || body == null) return 0;
    return math.max(
      header.getMinIntrinsicWidth(height),
      body.getMinIntrinsicWidth(height),
    );
  }

  @override
  double computeMaxIntrinsicWidth(double height) {
    final header = firstChild;
    final body = header == null ? null : childAfter(header);
    if (header == null || body == null) return 0;
    return math.max(
      header.getMaxIntrinsicWidth(height),
      body.getMaxIntrinsicWidth(height),
    );
  }

  @override
  double computeMinIntrinsicHeight(double width) {
    final header = firstChild;
    final body = header == null ? null : childAfter(header);
    if (header == null || body == null) return 0;
    return header.getMinIntrinsicHeight(width) +
        body.getMinIntrinsicHeight(width);
  }

  @override
  double computeMaxIntrinsicHeight(double width) {
    final header = firstChild;
    final body = header == null ? null : childAfter(header);
    if (header == null || body == null) return 0;
    return header.getMaxIntrinsicHeight(width) +
        body.getMaxIntrinsicHeight(width);
  }
}
