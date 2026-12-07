/// 聊天输入框「穿针」动效物理与稀疏编辑状态引擎。
///
/// 输入：文本与选区快照（[TextEditingValue]）、聚焦状态、帧步长 `dt`、
/// 视口量测坐标（光标落点、自然高度、针脚与拆线起点）及减少动态效果偏好。
/// 输出：活跃入场字列表、退场抽线残影列表、光标/高度/针脚/尾迹弹簧位置、
/// 光标闪烁透明度与占位提示插值进度。
/// 副作用：无；不持有 Ticker、Timer 或 BuildContext，由外层组件统一驱动生命周期。
library;

import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'chat_input_motion_physics.dart';

export 'chat_input_motion_physics.dart';

/// 穿针动效核心状态机。
final class ChatInputMotionEngine {
  ChatInputMotionEngine({double initialHeight = 40, bool reducedMotion = false})
    : this._internal(
        initialHeight: initialHeight,
        reducedMotion: reducedMotion,
      );

  ChatInputMotionEngine._internal({
    required double initialHeight,
    required this._reducedMotion,
  }) : height = StitchSpring1D(initialHeight);

  final StitchSpring1D caretX = StitchSpring1D(0);

  /// 光标纵坐标始终以文本内容坐标系存储，绘制时再减滚动偏移，确保拖动滚动零漂移。
  final StitchSpring1D caretY = StitchSpring1D(0);
  final StitchSpring1D height;
  final StitchSpring1D trailX = StitchSpring1D(0);
  final StitchSpring1D threadX = StitchSpring1D(0);

  final List<StitchEnteringGlyph> _entering = <StitchEnteringGlyph>[];
  final List<StitchDeletingGhost> _ghosts = <StitchDeletingGhost>[];

  TextEditingValue _value = TextEditingValue.empty;
  TextRange _heldComposing = TextRange.empty;
  StitchEditMode _mode = StitchEditMode.nav;
  bool _reducedMotion;
  bool _focused = false;
  bool _heightInitialized = false;
  bool _caretInitialized = false;
  bool _dirty = false;

  double _clockMs = 0;
  int _nextId = 1;

  // 连续输入（一针）实线丝线状态。
  bool _burstOn = false;
  int? _burstStartOffset;
  int? _burstStartGhostId;
  bool _threadRetracting = false;
  bool _burstTimerNeedsReset = false;

  // 回针拆线（虚线）状态。
  bool _ripOn = false;
  double _ripLeft = 0;

  // 占位文案线性渐隐与右移进度（1 = 完全显示，0 = 隐藏）。
  double _placeholder = 1.0;

  // 光标闪烁状态（500ms 停手后 530ms 节拍，200ms 渐隐渐显）。
  bool _blinkVisible = true;
  double _blinkOpacity = 1.0;
  double _blinkFrom = 1.0;
  double _blinkTo = 1.0;
  double _blinkElapsedMs = 0;
  bool _blinkFading = false;

  /// 当进入活跃编辑且需要刷新 650ms 停手倒计时时为 true，外层读取后清零。
  bool consumeBurstTimerReset() {
    if (!_burstTimerNeedsReset) return false;
    _burstTimerNeedsReset = false;
    return true;
  }

  TextEditingValue get value => _value;
  StitchEditMode get mode => _mode;
  bool get reducedMotion => _reducedMotion;
  bool get focused => _focused;
  double get clockMs => _clockMs;
  bool get heightInitialized => _heightInitialized;
  bool get caretInitialized => _caretInitialized;
  bool get burstOn => _burstOn;
  int? get burstStartOffset => _burstStartOffset;
  int? get burstStartGhostId => _burstStartGhostId;
  bool get threadRetracting => _threadRetracting;
  bool get ripOn => _ripOn;
  double get ripLeft => _ripLeft;
  double get placeholderOpacity => _placeholder;
  double get placeholderOffsetX =>
      (1 - _placeholder) * StitchInputMotionSpec.placeholderSlideOffset;
  bool get blinkVisible => _blinkVisible;
  double get blinkOpacity => _blinkOpacity;
  bool get isSelectionCollapsed =>
      _value.selection.isValid && _value.selection.isCollapsed;
  int get selectionExtent =>
      _value.selection.isValid ? _value.selection.extentOffset : 0;

