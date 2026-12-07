import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/qiaoyue_colors.dart';

/// 巧月消息编排折展容器：对标原型 `.sec` / `.cl` / `.cl.tpw` / `.bd` 的临界阻尼高度与透明度过渡。
///
/// 输入：展开态 [expanded]、延迟构建子树的 [builder] 与临界弹簧/透明度时长配置。
/// 输出：零超调 `SizeTransition` + `FadeTransition`；收起静止后彻底 `Offstage` 并屏蔽焦点、语义与命中。
/// 副作用：维护单个 `AnimationController`，响应系统「减少动画」偏好。
class QiaoyueCollapsible extends StatefulWidget {
  const QiaoyueCollapsible({
    required this.expanded,
    required this.builder,
    super.key,
    this.duration = AppMotion.collapseSub,
    this.fadeDuration = AppMotion.collapseSubFade,
    this.curve,
    this.animateOnMount = false,
    this.maintainState = true,
  });

  /// 区块收段 / 展开（440ms 临界阻尼 + 260ms 透明度，对应 `.sec` / `.sec.fold`）。
  const QiaoyueCollapsible.section({
    required this.expanded,
    required this.builder,
    super.key,
    this.animateOnMount = false,
    this.maintainState = false,
  }) : duration = AppMotion.sectionFold,
       fadeDuration = AppMotion.sectionFoldFade,
       curve = null;

  /// 思考三行流式预览窗（460ms 临界阻尼 + 320ms 透明度，对应 `.cl.tpw`）。
  const QiaoyueCollapsible.thinkingPreview({
    required this.expanded,
    required this.builder,
    super.key,
    this.animateOnMount = false,
    this.maintainState = false,
  }) : duration = AppMotion.thinkingPreviewCollapse,
       fadeDuration = AppMotion.thinkingPreviewFade,
       curve = null;

  /// 工具卡片正文区（360ms 临界阻尼 + 220ms 透明度，对应 `.bd`）。
  const QiaoyueCollapsible.toolBody({
    required this.expanded,
    required this.builder,
    super.key,
    this.animateOnMount = false,
    this.maintainState = true,
  }) : duration = AppMotion.toolCardBody,
       fadeDuration = AppMotion.toolCardBodyFade,
       curve = null;

  final bool expanded;
  final WidgetBuilder builder;
  final Duration duration;
  final Duration fadeDuration;
  final Curve? curve;

  /// 为 true 且初始即展开时，从 0 高度顺滑长出（对应 `.rw` / 动态显现子块）。
  final bool animateOnMount;

  /// 收起结束后是否保留子树状态；历史已折叠段设为 false 以零开销惰性构建。
  final bool maintainState;

  @override
  State<QiaoyueCollapsible> createState() => _QiaoyueCollapsibleState();
}

