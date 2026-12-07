/// 聊天输入框「穿针 / 剪线」动效视口窗口化文本、针脚与光标绘制器。
///
/// 输入：[ChatInputMotionEngine] 状态、[RenderEditable] 实测度量、主题色令牌与文本样式。
/// 输出：仅在有活跃入场字/剪线残影时对可见受影响行（≤ 7 行）执行局部补丁重绘与剪线分裂；
/// 静止与导航态零文本重排，仅绘制输入针脚/导航尾迹与自定义茜色光标，并回填最新几何目标。
/// 副作用：复用有界字形宽度缓存（≤ 256 项）及两个 [TextPainter]，由宿主在销毁时调用 [dispose]。
library;

import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../core/theme/qiaoyue_colors.dart';
import 'chat_input_motion_engine.dart';

/// 本次绘制输出的附带几何信息，供视口同步因残影暂时撑开的额外行高。
final class StitchPaintMetrics {
  const StitchPaintMetrics({required this.ghostExtraHeight});

  /// 退场残影尚未收拢前临时撑起的高度增量（常规为 0）。
  final double ghostExtraHeight;
}

/// 视口窗口化穿针绘制器；严格按可见窗口工作，与总文本长度无关。
final class ChatInputWindowPainter {
  ChatInputWindowPainter()
    : _windowPainter = TextPainter(textDirection: TextDirection.ltr),
      _glyphPainter = TextPainter(textDirection: TextDirection.ltr);

  /// 纯用于驱动 `TextPainter.addPlaceholder` 的零成本占位节点，不挂载任何 Widget。
  /// 使用基线对齐（1dp 高度贴合基线），避免 `PlaceholderAlignment.top` 吃进半行距导致字形下偏与撑高行距。
  static const _placeholderSpan = WidgetSpan(
    child: SizedBox.shrink(),
    alignment: ui.PlaceholderAlignment.baseline,
    baseline: TextBaseline.alphabetic,
  );
  static const _maxWindowChars = 1536;
  static const _maxWidthCacheEntries = 256;
  static const _wordJoiner = '\u2060';

  final TextPainter _windowPainter;
  final TextPainter _glyphPainter;
  final LinkedHashMap<String, double> _widthCache =
      LinkedHashMap<String, double>();
  Object? _widthCacheStyleKey;
  double? _cachedStrutBaseline;

  // 同一编辑与滚动位置在 220ms 动画帧期间缓存可见窗口边界，避免每帧重复查询长文本段落。
  String? _cachedWinText;
  double _cachedWinScroll = -1;
  Size _cachedWinEditableSize = Size.zero;
  int _cachedWinEarliest = -1;
  Object? _cachedWinStyleKey;
  _CachedWindowGeometry? _cachedWinGeometry;

  /// 在 [canvas] 上绘制活跃文本窗口（按需）、丝线针脚与自定义茜色光标。
  ///
  /// [editableOrigin] 是 [RenderEditable] 左上角相对于输入视口 [viewportSize] 的偏移；
  /// [canvas] 已对齐至视口左上角 `(0, 0)`。
  StitchPaintMetrics paint({
    required Canvas canvas,
    required Size viewportSize,
    required Offset editableOrigin,
    required RenderEditable renderEditable,
    required ChatInputMotionEngine engine,
    required QiaoyueColors colors,
    required TextStyle textStyle,
    required String hintText,
    required TextStyle hintStyle,
    required TextScaler textScaler,
    required TextDirection textDirection,
    double contentPaddingBottom = 0,
  }) {
    if (renderEditable.size.width <= 0 || renderEditable.size.height <= 0) {
      return const StitchPaintMetrics(ghostExtraHeight: 0);
    }
    final value = engine.value;
    final text = value.text;
    final scrollOffset = renderEditable.offset.pixels;
    final lineHeight = renderEditable.preferredLineHeight;
    final caretMargin = 1.0 + renderEditable.cursorWidth;
    final maxTextWidth = math.max(0.0, renderEditable.size.width - caretMargin);
    // 直接复用 RenderEditable 合并主题后的有效样式与排版属性，保证动画结束交回原生渲染 0px 跳变。
    final effectiveStyle = (renderEditable.text?.style ?? textStyle).copyWith(
      color: colors.ink,
    );
    final effectiveScaler = renderEditable.textScaler;
    final effectiveDirection = renderEditable.textDirection;

    _syncWidthCacheStyle(effectiveStyle, effectiveScaler, effectiveDirection);
    _glyphPainter
      ..locale = renderEditable.locale
      ..strutStyle = renderEditable.strutStyle
      ..textHeightBehavior = renderEditable.textHeightBehavior;

    canvas.save();
    canvas.translate(editableOrigin.dx, editableOrigin.dy);
    // 水平放宽到视口外缘，确保列首 -3dp 滑入、1dp 剪口外延与 2dp 宽光标左半边不被裁切；
    // 垂直基准紧贴文本区上下界，剪线残影在完整可见行再单独按 8dp 外扩。
    final viewportBottom = math.max(
      0.0,
      viewportSize.height - editableOrigin.dy,
    );
    final textAreaBottom = math.max(0.0, viewportBottom - contentPaddingBottom);
    final clipRect = Rect.fromLTRB(
      -editableOrigin.dx,
      0,
      viewportSize.width - editableOrigin.dx,
      viewportBottom,
    );

    var ghostExtraHeight = 0.0;
    if (engine.hasActiveGlyphs && !engine.reducedMotion) {
      ghostExtraHeight = _paintActiveWindow(
        canvas: canvas,
        clipRect: clipRect,
        textAreaBottom: textAreaBottom,
        renderEditable: renderEditable,
        engine: engine,
        colors: colors,
        textStyle: effectiveStyle,
        hintText: hintText,
        hintStyle: hintStyle,
        textScaler: effectiveScaler,
        textDirection: effectiveDirection,
        text: text,
        scrollOffset: scrollOffset,
        lineHeight: lineHeight,
        maxTextWidth: maxTextWidth,
      );
    } else {
      canvas.save();
      canvas.clipRect(clipRect);
      _paintPlaceholderIfVisible(
        canvas: canvas,
        engine: engine,
        hintText: hintText,
        hintStyle: hintStyle,
        textScaler: effectiveScaler,
        textDirection: effectiveDirection,
        maxWidth: maxTextWidth,
        scrollOffset: scrollOffset,
      );
      canvas.restore();
      _measureSteadyState(
        renderEditable: renderEditable,
        engine: engine,
        text: text,
        scrollOffset: scrollOffset,
      );
    }

    canvas.save();
    canvas.clipRect(clipRect);
    _paintThreadsAndCaret(
      canvas: canvas,
      engine: engine,
      colors: colors,
      scrollOffset: scrollOffset,
      lineHeight: lineHeight,
    );
    canvas.restore();

    canvas.restore();
    return StitchPaintMetrics(ghostExtraHeight: ghostExtraHeight);
  }

