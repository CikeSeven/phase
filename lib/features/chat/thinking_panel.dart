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

/// 巧月思考行（对标交互原型 `.r-think` + `.tp` 五行预览窗 + `.rsn` 行内全文）。
///
/// 输入：思考正文 [reasoning]、是否流式 [streaming]、起止计时与紧凑模式开关 [compact]。
/// 输出：进行中展示微光「思考中… X.X 秒」与标题锚定、保留末行平滑步进的 5 行预览窗；
/// 标题整行（横向与工具卡片同宽）及预览区均可随时点按展开全文；思考结束后先平滑展示末尾堆积行，
/// 再按末尾内容停留 1.5s~2.5s 后以 460ms 临界阻尼收起预览窗。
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
  final _headerKey = GlobalKey();
  final _clock = ValueNotifier(DateTime.now());
  bool _expanded = false;
  bool _userToggled = false;
  bool _hasStreamedLive = false;
  bool _holdingPostStreamPeek = false;
  Timer? _ticker;
  Timer? _postStreamHoldTimer;

  @override
  bool get wantKeepAlive => _userToggled;

  @override
  void initState() {
    super.initState();
    _hasStreamedLive = widget.streaming && widget.reasoning.isNotEmpty;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant ThinkingPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.streaming && widget.reasoning.isNotEmpty) {
      _hasStreamedLive = true;
      if (_holdingPostStreamPeek) {
        _cancelPostStreamHold();
      }
    } else if (oldWidget.streaming &&
        !widget.streaming &&
        _hasStreamedLive &&
        !_expanded &&
        !_userToggled &&
        widget.reasoning.isNotEmpty) {
      // 思考刚结束且用户未手动展开/折叠：保留 5 行预览窗继续平滑排空尾部堆积行，
      // 排空完成后根据末尾内容停留 1.5s~2.5s 再自动收起。
      _postStreamHoldTimer?.cancel();
      _postStreamHoldTimer = null;
      _holdingPostStreamPeek = true;
    } else if (widget.reasoning.isEmpty && _holdingPostStreamPeek) {
      _cancelPostStreamHold();
    }
    _syncTicker();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _postStreamHoldTimer?.cancel();
    _clock.dispose();
    super.dispose();
  }

  void _cancelPostStreamHold() {
    _postStreamHoldTimer?.cancel();
    _postStreamHoldTimer = null;
    _holdingPostStreamPeek = false;
  }

  void _handleLivePreviewSettled(String visibleTail) {
    if (!mounted || !_holdingPostStreamPeek || widget.streaming) return;
    _postStreamHoldTimer?.cancel();
    final holdDuration = computeThinkingPostStreamHold(visibleTail);
    _postStreamHoldTimer = Timer(holdDuration, () {
      _postStreamHoldTimer = null;
      if (!mounted || !_holdingPostStreamPeek) return;
      setState(() => _holdingPostStreamPeek = false);
    });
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
    _postStreamHoldTimer?.cancel();
    _postStreamHoldTimer = null;
    setState(() {
      _holdingPostStreamPeek = false;
      _expanded = !_expanded;
      _userToggled = true;
    });
    updateKeepAlive();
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

    final hasReasoning = widget.reasoning.isNotEmpty;
    final showLivePeek =
        (widget.streaming || _holdingPostStreamPeek) &&
        !_expanded &&
        !_userToggled &&
        hasReasoning;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          key: _headerKey,
          button: hasReasoning,
          expanded: _expanded,
          child: InkWell(
            borderRadius: AppRadius.tagAll,
            onTap: hasReasoning ? _toggle : null,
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
                      opacity: hasReasoning ? 1 : 0,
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
            onTap: _toggle,
            onFinishSettled: _handleLivePreviewSettled,
          ),
        ),
        QiaoyueCollapsible.toolBody(
          expanded: _expanded,
          builder: (context) => ExpandedThinkingBody(
            reasoning: widget.reasoning,
            streaming: widget.streaming,
            expanded: _expanded,
          ),
        ),
      ],
    );
  }
}

