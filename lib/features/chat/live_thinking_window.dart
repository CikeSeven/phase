import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import 'choreography_primitives.dart';

/// 思考实时预览切片：包含可选的锚定小节标题与当前小节正文。
class ThinkingPreviewSlice {
  const ThinkingPreviewSlice({
    required this.body,
    required this.sectionIndex,
    this.heading,
  });

  /// 当前活跃小节的纯文本标题（已去除 Markdown 标记）；无结构化小节时为 null。
  final String? heading;

  /// 当前小节正文；无标题时为完整思考文本。
  final String body;

  /// 已识别的小节序号（0 表示尚未出现小节标题）。
  final int sectionIndex;
}

final RegExp _markdownHeadingPattern = RegExp(r'^#{1,6}\s+(.+?)(?:\s+#+)?$');
final RegExp _boldHeadingPattern = RegExp(
  r'^\*\*(?!\s)(.+?)(?<!\s)\*\*\s*[:：]?$',
);
final RegExp _trailingColonPattern = RegExp(r'[:：]\s*$');

const int _maxHeadingLength = 80;

String? _extractThinkingHeading(String line) {
  final trimmed = line.trim();
  if (trimmed.isEmpty) return null;

  final md = _markdownHeadingPattern.firstMatch(trimmed);
  if (md != null) {
    var title = md.group(1)!.trim();
    final innerBold = _boldHeadingPattern.firstMatch(title);
    if (innerBold != null && !innerBold.group(1)!.contains('**')) {
      title = innerBold.group(1)!.trim();
    }
    title = title.replaceFirst(_trailingColonPattern, '').trim();
    if (title.isNotEmpty && title.length <= _maxHeadingLength) {
      return title;
    }
    return null;
  }

  final bold = _boldHeadingPattern.firstMatch(trimmed);
  if (bold != null) {
    final inner = bold.group(1)!.trim();
    // 排除同行多段加粗（如「**A** 和 **B**」），仅识别独立小节标题行。
    if (inner.contains('**')) return null;
    final title = inner.replaceFirst(_trailingColonPattern, '').trim();
    if (title.isNotEmpty && title.length <= _maxHeadingLength) {
      return title;
    }
  }
  return null;
}

/// 从累计思考文本中提取当前最新小节。
///
/// 仅将已以换行结束的独立标题行（`### 标题` 或 `**标题**`）识别为小节头，
/// 避免流式输出行内加粗短语时误判抖动。
ThinkingPreviewSlice parseActiveThinkingSlice(String raw) {
  if (raw.isEmpty) {
    return const ThinkingPreviewSlice(body: '', sectionIndex: 0);
  }
  String? lastHeading;
  var lastBodyStart = 0;
  var headingCount = 0;

  var lineStart = 0;
  while (lineStart < raw.length) {
    final nl = raw.indexOf('\n', lineStart);
    if (nl < 0) break;
    final heading = _extractThinkingHeading(raw.substring(lineStart, nl));
    if (heading != null) {
      lastHeading = heading;
      lastBodyStart = nl + 1;
      headingCount++;
    }
    lineStart = nl + 1;
  }

  if (headingCount == 0) {
    return ThinkingPreviewSlice(body: raw, sectionIndex: 0);
  }
  final body = lastBodyStart < raw.length
      ? raw.substring(lastBodyStart).trimLeft()
      : '';
  return ThinkingPreviewSlice(
    heading: lastHeading,
    body: body,
    sectionIndex: headingCount,
  );
}

/// 巧月思考四行实时预览窗（标题锚定 + 节奏化步进滚行 + 全宽点按展开）。
///
/// 输入：累计思考正文 [text]、是否处于流式 [streaming] 及可选点按展开回调 [onTap]。
/// 输出：最大 4 行高度（默认 `80dp`，随系统字号等比缩放）；识别到小节标题时首行固定锚定标题、
/// 下方 3 行展示正文；无小节标题时 4 行全部用于正文。内容溢出后按固定阅读停留间隔以临界阻尼
/// 离散步进滚动，避免高速流式输出持续滑屏导致无法阅读。
/// 副作用：管理单次步进延迟计时器与内部滚动控制器，释放时自动清理。
class LiveThinkingWindow extends StatefulWidget {
  const LiveThinkingWindow({
    required this.text,
    required this.streaming,
    super.key,
    this.onTap,
  });