  /// 静止/导航态零重排路径：直接从 [RenderEditable] 读取光标与针脚起点。
  void _measureSteadyState({
    required RenderEditable renderEditable,
    required ChatInputMotionEngine engine,
    required String text,
    required double scrollOffset,
  }) {
    final selection = engine.value.selection;
    double targetX = 0;
    double targetContentY = 0;
    if (selection.isValid) {
      final clamped = selection.extentOffset.clamp(0, text.length);
      final caretRect = renderEditable.getLocalRectForCaret(
        TextPosition(offset: clamped, affinity: selection.affinity),
      );
      targetX = caretRect.left;
      targetContentY = caretRect.top + scrollOffset;
    }

    double? burstStartX;
    var burstMissing = false;
    if (engine.burstOn) {
      final startOffset = engine.burstStartOffset;
      if (startOffset == null || startOffset < 0 || startOffset > text.length) {
        burstMissing = true;
      } else {
        final rect = renderEditable.getLocalRectForCaret(
          TextPosition(offset: startOffset),
        );
        final startContentY = rect.top + scrollOffset;
        burstStartX = (startContentY - targetContentY).abs() < 1.5
            ? rect.left
            : 0.0;
      }
    }

    engine.applyMeasuredGeometry(
      targetCaretX: targetX,
      targetCaretY: targetContentY,
      burstStartX: burstStartX,
      burstMissing: burstMissing,
    );
  }

