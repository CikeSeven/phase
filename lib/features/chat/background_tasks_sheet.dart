import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_motion.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_option_sheet.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/command_task.dart';
import '../tasks/command_task_controller.dart';
import 'active_conversation.dart';
import 'background_task_row.dart';

/// 弹出当前会话的后台任务管理底板。
Future<void> showBackgroundTasksSheet(
  BuildContext context, {
  required String conversationId,
}) => showAppOptionSheet<void>(
  context: context,
  backgroundColor: Colors.transparent,
  builder: (context) => BackgroundTasksSheet(conversationId: conversationId),
);

/// 仅比较底板展示所需字段的会话任务快照，忽略高频 stdout/stderr 字节数与 outputRevision。
class _ConversationTasksSnapshot {
  const _ConversationTasksSnapshot(this.tasks);

  final List<CommandTask> tasks;

  factory _ConversationTasksSnapshot.fromTasks(
    List<CommandTask> all,
    String conversationId,
  ) {
    final matched = <CommandTask>[];
    for (final task in all) {
      if (task.conversationId == conversationId) {
        matched.add(task);
      }
    }
    return _ConversationTasksSnapshot(matched);
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! _ConversationTasksSnapshot) return false;
    if (tasks.length != other.tasks.length) return false;
    for (var i = 0; i < tasks.length; i++) {
      final a = tasks[i];
      final b = other.tasks[i];
      if (a.id != b.id ||
          a.title != b.title ||
          a.command != b.command ||
          a.cwd != b.cwd ||
          a.status != b.status ||
          a.createdAt != b.createdAt ||
          a.startedAt != b.startedAt ||
          a.finishedAt != b.finishedAt ||
          a.exitCode != b.exitCode ||
          a.signal != b.signal ||
          a.timeoutMs != b.timeoutMs ||
          a.error != b.error) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll([
    for (final t in tasks)
      Object.hash(
        t.id,
        t.title,
        t.command,
        t.cwd,
        t.status,
        t.createdAt,
        t.startedAt,
        t.finishedAt,
        t.exitCode,
        t.signal,
        t.timeoutMs,
        t.error,
      ),
  ]);
}

/// 后台任务列表底板（基于 `AppSheet`）。
///
/// 输入：当前会话 ID [conversationId]。
/// 输出：贴合内容且封顶可用高度 85% 的底板；标题区展示计数，
/// 正文区展示底板打开期间见过的所有任务（进行中结束的任务原位保留至关闭后移除），
/// 支持同时展开多行查看完整命令与实时输出。
/// 副作用：仅在底板打开且存在运行中任务时每秒驱动局部计时；会话切换时自动关闭。
class BackgroundTasksSheet extends ConsumerStatefulWidget {
  const BackgroundTasksSheet({required this.conversationId, super.key});

  final String conversationId;

  @override
  ConsumerState<BackgroundTasksSheet> createState() =>
      _BackgroundTasksSheetState();
}

class _BackgroundTasksSheetState extends ConsumerState<BackgroundTasksSheet> {
  final List<String> _trackedIds = <String>[];
  final Set<String> _expandedIds = <String>{};
  final ValueNotifier<int> _clockTick = ValueNotifier<int>(0);

  Timer? _clockTimer;
  bool _closingOnSwitch = false;

  @override
  void initState() {
    super.initState();
    final initial = ref.read(commandTaskControllerProvider).tasks;
    for (final task in initial) {
      if (task.conversationId == widget.conversationId && task.status.active) {
        _trackedIds.add(task.id);
      }
    }
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    _clockTick.dispose();
    super.dispose();
  }

