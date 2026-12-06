import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/error/failure.dart';
import '../../../../core/theme/app_control_style.dart';
import '../../../../core/theme/app_radius.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/qiaoyue_colors.dart';
import '../../../../core/widgets/app_dialog.dart';
import '../../../../core/widgets/app_loading_indicator.dart';
import '../../../../core/widgets/qiaoyue_primitives.dart';
import '../../../../data/models/agent_plan.dart';
import '../../../../data/repositories/plan_repository.dart';
import '../chat_controller.dart';

/// 巧月执行计划卡（Tools-Other submit_plan）：描边圆角 12 卡 + Serif 15 标题 + 丝线清单标记。
class PlanCard extends ConsumerStatefulWidget {
  const PlanCard({required this.plan, this.grouped = false, super.key});

  final AgentPlan plan;
  final bool grouped;

  @override
  ConsumerState<PlanCard> createState() => _PlanCardState();
}

class _PlanCardState extends ConsumerState<PlanCard> {
  bool _busy = false;
  String? _error;

  Future<void> _perform(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (e) {
      if (mounted) {
        setState(() => _error = e is Failure ? e.userMessage : '计划操作失败，请重试');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final p = widget.plan;
    final generating = ref.watch(
      chatControllerProvider.select(
        (s) => s.isGenerating || s.savingPermissionMode,
      ),
    );
    final disabled = generating || _busy;
    final (statusLabel, statusTone) = switch (p.status) {
      PlanStatus.draft => ('待批准', QiaoyuePillTone.progress),
      PlanStatus.approved => ('已批准', QiaoyuePillTone.ready),
      PlanStatus.cancelled => ('已取消', QiaoyuePillTone.neutral),
    };

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.controlAll,
        border: Border.all(color: qy.line),
      ),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      p.title,
                      style: QiaoyueTypography.serif(
                        fontSize: 15,
                        height: 22,
                        fontWeight: FontWeight.w600,
                        color: qy.ink,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '修订 ${p.revision} · 共 ${p.steps.length} 步',
                      style: TextStyle(
                        fontSize: 12,
                        height: 18 / 12,
                        color: qy.ink2,
                        fontFeatures: QiaoyueTypography.tabularFeatures,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              QiaoyueStatusPill(label: statusLabel, tone: statusTone),
            ],
          ),
          const SizedBox(height: 10),
          const QiaoyueDashedDivider(),
          const SizedBox(height: 10),
          for (final (i, step) in p.steps.indexed)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: _PlanStepMarker(status: p.status, isFirst: i == 0),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: SelectableText(
                      '${i + 1}. $step',
                      style: TextStyle(
                        fontSize: 13.5,
                        height: 20 / 13.5,
                        color: p.status == PlanStatus.cancelled
                            ? qy.ink2
                            : qy.ink,
                        decoration: p.status == PlanStatus.cancelled
                            ? TextDecoration.lineThrough
                            : null,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          Text(
            '批准当前修订后恢复规划前的权限档位，按该模式执行。',
            style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink2),
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, style: TextStyle(fontSize: 12, color: qy.err)),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: AppSpacing.s,
            runSpacing: AppSpacing.s,
            children: [
              if (p.status == PlanStatus.draft)
                FilledButton(
                  style: AppControlStyle.inkPrimary(context, compact: true),
                  onPressed: disabled
                      ? null
                      : () => _perform(
                          () => ref
                              .read(chatControllerProvider.notifier)
                              .approvePlan(p),
                        ),
                  child: const Text('批准并执行'),
                ),
              OutlinedButton.icon(
                style: AppControlStyle.secondaryOutlined(
                  context,
                  compact: true,
                ),
                onPressed: disabled
                    ? null
                    : () => showAppDialog<void>(
                        context: context,
                        builder: (_) => _PlanEditor(plan: p),
                      ),
                icon: const Icon(LucideIcons.pencil, size: 15),
                label: Text(p.status == PlanStatus.draft ? '编辑' : '创建新修订'),
              ),
              if (p.status == PlanStatus.draft)
                OutlinedButton(
                  style: AppControlStyle.secondaryOutlined(
                    context,
                    compact: true,
                  ),
                  onPressed: disabled
                      ? null
                      : () => _perform(() async {
                          await (await ref.read(planRepositoryProvider.future))
                              .cancel(p.id, p.revision);
                        }),
                  child: const Text('取消计划'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PlanStepMarker extends StatelessWidget {
  const _PlanStepMarker({required this.status, required this.isFirst});

  final PlanStatus status;
  final bool isFirst;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    if (status == PlanStatus.approved) {
      return Container(
        width: 14,
        height: 14,
        decoration: BoxDecoration(color: qy.thread, shape: BoxShape.circle),
        alignment: Alignment.center,
        child: Icon(LucideIcons.check, size: 9, color: qy.surface),
      );
    }
    if (status == PlanStatus.draft && isFirst) {
      return SizedBox(
        width: 14,
        height: 14,
        child: Center(
          child: Transform.rotate(
            angle: math.pi / 4,
            child: Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: qy.accent,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        ),
      );
    }
    return Container(
      width: 14,
      height: 14,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: qy.outline, width: 1.5),
      ),
    );
  }
}

class _PlanEditor extends ConsumerStatefulWidget {
  const _PlanEditor({required this.plan});

  final AgentPlan plan;

  @override
  ConsumerState<_PlanEditor> createState() => _PlanEditorState();
}

class _PlanEditorState extends ConsumerState<_PlanEditor> {
  late final _title = TextEditingController(text: widget.plan.title);
  late final _steps = widget.plan.steps
      .map((s) => TextEditingController(text: s))
      .toList();
  final _retired = <TextEditingController>[];
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    for (final c in [..._steps, ..._retired]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await (await ref.read(planRepositoryProvider.future)).edit(
        widget.plan.id,
        widget.plan.revision,
        _title.text,
        _steps.map((s) => s.text).toList(),
      );
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = e is Failure ? e.userMessage : '保存计划失败';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return PopScope(
      canPop: !_saving,
      child: AppDialog(
        title: '编辑计划',
        description: '保存后生成新修订，需要重新批准。',
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const QiaoyueFieldLabel('标题'),
            TextField(
              controller: _title,
              enabled: !_saving,
              maxLength: 200,
              decoration: const InputDecoration(counterText: ''),
            ),
            for (final (i, step) in _steps.indexed)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    QiaoyueFieldLabel('步骤 ${i + 1}'),
                    TextField(
                      controller: step,
                      enabled: !_saving,
                      minLines: 2,
                      maxLines: 6,
                      maxLength: 2000,
                      decoration: InputDecoration(
                        counterText: '',
                        suffixIcon: IconButton(
                          tooltip: '移除步骤',
                          onPressed: _saving
                              ? null
                              : () => setState(() {
                                  _retired.add(_steps.removeAt(i));
                                }),
                          icon: const Icon(LucideIcons.circleMinus, size: 18),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _saving || _steps.length >= 30
                    ? null
                    : () => setState(() => _steps.add(TextEditingController())),
                icon: const Icon(LucideIcons.plus, size: 16),
                label: const Text('添加步骤'),
              ),
            ),
            if (_error != null) QiaoyueFieldError(_error!),
          ],
        ),
        actions: [
          OutlinedButton(
            style: AppControlStyle.secondaryOutlined(context),
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            style: AppControlStyle.inkPrimary(context),
            onPressed: _saving ? null : _save,
            child: _saving
                ? AppLoadingIndicator(size: 18, color: qy.onInkBtn)
                : const Text('保存新修订'),
          ),
        ],
      ),
    );
  }
}