  /// 活跃动效路径：仅抽取可见受影响行构建单次窗口 [TextPainter]，覆盖受影响区域后绘制动画字形。
  double _paintActiveWindow({
    required Canvas canvas,
    required Rect clipRect,
    required double textAreaBottom,
    required RenderEditable renderEditable,
    required ChatInputMotionEngine engine,
    required QiaoyueColors colors,
    required TextStyle textStyle,
    required String hintText,
    required TextStyle hintStyle,
    required TextScaler textScaler,
    required TextDirection textDirection,
    required String text,
    required double scrollOffset,
    required double lineHeight,
    required double maxTextWidth,
  }) {
    final windowGeom = _resolveVisibleAffectedWindow(
      renderEditable: renderEditable,
      engine: engine,
      text: text,
      scrollOffset: scrollOffset,
      lineHeight: lineHeight,
    );
    if (windowGeom == null) {
      canvas.save();
      canvas.clipRect(clipRect);
      _paintPlaceholderIfVisible(
        canvas: canvas,
        engine: engine,
        hintText: hintText,
        hintStyle: hintStyle,
        textScaler: textScaler,
        textDirection: textDirection,
        maxWidth: maxTextWidth,
        scrollOffset: scrollOffset,
      );
      canvas.restore();
      _measureSteadyState(
        renderEditable: renderEditable,
        engine: engine,
        text: text,
        scrollOffset: scrollOffset,
      );
      return 0.0;
    }

    final winStart = windowGeom.start;
    final winEnd = windowGeom.end;
    final windowTopY = windowGeom.windowTopY;
    final strutBaseline = _resolveStrutBaseline(
      textStyle: textStyle,
      textScaler: textScaler,
      textDirection: textDirection,
    );

    // 预解析窗口内新增/删除字符的精确前进字宽。
    for (final e in engine.entering) {
      if (e.width == null && e.offset >= winStart && e.offset <= winEnd) {
        e.width = _measureLiveWidth(
          renderEditable: renderEditable,
          text: text,
          offset: e.offset,
          ch: e.ch,
          textStyle: textStyle,
          textScaler: textScaler,
          textDirection: textDirection,
        );
      }
    }
    for (final g in engine.ghosts) {
      if (g.width == null &&
          g.anchorOffset >= winStart &&
          g.anchorOffset <= winEnd) {
        g.width = _measureCachedWidth(
          g.ch,
          textStyle,
          textScaler,
          textDirection,
        );
      }
    }

    final now = engine.clockMs;
    final selection = engine.value.selection;
    final composing = engine.value.composing;
    final hasComposing =
        composing.isValid &&
        !composing.isCollapsed &&
        composing.start >= 0 &&
        composing.end <= text.length;
    final caretLiveOffset = selection.isValid
        ? selection.extentOffset.clamp(0, text.length)
        : 0;
    final selStart = selection.isValid
        ? selection.start.clamp(0, text.length)
        : 0;
    final selEnd = selection.isValid ? selection.end.clamp(0, text.length) : 0;

    final spans = <InlineSpan>[];
    final placeholderDims = <PlaceholderDimensions>[];
    final items = <_WindowPlaceholderItem>[];

    var gIdx = 0;
    while (gIdx < engine.ghosts.length &&
        engine.ghosts[gIdx].anchorOffset < winStart) {
      gIdx++;
    }
    var eIdx = 0;
    while (eIdx < engine.entering.length &&
        engine.entering[eIdx].offset < winStart) {
      eIdx++;
    }

    var cursor = winStart;
    var winCharLen = 0;
    var lastWasWord = false;

    int? caretWindowOffset;
    int? caretPrecedingPlaceholderIdx;
    int? selStartWin;
    int? selEndWin;
    int? burstPlaceholderIdx;
    int? burstWindowOffset;

    void recordBoundaryOffsets(int liveOff, {bool beforeGhosts = false}) {
      if (!beforeGhosts) {
        if (liveOff == caretLiveOffset) {
          caretWindowOffset = winCharLen;
        }
        if (liveOff == selStart && selStartWin == null) {
          selStartWin = winCharLen;
        }
        if (liveOff == selEnd && selEndWin == null) {
          selEndWin = winCharLen;
        }
        if (engine.burstOn &&
            engine.burstStartOffset == liveOff &&
            burstPlaceholderIdx == null &&
            burstWindowOffset == null) {
          burstWindowOffset = winCharLen;
        }
      }
    }

    void emitStaticText(int start, int end) {
      if (end <= start) return;
      // 检查是否需要拆分选区/光标/针脚起点以记录精确窗口偏移。
      final cuts = <int>[start, end];
      void addCut(int v) {
        if (v > start && v < end && !cuts.contains(v)) cuts.add(v);
      }

      addCut(caretLiveOffset);
      addCut(selStart);
      addCut(selEnd);
      if (engine.burstOn && engine.burstStartOffset != null) {
        addCut(engine.burstStartOffset!);
      }
      if (hasComposing) {
        addCut(composing.start);
        addCut(composing.end);
      }
      cuts.sort();

      for (var i = 0; i < cuts.length - 1; i++) {
        final a = cuts[i];
        final b = cuts[i + 1];
        recordBoundaryOffsets(a);
        if (b <= a) continue;
        final seg = text.substring(a, b);
        if (lastWasWord && isStitchWordCodeUnit(seg.codeUnitAt(0))) {
          spans.add(const TextSpan(text: _wordJoiner));
          winCharLen += 1;
        }
        final isComp =
            hasComposing && a >= composing.start && b <= composing.end;
        spans.add(
          isComp
              ? TextSpan(
                  text: seg,
                  style: TextStyle(
                    decoration: TextDecoration.underline,
                    decorationColor: colors.ink2,
                  ),
                )
              : TextSpan(text: seg),
        );
        winCharLen += seg.length;
        lastWasWord = isStitchWordCodeUnit(seg.codeUnitAt(seg.length - 1));
        if (b == caretLiveOffset) {
          caretPrecedingPlaceholderIdx = null;
        }
      }
    }

    void emitPlaceholder({
      required String ch,
      required double width,
      required double wp,
      required bool isGhost,
      StitchEnteringGlyph? entering,
      StitchDeletingGhost? ghost,
    }) {
      final word = isStitchWordUnit(ch);
      if (lastWasWord && word) {
        spans.add(const TextSpan(text: _wordJoiner));
        winCharLen += 1;
      }
      final idx = items.length;
      spans.add(_placeholderSpan);
      placeholderDims.add(
        PlaceholderDimensions(
          size: Size(math.max(0.0, wp * width), 1.0),
          alignment: ui.PlaceholderAlignment.baseline,
          baseline: TextBaseline.alphabetic,
          baselineOffset: 1.0,
        ),
      );
      items.add(
        _WindowPlaceholderItem(
          isGhost: isGhost,
          entering: entering,
          ghost: ghost,
          width: width,
          wp: wp,
        ),
      );
      winCharLen += 1;
      lastWasWord = word;

      if (ghost != null) {
        if (engine.burstOn && engine.burstStartGhostId == ghost.id) {
          burstPlaceholderIdx = idx;
        }
        if (ghost.anchorOffset == caretLiveOffset) {
          caretPrecedingPlaceholderIdx = idx;
        }
      } else if (entering != null) {
        if (engine.burstOn && engine.burstStartOffset == entering.offset) {
          burstPlaceholderIdx = idx;
        }
        if (entering.offset + entering.length == caretLiveOffset) {
          caretPrecedingPlaceholderIdx = idx;
        }
      }
    }

    while (cursor <= winEnd) {
      // 1. 先放置锚定在当前偏移处的剪线残影（紧邻现存字符左侧）。
      while (gIdx < engine.ghosts.length &&
          engine.ghosts[gIdx].anchorOffset == cursor) {
        final g = engine.ghosts[gIdx++];
        final age = math.max(0.0, now - g.deadMs);
        final wp = stitchSnipWidthFactor(age);
        emitPlaceholder(
          ch: g.ch,
          width: g.width ?? _estimateFallbackWidth(g.ch),
          wp: wp,
          isGhost: true,
          ghost: g,
        );
      }

      // 残影之后即为该偏移处的现存文本/光标落点。
      recordBoundaryOffsets(cursor);
      if (cursor >= winEnd) break;

      // 2. 若当前位置是一个活跃入场字，则作为可变宽占位输出。
      if (eIdx < engine.entering.length &&
          engine.entering[eIdx].offset == cursor) {
        final e = engine.entering[eIdx++];
        final t = now - e.bornMs;
        final wp = e.keepWidth
            ? 1.0
            : stitchSpringStep(
                StitchInputMotionSpec.enterWidthZeta,
                StitchInputMotionSpec.enterWidthOmega,
                t,
              ).clamp(0.0, 1.08);
        if (e.offset == selStart && selStartWin == null) {
          selStartWin = winCharLen;
        }
        emitPlaceholder(
          ch: e.ch,
          width: e.width ?? _estimateFallbackWidth(e.ch),
          wp: wp,
          isGhost: false,
          entering: e,
        );
        cursor += e.length;
        if (cursor == selEnd && selEndWin == null) {
          selEndWin = winCharLen;
        }
        continue;
      }

      // 3. 合并到下一个事件点之间的静态子串，保持完整连字与字偶距。
      var nextStop = winEnd;
      if (gIdx < engine.ghosts.length &&
          engine.ghosts[gIdx].anchorOffset < nextStop) {
        nextStop = engine.ghosts[gIdx].anchorOffset;
      }
      if (eIdx < engine.entering.length &&
          engine.entering[eIdx].offset < nextStop) {
        nextStop = engine.entering[eIdx].offset;
      }
      if (nextStop <= cursor) {
        cursor++;
        continue;
      }
      emitStaticText(cursor, nextStop);
      cursor = nextStop;
    }

    // 执行仅针对当前可见窗口（≤ 7 行）的文本布局，排版属性与 RenderEditable 逐项对齐。
    _windowPainter
      ..text = TextSpan(style: textStyle, children: spans)
      ..textAlign = renderEditable.textAlign
      ..textScaler = textScaler
      ..textDirection = textDirection
      ..locale = renderEditable.locale
      ..strutStyle = renderEditable.strutStyle
      ..textWidthBasis = renderEditable.textWidthBasis
      ..textHeightBehavior = renderEditable.textHeightBehavior
      ..setPlaceholderDimensions(placeholderDims)
      ..layout(maxWidth: maxTextWidth);

    final boxes = _windowPainter.inlinePlaceholderBoxes ?? const <TextBox>[];

    // 1–4a. 遮罩、占位提示、选区底色、静态文本与入场字形统一裁切在文本区 clipRect 内。
    canvas.save();
    canvas.clipRect(clipRect);

    // 1. 仅用实色表面遮盖从窗口首行起向下的受影响区域（空文时原生层无字，无需遮盖）。
    // 若极端密集字符触发窗口长度保护截断，则遮罩仅覆盖窗口已绘制高度，绝不误遮下方行。
    final maskTop = math.max(clipRect.top, windowTopY);
    final maskBottom = windowGeom.truncated
        ? math.min(clipRect.bottom, windowTopY + _windowPainter.height)
        : clipRect.bottom;
    if (text.isNotEmpty && maskBottom > maskTop) {
      final maskRect = Rect.fromLTRB(
        clipRect.left,
        maskTop,
        clipRect.right,
        maskBottom,
      );
      canvas.drawRect(maskRect, Paint()..color = colors.surface);
    }

    // 1b. 占位提示绘于遮罩之上、入退场字形之下，保证首字输入淡出与清空回显均不被遮挡。
    _paintPlaceholderIfVisible(
      canvas: canvas,
      engine: engine,
      hintText: hintText,
      hintStyle: hintStyle,
      textScaler: textScaler,
      textDirection: textDirection,
      maxWidth: maxTextWidth,
      scrollOffset: scrollOffset,
    );

    // 2. 若在动画期间存在非折叠选区，先以 halo 绘出窗口内选区底色。
    if (selection.isValid && !selection.isCollapsed && winCharLen > 0) {
      final wStart = (selStartWin ?? (selStart < winStart ? 0 : winCharLen))
          .clamp(0, winCharLen);
      final wEnd = (selEndWin ?? (selEnd > winEnd ? winCharLen : 0)).clamp(
        wStart,
        winCharLen,
      );
      if (wEnd > wStart) {
        final selBoxes = _windowPainter.getBoxesForSelection(
          TextSelection(baseOffset: wStart, extentOffset: wEnd),
        );
        final selPaint = Paint()..color = colors.halo;
        for (final box in selBoxes) {
          canvas.drawRect(box.toRect().shift(Offset(0, windowTopY)), selPaint);
        }
      }
    }

    // 3. 绘制窗口内静态文本段落。
    _windowPainter.paint(canvas, Offset(0, windowTopY));

    // 4a. 在精确占位盒基线处绘制每个入场字（`box.bottom` 即当前行真实基线）。
    final count = math.min(items.length, boxes.length);
    for (var i = 0; i < count; i++) {
      final item = items[i];
      if (item.isGhost) continue;
      final box = boxes[i];
      final left = box.left;
      final baselineY = windowTopY + box.bottom;
      final lineTopY = baselineY - strutBaseline;
      if (lineTopY + lineHeight < clipRect.top - 4 ||
          lineTopY > clipRect.bottom + 4) {
        continue;
      }

      final e = item.entering!;
      final t = now - e.bornMs;
      final op = stitchEaseOutCubic(t / StitchInputMotionSpec.enterFadeMs);
      if (op <= 0.001) continue;
      final slideProgress = stitchSpringStep(
        StitchInputMotionSpec.enterSlideZeta,
        StitchInputMotionSpec.enterSlideOmega,
        t,
      );
      final tx = -StitchInputMotionSpec.enterSlideOffset * (1 - slideProgress);
      final col = t < StitchInputMotionSpec.enterColorMs
          ? Color.lerp(
              colors.thread,
              colors.ink,
              stitchEaseOutCubic(t / StitchInputMotionSpec.enterColorMs),
            )!
          : colors.ink;
      _paintSingleGlyphAtBaseline(
        canvas: canvas,
        ch: e.ch,
        left: left + tx,
        baselineY: baselineY,
        style: textStyle.copyWith(color: col.withValues(alpha: col.a * op)),
        textScaler: textScaler,
        textDirection: textDirection,
      );
    }
    canvas.restore();

    // 4b. 绘制剪线退场残影：完整可见行上下各外扩 8dp 以保住上片抬起，部分滚出视口的行严格裁切。
    final em = textScaler.scale(textStyle.fontSize ?? 16.0);
    final scale = em / 16.0;
    final overflow = StitchInputMotionSpec.snipPaintOverflow * scale;
    var maxGhostBottom = windowTopY + _windowPainter.height;
    for (var i = 0; i < count; i++) {
      final item = items[i];
      if (!item.isGhost) continue;
      final g = item.ghost!;
      final age = math.max(0.0, now - g.deadMs);
      if (age >= StitchInputMotionSpec.outLifeMs) continue;

      final box = boxes[i];
      final isRtl = box.direction == TextDirection.rtl;
      final rawOriginX = isRtl ? box.right : box.left;
      final rawBaselineY = windowTopY + box.bottom;
      final rawContentBaselineY = rawBaselineY + scrollOffset;

      final double originX;
      final double baselineY;
      if (g.lockedContentBaselineY == null ||
          age <= 0.0 ||
          (rawContentBaselineY - g.lockedContentBaselineY!).abs() < 1.5) {
        g.lockedOriginX = rawOriginX;
        g.lockedContentBaselineY = rawContentBaselineY;
        originX = rawOriginX;
        baselineY = rawBaselineY;
      } else {
        // 自动折行回吸导致占位跳到上一行时，已剪开的上下片留在原行，不随回吸跳行。
        originX = g.lockedOriginX!;
        baselineY = g.lockedContentBaselineY! - scrollOffset;
      }

      final lineTopY = baselineY - strutBaseline;
      final lineBottomY = lineTopY + lineHeight;
      if (lineBottomY > maxGhostBottom) {
        maxGhostBottom = lineBottomY;
      }
      if (lineBottomY < clipRect.top - 4 || lineTopY > textAreaBottom + 4) {
        continue;
      }

      final isFullyVisibleLine =
          lineTopY >= clipRect.top - 0.5 && lineBottomY <= textAreaBottom + 0.5;
      final ghostClip = isFullyVisibleLine
          ? Rect.fromLTRB(
              clipRect.left,
              clipRect.top - overflow,
              clipRect.right,
              textAreaBottom + overflow,
            )
          : Rect.fromLTRB(
              clipRect.left,
              clipRect.top,
              clipRect.right,
              textAreaBottom,
            );

      _paintSnipGhost(
        canvas: canvas,
        ghost: g,
        age: age,
        width: item.width,
        widthFactor: item.wp,
        originX: originX,
        baselineY: baselineY,
        lineTopY: lineTopY,
        lineHeight: lineHeight,
        isRtl: isRtl,
        ghostClip: ghostClip,
        colors: colors,
        textStyle: textStyle,
        textScaler: textScaler,
        textDirection: textDirection,
        em: em,
        scale: scale,
      );
    }

    // 5. 量测当前帧动画后精确的光标与实线针脚起点。
    double targetCaretX;
    double targetCaretLocalY;
    if (caretPrecedingPlaceholderIdx != null &&
        caretPrecedingPlaceholderIdx! < boxes.length) {
      // 光标紧贴前置残影或入场字行尾缘，纵坐标由基线反推真实行顶，杜绝垂直偏移。
      final prevBox = boxes[caretPrecedingPlaceholderIdx!];
      targetCaretX = prevBox.direction == TextDirection.rtl
          ? prevBox.left
          : prevBox.right;
      targetCaretLocalY = (windowTopY + prevBox.bottom) - strutBaseline;
    } else if (caretWindowOffset != null) {
      final off = _windowPainter.getOffsetForCaret(
        TextPosition(
          offset: caretWindowOffset!,
          affinity: selection.isValid
              ? selection.affinity
              : TextAffinity.downstream,
        ),
        Rect.zero,
      );
      targetCaretX = off.dx;
      targetCaretLocalY = windowTopY + off.dy;
    } else {
      final fallback = renderEditable.getLocalRectForCaret(
        TextPosition(offset: caretLiveOffset),
      );
      targetCaretX = fallback.left;
      targetCaretLocalY = fallback.top;
    }
    final targetCaretContentY = targetCaretLocalY + scrollOffset;

    double? burstStartX;
    var burstMissing = false;
    if (engine.burstOn) {
      if (burstPlaceholderIdx != null && burstPlaceholderIdx! < boxes.length) {
        final bBox = boxes[burstPlaceholderIdx!];
        final bLocalY = (windowTopY + bBox.bottom) - strutBaseline;
        burstStartX = (bLocalY - targetCaretLocalY).abs() < 1.5
            ? bBox.left
            : 0.0;
      } else if (burstWindowOffset != null) {
        final bOff = _windowPainter.getOffsetForCaret(
          TextPosition(offset: burstWindowOffset!),
          Rect.zero,
        );
        final bLocalY = windowTopY + bOff.dy;
        burstStartX = (bLocalY - targetCaretLocalY).abs() < 1.5 ? bOff.dx : 0.0;
      } else if (engine.burstStartOffset != null &&
          engine.burstStartOffset! < winStart) {
        // 一针起点已落在上方更早的行，本行从行首起绘。
        burstStartX = 0.0;
      } else if (engine.burstStartGhostId != null) {
        burstMissing = true;
      } else {
        burstMissing = true;
      }
    }

    engine.applyMeasuredGeometry(
      targetCaretX: targetCaretX,
      targetCaretY: targetCaretContentY,
      burstStartX: burstStartX,
      burstMissing: burstMissing,
    );

    // 若退场残影让窗口暂时比现存文本多出一行，返回增量以防输入框提前收窄裁掉残影。
    if (engine.ghosts.isEmpty) return 0.0;
    final effectiveHeight = math.max(
      _windowPainter.height,
      maxGhostBottom - windowTopY,
    );
    return math.max(0.0, effectiveHeight - windowGeom.baseWindowHeight);
  }

