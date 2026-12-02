import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/brand_colors.dart';
import '../../../data/models/command_task.dart';
import '../tasks/command_task_controller.dart';
import '../tasks/task_presentation.dart';

/// 仅比较面板展示字段的活跃任务快照，忽略高频 stdout/stderr 字节计数与 outputRevision。
class _ActiveJobsSnapshot {
  const _ActiveJobsSnapshot(this.tasks);

  final List<CommandTask> tasks;

  factory _ActiveJobsSnapshot.fromTasks(
    List<CommandTask> all,
    String? conversationId,
  ) {
    final active = <CommandTask>[];
    for (final task in all) {
      if (task.conversationId == conversationId && task.status.active) {
        active.add(task);
      }
    }
    return _ActiveJobsSnapshot(active);
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! _ActiveJobsSnapshot) return false;
    if (tasks.length != other.tasks.length) return false;
    for (var i = 0; i < tasks.length; i++) {
      final a = tasks[i];
      final b = other.tasks[i];
      if (a.id != b.id ||
          a.command != b.command ||
          a.status != b.status ||
          a.startedAt != b.startedAt ||
          a.createdAt != b.createdAt) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll([
    for (final t in tasks)
      Object.hash(t.id, t.command, t.status, t.startedAt, t.createdAt),
  ]);
}

/// 从编辑框上方伸出的后台任务运行面板。
///
/// 拥有与编辑框区分的色面背景与边距，顶部标题与列表之间具有清晰分割。
/// 单任务展示命令、耗时与停止按钮；多任务收起时展示运行中数量，点击面板直接展开；
/// 展开时点击标题直接收起。
class ChatRunningJobsPanel extends ConsumerStatefulWidget {
  const ChatRunningJobsPanel({
    super.key,
    this.conversationId,
    this.isInputFocused = false,
    this.onExpansionActiveChanged,
  });

  final String? conversationId;

  /// 输入框是否处于聚焦状态；聚焦输入时自动收起展开的任务面板，避免挤压输入法。
  final bool isInputFocused;

  /// 面板处于展开或展开/收起过渡中时通知外层，避免触发消息列表逐帧重排。
  final ValueChanged<bool>? onExpansionActiveChanged;

  @override
  ConsumerState<ChatRunningJobsPanel> createState() =>
      _ChatRunningJobsPanelState();
}

class _ChatRunningJobsPanelState extends ConsumerState<ChatRunningJobsPanel>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  static const _expandDuration = Duration(milliseconds: 200);
  static const _collapseDuration = Duration(milliseconds: 160);

