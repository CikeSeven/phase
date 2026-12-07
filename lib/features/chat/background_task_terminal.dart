import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/theme/qiaoyue_syntax.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../data/models/command_task.dart';
import '../tasks/command_task_controller.dart';
import '../tasks/task_presentation.dart';
import '../tools/shell_command_highlighter.dart';

/// 后台任务行展开后的深色终端预览卡片。
///
/// 输入：任务快照 [task] 与当前是否展开 [expanded]。
/// 输出：工作目录与状态胶囊顶栏、完整自动换行并按墨韵终端色板着色的 `$ 命令` 区、
/// 限高 162dp 自动贴底滚动的输出区，以及输出行数与字节统计底栏（含命令与输出复制按钮）。
/// 副作用：行展开且任务活跃时按 1 秒周期局部轮询 `commandTaskController.output`，
/// 结果仅保存在局部状态；收起、任务结束或组件卸载时立即停表。
class BackgroundTaskTerminal extends ConsumerStatefulWidget {
  const BackgroundTaskTerminal({
    required this.task,
    required this.expanded,
    super.key,
  });

  final CommandTask task;
  final bool expanded;

  @override
  ConsumerState<BackgroundTaskTerminal> createState() =>
      _BackgroundTaskTerminalState();
}

class _BackgroundTaskTerminalState
    extends ConsumerState<BackgroundTaskTerminal> {
  static const double _outputMaxHeight = 162;
  static const int _tailMaxBytes = 16 * 1024;
  static const _pollInterval = Duration(seconds: 1);
  static const _copyFeedbackDuration = Duration(milliseconds: 1500);

  final _outputController = ScrollController();

  Timer? _pollTimer;
  Timer? _commandCopyTimer;
  Timer? _outputCopyTimer;

  CommandTaskOutput? _output;
  String? _outputError;
  bool _fetching = false;
  bool _needsFollowUpFetch = false;
  bool _followOutput = true;
  bool _scrollScheduled = false;
  bool _copiedCommand = false;
  bool _copiedOutput = false;

  @override
  void initState() {
    super.initState();
    if (widget.expanded) {
      _startPolling(immediate: true);
    }
  }

  @override
  void didUpdateWidget(covariant BackgroundTaskTerminal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.task.id != widget.task.id) {
      _stopPolling();
      _output = null;
      _outputError = null;
      _followOutput = true;
      if (widget.expanded) {
        _startPolling(immediate: true);
      }
      return;
    }

    if (widget.expanded && !oldWidget.expanded) {
      _followOutput = true;
      _startPolling(immediate: true);
      return;
    }

    if (!widget.expanded && oldWidget.expanded) {
      _stopPolling();
      return;
    }

    if (widget.expanded &&
        oldWidget.task.status.active &&
        !widget.task.status.active) {
      // 任务刚转为终态：停止定时轮询，并补拉一次确保展示完整尾部输出与最终字节计数。
      _stopPolling();
      unawaited(_fetchOutput(forceFollowUp: true));
    } else if (widget.expanded &&
        !oldWidget.task.status.active &&
        widget.task.status.active) {
      _startPolling(immediate: true);
    }
  }

  @override
  void dispose() {
    _stopPolling();
    _commandCopyTimer?.cancel();
    _outputCopyTimer?.cancel();
    _outputController.dispose();
    super.dispose();
  }

  void _startPolling({required bool immediate}) {
    _stopPolling();
    if (immediate) {
      unawaited(_fetchOutput());
    }
    if (widget.task.status.active) {
      _pollTimer = Timer.periodic(_pollInterval, (_) {
        if (!mounted || !widget.expanded || !widget.task.status.active) {
          _stopPolling();
          return;
        }
        unawaited(_fetchOutput());
      });
    }
  }

  void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  Future<void> _fetchOutput({bool forceFollowUp = false}) async {
    if (!mounted || !widget.expanded) return;
    if (_fetching) {
      if (forceFollowUp) _needsFollowUpFetch = true;
      return;
    }
    _fetching = true;
    final taskId = widget.task.id;
    final conversationId = widget.task.conversationId;
    try {
      final result = await ref
          .read(commandTaskControllerProvider.notifier)
          .output(
            taskId,
            conversationId: conversationId,
            maxBytes: _tailMaxBytes,
          );
      if (!mounted || widget.task.id != taskId) return;
      final prevText = _combinedOutputText(_output);
      final nextText = _combinedOutputText(result);
      final changed =
          prevText != nextText ||
          _output?.stdout.totalBytes != result.stdout.totalBytes ||
          _output?.stderr.totalBytes != result.stderr.totalBytes ||
          _outputError != null ||
          _output == null;
      if (changed) {
        setState(() {
          _output = result;
          _outputError = null;
        });
        if (_followOutput && widget.expanded) {
          _scheduleScrollToBottom();
        }
      }
    } catch (error) {
      if (!mounted || widget.task.id != taskId) return;
      final message = error is Failure ? error.userMessage : '读取任务输出失败';
      if (_outputError != message) {
        setState(() => _outputError = message);
      }
    } finally {
      _fetching = false;
      if (_needsFollowUpFetch) {
        _needsFollowUpFetch = false;
        if (mounted && widget.expanded) {
          unawaited(_fetchOutput());
        }
      }
    }
  }

  void _scheduleScrollToBottom({int remainingRetries = 1}) {
    if (!mounted || !widget.expanded || _scrollScheduled) return;
    _scrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollScheduled = false;
      if (!mounted || !widget.expanded || !_followOutput) return;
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
    if ((target - outer.pixels).abs() > 0.5) {
      outer.jumpTo(target);
    }
    return false;
  }

  Future<void> _copyText(String text, {required bool isCommand}) async {
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (!mounted) return;
      if (isCommand) {
        _commandCopyTimer?.cancel();
        setState(() => _copiedCommand = true);
        _commandCopyTimer = Timer(_copyFeedbackDuration, () {
          if (mounted) setState(() => _copiedCommand = false);
        });
      } else {
        _outputCopyTimer?.cancel();
        setState(() => _copiedOutput = true);
        _outputCopyTimer = Timer(_copyFeedbackDuration, () {
          if (mounted) setState(() => _copiedOutput = false);
        });
      }
    } on PlatformException {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: const Text('无法写入剪贴板，重试')));
    }
  }

  static String _combinedOutputText(CommandTaskOutput? output) {
    if (output == null) return '';
    final out = output.stdout.text;
    final err = output.stderr.text;
    if (out.isEmpty) return err;
    if (err.isEmpty) return out;
    return out.endsWith('\n') ? '$out$err' : '$out\n$err';
  }

  static int _countLines(String text) {
    if (text.isEmpty) return 0;
    final normalized = text.endsWith('\n')
        ? text.substring(0, text.length - 1)
        : text;
    if (normalized.isEmpty) return 0;
    return '\n'.allMatches(normalized).length + 1;
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final task = widget.task;
    final reduced = AppMotion.reduce(context);

    final (capLabel, capColor) = switch (task.status) {
      CommandTaskStatus.running => ('运行中', qy.termPrompt),
      CommandTaskStatus.starting => ('启动中', qy.termDim),
      CommandTaskStatus.stopping => ('停止中', qy.termDim),
      CommandTaskStatus.succeeded => (
        '退出码 ${task.exitCode ?? 0}',
        QiaoyueSyntaxPalette.terminal.string,
      ),
      CommandTaskStatus.failed => (
        task.exitCode != null && task.exitCode != 0
            ? '退出码 ${task.exitCode}'
            : '已失败',
        QiaoyueColors.dark.err,
      ),
      CommandTaskStatus.timedOut => ('已超时', QiaoyueColors.dark.err),
      CommandTaskStatus.cancelled => ('已停止', qy.termDim),
      CommandTaskStatus.interrupted => ('已中断', qy.termDim),
    };

    final stdoutText = _output?.stdout.text ?? '';
    final stderrText = _output?.stderr.text ?? '';
    final combinedOutput = _combinedOutputText(_output);
    final lineCount = _countLines(stdoutText) + _countLines(stderrText);
    final stdoutBytes = _output?.stdout.totalBytes ?? task.stdoutBytes;
    final stderrBytes = _output?.stderr.totalBytes ?? task.stderrBytes;
    final metaLabel =
        '已输出 $lineCount 行 · stdout ${taskByteSize(stdoutBytes)} · stderr ${taskByteSize(stderrBytes)}';

    final cmdBaseStyle = QiaoyueTypography.mono(
      fontSize: 12,
      height: 19,
      color: qy.termInk,
      tabular: false,
    );

    return RepaintBoundary(
      child: Material(
        key: ValueKey('background-task-terminal-${task.id}'),
        color: qy.term,
        borderRadius: AppRadius.innerAll,
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 顶栏：工作目录（自动换行）+ 状态胶囊。
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      task.cwd.isEmpty ? '~' : task.cwd,
                      style: QiaoyueTypography.mono(
                        fontSize: 11.5,
                        height: 16,
                        color: qy.termDim,
                        tabular: false,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      border: Border.all(color: qy.termLine),
                      borderRadius: AppRadius.tagAll,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 7),
                      child: Text(
                        capLabel,
                        style: QiaoyueTypography.mono(
                          fontSize: 11,
                          height: 16,
                          fontWeight: FontWeight.w600,
                          color: capColor,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            // 命令区：完整显示、自动换行、不省略，按墨韵终端色板做 Shell 着色。
            DecoratedBox(
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: qy.termLine)),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 2, 2, 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: SelectionArea(
                          child: Text.rich(
                            TextSpan(
                              children: [
                                TextSpan(
                                  text: r'$ ',
                                  style: cmdBaseStyle.copyWith(
                                    color: qy.termPrompt,
                                  ),
                                ),
                                ShellCommandHighlighter.render(
                                  context,
                                  task.command,
                                  cmdBaseStyle,
                                ),
                              ],
                            ),
                            key: ValueKey(
                              'background-task-full-cmd-${task.id}',
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    _TerminalCopyButton(
                      key: ValueKey('background-task-copy-cmd-${task.id}'),
                      tooltip: '复制命令',
                      copied: _copiedCommand,
                      reduced: reduced,
                      onTap: () => _copyText(task.command, isCommand: true),
                    ),
                  ],
                ),
              ),
            ),
            // 输出区：按行完整换行不截断，区内限高 162dp 可滚动并自动贴底。
            DecoratedBox(
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: qy.termLine)),
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: _outputMaxHeight),
                child: NotificationListener<ScrollNotification>(
                  onNotification: _handleOutputScroll,
                  child: RawScrollbar(
                    controller: _outputController,
                    thumbColor: qy.termDim.withValues(alpha: 0.45),
                    radius: const Radius.circular(3),
                    thickness: 3,
                    crossAxisMargin: 2,
                    child: SingleChildScrollView(
                      controller: _outputController,
                      primary: false,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      child: Align(
                        alignment: AlignmentDirectional.topStart,
                        child: _buildOutputContent(
                          qy,
                          stdoutText: stdoutText,
                          stderrText: stderrText,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // 底栏：已输出行数 + stdout / stderr 字节统计 + 复制输出按钮。
            DecoratedBox(
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: qy.termLine)),
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 32),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 0, 2, 0),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          metaLabel,
                          key: ValueKey('background-task-meta-${task.id}'),
                          style: QiaoyueTypography.mono(
                            fontSize: 11,
                            height: 16,
                            color: qy.termDim,
                          ),
                        ),
                      ),
                      _TerminalCopyButton(
                        key: ValueKey('background-task-copy-out-${task.id}'),
                        tooltip: '复制输出',
                        copied: _copiedOutput,
                        reduced: reduced,
                        onTap: combinedOutput.isEmpty
                            ? null
                            : () => _copyText(combinedOutput, isCommand: false),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOutputContent(
    QiaoyueColors qy, {
    required String stdoutText,
    required String stderrText,
  }) {
    final baseStyle = QiaoyueTypography.mono(
      fontSize: 12,
      height: 18,
      color: qy.termInk,
      tabular: false,
    );
    if (_outputError != null && stdoutText.isEmpty && stderrText.isEmpty) {
      return Text(
        _outputError!,
        key: ValueKey('background-task-output-error-${widget.task.id}'),
        style: baseStyle.copyWith(color: QiaoyueColors.dark.err),
      );
    }
    if (stdoutText.isEmpty && stderrText.isEmpty) {
      final placeholder = _output == null && _fetching
          ? '正在读取输出…'
          : widget.task.status.active
          ? '等待输出…'
          : '无输出';
      return Text(
        placeholder,
        key: ValueKey('background-task-output-${widget.task.id}'),
        style: baseStyle.copyWith(color: qy.termDim),
      );
    }

    final cleanOut = stdoutText.endsWith('\n')
        ? stdoutText.substring(0, stdoutText.length - 1)
        : stdoutText;
    final cleanErr = stderrText.endsWith('\n')
        ? stderrText.substring(0, stderrText.length - 1)
        : stderrText;

    return SelectionArea(
      child: Text.rich(
        TextSpan(
          style: baseStyle,
          children: [
            if (cleanOut.isNotEmpty) TextSpan(text: cleanOut),
            if (cleanOut.isNotEmpty && cleanErr.isNotEmpty)
              const TextSpan(text: '\n'),
            if (cleanErr.isNotEmpty)
              TextSpan(
                text: cleanErr,
                style: baseStyle.copyWith(color: QiaoyueColors.dark.err),
              ),
          ],
        ),
        key: ValueKey('background-task-output-${widget.task.id}'),
      ),
    );
  }
}

/// 终端内 32×32 复制图标按钮：点击后就地切换为苔色对勾反馈，绝不缩放。
class _TerminalCopyButton extends StatelessWidget {
  const _TerminalCopyButton({
    required this.tooltip,
    required this.copied,
    required this.reduced,
    required this.onTap,
    super.key,
  });

  final String tooltip;
  final bool copied;
  final bool reduced;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final enabled = onTap != null;
    return Tooltip(
      message: copied ? '已复制' : tooltip,
      child: Semantics(
        button: true,
        enabled: enabled,
        label: copied ? '已复制' : tooltip,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onTap,
            borderRadius: AppRadius.tagAll,
            splashColor: qy.termInk.withValues(alpha: 0.08),
            highlightColor: qy.termInk.withValues(alpha: 0.06),
            hoverColor: qy.termInk.withValues(alpha: 0.05),
            child: SizedBox.square(
              dimension: 32,
              child: Center(
                child: AnimatedSwitcher(
                  duration: reduced ? Duration.zero : AppMotion.effects,
                  child: Icon(
                    copied ? LucideIcons.check : LucideIcons.copy,
                    key: ValueKey<bool>(copied),
                    size: 14,
                    color: copied
                        ? QiaoyueColors.dark.ready
                        : enabled
                        ? qy.termDim
                        : qy.termDim.withValues(alpha: 0.35),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
