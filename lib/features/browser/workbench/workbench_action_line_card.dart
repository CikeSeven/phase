import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import 'workbench_models.dart';
import '../../../core/widgets/icons/icons.dart';

/// 悬浮在网页底部的可收起「操作线卡」（严格对齐设计稿 02 / 03 / 07）。
///
/// 覆盖两种状态：
/// - 相月正在操作：呼吸茜点 + Serif 标题 + `第 N 步 · M:SS` + 2 步丝线迷你时间线 + 「停止」「接管操作」；
/// - 等待操作 · 已暂停：手势图标 + 茜色标题 + 计时 + 提示说明 + 「继续，让相月接管」。
/// 收起与展开遵守 `docs/rules/motion.md`：起手即动、末尾缓停，反向曲线使用静态翻转令牌。
class WorkbenchActionLineCard extends StatefulWidget {
  const WorkbenchActionLineCard({
    required this.isAwaitingUser,
    required this.collapsed,
    required this.stepCount,
    required this.steps,
    required this.onToggleCollapsed,
    required this.onStop,
    required this.onTakeOver,
    required this.onResume,
    this.sessionStartedAt,
    this.pausedAt,
    this.awaitingPrompt,
    super.key,
  });

  final bool isAwaitingUser;
  final bool collapsed;
  final int stepCount;
  final List<WorkbenchActionStep> steps;
  final DateTime? sessionStartedAt;
  final DateTime? pausedAt;
  final String? awaitingPrompt;
  final VoidCallback onToggleCollapsed;
  final VoidCallback onStop;
  final VoidCallback onTakeOver;
  final VoidCallback onResume;

  @override
  State<WorkbenchActionLineCard> createState() =>
      _WorkbenchActionLineCardState();
}

