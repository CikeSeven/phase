import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../core/theme/app_motion.dart';
import '../../core/widgets/content_expansion_notification.dart';
import '../../core/widgets/icons/icons.dart';
import 'chat_selection_area.dart';

/// 用户消息默认折叠展示的最大行数。
const int kUserMessageCollapsedMaxLines = 6;

/// 用户消息正文视图：
/// - 输入：消息 ID、正文文本、排版样式、折叠触发条颜色、气泡内边距与默认折叠行数上限。
/// - 输出：未超过 6 行时直接展示常规可选中正文；超过 6 行时默认裁切至 6 行并对末行施以
///   自上而下由可见至不可见的透明渐隐遮罩，底部靠左提供独立的「展开 / 收起」触控区，
///   双向折展均沿正向时间套用临界阻尼。
/// - 副作用：缓存文本度量、维护折展动画控制器；切换展开/收起时派发
///   [ContentExpansionNotification] 锚定阅读视口并清理残留选区。
class UserMessageText extends StatefulWidget {
  const UserMessageText({
    required this.messageId,
    required this.text,
    required this.style,
    required this.toggleColor,
    this.horizontalPadding = 14,
    this.topPadding = 10,
    this.bottomPadding = 10,
    this.collapsedMaxLines = kUserMessageCollapsedMaxLines,
    super.key,
  });

  final String messageId;
  final String text;
  final TextStyle style;
  final Color toggleColor;
  final double horizontalPadding;
  final double topPadding;
  final double bottomPadding;
  final int collapsedMaxLines;

  @override
  State<UserMessageText> createState() => _UserMessageTextState();
}

