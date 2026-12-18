/// 穿针输入框的顶边锚定高度弹簧视口与临界阻尼滚动控制器。
///
/// 输入：[ChatInputMotionEngine]、[ChatInputWindowPainter]、主题与文本样式及内部 [TextField] 子树。
/// 输出：将高度升降弹簧（`ζ=0.75, ω=38`）与窗口绘制叠加在 [RenderProxyBox] 边界内，
/// 保持子 [TextField] 约束恒定以实现高度动画期零子文本重排；封顶后程序化滚动使用 `ζ=1.0, ω=40` 临界阻尼。
/// 副作用：维护裁切层句柄并在销毁时释放。
library;

import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/qiaoyue_colors.dart';
import 'chat_input_motion_engine.dart';
import 'chat_input_window_painter.dart';

/// 封顶后（超 5 行）的程序化滚动使用 `ζ=1.0, ω=40` 临界阻尼，手势拖动保持原生跟手。
final class ChatStitchScrollController extends ScrollController {
  bool reducedMotion = false;

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) {
    return _StitchScrollPosition(
      physics: physics,
      context: context,
      initialPixels: initialScrollOffset,
      keepScrollOffset: keepScrollOffset,
      oldPosition: oldPosition,
      debugLabel: debugLabel,
      isReducedMotion: () => reducedMotion,
    );
  }
}

final class _StitchScrollPosition extends ScrollPositionWithSingleContext {
  _StitchScrollPosition({
    required super.physics,
    required super.context,
    required this.isReducedMotion,
    super.initialPixels,
    super.keepScrollOffset,
    super.oldPosition,
    super.debugLabel,
  });

  static final Curve _criticalScrollCurve = QiaoyueSpringCurve(
    const SpringDescription(
      mass: 1,
      stiffness:
          StitchInputMotionSpec.scrollOmega * StitchInputMotionSpec.scrollOmega,
      damping:
          2 *
          StitchInputMotionSpec.scrollZeta *
          StitchInputMotionSpec.scrollOmega,
    ),
    durationSeconds: 0.18,
  );
  static const _criticalScrollDuration = Duration(milliseconds: 180);

  final bool Function() isReducedMotion;

  @override
  Future<void> animateTo(
    double to, {
    required Duration duration,
    required Curve curve,
  }) {
    if (isReducedMotion()) {
      jumpTo(to);
      return Future<void>.value();
    }
    return super.animateTo(
      to,
      duration: _criticalScrollDuration,
      curve: _criticalScrollCurve,
    );
  }
}

/// 顶边锚定高度弹簧视口与前景穿针动效合成容器。
class ChatStitchViewport extends SingleChildRenderObjectWidget {
  const ChatStitchViewport({
    required this.engine,
    required this.windowPainter,
    required this.colors,
    required this.textStyle,
    required this.hintText,
    required this.hintStyle,
    required this.textScaler,
    required this.textDirection,
    required this.contentPadding,
    required this.reducedMotion,
    required this.maxLines,
    required this.resolveRenderEditable,
    required this.onNeedsTick,
    this.onMaxLinesReachedChanged,
    required super.child,
    super.key,
  });

  final ChatInputMotionEngine engine;
  final ChatInputWindowPainter windowPainter;
  final QiaoyueColors colors;
  final TextStyle textStyle;
  final String hintText;
  final TextStyle hintStyle;
  final TextScaler textScaler;
  final TextDirection textDirection;
  final EdgeInsets contentPadding;
  final bool reducedMotion;
  final int maxLines;
  final RenderEditable? Function() resolveRenderEditable;
  final VoidCallback onNeedsTick;
  final ValueChanged<bool>? onMaxLinesReachedChanged;

  @override
  RenderObject createRenderObject(BuildContext context) {
    return RenderChatStitchViewport(
      engine: engine,
      windowPainter: windowPainter,
      colors: colors,
      textStyle: textStyle,
      hintText: hintText,
      hintStyle: hintStyle,
      textScaler: textScaler,
      textDirection: textDirection,
      contentPadding: contentPadding,
      reducedMotion: reducedMotion,
      maxLines: maxLines,
      resolveRenderEditable: resolveRenderEditable,
      onNeedsTick: onNeedsTick,
      onMaxLinesReachedChanged: onMaxLinesReachedChanged,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderChatStitchViewport renderObject,
  ) {
    renderObject
      ..engine = engine
      ..windowPainter = windowPainter
      ..colors = colors
      ..textStyle = textStyle
      ..hintText = hintText
      ..hintStyle = hintStyle
      ..textScaler = textScaler
      ..textDirection = textDirection
      ..contentPadding = contentPadding
      ..reducedMotion = reducedMotion
      ..maxLines = maxLines
      ..resolveRenderEditable = resolveRenderEditable
      ..onNeedsTick = onNeedsTick
      ..onMaxLinesReachedChanged = onMaxLinesReachedChanged;
  }
}

class RenderChatStitchViewport extends RenderProxyBox {
  RenderChatStitchViewport({
    required this._engine,
    required this._windowPainter,
    required this._colors,
    required this._textStyle,
    required this._hintText,
    required this._hintStyle,
    required this._textScaler,
    required this._textDirection,
    required this._contentPadding,
    required this._reducedMotion,
    required this._maxLines,
    required this._resolveRenderEditable,
    required this._onNeedsTick,
    this._onMaxLinesReachedChanged,
  });

