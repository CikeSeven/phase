/// 巧月思考五行实时预览窗：标题锚定 + 保留末行平滑步进 + 思考结束末尾排空。
///
/// 输入：累计思考正文 [text]、流式状态 [streaming]、最大行数 [maxLines]（默认 5 行）、
/// 是否在窗内展示锚定小节标题 [showHeading]、点按展开回调 [onTap] 与结束后排空完成回调 [onFinishSettled]。
/// 输出：默认最多 5 行高度（100dp，随系统字号等比缩放）；溢出时每次最多步进 `可视行数 - 1` 行，
/// 将旧内容最后一行平滑推至首行继续衔接阅读，并以柔和曲线动画与动静自适应边缘渐隐过渡；
/// 思考结束时先将末尾尚未展示的堆积行平滑滚出，再通过 [onFinishSettled] 通知上层按内容停留 1.5s~2.5s。
/// 副作用：管理单次步进延迟计时器、滚动控制器与边缘渐隐控制器，释放时自动清理。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import 'choreography_primitives.dart' show StreamingFadeText;
import 'thinking_preview_model.dart';

export 'thinking_preview_model.dart';

class LiveThinkingWindow extends StatefulWidget {
  const LiveThinkingWindow({
    required this.text,
    required this.streaming,
    super.key,
    this.maxLines = kDefaultThinkingPreviewLines,
    this.showHeading = true,
    this.bottomPadding = 6.0,
    this.onTap,
    this.onFinishSettled,
  });

  final String text;
  final bool streaming;
  final int maxLines;

  /// 是否在预览窗顶部锚定解析出的小节标题（独立思考行开启；多步编排思考行因标题已在抬头展示而关闭）。
  final bool showHeading;
  final double bottomPadding;
  final VoidCallback? onTap;

  /// 当 [streaming] 由 true 转为 false 且末尾所有堆积行平滑展示完成后触发一次，
  /// 传出末尾可见文本片段供上层计算 1.5s~2.5s 的关闭前停留时长。
  final ValueChanged<String>? onFinishSettled;

  @override
  State<LiveThinkingWindow> createState() => _LiveThinkingWindowState();
}

class _LiveThinkingWindowState extends State<LiveThinkingWindow> {
  final _windowKey = GlobalKey();
  late ThinkingPreviewSlice _slice;
  double _floorLines = 0;
  double _lastLineHeight = 20;
  bool _reduced = false;
  bool _hasStreamedLive = false;
  bool _draining = false;
  int _finishEpoch = 0;
  int _notifiedFinishEpoch = 0;
  bool _heightMeasureScheduled = false;

  @override
  void initState() {
    super.initState();
    _slice = parseActiveThinkingSlice(widget.text);
    _hasStreamedLive = widget.streaming;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = AppMotion.reduce(context);
    _scheduleHeightMeasure();
  }