  List<StitchEnteringGlyph> get entering => _entering;
  List<StitchDeletingGhost> get ghosts => _ghosts;
  bool get hasActiveGlyphs => _entering.isNotEmpty || _ghosts.isNotEmpty;

  /// 是否仍有未静止弹簧、活跃字形、闪烁淡入淡出或占位过渡需要帧驱动。
  bool get isPhysicsActive {
    if (_reducedMotion) return false;
    if (_dirty) return true;
    if (!caretX.isSettled || !caretY.isSettled || !height.isSettled) {
      return true;
    }
    if (_mode != StitchEditMode.type &&
        (trailX.x != caretX.x || trailX.v != 0)) {
      return true;
    }
    if (_threadRetracting) return true;
    final targetPh = _value.text.isEmpty ? 1.0 : 0.0;
    if (_placeholder != targetPh) return true;
    if (_blinkFading) return true;
    if (_entering.isNotEmpty || _ghosts.isNotEmpty) return true;
    return false;
  }

  /// 更新系统「减少动态效果」设置；开启时立刻清空一切过程态并归位。
  void setReducedMotion(bool reduced) {
    if (_reducedMotion == reduced) return;
    _reducedMotion = reduced;
    if (reduced) {
      _entering.clear();
      _ghosts.clear();
      _heldComposing = TextRange.empty;
      _burstOn = false;
      _burstStartOffset = null;
      _burstStartGhostId = null;
      _threadRetracting = false;
      _ripOn = false;
      _dirty = false;
      caretX.snap(caretX.target);
      caretY.snap(caretY.target);
      height.snap(height.target);
      trailX.snap(caretX.x);
      threadX.snap(caretX.x);
      _placeholder = _value.text.isEmpty ? 1.0 : 0.0;
      _blinkFading = false;
      _blinkOpacity = _blinkVisible ? 1.0 : 0.0;
    }
  }

  /// 初始化视口高度，避免首次挂载产生无意义的弹跳。
  void initializeHeight(double value) {
    height.snap(value);
    _heightInitialized = true;
  }

  /// 更新目标视口高度；返回目标是否变化。
  bool setTargetHeight(double value) {
    if (!_heightInitialized) {
      initializeHeight(value);
      return false;
    }
    if ((height.target - value).abs() < 0.05) return false;
    if (_reducedMotion) {
      height.snap(value);
      return true;
    }
    height.target = value;
    return true;
  }

  /// 更新聚焦态；失焦时立即收拢当前针脚丝线并停止闪烁。
  void setFocused(bool focused) {
    if (_focused == focused) return;
    _focused = focused;
    if (focused) {
      recordActivity();
    } else {
      endBurst();
      _blinkFading = false;
      _blinkVisible = true;
      _blinkOpacity = 1.0;
    }
  }

  /// 任何输入或移动都让光标立刻常亮（0ms 过渡）。
  void recordActivity() {
    _blinkVisible = true;
    _blinkOpacity = 1.0;
    _blinkFrom = 1.0;
    _blinkTo = 1.0;
    _blinkElapsedMs = 0;
    _blinkFading = false;
  }

  /// 停手 500ms 后每 530ms 触发一次 200ms 渐隐/渐显节拍。
  void toggleBlink() {
    if (!_focused || !isSelectionCollapsed) return;
    _blinkVisible = !_blinkVisible;
    final target = _blinkVisible ? 1.0 : 0.0;
    if (_reducedMotion) {
      _blinkOpacity = target;
      _blinkFading = false;
      return;
    }
    _blinkFrom = _blinkOpacity;
    _blinkTo = target;
    _blinkElapsedMs = 0;
    _blinkFading = true;
  }

  /// 停手 650ms、失焦或点击导航时结束当前一针，启动实线丝线收线入针。
  void endBurst() {
    if (!_burstOn) return;
    _burstOn = false;
    _burstStartOffset = null;
    _burstStartGhostId = null;
    if (!_reducedMotion) {
      _threadRetracting = true;
    }
  }

  /// 起点字已被彻底删净且残影消失时静默结束一针，不再空拉收线。
  void cancelBurstSilently() {
    _burstOn = false;
    _burstStartOffset = null;
    _burstStartGhostId = null;
    _threadRetracting = false;
  }