  ChatInputMotionEngine _engine;
  ChatInputWindowPainter _windowPainter;
  QiaoyueColors _colors;
  TextStyle _textStyle;
  String _hintText;
  TextStyle _hintStyle;
  TextScaler _textScaler;
  TextDirection _textDirection;
  EdgeInsets _contentPadding;
  bool _reducedMotion;
  int _maxLines;
  RenderEditable? Function() _resolveRenderEditable;
  VoidCallback _onNeedsTick;
  ValueChanged<bool>? _onMaxLinesReachedChanged;

  final LayerHandle<ClipRectLayer> _clipLayer = LayerHandle<ClipRectLayer>();
  double _ghostExtraHeight = 0;
  bool _ghostLayoutScheduled = false;
  bool? _reportedMaxLinesReached;
  bool? _pendingMaxLinesReached;
  bool _maxLinesReportScheduled = false;

  set engine(ChatInputMotionEngine value) {
    if (identical(_engine, value)) return;
    _engine = value;
    markNeedsLayout();
    markNeedsPaint();
  }

  set windowPainter(ChatInputWindowPainter value) {
    if (identical(_windowPainter, value)) return;
    _windowPainter = value;
    markNeedsPaint();
  }

  set colors(QiaoyueColors value) {
    if (_colors == value) return;
    _colors = value;
    markNeedsPaint();
  }

  set textStyle(TextStyle value) {
    if (_textStyle == value) return;
    _textStyle = value;
    markNeedsPaint();
  }

  set hintText(String value) {
    if (_hintText == value) return;
    _hintText = value;
    markNeedsPaint();
  }

  set hintStyle(TextStyle value) {
    if (_hintStyle == value) return;
    _hintStyle = value;
    markNeedsPaint();
  }

  set textScaler(TextScaler value) {
    if (_textScaler == value) return;
    _textScaler = value;
    markNeedsLayout();
    markNeedsPaint();
  }

  set textDirection(TextDirection value) {
    if (_textDirection == value) return;
    _textDirection = value;
    markNeedsPaint();
  }

  set contentPadding(EdgeInsets value) {
    if (_contentPadding == value) return;
    _contentPadding = value;
    markNeedsLayout();
    markNeedsPaint();
  }

  set reducedMotion(bool value) {
    if (_reducedMotion == value) return;
    _reducedMotion = value;
    markNeedsLayout();
    markNeedsPaint();
  }

  set maxLines(int value) {
    if (_maxLines == value) return;
    _maxLines = value;
    markNeedsLayout();
  }

  set resolveRenderEditable(RenderEditable? Function() value) {
    _resolveRenderEditable = value;
  }

  set onNeedsTick(VoidCallback value) {
    _onNeedsTick = value;
  }

  set onMaxLinesReachedChanged(ValueChanged<bool>? value) {
    final wasNull = _onMaxLinesReachedChanged == null;
    _onMaxLinesReachedChanged = value;
    if (wasNull && value != null) {
      _reportedMaxLinesReached = null;
      markNeedsLayout();
    }
  }

  @override
  void dispose() {
    _clipLayer.layer = null;
    super.dispose();
  }

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    // 始终以稳定约束布局内部 TextField，高度弹簧逐帧步进时子 RenderEditable 零重复布局。
    final childConstraints = BoxConstraints(
      minWidth: constraints.maxWidth,
      maxWidth: constraints.maxWidth,
      minHeight: 0,
      maxHeight: constraints.maxHeight,
    );
    child.layout(childConstraints, parentUsesSize: true);

