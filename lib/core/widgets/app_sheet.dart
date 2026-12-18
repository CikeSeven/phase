import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../theme/app_motion.dart';
import '../theme/app_radius.dart';
import '../theme/app_spacing.dart';
import '../theme/frosted_surface.dart';
import '../theme/qiaoyue_colors.dart';
import 'icons/icons.dart';

/// 巧月底部面板：顶部圆角 20、居中 32×4 拖动杆、Serif 18/26 标题、`surface` 底色，
/// 默认提供 16dp 左右内容边距，支持贴合内容高度（`fitContent`）与顶部把手向上阻尼回弹。
class AppSheet extends StatefulWidget {
  const AppSheet({
    required this.title,
    required this.child,
    super.key,
    this.titleWidget,
    this.subtitle,
    this.titleTrailing,
    this.footer,
    this.showClose = true,
    this.scrollableChild = true,
    this.fitContent = false,
    this.contentPadding = const EdgeInsets.symmetric(horizontal: AppSpacing.l),
    this.footerMaxHeightFactor = 0.32,
  }) : assert(footerMaxHeightFactor > 0 && footerMaxHeightFactor <= 0.5),
       assert(
         !fitContent || !scrollableChild,
         'AppSheet: fitContent 仅适用于非自滚动子内容，请同时设置 scrollableChild: false',
       );

  final String title;
  final Widget? titleWidget;
  final String? subtitle;
  final Widget? titleTrailing;
  final Widget child;
  final Widget? footer;
  final bool showClose;

  /// 子组件是否已自行处理纵向滚动（如 `ListView`、`SingleChildScrollView` 或含
  /// `Expanded` 滚动体的 `Column`）；为 false 时由 [AppSheet] 自动包裹滚动容器，
  /// 此时可搭配 [fitContent] 按内容自然包裹高度。
  final bool scrollableChild;

  /// 为 true 时按内容自然包裹高度（上限仍为可用高度的 85%），适合引导卡与短选项面板。
  final bool fitContent;

  /// 正文区默认边距（默认左右 16dp）；需要横向通栏滚动的面板可显式传 `EdgeInsets.zero`。
  final EdgeInsetsGeometry contentPadding;
  final double footerMaxHeightFactor;

  @override
  State<AppSheet> createState() => _AppSheetState();
}