  /// 同步新的 [TextEditingValue]；`instant` 为 true 时跳过字形出入场（用于发送后清空）。
  void handleValueChange(TextEditingValue next, {bool instant = false}) {
    final prev = _value;
    final diff = computeStitchTextDiff(prev.text, next.text);
    final prevComp = _validRange(prev.composing, prev.text.length);
    final nextComp = _validRange(next.composing, next.text.length);

    if (diff == null) {
      final heldCommitted = _commitReleasedHeld(prev, next, nextComp);
      final selChanged = prev.selection != next.selection;
      _value = next;
      if (heldCommitted) {
        _mode = StitchEditMode.type;
        recordActivity();
      } else if (selChanged) {
        _mode = StitchEditMode.nav;
        endBurst();
        recordActivity();
        if (!_reducedMotion) _dirty = true;
      }
      return;
    }

    _value = next;
    _mode = StitchEditMode.type;
    recordActivity();

    if (_reducedMotion || instant) {
      _entering.clear();
      _ghosts.clear();
      _heldComposing = TextRange.empty;
      _ripOn = false;
      endBurst();
      if (_reducedMotion) {
        _placeholder = next.text.isEmpty ? 1.0 : 0.0;
      }
      return;
    }

    final firstEntered = _applyDiff(
      prevText: prev.text,
      diff: diff,
      prevComp: prevComp,
      nextComp: nextComp,
    );

    if (firstEntered != null) {
      _bumpBurst(firstEntered.offset);
    } else if (diff.deletedLength > 0 && _burstOn) {
      _burstTimerNeedsReset = true;
    }
    _dirty = true;
  }

  /// 步进全部物理弹簧并清理已结束的入场字与抽线残影。
  void step(double dtSeconds) {
    if (_reducedMotion) return;
    final dt = dtSeconds.clamp(0.0, 0.05);
    _dirty = false;
    _clockMs += dt * 1000.0;

    caretX.step(
      StitchInputMotionSpec.caretZeta,
      StitchInputMotionSpec.caretOmega,
      dt,
    );
    caretY.step(
      StitchInputMotionSpec.caretZeta,
      StitchInputMotionSpec.caretOmega,
      dt,
    );
    height.step(
      StitchInputMotionSpec.heightZeta,
      StitchInputMotionSpec.heightOmega,
      dt,
    );

    trailX.target = caretX.x;
    if (_mode == StitchEditMode.type) {
      trailX.snap(caretX.x);
    } else {
      trailX.step(
        StitchInputMotionSpec.navTrailZeta,
        StitchInputMotionSpec.navTrailOmega,
        dt,
      );
    }

    if (!_burstOn) {
      threadX.target = caretX.x;
      if (!_threadRetracting || (threadX.x - caretX.x).abs() < 0.8) {
        threadX.snap(caretX.x);
        _threadRetracting = false;
      } else {
        threadX.step(
          StitchInputMotionSpec.threadRetractZeta,
          StitchInputMotionSpec.threadRetractOmega,
          dt,
        );
      }
    }

    final targetPh = _value.text.isEmpty ? 1.0 : 0.0;
    final deltaPh = targetPh - _placeholder;
    final maxStepPh = dt / StitchInputMotionSpec.placeholderDurationSec;
    if (deltaPh.abs() <= maxStepPh) {
      _placeholder = targetPh;
    } else {
      _placeholder += deltaPh > 0 ? maxStepPh : -maxStepPh;
    }

    if (_blinkFading) {
      _blinkElapsedMs += dt * 1000.0;
      final u = stitchClamp01(
        _blinkElapsedMs / StitchInputMotionSpec.blinkFadeMs,
      );
      final eased = Curves.easeInOut.transform(u);
      _blinkOpacity = _blinkFrom + (_blinkTo - _blinkFrom) * eased;
      if (u >= 1.0) {
        _blinkOpacity = _blinkTo;
        _blinkFading = false;
      }
    }

    _pruneExpired();
  }

