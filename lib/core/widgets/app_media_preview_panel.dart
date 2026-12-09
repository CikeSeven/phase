import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../theme/app_motion.dart';
import '../theme/app_radius.dart';
import '../theme/app_spacing.dart';
import '../theme/qiaoyue_colors.dart';
import 'app_loading_indicator.dart';
import 'app_media_preview_route.dart';
import 'qiaoyue_primitives.dart';

/// 底部展开风格的大图预览面板壳（非 BottomSheet 布局）：
/// 顶部圆角 20 + 居中 32×4 拖动杆 + Serif 标题栏 + 保存为图片按钮 + 关闭按钮 + 画布主体。
///
/// - 输入：[title]、可选 [subtitle]、[body] 画布、[onSaveImage] 保存回调与附加操作 [actions]。
/// - 输出：视觉与手势均对齐巧月底部面板的全屏预览页；顶部留出窄缝透出底层压暗页面，
///   把手与标题栏支持向下拖拽跟手关闭、向上越界轻量弹簧阻尼，且不干扰画布内双指缩放。
/// - 副作用：内置独立 [ScaffoldMessenger] 与透明 [Scaffold]，确保保存成功/失败提示
///   浮于预览面板之上而非被遮挡。
class AppMediaPreviewPanel extends StatefulWidget {
  const AppMediaPreviewPanel({
    required this.title,
    required this.body,
    this.subtitle,
    this.onSaveImage,
    this.saveTooltip = '保存为图片',
    this.actions = const [],
    this.footer,
    super.key,
  });

  final String title;
  final String? subtitle;
  final Widget body;

  /// 点击「保存为图片」时触发，返回 `true` 表示保存成功并短暂展示勾选态。
  final Future<bool> Function(BuildContext panelContext)? onSaveImage;
  final String saveTooltip;
  final List<Widget> actions;
  final Widget? footer;

  @override
  State<AppMediaPreviewPanel> createState() => _AppMediaPreviewPanelState();
}