  final String text;
  final bool streaming;
  final VoidCallback? onTap;

  @override
  State<LiveThinkingWindow> createState() => _LiveThinkingWindowState();
}

class _LiveThinkingWindowState extends State<LiveThinkingWindow> {
  static const _maxLines = 4;
  static const _tailThreshold = 4200;
  static const _tailKeep = 2400;

  final _scrollController = ScrollController();
  final _windowKey = GlobalKey();
  final _bodySubtreeKey = GlobalKey();
  late ThinkingPreviewSlice _slice;
  Timer? _stepTimer;
  int _trimOffset = 0;
  int _stepEpoch = 0;
  double _floorLines = 0;
  double _lastLineHeight = 20;
  bool _isStepping = false;
  bool _showTopFade = false;
  bool _reduced = false;
  bool _postFrameScheduled = false;

  @override
  void initState() {
    super.initState();
    _slice = parseActiveThinkingSlice(widget.text);
    _trimOffset = _initialTrimOffset(_slice.body);
    _scrollController.addListener(_syncTopFade);
  }

  String get _displayedBody {
    final body = _slice.body;
    if (_trimOffset <= 0 || _trimOffset >= body.length) return body;
    return '…${body.substring(_trimOffset)}';
  }

  int _initialTrimOffset(String body) {
    if (body.length <= _tailThreshold) return 0;
    return _safeTailOffset(body, body.length - _tailKeep);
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
    _scheduleOverflowCheck();
  }