  /// 绘制单个剪线残影：单次 layout 后分上下两片绕剪口行首端张开淡出，并绘制跟随收拢生长的剪口实线。
  void _paintSnipGhost({
    required Canvas canvas,
    required StitchDeletingGhost ghost,
    required double age,
    required double width,
    required double widthFactor,
    required double originX,
    required double baselineY,
    required double lineTopY,
    required double lineHeight,
    required bool isRtl,
    required Rect ghostClip,
    required QiaoyueColors colors,
    required TextStyle textStyle,
    required TextScaler textScaler,
    required TextDirection textDirection,
    required double em,
    required double scale,
  }) {
    final amp = stitchSnipAmplitude(ghost.seq);
    final splitP = stitchEaseOutCubic(age / StitchInputMotionSpec.snipSplitMs);
    final op = 1.0 - stitchClamp01(age / StitchInputMotionSpec.snipFadeMs);
    final cutY = baselineY - StitchInputMotionSpec.snipCutBaselineRatio * em;
    final overshoot = StitchInputMotionSpec.snipCutOvershoot * scale;
    final cutStroke = StitchInputMotionSpec.snipCutStroke * scale;
    final cutLen = stitchSnipCutLength(
      width: width,
      widthFactor: widthFactor,
      scale: scale,
    );
    final cutOp = stitchSnipCutOpacity(
      ageMs: age,
      cutLength: cutLen,
      scale: scale,
    );
    if (op <= 0.001 && cutOp <= 0.001) return;

    final glyphLeft = isRtl ? originX - width : originX;
    final hingeX = originX;
    final cutLeft = isRtl
        ? originX - width - overshoot
        : originX + width + overshoot - cutLen;

    canvas.save();
    canvas.clipRect(ghostClip);

    if (op > 0.001) {
      final isEmoji = isStitchColorEmoji(ghost.ch);
      final col = isEmoji
          ? colors.ink
          : Color.lerp(
              colors.ink,
              colors.thread,
              stitchEaseOutCubic(age / StitchInputMotionSpec.deleteColorMs),
            )!;
      final glyphColor = isEmoji
          ? colors.ink
          : col.withValues(alpha: col.a * op);
      // 残影字形仅 layout 一次，再分上下两个 clipRect 各画一次。
      _glyphPainter
        ..text = TextSpan(
          text: ghost.ch,
          style: textStyle.copyWith(color: glyphColor),
        )
        ..textScaler = textScaler
        ..textDirection = textDirection
        ..layout();
      final glyphBaseline = _glyphPainter.computeDistanceToActualBaseline(
        TextBaseline.alphabetic,
      );
      final glyphTop = baselineY - glyphBaseline;

      if (splitP <= 0.0001) {
        if (isEmoji && op < 0.999) {
          final layerRect = Rect.fromLTWH(
            glyphLeft - 4.0 * scale,
            math.min(lineTopY, glyphTop) - 4.0 * scale,
            math.max(width, _glyphPainter.width) + 8.0 * scale,
            math.max(lineHeight, _glyphPainter.height) + 8.0 * scale,
          ).intersect(ghostClip);
          if (!layerRect.isEmpty) {
            canvas.saveLayer(
              layerRect,
              Paint()..color = Color.fromRGBO(0, 0, 0, op),
            );
            _glyphPainter.paint(canvas, Offset(glyphLeft, glyphTop));
            canvas.restore();
          }
        } else {
          _glyphPainter.paint(canvas, Offset(glyphLeft, glyphTop));
        }
      } else {
        final lift = StitchInputMotionSpec.snipLift * scale * amp * splitP;
        final dirSign = isRtl ? -1.0 : 1.0;
        final upperRad =
            dirSign *
            StitchInputMotionSpec.snipUpperTurnDeg *
            (math.pi / 180.0) *
            amp *
            splitP;
        final lowerRad =
            dirSign *
            StitchInputMotionSpec.snipLowerTurnDeg *
            (math.pi / 180.0) *
            amp *
            splitP;

        final glyphW = math.max(width, _glyphPainter.width);
        final clipLeft = glyphLeft - glyphW * 0.5 - 4.0 * scale;
        final clipRight = glyphLeft + glyphW * 1.5 + 4.0 * scale;
        final upperLocalClip = Rect.fromLTRB(
          clipLeft,
          math.min(lineTopY, glyphTop) - lineHeight,
          clipRight,
          cutY,
        );
        final lowerLocalClip = Rect.fromLTRB(
          clipLeft,
          cutY,
          clipRight,
          math.max(lineTopY + lineHeight, glyphTop + _glyphPainter.height) +
              lineHeight,
        );

        final useEmojiLayer = isEmoji && op < 0.999;
        var drewLayer = false;
        if (useEmojiLayer) {
          final pad = lift + StitchInputMotionSpec.snipPaintOverflow * scale;
          final layerRect = Rect.fromLTRB(
            glyphLeft - glyphW,
            math.min(lineTopY, glyphTop) - pad,
            glyphLeft + glyphW * 2.0,
            math.max(lineTopY + lineHeight, glyphTop + _glyphPainter.height) +
                pad,
          ).intersect(ghostClip);
          if (!layerRect.isEmpty) {
            canvas.saveLayer(
              layerRect,
              Paint()..color = Color.fromRGBO(0, 0, 0, op),
            );
            drewLayer = true;
          }
        }

        if (!useEmojiLayer || drewLayer) {
          // 上片：以剪口行首端为铰点上移并张开（LTR −8° / RTL +8°）。
          canvas.save();
          canvas.translate(hingeX, cutY - lift);
          canvas.rotate(upperRad);
          canvas.translate(-hingeX, -cutY);
          canvas.clipRect(upperLocalClip);
          _glyphPainter.paint(canvas, Offset(glyphLeft, glyphTop));
          canvas.restore();

          // 下片：同一铰点下移并张开（LTR +6° / RTL −6°）。
          canvas.save();
          canvas.translate(hingeX, cutY + lift);
          canvas.rotate(lowerRad);
          canvas.translate(-hingeX, -cutY);
          canvas.clipRect(lowerLocalClip);
          _glyphPainter.paint(canvas, Offset(glyphLeft, glyphTop));
          canvas.restore();

          if (drewLayer) {
            canvas.restore();
          }
        }
      }
    }

    if (cutOp > 0.001) {
      canvas.drawRect(
        Rect.fromLTWH(cutLeft, cutY - cutStroke / 2.0, cutLen, cutStroke),
        Paint()
          ..color = colors.stitch.withValues(alpha: colors.stitch.a * cutOp),
      );
    }

    canvas.restore();
  }