  @override
  void didUpdateWidget(covariant LiveThinkingWindow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text != oldWidget.text) {
      _slice = parseActiveThinkingSlice(widget.text);
      _scheduleHeightMeasure();
    }
    if (widget.streaming) {
      _hasStreamedLive = true;
      if (_draining) {
        _draining = false;
        _finishEpoch++;
      }
    } else if (oldWidget.streaming && !widget.streaming && _hasStreamedLive) {
      _draining = true;
      _finishEpoch++;
    }
  }

  void _scheduleHeightMeasure() {
    if (_heightMeasureScheduled) return;
    _heightMeasureScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _heightMeasureScheduled = false;
      if (!mounted) return;
      _recordMonotonicHeight();
    });
  }

  /// 记录已到达的最大行高，避免新小节刚切入时窗口高度回缩造成消息流跳动。
  void _recordMonotonicHeight() {
    final renderBox =
        _windowKey.currentContext?.findRenderObject() as RenderBox?;
    if (renderBox == null || !renderBox.hasSize || _lastLineHeight <= 0) return;
    final observedLines = (renderBox.size.height / _lastLineHeight).clamp(
      0.0,
      widget.maxLines.toDouble(),
    );
    if (observedLines > _floorLines + 0.05) {
      setState(() => _floorLines = observedLines);
    }
  }

  void _handleSectionSettled(int epoch, String visibleTail) {
    if (!mounted || !_draining || epoch != _finishEpoch) return;
    if (_notifiedFinishEpoch == epoch) return;
    _notifiedFinishEpoch = epoch;
    _draining = false;
    final fallback = visibleTail.isNotEmpty
        ? visibleTail
        : (_slice.heading ?? '');
    widget.onFinishSettled?.call(fallback);
  }

  String get _effectiveBody {
    if (_slice.body.isNotEmpty) return _slice.body;
    // 无窗内标题且已结束时，若原文仅含一行标题导致正文为空，兜底展示原文避免空白。
    if (!widget.showHeading && !widget.streaming && !_draining) {
      return widget.text;
    }
    return _slice.body;
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final scaler = MediaQuery.textScalerOf(context);
    final lineHeight = scaler.scale(13) * (20 / 13);
    _lastLineHeight = lineHeight;

    final maxLines = math.max(1, widget.maxLines);
    final maxWindowHeight = (lineHeight * maxLines).ceilToDouble();
    final hasHeading = widget.showHeading && _slice.heading != null;
    final headingHeight = hasHeading ? lineHeight.ceilToDouble() : 0.0;
    final bodyMaxHeight = math.max(
      lineHeight.ceilToDouble(),
      maxWindowHeight - headingHeight,
    );
    final visibleBodyLines = math.max(1, (bodyMaxHeight / lineHeight).round());
    final floorHeight = (_floorLines * lineHeight).clamp(0.0, maxWindowHeight);
    final bodyMinHeight = math.max(0.0, floorHeight - headingHeight);

    final sectionKey = ValueKey<int>(_slice.sectionIndex);
    final bodySection = _ThinkingSectionViewport(
      key: sectionKey,
      body: _effectiveBody,
      streaming: widget.streaming,
      draining: _draining,
      finishEpoch: _finishEpoch,
      lineHeight: lineHeight,
      visibleLines: visibleBodyLines,
      minHeight: bodyMinHeight,
      maxHeight: bodyMaxHeight,
      textColor: qy.ink2,
      onDrainSettled: _handleSectionSettled,
    );

    // 切换思考小节时使用平滑上滑与渐隐过渡，避免旧正文瞬间清空替换；
    // 出场分支按正向时间求值（motion.md §1），保证首帧即动且不与入场冲突。
    final Widget animatedBody = ClipRect(
      child: AnimatedSwitcher(
        duration: _reduced ? Duration.zero : AppMotion.thinkingSectionSwitch,
        reverseDuration: _reduced
            ? Duration.zero
            : AppMotion.thinkingSectionSwitch,
        switchInCurve: Curves.linear,
        switchOutCurve: Curves.linear,
        layoutBuilder: (currentChild, previousChildren) => Stack(
          alignment: Alignment.topLeft,
          children: [...previousChildren, ?currentChild],
        ),
        transitionBuilder: (child, animation) {
          if (_reduced) return child;
          final isEntering = child.key == sectionKey;
          final slideDistance = lineHeight * 0.75;
          return AnimatedBuilder(
            animation: animation,
            child: child,
            builder: (context, inner) {
              if (isEntering) {
                final t = AppMotion.thinkingStepCurve.transform(
                  animation.value,
                );
                final opacity = Curves.easeOut.transform(animation.value);
                return Opacity(
                  opacity: opacity,
                  child: Transform.translate(
                    offset: Offset(0, (1.0 - t) * slideDistance),
                    child: inner,
                  ),
                );
              }
              final outProgress = (1.0 - animation.value).clamp(0.0, 1.0);
              final outT = AppMotion.thinkingStepCurve.transform(outProgress);
              final opacity = (1.0 - Curves.easeOut.transform(outProgress))
                  .clamp(0.0, 1.0);
              return Opacity(
                opacity: opacity,
                child: Transform.translate(
                  offset: Offset(0, -outT * slideDistance),
                  child: inner,
                ),
              );
            },
          );
        },
        child: bodySection,
      ),
    );

    Widget window = SizedBox(
      key: _windowKey,
      width: double.infinity,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (hasHeading)
            SizedBox(
              height: headingHeight,
              child: AnimatedSwitcher(
                duration: _reduced ? Duration.zero : AppMotion.lineColorFade,
                switchInCurve: Curves.easeOut,
                switchOutCurve: Curves.easeIn,
                layoutBuilder: (currentChild, previousChildren) => Stack(
                  alignment: Alignment.centerLeft,
                  children: [...previousChildren, ?currentChild],
                ),
                child: Text(
                  _slice.heading!,
                  key: ValueKey('thinking-heading-${_slice.sectionIndex}'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  strutStyle: const StrutStyle(
                    fontSize: 13,
                    height: 20 / 13,
                    forceStrutHeight: true,
                  ),
                  style: TextStyle(
                    fontSize: 13,
                    height: 20 / 13,
                    fontWeight: FontWeight.w500,
                    color: qy.ink3,
                  ),
                ),
              ),
            ),
          animatedBody,
        ],
      ),
    );

    if (widget.onTap != null) {
      window = Semantics(
        button: true,
        label: '展开完整思考内容',
        child: InkWell(
          borderRadius: AppRadius.tagAll,
          onTap: widget.onTap,
          child: window,
        ),
      );
    }

    if (widget.bottomPadding <= 0) return window;
    return Padding(
      padding: EdgeInsets.only(bottom: widget.bottomPadding),
      child: window,
    );
  }
}