class _UserMessageTextState extends State<UserMessageText>
    with SingleTickerProviderStateMixin {
  // 控制器值直接映射为可见展开进度（0 = 6 行折叠，1 = 全文展开）：
  // 展开与收起分别走 animateTo / animateBack，保证收起同样起手即动、末尾缓停，
  // 且中途反向时从当前值连续接管不跳变（见 docs/rules/motion.md）。
  late final AnimationController _expandController = AnimationController(
    vsync: this,
    duration: AppMotion.expansionOpen,
    reverseDuration: AppMotion.expansionClose,
    value: 0,
  );
  bool _expanded = false;
  bool _reduced = false;

  bool _hasMeasured = false;
  String? _measuredText;
  TextStyle? _measuredStyle;
  TextDirection? _measuredDirection;
  TextScaler? _measuredScaler;
  Locale? _measuredLocale;
  double? _measuredMaxWidth;
  int? _measuredMaxLines;
  bool _exceedsLimit = false;
  double _collapsedHeight = 0;
  double _fullHeight = 0;
  double _lastLineHeight = 24;
  double _contentWidth = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = AppMotion.reduce(context);
    if (_reduced) {
      _expandController.value = _expanded ? 1 : 0;
    }
  }

  @override
  void didUpdateWidget(covariant UserMessageText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.messageId != widget.messageId) {
      _expanded = false;
      _expandController.value = 0;
    }
  }

  @override
  void dispose() {
    _expandController.dispose();
    super.dispose();
  }

  void _ensureMeasured({
    required TextStyle effectiveStyle,
    required TextDirection textDirection,
    required TextScaler textScaler,
    required Locale? locale,
    required double maxTextWidth,
  }) {
    if (_hasMeasured &&
        _measuredText == widget.text &&
        _measuredStyle == effectiveStyle &&
        _measuredDirection == textDirection &&
        _measuredScaler == textScaler &&
        _measuredLocale == locale &&
        _measuredMaxWidth == maxTextWidth &&
        _measuredMaxLines == widget.collapsedMaxLines) {
      return;
    }

    final collapsed = TextPainter(
      text: TextSpan(text: widget.text, style: effectiveStyle),
      textDirection: textDirection,
      textScaler: textScaler,
      locale: locale,
      maxLines: widget.collapsedMaxLines,
    )..layout(maxWidth: maxTextWidth);

    final exceeds = collapsed.didExceedMaxLines;
    final collapsedHeight = collapsed.height;
    final metrics = collapsed.computeLineMetrics();
    final lastLineHeight = metrics.isNotEmpty
        ? metrics.last.height
        : textScaler.scale(effectiveStyle.fontSize ?? 15) *
              (effectiveStyle.height ?? 1.6);
    var contentWidth = collapsed.width;
    collapsed.dispose();

    var fullHeight = collapsedHeight;
    if (exceeds) {
      final full = TextPainter(
        text: TextSpan(text: widget.text, style: effectiveStyle),
        textDirection: textDirection,
        textScaler: textScaler,
        locale: locale,
      )..layout(maxWidth: maxTextWidth);
      fullHeight = math.max(collapsedHeight, full.height);
      contentWidth = math.max(contentWidth, full.width);
      full.dispose();
    }

    _hasMeasured = true;
    _measuredText = widget.text;
    _measuredStyle = effectiveStyle;
    _measuredDirection = textDirection;
    _measuredScaler = textScaler;
    _measuredLocale = locale;
    _measuredMaxWidth = maxTextWidth;
    _measuredMaxLines = widget.collapsedMaxLines;
    _exceedsLimit = exceeds;
    _collapsedHeight = collapsedHeight;
    _fullHeight = fullHeight;
    _lastLineHeight = lastLineHeight;
    _contentWidth = maxTextWidth.isFinite
        ? math.min(maxTextWidth, contentWidth)
        : contentWidth;
  }

  void _toggleExpanded() {
    ChatSelectionScope.maybeOf(context)?.clearSelection();
    ContentExpansionNotification(anchor: context).dispatch(context);
    setState(() => _expanded = !_expanded);
    if (_reduced) {
      _expandController.value = _expanded ? 1 : 0;
    } else if (_expanded) {
      _expandController.animateTo(1, curve: AppMotion.criticalCurve);
    } else {
      _expandController.animateBack(0, curve: AppMotion.criticalCurve);
    }
  }

  @override
  Widget build(BuildContext context) {
    final effectiveStyle = DefaultTextStyle.of(context).style
        .merge(widget.style);
    final textDirection = Directionality.of(context);
    final textScaler = MediaQuery.textScalerOf(context);
    final locale = Localizations.maybeLocaleOf(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxTextWidth = constraints.maxWidth.isFinite
            ? math.max(0.0, constraints.maxWidth - widget.horizontalPadding * 2)
            : double.infinity;
        _ensureMeasured(
          effectiveStyle: effectiveStyle,
          textDirection: textDirection,
          textScaler: textScaler,
          locale: locale,
          maxTextWidth: maxTextWidth,
        );

        final textChild = Text(widget.text, style: widget.style);
        if (!_exceedsLimit) {
          return Padding(
            padding: EdgeInsets.fromLTRB(
              widget.horizontalPadding,
              widget.topPadding,
              widget.horizontalPadding,
              widget.bottomPadding,
            ),
            child: textChild,
          );
        }

        final minBarWidth = constraints.maxWidth.isFinite
            ? math.min(
                constraints.maxWidth,
                _contentWidth + widget.horizontalPadding * 2,
              )
            : _contentWidth + widget.horizontalPadding * 2;
        final fadeBandHeight = math.min(
          _collapsedHeight,
          _lastLineHeight * 1.15,
        );

        return AnimatedBuilder(
          animation: _expandController,
          child: textChild,
          builder: (context, child) {
            final t = _expandController.value.clamp(0.0, 1.0);
            final currentHeight = ui.lerpDouble(
              _collapsedHeight,
              _fullHeight,
              t,
            )!;
            final heightFactor = _fullHeight > 0
                ? (currentHeight / _fullHeight).clamp(0.0, 1.0)
                : 1.0;
            // 展开前 40% 快速退去末行渐隐，让第 6 行即刻完全可见；收起临近 6 行时顺滑渐隐。
            final fadeAmount = (1.0 - t * 2.5).clamp(0.0, 1.0);

            Widget textSection;
            if (t >= 1.0) {
              textSection = child!;
            } else {
              final clipped = ClipRect(
                child: Align(
                  alignment: Alignment.topLeft,
                  heightFactor: heightFactor,
                  child: child,
                ),
              );
              if (fadeAmount > 0.01 && fadeBandHeight > 0) {
                final bandTop = math.max(
                  0.0,
                  _collapsedHeight - fadeBandHeight,
                );
                final bandMid = bandTop + fadeBandHeight * 0.5;
                final bandBottom = _collapsedHeight;
                textSection = ShaderMask(
                  key: ValueKey('user-message-fade-${widget.messageId}'),
                  blendMode: BlendMode.dstIn,
                  shaderCallback: (bounds) {
                    final h = math.max(1.0, bounds.height);
                    final s0 = (bandTop / h).clamp(0.0, 1.0);
                    final s1 = (bandMid / h).clamp(s0, 1.0);
                    final s2 = (bandBottom / h).clamp(s1, 1.0);
                    final midAlpha = (1.0 - 0.55 * fadeAmount).clamp(0.0, 1.0);
                    final endAlpha = (1.0 - fadeAmount).clamp(0.0, 1.0);
                    return LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: [0.0, s0, s1, s2, 1.0],
                      colors: [
                        Colors.black,
                        Colors.black,
                        Color.fromRGBO(0, 0, 0, midAlpha),
                        Color.fromRGBO(0, 0, 0, endAlpha),
                        Color.fromRGBO(0, 0, 0, endAlpha),
                      ],
                    ).createShader(bounds);
                  },
                  child: clipped,
                );
              } else {
                textSection = clipped;
              }
            }

            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  key: ValueKey('user-message-text-body-${widget.messageId}'),
                  padding: EdgeInsets.fromLTRB(
                    widget.horizontalPadding,
                    widget.topPadding,
                    widget.horizontalPadding,
                    0,
                  ),
                  child: textSection,
                ),
                SelectionContainer.disabled(
                  child: Semantics(
                    button: true,
                    expanded: _expanded,
                    excludeSemantics: true,
                    label: _expanded ? '收起消息' : '展开全部消息',
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        minWidth: minBarWidth,
                        maxWidth: constraints.maxWidth,
                        minHeight: 32,
                      ),
                      child: InkWell(
                        key: ValueKey(
                          'user-message-expand-toggle-${widget.messageId}',
                        ),
                        onTap: _toggleExpanded,
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(
                            widget.horizontalPadding,
                            6,
                            widget.horizontalPadding,
                            widget.bottomPadding > 0 ? 8 : 6,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            mainAxisAlignment: MainAxisAlignment.start,
                            children: [
                              Flexible(
                                child: Text(
                                  _expanded ? '收起' : '展开',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    height: 18 / 12.5,
                                    fontWeight: FontWeight.w500,
                                    color: widget.toggleColor,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 4),
                              Transform.rotate(
                                angle: t * math.pi,
                                child: QiaoyueIcon(
                                  QiaoyueIcons.chevronDown,
                                  size: 14,
                                  color: widget.toggleColor,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}
