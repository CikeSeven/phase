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
import 'shell_command_highlighter.dart';
import 'tool_call_display.dart';
import 'tool_presentation.dart';

/// 命令工具（shell / android_shell / root_device）的深色终端展开面板。
///
/// 输入：单条 [ToolCallRecord]、展示投影 [ToolCallDisplay]、展开可见态 [open] 与复制回调。
/// 输出：分为顶栏（目录与状态）、上半部分完整命令区（不裁切不滚动，右侧附复制按钮）、
/// 下半部分独立可滚动输出区（展开时默认滚到最底部）以及底部行数与复制按钮栏。
/// 命令按「墨韵」终端色板做 Shell 词法着色；已结束的输出若可识别为
/// JSON / Diff / XML 等结构化文本也按终端色板着色，运行中的流式输出保持纯文本。
/// 副作用：维护独立的输出滚动控制器与底部跟随态，并将越界滚动透传给外层列表。
class ToolTerminalPanel extends StatefulWidget {
  const ToolTerminalPanel({
    required this.record,
    required this.display,
    required this.open,
    required this.onCopy,
    super.key,
  });

  final ToolCallRecord record;
  final ToolCallDisplay display;

  /// 卡片当前是否处于展开或抬升可见态；每次转为 true 时输出默认滚到最底部。
  final bool open;

  final void Function(String text, String label) onCopy;

  @override
  State<ToolTerminalPanel> createState() => _ToolTerminalPanelState();
}

class _ToolTerminalPanelState extends State<ToolTerminalPanel> {
  static const double _outputMaxHeight = 240;

  final _outputController = ScrollController();
  bool _followOutput = true;
  bool _scrollScheduled = false;

  @override
  void initState() {
    super.initState();
    if (widget.open) {
      _scheduleScrollToBottom();
    }
  }

  @override
  void didUpdateWidget(covariant ToolTerminalPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.record.id != widget.record.id) {
      _followOutput = true;
      if (widget.open) {
        _scheduleScrollToBottom();
      }
      return;
    }
    // 每次展开时默认滚动到输出最底部，便于直接查看最新日志与最终状态。
    if (widget.open && !oldWidget.open) {
      _followOutput = true;
      _scheduleScrollToBottom();
      return;
    }
    // 处于可见态且仍跟随底部时，输出更新后自动贴底。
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

  /// 下一帧布局完成后把输出区滚到最底部；若视口尚未完成首次挂载则补挂一次回调。
  void _scheduleScrollToBottom({int remainingRetries = 1}) {
    if (!mounted || !widget.open || _scrollScheduled) return;
    _scrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollScheduled = false;
      if (!mounted || !widget.open || !_followOutput) return;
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
      if ((position.maxScrollExtent - position.pixels).abs() > 0.5) {
        position.jumpTo(position.maxScrollExtent);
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
      _followOutput = notification.metrics.extentAfter <= 1;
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

  static int? _extractExitCode(ToolCallRecord record) {
    final raw = record.result;
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic> && decoded['exitCode'] is num) {
        return (decoded['exitCode'] as num).toInt();
      }
    } on FormatException {
      // 非 JSON 文本回执（例如派发前错误说明）不包含结构化退出码。
    }
    return null;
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

    final (pillText, pillColor) = switch (record.status) {
      ToolCallStatus.executing => ('运行中', qy.termPrompt),
      ToolCallStatus.prepared => ('待执行', qy.termDim),
      ToolCallStatus.awaitingConfirmation => ('待确认', qy.termPrompt),
      ToolCallStatus.succeeded => ('退出码 ${exitCode ?? 0}', termReady),
      ToolCallStatus.failed => (
        exitCode != null && exitCode != 0 ? '退出码 $exitCode' : '执行失败',
        termErr,
      ),
      ToolCallStatus.rejected => ('未执行', qy.termDim),
      ToolCallStatus.cancelled => ('已取消', qy.termDim),
    };

    // 待确认/准备中且尚未产生输出时仅展示完整输入命令，避免渲染空输出区域。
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
    final lines = isPlaceholderOutput
        ? 0
        : '\n'.allMatches(rawOutput).length + 1;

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
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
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
                Text(
                  pillText,
                  style: QiaoyueTypography.mono(
                    fontSize: 11.5,
                    height: 16,
                    fontWeight: FontWeight.w600,
                    color: pillColor,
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
                    child: SelectionArea(
                      child: Text.rich(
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
                      ),
                    ),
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
                ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxHeight: _outputMaxHeight,
                  ),
                  child: NotificationListener<ScrollNotification>(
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
                        padding: EdgeInsets.fromLTRB(
                          12,
                          10,
                          12,
                          lines > 0 ? 10 : 12,
                        ),
                        child: SelectionArea(
                          child: _buildOutputText(
                            context,
                            text: outputText,
                            key: ValueKey('tool-result-${record.id}'),
                            style: QiaoyueTypography.mono(
                              fontSize: 12,
                              height: 18,
                              color: failed
                                  ? termErr
                                  : isPlaceholderOutput
                                  ? qy.termDim
                                  : qy.termInk.withValues(alpha: 0.9),
                              tabular: false,
                            ),
                            // 流式输出逐帧变化，失败输出需保持赭色警示，二者都不着色。
                            highlight:
                                !inFlight && !failed && !isPlaceholderOutput,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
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