  /// 绘制丝线针脚（实线输入针脚与导航尾迹）与 2×20 茜色光标。
  void _paintThreadsAndCaret({
    required Canvas canvas,
    required ChatInputMotionEngine engine,
    required QiaoyueColors colors,
    required double scrollOffset,
    required double lineHeight,
  }) {
    final collapsed = engine.isSelectionCollapsed;
    final cxv = engine.caretX.x;
    final cyLocal = engine.caretY.x - scrollOffset;
    final lineY = cyLocal + lineHeight - 2.0;

    if (collapsed && !engine.reducedMotion) {
      final solidWidth = cxv - engine.threadX.x;
      final trailWidth = (cxv - engine.trailX.x).abs();

      if ((engine.burstOn || engine.threadRetracting) && solidWidth > 0.8) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(engine.threadX.x, lineY, solidWidth, 1.5),
            const Radius.circular(1),
          ),
          Paint()..color = colors.thread,
        );
      }

      if (engine.mode == StitchEditMode.nav && trailWidth > 1.5) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(
              math.min(engine.trailX.x, cxv),
              lineY,
              trailWidth,
              1.5,
            ),
            const Radius.circular(1),
          ),
          Paint()..color = colors.thread.withValues(alpha: 0.8),
        );
      }
    }

    if (engine.focused && collapsed) {
      final op = engine.blinkOpacity.clamp(0.0, 1.0);
      if (op > 0.001) {
        final caretH = math.max(12.0, lineHeight - 4.0);
        final caretTop = cyLocal + (lineHeight - caretH) / 2.0;
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(cxv - 1.0, caretTop, 2.0, caretH),
            const Radius.circular(1),
          ),
          Paint()..color = colors.accent.withValues(alpha: op),
        );
      }
    }
  }

  _CachedWindowGeometry? _resolveVisibleAffectedWindow({
    required RenderEditable renderEditable,
    required ChatInputMotionEngine engine,
    required String text,
    required double scrollOffset,
    required double lineHeight,
  }) {
    if (text.isEmpty) {
      return _CachedWindowGeometry(
        start: 0,
        end: 0,
        truncated: false,
        windowTopY: -scrollOffset,
        baseWindowHeight: lineHeight,
      );
    }

    var earliest = text.length;
    for (final e in engine.entering) {
      if (e.offset < earliest) earliest = e.offset;
    }
    for (final g in engine.ghosts) {
      if (g.anchorOffset < earliest) earliest = g.anchorOffset;
    }
    earliest = earliest.clamp(0, text.length);

    if (identical(_cachedWinText, text) &&
        _cachedWinScroll == scrollOffset &&
        _cachedWinEditableSize == renderEditable.size &&
        _cachedWinEarliest == earliest &&
        _cachedWinStyleKey == _widthCacheStyleKey) {
      return _cachedWinGeometry;
    }

    final topPos = renderEditable.getPositionForPoint(
      renderEditable.localToGlobal(Offset.zero),
    );
    final botPos = renderEditable.getPositionForPoint(
      renderEditable.localToGlobal(
        Offset(
          renderEditable.size.width,
          renderEditable.size.height + lineHeight,
        ),
      ),
    );
    final visStart = renderEditable
        .getLineAtOffset(topPos)
        .start
        .clamp(0, text.length);
    final visEnd = renderEditable
        .getLineAtOffset(botPos)
        .end
        .clamp(visStart, text.length);

    _CachedWindowGeometry? resolved;
    if (earliest <= visEnd) {
      final affectedLine = renderEditable.getLineAtOffset(
        TextPosition(offset: earliest),
      );
      var winStart = affectedLine.start.clamp(0, text.length);
      // 若受影响行属于自动折行延续，前移一行以覆盖单词回吸到上一行的平滑重排。
      if (winStart > 0 && text.codeUnitAt(winStart - 1) != 0x0A) {
        final prevLine = renderEditable.getLineAtOffset(
          TextPosition(offset: winStart - 1),
        );
        winStart = prevLine.start.clamp(0, winStart);
      }
      // 活跃编辑落在视口上方之外时截断至可见顶行，不扫描视口外大段内容。
      if (earliest < visStart) {
        winStart = visStart;
      }
      final cappedEnd = math.min(text.length, winStart + _maxWindowChars);
      final winEnd = math.min(visEnd, cappedEnd);
      if (winEnd >= winStart) {
        final windowTopY = winStart == 0
            ? -scrollOffset
            : renderEditable
                  .getLocalRectForCaret(TextPosition(offset: winStart))
                  .top;
        final baseEndBottom = renderEditable
            .getLocalRectForCaret(TextPosition(offset: winEnd))
            .bottom;
        resolved = _CachedWindowGeometry(
          start: winStart,
          end: winEnd,
          truncated: winEnd < visEnd,
          windowTopY: windowTopY,
          baseWindowHeight: math.max(lineHeight, baseEndBottom - windowTopY),
        );
      }
    }

    _cachedWinText = text;
    _cachedWinScroll = scrollOffset;
    _cachedWinEditableSize = renderEditable.size;
    _cachedWinEarliest = earliest;
    _cachedWinStyleKey = _widthCacheStyleKey;
    _cachedWinGeometry = resolved;
    return resolved;
  }

  double _measureLiveWidth({
    required RenderEditable renderEditable,
    required String text,
    required int offset,
    required String ch,
    required TextStyle textStyle,
    required TextScaler textScaler,
    required TextDirection textDirection,
  }) {
    final end = offset + ch.length;
    if (offset >= 0 && end <= text.length) {
      final boxes = renderEditable.getBoxesForSelection(
        TextSelection(baseOffset: offset, extentOffset: end),
      );
      if (boxes.isNotEmpty) {
        final w = boxes.first.right - boxes.first.left;
        if (w > 0.1) return w;
      }
    }
    return _measureCachedWidth(ch, textStyle, textScaler, textDirection);
  }

  double _measureCachedWidth(
    String ch,
    TextStyle style,
    TextScaler textScaler,
    TextDirection textDirection,
  ) {
    final cached = _widthCache.remove(ch);
    if (cached != null) {
      _widthCache[ch] = cached;
      return cached;
    }
    _glyphPainter
      ..text = TextSpan(text: ch, style: style)
      ..textScaler = textScaler
      ..textDirection = textDirection
      ..layout();
    final width = _glyphPainter.width;
    if (_widthCache.length >= _maxWidthCacheEntries) {
      _widthCache.remove(_widthCache.keys.first);
    }
    _widthCache[ch] = width;
    return width;
  }

  void _paintPlaceholderIfVisible({
    required Canvas canvas,
    required ChatInputMotionEngine engine,
    required String hintText,
    required TextStyle hintStyle,
    required TextScaler textScaler,
    required TextDirection textDirection,
    required double maxWidth,
    required double scrollOffset,
  }) {
    final op = engine.placeholderOpacity.clamp(0.0, 1.0);
    if (op <= 0.001 || hintText.isEmpty || maxWidth <= 0) return;
    final baseColor = hintStyle.color ?? const Color(0xFF5E5A52);
    _glyphPainter
      ..text = TextSpan(
        text: hintText,
        style: hintStyle.copyWith(
          color: baseColor.withValues(alpha: baseColor.a * op),
        ),
      )
      ..maxLines = 1
      ..ellipsis = '…'
      ..textScaler = textScaler
      ..textDirection = textDirection
      ..layout(maxWidth: maxWidth);
    _glyphPainter.paint(
      canvas,
      Offset(engine.placeholderOffsetX, -scrollOffset),
    );
    _glyphPainter
      ..maxLines = null
      ..ellipsis = null;
  }

  double _resolveStrutBaseline({
    required TextStyle textStyle,
    required TextScaler textScaler,
    required TextDirection textDirection,
  }) {
    final cached = _cachedStrutBaseline;
    if (cached != null) return cached;
    _glyphPainter
      ..text = TextSpan(text: ' ', style: textStyle)
      ..textScaler = textScaler
      ..textDirection = textDirection
      ..layout();
    final baseline = _glyphPainter.computeDistanceToActualBaseline(
      TextBaseline.alphabetic,
    );
    _cachedStrutBaseline = baseline;
    return baseline;
  }

  void _paintSingleGlyphAtBaseline({
    required Canvas canvas,
    required String ch,
    required double left,
    required double baselineY,
    required TextStyle style,
    required TextScaler textScaler,
    required TextDirection textDirection,
  }) {
    _glyphPainter
      ..text = TextSpan(text: ch, style: style)
      ..textScaler = textScaler
      ..textDirection = textDirection
      ..layout();
    final glyphBaseline = _glyphPainter.computeDistanceToActualBaseline(
      TextBaseline.alphabetic,
    );
    _glyphPainter.paint(canvas, Offset(left, baselineY - glyphBaseline));
  }

  void _syncWidthCacheStyle(
    TextStyle style,
    TextScaler textScaler,
    TextDirection textDirection,
  ) {
    final key = Object.hash(
      style.fontFamily,
      style.fontSize,
      style.height,
      style.fontWeight,
      style.letterSpacing,
      textScaler,
      textDirection,
    );
    if (_widthCacheStyleKey != key) {
      _widthCacheStyleKey = key;
      _widthCache.clear();
      _cachedStrutBaseline = null;
    }
  }

  static double _estimateFallbackWidth(String ch) {
    if (ch == ' ') return 4.5;
    return ch.isNotEmpty && ch.codeUnitAt(0) >= 0x2E80 ? 16.0 : 9.0;
  }

  void dispose() {
    _windowPainter.dispose();
    _glyphPainter.dispose();
    _widthCache.clear();
    _cachedWinText = null;
    _cachedWinGeometry = null;
  }
}

final class _CachedWindowGeometry {
  const _CachedWindowGeometry({
    required this.start,
    required this.end,
    required this.truncated,
    required this.windowTopY,
    required this.baseWindowHeight,
  });

  final int start;
  final int end;
  final bool truncated;
  final double windowTopY;
  final double baseWindowHeight;
}

final class _WindowPlaceholderItem {
  const _WindowPlaceholderItem({
    required this.isGhost,
    required this.entering,
    required this.ghost,
    required this.width,
    required this.wp,
  });

  final bool isGhost;
  final StitchEnteringGlyph? entering;
  final StitchDeletingGhost? ghost;
  final double width;
  final double wp;
}
