import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_expansion.dart';
import '../../../core/widgets/content_expansion_notification.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';

/// 巧月思考行：高 36dp、透明底直落画布；进行中呈微光茜字，完成后呈次要灰字并可展开。
class ThinkingPanel extends StatefulWidget {
  const ThinkingPanel({
    required this.reasoning,
    required this.streaming,
    super.key,
    this.duration,
    this.startedAt,
    this.grouped = false,
  });

  final String reasoning;
  final bool streaming;
  final bool grouped;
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
      return '思考中… ${_formatDuration(elapsed)}';
    }
    final duration = widget.duration;
    return duration == null ? '已思考' : '已思考 ${_formatDuration(duration)}';
  }

  static String _formatDuration(Duration duration) {
    final seconds = duration.isNegative
        ? 0.0
        : duration.inMilliseconds / Duration.millisecondsPerSecond;
    return '${seconds.toStringAsFixed(1)} 秒';
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final qy = context.qy;
    final labelStyle = TextStyle(
      fontSize: 13,
      height: 20 / 13,
      fontWeight: widget.streaming ? FontWeight.w500 : FontWeight.w400,
      color: widget.streaming ? qy.accent : qy.ink2,
      fontFeatures: QiaoyueTypography.tabularFeatures,
    );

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
              constraints: const BoxConstraints(minHeight: 36),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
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
                    AppExpansionArrow(
                      expanded: _expanded,
                      color: widget.streaming ? qy.accent : qy.ink2,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        AppExpansionBody(
          expanded: _expanded,
          builder: (context) => Padding(
            padding: const EdgeInsets.only(top: 2, bottom: 8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: qy.code,
                borderRadius: AppRadius.innerAll,
              ),
              constraints: const BoxConstraints(maxHeight: _maxContentHeight),
              child: NotificationListener<ScrollNotification>(
                onNotification: _onInnerScroll,
                child: SingleChildScrollView(
                  controller: _innerController,
                  primary: false,
                  child: Text(
                    _renderedReasoning,
                    style: TextStyle(
                      fontSize: 13,
                      height: 20 / 13,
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