class _AppSheetState extends State<AppSheet>
    with SingleTickerProviderStateMixin {
  // 把手与标题区向上越界拖动的平方根阻尼位移（上限 24dp），松手后以标准弹簧回弹。
  late final AnimationController _overscroll = AnimationController.unbounded(
    vsync: this,
    value: 0,
  );
  int? _activePointer;
  double _startY = 0;
  bool _draggingUp = false;

  @override
  void dispose() {
    _overscroll.dispose();
    super.dispose();
  }

  void _onHeaderPointerDown(PointerDownEvent event) {
    if (AppMotion.reduce(context)) return;
    _activePointer = event.pointer;
    _startY = event.position.dy;
    _draggingUp = false;
    _overscroll.stop();
  }

  void _onHeaderPointerMove(PointerMoveEvent event) {
    if (event.pointer != _activePointer) return;
    final dy = event.position.dy - _startY;
    if (dy < -6) {
      _draggingUp = true;
      _overscroll.value = -math.min(24.0, math.sqrt(-dy) * 3.0);
    } else if (_draggingUp && dy >= 0) {
      _draggingUp = false;
      _overscroll.value = 0;
    }
  }

  void _onHeaderPointerEnd(PointerEvent event) {
    if (event.pointer != _activePointer) return;
    _activePointer = null;
    if (_overscroll.value.abs() < 0.1) {
      _overscroll.value = 0;
      return;
    }
    _overscroll.animateWith(
      SpringSimulation(
        AppMotion.standardSpring,
        _overscroll.value,
        0,
        0,
        snapToEnd: true,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final scale = math.max(
      1.0,
      MediaQuery.textScalerOf(context).scale(14) / 14,
    );
    final titleText = Semantics(
      header: true,
      child:
          widget.titleWidget ??
          Text(
            widget.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: QiaoyueTypography.serif(
              fontSize: 18,
              height: 26,
              fontWeight: FontWeight.w600,
              color: qy.ink,
            ),
          ),
    );
    final trailing = widget.titleTrailing;
    final titleRow = trailing == null
        ? titleText
        : LayoutBuilder(
            builder: (context, constraints) => Row(
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: constraints.maxWidth * 0.56,
                  ),
                  child: titleText,
                ),
                const SizedBox(width: AppSpacing.m),
                Expanded(
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: trailing,
                  ),
                ),
              ],
            ),
          );
    final header = Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onHeaderPointerDown,
      onPointerMove: _onHeaderPointerMove,
      onPointerUp: _onHeaderPointerEnd,
      onPointerCancel: _onHeaderPointerEnd,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          AppSpacing.l,
          AppSpacing.s,
          widget.showClose ? AppSpacing.s : AppSpacing.l,
          AppSpacing.m,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Center(
              child: Container(
                width: AppSpacing.xxl,
                height: AppSpacing.xs,
                decoration: BoxDecoration(
                  color: qy.outline,
                  borderRadius: AppRadius.fullAll,
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.m),
            Row(
              children: [
                Expanded(child: titleRow),
                if (widget.showClose) ...[
                  const SizedBox(width: AppSpacing.s),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).maybePop(),
                    constraints: const BoxConstraints(
                      minWidth: 44,
                      minHeight: 44,
                    ),
                    icon: QiaoyueIcon(
                      QiaoyueIcons.close,
                      size: 20,
                      color: qy.ink2,
                    ),
                  ),
                ],
              ],
            ),
            if (widget.subtitle != null) ...[
              const SizedBox(height: AppSpacing.xs),
              Text(
                widget.subtitle!,
                style: TextStyle(fontSize: 13, height: 20 / 13, color: qy.ink2),
              ),
            ],
          ],
        ),
      ),
    );
    final footerWidget = widget.footer == null
        ? const SizedBox.shrink()
        : DecoratedBox(
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: qy.line)),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.l,
                AppSpacing.m,
                AppSpacing.l,
                AppSpacing.l,
              ),
              child: widget.footer!,
            ),
          );

    final paddedChild = widget.contentPadding == EdgeInsets.zero
        ? widget.child
        : Padding(padding: widget.contentPadding, child: widget.child);

    return Padding(
      padding: EdgeInsets.only(bottom: keyboard),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final availableHeight = constraints.hasBoundedHeight
              ? constraints.maxHeight
              : math.max(0.0, MediaQuery.sizeOf(context).height - keyboard);
          final maxHeight = availableHeight * 0.85;
          final sheetWidth = math.min(constraints.maxWidth, 720.0);

          final body = SafeArea(
            top: false,
            child: LayoutBuilder(
              builder: (context, panelConstraints) {
                if (panelConstraints.maxHeight < 360 * scale) {
                  return SingleChildScrollView(
                    primary: false,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        header,
                        if (widget.scrollableChild)
                          SizedBox(
                            height: math.max(
                              160 * scale,
                              panelConstraints.maxHeight * 0.65,
                            ),
                            child: paddedChild,
                          )
                        else
                          Padding(
                            padding: EdgeInsets.only(
                              bottom: widget.footer == null ? AppSpacing.xl : 0,
                            ),
                            child: paddedChild,
                          ),
                        footerWidget,
                      ],
                    ),
                  );
                }
                if (widget.fitContent && !widget.scrollableChild) {
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      header,
                      Flexible(
                        child: SingleChildScrollView(
                          primary: false,
                          padding: EdgeInsets.only(
                            bottom: widget.footer == null ? AppSpacing.xl : 0,
                          ),
                          child: paddedChild,
                        ),
                      ),
                      if (widget.footer != null)
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: panelConstraints.maxHeight * 0.45,
                          ),
                          child: SingleChildScrollView(
                            primary: false,
                            child: footerWidget,
                          ),
                        ),
                    ],
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: panelConstraints.maxHeight * 0.32,
                      ),
                      child: SingleChildScrollView(
                        primary: false,
                        child: header,
                      ),
                    ),
                    Expanded(
                      child: widget.scrollableChild
                          ? paddedChild
                          : SingleChildScrollView(
                              primary: false,
                              padding: EdgeInsets.only(
                                bottom: widget.footer == null
                                    ? AppSpacing.xl
                                    : 0,
                              ),
                              child: paddedChild,
                            ),
                    ),
                    if (widget.footer != null)
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight:
                              panelConstraints.maxHeight *
                              widget.footerMaxHeightFactor,
                        ),
                        child: SingleChildScrollView(
                          primary: false,
                          child: footerWidget,
                        ),
                      ),
                  ],
                );
              },
            ),
          );

          final surface = DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(AppRadius.sheet),
              ),
              boxShadow: [
                BoxShadow(
                  color: qy.shadow,
                  blurRadius: 32,
                  offset: const Offset(0, -8),
                ),
              ],
            ),
            child: FrostedSurface(
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(AppRadius.sheet),
              ),
              color: qy.surface,
              borderColor: qy.line,
              blur: 0,
              child: body,
            ),
          );

          final box = widget.fitContent && !widget.scrollableChild
              ? ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: maxHeight,
                    minWidth: sheetWidth,
                    maxWidth: sheetWidth,
                  ),
                  child: surface,
                )
              : SizedBox(height: maxHeight, width: sheetWidth, child: surface);

          return Align(
            alignment: Alignment.bottomCenter,
            heightFactor: 1,
            child: AnimatedBuilder(
              animation: _overscroll,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  // 底部延伸 48dp 底色裙边，确保标准弹簧超调与向上拉拽阻尼不露底缝。
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: -48,
                    height: 48,
                    child: ColoredBox(color: qy.surface),
                  ),
                  box,
                ],
              ),
              builder: (context, child) => Transform.translate(
                offset: Offset(0, _overscroll.value),
                child: child,
              ),
            ),
          );
        },
      ),
    );
  }
}