  void _syncClock(bool needsClock) {
    if (needsClock && _clockTimer == null) {
      _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) _clockTick.value++;
      });
    } else if (!needsClock && _clockTimer != null) {
      _clockTimer?.cancel();
      _clockTimer = null;
    }
  }

  void _toggleRow(String id) {
    setState(() {
      if (!_expandedIds.remove(id)) {
        _expandedIds.add(id);
      }
    });
  }

  Future<void> _stopTask(CommandTask task) async {
    try {
      await ref
          .read(commandTaskControllerProvider.notifier)
          .stop(task.id, conversationId: task.conversationId);
    } catch (error) {
      if (!mounted) return;
      _showError(error is Failure ? error.userMessage : '停止任务失败');
    }
  }

  void _showError(String message) {
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(buildAppSnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    // 切换会话时自动关闭底板，不跨会话残留任务列表与展开状态。
    ref.listen(activeConversationProvider, (prev, next) {
      if (_closingOnSwitch) return;
      if (next.conversationId != widget.conversationId) {
        _closingOnSwitch = true;
        void popIfCurrent() {
          if (!mounted) return;
          if (ModalRoute.of(context)?.isCurrent == true) {
            Navigator.of(context).pop();
          }
        }

        if (SchedulerBinding.instance.schedulerPhase !=
            SchedulerPhase.persistentCallbacks) {
          popIfCurrent();
        } else {
          WidgetsBinding.instance.addPostFrameCallback((_) => popIfCurrent());
          WidgetsBinding.instance.ensureVisualUpdate();
        }
      }
    });

    final conversationTasks = ref
        .watch(
          commandTaskControllerProvider.select(
            (state) => _ConversationTasksSnapshot.fromTasks(
              state.tasks,
              widget.conversationId,
            ),
          ),
        )
        .tasks;

    final byId = <String, CommandTask>{
      for (final task in conversationTasks) task.id: task,
    };
    for (final task in conversationTasks) {
      if (task.status.active && !_trackedIds.contains(task.id)) {
        _trackedIds.add(task.id);
      }
    }
    final visibleTasks = <CommandTask>[for (final id in _trackedIds) ?byId[id]];

    var activeCount = 0;
    var hasRunning = false;
    for (final task in visibleTasks) {
      if (task.status.active) {
        activeCount++;
        if (task.status == CommandTaskStatus.running) {
          hasRunning = true;
        }
      }
    }
    final doneCount = visibleTasks.length - activeCount;

    final tickerEnabled = TickerMode.valuesOf(context).enabled;
    _syncClock(tickerEnabled && hasRunning);

    final qy = context.qy;
    final reduced = AppMotion.reduce(context);
    final headerMeta = doneCount > 0
        ? '$activeCount 个运行中 · $doneCount 个已结束'
        : '$activeCount 个运行中';

    return AppSheet(
      key: const ValueKey('background-tasks-sheet'),
      title: '后台任务',
      titleWidget: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '后台任务',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: QiaoyueTypography.serif(
              fontSize: 18,
              height: 26,
              fontWeight: FontWeight.w600,
              color: qy.ink,
            ),
          ),
          const SizedBox(height: 4),
          AnimatedSwitcher(
            duration: reduced ? Duration.zero : AppMotion.effects,
            layoutBuilder: (currentChild, previousChildren) => Stack(
              alignment: AlignmentDirectional.centerStart,
              children: [...previousChildren, ?currentChild],
            ),
            child: Text(
              headerMeta,
              key: ValueKey<String>(headerMeta),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                height: 20 / 13,
                color: qy.ink2,
                fontFeatures: QiaoyueTypography.tabularFeatures,
              ),
            ),
          ),
        ],
      ),
      fitContent: true,
      scrollableChild: false,
      child: visibleTasks.isEmpty
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: 20),
              child: Text(
                '当前会话没有后台任务',
                style: TextStyle(fontSize: 14, height: 22 / 14, color: qy.ink2),
              ),
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < visibleTasks.length; i++) ...[
                  if (i > 0) const QiaoyueDashedDivider(),
                  BackgroundTaskRow(
                    key: ValueKey('background-task-item-${visibleTasks[i].id}'),
                    task: visibleTasks[i],
                    expanded: _expandedIds.contains(visibleTasks[i].id),
                    clockTick: _clockTick,
                    onToggle: () => _toggleRow(visibleTasks[i].id),
                    onStop: () => _stopTask(visibleTasks[i]),
                  ),
                ],
              ],
            ),
    );
  }
}