  /// 回填由当前帧视口量测得到的光标与针脚几何目标。
  void applyMeasuredGeometry({
    required double targetCaretX,
    required double targetCaretY,
    required bool ripActive,
    required double ripStartX,
    double? burstStartX,
    bool burstMissing = false,
  }) {
    if (!_caretInitialized) {
      caretX.snap(targetCaretX);
      caretY.snap(targetCaretY);
      trailX.snap(targetCaretX);
      threadX.snap(targetCaretX);
      _caretInitialized = true;
    } else if (_reducedMotion) {
      caretX.snap(targetCaretX);
      caretY.snap(targetCaretY);
      trailX.snap(targetCaretX);
      threadX.snap(targetCaretX);
    } else if (_mode == StitchEditMode.type) {
      // 输入/删除时光标直接贴合落点，不再叠加弹簧避免二次延迟；换行同理直接落入新行。
      if ((caretX.x - targetCaretX).abs() > 0.05 ||
          (caretY.x - targetCaretY).abs() > 0.05) {
        _dirty = true;
      }
      caretX.snap(targetCaretX);
      caretY.snap(targetCaretY);
      trailX.snap(targetCaretX);
    } else {
      if ((targetCaretY - caretY.target).abs() > 1.0) {
        // 点按换行时尾迹从新行重新起算，不横扫跨行。
        trailX.snap(targetCaretX);
      }
      caretX.target = targetCaretX;
      caretY.target = targetCaretY;
    }

    _ripOn = !_reducedMotion && ripActive;
    _ripLeft = ripStartX;

    if (_burstOn) {
      if (burstMissing) {
        cancelBurstSilently();
      } else if (burstStartX != null) {
        threadX.snap(burstStartX);
      }
    }
  }

  /// 光标处紧邻左侧连续残影中最左端残影的 id（无残影返回 null）。
  int? leftmostGhostIdBeforeCaret() {
    if (_ghosts.isEmpty || !isSelectionCollapsed) return null;
    final caretOff = selectionExtent;
    for (final ghost in _ghosts) {
      if (ghost.anchorOffset == caretOff) return ghost.id;
    }
    return null;
  }

  void _pruneExpired() {
    if (_entering.isNotEmpty) {
      _entering.removeWhere(
        (e) => _clockMs - e.bornMs >= StitchInputMotionSpec.inLifeMs,
      );
    }
    if (_ghosts.isNotEmpty) {
      var removedBurstGhost = false;
      _ghosts.removeWhere((g) {
        final expired = _clockMs - g.deadMs >= StitchInputMotionSpec.outLifeMs;
        if (expired && _burstStartGhostId == g.id) {
          removedBurstGhost = true;
        }
        return expired;
      });
      if (removedBurstGhost) {
        cancelBurstSilently();
      }
    }
  }