class _AppMediaPreviewPanelState extends State<AppMediaPreviewPanel>
    with SingleTickerProviderStateMixin {
  static const double _dismissDistance = 96.0;
  static const double _dismissVelocity = 650.0;

  late final AnimationController _dragOffset = AnimationController.unbounded(
    vsync: this,
    value: 0,
  );
  double _panelHeight = 600;
  double _rawDragDy = 0;
  bool _dismissing = false;
  bool _saving = false;
  bool _savedRecently = false;
  Timer? _savedTimer;

  @override
  void dispose() {
    _savedTimer?.cancel();
    _dragOffset.dispose();
    super.dispose();
  }

  void _syncRouteBarrier() {
    final scope = AppMediaPreviewRouteScope.maybeOf(context);
    if (scope == null || _panelHeight <= 0) return;
    final progress = (_dragOffset.value / _panelHeight).clamp(0.0, 1.0);
    scope.onDragProgressChanged(progress);
  }

  void _handleHeaderDragStart(DragStartDetails details) {
    if (_dismissing) return;
    _dragOffset.stop();
    _rawDragDy = _dragOffset.value;
  }

  void _handleHeaderDragUpdate(DragUpdateDetails details) {
    if (_dismissing) return;
    _rawDragDy += details.delta.dy;
    if (_rawDragDy >= 0) {
      _dragOffset.value = _rawDragDy;
    } else if (!AppMotion.reduce(context)) {
      // 向上越界时给柔和的平方根阻尼位移，松手后标准弹簧回弹。
      _dragOffset.value = -math.min(18.0, math.sqrt(-_rawDragDy) * 2.5);
    } else {
      _dragOffset.value = 0;
    }
    _syncRouteBarrier();
  }

  void _handleHeaderDragEnd(DragEndDetails details) {
    if (_dismissing) return;
    final velocity = details.primaryVelocity ?? 0;
    final shouldDismiss =
        _dragOffset.value >= _dismissDistance ||
        (_dragOffset.value > 20 && velocity >= _dismissVelocity);

    if (shouldDismiss) {
      _dismissWithSlideDown();
      return;
    }
    _rawDragDy = 0;
    if (AppMotion.reduce(context) || _dragOffset.value.abs() < 0.5) {
      _dragOffset.value = 0;
      _syncRouteBarrier();
      return;
    }
    _dragOffset
        .animateWith(
          SpringSimulation(
            AppMotion.standardSpring,
            _dragOffset.value,
            0,
            velocity.clamp(-2000.0, 2000.0),
            snapToEnd: true,
          ),
        )
        .whenCompleteOrCancel(() {
          if (mounted) _syncRouteBarrier();
        });
  }

  void _dismissWithSlideDown() {
    if (_dismissing) return;
    _dismissing = true;
    final scope = AppMediaPreviewRouteScope.maybeOf(context);
    if (AppMotion.reduce(context) || scope == null) {
      Navigator.of(context).maybePop();
      return;
    }
    final remaining = math.max(0.0, _panelHeight - _dragOffset.value);
    final ratio = (_panelHeight > 0 ? remaining / _panelHeight : 1.0).clamp(
      0.25,
      1.0,
    );
    final duration = Duration(
      milliseconds: (AppMotion.sheetClose.inMilliseconds * ratio).round(),
    );
    void listener() => _syncRouteBarrier();
    _dragOffset.addListener(listener);
    _dragOffset
        .animateTo(
          _panelHeight + 48,
          duration: duration,
          curve: AppMotion.pageExitCurve,
        )
        .whenComplete(() {
          _dragOffset.removeListener(listener);
          if (!mounted) return;
          scope.onDismissImmediately();
        });
  }

  Future<void> _handleSave(BuildContext panelContext) async {
    final handler = widget.onSaveImage;
    if (handler == null || _saving) return;
    setState(() => _saving = true);
    try {
      final ok = await handler(panelContext);
      if (!mounted) return;
      if (ok) {
        _savedTimer?.cancel();
        setState(() => _savedRecently = true);
        _savedTimer = Timer(const Duration(seconds: 2), () {
          if (mounted) setState(() => _savedRecently = false);
        });
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final media = MediaQuery.of(context);
    final topGap = math.max(media.padding.top + AppSpacing.m, 32.0);
    final topRadius = const BorderRadius.vertical(
      top: Radius.circular(AppRadius.sheet),
    );

    return ScaffoldMessenger(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        resizeToAvoidBottomInset: false,
        body: LayoutBuilder(
          builder: (panelContext, constraints) {
            final maxHeight = constraints.maxHeight;
            final panelHeight = math.max(240.0, maxHeight - topGap);
            _panelHeight = panelHeight;

            return Column(
              children: [
                // 顶部透明压暗缝隙：点击可向下收起预览面板，视觉呈现标准底部面板层次。
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => Navigator.of(panelContext).maybePop(),
                  child: SizedBox(width: double.infinity, height: topGap),
                ),
                Expanded(
                  child: AnimatedBuilder(
                    animation: _dragOffset,
                    builder: (_, child) => Transform.translate(
                      offset: Offset(0, _dragOffset.value),
                      child: child,
                    ),
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        // 底部 48dp 延伸裙边：防止标准弹簧向上超调时在屏幕底部露出缝隙。
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: -48,
                          height: 48,
                          child: ColoredBox(color: qy.bg),
                        ),
                        DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: topRadius,
                            boxShadow: [
                              BoxShadow(
                                color: qy.shadow,
                                blurRadius: 32,
                                offset: const Offset(0, -8),
                              ),
                            ],
                          ),
                          child: Material(
                            color: qy.bg,
                            shape: RoundedRectangleBorder(
                              borderRadius: topRadius,
                              side: BorderSide(color: qy.line),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: SafeArea(
                              top: false,
                              child: Column(
                                children: [
                                  GestureDetector(
                                    key: const ValueKey(
                                      'media-preview-drag-header',
                                    ),
                                    behavior: HitTestBehavior.opaque,
                                    onVerticalDragStart: _handleHeaderDragStart,
                                    onVerticalDragUpdate:
                                        _handleHeaderDragUpdate,
                                    onVerticalDragEnd: _handleHeaderDragEnd,
                                    child: Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        AppSpacing.l,
                                        AppSpacing.s,
                                        AppSpacing.s,
                                        AppSpacing.s,
                                      ),
                                      child: Column(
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
                                          const SizedBox(height: AppSpacing.s),
                                          Row(
                                            children: [
                                              Expanded(
                                                child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                                    Text(
                                                      widget.title,
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style:
                                                          QiaoyueTypography.serif(
                                                            fontSize: 17,
                                                            height: 24,
                                                            fontWeight:
                                                                FontWeight.w600,
                                                            color: qy.ink,
                                                          ),
                                                    ),
                                                    if (widget.subtitle !=
                                                            null &&
                                                        widget.subtitle!
                                                            .trim()
                                                            .isNotEmpty)
                                                      Text(
                                                        widget.subtitle!,
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style:
                                                            QiaoyueTypography.mono(
                                                              fontSize: 11.5,
                                                              height: 16,
                                                              color: qy.ink2,
                                                            ),
                                                      ),
                                                  ],
                                                ),
                                              ),
                                              ...widget.actions,
                                              if (widget.onSaveImage != null)
                                                IconButton(
                                                  key: const ValueKey(
                                                    'media-preview-save-image',
                                                  ),
                                                  tooltip: _savedRecently
                                                      ? '已保存到相册'
                                                      : widget.saveTooltip,
                                                  onPressed: _saving
                                                      ? null
                                                      : () => _handleSave(
                                                          panelContext,
                                                        ),
                                                  icon: _saving
                                                      ? const AppLoadingIndicator.small(
                                                          semanticsLabel:
                                                              '正在保存到相册',
                                                        )
                                                      : Icon(
                                                          _savedRecently
                                                              ? LucideIcons
                                                                    .check
                                                              : LucideIcons
                                                                    .imageDown,
                                                          size: 19,
                                                          color: _savedRecently
                                                              ? qy.ready
                                                              : qy.ink2,
                                                        ),
                                                ),
                                              IconButton(
                                                key: const ValueKey(
                                                  'media-preview-close',
                                                ),
                                                tooltip: '关闭',
                                                onPressed: () =>
                                                    Navigator.of(panelContext)
                                                        .maybePop(),
                                                icon: Icon(
                                                  LucideIcons.x,
                                                  size: 20,
                                                  color: qy.ink,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  const QiaoyueDashedDivider(),
                                  Expanded(child: widget.body),
                                  ?widget.footer,
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
