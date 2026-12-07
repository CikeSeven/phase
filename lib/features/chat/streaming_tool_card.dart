import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_expansion.dart';
import '../../core/widgets/highlighted_code_text.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/message_part.dart';
import '../tools/tool_code_view.dart';
import '../tools/tool_presentation.dart';
import 'chat_code_highlighter.dart';
import 'qiaoyue_thread_rail.dart';
import 'streaming_tool_call.dart';

/// 正在流式接收参数的巧月工具卡片。
///
/// 输入：单条内存态 [StreamingToolCall] 快照与丝线连接参数。
/// 输出：短参数与命令类工具保持 `36dp` 紧凑单行；长参数文件写入/长文本工具在达到
/// 时间或行数阈值后平滑抬升为圆角 `14` 卡片，体部以限高尾部窗口自动滚底预览。
/// 副作用：维护延迟抬升定时器与尾部预览滚动控制器。
class StreamingToolCard extends StatefulWidget {
  const StreamingToolCard({
    required this.call,
    this.showThreadRail = false,
    this.topLine = QiaoyueLineTone.thread,
    this.bottomLine = QiaoyueLineTone.thread,
    this.activeTurn = true,
    this.hideKnot = false,
    super.key,
  });

  final StreamingToolCall call;
  final bool showThreadRail;
  final QiaoyueLineTone topLine;
  final QiaoyueLineTone bottomLine;
  final bool activeTurn;
  final bool hideKnot;

  @override
  State<StreamingToolCard> createState() => _StreamingToolCardState();
}

class _StreamingToolCardState extends State<StreamingToolCard> {
  static const double _previewMaxHeight = 160;

  final ScrollController _previewController = ScrollController();
  Timer? _elevationTimer;
  bool _delayElapsed = false;
  bool _followTail = true;
  bool _scrollScheduled = false;

  bool get _elevated =>
      widget.call.canElevate &&
      (widget.call.shouldElevateImmediately || _delayElapsed);

  @override
  void initState() {
    super.initState();
    _syncElevationTimer();
    if (_elevated) {
      _scheduleScrollToBottom();
    }
  }

  @override
  void didUpdateWidget(covariant StreamingToolCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final wasElevated =
        oldWidget.call.canElevate &&
        (oldWidget.call.shouldElevateImmediately || _delayElapsed);
    if (oldWidget.call.id != widget.call.id) {
      _elevationTimer?.cancel();
      _elevationTimer = null;
      _delayElapsed = false;
      _followTail = true;
    }
    _syncElevationTimer();
    if (_elevated &&
        (!wasElevated ||
            oldWidget.call.previewText != widget.call.previewText)) {
      _scheduleScrollToBottom();
    }
  }

  @override
  void dispose() {
    _elevationTimer?.cancel();
    _previewController.dispose();
    super.dispose();
  }

  void _syncElevationTimer() {
    final call = widget.call;
    if (!call.canElevate || call.shouldElevateImmediately || _delayElapsed) {
      _elevationTimer?.cancel();
      _elevationTimer = null;
      return;
    }
    final elapsed = DateTime.now().difference(call.startedAt);
    final remaining = StreamingToolCall.elevationDelay - elapsed;
    if (remaining <= Duration.zero) {
      _delayElapsed = true;
      _elevationTimer?.cancel();
      _elevationTimer = null;
      return;
    }
    _elevationTimer ??= Timer(remaining, () {
      _elevationTimer = null;
      if (!mounted) return;
      setState(() => _delayElapsed = true);
      _scheduleScrollToBottom();
    });
  }

