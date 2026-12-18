/// 具备「穿针」编辑动效的聊天多行输入组件。
///
/// 输入：[ChatAnimatedInputController]、[FocusNode]、文本样式、占位提示与行数范围。
/// 输出：对外保留原生 [TextField] 的键位、输入法、选区手柄、放大镜、滚动与无障碍能力，
/// 并在其上叠加按可见窗口裁剪的穿针字形动效、丝线针脚、自定义茜色光标与高度弹簧视口。
/// 副作用：按需启停单 Ticker 与停手/闪烁定时器，管理临界阻尼滚动控制器并在销毁时全部释放。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/qiaoyue_colors.dart';
import 'chat_input_motion_engine.dart';
import 'chat_input_window_painter.dart';
import 'chat_stitch_viewport.dart';

/// 支持「即时清空（无删除残影）」与巧月组字下划线配色的输入控制器。
class ChatAnimatedInputController extends TextEditingController {
  ChatAnimatedInputController({super.text});

  bool _pendingInstant = false;

  /// 清空内容并跳过删除残影（用于消息已发出后归位，对齐设计稿 `send()`）。
  void clearInstant() {
    if (text.isEmpty) return;
    _pendingInstant = true;
    try {
      clear();
    } finally {
      _pendingInstant = false;
    }
  }

  /// 立即替换文本快照并跳过字形入退场动效。
  void setValueInstant(TextEditingValue next) {
    _pendingInstant = true;
    try {
      value = next;
    } finally {
      _pendingInstant = false;
    }
  }

  /// 供动效层在文本变化回调中读取并复位即时标记。
  bool consumePendingInstant() {
    if (!_pendingInstant) return false;
    _pendingInstant = false;
    return true;
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final outOfRange = !value.isComposingRangeValid || !withComposing;
    if (outOfRange) {
      return TextSpan(style: style, text: text);
    }
    final qy = context.qy;
    final composingStyle = (style ?? const TextStyle()).merge(
      TextStyle(decoration: TextDecoration.underline, decorationColor: qy.ink2),
    );
    return TextSpan(
      style: style,
      children: <TextSpan>[
        TextSpan(text: value.composing.textBefore(value.text)),
        TextSpan(
          style: composingStyle,
          text: value.composing.textInside(value.text),
        ),
        TextSpan(text: value.composing.textAfter(value.text)),
      ],
    );
  }
}

/// 集成穿针入场与剪线删除动效的多行输入框，内部始终保持真实 [TextField] 实例与状态稳定。
class ChatAnimatedTextField extends StatefulWidget {
  const ChatAnimatedTextField({
    required this.fieldKey,
    required this.controller,
    required this.focusNode,
    required this.style,
    required this.hintText,
    required this.hintStyle,
    required this.contentPadding,
    super.key,
    this.minLines = 1,
    this.maxLines = 5,
    this.textInputAction = TextInputAction.newline,
    this.animateText = true,
    this.onMaxLinesReachedChanged,
  });

  final Key fieldKey;
  final TextEditingController controller;
  final FocusNode focusNode;
  final TextStyle style;
  final String hintText;
  final TextStyle hintStyle;
  final EdgeInsets contentPadding;
  final int minLines;
  final int maxLines;
  final TextInputAction textInputAction;

  /// 是否开启输入框文字输入与删除动效；关闭时退回原生输入呈现且不启动动效 Ticker。
  final bool animateText;

  /// 当输入内容达到或低于最大展示行数（含自动折行与极矮视口滚动溢出）时回调。
  final ValueChanged<bool>? onMaxLinesReachedChanged;

  @override
  State<ChatAnimatedTextField> createState() => ChatAnimatedTextFieldState();
}