/// 展开后的可滚动思考全文容器（供独立思考行与阶段抬头思考区共享）。
///
/// 展开或流式增长时在跟随态自动贴底；用户手动上滑即暂停跟随，滑回底部恢复；
/// 到顶或到底继续拖动时将多余位移交还外层消息列表。
class ExpandedThinkingBody extends StatefulWidget {
  const ExpandedThinkingBody({
    required this.reasoning,
    required this.streaming,
    required this.expanded,
    this.maxHeight = 180.0,
    this.textStyle,
    this.padding = const EdgeInsets.only(top: 2, bottom: 8),
    super.key,
  });

  final String reasoning;
  final bool streaming;
  final bool expanded;
  final double maxHeight;
  final TextStyle? textStyle;
  final EdgeInsetsGeometry padding;

  @override
  State<ExpandedThinkingBody> createState() => _ExpandedThinkingBodyState();
}

class _ExpandedThinkingBodyState extends State<ExpandedThinkingBody> {
  static const _windowThreshold = 6000;
  static const _streamingWindow = 2000;
  static const _chunkThreshold = 4000;
  static const _targetChunkSize = 1000;

  final _innerController = ScrollController();
  bool _followInner = true;
  String? _cachedChunkSource;
  List<String>? _cachedChunks;

  String get _renderedReasoning {
    final text = widget.reasoning;
    if (!widget.streaming || text.length <= _windowThreshold) return text;
    return '…${text.substring(text.length - _streamingWindow)}';
  }

  /// 超长思考文本按段落/换行拆分为约 1000 字的轻量分块，由 ListView.builder 按需构建，
  /// 避免 50K+ 字符一次性构建巨型 TextPainter 阻塞主线程。
  List<String> _chunksFor(String text) {
    if (identical(_cachedChunkSource, text) && _cachedChunks != null) {
      return _cachedChunks!;
    }
    final chunks = <String>[];
    var start = 0;
    final len = text.length;
    while (start < len) {
      var end = math.min(len, start + _targetChunkSize);
      if (end < len) {
        final nl = text.lastIndexOf('\n', end);
        if (nl > start + _targetChunkSize ~/ 3) {
          end = nl + 1;
        } else if ((text.codeUnitAt(end) & 0xFC00) == 0xDC00) {
          end++;
        }
      }
      chunks.add(text.substring(start, end));
      start = end;
    }
    _cachedChunkSource = text;
    _cachedChunks = chunks;
    return chunks;
  }

  @override
  void initState() {
    super.initState();
    if (widget.expanded) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollInnerToEnd());
    }
  }

  @override
  void didUpdateWidget(covariant ExpandedThinkingBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.expanded && !oldWidget.expanded) {
      _followInner = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollInnerToEnd());
    } else if (widget.expanded &&
        _followInner &&
        (widget.reasoning != oldWidget.reasoning ||
            widget.streaming != oldWidget.streaming)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollInnerToEnd());
    }
  }

  void _scrollInnerToEnd() {
    if (!mounted ||
        !widget.expanded ||
        !_followInner ||
        !_innerController.hasClients) {
      return;
    }
    final pos = _innerController.position;
    if (!pos.hasContentDimensions) return;
    _innerController.jumpTo(pos.maxScrollExtent);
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

  @override
  void dispose() {
    _innerController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final style =
        widget.textStyle ??
        TextStyle(fontSize: 12, height: 19 / 12, color: qy.ink2);
    final text = _renderedReasoning;
    final useVirtualChunks = !widget.streaming && text.length > _chunkThreshold;

    final Widget scrollChild;
    if (useVirtualChunks) {
      final chunks = _chunksFor(text);
      scrollChild = SizedBox(
        height: widget.maxHeight,
        child: ListView.builder(
          controller: _innerController,
          primary: false,
          addAutomaticKeepAlives: false,
          itemCount: chunks.length,
          itemBuilder: (context, index) => Text(chunks[index], style: style),
        ),
      );
    } else {
      scrollChild = ConstrainedBox(
        constraints: BoxConstraints(maxHeight: widget.maxHeight),
        child: SingleChildScrollView(
          controller: _innerController,
          primary: false,
          child: SizedBox(
            width: double.infinity,
            child: Text(text, style: style),
          ),
        ),
      );
    }

    return Padding(
      padding: widget.padding,
      child: NotificationListener<ScrollNotification>(
        onNotification: _onInnerScroll,
        child: scrollChild,
      ),
    );
  }
}
