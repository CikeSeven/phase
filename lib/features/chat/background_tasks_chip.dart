import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../data/models/command_task.dart';
import '../tasks/command_task_controller.dart';
import 'background_tasks_sheet.dart';
import '../../core/widgets/icons/icons.dart';

/// 计算指定会话的活跃后台任务数量（启动中 / 运行中 / 停止中）。
int countActiveConversationTasks(
  List<CommandTask> tasks,
  String? conversationId,
) {
  if (conversationId == null) return 0;
  var count = 0;
  for (final task in tasks) {
    if (task.conversationId == conversationId && task.status.active) {
      count++;
    }
  }
  return count;
}

/// 聊天输入栏工具条中的后台任务入口（`>_ N`）。
///
/// 输入：当前会话 ID [conversationId] 与打开底板前回调 [onBeforeOpen]（用于收起键盘与附件面板）。
/// 输出：位于权限模式按钮左侧的紧凑入口芯片，展示终端图标与活跃任务计数，
/// 出现/消失采用临界弹簧水平伸缩与淡入淡出，计数变化采用 200ms 上移淡切。
/// 副作用：点按后弹出后台任务底板，底板打开期间维持 `user` 激活底色并暂缓收起直至关闭。
class BackgroundTasksChip extends ConsumerStatefulWidget {
  const BackgroundTasksChip({
    required this.conversationId,
    this.onBeforeOpen,
    super.key,
  });

  final String? conversationId;
  final VoidCallback? onBeforeOpen;

  @override
  ConsumerState<BackgroundTasksChip> createState() =>
      _BackgroundTasksChipState();
}

