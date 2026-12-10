import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/qiaoyue_colors.dart';

export 'live_thinking_window.dart';

/// 巧月消息编排折展容器：对标原型 `.fd` / `.sec` / `.cl` / `.cl.tpw` / `.bd` 的临界阻尼高度与透明度过渡。
///
/// 输入：展开态 [expanded]、延迟构建子树的 [builder]、可选收起延迟 [collapseDelay]（用于窗口挤出两拍收起）
/// 与收起完成回调 [onCollapsed]。
/// 输出：零超调高度裁切 + 透明度过渡；收起静止后彻底 `Offstage` 并屏蔽焦点、语义与命中。
/// 副作用：维护高度、透明度两个 `AnimationController` 与延迟收起定时器，响应系统「减少动画」偏好。
class QiaoyueCollapsible extends StatefulWidget {
  const QiaoyueCollapsible({
    required this.expanded,
    required this.builder,
    super.key,
    this.duration = AppMotion.collapseSub,
    this.fadeDuration = AppMotion.collapseSubFade,
    this.curve,
    this.collapseDelay = Duration.zero,
    this.animateOnMount = false,
    this.maintainState = true,
    this.notifyIfMountedCollapsed = false,
    this.onCollapsed,
  });

  /// 区块收段 / 展开（440ms 临界阻尼 + 260ms 透明度，对应 `.sec` / `.sec.fold`）。
  const QiaoyueCollapsible.section({
    required this.expanded,
    required this.builder,
    super.key,
    this.animateOnMount = false,
    this.maintainState = false,
    this.collapseDelay = Duration.zero,
    this.onCollapsed,
  }) : duration = AppMotion.sectionFold,
       fadeDuration = AppMotion.sectionFoldFade,
       curve = null,
       notifyIfMountedCollapsed = false;

  /// 滚动窗口单行折展：入场 440ms 展开 + 300ms 淡入；挤出窗口时延迟 160ms 后整行收起（第二拍）。
  const QiaoyueCollapsible.rollingRow({
    required this.expanded,
    required this.builder,
    super.key,
    this.animateOnMount = false,
    this.maintainState = false,
    this.collapseDelay = AppMotion.rollingRowCollapseDelay,
    this.notifyIfMountedCollapsed = false,
    this.onCollapsed,
  }) : duration = AppMotion.rollingFold,
       fadeDuration = AppMotion.rollingFoldFade,
       curve = AppMotion.rollingCurve;

  /// 滚动窗口详情 / 针脚区折展：440ms cubic-bezier(.2,.8,.2,1) + 300ms ease-out（第一拍，零延迟）。
  const QiaoyueCollapsible.rollingPanel({
    required this.expanded,
    required this.builder,
    super.key,
    this.animateOnMount = false,
    this.maintainState = true,
    this.onCollapsed,
  }) : duration = AppMotion.rollingFold,
       fadeDuration = AppMotion.rollingFoldFade,
       curve = AppMotion.rollingCurve,
       collapseDelay = Duration.zero,
       notifyIfMountedCollapsed = false;

  /// 思考五行流式预览窗（460ms 临界阻尼 + 320ms 透明度，对应 `.cl.tpw`）。
  const QiaoyueCollapsible.thinkingPreview({
    required this.expanded,
    required this.builder,
    super.key,
    this.animateOnMount = false,
    this.maintainState = false,
    this.onCollapsed,
  }) : duration = AppMotion.thinkingPreviewCollapse,
       fadeDuration = AppMotion.thinkingPreviewFade,
       curve = null,
       collapseDelay = Duration.zero,
       notifyIfMountedCollapsed = false;

  /// 工具卡片正文区（360ms 临界阻尼 + 220ms 透明度，对应 `.bd`）。
  const QiaoyueCollapsible.toolBody({
    required this.expanded,
    required this.builder,
    super.key,
    this.animateOnMount = false,
    this.maintainState = true,
    this.onCollapsed,
  }) : duration = AppMotion.toolCardBody,
       fadeDuration = AppMotion.toolCardBodyFade,
       curve = null,
       collapseDelay = Duration.zero,
       notifyIfMountedCollapsed = false;

  final bool expanded;
  final WidgetBuilder builder;
  final Duration duration;
  final Duration fadeDuration;
  final Curve? curve;

  /// 由展开转为收起前的等待时长（用于滚动窗口挤出时先合详情、160ms 后再收整行）。
  final Duration collapseDelay;

  /// 为 true 且初始即展开时，从 0 高度顺滑长出（对应 `.rw` / 动态显现子块）。
  final bool animateOnMount;