  late final AnimationController _expandController;
  late final CurvedAnimation _expandAnimation;
  final _clockTick = ValueNotifier<int>(0);
  Timer? _timer;
  bool _expanded = false;
  bool _hasExpandedOnce = false;
  bool _reduceMotion = false;
  bool _reportedExpansionActive = false;
  final Set<String> _expandedCommands = <String>{};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _expandController = AnimationController(
      vsync: this,
      duration: _expandDuration,
      reverseDuration: _collapseDuration,
    )..addStatusListener(_onAnimationStatusChanged);
    _expandAnimation = CurvedAnimation(
      parent: _expandController,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = AppMotion.reduce(context);
    if (reduced != _reduceMotion) {
      _reduceMotion = reduced;
      if (_reduceMotion) {
        _expandController.value = _expanded ? 1 : 0;
        _syncExpansionActive();
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _clockTick.dispose();
    _expandAnimation.dispose();
    _expandController.dispose();
    super.dispose();
  }

  void _onAnimationStatusChanged(AnimationStatus status) {
    if (!mounted) return;
    _syncExpansionActive();
    if (status == AnimationStatus.dismissed && !_expanded) {
      // 动画彻底收起后再卸载列表子树，避免中途跳帧。
      setState(() {});
    }
  }

  void _syncExpansionActive() {
    final active =
        _expanded ||
        _expandedCommands.isNotEmpty ||
        _expandController.isAnimating ||
        _expandController.value > 0;
    if (active == _reportedExpansionActive) return;
    _reportedExpansionActive = active;
    widget.onExpansionActiveChanged?.call(active);
  }

  void _setExpanded(bool value) {
    if (_expanded == value) return;
    setState(() {
      _expanded = value;
      if (value) _hasExpandedOnce = true;
      if (!value) _expandedCommands.clear();
    });
    if (_reduceMotion) {
      _expandController.value = value ? 1 : 0;
    } else if (value) {
      _expandController.forward();
    } else {
      _expandController.reverse();
    }
    _syncExpansionActive();
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    if (!mounted) return;
    // 当键盘弹起且当前焦点处于输入树中时，主动收起展开面板，防止编辑框被挤到键盘下方。
    final bottomInset = View.of(context).viewInsets.bottom;
    if (bottomInset > 0 && (_expanded || _expandedCommands.isNotEmpty)) {
      if (FocusScope.of(context).hasFocus) {
        _expandedCommands.clear();
        _setExpanded(false);
        _syncExpansionActive();
      }
    }
  }

  @override
  void didUpdateWidget(covariant ChatRunningJobsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 详情状态不跨会话保留，输入聚焦时也收起以留出键盘空间。
    if (widget.conversationId != oldWidget.conversationId) {
      _hasExpandedOnce = false;
    }
    if (widget.conversationId != oldWidget.conversationId ||
        (widget.isInputFocused && !oldWidget.isInputFocused)) {
      if (_expanded || _expandedCommands.isNotEmpty) {
        _expandedCommands.clear();
        _expanded = false;
        _expandController.value = 0;
        _syncExpansionActive();
      }
    }
  }

  /// 仅在耗时徽标实际可见时驱动局部时钟，避免多任务收起态每秒无意义刷新。
  void _syncTimer(bool needsDurationClock) {
    if (needsDurationClock && _timer == null) {
      _timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) _clockTick.value++;
      });
    } else if (!needsDurationClock && _timer != null) {
      _timer?.cancel();
      _timer = null;
    }
  }

  void _toggleCommand(String taskId) {
    setState(() {
      if (_expandedCommands.contains(taskId)) {
        _expandedCommands.remove(taskId);
      } else {
        _expandedCommands.add(taskId);
      }
    });
    _syncExpansionActive();
  }

  @override
  Widget build(BuildContext context) {
    final activeTasks = ref
        .watch(
          commandTaskControllerProvider.select(
            (state) => _ActiveJobsSnapshot.fromTasks(
              state.tasks,
              widget.conversationId,
            ),
          ),
        )
        .tasks;

    final isMulti = activeTasks.length > 1;
    if (!isMulti) {
      _hasExpandedOnce = false;
      if (_expanded || _expandController.value > 0) {
        _expanded = false;
        _expandController.value = 0;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _syncExpansionActive();
        });
      }
    }

    final tickerEnabled = TickerMode.valuesOf(context).enabled;
    final needsClock =
        tickerEnabled &&
        activeTasks.isNotEmpty &&
        (!isMulti || _expanded || _expandController.value > 0);
    _syncTimer(needsClock);

    if (activeTasks.isEmpty) {
      if (_expandedCommands.isNotEmpty) {
        _expandedCommands.clear();
      }
      if (_reportedExpansionActive) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _syncExpansionActive();
        });
      }
      return const SizedBox.shrink();
    }

    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final brand = context.brandColors;
    final isDark = theme.brightness == Brightness.dark;

    // 与下方纯净输入区域形成鲜明颜色区分的容器底色
    final panelBg = isDark
        ? Color.alphaBlend(
            colors.primaryContainer.withValues(alpha: 0.28),
            colors.surfaceContainerHighest.withValues(alpha: 0.70),
          )
        : Color.alphaBlend(
            brand.tealContainer.withValues(alpha: 0.50),
            colors.surfaceContainerLow,
          );
    final panelBorderColor = (isDark ? colors.outlineVariant : brand.teal)
        .withValues(alpha: isDark ? 0.35 : 0.40);

    return RepaintBoundary(
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // 向上凸出且向下方（编辑框背后）延伸的背景层，实现从编辑框底部伸出来的效果
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            bottom: -28,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: panelBg,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(AppRadius.large),
                ),
                border: Border(
                  top: BorderSide(color: panelBorderColor, width: 1),
                  left: BorderSide(color: panelBorderColor, width: 1),
                  right: BorderSide(color: panelBorderColor, width: 1),
                ),
              ),
            ),
          ),
          // 多任务采用稳定头部 + SizeTransition 抽屉展开，单任务直接渲染紧凑条。
          if (isMulti)
            _buildMultiTaskPanel(context, activeTasks)
          else
            _buildSingleTaskBar(context, activeTasks.first),
        ],
      ),
    );
  }

  Widget _buildMultiTaskPanel(
    BuildContext context,
    List<CommandTask> activeTasks,
  ) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final brand = context.brandColors;
    final isDark = theme.brightness == Brightness.dark;
    final dividerColor = colors.outlineVariant.withValues(
      alpha: isDark ? 0.35 : 0.45,
    );
    final showListBody = _expanded || !_expandController.isDismissed;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: _expanded
                ? const ValueKey('running-jobs-collapse-button')
                : const ValueKey('running-jobs-compact-multi'),
            onTap: () {
              if (!_expanded) FocusScope.of(context).unfocus();
              _setExpanded(!_expanded);
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.m + 2,
                vertical: 14,
              ),
              child: Row(
                children: [
                  if (_expanded)
                    Icon(LucideIcons.terminal, size: 16, color: colors.primary)
                  else
                    _buildIndicator(brand.teal),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      _expanded
                          ? '后台任务 (${activeTasks.length})'
                          : '${activeTasks.length} 个后台任务运行中',
                      style:
                          (_expanded
                                  ? theme.textTheme.titleSmall
                                  : theme.textTheme.bodyMedium)
                              ?.copyWith(
                                fontWeight: FontWeight.w600,
                                color: _expanded
                                    ? colors.primary
                                    : colors.onSurface,
                              ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (_hasExpandedOnce || showListBody)
          Offstage(
            offstage: !showListBody,
            child: TickerMode(
              enabled: showListBody,
              child: ExcludeFocus(
                excluding: !_expanded,
                child: IgnorePointer(
                  ignoring: !_expanded,
                  child: ExcludeSemantics(
                    excluding: !_expanded,
                    child: ClipRect(
                      child: SizeTransition(
                        sizeFactor: _expandAnimation,
                        alignment: Alignment.topCenter,
                        child: FadeTransition(
                          opacity: _expandAnimation,
                          child: RepaintBoundary(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Divider(
                                  height: 1,
                                  thickness: 1,
                                  color: dividerColor,
                                ),
                                ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxHeight:
                                        MediaQuery.viewInsetsOf(context)
                                                .bottom >
                                            0
                                        ? 100
                                        : 180,
                                  ),
                                  child: Material(
                                    type: MaterialType.transparency,
                                    child: SingleChildScrollView(
                                      primary: false,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: AppSpacing.m,
                                        vertical: AppSpacing.xs,
                                      ),
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          for (
                                            var index = 0;
                                            index < activeTasks.length;
                                            index++
                                          ) ...[
                                            if (index > 0)
                                              Divider(
                                                height: 1,
                                                thickness: 0.5,
                                                color: dividerColor.withValues(
                                                  alpha: 0.5,
                                                ),
                                              ),
                                            _buildExpandedTaskRow(
                                              context,
                                              activeTasks[index],
                                            ),
                                          ],
                                        ],
                                      ),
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
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildExpandedTaskRow(BuildContext context, CommandTask task) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isExpandedCmd = _expandedCommands.contains(task.id);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: InkWell(
                  borderRadius: AppRadius.extraSmallAll,
                  onTap: () {
                    FocusScope.of(context).unfocus();
                    _toggleCommand(task.id);
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: AppSpacing.xs,
                      horizontal: 2,
                    ),
                    child: Text(
                      task.command,
                      key: ValueKey('running-job-command-${task.id}'),
                      maxLines: isExpandedCmd ? null : 1,
                      overflow: isExpandedCmd
                          ? TextOverflow.visible
                          : TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontFamily: 'monospace',
                        fontWeight: FontWeight.w500,
                        color: colors.onSurface,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.s),
              _TaskDurationBadge(task: task, clockTick: _clockTick),
              const SizedBox(width: AppSpacing.xs),
              IconButton(
                key: ValueKey('running-job-stop-${task.id}'),
                tooltip: '停止任务',
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                icon: Icon(LucideIcons.square, size: 14, color: colors.error),
                onPressed: () => ref
                    .read(commandTaskControllerProvider.notifier)
                    .stop(task.id, conversationId: task.conversationId),
              ),
            ],
          ),
          if (isExpandedCmd)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xs),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.surfaceContainerHighest.withValues(alpha: 0.45),
                  borderRadius: AppRadius.smallAll,
                ),
                child: Padding(
                  padding: const EdgeInsets.all(AppSpacing.s),
                  child: SelectableText(
                    task.command,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                      color: colors.onSurface,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildSingleTaskBar(BuildContext context, CommandTask task) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final brand = context.brandColors;
    final isExpandedCmd = _expandedCommands.contains(task.id);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: ValueKey('running-job-compact-${task.id}'),
            onTap: () {
              FocusScope.of(context).unfocus();
              _toggleCommand(task.id);
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.m + 2,
                vertical: 14,
              ),
              child: Row(
                children: [
                  _buildIndicator(brand.teal),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      task.command,
                      key: ValueKey('running-job-command-${task.id}'),
                      maxLines: isExpandedCmd ? null : 1,
                      overflow: isExpandedCmd
                          ? TextOverflow.visible
                          : TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontFamily: 'monospace',
                        fontWeight: FontWeight.w500,
                        color: colors.onSurface,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.s),
                  _TaskDurationBadge(task: task, clockTick: _clockTick),
                  const SizedBox(width: AppSpacing.xs),
                  IconButton(
                    key: ValueKey('running-job-stop-${task.id}'),
                    tooltip: '停止任务',
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints(
                      minWidth: 32,
                      minHeight: 32,
                    ),
                    icon: Icon(
                      LucideIcons.square,
                      size: 14,
                      color: colors.error,
                    ),
                    onPressed: () => ref
                        .read(commandTaskControllerProvider.notifier)
                        .stop(task.id, conversationId: task.conversationId),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (isExpandedCmd)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.m,
              0,
              AppSpacing.m,
              AppSpacing.s,
            ),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.surfaceContainerHighest.withValues(alpha: 0.45),
                borderRadius: AppRadius.smallAll,
              ),
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.s),
                child: SelectableText(
                  task.command,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontFamily: 'monospace',
                    color: colors.onSurface,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// 使用同心半透明光环替代 BoxShadow 模糊，保持视觉发光同时省去每帧阴影模糊着色。
  Widget _buildIndicator(Color color) {
    return SizedBox.square(
      dimension: 14,
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: color.withValues(alpha: 0.22),
        ),
        child: Center(
          child: SizedBox.square(
            dimension: 8,
            child: DecoratedBox(
              decoration: BoxDecoration(shape: BoxShape.circle, color: color),
            ),
          ),
        ),
      ),
    );
  }
}

/// 独立响应 1 秒时钟的耗时徽标，避免每秒重建整个任务面板。
class _TaskDurationBadge extends StatelessWidget {
  const _TaskDurationBadge({required this.task, required this.clockTick});

  final CommandTask task;
  final ValueNotifier<int> clockTick;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final style = theme.textTheme.labelSmall?.copyWith(
      color: colors.onSurfaceVariant,
      fontWeight: FontWeight.w600,
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: AppRadius.fullAll,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.s,
          vertical: 2,
        ),
        child: ValueListenableBuilder<int>(
          valueListenable: clockTick,
          builder: (context, _, _) => Text(
            taskDuration(task),
            key: ValueKey('running-job-duration-${task.id}'),
            style: style,
          ),
        ),
      ),
    );
  }
}
