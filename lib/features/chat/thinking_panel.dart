import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_expansion.dart';
import '../../core/widgets/content_expansion_notification.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import 'choreography_primitives.dart';

/// 巧月思考行（对标交互原型 `.r-think` + `.tp` 三行滚动预览窗 + `.rsn` 行内全文）。
///
/// 输入：思考正文 [reasoning]、是否流式 [streaming]、起止计时与紧凑模式开关 [compact]。
/// 输出：进行中展示微光「思考中… X.X 秒」与自动平滑上滚的 3 行预览窗（顶缘渐隐）；
/// 完成后预览窗按 460ms 临界阻尼收起，点按标题行可在原位展开全文。
class ThinkingPanel extends StatefulWidget {
  const ThinkingPanel({
    required this.reasoning,
    required this.streaming,
    super.key,
    this.duration,
    this.startedAt,
    this.grouped = false,
    this.compact = false,
  });

  final String reasoning;
  final bool streaming;
  final bool grouped;

  /// 段内紧凑思考行模式（高 28dp、12px 字号，对应原型 `.r-think`）。
  final bool compact;
  final Duration? duration;
  final DateTime? startedAt;

  @override
  State<ThinkingPanel> createState() => _ThinkingPanelState();
}

class _ThinkingPanelState extends State<ThinkingPanel>
    with AutomaticKeepAliveClientMixin {
  static const _maxContentHeight = 180.0;
  static const _windowThreshold = 6000;
  static const _streamingWindow = 2000;

  String get _renderedReasoning {
    final text = widget.reasoning;
    if (!widget.streaming || text.length <= _windowThreshold) return text;
    return '…${text.substring(text.length - _streamingWindow)}';
  }

  final _headerKey = GlobalKey();
  final _innerController = ScrollController();
  final _clock = ValueNotifier(DateTime.now());
  bool _expanded = false;
  bool _userToggled = false;
  bool _followInner = true;
  Timer? _ticker;

  @override
  bool get wantKeepAlive => _userToggled;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant ThinkingPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_expanded &&
        _followInner &&
        (widget.reasoning != oldWidget.reasoning ||
            widget.streaming != oldWidget.streaming)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollInnerToEnd());
    }
    _syncTicker();
  }

  void _scrollInnerToEnd() {
    if (!mounted ||
        !_expanded ||
        !_followInner ||
        !_innerController.hasClients) {
      return;
    }
    _innerController.jumpTo(_innerController.position.maxScrollExtent);
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _clock.dispose();
    _innerController.dispose();
    super.dispose();
  }

  bool _onInnerScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is OverscrollNotification) {
      _handOffOverscroll(notification);
    } else if (notification is UserScrollNotification) {
      if (notification.direction != ScrollDirection.idle) {
        _followInner = false;
      }
    } else if (notification is ScrollEndNotification) {
      _followInner = notification.metrics.extentAfter <= 1;
    }
    return false;
  }

  void _handOffOverscroll(OverscrollNotification notification) {
    final outer = Scrollable.maybeOf(context)?.position;
    if (outer == null || !outer.hasContentDimensions) return;
    final offset = notification.overscroll;
    if (offset == 0) return;
    final target = (outer.pixels + offset).clamp(
      outer.minScrollExtent,
      outer.maxScrollExtent,
    );
    if ((target - outer.pixels).abs() < 0.5) return;
    outer.jumpTo(target);
  }

  void _syncTicker() {
    final running =
        widget.streaming &&
        widget.startedAt != null &&
        !AppMotion.reduce(context) &&
        TickerMode.valuesOf(context).enabled;
    if (!running) {
      _ticker?.cancel();
      _ticker = null;
      return;
    }
    _clock.value = DateTime.now();
    _ticker ??= Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (mounted) _clock.value = DateTime.now();
    });
  }

  void _toggle() {
    final ctx = _headerKey.currentContext;
    if (ctx != null) {
      ContentExpansionNotification(anchor: ctx).dispatch(context);
    }
    setState(() {
      _expanded = !_expanded;
      _userToggled = true;
    });
    updateKeepAlive();
    if (_expanded) {
      _followInner = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollInnerToEnd());
    }
  }

  String _headerLabel(DateTime now) {
    if (widget.streaming) {
      final started = widget.startedAt;
      if (started == null) return '思考中…';
      final elapsed =
          (widget.duration ?? Duration.zero) + now.difference(started);
      return '思考中… ${_formatLiveDuration(elapsed)}';
    }
    final duration = widget.duration;
    if (duration == null) return '已思考';
    if (widget.compact) {
      final sec = math.max(1, (duration.inMilliseconds / 1000).round());
      return '已思考 $sec 秒';
    }
    return '已思考 ${_formatLiveDuration(duration)}';
  }

  static String _formatLiveDuration(Duration duration) {
    final seconds = duration.isNegative
        ? 0.0
        : duration.inMilliseconds / Duration.millisecondsPerSecond;
    return '${seconds.toStringAsFixed(1)} 秒';
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final qy = context.qy;
    final reduced = AppMotion.reduce(context);
    final compact = widget.compact;
    final headerHeight = compact ? 28.0 : 36.0;
    final fontSize = compact ? 12.0 : 13.0;
    final lineHeight = compact ? 18.0 : 20.0;

    final labelStyle = TextStyle(
      fontSize: fontSize,
      height: lineHeight / fontSize,
      fontWeight: widget.streaming && !compact
          ? FontWeight.w500
          : FontWeight.w400,
      color: widget.streaming ? qy.accent : qy.ink2,
      fontFeatures: QiaoyueTypography.tabularFeatures,
    );

    final showLivePeek =
        widget.streaming &&
        !_expanded &&
        !_userToggled &&
        widget.reasoning.isNotEmpty;
    final showArrow = !(widget.streaming && compact);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          key: _headerKey,
          button: true,
          expanded: _expanded,
          child: InkWell(
            borderRadius: AppRadius.tagAll,
            onTap: _toggle,
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: headerHeight),
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: compact ? 4 : 6),
                child: Row(
                  children: [
                    Expanded(
                      child: ValueListenableBuilder<DateTime>(
                        valueListenable: _clock,
                        builder: (context, now, _) {
                          final text = _headerLabel(now);
                          return widget.streaming
                              ? QiaoyueShimmerText(text, style: labelStyle)
                              : Text(text, style: labelStyle);
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    AnimatedOpacity(
                      opacity: showArrow ? 1 : 0,
                      duration: reduced
                          ? Duration.zero
                          : AppMotion.lineColorFade,
                      child: AppExpansionArrow(
                        expanded: _expanded,
                        color: widget.streaming ? qy.accent : qy.ink2,
                        size: compact ? 14 : 16,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        QiaoyueCollapsible.thinkingPreview(
          expanded: showLivePeek,
          builder: (context) => LiveThinkingWindow(
            key: const ValueKey('thinking-live-window'),
            text: widget.reasoning,
            streaming: widget.streaming,
          ),
        ),
        QiaoyueCollapsible.toolBody(
          expanded: _expanded,
          builder: (context) => Padding(
            padding: const EdgeInsets.only(top: 2, bottom: 8),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: _maxContentHeight),
              child: NotificationListener<ScrollNotification>(
                onNotification: _onInnerScroll,
                child: SingleChildScrollView(
                  controller: _innerController,
                  primary: false,
                  child: Text(
                    _renderedReasoning,
                    style: TextStyle(
                      fontSize: 12,
                      height: 19 / 12,
                      color: qy.ink2,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