@visibleForTesting
class ChatAnimatedTextFieldState extends State<ChatAnimatedTextField>
    with SingleTickerProviderStateMixin {
  final _fieldSlotKey = GlobalKey();
  final _viewportKey = GlobalKey();
  final _scrollController = ChatStitchScrollController();
  final _windowPainter = ChatInputWindowPainter();
  late final ChatInputMotionEngine _engine;
  late final ValueNotifier<bool> _isEmptyNotifier;
  late final Ticker _ticker;

  EditableTextState? _cachedEditableState;
  Duration? _lastElapsed;
  Timer? _burstTimer;
  Timer? _blinkIdleTimer;
  Timer? _blinkPeriodTimer;
  bool _reduced = false;
  bool _systemReduced = false;
  bool _tickWakeScheduled = false;

  /// 仅供测试检验内部动效引擎状态，避免耦合渲染细节。
  @visibleForTesting
  ChatInputMotionEngine get debugEngine => _engine;

  @visibleForTesting
  bool get debugIsTicking => _ticker.isActive;

  @override
  void initState() {
    super.initState();
    _reduced = !widget.animateText;
    _scrollController.reducedMotion = _reduced;
    _engine = ChatInputMotionEngine(reducedMotion: _reduced);
    _engine.handleValueChange(widget.controller.value, instant: true);
    _engine.setFocused(widget.focusNode.hasFocus);
    _isEmptyNotifier = ValueNotifier<bool>(widget.controller.text.isEmpty);
    _ticker = createTicker(_onTick);
    widget.controller.addListener(_onControllerChanged);
    widget.focusNode.addListener(_onFocusChanged);
    _scrollController.addListener(_onScrollChanged);
    if (widget.focusNode.hasFocus && !_reduced) {
      _resetBlinkTimers();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _systemReduced = AppMotion.reduce(context);
    _syncEffectiveReduced();
  }

  void _syncEffectiveReduced() {
    final reduced = _systemReduced || !widget.animateText;
    if (_reduced == reduced) return;
    _reduced = reduced;
    _scrollController.reducedMotion = reduced;
    _engine.setReducedMotion(reduced);
    if (reduced) {
      _cancelTimers();
      _stopTicking();
    } else if (widget.focusNode.hasFocus) {
      _resetBlinkTimers();
    }
    _viewportRenderObject?.markNeedsLayout();
    _viewportRenderObject?.markNeedsPaint();
  }

  @override
  void didUpdateWidget(covariant ChatAnimatedTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
      _engine.handleValueChange(widget.controller.value, instant: true);
      _isEmptyNotifier.value = widget.controller.text.isEmpty;
    }
    if (oldWidget.focusNode != widget.focusNode) {
      oldWidget.focusNode.removeListener(_onFocusChanged);
      widget.focusNode.addListener(_onFocusChanged);
      _onFocusChanged();
    }
    if (oldWidget.animateText != widget.animateText) {
      _syncEffectiveReduced();
    }
  }

  @override
  void dispose() {
    _cancelTimers();
    _ticker.dispose();
    widget.controller.removeListener(_onControllerChanged);
    widget.focusNode.removeListener(_onFocusChanged);
    _scrollController
      ..removeListener(_onScrollChanged)
      ..dispose();
    _windowPainter.dispose();
    _isEmptyNotifier.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    final controller = widget.controller;
    final instant = controller is ChatAnimatedInputController
        ? controller.consumePendingInstant()
        : false;
    _engine.handleValueChange(controller.value, instant: instant);
    final isEmpty = controller.text.isEmpty;
    if (_isEmptyNotifier.value != isEmpty) {
      _isEmptyNotifier.value = isEmpty;
    }
    if (_engine.consumeBurstTimerReset()) {
      _restartBurstTimer();
    } else if (!_engine.burstOn) {
      _burstTimer?.cancel();
      _burstTimer = null;
    }
    _resetBlinkTimers();
    _viewportRenderObject?.markNeedsPaint();
    if (!_reduced) {
      _ensureTicking();
    }
  }

  void _onFocusChanged() {
    final hasFocus = widget.focusNode.hasFocus;
    _engine.setFocused(hasFocus);
    if (!hasFocus) {
      _cancelBlinkTimers();
      _burstTimer?.cancel();
      _burstTimer = null;
      if (_engine.isPhysicsActive) _ensureTicking();
    } else {
      _resetBlinkTimers();
    }
    _viewportRenderObject?.markNeedsPaint();
  }

  void _onScrollChanged() {
    _viewportRenderObject?.markNeedsPaint();
  }

  void _restartBurstTimer() {
    _burstTimer?.cancel();
    if (_reduced) return;
    _burstTimer = Timer(
      const Duration(milliseconds: StitchInputMotionSpec.burstIdleMs),
      () {
        _burstTimer = null;
        if (!mounted) return;
        _engine.endBurst();
        _viewportRenderObject?.markNeedsPaint();
        _ensureTicking();
      },
    );
  }

  void _resetBlinkTimers() {
    _cancelBlinkTimers();
    if (_reduced ||
        !widget.focusNode.hasFocus ||
        !_engine.isSelectionCollapsed) {
      return;
    }
    _blinkIdleTimer = Timer(
      const Duration(milliseconds: StitchInputMotionSpec.blinkIdleMs),
      () {
        _blinkIdleTimer = null;
        if (!mounted ||
            !widget.focusNode.hasFocus ||
            !_engine.isSelectionCollapsed) {
          return;
        }
        _triggerBlinkToggle();
        _blinkPeriodTimer = Timer.periodic(
          const Duration(milliseconds: StitchInputMotionSpec.blinkPeriodMs),
          (_) {
            if (!mounted ||
                !widget.focusNode.hasFocus ||
                !_engine.isSelectionCollapsed) {
              _cancelBlinkTimers();
              return;
            }
            _triggerBlinkToggle();
          },
        );
      },
    );
  }

  void _triggerBlinkToggle() {
    _engine.toggleBlink();
    _viewportRenderObject?.markNeedsPaint();
    _ensureTicking();
  }

  void _cancelBlinkTimers() {
    _blinkIdleTimer?.cancel();
    _blinkIdleTimer = null;
    _blinkPeriodTimer?.cancel();
    _blinkPeriodTimer = null;
  }

  void _cancelTimers() {
    _burstTimer?.cancel();
    _burstTimer = null;
    _cancelBlinkTimers();
  }

  void _scheduleEnsureTicking() {
    if (_reduced || _ticker.isActive || _tickWakeScheduled) return;
    _tickWakeScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _tickWakeScheduled = false;
      if (!mounted || _reduced) return;
      if (_engine.isPhysicsActive) {
        _ensureTicking();
      }
    });
  }

  void _ensureTicking() {
    if (_reduced || _ticker.isActive) return;
    if (!_engine.isPhysicsActive) return;
    _lastElapsed = null;
    _ticker.start();
  }

  void _stopTicking() {
    if (_ticker.isActive) {
      _ticker.stop();
    }
    _lastElapsed = null;
  }

  void _onTick(Duration elapsed) {
    final prev = _lastElapsed;
    _lastElapsed = elapsed;
    final dt = prev == null
        ? 1 / 60
        : (elapsed - prev).inMicroseconds / 1000000.0;
    final prevHeight = _engine.height.x;
    _engine.step(dt);

    final viewport = _viewportRenderObject;
    if (viewport != null) {
      if ((_engine.height.x - prevHeight).abs() > 0.01) {
        viewport.markNeedsLayout();
      }
      viewport.markNeedsPaint();
    }

    if (!_engine.isPhysicsActive) {
      _stopTicking();
    }
  }

  RenderChatStitchViewport? get _viewportRenderObject {
    final ro = _viewportKey.currentContext?.findRenderObject();
    return ro is RenderChatStitchViewport ? ro : null;
  }

  RenderEditable? _resolveRenderEditable() {
    final cached = _cachedEditableState;
    if (cached != null && cached.mounted) {
      return cached.renderEditable;
    }
    _cachedEditableState = null;
    final ctx = _fieldSlotKey.currentContext;
    if (ctx == null) return null;
    EditableTextState? found;
    void visit(Element element) {
      if (found != null) return;
      if (element is StatefulElement && element.state is EditableTextState) {
        found = element.state as EditableTextState;
        return;
      }
      element.visitChildren(visit);
    }

    ctx.visitChildElements(visit);
    _cachedEditableState = found;
    return found?.renderEditable;
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final reduced = AppMotion.reduce(context) || !widget.animateText;
    final textScaler = MediaQuery.textScalerOf(context);
    final textDirection = Directionality.of(context);

    final field = RepaintBoundary(
      child: KeyedSubtree(
        key: _fieldSlotKey,
        child: TextField(
          key: widget.fieldKey,
          controller: widget.controller,
          focusNode: widget.focusNode,
          scrollController: _scrollController,
          minLines: widget.minLines,
          maxLines: widget.maxLines,
          textInputAction: widget.textInputAction,
          showCursor: reduced,
          style: widget.style,
          decoration: InputDecoration(
            // 非减少动画态由绘制层在遮罩之上承接 120ms + 8dp 滑出过渡，保留 hintStyle 供主题对比度校验。
            hintText: reduced ? widget.hintText : null,
            hintStyle: widget.hintStyle,
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            filled: false,
            contentPadding: widget.contentPadding,
          ),
        ),
      ),
    );

    final viewport = ChatStitchViewport(
      key: _viewportKey,
      engine: _engine,
      windowPainter: _windowPainter,
      colors: qy,
      textStyle: widget.style,
      hintText: widget.hintText,
      hintStyle: widget.hintStyle,
      textScaler: textScaler,
      textDirection: textDirection,
      contentPadding: widget.contentPadding,
      reducedMotion: reduced,
      maxLines: widget.maxLines,
      resolveRenderEditable: _resolveRenderEditable,
      onNeedsTick: _scheduleEnsureTicking,
      onMaxLinesReachedChanged: widget.onMaxLinesReachedChanged,
      child: field,
    );

    return ValueListenableBuilder<bool>(
      valueListenable: _isEmptyNotifier,
      child: viewport,
      builder: (_, isEmpty, child) => Semantics(
        hint: !reduced && isEmpty ? widget.hintText : null,
        child: child,
      ),
    );
  }
}