class _QiaoyueCollapsibleState extends State<QiaoyueCollapsible>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.duration,
    reverseDuration: widget.duration,
    value: widget.expanded && !widget.animateOnMount ? 1.0 : 0.0,
  );
  late bool _mountedChild = widget.expanded;
  bool _reduced = false;
  bool _mountStarted = false;

  Curve get _effectiveCurve {
    if (widget.curve != null) return widget.curve!;
    final ms = widget.duration.inMilliseconds;
    if (ms == AppMotion.sectionFold.inMilliseconds) {
      return AppMotion.sectionFoldCurve;
    }
    if (ms == AppMotion.thinkingPreviewCollapse.inMilliseconds) {
      return AppMotion.thinkingPreviewCurve;
    }
    if (ms == AppMotion.toolCardBody.inMilliseconds) {
      return AppMotion.toolCardBodyCurve;
    }
    return AppMotion.collapseSubCurve;
  }

  @override
  void initState() {
    super.initState();
    _controller.addStatusListener(_handleStatusChanged);
  }

  void _handleStatusChanged(AnimationStatus status) {
    if (status == AnimationStatus.dismissed &&
        !widget.expanded &&
        !widget.maintainState &&
        _mountedChild &&
        mounted) {
      setState(() => _mountedChild = false);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = AppMotion.reduce(context);
    if (_reduced) {
      _controller.value = widget.expanded ? 1.0 : 0.0;
      if (!widget.expanded && !widget.maintainState) {
        _mountedChild = false;
      }
      _mountStarted = true;
      return;
    }
    if (!_mountStarted) {
      _mountStarted = true;
      if (widget.expanded && widget.animateOnMount) {
        _mountedChild = true;
        _controller.forward();
      }
    }
  }

  @override
  void didUpdateWidget(covariant QiaoyueCollapsible oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.duration != oldWidget.duration) {
      _controller
        ..duration = widget.duration
        ..reverseDuration = widget.duration;
    }
    if (widget.expanded) {
      _mountedChild = true;
    }
    if (widget.expanded == oldWidget.expanded) return;
    if (_reduced) {
      _controller.value = widget.expanded ? 1.0 : 0.0;
      if (!widget.expanded && !widget.maintainState) {
        _mountedChild = false;
      }
    } else if (widget.expanded) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  void dispose() {
    _controller
      ..removeStatusListener(_handleStatusChanged)
      ..dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_mountedChild && !widget.expanded && _controller.value <= 0) {
      return const SizedBox.shrink();
    }
    final sizeCurve = _effectiveCurve;
    final fadeFrac =
        (widget.fadeDuration.inMilliseconds /
                math.max(1, widget.duration.inMilliseconds))
            .clamp(0.15, 1.0);

    return AnimatedBuilder(
      animation: _controller,
      child: SizedBox(
        width: double.infinity,
        child: _mountedChild
            ? widget.builder(context)
            : const SizedBox.shrink(),
      ),
      builder: (context, child) {
        final raw = _controller.value;
        final hidden = !widget.expanded && raw <= 0.001;
        if (hidden) {
          return Offstage(
            offstage: true,
            child: TickerMode(
              enabled: false,
              child: ExcludeSemantics(child: child!),
            ),
          );
        }
        final sizeFactor = _reduced
            ? (widget.expanded ? 1.0 : 0.0)
            : sizeCurve.transform(raw).clamp(0.0, 1.0);
        final opacity = _reduced
            ? (widget.expanded ? 1.0 : 0.0)
            : Curves.easeOut.transform((raw / fadeFrac).clamp(0.0, 1.0));
        return IgnorePointer(
          ignoring: !widget.expanded,
          child: ExcludeFocus(
            excluding: !widget.expanded,
            child: ExcludeSemantics(
              excluding: !widget.expanded,
              child: ClipRect(
                child: Align(
                  alignment: Alignment.topCenter,
                  heightFactor: sizeFactor,
                  child: Opacity(opacity: opacity, child: child),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 流式词元柔和淡入文本（对标原型 `.tk { animation: fade .32s ease-out both }`）。
///
/// 使用单个 Ticker 仅在新增量到达后 320ms 内驱动透明度过渡，已稳定前缀自动合并为单段 TextSpan，
/// 静止态与减少动画下退化为普通 Text，零多余动画开销。
class StreamingFadeText extends StatefulWidget {
  const StreamingFadeText({
    required this.text,
    required this.style,
    required this.streaming,
    super.key,
    this.fadeDuration = AppMotion.tokenFade,
  });

  final String text;
  final TextStyle style;
  final bool streaming;
  final Duration fadeDuration;

  @override
  State<StreamingFadeText> createState() => _StreamingFadeTextState();
}

class _FadeChunk {
  const _FadeChunk(this.text, this.startMs);

  final String text;
  final int startMs;
}

class _StreamingFadeTextState extends State<StreamingFadeText>
    with SingleTickerProviderStateMixin {
  static const _maxActiveChunks = 24;

  Ticker? _ticker;
  String _settled = '';
  String _lastText = '';
  final List<_FadeChunk> _active = <_FadeChunk>[];
  int _clockMs = 0;
  bool _reduced = false;

  int get _fadeMs => math.max(1, widget.fadeDuration.inMilliseconds);

  @override
  void initState() {
    super.initState();
    _lastText = widget.text;
    if (widget.streaming && widget.text.isNotEmpty) {
      _active.add(_FadeChunk(widget.text, 0));
    } else {
      _settled = widget.text;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = AppMotion.reduce(context);
    if (_reduced || !TickerMode.valuesOf(context).enabled) {
      _settleAll();
    } else if (_active.isNotEmpty) {
      _ensureTicker();
    }
  }

  @override
  void didUpdateWidget(covariant StreamingFadeText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_reduced || !widget.streaming) {
      if (widget.text != _lastText || _active.isNotEmpty) {
        _lastText = widget.text;
        _settleAll();
      }
      return;
    }
    if (widget.text == _lastText) return;
    if (widget.text.startsWith(_lastText) &&
        widget.text.length > _lastText.length) {
      final delta = widget.text.substring(_lastText.length);
      _lastText = widget.text;
      _active.add(_FadeChunk(delta, _clockMs));
      // 合并过早的小片段，防止高频流式推送时 Span 列表无限增长。
      while (_active.length > _maxActiveChunks) {
        _settled += _active.removeAt(0).text;
      }
      _ensureTicker();
    } else {
      _lastText = widget.text;
      _settleAll();
    }
  }

  void _settleAll() {
    _settled = _lastText;
    _active.clear();
    _ticker?.stop();
  }

  void _ensureTicker() {
    if (_reduced || !mounted || !TickerMode.valuesOf(context).enabled) return;
    _ticker ??= createTicker(_onTick);
    if (!_ticker!.isActive) {
      _clockMs = 0;
      for (var i = 0; i < _active.length; i++) {
        _active[i] = _FadeChunk(_active[i].text, 0);
      }
      _ticker!.start();
    }
  }

  void _onTick(Duration elapsed) {
    if (!mounted) return;
    _clockMs = elapsed.inMilliseconds;
    final fadeMs = _fadeMs;
    while (_active.isNotEmpty && _clockMs - _active.first.startMs >= fadeMs) {
      _settled += _active.removeAt(0).text;
    }
    if (_active.isEmpty) {
      _ticker?.stop();
    }
    setState(() {});
  }

  @override
  void dispose() {
    _ticker?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_active.isEmpty || _reduced) {
      return Text(widget.text, style: widget.style);
    }
    final baseColor = widget.style.color ?? context.qy.ink;
    final fadeMs = _fadeMs;
    return Text.rich(
      TextSpan(
        style: widget.style,
        children: [
          if (_settled.isNotEmpty) TextSpan(text: _settled),
          for (final chunk in _active)
            TextSpan(
              text: chunk.text,
              style: widget.style.copyWith(
                color: baseColor.withValues(
                  alpha:
                      baseColor.a *
                      Curves.easeOut.transform(
                        ((_clockMs - chunk.startMs) / fadeMs).clamp(0.0, 1.0),
                      ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 巧月思考实时三行滚动视窗（对标原型 `.tp` + `followStep` + `[data-f]` 顶缘淡出遮罩）。
///
/// 思考进行中自动展示 3 行固定高度窗口（默认 `60dp`，随系统字号等比缩放）；
/// 新文本流入时按帧指数插值平滑上滚（等效 60fps 下 0.14 阻尼系数），滚动后顶缘叠加 20dp 柔光遮罩。
class LiveThinkingWindow extends StatefulWidget {
  const LiveThinkingWindow({
    required this.text,
    required this.streaming,
    super.key,
  });

  final String text;
  final bool streaming;

  @override
  State<LiveThinkingWindow> createState() => _LiveThinkingWindowState();
}

class _LiveThinkingWindowState extends State<LiveThinkingWindow>
    with SingleTickerProviderStateMixin {
  static const _tailThreshold = 4200;
  static const _tailKeep = 2400;

  final _scrollController = ScrollController();
  Ticker? _ticker;
  Duration? _lastElapsed;
  bool _showTopFade = false;
  bool _reduced = false;

  String get _displayText {
    final raw = widget.text;
    if (raw.length <= _tailThreshold) return raw;
    return '…${raw.substring(raw.length - _tailKeep)}';
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = AppMotion.reduce(context);
    _syncScrollLoop();
  }

  @override
  void didUpdateWidget(covariant LiveThinkingWindow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text != oldWidget.text ||
        widget.streaming != oldWidget.streaming) {
      _syncScrollLoop();
    }
  }

  void _syncScrollLoop() {
    if (!mounted) return;
    if (_reduced || !TickerMode.valuesOf(context).enabled) {
      _ticker?.stop();
      _lastElapsed = null;
      WidgetsBinding.instance.addPostFrameCallback((_) => _jumpToBottom());
      return;
    }
    if (!widget.streaming) {
      _ticker?.stop();
      _lastElapsed = null;
      return;
    }
    _ticker ??= createTicker(_onTick);
    if (!_ticker!.isActive) {
      _lastElapsed = null;
      _ticker!.start();
    }
  }

  void _jumpToBottom() {
    if (!mounted || !_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (!pos.hasContentDimensions) return;
    if ((pos.maxScrollExtent - pos.pixels).abs() > 0.5) {
      pos.jumpTo(pos.maxScrollExtent);
    }
    final faded = pos.pixels > 1.0;
    if (faded != _showTopFade) {
      setState(() => _showTopFade = faded);
    }
  }

  void _onTick(Duration elapsed) {
    if (!mounted || !_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (!pos.hasContentDimensions) return;
    final dtSec = _lastElapsed == null
        ? (1 / 60)
        : ((elapsed - _lastElapsed!).inMicroseconds / 1000000.0).clamp(
            0.001,
            0.05,
          );
    _lastElapsed = elapsed;

    final diff = pos.maxScrollExtent - pos.pixels;
    if (diff > 0.5) {
      // 帧率无关指数插值（60Hz 下严格等于原型 d * 0.14）。
      final factor = 1.0 - math.pow(1.0 - 0.14, dtSec * 60.0);
      final step = diff < 1.5 ? diff : diff * factor;
      pos.jumpTo((pos.pixels + step).clamp(0.0, pos.maxScrollExtent));
    } else if (!widget.streaming) {
      _ticker?.stop();
    }

    final faded = pos.pixels > 1.0;
    if (faded != _showTopFade) {
      setState(() => _showTopFade = faded);
    }
  }

  @override
  void dispose() {
    _ticker?.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final scaler = MediaQuery.textScalerOf(context);
    final lineHeight = scaler.scale(13) * (20 / 13);
    final windowHeight = (lineHeight * 3).ceilToDouble();

    final content = SizedBox(
      height: windowHeight,
      width: double.infinity,
      child: SingleChildScrollView(
        controller: _scrollController,
        physics: const NeverScrollableScrollPhysics(),
        primary: false,
        child: StreamingFadeText(
          text: _displayText,
          streaming: widget.streaming,
          style: TextStyle(fontSize: 13, height: 20 / 13, color: qy.ink2),
        ),
      ),
    );

    if (!_showTopFade) {
      return Padding(padding: const EdgeInsets.only(bottom: 6), child: content);
    }

    final fadeStop = (20.0 / math.max(20.0, windowHeight)).clamp(0.05, 0.5);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (bounds) => LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: [0.0, fadeStop, 1.0],
          colors: const [Colors.transparent, Colors.black, Colors.black],
        ).createShader(bounds),
        child: content,
      ),
    );
  }
}
