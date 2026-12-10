import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../data/models/command_task.dart';
import '../tasks/task_presentation.dart';
import 'background_task_terminal.dart';
import '../../core/widgets/icons/icons.dart';

/// 后台任务底板中的单条任务行（含原地展开的深色终端预览与元信息脚行）。
///
/// 输入：任务快照 [task]、展开态 [expanded]、局部 1 秒时钟 [clockTick]、
/// 展开切换回调 [onToggle] 与停止回调 [onStop]。
/// 输出：最小高 64dp 的可展开任务行；展开时命令摘要行平滑收起、展开箭头临界翻转 180°，
/// 下方左缩进 26dp 临界展开深色终端预览与启动/超时说明行。
/// 副作用：维护局部展开过渡、停止中防重入态，以及运行中状态结呼吸与加载旋转动画。
class BackgroundTaskRow extends StatefulWidget {
  const BackgroundTaskRow({
    required this.task,
    required this.expanded,
    required this.clockTick,
    required this.onToggle,
    required this.onStop,
    super.key,
  });

  final CommandTask task;
  final bool expanded;
  final ValueListenable<int> clockTick;
  final VoidCallback onToggle;
  final Future<void> Function() onStop;

  @override
  State<BackgroundTaskRow> createState() => _BackgroundTaskRowState();
}