  @override
  void didUpdateWidget(covariant LiveThinkingWindow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text != oldWidget.text) {
      final nextSlice = parseActiveThinkingSlice(widget.text);
      final sectionChanged =
          nextSlice.sectionIndex != _slice.sectionIndex ||
          nextSlice.heading != _slice.heading;
      _slice = nextSlice;
      if (sectionChanged) {
        _resetForSectionSwitch();
      } else if (_trimOffset > _slice.body.length) {
        _trimOffset = _initialTrimOffset(_slice.body);
      }
      _scheduleOverflowCheck();
    } else if (widget.streaming != oldWidget.streaming) {
      if (!widget.streaming) {
        _cancelPendingStep();
      }
      _scheduleOverflowCheck();
    }
  }

  void _resetForSectionSwitch() {
    _cancelPendingStep();
    _trimOffset = _initialTrimOffset(_slice.body);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final pos = _scrollController.position;
      if (pos.hasContentDimensions && pos.pixels > 0) {
        pos.jumpTo(0);
      }
      _syncTopFade();
      _checkOverflow();
    });
  }

  void _cancelPendingStep() {
    _stepEpoch++;
    _stepTimer?.cancel();
    _stepTimer = null;
    _isStepping = false;
  }

  void _scheduleOverflowCheck() {
    if (_postFrameScheduled) return;
    _postFrameScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _postFrameScheduled = false;
      if (!mounted) return;
      _recordMonotonicHeight();
      _checkOverflow();
    });
  }

  /// 记录已到达的最大行高，避免新小节刚切入时窗口高度回缩造成消息流跳动。
  void _recordMonotonicHeight() {
    final renderBox =
        _windowKey.currentContext?.findRenderObject() as RenderBox?;
    if (renderBox == null || !renderBox.hasSize || _lastLineHeight <= 0) return;
    final observedLines = (renderBox.size.height / _lastLineHeight).clamp(
      0.0,
      _maxLines.toDouble(),
    );
    if (observedLines > _floorLines + 0.05) {
      setState(() => _floorLines = observedLines);
    }
  }

  void _syncTopFade() {
    if (!mounted || !_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (!pos.hasContentDimensions) return;
    final faded = pos.pixels > 1.0;
    if (faded != _showTopFade) {
      setState(() => _showTopFade = faded);
    }
  }

  void _checkOverflow() {
    if (!mounted || !_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (!pos.hasContentDimensions) return;
    _syncTopFade();

    if (_reduced || !TickerMode.valuesOf(context).enabled) {
      _cancelPendingStep();
      if ((pos.maxScrollExtent - pos.pixels).abs() > 0.5) {
        pos.jumpTo(pos.maxScrollExtent);
        _syncTopFade();
      }
      return;
    }

    if (!widget.streaming) {
      _cancelPendingStep();
      return;
    }
    if (_isStepping) return;

    final overflow = pos.maxScrollExtent - pos.pixels;
    if (overflow > 0.5) {
      _stepTimer ??= Timer(AppMotion.thinkingStepDwell, _performStep);
    } else {
      _stepTimer?.cancel();
      _stepTimer = null;
    }
  }

  void _performStep() {
    _stepTimer = null;
    if (!mounted || !_scrollController.hasClients || !widget.streaming) return;

    // 仅在步进切屏边界裁切超长单段尾部，避免静止阅读期间画面突然跳字。
    if (_slice.body.length - _trimOffset > _tailThreshold) {
      final nextOffset = _safeTailOffset(
        _slice.body,
        _slice.body.length - _tailKeep,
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
    if (!mounted || !_scrollController.hasClients || !widget.streaming) return;
    final pos = _scrollController.position;
    if (!pos.hasContentDimensions) return;
    final target = pos.maxScrollExtent;
    final overflow = target - pos.pixels;
    if (overflow <= 0.5) return;

    // 单拍内高速涌入超过 1.5 屏内容时，先静默贴近至距底部 1 屏处再平滑滑入，
    // 既紧跟最新思考又避免超长距离飞速拖影。
    final viewport = pos.viewportDimension;
    if (viewport > 0 && overflow > viewport * 1.5) {
      pos.jumpTo((target - viewport).clamp(0.0, target));
    }

    final epoch = ++_stepEpoch;
    _isStepping = true;
    unawaited(
      _scrollController
          .animateTo(
            target,
            duration: AppMotion.thinkingStepScroll,
            curve: AppMotion.criticalFastCurve,
          )
          .whenComplete(() {
            if (!mounted || epoch != _stepEpoch) return;
            _isStepping = false;
            _syncTopFade();
            _checkOverflow();
          }),
    );
  }

  @override
  void dispose() {
    _stepTimer?.cancel();
    _scrollController
      ..removeListener(_syncTopFade)
      ..dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final scaler = MediaQuery.textScalerOf(context);
    final lineHeight = scaler.scale(13) * (20 / 13);
    _lastLineHeight = lineHeight;

    final maxWindowHeight = (lineHeight * _maxLines).ceilToDouble();
    final hasHeading = _slice.heading != null;
    final headingHeight = hasHeading ? lineHeight.ceilToDouble() : 0.0;
    final bodyMaxHeight = math.max(
      lineHeight.ceilToDouble(),
      maxWindowHeight - headingHeight,
    );
    final floorHeight = (_floorLines * lineHeight).clamp(0.0, maxWindowHeight);
    final bodyMinHeight = math.max(0.0, floorHeight - headingHeight);

    // 通过 GlobalKey 保持滚动子树身份稳定，避免切换顶部渐隐遮罩时重建 Scrollable 导致步进动画中断。
    Widget bodyScroll = KeyedSubtree(
      key: _bodySubtreeKey,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minHeight: bodyMinHeight,
          maxHeight: bodyMaxHeight,
        ),
        child: SizedBox(
          width: double.infinity,
          child: SingleChildScrollView(
            controller: _scrollController,
            physics: const NeverScrollableScrollPhysics(),
            primary: false,
            child: StreamingFadeText(
              key: ValueKey('thinking-body-${_slice.sectionIndex}'),
              text: _displayedBody,
              streaming: widget.streaming,
              style: TextStyle(fontSize: 13, height: 20 / 13, color: qy.ink2),
            ),
          ),
        ),
      ),
    );

    if (_showTopFade) {
      final fadeStop = (20.0 / math.max(20.0, bodyMaxHeight)).clamp(0.05, 0.5);
      bodyScroll = ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (bounds) => LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: [0.0, fadeStop, 1.0],
          colors: const [Colors.transparent, Colors.black, Colors.black],
        ).createShader(bounds),
        child: bodyScroll,
      );
    }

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
                layoutBuilder: (currentChild, previousChildren) => Stack(
                  alignment: Alignment.centerLeft,
                  children: [...previousChildren, ?currentChild],
                ),
                child: Text(
                  _slice.heading!,
                  key: ValueKey('thinking-heading-${_slice.sectionIndex}'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    height: 20 / 13,
                    fontWeight: FontWeight.w500,
                    color: qy.ink3,
                  ),
                ),
              ),
            ),
          bodyScroll,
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

    return Padding(padding: const EdgeInsets.only(bottom: 6), child: window);
  }
}
