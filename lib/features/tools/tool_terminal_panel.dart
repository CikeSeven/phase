import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/theme/qiaoyue_syntax.dart';
import '../../../core/widgets/highlighted_code_text.dart';
import '../../../data/models/tool_call_record.dart';
import '../chat/chat_code_highlighter.dart';
import '../chat/choreography_primitives.dart';
import 'shell_command_highlighter.dart';
import 'tool_call_display.dart';
import 'tool_presentation.dart';

/// 命令工具（shell / android_shell / root_device）的深色终端展开面板。
///
/// 输入：单条 [ToolCallRecord]、展示投影 [ToolCallDisplay]、展开可见态 [open]、
/// 输出区限高 [maxOutputHeight]、窗口预览模式 [previewMode] 与复制回调。
/// 输出：顶栏（目录 + 描边状态胶囊）、完整命令区（Shell 词法着色）、输出区与底部行数/复制栏；
/// - 窗口预览模式（`previewMode == true`）：仅从尾部 O(1) 截取最后 20 行底对齐展示，
///   支持 `108dp ↔ 420dp` 平滑高度过渡；
/// - 展开/钉住大输出（`> 120` 行）：按 40 行分块以固定高度 `ListView.builder` 虚拟化渲染，
///   5,000 行日志零卡顿；小输出保持完整选区与启发式高亮。
/// 副作用：维护独立的输出滚动控制器与底部跟随态，并将越界滚动透传给外层列表。
class ToolTerminalPanel extends StatefulWidget {
  const ToolTerminalPanel({
    required this.record,
    required this.display,
    required this.open,
    required this.onCopy,
    this.maxOutputHeight = 240,
    this.previewMode = false,
    this.animateMaxHeight = false,
    super.key,
  });

  final ToolCallRecord record;
  final ToolCallDisplay display;

  /// 卡片当前是否处于展开或抬升可见态；每次转为 true 时输出默认滚到最底部。
  final bool open;

  /// 输出区最大高度（独立卡片默认 `240dp`，滚动窗口预览 `108dp`，钉住展开 `420dp`）。
  final double maxOutputHeight;

  /// 滚动窗口紧凑预览模式：仅渲染最后 20 行并底对齐，避免超长输出拖慢流式帧率。
  final bool previewMode;

  /// 是否在 [maxOutputHeight] 变更时播放 `320ms` 平滑限高过渡（`108dp ↔ 420dp`）。
  final bool animateMaxHeight;

  final void Function(String text, String label) onCopy;

  @override
  State<ToolTerminalPanel> createState() => _ToolTerminalPanelState();
}

class _ToolTerminalPanelState extends State<ToolTerminalPanel> {
  static const int _previewTailLines = 20;
  static const int _virtualLineThreshold = 120;
  static const int _virtualChunkLines = 40;

  final _outputController = ScrollController();
  bool _followOutput = true;
  bool _scrollScheduled = false;

  String? _cachedLineSource;
  int _cachedLineCount = 0;
  String? _cachedChunkSource;
  List<String>? _cachedChunks;
  String? _cachedTailSource;
  String _cachedTailText = '';
  String? _cachedExitSource;
  int? _cachedExitCode;

  @override
  void initState() {
    super.initState();
    if (widget.open && !widget.previewMode) {
      _scheduleScrollToBottom();
    }
  }