  StitchEnteringGlyph? _applyDiff({
    required String prevText,
    required StitchTextDiff diff,
    required TextRange prevComp,
    required TextRange nextComp,
  }) {
    final p = diff.position;
    final del = diff.deletedLength;
    final end = p + del;
    final ins = diff.inserted;
    final delta = ins.length - del;

    // 1. 维护既有活跃入场字偏移（删除范围内剔除，删除范围之后平移）。
    for (var i = _entering.length - 1; i >= 0; i--) {
      final e = _entering[i];
      if (e.offset >= p && e.offset < end) {
        _entering.removeAt(i);
      } else if (e.offset >= end) {
        e.offset += delta;
      }
    }

    // 2. 维护既有残影锚点与新删除残影的相对顺序，确保与全量字符序列严格同构：
    //    - 锚点 < p：位于删除前，保持不变；
    //    - 锚点 == p：紧邻删除起点左侧，始终排在新删残影之前；
    //    - 锚点 in (p, end]：原位于删除起点右侧，归并到 p 并排在新删残影之后；
    //    - 锚点 > end：位于修改后，平移 delta。
    final beforeDeletedGhosts = <StitchDeletingGhost>[];
    final beforeAtP = <StitchDeletingGhost>[];
    final afterAtP = <StitchDeletingGhost>[];
    final afterDeletedGhosts = <StitchDeletingGhost>[];
    for (final g in _ghosts) {
      if (g.anchorOffset < p) {
        beforeDeletedGhosts.add(g);
      } else if (g.anchorOffset == p) {
        beforeAtP.add(g);
      } else if (g.anchorOffset <= end) {
        g.anchorOffset = p;
        afterAtP.add(g);
      } else {
        g.anchorOffset += delta;
        afterDeletedGhosts.add(g);
      }
    }

    // 3. 为本次删除的文本生成抽线残影（有界上限，输入法替换候选不产生残影）。
    final newGhosts = <StitchDeletingGhost>[];
    int? burstKilledGhostId;
    final isComposingReplace = prevComp.isValid && ins.isNotEmpty;
    if (del > 0 && !isComposingReplace) {
      // 超大选区删除只切片末尾有界区间再拆字素，避免对上万字执行整段拆字与对象分配。
      const fastBulkCodeUnitThreshold =
          StitchInputMotionSpec.maxFullBulkAnimateChars * 4;
      final bool fastBulkDelete = del > fastBulkCodeUnitThreshold;
      final int sliceStart;
      if (fastBulkDelete) {
        var s = end - StitchInputMotionSpec.maxBulkDeleteGhosts * 4;
        if (s < p) s = p;
        if (s > p && s < end) {
          final cu = prevText.codeUnitAt(s);
          if (cu >= 0xDC00 && cu <= 0xDFFF) s++;
        }
        sliceStart = s;
      } else {
        sliceStart = p;
      }
      final deletedSlice = prevText.substring(sliceStart, end);
      final units = _splitAnimatableUnits(deletedSlice, baseOffset: sliceStart);
      final startIndex =
          fastBulkDelete ||
              units.length > StitchInputMotionSpec.maxFullBulkAnimateChars
          ? math.max(
              0,
              units.length - StitchInputMotionSpec.maxBulkDeleteGhosts,
            )
          : 0;
      for (var i = startIndex; i < units.length; i++) {
        final unit = units[i];
        if (unit.ch == '\n') continue;
        final wasHeld =
            _heldComposing.isValid &&
            unit.offset >= _heldComposing.start &&
            unit.offset < _heldComposing.end;
        if (wasHeld) continue;
        final ghost = StitchDeletingGhost(
          id: _nextId++,
          anchorOffset: p,
          ch: unit.ch,
          deadMs: _clockMs,
        );
        if (_burstStartOffset != null && unit.offset == _burstStartOffset) {
          burstKilledGhostId = ghost.id;
        }
        newGhosts.add(ghost);
      }
    }

    _ghosts
      ..clear()
      ..addAll(beforeDeletedGhosts)
      ..addAll(beforeAtP)
      ..addAll(newGhosts)
      ..addAll(afterAtP)
      ..addAll(afterDeletedGhosts);
    _trimGhostsToBudget();

    // 4. 更新一针起点锚点。
    if (_burstStartOffset != null) {
      final start = _burstStartOffset!;
      if (start >= p && start < end) {
        _burstStartOffset = null;
        if (burstKilledGhostId != null) {
          _burstStartGhostId = burstKilledGhostId;
        } else {
          cancelBurstSilently();
        }
      } else if (start >= end) {
        _burstStartOffset = start + delta;
      }
    }

    // 5. 更新拼音组字挂起区间，并对上屏的挂起字补发「只换色与滑入、不重展字宽」入场。
    final committedFirst = _updateHeldComposingAfterEdit(
      p: p,
      del: del,
      insLen: ins.length,
      nextComp: nextComp,
    );

    // 6. 为本次新增文本生成入场字形。
    StitchEnteringGlyph? firstFresh;
    if (ins.isNotEmpty) {
      // 超大粘贴（如数万字）直接截取尾部有界区间再拆字素，严格保证 O(1) 分配与耗时。
      const fastBulkCodeUnitThreshold =
          StitchInputMotionSpec.maxFullBulkAnimateChars * 4;
      final bool fastBulkInsert = ins.length > fastBulkCodeUnitThreshold;
      var tailStartInIns = 0;
      if (fastBulkInsert) {
        var s = ins.length - StitchInputMotionSpec.maxBulkTailAnimateChars * 4;
        if (s < 0) s = 0;
        if (s > 0 && s < ins.length) {
          final cu = ins.codeUnitAt(s);
          if (cu >= 0xDC00 && cu <= 0xDFFF) s++;
        }
        tailStartInIns = s;
      }
      final animSlice = tailStartInIns == 0
          ? ins
          : ins.substring(tailStartInIns);
      final units = _splitAnimatableUnits(
        animSlice,
        baseOffset: p + tailStartInIns,
      );
      final nonNewlineCount = units.where((u) => u.ch != '\n').length;
      final bulkMode =
          fastBulkInsert ||
          nonNewlineCount > StitchInputMotionSpec.maxFullBulkAnimateChars;
      final startIdx = bulkMode
          ? math.max(
              0,
              units.length - StitchInputMotionSpec.maxBulkTailAnimateChars,
            )
          : 0;

      // 统计本次实际参与错峰的非换行字符数。
      var animCount = 0;
      for (var i = startIdx; i < units.length; i++) {
        final u = units[i];
        if (u.ch == '\n') continue;
        final hold = _isHeldComposingUnit(u.ch, u.offset, nextComp);
        if (!hold) animCount++;
      }
      final stagger = animCount > 1
          ? math.min(
              StitchInputMotionSpec.staggerStepMs,
              StitchInputMotionSpec.staggerMaxSpanMs / (animCount - 1),
            )
          : 0.0;

      var staggerIndex = 0;
      for (var i = startIdx; i < units.length; i++) {
        final u = units[i];
        if (u.ch == '\n') continue;
        final hold = _isHeldComposingUnit(u.ch, u.offset, nextComp);
        if (hold) continue;
        final entry = StitchEnteringGlyph(
          id: _nextId++,
          offset: u.offset,
          ch: u.ch,
          bornMs: _clockMs + staggerIndex * stagger,
          // 超大粘贴尾段不从 0 展宽，避免百行重排并保持零卡顿。
          keepWidth: bulkMode,
        );
        staggerIndex++;
        firstFresh ??= entry;
        _entering.add(entry);
      }

      // 若本次插入包含非 ASCII 组字预览，记录挂起区间待上屏时补发入场。
      if (nextComp.isValid) {
        _recordHeldRangeFrom(nextComp);
      }
      _entering.sort((a, b) => a.offset.compareTo(b.offset));
      _trimEnteringToBudget();
    }

    return committedFirst ?? firstFresh;
  }