class _BackgroundTaskRowState extends State<BackgroundTaskRow>
    with SingleTickerProviderStateMixin {
  late final AnimationController _expandController;
  late final CurvedAnimation _expandAnimation;
  late final CurvedAnimation _fadeAnimation;
  late final Animation<double> _chevronTurns;
  late final Animation<double> _summarySizeAnimation;
  late final Animation<double> _summaryFadeAnimation;

  bool _reduceMotion = false;
  bool _stopPending = false;

  @override
  void initState() {
    super.initState();
    _expandController = AnimationController(
      vsync: this,
      duration: AppMotion.expansionOpen,
      reverseDuration: AppMotion.expansionClose,
      value: widget.expanded ? 1 : 0,
    )..addStatusListener(_onExpandStatusChanged);
    _expandAnimation = CurvedAnimation(
      parent: _expandController,
      curve: AppMotion.criticalCurve,
      reverseCurve: AppMotion.criticalReverseCurve,
    );
    _fadeAnimation = CurvedAnimation(
      parent: _expandController,
      curve: Curves.easeOut,
      reverseCurve: Curves.easeIn,
    );
    _chevronTurns = Tween<double>(begin: 0, end: 0.5).animate(_expandAnimation);
    _summarySizeAnimation = ReverseAnimation(_expandAnimation);
    _summaryFadeAnimation = ReverseAnimation(_fadeAnimation);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = AppMotion.reduce(context);
    if (reduced != _reduceMotion) {
      _reduceMotion = reduced;
      if (_reduceMotion) {
        _expandController.value = widget.expanded ? 1 : 0;
      }
    }
  }

  @override
  void didUpdateWidget(covariant BackgroundTaskRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.task.id != oldWidget.task.id) {
      _stopPending = false;
    } else if (widget.task.status != CommandTaskStatus.running &&
        widget.task.status != CommandTaskStatus.starting) {
      _stopPending = false;
    }

    if (widget.expanded != oldWidget.expanded) {
      if (_reduceMotion) {
        _expandController.value = widget.expanded ? 1 : 0;
      } else if (widget.expanded) {
        _expandController.forward();
      } else {
        _expandController.reverse();
      }
    }
  }

  @override
  void dispose() {
    _expandController.removeStatusListener(_onExpandStatusChanged);
    _fadeAnimation.dispose();
    _expandAnimation.dispose();
    _expandController.dispose();
    super.dispose();
  }

  void _onExpandStatusChanged(AnimationStatus status) {
    if (!mounted) return;
    if (status == AnimationStatus.dismissed && !widget.expanded) {
      // 收起动画彻底结束后卸载终端子树，释放滚动控制器与轮询状态。
      setState(() {});
    }
  }

  Future<void> _handleStop() async {
    if (_stopPending) return;
    setState(() => _stopPending = true);
    try {
      await widget.onStop();
    } finally {
      if (mounted) {
        setState(() => _stopPending = false);
      }
    }
  }

  static String _formatStartTime(CommandTask task) {
    final local = (task.startedAt ?? task.createdAt).toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
  }

  static String _formatTimeout(int? timeoutMs) {
    if (timeoutMs == null || timeoutMs <= 0) return '不限时';
    final totalSeconds = (timeoutMs / 1000).round();
    if (totalSeconds < 60) return '超时 $totalSeconds 秒';
    final hours = totalSeconds ~/ 3600;
    final minutes = (totalSeconds % 3600) ~/ 60;
    final seconds = totalSeconds % 60;
    if (hours > 0) {
      if (minutes == 0) return '超时 $hours 时';
      return '超时 $hours 时 $minutes 分';
    }
    if (seconds == 0) return '超时 $minutes 分';
    return '超时 $minutes 分 $seconds 秒';
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final task = widget.task;
    final reduced = AppMotion.reduce(context);
    final status = _stopPending && task.status.active
        ? CommandTaskStatus.stopping
        : task.status;
    final isTerminal = !status.active;
    final canStop =
        !_stopPending &&
        (task.status == CommandTaskStatus.running ||
            task.status == CommandTaskStatus.starting);
    final showDetail = widget.expanded || !_expandController.isDismissed;
    final displayTitle = task.title.trim().isNotEmpty
        ? task.title
        : task.command;
    final colorDuration = reduced ? Duration.zero : AppMotion.colorTransition;
    final footText =
        '启动于 ${_formatStartTime(task)} · ${_formatTimeout(task.timeoutMs)}';
    final errorMessage = task.error?.trim();

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Semantics(
                button: true,
                expanded: widget.expanded,
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    key: ValueKey('background-task-row-${task.id}'),
                    borderRadius: AppRadius.innerAll,
                    onTap: widget.onToggle,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 64),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            ExcludeSemantics(
                              child: SizedBox.square(
                                dimension: 14,
                                child: Center(
                                  child: AnimatedSwitcher(
                                    duration: reduced
                                        ? Duration.zero
                                        : AppMotion.effects,
                                    child: _TaskStatusKnot(
                                      key: ValueKey<CommandTaskStatus>(status),
                                      status: status,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  AnimatedDefaultTextStyle(
                                    duration: colorDuration,
                                    curve: Curves.easeOut,
                                    style: TextStyle(
                                      fontSize: 15,
                                      height: 22 / 15,
                                      fontWeight: FontWeight.w500,
                                      color: isTerminal ? qy.ink2 : qy.ink,
                                    ),
                                    child: Text(
                                      displayTitle,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  ClipRect(
                                    child: SizeTransition(
                                      sizeFactor: _summarySizeAnimation,
                                      alignment: Alignment.topCenter,
                                      child: FadeTransition(
                                        opacity: _summaryFadeAnimation,
                                        child: Padding(
                                          padding: const EdgeInsets.only(
                                            top: 2,
                                          ),
                                          child: Text(
                                            task.command,
                                            key: ValueKey(
                                              'background-task-summary-${task.id}',
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: QiaoyueTypography.mono(
                                              fontSize: 12,
                                              height: 17,
                                              color: qy.ink2,
                                              tabular: false,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 12),
                            ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth:
                                    MediaQuery.sizeOf(context).width * 0.38,
                              ),
                              child: _TaskRightStatus(
                                task: task,
                                effectiveStatus: status,
                                clockTick: widget.clockTick,
                              ),
                            ),
                            const SizedBox(width: 12),
                            ExcludeSemantics(
                              child: RotationTransition(
                                turns: _chevronTurns,
                                child: QiaoyueIcon(
                                  QiaoyueIcons.chevronDown,
                                  size: 16,
                                  color: qy.ink2,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 4),
            SizedBox.square(
              dimension: 40,
              child: AnimatedSwitcher(
                duration: reduced ? Duration.zero : AppMotion.effects,
                child: canStop
                    ? Tooltip(
                        key: const ValueKey<String>('stop-btn'),
                        message: '停止任务',
                        child: Semantics(
                          button: true,
                          label: '停止任务',
                          child: Material(
                            type: MaterialType.transparency,
                            child: InkWell(
                              key: ValueKey('background-task-stop-${task.id}'),
                              borderRadius: AppRadius.innerAll,
                              onTap: _handleStop,
                              child: SizedBox.square(
                                dimension: 40,
                                child: Center(
                                  child: QiaoyueIcon(
                                    QiaoyueIcons.stop,
                                    size: 14,
                                    color: qy.err,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      )
                    : const SizedBox.square(
                        key: ValueKey<String>('stop-placeholder'),
                        dimension: 40,
                      ),
              ),
            ),
          ],
        ),
        if (showDetail)
          ExcludeFocus(
            excluding: !widget.expanded,
            child: IgnorePointer(
              ignoring: !widget.expanded,
              child: ExcludeSemantics(
                excluding: !widget.expanded,
                child: ClipRect(
                  child: SizeTransition(
                    sizeFactor: _expandAnimation,
                    alignment: Alignment.topCenter,
                    child: FadeTransition(
                      opacity: _fadeAnimation,
                      child: Padding(
                        padding: const EdgeInsetsDirectional.fromSTEB(
                          26,
                          0,
                          0,
                          14,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            BackgroundTaskTerminal(
                              task: task,
                              expanded: widget.expanded,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              footText,
                              key: ValueKey('background-task-foot-${task.id}'),
                              style: TextStyle(
                                fontSize: 12,
                                height: 18 / 12,
                                color: qy.ink2,
                                fontFeatures: QiaoyueTypography.tabularFeatures,
                              ),
                            ),
                            if (isTerminal &&
                                errorMessage != null &&
                                errorMessage.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(
                                errorMessage,
                                style: TextStyle(
                                  fontSize: 12,
                                  height: 18 / 12,
                                  color: qy.err,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 右侧等宽状态 / 实时耗时文案：运行中仅订阅局部 1 秒时钟，不重建整行。
class _TaskRightStatus extends StatelessWidget {
  const _TaskRightStatus({
    required this.task,
    required this.effectiveStatus,
    required this.clockTick,
  });

  final CommandTask task;
  final CommandTaskStatus effectiveStatus;
  final ValueListenable<int> clockTick;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    if (effectiveStatus == CommandTaskStatus.running) {
      final style = QiaoyueTypography.mono(
        fontSize: 12,
        height: 18,
        fontWeight: FontWeight.w500,
        color: qy.ink2,
      );
      return ValueListenableBuilder<int>(
        valueListenable: clockTick,
        builder: (context, _, _) => Text(
          taskDuration(task),
          key: ValueKey('background-task-right-${task.id}'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: style,
        ),
      );
    }

    final (label, color, weight) = switch (effectiveStatus) {
      CommandTaskStatus.starting => ('启动中', qy.ink2, FontWeight.w500),
      CommandTaskStatus.stopping => ('停止中', qy.ink2, FontWeight.w500),
      CommandTaskStatus.succeeded => (
        '已完成 · 退出码 ${task.exitCode ?? 0}',
        qy.ready,
        FontWeight.w600,
      ),
      CommandTaskStatus.failed => (
        task.exitCode != null ? '已失败 · 退出码 ${task.exitCode}' : '已失败',
        qy.err,
        FontWeight.w600,
      ),
      CommandTaskStatus.timedOut => ('已超时', qy.err, FontWeight.w600),
      CommandTaskStatus.cancelled => ('已停止', qy.ink2, FontWeight.w600),
      CommandTaskStatus.interrupted => ('已中断', qy.ink2, FontWeight.w600),
      CommandTaskStatus.running => (
        taskDuration(task),
        qy.ink2,
        FontWeight.w500,
      ),
    };

    return Text(
      label,
      key: ValueKey('background-task-right-${task.id}'),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: QiaoyueTypography.mono(
        fontSize: 12,
        height: 18,
        fontWeight: weight,
        color: color,
      ),
    );
  }
}

/// 14dp 任务状态结：运行中呼吸茜点、启动/停止中旋转加载、终态对应语义图标。
class _TaskStatusKnot extends StatelessWidget {
  const _TaskStatusKnot({required this.status, super.key});

  final CommandTaskStatus status;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return switch (status) {
      CommandTaskStatus.running => const _BreathingAccentKnot(),
      CommandTaskStatus.starting ||
      CommandTaskStatus.stopping => const _SpinningLoaderKnot(),
      CommandTaskStatus.succeeded => QiaoyueIcon(
        QiaoyueIcons.success,
        size: 14,
        color: qy.ready,
      ),
      CommandTaskStatus.failed || CommandTaskStatus.timedOut => QiaoyueIcon(
        QiaoyueIcons.error,
        size: 14,
        color: qy.err,
      ),
      CommandTaskStatus.cancelled => QiaoyueIcon(
        QiaoyueIcons.stop,
        size: 14,
        color: qy.ink2,
      ),
      CommandTaskStatus.interrupted => QiaoyueIcon(
        QiaoyueIcons.interrupted,
        size: 14,
        color: qy.ink2,
      ),
    };
  }
}

/// 运行中呼吸茜点：14dp `halo` 外晕 1.5s 循环呼吸（scale 1.0↔1.28, opacity 1.0↔0.55）+ 7dp `accent` 实心点。
class _BreathingAccentKnot extends StatefulWidget {
  const _BreathingAccentKnot();

  @override
  State<_BreathingAccentKnot> createState() => _BreathingAccentKnotState();
}

class _BreathingAccentKnotState extends State<_BreathingAccentKnot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: AppMotion.haloBreathe,
  );
  late final CurvedAnimation _curved = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeInOut,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final shouldAnimate =
        !AppMotion.reduce(context) && TickerMode.valuesOf(context).enabled;
    if (shouldAnimate) {
      if (!_controller.isAnimating) _controller.repeat(reverse: true);
    } else {
      _controller
        ..stop()
        ..value = 0;
    }
  }

  @override
  void dispose() {
    _curved.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return SizedBox.square(
      dimension: 14,
      child: Stack(
        alignment: Alignment.center,
        clipBehavior: Clip.none,
        children: [
          AnimatedBuilder(
            animation: _curved,
            builder: (context, child) {
              final t = _curved.value;
              final scale = 1.0 + 0.28 * t;
              final opacity = 1.0 - 0.45 * t;
              return Opacity(
                opacity: opacity,
                child: Transform.scale(scale: scale, child: child),
              );
            },
            child: DecoratedBox(
              decoration: BoxDecoration(shape: BoxShape.circle, color: qy.halo),
              child: const SizedBox.square(dimension: 14),
            ),
          ),
          DecoratedBox(
            decoration: BoxDecoration(shape: BoxShape.circle, color: qy.accent),
            child: const SizedBox.square(dimension: 7),
          ),
        ],
      ),
    );
  }
}

/// 启动中 / 停止中旋转 `loaderCircle` 图标，减少动态效果时保持静止。
class _SpinningLoaderKnot extends StatefulWidget {
  const _SpinningLoaderKnot();

  @override
  State<_SpinningLoaderKnot> createState() => _SpinningLoaderKnotState();
}

class _SpinningLoaderKnotState extends State<_SpinningLoaderKnot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1000),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final shouldAnimate =
        !AppMotion.reduce(context) && TickerMode.valuesOf(context).enabled;
    if (shouldAnimate) {
      if (!_controller.isAnimating) _controller.repeat();
    } else {
      _controller
        ..stop()
        ..value = 0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return RotationTransition(
      turns: _controller,
      child: QiaoyueIcon(QiaoyueIcons.running, size: 14, color: qy.ink2),
    );
  }
}