    final baseHeight = child.size.height;
    var maxBoxHeight = baseHeight;
    final editable = _resolveRenderEditable();
    if (editable != null && editable.attached) {
      maxBoxHeight = math.max(
        baseHeight,
        _contentPadding.vertical + editable.preferredLineHeight * _maxLines,
      );
    }
    final clampedMax = math.min(maxBoxHeight, constraints.maxHeight);
    final double targetHeight =
        (baseHeight + (_reducedMotion ? 0.0 : _ghostExtraHeight))
            .clamp(baseHeight, math.max(baseHeight, clampedMax))
            .toDouble();

    if (!_engine.heightInitialized) {
      _engine.initializeHeight(targetHeight);
    } else if (_engine.setTargetHeight(targetHeight) && !_reducedMotion) {
      _onNeedsTick();
    }

    final animatedHeight = _reducedMotion ? targetHeight : _engine.height.x;
    size = Size(
      child.size.width,
      constraints.constrainHeight(math.max(0.0, animatedHeight)),
    );
    _scheduleMaxLinesReport(_computeReachedMaxLines(baseHeight, editable));
  }

  bool _computeReachedMaxLines(double baseHeight, RenderEditable? editable) {
    if (_maxLines <= 0 || _engine.value.text.isEmpty) return false;
    if (editable == null || !editable.attached) return false;
    final lineHeight = editable.preferredLineHeight;
    if (lineHeight <= 0) return false;
    final contentHeight = baseHeight - _contentPadding.vertical;
    final reachedLineLimit = contentHeight >= lineHeight * (_maxLines - 0.5);
    final offset = editable.offset;
    final hasScrollOverflow =
        offset is ScrollPosition &&
        offset.hasContentDimensions &&
        offset.maxScrollExtent > 0.5;
    return reachedLineLimit || hasScrollOverflow;
  }

  void _scheduleMaxLinesReport(bool reached) {
    if (_onMaxLinesReachedChanged == null) return;
    _pendingMaxLinesReached = reached;
    if (reached == _reportedMaxLinesReached || _maxLinesReportScheduled) {
      return;
    }
    _maxLinesReportScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _maxLinesReportScheduled = false;
      if (!attached) return;
      final next = _pendingMaxLinesReached;
      if (next == null || next == _reportedMaxLinesReached) return;
      _reportedMaxLinesReached = next;
      _onMaxLinesReachedChanged?.call(next);
    });
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child == null) return;

    void paintContent(PaintingContext innerContext, Offset innerOffset) {
      innerContext.paintChild(child, innerOffset);
      if (_reducedMotion) return;
      final editable = _resolveRenderEditable();
      if (editable == null || !editable.attached || !editable.hasSize) return;

      final editableOrigin = _computeEditableOrigin(editable);
      innerContext.canvas.save();
      innerContext.canvas.translate(innerOffset.dx, innerOffset.dy);
      final metrics = _windowPainter.paint(
        canvas: innerContext.canvas,
        viewportSize: size,
        editableOrigin: editableOrigin,
        contentPaddingBottom: _contentPadding.bottom,
        renderEditable: editable,
        engine: _engine,
        colors: _colors,
        textStyle: _textStyle,
        hintText: _hintText,
        hintStyle: _hintStyle,
        textScaler: _textScaler,
        textDirection: _textDirection,
      );
      innerContext.canvas.restore();

      if ((metrics.ghostExtraHeight - _ghostExtraHeight).abs() > 0.5) {
        _ghostExtraHeight = metrics.ghostExtraHeight;
        _scheduleGhostRelayout();
      }
      if (_engine.isPhysicsActive) {
        _onNeedsTick();
      }
    }

    // 高度升降或超调期间顶边锚定裁切，使文字贴顶边平移、新行自底部升入。
    final needsClip =
        !_reducedMotion &&
        (size.height < child.size.height - 0.1 || !_engine.height.isSettled);
    if (needsClip) {
      _clipLayer.layer = context.pushClipRect(
        needsCompositing,
        offset,
        Offset.zero & size,
        paintContent,
        oldLayer: _clipLayer.layer,
      );
    } else {
      _clipLayer.layer = null;
      paintContent(context, offset);
    }
  }

  Offset _computeEditableOrigin(RenderEditable editable) {
    try {
      final transform = editable.getTransformTo(this);
      final origin = MatrixUtils.transformPoint(transform, Offset.zero);
      if (origin.dx.isFinite && origin.dy.isFinite) {
        return origin;
      }
    } catch (_) {
      // 回退到内边距起点。
    }
    return Offset(_contentPadding.left, _contentPadding.top);
  }

  void _scheduleGhostRelayout() {
    if (_ghostLayoutScheduled) return;
    _ghostLayoutScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _ghostLayoutScheduled = false;
      if (attached) markNeedsLayout();
    });
  }
}