  /// 文本未变但输入法结束组字时，将挂起区间的中文预览字转为上屏动效（不重展字宽）。
  bool _commitReleasedHeld(
    TextEditingValue prev,
    TextEditingValue next,
    TextRange nextComp,
  ) {
    if (_reducedMotion || !_heldComposing.isValid) {
      if (!nextComp.isValid) _heldComposing = TextRange.empty;
      return false;
    }
    if (nextComp == _heldComposing) return false;
    final start = _heldComposing.start.clamp(0, next.text.length);
    final end = _heldComposing.end.clamp(start, next.text.length);
    _heldComposing = TextRange.empty;
    if (nextComp.isValid) {
      _recordHeldRangeFrom(nextComp);
    }
    if (end <= start) return false;

    final first = _enqueueKeepWidthCommit(
      text: next.text,
      start: start,
      end: end,
      skipRange: nextComp,
    );
    if (first != null) {
      _bumpBurst(first.offset);
      _dirty = true;
      return true;
    }
    return false;
  }

  StitchEnteringGlyph? _updateHeldComposingAfterEdit({
    required int p,
    required int del,
    required int insLen,
    required TextRange nextComp,
  }) {
    if (!_heldComposing.isValid) {
      if (nextComp.isValid) _recordHeldRangeFrom(nextComp);
      return null;
    }
    final oldStart = _heldComposing.start;
    final oldEnd = _heldComposing.end;
    final delta = insLen - del;
    final end = p + del;
    final textLen = _value.text.length;

    // 仅对编辑后依然存活且不属于本次新插入区的原挂起字符补发不重展宽上屏动效，
    // 避免与新插入区重叠产生重复入场项。
    final survivingRanges = <TextRange>[];
    final leftStart = oldStart.clamp(0, textLen);
    final leftEnd = math.min(oldEnd, p).clamp(leftStart, textLen);
    if (leftEnd > leftStart) {
      survivingRanges.add(TextRange(start: leftStart, end: leftEnd));
    }
    final rightStart = (math.max(oldStart, end) + delta).clamp(0, textLen);
    final rightEnd = (oldEnd + delta).clamp(rightStart, textLen);
    if (rightEnd > rightStart) {
      survivingRanges.add(TextRange(start: rightStart, end: rightEnd));
    }

    _heldComposing = TextRange.empty;
    if (nextComp.isValid) {
      _recordHeldRangeFrom(nextComp);
    }

    StitchEnteringGlyph? first;
    for (final range in survivingRanges) {
      final committed = _enqueueKeepWidthCommit(
        text: _value.text,
        start: range.start,
        end: range.end,
        skipRange: nextComp,
      );
      first ??= committed;
    }
    return first;
  }

