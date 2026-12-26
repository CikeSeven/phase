/// 工具卡片内层可滚动内容区的视口配置与通用限高滚动容器。
///
/// 输入：由 [ToolCard] 按当前编排状态（独立 / 窗口预览 / 窗口钉住 / 窗口收起与退场）
/// 下发的 [ToolPanelViewportData]。
/// 输出：通过 [ToolPanelViewportScope] 向所有内置与 MCP 工具面板透传限高、滚动开关与
/// 高度过渡开关，并由 [ToolPanelScrollBox] 仅约束面板内部可滚动正文区域，保证卡片外框、
/// 顶栏、底边与操作栏在滚动窗口内永不被外层 108dp 截断。
/// 副作用：无；未挂载作用域（独立面板或确认底板）时自动回落至 [ToolPanelViewportData.standalone]。
library;

import 'package:flutter/widgets.dart';

import '../../core/widgets/nested_scroll_handoff.dart';
import '../chat/choreography_primitives.dart';

/// 工具面板内层滚动视口配置。
@immutable
class ToolPanelViewportData {
  const ToolPanelViewportData({
    this.maxHeightOverride,
    this.previewMode = false,
    this.scrollable = true,
    this.animateMaxHeight = false,
    this.useOverrideDirectly = false,
  });

  /// 独立卡片或确认底板默认配置：沿用各面板自身限高、允许滚动、无补间开销。
  static const standalone = ToolPanelViewportData();

  /// 滚动窗口内覆盖的内容区限高（`windowPreview` 为 `108dp`，`windowPinned` 为 `420dp`）；
  /// 为 null 时沿用面板自身声明的 `defaultMaxHeight`。
  final double? maxHeightOverride;

  /// 是否处于滚动窗口紧凑预览态（`windowPreview` / `windowCollapsed` / `windowClosing`）。
  final bool previewMode;

  /// 是否允许内层滚动区接收垂直滑动；窗口单行收起位与退场动画期间为 false。
  final bool scrollable;

  /// 是否在限高变更时使用 [AnimatedMaxHeightBox] 平滑过渡（`108dp ↔ 420dp`）。
  final bool animateMaxHeight;

  /// 为 true 时直接采用 [maxHeightOverride] 替代面板自带限高（用于底板沉浸阅读，按实际视口计算）。
  final bool useOverrideDirectly;

  double resolveMaxHeight({
    required double defaultMaxHeight,
    double? previewMaxHeight,
    double? pinnedMaxHeight,
  }) {
    final override = maxHeightOverride;
    if (override == null) return defaultMaxHeight;
    if (previewMode) return previewMaxHeight ?? override;
    if (useOverrideDirectly) return override;
    return pinnedMaxHeight ?? override;
  }

  @override
  bool operator ==(Object other) =>
      other is ToolPanelViewportData &&
      other.maxHeightOverride == maxHeightOverride &&
      other.previewMode == previewMode &&
      other.scrollable == scrollable &&
      other.animateMaxHeight == animateMaxHeight &&
      other.useOverrideDirectly == useOverrideDirectly;

  @override
  int get hashCode => Object.hash(
    maxHeightOverride,
    previewMode,
    scrollable,
    animateMaxHeight,
    useOverrideDirectly,
  );
}

/// 将 [ToolPanelViewportData] 向下分发给当前工具卡片内的所有专用面板。
class ToolPanelViewportScope extends InheritedWidget {
  const ToolPanelViewportScope({
    required this.data,
    required super.child,
    super.key,
  });

  final ToolPanelViewportData data;

  static ToolPanelViewportData of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<ToolPanelViewportScope>()
          ?.data ??
      ToolPanelViewportData.standalone;

  @override
  bool updateShouldNotify(covariant ToolPanelViewportScope oldWidget) =>
      oldWidget.data != data;
}

/// 工具面板内部受限高垂直滚动区，自动继承 [ToolPanelViewportScope] 的窗口限高、
/// 高度过渡动画与滚动开关，并与外层消息列表原生移交垂直拖动。
class ToolPanelScrollBox extends StatelessWidget {
  const ToolPanelScrollBox({
    required this.defaultMaxHeight,
    required Widget this.child,
    this.previewMaxHeight,
    this.pinnedMaxHeight,
    this.scrollKey,
    this.controller,
    this.padding,
    this.scrollable,
    this.animateMaxHeight,
    this.showScrollbar = false,
    this.scrollbarThumbColor,
    this.onScrollNotification,
    super.key,
  }) : builder = null,
       fixedHeight = false;

  const ToolPanelScrollBox.builder({
    required this.defaultMaxHeight,
    required Widget Function(
      BuildContext context,
      ScrollController controller,
      ScrollPhysics physics,
    )
    this.builder,
    this.previewMaxHeight,
    this.pinnedMaxHeight,
    this.fixedHeight = false,
    this.controller,
    this.scrollable,
    this.animateMaxHeight,
    this.showScrollbar = false,
    this.scrollbarThumbColor,
    this.onScrollNotification,
    super.key,
  }) : child = null,
       scrollKey = null,
       padding = null;

  final double defaultMaxHeight;
  final double? previewMaxHeight;
  final double? pinnedMaxHeight;

  /// 为 true 时按当前限高锁定子构建器高度，供非 shrinkWrap 虚拟化 ListView 使用。
  final bool fixedHeight;
  final Widget? child;
  final Widget Function(
    BuildContext context,
    ScrollController controller,
    ScrollPhysics physics,
  )?
  builder;
  final Key? scrollKey;
  final ScrollController? controller;
  final EdgeInsetsGeometry? padding;
  final bool? scrollable;
  final bool? animateMaxHeight;
  final bool showScrollbar;
  final Color? scrollbarThumbColor;
  final bool Function(ScrollNotification notification)? onScrollNotification;

  @override
  Widget build(BuildContext context) {
    final viewport = ToolPanelViewportScope.of(context);
    final maxHeight = viewport.resolveMaxHeight(
      defaultMaxHeight: defaultMaxHeight,
      previewMaxHeight: previewMaxHeight,
      pinnedMaxHeight: pinnedMaxHeight,
    );
    final allowScroll = scrollable ?? viewport.scrollable;
    final animate = animateMaxHeight ?? viewport.animateMaxHeight;

    final Widget scrollArea = builder != null
        ? NestedScrollArea.builder(
            controller: controller,
            scrollable: allowScroll,
            showScrollbar: showScrollbar,
            scrollbarThumbColor: scrollbarThumbColor,
            onScrollNotification: onScrollNotification,
            builder: builder!,
          )
        : NestedScrollArea(
            scrollKey: scrollKey,
            controller: controller,
            padding: padding,
            scrollable: allowScroll,
            showScrollbar: showScrollbar,
            scrollbarThumbColor: scrollbarThumbColor,
            onScrollNotification: onScrollNotification,
            child: child!,
          );

    final Widget area = fixedHeight
        ? LayoutBuilder(
            builder: (context, constraints) {
              final height = constraints.hasBoundedHeight
                  ? constraints.maxHeight
                  : maxHeight;
              return SizedBox(height: height, child: scrollArea);
            },
          )
        : scrollArea;

    if (animate) {
      return AnimatedMaxHeightBox(maxHeight: maxHeight, child: area);
    }
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: area,
    );
  }
}
