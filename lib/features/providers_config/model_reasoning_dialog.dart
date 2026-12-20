import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_choice_chip.dart';
import '../../core/widgets/app_dialog.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/datasources/local/model_catalog_cache.dart';
import '../../data/models/model_catalog.dart';
import '../../data/models/profile_model.dart';
import '../../data/models/reasoning_effort.dart';

/// 推理等级范围编辑结果；`reasoningEfforts == null` 表示恢复模型默认范围。
typedef ModelReasoningOverride = ({List<ReasoningEffort>? reasoningEfforts});

/// 共享的推理等级多选区块：供「添加模型」与「推理等级范围」弹窗复用。
class ReasoningEffortsSelector extends StatelessWidget {
  const ReasoningEffortsSelector({
    required this.selected,
    required this.canReset,
    required this.onToggle,
    required this.onReset,
    super.key,
    this.label = '推理等级范围',
    this.error,
    this.optionKeyPrefix = 'reasoning-effort-option',
    this.resetKey = const ValueKey('reset-reasoning-efforts'),
  });

  final Set<ReasoningEffort> selected;
  final bool canReset;
  final ValueChanged<ReasoningEffort> onToggle;
  final VoidCallback onReset;
  final String? label;
  final String? error;
  final String optionKeyPrefix;
  final Key resetKey;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final showHeader = label != null || canReset;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (showHeader)
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: label != null
                    ? QiaoyueFieldLabel(label!)
                    : const SizedBox.shrink(),
              ),
              if (canReset)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: InkWell(
                    key: resetKey,
                    onTap: onReset,
                    borderRadius: BorderRadius.circular(6),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 2,
                      ),
                      child: Text(
                        '恢复默认',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: qy.accent,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        Wrap(
          spacing: AppSpacing.s,
          runSpacing: AppSpacing.xs,
          children: [
            for (final effort in ReasoningEffort.values)
              AppChoiceChip(
                key: ValueKey('$optionKeyPrefix-${effort.name}'),
                label: effort.label,
                selected: selected.contains(effort),
                onSelected: (_) => onToggle(effort),
              ),
          ],
        ),
        if (error case final message?) ...[
          const SizedBox(height: AppSpacing.s),
          Semantics(liveRegion: true, child: QiaoyueFieldError(message)),
        ],
      ],
    );
  }
}

/// 编辑单个模型可选的推理等级范围；至少保留 1 档，恢复为目录默认时存为 null。
class ModelReasoningDialog extends ConsumerStatefulWidget {
  const ModelReasoningDialog({
    required this.presetId,
    required this.model,
    super.key,
  });

  final String presetId;
  final ProfileModel model;

  @override
  ConsumerState<ModelReasoningDialog> createState() =>
      _ModelReasoningDialogState();
}

class _ModelReasoningDialogState extends ConsumerState<ModelReasoningDialog> {
  Set<ReasoningEffort>? _draft;
  String? _error;

  List<ReasoningEffort> _defaultsFor(ModelCatalog? catalog) =>
      catalog?.lookupReasoningEfforts(widget.presetId, widget.model.id) ??
      ReasoningEffort.values;

  Set<ReasoningEffort> _currentSelection(List<ReasoningEffort> defaults) =>
      _draft ??
      widget.model.effectiveReasoningEfforts(catalogEfforts: defaults).toSet();

  void _toggle(ReasoningEffort effort, List<ReasoningEffort> defaults) {
    final current = _currentSelection(defaults);
    setState(() {
      if (current.contains(effort)) {
        if (current.length <= 1) {
          _error = '至少保留一个推理等级';
          return;
        }
        _draft = {...current}..remove(effort);
      } else {
        _draft = {...current, effort};
      }
      _error = null;
    });
  }

  void _reset(List<ReasoningEffort> defaults) {
    setState(() {
      _draft = defaults.toSet();
      _error = null;
    });
  }

  void _save() {
    final defaults = _defaultsFor(ref.read(modelCatalogProvider).value);
    final normalized = normalizeReasoningEfforts(_currentSelection(defaults));
    if (normalized.isEmpty) {
      setState(() => _error = '至少保留一个推理等级');
      return;
    }
    final override = sameReasoningEfforts(normalized, defaults)
        ? null
        : normalized;
    Navigator.of(context)
        .pop<ModelReasoningOverride>((reasoningEfforts: override));
  }

  @override
  Widget build(BuildContext context) {
    final defaults = _defaultsFor(ref.watch(modelCatalogProvider).value);
    final selected = _currentSelection(defaults);
    final isDifferentFromDefault = !sameReasoningEfforts(
      normalizeReasoningEfforts(selected),
      defaults,
    );
    return AppDialog(
      title: '推理等级范围',
      description: widget.model.id,
      icon: QiaoyueIcons.reasoning,
      content: ReasoningEffortsSelector(
        label: null,
        selected: selected,
        canReset: isDifferentFromDefault,
        onToggle: (effort) => _toggle(effort, defaults),
        onReset: () => _reset(defaults),
        error: _error,
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('confirm-reasoning-efforts'),
          onPressed: _save,
          child: const Text('保存'),
        ),
      ],
    );
  }
}