  @override
  void didUpdateWidget(covariant ToolTerminalPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.record.id != widget.record.id) {
      _followOutput = true;
      if (widget.open && !widget.previewMode) {
        _scheduleScrollToBottom();
      }
      return;
    }
    if (widget.previewMode) return;
    // 每次展开或从预览模式切换为钉住全文时，默认滚到输出最底部。
    if ((widget.open && !oldWidget.open) ||
        (oldWidget.previewMode && !widget.previewMode)) {
      _followOutput = true;
      _scheduleScrollToBottom();
      return;
    }
    if (widget.open &&
        _followOutput &&
        oldWidget.display.output != widget.display.output) {
      _scheduleScrollToBottom();
    }
  }

  @override
  void dispose() {
    _outputController.dispose();
    super.dispose();
  }

  bool _isVirtualizedOutput = false;

  void _scheduleScrollToBottom({int remainingRetries = 1}) {
    if (!mounted || !widget.open || widget.previewMode || _scrollScheduled) {
      return;
    }
    _scrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollScheduled = false;
      if (!mounted || !widget.open || widget.previewMode || !_followOutput) {
        return;
      }
      if (!_outputController.hasClients) {
        if (remainingRetries > 0) {
          _scheduleScrollToBottom(remainingRetries: remainingRetries - 1);
        }
        return;
      }
      final position = _outputController.position;
      if (!position.hasContentDimensions) {
        if (remainingRetries > 0) {
          _scheduleScrollToBottom(remainingRetries: remainingRetries - 1);
        }
        return;
      }
      final bottom = _isVirtualizedOutput
          ? position.minScrollExtent
          : position.maxScrollExtent;
      if ((bottom - position.pixels).abs() > 0.5) {
        position.jumpTo(bottom);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  bool _handleOutputScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is UserScrollNotification &&
        notification.direction != ScrollDirection.idle) {
      _followOutput = false;
    } else if (notification is ScrollEndNotification) {
      _followOutput = _isVirtualizedOutput
          ? notification.metrics.extentBefore <= 1
          : notification.metrics.extentAfter <= 1;
    }
    if (notification is! OverscrollNotification) return false;
    final outer = Scrollable.maybeOf(context)?.position;
    if (outer == null || !outer.hasContentDimensions) return false;
    final delta = _isVirtualizedOutput
        ? -notification.overscroll
        : notification.overscroll;
    final target = (outer.pixels + delta).clamp(
      outer.minScrollExtent,
      outer.maxScrollExtent,
    );
    if ((target - outer.pixels).abs() > 0.5) outer.jumpTo(target);
    return false;
  }

  int _lineCountFor(String text) {
    if (identical(_cachedLineSource, text)) return _cachedLineCount;
    var count = 1;
    for (var i = 0; i < text.length; i++) {
      if (text.codeUnitAt(i) == 0x0A) count++;
    }
    _cachedLineSource = text;
    _cachedLineCount = count;
    return count;
  }

  /// 从字符串末尾逆向扫描至多 [_previewTailLines] 行，避免在超长日志上做全量 split。
  String _tailLinesFor(String text) {
    if (identical(_cachedTailSource, text)) return _cachedTailText;
    var seen = 0;
    var cut = 0;
    for (var i = text.length - 1; i >= 0; i--) {
      if (text.codeUnitAt(i) == 0x0A) {
        seen++;
        if (seen >= _previewTailLines) {
          cut = i + 1;
          break;
        }
      }
    }
    final sliced = cut > 0 ? text.substring(cut) : text;
    _cachedTailSource = text;
    _cachedTailText = sliced;
    return sliced;
  }

  List<String> _chunksFor(String text) {
    if (identical(_cachedChunkSource, text) && _cachedChunks != null) {
      return _cachedChunks!;
    }
    final chunks = <String>[];
    var start = 0;
    var linesInChunk = 0;
    for (var i = 0; i < text.length; i++) {
      if (text.codeUnitAt(i) == 0x0A) {
        linesInChunk++;
        if (linesInChunk >= _virtualChunkLines) {
          chunks.add(text.substring(start, i));
          start = i + 1;
          linesInChunk = 0;
        }
      }
    }
    if (start <= text.length) {
      chunks.add(text.substring(start));
    }
    _cachedChunkSource = text;
    _cachedChunks = chunks;
    return chunks;
  }

  int? _extractExitCode(ToolCallRecord record) {
    final raw = record.result;
    if (raw == null || raw.isEmpty) return null;
    if (identical(_cachedExitSource, raw)) return _cachedExitCode;
    int? parsed;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic> && decoded['exitCode'] is num) {
        parsed = (decoded['exitCode'] as num).toInt();
      }
    } on FormatException {
      // 非 JSON 文本回执不包含结构化退出码。
    }
    _cachedExitSource = raw;
    _cachedExitCode = parsed;
    return parsed;
  }

  Widget _wrapHeightBox(Widget child) {
    if (widget.animateMaxHeight) {
      return AnimatedMaxHeightBox(
        maxHeight: widget.maxOutputHeight,
        child: child,
      );
    }
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: widget.maxOutputHeight),
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final record = widget.record;
    final display = widget.display;
    final cmd =
        (record.arguments['command'] as String?) ??
        (display.call?.replaceFirst(RegExp(r'^\$\s*'), '') ?? '');
    final cwd =
        (record.arguments['cwd'] as String?) ??
        (record.toolName == 'android_shell'
            ? switch (record.channel) {
                ExecutionChannel.root => 'Android · Root',
                ExecutionChannel.shizuku => 'Android · Shizuku',
                _ => 'Android · App',
              }
            : '~');
    final hasRawResult = record.result != null && record.result!.isNotEmpty;
    final rawOutput = display.output ?? '';
    final inFlight = ToolPresentation.isInFlight(record.status);
    final failed = record.status == ToolCallStatus.failed;
    final exitCode = _extractExitCode(record);

    // 终端背景在浅深模式下均为深色底，状态绿/错误橙统一采用深色令牌确保可读对比度。
    final termReady = QiaoyueColors.dark.ready;
    final termErr = QiaoyueColors.dark.err;
    final termErrBorder = QiaoyueColors.dark.errBorder;

    final (pillText, pillColor, pillBorder) = switch (record.status) {
      ToolCallStatus.executing => ('运行中', qy.termPrompt, qy.termLine),
      ToolCallStatus.prepared => ('待执行', qy.termDim, qy.termLine),
      ToolCallStatus.awaitingConfirmation => (
        '待确认',
        qy.termPrompt,
        qy.termLine,
      ),
      ToolCallStatus.succeeded => (
        '退出码 ${exitCode ?? 0}',
        termReady,
        qy.termLine,
      ),
      ToolCallStatus.failed => (
        exitCode != null && exitCode != 0 ? '退出码 $exitCode' : '执行失败',
        termErr,
        termErrBorder,
      ),
      ToolCallStatus.rejected => ('未执行', qy.termDim, qy.termLine),
      ToolCallStatus.cancelled => ('已取消', qy.termDim, qy.termLine),
    };

    final waitingBeforeRun =
        (record.status == ToolCallStatus.awaitingConfirmation ||
            record.status == ToolCallStatus.prepared) &&
        !hasRawResult;
    final showOutputSection =
        !waitingBeforeRun &&
        (rawOutput.isNotEmpty || record.status == ToolCallStatus.executing);
    final outputText = rawOutput.isNotEmpty ? rawOutput : '正在执行…';
    final isPlaceholderOutput =
        !hasRawResult ||
        rawOutput.isEmpty ||
        rawOutput == '（无输出）' ||
        rawOutput == '正在执行';
    final lines = isPlaceholderOutput ? 0 : _lineCountFor(rawOutput);
    _isVirtualizedOutput = !widget.previewMode && lines > _virtualLineThreshold;

    final outputStyle = QiaoyueTypography.mono(
      fontSize: 12,
      height: 18,
      color: failed
          ? termErr
          : isPlaceholderOutput
          ? qy.termDim
          : qy.termInk.withValues(alpha: 0.9),
      tabular: false,
    );

    Widget buildOutputBody() {
      final padding = EdgeInsets.fromLTRB(12, 10, 12, lines > 0 ? 10 : 12);
      if (widget.previewMode) {
        final tail = _tailLinesFor(outputText);
        return _wrapHeightBox(
          SingleChildScrollView(
            key: PageStorageKey('tool-output-${record.id}'),
            reverse: true,
            primary: false,
            physics: const NeverScrollableScrollPhysics(),
            padding: padding,
            child: SizedBox(
              width: double.infinity,
              child: Text(
                tail,
                key: ValueKey('tool-result-${record.id}'),
                style: outputStyle,
              ),
            ),
          ),
        );
      }

      if (_isVirtualizedOutput) {
        final chunks = _chunksFor(outputText);
        // 超长输出采用 reverse: true 按 40 行分块从底部 O(1) 起排，不包外层 SelectionArea，
        // 避免 _SelectionKeepAlive 锁死全部 125+ 分块导致内存膨胀与无关重建（整段复制走右下复制按钮）。
        return _wrapHeightBox(
          SizedBox(
            height: widget.maxOutputHeight,
            child: NotificationListener<ScrollNotification>(
              onNotification: _handleOutputScroll,
              child: RawScrollbar(
                controller: _outputController,
                thumbColor: qy.termDim.withValues(alpha: 0.45),
                radius: const Radius.circular(3),
                thickness: 3,
                crossAxisMargin: 2,
                child: ListView.builder(
                  key: PageStorageKey('tool-output-${record.id}'),
                  controller: _outputController,
                  reverse: true,
                  primary: false,
                  addAutomaticKeepAlives: false,
                  padding: padding,
                  itemCount: chunks.length,
                  itemBuilder: (context, index) => Text(
                    chunks[chunks.length - 1 - index],
                    key: index == 0
                        ? ValueKey('tool-result-${record.id}')
                        : null,
                    style: outputStyle,
                  ),
                ),
              ),
            ),
          ),
        );
      }

      return _wrapHeightBox(
        NotificationListener<ScrollNotification>(
          onNotification: _handleOutputScroll,
          child: RawScrollbar(
            controller: _outputController,
            thumbColor: qy.termDim.withValues(alpha: 0.45),
            radius: const Radius.circular(3),
            thickness: 3,
            crossAxisMargin: 2,
            child: SingleChildScrollView(
              key: PageStorageKey('tool-output-${record.id}'),
              controller: _outputController,
              primary: false,
              padding: padding,
              child: SelectionArea(
                child: _buildOutputText(
                  context,
                  text: outputText,
                  key: ValueKey('tool-result-${record.id}'),
                  style: outputStyle,
                  // 流式输出逐帧变化，失败输出需保持赭色警示，二者都不着色。
                  highlight: !inFlight && !failed && !isPlaceholderOutput,
                ),
              ),
            ),
          ),
        ),
      );
    }

    final commandText = Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: r'$ ',
            style: QiaoyueTypography.mono(
              fontSize: 12,
              height: 18,
              fontWeight: FontWeight.w600,
              color: qy.termPrompt,
              tabular: false,
            ),
          ),
          ShellCommandHighlighter.render(
            context,
            cmd,
            QiaoyueTypography.mono(
              fontSize: 12,
              height: 18,
              fontWeight: FontWeight.w500,
              color: qy.termInk,
              tabular: false,
            ),
          ),
        ],
      ),
      key: ValueKey('tool-arguments-${record.id}'),
      maxLines: widget.previewMode ? 1 : null,
      overflow: widget.previewMode ? TextOverflow.ellipsis : TextOverflow.clip,
    );

    return Material(
      key: ValueKey('tool-terminal-${record.id}'),
      color: qy.term,
      borderRadius: AppRadius.innerAll,
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: qy.termLine)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    cwd,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: QiaoyueTypography.mono(
                      fontSize: 11.5,
                      height: 16,
                      color: qy.termDim,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: AppRadius.tagAll,
                    border: Border.all(color: pillBorder),
                  ),
                  child: Text(
                    pillText,
                    style: QiaoyueTypography.mono(
                      fontSize: 11.5,
                      height: 16,
                      fontWeight: FontWeight.w600,
                      color: pillColor,
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (cmd.isNotEmpty)
            Row(
              key: ValueKey('tool-terminal-input-${record.id}'),
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 13, 0, 13),
                    child: widget.previewMode
                        ? commandText
                        : SelectionArea(child: commandText),
                  ),
                ),
                _TerminalCopyButton(
                  tooltip: '复制命令',
                  onTap: () => widget.onCopy(cmd, '复制命令'),
                ),
              ],
            ),
          if (showOutputSection) ...[
            if (cmd.isNotEmpty) Container(height: 1, color: qy.termLine),
            Column(
              key: ValueKey('tool-terminal-output-section-${record.id}'),
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                buildOutputBody(),
                if (lines > 0)
                  Container(
                    padding: const EdgeInsets.only(left: 12),
                    decoration: BoxDecoration(
                      border: Border(top: BorderSide(color: qy.termLine)),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            inFlight ? '已输出 $lines 行' : '$lines 行',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: QiaoyueTypography.mono(
                              fontSize: 11,
                              height: 16,
                              color: qy.termDim,
                            ),
                          ),
                        ),
                        _TerminalCopyButton(
                          tooltip: '复制输出',
                          onTap: () => widget.onCopy(rawOutput, '复制输出'),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// 结构化输出（`cat x.json`、`git diff` 等）按启发式识别语言后着色；
/// 普通日志识别不到语言时退回纯文本，不做逐行猜测。
Widget _buildOutputText(
  BuildContext context, {
  required String text,
  required Key key,
  required TextStyle style,
  required bool highlight,
}) {
  if (!highlight) return Text(text, key: key, style: style);
  final parsed = ChatCodeHighlighter.parse(null, text);
  if (parsed == null) return Text(text, key: key, style: style);
  return HighlightedCodeText(
    text,
    key: key,
    style: style,
    highlightSpan: ChatCodeHighlighter.render(
      context,
      parsed,
      text,
      style,
      palette: QiaoyueSyntaxPalette.terminal,
    ),
  );
}

/// 终端分区复制图标按钮：固定 44×44 触区，语义与悬浮提示由 [tooltip] 提供。
class _TerminalCopyButton extends StatelessWidget {
  const _TerminalCopyButton({required this.tooltip, required this.onTap});

  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: AppRadius.extraSmallAll,
        splashColor: qy.termInk.withValues(alpha: 0.08),
        highlightColor: qy.termInk.withValues(alpha: 0.06),
        hoverColor: qy.termInk.withValues(alpha: 0.05),
        onTap: onTap,
        child: SizedBox(
          width: 44,
          height: 44,
          child: Center(
            child: Icon(LucideIcons.copy, size: 14, color: qy.termDim),
          ),
        ),
      ),
    );
  }
}