class _WorkbenchActionLineCardState extends State<WorkbenchActionLineCard>
    with TickerProviderStateMixin {
  late final AnimationController _expandController = AnimationController(
    vsync: this,
    value: widget.collapsed ? 0.0 : 1.0,
    duration: AppMotion.expansionOpen,
    reverseDuration: AppMotion.expansionClose,
  );
  late final Animation<double> _sizeFactor = CurvedAnimation(
    parent: _expandController,
    curve: AppMotion.criticalCurve,
    reverseCurve: AppMotion.criticalReverseCurve,
  );
  late final Animation<double> _bodyOpacity = CurvedAnimation(
    parent: _expandController,
    curve: const Interval(0.15, 1.0, curve: Curves.easeOut),
    reverseCurve: const Interval(0.35, 1.0, curve: Curves.easeIn),
  );
  late final Animation<double> _chevronTurns = CurvedAnimation(
    parent: _expandController,
    curve: AppMotion.chevronCurve,
    reverseCurve: AppMotion.criticalReverseCurve,
  ).drive(Tween<double>(begin: 0.5, end: 0.0));

  late final AnimationController _breathe = AnimationController(
    vsync: this,
    duration: AppMotion.haloBreathe,
  );

  Timer? _clockTimer;
  DateTime _now = DateTime.now();

  @override
  void initState() {
    super.initState();
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
  }

  void _syncBreathe() {
    final shouldAnimate =
        !widget.isAwaitingUser &&
        !AppMotion.reduce(context) &&
        TickerMode.valuesOf(context).enabled;
    if (shouldAnimate) {
      if (!_breathe.isAnimating) _breathe.repeat(reverse: true);
    } else {
      _breathe.stop();
      _breathe.value = 0.5;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = AppMotion.reduce(context);
    _expandController.duration = reduced
        ? Duration.zero
        : AppMotion.expansionOpen;
    _expandController.reverseDuration = reduced
        ? Duration.zero
        : AppMotion.expansionClose;
    _syncBreathe();
  }

  @override
  void didUpdateWidget(covariant WorkbenchActionLineCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isAwaitingUser != widget.isAwaitingUser) {
      _syncBreathe();
    }
    if (oldWidget.collapsed != widget.collapsed) {
      if (AppMotion.reduce(context)) {
        _expandController.value = widget.collapsed ? 0.0 : 1.0;
      } else if (widget.collapsed) {
        _expandController.reverse();
      } else {
        _expandController.forward();
      }
    }
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    _expandController.dispose();
    _breathe.dispose();
    super.dispose();
  }

  String _formatClock(DateTime? since) {
    if (since == null) return '0:00';
    final seconds = _now.difference(since).inSeconds.clamp(0, 35999);
    final mins = seconds ~/ 60;
    final secs = (seconds % 60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  String _formatStepDuration(WorkbenchActionStep step) {
    final ms =
        step.durationMs ??
        _now.difference(step.startedAt).inMilliseconds.clamp(0, 3600000);
    if (ms < 60000) {
      return '${(ms / 1000).toStringAsFixed(1)} 秒';
    }
    final mins = ms ~/ 60000;
    final secs = (ms % 60000) ~/ 1000;
    return '$mins 分 $secs 秒';
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final awaiting = widget.isAwaitingUser;

    return RepaintBoundary(
      child: Semantics(
        liveRegion: true,
        child: Container(
          key: const ValueKey('workbench-action-line-card'),
          decoration: BoxDecoration(
            color: qy.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: qy.line),
            boxShadow: [
              BoxShadow(
                color: qy.shadow,
                blurRadius: 24,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          padding: EdgeInsets.fromLTRB(14, awaiting ? 12 : 10, 14, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              awaiting ? _buildAwaitingHeader(qy) : _buildActingHeader(qy),
              ClipRect(
                child: SizeTransition(
                  sizeFactor: _sizeFactor,
                  alignment: Alignment.topCenter,
                  child: FadeTransition(
                    opacity: _bodyOpacity,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: awaiting
                          ? _buildAwaitingBody(qy)
                          : _buildActingBody(qy),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCollapseButton(QiaoyueColors qy) => Semantics(
    button: true,
    label: widget.collapsed ? '展开线卡' : '收起线卡',
    child: Tooltip(
      message: widget.collapsed ? '展开线卡' : '收起线卡',
      child: GestureDetector(
        key: const ValueKey('workbench-line-card-toggle'),
        behavior: HitTestBehavior.opaque,
        onTap: widget.onToggleCollapsed,
        child: SizedBox(
          width: 28,
          height: 28,
          child: Center(
            child: RotationTransition(
              turns: _chevronTurns,
              child: QiaoyueIcon(
                QiaoyueIcons.chevronDown,
                size: 16,
                color: qy.ink2,
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _buildActingHeader(QiaoyueColors qy) {
    final stepCount = widget.stepCount > 0 ? widget.stepCount : 1;
    final elapsed = _formatClock(widget.sessionStartedAt);
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 30),
      child: Row(
        children: [
          const SizedBox(width: 2),
          AnimatedBuilder(
            animation: _breathe,
            builder: (context, _) {
              final spread = 3.0 + _breathe.value * 2.0;
              return Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: qy.accent,
                  boxShadow: [BoxShadow(color: qy.halo, spreadRadius: spread)],
                ),
              );
            },
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '相月正在操作',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: QiaoyueTypography.serif(
                fontSize: 15,
                height: 22,
                fontWeight: FontWeight.w600,
                color: qy.ink,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              '第 $stepCount 步 · $elapsed',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: QiaoyueTypography.mono(
                fontSize: 12,
                height: 18,
                color: qy.ink2,
              ),
            ),
          ),
          const SizedBox(width: 4),
          _buildCollapseButton(qy),
        ],
      ),
    );
  }

  Widget _buildActingBody(QiaoyueColors qy) {
    final recent = widget.steps.length <= 2
        ? widget.steps
        : widget.steps.sublist(widget.steps.length - 2);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (recent.isNotEmpty) ...[
          const SizedBox(height: 4),
          Stack(
            children: [
              if (recent.length >= 2)
                Positioned(
                  left: 6,
                  top: 14,
                  width: 2,
                  height: 28,
                  child: ColoredBox(color: qy.accent),
                ),
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < recent.length; i++)
                    _ActionStepRow(
                      step: recent[i],
                      isLatest: i == recent.length - 1,
                      durationLabel: _formatStepDuration(recent[i]),
                      qy: qy,
                    ),
                ],
              ),
            ],
          ),
        ],
        const SizedBox(height: 10),
        Row(
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 76, minHeight: 40),
              child: OutlinedButton(
                key: const ValueKey('workbench-action-stop'),
                onPressed: widget.onStop,
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  foregroundColor: qy.ink,
                  side: BorderSide(color: qy.outline),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  textStyle: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                child: const Text(
                  '停止',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 40),
                child: FilledButton.icon(
                  key: const ValueKey('workbench-action-takeover'),
                  onPressed: widget.onTakeOver,
                  style: FilledButton.styleFrom(
                    backgroundColor: qy.inkBtn,
                    foregroundColor: qy.onInkBtn,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    textStyle: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  // 请求接管时按钮出现即泛一圈涟漪，提示需要用户上手。
                  icon: const QiaoyueAnimatedIcon.trigger(
                    QiaoyueMotions.ripple,
                    trigger: null,
                    icon: QiaoyueIcons.takeOver,
                    playOnMount: true,
                    size: 16,
                  ),
                  label: const Text(
                    '接管操作',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildAwaitingHeader(QiaoyueColors qy) {
    final elapsed = _formatClock(widget.pausedAt ?? widget.sessionStartedAt);
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 24),
      child: Row(
        children: [
          QiaoyueIcon(QiaoyueIcons.waitForUser, size: 15, color: qy.accent),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              '等待操作 · 已暂停',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: qy.accent,
              ),
            ),
          ),
          const SizedBox(width: 6),
          Text(
            elapsed,
            style: QiaoyueTypography.mono(
              fontSize: 12,
              height: 18,
              color: qy.ink2,
            ),
          ),
          const SizedBox(width: 4),
          _buildCollapseButton(qy),
        ],
      ),
    );
  }

  Widget _buildAwaitingBody(QiaoyueColors qy) {
    final prompt = (widget.awaitingPrompt ?? '').trim().isNotEmpty
        ? widget.awaitingPrompt!.trim()
        : '完成操作后点「继续，让相月接管」，相月会接着当前网页继续处理。';
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 6),
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 76),
          child: SingleChildScrollView(
            child: Text(
              prompt,
              style: TextStyle(fontSize: 13, height: 19 / 13, color: qy.ink3),
            ),
          ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 40,
          child: FilledButton.icon(
            key: const ValueKey('workbench-action-resume'),
            onPressed: widget.onResume,
            style: FilledButton.styleFrom(
              backgroundColor: qy.inkBtn,
              foregroundColor: qy.onInkBtn,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              textStyle: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
            icon: const QiaoyueIcon(QiaoyueIcons.resume, size: 15),
            label: const Text('继续，让相月接管'),
          ),
        ),
      ],
    );
  }
}

class _ActionStepRow extends StatelessWidget {
  const _ActionStepRow({
    required this.step,
    required this.isLatest,
    required this.durationLabel,
    required this.qy,
  });

  final WorkbenchActionStep step;
  final bool isLatest;
  final String durationLabel;
  final QiaoyueColors qy;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 28),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          children: [
            SizedBox(
              width: 14,
              child: Center(
                child: Transform.rotate(
                  angle: 0.7853981633974483, // 45°
                  child: Container(
                    width: isLatest ? 10 : 7,
                    height: isLatest ? 10 : 7,
                    decoration: BoxDecoration(
                      color: isLatest ? qy.accent : qy.thread,
                      borderRadius: BorderRadius.circular(isLatest ? 3 : 2),
                      boxShadow: isLatest
                          ? [BoxShadow(color: qy.halo, spreadRadius: 3)]
                          : null,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                step.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: isLatest ? FontWeight.w500 : FontWeight.w400,
                  color: isLatest ? qy.ink : qy.ink3,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              durationLabel,
              style: QiaoyueTypography.mono(
                fontSize: 12,
                height: 18,
                fontWeight: isLatest ? FontWeight.w600 : FontWeight.w400,
                color: isLatest ? qy.accent : qy.ink2,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