  StitchEnteringGlyph? _enqueueKeepWidthCommit({
    required String text,
    required int start,
    required int end,
    required TextRange skipRange,
  }) {
    final slice = text.substring(start, end);
    final units = _splitAnimatableUnits(slice, baseOffset: start);
    final toCommit = <_TextUnit>[];
    for (final u in units) {
      if (u.ch == '\n') continue;
      if (skipRange.isValid &&
          u.offset >= skipRange.start &&
          u.offset < skipRange.end) {
        continue;
      }
      if (u.ch.codeUnitAt(0) > 127) {
        toCommit.add(u);
      }
    }
    if (toCommit.isEmpty) return null;
    final limitStart =
        toCommit.length > StitchInputMotionSpec.maxFullBulkAnimateChars
        ? toCommit.length - StitchInputMotionSpec.maxBulkTailAnimateChars
        : 0;
    final count = toCommit.length - limitStart;
    final stagger = count > 1
        ? math.min(
            StitchInputMotionSpec.staggerStepMs,
            StitchInputMotionSpec.staggerMaxSpanMs / (count - 1),
          )
        : 0.0;
    StitchEnteringGlyph? first;
    for (var i = limitStart; i < toCommit.length; i++) {
      final u = toCommit[i];
      final entry = StitchEnteringGlyph(
        id: _nextId++,
        offset: u.offset,
        ch: u.ch,
        bornMs: _clockMs + (i - limitStart) * stagger,
        keepWidth: true,
      );
      first ??= entry;
      _entering.add(entry);
    }
    _entering.sort((a, b) => a.offset.compareTo(b.offset));
    _trimEnteringToBudget();
    return first;
  }

  void _recordHeldRangeFrom(TextRange comp) {
    final text = _value.text;
    var firstNonAscii = -1;
    var lastNonAsciiEnd = -1;
    for (var i = comp.start; i < comp.end && i < text.length; i++) {
      if (text.codeUnitAt(i) > 127) {
        if (firstNonAscii < 0) firstNonAscii = i;
        lastNonAsciiEnd = i + 1;
      }
    }
    if (firstNonAscii >= 0 && lastNonAsciiEnd > firstNonAscii) {
      _heldComposing = TextRange(start: firstNonAscii, end: lastNonAsciiEnd);
    }
  }

  bool _isHeldComposingUnit(String ch, int offset, TextRange comp) {
    if (!comp.isValid) return false;
    if (offset < comp.start || offset >= comp.end) return false;
    return ch.codeUnitAt(0) > 127;
  }

  void _bumpBurst(int startOffset) {
    if (!_burstOn || _burstStartOffset == null) {
      _burstOn = true;
      _burstStartOffset = startOffset;
      _burstStartGhostId = null;
      _threadRetracting = false;
    }
    _burstTimerNeedsReset = true;
  }

  void _trimEnteringToBudget() {
    while (_entering.length > StitchInputMotionSpec.maxActiveEntering) {
      // 优先淘汰最早出生的活跃字，始终保留最新输入。
      var oldestIdx = 0;
      for (var i = 1; i < _entering.length; i++) {
        if (_entering[i].bornMs < _entering[oldestIdx].bornMs) {
          oldestIdx = i;
        }
      }
      _entering.removeAt(oldestIdx);
    }
  }

  void _trimGhostsToBudget() {
    while (_ghosts.length > StitchInputMotionSpec.maxActiveGhosts) {
      var oldestIdx = 0;
      for (var i = 1; i < _ghosts.length; i++) {
        if (_ghosts[i].deadMs < _ghosts[oldestIdx].deadMs) {
          oldestIdx = i;
        }
      }
      final removed = _ghosts.removeAt(oldestIdx);
      if (_burstStartGhostId == removed.id) {
        cancelBurstSilently();
      }
    }
  }

  static TextRange _validRange(TextRange range, int length) {
    if (!range.isValid ||
        range.isCollapsed ||
        range.start < 0 ||
        range.end > length) {
      return TextRange.empty;
    }
    return range;
  }

  static List<_TextUnit> _splitAnimatableUnits(
    String slice, {
    required int baseOffset,
  }) {
    final result = <_TextUnit>[];
    var offset = baseOffset;
    for (final ch in slice.characters) {
      result.add(_TextUnit(offset: offset, ch: ch));
      offset += ch.length;
    }
    return result;
  }
}

final class _TextUnit {
  const _TextUnit({required this.offset, required this.ch});

  final int offset;
  final String ch;
}