  void _scheduleScrollToBottom() {
    if (!mounted || !_elevated || !_followTail || _scrollScheduled) return;
    _scrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollScheduled = false;
      if (!mounted || !_elevated || !_followTail) return;
      if (!_previewController.hasClients) return;
      final position = _previewController.position;
      if (!position.hasContentDimensions) return;
      if ((position.maxScrollExtent - position.pixels).abs() > 0.5) {
        position.jumpTo(position.maxScrollExtent);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  bool _handlePreviewScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is UserScrollNotification &&
        notification.direction != ScrollDirection.idle) {
      _followTail = false;
    } else if (notification is ScrollEndNotification) {
      _followTail = notification.metrics.extentAfter <= 1;
    }
    if (notification is! OverscrollNotification) return false;
    final outer = Scrollable.maybeOf(context)?.position;
    if (outer == null || !outer.hasContentDimensions) return false;
    final target = (outer.pixels + notification.overscroll).clamp(
      outer.minScrollExtent,
      outer.maxScrollExtent,
    );
    if ((target - outer.pixels).abs() > 0.5) outer.jumpTo(target);
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final call = widget.call;
    final elevated = _elevated;
    final reduced = AppMotion.reduce(context);
    final metric = call.progressMetric;
    final isCommand = StreamingToolCall.isCommandTool(call.toolName);
    final description = call.description;
    final title =
        call.displayLabel ?? ToolPresentation.toolLabel(call.toolName);
    final detail = call.target;

    final header = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 36),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Icon(
              ToolPresentation.icon(call.toolName),
              size: 16,
              color: call.isActive ? qy.accent : qy.ink2,
            ),
            if (isCommand) ...[
              if (description != null) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    description,
                    key: ValueKey('streaming-tool-description-${call.id}'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      height: 18 / 13,
                      fontWeight: FontWeight.w500,
                      color: qy.ink,
                    ),
                  ),
                ),
              ] else
                const Spacer(),
            ] else ...[
              const SizedBox(width: 8),
              if (description != null)
                Expanded(
                  child: Text(
                    description,
                    key: ValueKey('streaming-tool-description-${call.id}'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      height: 18 / 13,
                      fontWeight: elevated ? FontWeight.w600 : FontWeight.w500,
                      color: qy.ink,
                    ),
                  ),
                )
              else ...[
                Text(
                  title,
                  key: ValueKey('streaming-tool-title-${call.id}'),
                  style: TextStyle(
                    fontSize: 13,
                    height: 18 / 13,
                    fontWeight: elevated ? FontWeight.w600 : FontWeight.w500,
                    color: qy.ink,
                  ),
                ),
                if (detail != null && detail.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      detail,
                      key: ValueKey('streaming-tool-detail-${call.id}'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        height: 18 / 13,
                        color: qy.ink2,
                      ),
                    ),
                  ),
                ] else
                  const Spacer(),
              ],
            ],
            if (metric != null) ...[
              const SizedBox(width: 8),
              Text(
                metric,
                key: ValueKey('streaming-tool-metric-${call.id}'),
                style: TextStyle(
                  fontSize: 12,
                  height: 16 / 12,
                  fontWeight: FontWeight.w600,
                  color: call.isActive ? qy.accent : qy.ink2,
                  fontFeatures: QiaoyueTypography.tabularFeatures,
                ),
              ),
            ],
          ],
        ),
      ),
    );

    final body = AppExpansionBody(
      key: ValueKey('streaming-tool-expansion-${call.id}'),
      expanded: elevated,
      builder: (context) => Padding(
        padding: const EdgeInsets.only(top: 6),
        child: _buildPreviewPanel(context, call),
      ),
    );

    final card = AnimatedContainer(
      key: ValueKey('streaming-tool-card-${call.id}'),
      duration: reduced ? Duration.zero : AppMotion.expansionOpen,
      curve: AppMotion.criticalCurve,
      margin: elevated
          ? const EdgeInsets.symmetric(vertical: 4)
          : EdgeInsets.zero,
      padding: elevated
          ? const EdgeInsets.fromLTRB(14, 4, 14, 14)
          : EdgeInsets.zero,
      decoration: BoxDecoration(
        color: elevated ? qy.surface : Colors.transparent,
        borderRadius: AppRadius.cardAll,
        border: Border.all(color: elevated ? qy.line : Colors.transparent),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [header, body],
      ),
    );

    if (!widget.showThreadRail) return card;

    return QiaoyueThreadRow(
      topLine: call.isActive ? QiaoyueLineTone.accent : widget.topLine,
      bottomLine: widget.bottomLine,
      knot: call.isActive
          ? QiaoyueKnotKind.toolRunning
          : QiaoyueKnotKind.toolDoneActive,
      knotY: elevated ? 23 : 18,
      hideKnot: widget.hideKnot,
      animateEntrance: widget.activeTurn,
      child: card,
    );
  }

  Widget _buildPreviewPanel(BuildContext context, StreamingToolCall call) {
    final qy = context.qy;
    final showPathHeader =
        StreamingToolCall.isFileWriteTool(call.toolName) &&
        call.target != null &&
        call.target!.isNotEmpty;
    return Container(
      decoration: BoxDecoration(
        color: qy.code,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showPathHeader) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              child: Text(
                call.target!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: QiaoyueTypography.mono(
                  fontSize: 12,
                  height: 17,
                  fontWeight: FontWeight.w600,
                  color: qy.ink3,
                ),
              ),
            ),
            const QiaoyueDashedDivider(),
          ],
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: _previewMaxHeight),
            child: NotificationListener<ScrollNotification>(
              onNotification: _handlePreviewScroll,
              child: SingleChildScrollView(
                controller: _previewController,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                child: _buildPreviewText(context, call),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 文件写入 / 编辑的尾部预览按目标路径语言着色；自然语言长文本保持纯文本。
  /// 预览文本逐帧变化，着色不写入共享缓存。
  Widget _buildPreviewText(BuildContext context, StreamingToolCall call) {
    final qy = context.qy;
    final key = ValueKey('streaming-tool-preview-${call.id}');
    if (!StreamingToolCall.isFileWriteTool(call.toolName)) {
      return Text(
        call.previewText,
        key: key,
        style: QiaoyueTypography.mono(fontSize: 12, height: 19, color: qy.ink),
      );
    }
    final style = ToolCodeView.codeStyle(qy);
    final target = call.target;
    return HighlightedCodeText(
      call.previewText,
      key: key,
      style: style,
      highlightSpan: ChatCodeHighlighter.highlight(
        context,
        language: target == null || target.isEmpty
            ? null
            : ChatCodeHighlighter.languageForPath(target),
        code: call.previewText,
        style: style,
        cache: false,
      ),
    );
  }
}

/// 流式生成中途取消或中断的工具调用持久化提示行（不写入 tool_calls 表）。
class IncompleteToolCallRow extends StatelessWidget {
  const IncompleteToolCallRow({
    required this.part,
    this.showThreadRail = true,
    this.topLine = QiaoyueLineTone.thread,
    this.bottomLine = QiaoyueLineTone.none,
    this.activeTurn = false,
    this.hideKnot = false,
    super.key,
  });

  final IncompleteToolCallPart part;
  final bool showThreadRail;
  final QiaoyueLineTone topLine;
  final QiaoyueLineTone bottomLine;
  final bool activeTurn;
  final bool hideKnot;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final interrupted = part.reason == IncompleteToolCallReason.interrupted;
    final isCommand = StreamingToolCall.isCommandTool(part.toolName);
    final description = part.description;
    final title =
        part.displayLabel ?? ToolPresentation.toolLabel(part.toolName);
    final detail = part.target;
    final metric = StreamingToolCall.formatProgressMetric(
      toolName: part.toolName,
      lineCount: part.lineCount,
      charCount: part.charCount,
      rawBytes: part.rawBytes,
    );
    final statusLabel = interrupted ? '生成中断' : '已取消生成';
    final rightText = metric == null ? statusLabel : '$metric · $statusLabel';

    final row = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 36),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Icon(
              ToolPresentation.icon(part.toolName),
              size: 16,
              color: interrupted ? qy.err : qy.ink2,
            ),
            if (isCommand) ...[
              if (description != null) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    description,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      height: 18 / 13,
                      fontWeight: FontWeight.w500,
                      color: qy.ink2,
                    ),
                  ),
                ),
              ] else
                const Spacer(),
            ] else ...[
              const SizedBox(width: 8),
              if (description != null)
                Expanded(
                  child: Text(
                    description,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      height: 18 / 13,
                      fontWeight: FontWeight.w500,
                      color: qy.ink2,
                    ),
                  ),
                )
              else ...[
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 13,
                    height: 18 / 13,
                    fontWeight: FontWeight.w500,
                    color: qy.ink2,
                  ),
                ),
                if (detail != null && detail.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      detail,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        height: 18 / 13,
                        color: qy.ink2,
                      ),
                    ),
                  ),
                ] else
                  const Spacer(),
              ],
            ],
            const SizedBox(width: 8),
            Text(
              rightText,
              style: TextStyle(
                fontSize: 12,
                height: 16 / 12,
                fontWeight: interrupted ? FontWeight.w600 : FontWeight.w400,
                color: interrupted ? qy.err : qy.ink2,
                fontFeatures: QiaoyueTypography.tabularFeatures,
              ),
            ),
          ],
        ),
      ),
    );

    if (!showThreadRail) return row;

    return QiaoyueThreadRow(
      topLine: topLine,
      bottomLine: interrupted && bottomLine != QiaoyueLineTone.none
          ? QiaoyueLineTone.dashed
          : bottomLine,
      knot: interrupted
          ? QiaoyueKnotKind.toolFailed
          : QiaoyueKnotKind.toolMuted,
      knotY: 18,
      hideKnot: hideKnot,
      animateEntrance: activeTurn,
      child: row,
    );
  }
}