class _BackgroundTasksChipState extends ConsumerState<BackgroundTasksChip>
    with SingleTickerProviderStateMixin {
  static const _countSwitchDuration = Duration(milliseconds: 200);
  static const _countShiftOffset = 4.0;

  late final AnimationController _visibilityController;
  late final CurvedAnimation _sizeAnimation;
  late final CurvedAnimation _fadeAnimation;

  bool _visible = false;
  bool _sheetOpen = false;
  bool _reduceMotion = false;
  int _displayCount = 0;

  @override
  void initState() {
    super.initState();
    final initialCount = countActiveConversationTasks(
      ref.read(commandTaskControllerProvider).tasks,
      widget.conversationId,
    );
    _visible = initialCount > 0;
    _displayCount = initialCount;
    _visibilityController = AnimationController(
      vsync: this,
      duration: AppMotion.expansionOpen,
      reverseDuration: AppMotion.expansionClose,
      value: _visible ? 1 : 0,
    )..addStatusListener(_onVisibilityStatusChanged);
    _sizeAnimation = CurvedAnimation(
      parent: _visibilityController,
      curve: AppMotion.criticalCurve,
      reverseCurve: AppMotion.criticalReverseCurve,
    );
    _fadeAnimation = CurvedAnimation(
      parent: _visibilityController,
      curve: Curves.easeOut,
      reverseCurve: Curves.easeIn,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = AppMotion.reduce(context);
    if (reduced != _reduceMotion) {
      _reduceMotion = reduced;
      if (_reduceMotion) {
        _visibilityController.value = _visible ? 1 : 0;
      }
    }
  }

  @override
  void dispose() {
    _visibilityController.removeStatusListener(_onVisibilityStatusChanged);
    _fadeAnimation.dispose();
    _sizeAnimation.dispose();
    _visibilityController.dispose();
    super.dispose();
  }

  void _onVisibilityStatusChanged(AnimationStatus status) {
    if (!mounted) return;
    if (status == AnimationStatus.dismissed && !_visible) {
      setState(() {});
    }
  }

  void _syncVisibility(bool shouldShow) {
    if (_visible == shouldShow) return;
    _visible = shouldShow;
    if (_reduceMotion) {
      _visibilityController.value = shouldShow ? 1 : 0;
    } else if (shouldShow) {
      _visibilityController.forward();
    } else {
      _visibilityController.reverse();
    }
  }

  Future<void> _openSheet() async {
    final conversationId = widget.conversationId;
    if (_sheetOpen || conversationId == null) return;
    widget.onBeforeOpen?.call();
    setState(() => _sheetOpen = true);
    try {
      await showBackgroundTasksSheet(context, conversationId: conversationId);
    } finally {
      if (mounted) {
        final activeCount = countActiveConversationTasks(
          ref.read(commandTaskControllerProvider).tasks,
          widget.conversationId,
        );
        setState(() {
          _sheetOpen = false;
          if (activeCount > 0) _displayCount = activeCount;
        });
        _syncVisibility(activeCount > 0);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final activeCount = ref.watch(
      commandTaskControllerProvider.select(
        (state) =>
            countActiveConversationTasks(state.tasks, widget.conversationId),
      ),
    );

    final shouldShow = activeCount > 0 || _sheetOpen;
    if (activeCount > 0) {
      _displayCount = activeCount;
    } else if (_sheetOpen) {
      // 底板打开期间全部结束时同步展示真实活跃计数 0；底板关闭后再收缩淡出。
      _displayCount = 0;
    }
    _syncVisibility(shouldShow);

    final qy = context.qy;
    final reduced = AppMotion.reduce(context);
    final shownCount = _displayCount;
    final semanticLabel = activeCount > 0 ? '后台任务，$activeCount 个运行中' : '后台任务';

    final button = Semantics(
      button: true,
      label: semanticLabel,
      hint: '打开后台任务列表',
      excludeSemantics: true,
      child: Tooltip(
        message: semanticLabel,
        child: AnimatedContainer(
          duration: reduced ? Duration.zero : AppMotion.colorTransition,
          curve: Curves.easeOut,
          decoration: BoxDecoration(
            color: _sheetOpen ? qy.user : Colors.transparent,
            borderRadius: AppRadius.innerAll,
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              key: const ValueKey('chat-background-tasks-chip'),
              borderRadius: AppRadius.innerAll,
              onTap: _openSheet,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 44, minHeight: 40),
                child: Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(10, 8, 9, 8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      // 后台任务可能持续数小时，胶囊常驻输入栏，不挂循环动效以免
                      // 持续出帧耗电；运行态由茜色与计数表达。
                      ExcludeSemantics(
                        child: QiaoyueIcon(
                          QiaoyueIcons.terminal,
                          size: 15,
                          color: activeCount > 0 ? qy.accent : qy.ink2,
                        ),
                      ),
                      const SizedBox(width: 5),
                      _AnimatedTaskCount(
                        count: shownCount,
                        reduced: reduced,
                        duration: _countSwitchDuration,
                        shiftOffset: _countShiftOffset,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _visibilityController,
        child: button,
        builder: (context, child) {
          if (!_visible && _visibilityController.isDismissed) {
            return const SizedBox.shrink();
          }
          return IgnorePointer(
            ignoring: !_visible,
            child: ExcludeSemantics(
              excluding: !_visible,
              child: ClipRect(
                child: Align(
                  alignment: AlignmentDirectional.centerEnd,
                  widthFactor: _sizeAnimation.value.clamp(0.0, 1.0),
                  child: FadeTransition(opacity: _fadeAnimation, child: child),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// 等宽数字计数切换：200ms 淡入 + 4dp 向上轻移，避免位数内抖宽。
class _AnimatedTaskCount extends StatelessWidget {
  const _AnimatedTaskCount({
    required this.count,
    required this.reduced,
    required this.duration,
    required this.shiftOffset,
  });

  final int count;
  final bool reduced;
  final Duration duration;
  final double shiftOffset;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final style = QiaoyueTypography.mono(
      fontSize: 13,
      height: 18,
      fontWeight: FontWeight.w600,
      color: qy.ink,
    );
    final child = Text('$count', key: ValueKey<int>(count), style: style);
    if (reduced) {
      return KeyedSubtree(
        key: const ValueKey('chat-background-tasks-count'),
        child: child,
      );
    }
    return ClipRect(
      key: const ValueKey('chat-background-tasks-count'),
      child: AnimatedSwitcher(
        duration: duration,
        reverseDuration: duration,
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        layoutBuilder: (currentChild, previousChildren) => Stack(
          alignment: Alignment.center,
          children: [...previousChildren, ?currentChild],
        ),
        transitionBuilder: (widget, animation) {
          final isIncoming = widget.key == ValueKey<int>(count);
          return AnimatedBuilder(
            animation: animation,
            child: widget,
            builder: (context, inner) {
              final t = animation.value;
              final dy = isIncoming
                  ? (1 - t) * shiftOffset
                  : -(1 - t) * shiftOffset;
              return Opacity(
                opacity: t.clamp(0.0, 1.0),
                child: Transform.translate(offset: Offset(0, dy), child: inner),
              );
            },
          );
        },
        child: child,
      ),
    );
  }
}