/// 单个思考小节的可步进滚动视口（每节持有独立 ScrollController，避免切节动画期间控制器冲突）。
class _ThinkingSectionViewport extends StatefulWidget {
  const _ThinkingSectionViewport({
    required this.body,
    required this.streaming,
    required this.draining,
    required this.finishEpoch,
    required this.lineHeight,
    required this.visibleLines,
    required this.minHeight,
    required this.maxHeight,
    required this.textColor,
    required this.onDrainSettled,
    super.key,
  });

  final String body;
  final bool streaming;
  final bool draining;
  final int finishEpoch;
  final double lineHeight;
  final int visibleLines;
  final double minHeight;
  final double maxHeight;
  final Color textColor;
  final void Function(int epoch, String visibleTail) onDrainSettled;

  @override
  State<_ThinkingSectionViewport> createState() =>
      _ThinkingSectionViewportState();
}

class _ThinkingSectionViewportState extends State<_ThinkingSectionViewport>
    with SingleTickerProviderStateMixin {
  static const int _staticTailThreshold = 4200;
  static const int _staticTailKeep = 2400;
  static const int _liveTailThreshold = 3200;
  static const int _liveTailKeep = 1600;
  static const int _maxDrainSteps = 3;

  final _scrollController = ScrollController();
  final _bodySubtreeKey = GlobalKey();
  late final AnimationController _scrollMaskController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 90),
    reverseDuration: const Duration(milliseconds: 150),
  );

  Timer? _stepTimer;
  int _trimOffset = 0;
  int _stepEpoch = 0;
  int _drainStepsDone = 0;
  double _drainedLinesAfterStop = 0;
  bool _isStepping = false;
  bool _hasScrolled = false;
  bool _hasMoreBelow = false;
  bool _reduced = false;
  bool _postFrameScheduled = false;
  bool _settledNotified = false;

  @override
  void initState() {
    super.initState();
    _trimOffset = _initialTrimOffset(
      widget.body,
      live: widget.streaming || widget.draining,
    );
    _scrollController.addListener(_syncScrollVisuals);
  }

  String get _displayedBody {
    final body = widget.body;
    if (_trimOffset <= 0 || _trimOffset >= body.length) return body;
    return '…${body.substring(_trimOffset)}';
  }

  int _initialTrimOffset(String body, {required bool live}) {
    final threshold = live ? _liveTailThreshold : _staticTailThreshold;
    final keep = live ? _liveTailKeep : _staticTailKeep;
    if (body.length <= threshold) return 0;
    return _safeTailOffset(body, body.length - keep);
  }

  /// 对齐到安全字符边界（优先行首），避免截断 UTF-16 代理对或半行文字。
  int _safeTailOffset(String text, int start) {
    var idx = start.clamp(0, text.length);
    if (idx > 0 && idx < text.length) {
      final unit = text.codeUnitAt(idx);
      if ((unit & 0xFC00) == 0xDC00) idx++;
    }
    final nextNewline = text.indexOf('\n', idx);
    if (nextNewline >= 0 && nextNewline - idx <= 120) {
      idx = nextNewline + 1;
    }
    return idx.clamp(0, text.length);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = AppMotion.reduce(context);
    if (_reduced && _scrollMaskController.value != 0) {
      _scrollMaskController.value = 0;
    }
    _scheduleOverflowCheck();
  }

  @override
  void didUpdateWidget(covariant _ThinkingSectionViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.body != oldWidget.body) {
      if (_trimOffset > widget.body.length) {
        _trimOffset = _initialTrimOffset(
          widget.body,
          live: widget.streaming || widget.draining,
        );
      }
      _scheduleOverflowCheck();
    }
    if (widget.streaming && !oldWidget.streaming) {
      _drainStepsDone = 0;
      _drainedLinesAfterStop = 0;
      _settledNotified = false;
      _scheduleOverflowCheck();
    } else if (widget.draining &&
        (!oldWidget.draining || widget.finishEpoch != oldWidget.finishEpoch)) {
      _drainStepsDone = 0;
      _drainedLinesAfterStop = 0;
      _settledNotified = false;
      // 取消尚未触发的常规阅读停留，使末尾堆积行尽快平滑滚出（不打断已在滑行的动画）。
      _stepTimer?.cancel();
      _stepTimer = null;
      _scheduleOverflowCheck();
    } else if (widget.lineHeight != oldWidget.lineHeight ||
        widget.maxHeight != oldWidget.maxHeight) {
      _scheduleOverflowCheck();
    }
  }

  void _cancelPendingStep() {
    _stepEpoch++;
    _stepTimer?.cancel();
    _stepTimer = null;
    _setStepping(false);
  }

  void _setStepping(bool value) {
    if (_isStepping == value) return;
    _isStepping = value;
    if (_reduced || !mounted || !TickerMode.valuesOf(context).enabled) {
      _scrollMaskController.value = 0;
      return;
    }
    if (value) {
      _scrollMaskController.animateTo(1.0, curve: Curves.easeOut);
    } else {
      // 退场沿正向时间起手即淡（motion.md §1）。
      _scrollMaskController.animateBack(0.0, curve: Curves.easeOut);
    }
  }

  void _scheduleOverflowCheck() {
    if (_postFrameScheduled) return;
    _postFrameScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _postFrameScheduled = false;
      if (!mounted) return;
      _checkOverflow();
    });
  }

  void _syncScrollVisuals() {
    if (!mounted || !_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (!pos.hasContentDimensions) return;
    final scrolled = pos.pixels > 1.0;
    final moreBelow = pos.maxScrollExtent - pos.pixels > 1.0;
    if (scrolled != _hasScrolled || moreBelow != _hasMoreBelow) {
      setState(() {
        _hasScrolled = scrolled;
        _hasMoreBelow = moreBelow;
      });
    }
  }

  void _notifyDrainSettled() {
    if (_settledNotified || !widget.draining) return;
    _settledNotified = true;
    final tail = extractThinkingHoldTail(
      body: _displayedBody,
      visibleLines: widget.visibleLines,
      hasScrolled: _hasScrolled,
      drainedLinesAfterStop: _drainedLinesAfterStop,
    );
    widget.onDrainSettled(widget.finishEpoch, tail);
  }

  void _checkOverflow() {
    if (!mounted || !_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (!pos.hasContentDimensions) return;
    _syncScrollVisuals();

    final tickerEnabled = TickerMode.valuesOf(context).enabled;
    if (_reduced || !tickerEnabled) {
      _cancelPendingStep();
      if ((pos.maxScrollExtent - pos.pixels).abs() > 0.5) {
        pos.jumpTo(pos.maxScrollExtent);
        _syncScrollVisuals();
      }
      if (widget.draining) {
        _notifyDrainSettled();
      }
      return;
    }

    if (!widget.streaming && !widget.draining) {
      _cancelPendingStep();
      if ((pos.maxScrollExtent - pos.pixels).abs() > 0.5) {
        pos.jumpTo(pos.maxScrollExtent);
        _syncScrollVisuals();
      }
      return;
    }

    if (_isStepping) return;

    final overflow = pos.maxScrollExtent - pos.pixels;
    if (widget.draining) {
      if (overflow <= 0.5) {
        _stepTimer?.cancel();
        _stepTimer = null;
        _notifyDrainSettled();
        return;
      }
      if (_drainStepsDone == 0) {
        // 思考刚结束且尾部有堆积行（如末尾 3 行）：立刻平滑滑出，避免延迟感或截断丢失。
        _stepTimer?.cancel();
        _stepTimer = null;
        _animateStep();
      } else {
        _stepTimer ??= Timer(AppMotion.thinkingDrainStepDwell, _performStep);
      }
      return;
    }

    if (overflow > 0.5) {
      final pageStepPx =
          math.max(1, widget.visibleLines - 1) *
          math.max(1.0, widget.lineHeight);
      final dwell = overflow > pageStepPx * 2
          ? AppMotion.thinkingStepDwellCatchUp
          : AppMotion.thinkingStepDwell;
      _stepTimer ??= Timer(dwell, _performStep);
    } else {
      _stepTimer?.cancel();
      _stepTimer = null;
    }
  }

  void _performStep() {
    _stepTimer = null;
    if (!mounted || !_scrollController.hasClients) return;
    if (!widget.streaming && !widget.draining) return;

    // 仅在极端超长无小节单段（> 16000 字）步进边界裁剪前缀，避免主线程排版过重。
    if (widget.streaming &&
        widget.body.length - _trimOffset > _liveTailThreshold) {
      final nextOffset = _safeTailOffset(
        widget.body,
        widget.body.length - _liveTailKeep,
      );
      if (nextOffset > _trimOffset) {
        setState(() => _trimOffset = nextOffset);
        WidgetsBinding.instance.addPostFrameCallback((_) => _animateStep());
        return;
      }
    }
    _animateStep();
  }

  void _animateStep() {
    if (!mounted || !_scrollController.hasClients) return;
    if (!widget.streaming && !widget.draining) return;
    final pos = _scrollController.position;
    if (!pos.hasContentDimensions) return;

    final maxExtent = pos.maxScrollExtent;
    final overflow = maxExtent - pos.pixels;
    if (overflow <= 0.5) {
      if (widget.draining) _notifyDrainSettled();
      return;
    }

    final lineHeight = math.max(1.0, widget.lineHeight);
    final viewport = pos.viewportDimension;
    final visibleLines = viewport > 0
        ? math.max(1, (viewport / lineHeight).round())
        : math.max(1, widget.visibleLines);
    // 每次最多推进 (可视行数 - 1) 行，将旧视口最后一行平滑上移并保留在首行方便衔接阅读。
    final pageStepLines = math.max(1, visibleLines - 1);
    final pageStepPx = pageStepLines * lineHeight;

    final forceFinalDrain =
        widget.draining && _drainStepsDone >= _maxDrainSteps - 1;
    final double stepPx;
    if (forceFinalDrain || overflow <= pageStepPx + 0.5) {
      stepPx = overflow;
    } else {
      final currentRow = (pos.pixels / lineHeight).round();
      final alignedTarget = (currentRow + pageStepLines) * lineHeight;
      stepPx = (alignedTarget - pos.pixels).clamp(lineHeight, overflow);
    }

    final target = (pos.pixels + stepPx).clamp(0.0, maxExtent);
    final actualDelta = target - pos.pixels;
    if (actualDelta <= 0.5) {
      if (widget.draining) _notifyDrainSettled();
      return;
    }

    final linesMoved = actualDelta / lineHeight;
    if (widget.draining) {
      _drainStepsDone++;
      _drainedLinesAfterStop += linesMoved;
    }

    final durationMs = (170 + linesMoved * 35).round().clamp(
      AppMotion.thinkingStepScrollMin.inMilliseconds,
      forceFinalDrain ? 360 : AppMotion.thinkingStepScroll.inMilliseconds,
    );

    final epoch = ++_stepEpoch;
    _setStepping(true);
    unawaited(
      _scrollController
          .animateTo(
            target,
            duration: Duration(milliseconds: durationMs),
            curve: AppMotion.thinkingStepCurve,
          )
          .whenComplete(() {
            if (!mounted || epoch != _stepEpoch) return;
            _setStepping(false);
            _syncScrollVisuals();
            _checkOverflow();
          }),
    );
  }

  @override
  void dispose() {
    _stepTimer?.cancel();
    _scrollMaskController.dispose();
    _scrollController
      ..removeListener(_syncScrollVisuals)
      ..dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 通过 GlobalKey 保持滚动子树身份稳定，避免边缘渐隐显隐切换时重建 Scrollable 中断动画。
    final Widget bodyScroll = KeyedSubtree(
      key: _bodySubtreeKey,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minHeight: widget.minHeight,
          maxHeight: widget.maxHeight,
        ),
        child: SizedBox(
          width: double.infinity,
          child: SingleChildScrollView(
            controller: _scrollController,
            physics: const NeverScrollableScrollPhysics(),
            primary: false,
            child: StreamingFadeText(
              text: _displayedBody,
              streaming: widget.streaming,
              fadeDuration: AppMotion.thinkingTokenFade,
              strutStyle: const StrutStyle(
                fontSize: 13,
                height: 20 / 13,
                forceStrutHeight: true,
              ),
              style: TextStyle(
                fontSize: 13,
                height: 20 / 13,
                color: widget.textColor,
              ),
            ),
          ),
        ),
      ),
    );

    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _scrollMaskController,
        child: bodyScroll,
        builder: (context, child) {
          final mask = _reduced ? 0.0 : _scrollMaskController.value;
          final needTopFade = _hasScrolled || mask > 0.01;
          final needBottomFade = _hasMoreBelow && mask > 0.01;
          if (!needTopFade && !needBottomFade) return child!;

          return ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (bounds) {
              final h = math.max(20.0, bounds.height);
              // 滑行中在顶缘柔和溶出离开行；静止落位后收敛至 5dp 极轻柔边，确保首行保留的旧末行完全清晰。
              final topFadePx = 5.0 + 11.0 * mask;
              final topStop = (topFadePx / h).clamp(0.03, 0.35);
              final topEdgeAlpha = (0.65 * (1.0 - mask)).clamp(0.0, 1.0);
              final bottomFadePx = needBottomFade ? 12.0 * mask : 0.0;
              final bottomStop = ((h - bottomFadePx) / h).clamp(0.65, 1.0);
              final bottomEdgeAlpha = needBottomFade
                  ? (1.0 - 0.85 * mask).clamp(0.0, 1.0)
                  : 1.0;

              return LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: [0.0, topStop, bottomStop, 1.0],
                colors: [
                  Color.fromRGBO(0, 0, 0, needTopFade ? topEdgeAlpha : 1.0),
                  Colors.black,
                  Colors.black,
                  Color.fromRGBO(0, 0, 0, bottomEdgeAlpha),
                ],
              ).createShader(bounds);
            },
            child: child,
          );
        },
      ),
    );
  }
}