  /// 收起结束后是否保留子树状态；历史已折叠段设为 false 以零开销惰性构建。
  final bool maintainState;

  /// 首次挂载即处于 `expanded == false` 时，是否在帧后补发一次 [onCollapsed]。
  /// 用于退场队列的兜底回收，避免未曾展开挂载过的条目因无动画状态变化而永久滞留。
  final bool notifyIfMountedCollapsed;

  /// 收起动画完全落地后的回调（便于上层裁剪已收起行，保持活跃树 O(W)）。
  final VoidCallback? onCollapsed;

  @override
  State<QiaoyueCollapsible> createState() => _QiaoyueCollapsibleState();
}

class _QiaoyueCollapsibleState extends State<QiaoyueCollapsible>
    with TickerProviderStateMixin {
  // 两个控制器的值直接就是可见的高度系数与透明度：展开、收起都用 animateTo / animateBack
  // 把曲线沿正向时间套到「当前值 → 目标值」上（与原型 CSS transition 语义一致）。
  // 若改用 reverse() 再 transform(value)，减速弹簧会被倒放成先慢后快，收起前约 200ms 几乎不动；
  // 中途反向时也从当前值续接，既不跳变，也不会落到曲线平缓的尾段而起手停滞。
  late final AnimationController _size = AnimationController(
    vsync: this,
    duration: widget.duration,
    reverseDuration: widget.duration,
    value: _initialValue,
  );
  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: widget.fadeDuration,
    reverseDuration: widget.fadeDuration,
    value: _initialValue,
  );
  late final Listenable _motion = Listenable.merge([_size, _fade]);
  late bool _mountedChild = widget.expanded;
  Timer? _collapseDelayTimer;
  bool _reduced = false;
  bool _mountStarted = false;
  bool _jumping = false;

  double get _initialValue =>
      widget.expanded && !widget.animateOnMount ? 1.0 : 0.0;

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
    _size.addStatusListener(_handleStatusChanged);
  }

  void _cancelDelay() {
    _collapseDelayTimer?.cancel();
    _collapseDelayTimer = null;
  }

  void _jumpTo(bool expanded) {
    _cancelDelay();
    final value = expanded ? 1.0 : 0.0;
    _jumping = true;
    try {
      _size.value = value;
      _fade.value = value;
    } finally {
      _jumping = false;
    }
  }

  void _animateTo(bool expanded) {
    _cancelDelay();
    if (expanded) {
      _size.animateTo(1.0, curve: _effectiveCurve);
      _fade.animateTo(1.0, curve: Curves.easeOut);
    } else {
      if (_size.value <= 0.0 && _size.status == AnimationStatus.dismissed) {
        _fade.value = 0.0;
        if (!widget.maintainState && _mountedChild) {
          setState(() => _mountedChild = false);
        }
        if (widget.onCollapsed != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && !widget.expanded) widget.onCollapsed?.call();
          });
        }
        return;
      }
      _size.animateBack(0.0, curve: _effectiveCurve);
      _fade.animateBack(0.0, curve: Curves.easeOut);
    }
  }

  void _scheduleCollapse() {
    _cancelDelay();
    if (widget.collapseDelay <= Duration.zero) {
      _animateTo(false);
      return;
    }
    _collapseDelayTimer = Timer(widget.collapseDelay, () {
      _collapseDelayTimer = null;
      if (mounted && !widget.expanded) {
        _animateTo(false);
      }
    });
  }

  void _handleStatusChanged(AnimationStatus status) {
    if (_jumping) return;
    if (status == AnimationStatus.dismissed && !widget.expanded && mounted) {
      if (!widget.maintainState && _mountedChild) {
        setState(() => _mountedChild = false);
      }
      widget.onCollapsed?.call();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = AppMotion.reduce(context);
    if (_reduced) {
      final wasOpen = _size.value > 0;
      final notifyCollapsed =
          !widget.expanded &&
          widget.onCollapsed != null &&
          (wasOpen || (!_mountStarted && widget.notifyIfMountedCollapsed));
      _jumpTo(widget.expanded);
      if (!widget.expanded && !widget.maintainState) {
        _mountedChild = false;
      }
      if (notifyCollapsed) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !widget.expanded) widget.onCollapsed?.call();
        });
      }
      _mountStarted = true;
      return;
    }
    if (!_mountStarted) {
      _mountStarted = true;
      if (widget.expanded && widget.animateOnMount) {
        _mountedChild = true;
        _animateTo(true);
      } else if (!widget.expanded &&
          widget.notifyIfMountedCollapsed &&
          widget.onCollapsed != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !widget.expanded) widget.onCollapsed?.call();
        });
      }
    }
  }

  @override
  void didUpdateWidget(covariant QiaoyueCollapsible oldWidget) {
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
      if (!widget.expanded && !widget.maintainState) {
        _mountedChild = false;
      }
      if (!widget.expanded && widget.onCollapsed != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !widget.expanded) widget.onCollapsed?.call();
        });
      }
    } else if (widget.expanded) {
      _animateTo(true);
    } else {
      _scheduleCollapse();
    }
  }

  @override
  void dispose() {
    _cancelDelay();
    _size
      ..removeStatusListener(_handleStatusChanged)
      ..dispose();
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_mountedChild && !widget.expanded && _size.value <= 0) {
      return const SizedBox.shrink();
    }

    return AnimatedBuilder(
      animation: _motion,
      child: SizedBox(
        width: double.infinity,
        child: _mountedChild
            ? widget.builder(context)
            : const SizedBox.shrink(),
      ),
      builder: (context, child) {
        final hidden = !widget.expanded && _size.value <= 0.001;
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
            : _size.value;
        final opacity = _reduced ? (widget.expanded ? 1.0 : 0.0) : _fade.value;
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

/// 预览限高平滑过渡容器（对应原型 `.cl { transition: max-height .32s cubic-bezier(.2,.8,.2,1) }`）。
///
/// 窗口预览（108dp）↔ 钉住展开（420dp）之间起手即动、末尾缓停；静止或减少动画时零多余 Ticker。
class AnimatedMaxHeightBox extends StatelessWidget {
  const AnimatedMaxHeightBox({
    required this.maxHeight,
    required this.child,
    super.key,
    this.duration = AppMotion.clampResize,
    this.curve = AppMotion.rollingCurve,
  });

  final double maxHeight;
  final Widget child;
  final Duration duration;
  final Curve curve;

  @override
  Widget build(BuildContext context) {
    final reduced = AppMotion.reduce(context);
    if (reduced || duration == Duration.zero) {
      return ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: child,
      );
    }
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: maxHeight),
      duration: duration,
      curve: curve,
      child: child,
      builder: (context, value, inner) => ConstrainedBox(
        constraints: BoxConstraints(maxHeight: value),
        child: inner,
      ),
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
    this.strutStyle,
    this.fadeDuration = AppMotion.tokenFade,
  });

  final String text;
  final TextStyle style;
  final bool streaming;
  final StrutStyle? strutStyle;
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
  static const _settledSegmentChars = 2048;

  Ticker? _ticker;
  // 已稳定前缀分片落盘为固定上限的段列表 + StringBuffer 尾段，避免长流式输出 O(N^2) 重复拷贝整串。
  final List<String> _settledSegments = <String>[];
  final StringBuffer _settledTail = StringBuffer();
  String? _settledTailCache;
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
    }
  }

  void _appendSettled(String text) {
    if (text.isEmpty) return;
    _settledTail.write(text);
    _settledTailCache = null;
    if (_settledTail.length >= _settledSegmentChars) {
      _settledSegments.add(_settledTail.toString());
      _settledTail.clear();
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
      if (_active.isEmpty && _settledSegments.isEmpty && _settledTail.isEmpty) {
        // 此前处于静止直出态，增量到达时先将旧正文记入稳定段以保持拼合一致。
        _appendSettled(_lastText);
      }
      _lastText = widget.text;
      _active.add(_FadeChunk(delta, _clockMs));
      // 合并过早的小片段，防止高频流式推送时 Span 列表无限增长。
      while (_active.length > _maxActiveChunks) {
        _appendSettled(_active.removeAt(0).text);
      }
      _ensureTicker();
    } else {
      _lastText = widget.text;
      _settleAll();
    }
  }

  void _settleAll() {
    _settledSegments.clear();
    _settledTail.clear();
    _settledTailCache = null;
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
      _appendSettled(_active.removeAt(0).text);
    }
    if (_active.isEmpty) {
      _settledSegments.clear();
      _settledTail.clear();
      _settledTailCache = null;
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
      return Text(
        widget.text,
        style: widget.style,
        strutStyle: widget.strutStyle,
      );
    }
    final baseColor = widget.style.color ?? context.qy.ink;
    final fadeMs = _fadeMs;
    final tailText = _settledTail.isNotEmpty
        ? (_settledTailCache ??= _settledTail.toString())
        : null;
    return Text.rich(
      strutStyle: widget.strutStyle,
      TextSpan(
        style: widget.style,
        children: [
          for (final segment in _settledSegments) TextSpan(text: segment),
          if (tailText != null) TextSpan(text: tailText),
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
