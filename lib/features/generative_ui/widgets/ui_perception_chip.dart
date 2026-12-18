import 'package:flutter/material.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/icons/icons.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../models/ui_state_record.dart';

/// 输入栏上方的单枚界面状态感知芯片（严格对齐设计稿规范 08 与场景 ⑫）。
///
/// - 始终只呈现 1 枚芯片（28dp 高、圆角 8、`qy.user` 底、14dp `widget` 图标、`×` 关闭按钮）
/// - 入场 420ms 回弹弹簧上浮 8dp + 120ms 淡入；退场 240ms 起手即动翻转临界阻尼（绝不倒放弹簧）
/// - 点按展开多界面检视底板；点 `×` 清空并弹墨底 SnackBar 附「撤销」
class UiPerceptionChip extends StatefulWidget {
  const UiPerceptionChip({
    required this.blocks,
    required this.onToggleUi,
    required this.onToggleField,
    required this.onDropAll,
    required this.onUndoDropAll,
    super.key,
  });

  final List<UiPerceivedBlock> blocks;
  final void Function(String uiId, bool included) onToggleUi;
  final void Function(String uiId, String fieldName) onToggleField;
  final VoidCallback onDropAll;
  final VoidCallback onUndoDropAll;

  @override
  State<UiPerceptionChip> createState() => _UiPerceptionChipState();
}

class _UiPerceptionChipState extends State<UiPerceptionChip>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: AppMotion.uiChipEnter,
    reverseDuration: AppMotion.uiChipExit,
  );
  late final CurvedAnimation _slideCurve = CurvedAnimation(
    parent: _anim,
    curve: AppMotion.bounceCurve,
    reverseCurve: AppMotion.criticalFastReverseCurve,
  );
  late final CurvedAnimation _sizeCurve = CurvedAnimation(
    parent: _anim,
    curve: AppMotion.criticalCurve,
    reverseCurve: AppMotion.criticalFastReverseCurve,
  );
  late final CurvedAnimation _fadeCurve = CurvedAnimation(
    parent: _anim,
    curve: const Interval(0, 120 / 420, curve: Curves.easeOut),
    reverseCurve: const Interval(0.15, 1, curve: Curves.easeIn),
  );

  String _cachedLabel = '';

  List<UiPerceivedBlock> get _includedBlocks => [
    for (final b in widget.blocks)
      if (b.included && !b.submitted && b.activeFieldCount > 0) b,
  ];

  bool get _visible => _includedBlocks.isNotEmpty;

  String _computeLabel(List<UiPerceivedBlock> included) {
    if (included.isEmpty) return _cachedLabel;
    if (included.length == 1) {
      final only = included.first;
      return '${only.title} · ${only.activeFieldCount} 项';
    }
    final totalFields = included.fold<int>(
      0,
      (acc, b) => acc + b.activeFieldCount,
    );
    return '${included.length} 个界面 · $totalFields 项';
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncVisibility(initial: true);
  }

  @override
  void didUpdateWidget(covariant UiPerceptionChip oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncVisibility(initial: false);
  }

  void _syncVisibility({required bool initial}) {
    final included = _includedBlocks;
    if (included.isNotEmpty) {
      _cachedLabel = _computeLabel(included);
    }
    final reduced = AppMotion.reduce(context);
    if (_visible) {
      if (reduced || (initial && _anim.value == 0)) {
        if (reduced) {
          _anim.value = 1;
        } else {
          _anim.forward();
        }
      } else if (_anim.status != AnimationStatus.forward &&
          _anim.status != AnimationStatus.completed) {
        _anim.forward();
      }
    } else {
      if (reduced) {
        _anim.value = 0;
      } else if (_anim.value > 0 && _anim.status != AnimationStatus.reverse) {
        _anim.reverse();
      }
    }
  }

  @override
  void dispose() {
    _slideCurve.dispose();
    _sizeCurve.dispose();
    _fadeCurve.dispose();
    _anim.dispose();
    super.dispose();
  }

  void _handleDismiss() {
    widget.onDropAll();
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        buildAppSnackBar(
          content: const Text('本次不带界面状态'),
          action: SnackBarAction(label: '撤销', onPressed: widget.onUndoDropAll),
        ),
      );
  }

  void _openInspectorSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      sheetAnimationStyle: AppMotion.sheetStyle(context),
      builder: (_) => _UiPerceptionInspectorSheet(
        blocks: widget.blocks,
        onToggleUi: widget.onToggleUi,
        onToggleField: widget.onToggleField,
        onDropAll: () {
          Navigator.of(context).pop();
          _handleDismiss();
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return AnimatedBuilder(
      animation: _anim,
      builder: (context, child) {
        if (_anim.value == 0 && !_visible) return const SizedBox.shrink();
        final t = _slideCurve.value;
        final dy = 8.0 * (1 - t);
        return SizeTransition(
          sizeFactor: _sizeCurve,
          alignment: Alignment.bottomCenter,
          child: Opacity(
            opacity: _fadeCurve.value.clamp(0.0, 1.0),
            child: Transform.translate(
              offset: Offset(0, dy),
              child: Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Material(
                    color: qy.user,
                    borderRadius: BorderRadius.circular(8),
                    clipBehavior: Clip.antiAlias,
                    child: SizedBox(
                      height: 28,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          InkWell(
                            onTap: _openInspectorSheet,
                            child: Padding(
                              padding: const EdgeInsets.only(left: 9, right: 6),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  QiaoyueIcon(
                                    QiaoyueIcons.widget,
                                    size: 14,
                                    color: qy.ink2,
                                  ),
                                  const SizedBox(width: 6),
                                  ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      maxWidth: 220,
                                    ),
                                    child: Text(
                                      _cachedLabel,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12,
                                        height: 16 / 12,
                                        fontWeight: FontWeight.w500,
                                        color: qy.ink,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          InkWell(
                            onTap: _handleDismiss,
                            child: Tooltip(
                              message: '本次不带界面状态',
                              child: Semantics(
                                button: true,
                                label: '本次不带界面状态',
                                child: SizedBox(
                                  width: 26,
                                  height: 28,
                                  child: Center(
                                    child: QiaoyueIcon(
                                      QiaoyueIcons.close,
                                      size: 12,
                                      color: qy.ink2,
                                    ),
                                  ),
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
        );
      },
    );
  }
}

class _UiPerceptionInspectorSheet extends StatefulWidget {
  const _UiPerceptionInspectorSheet({
    required this.blocks,
    required this.onToggleUi,
    required this.onToggleField,
    required this.onDropAll,
  });

  final List<UiPerceivedBlock> blocks;
  final void Function(String uiId, bool included) onToggleUi;
  final void Function(String uiId, String fieldName) onToggleField;
  final VoidCallback onDropAll;

  @override
  State<_UiPerceptionInspectorSheet> createState() =>
      _UiPerceptionInspectorSheetState();
}

class _UiPerceptionInspectorSheetState
    extends State<_UiPerceptionInspectorSheet> {
  final Map<String, bool> _localInclude = {};
  final Set<String> _localExcludedFields = {};

  @override
  void initState() {
    super.initState();
    for (final b in widget.blocks) {
      _localInclude[b.uiId] = b.included;
      for (final f in b.fields) {
        if (f.excluded) _localExcludedFields.add('${b.uiId}.${f.name}');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return AppSheet(
      title: '随本次发送的界面状态',
      scrollableChild: false,
      fitContent: true,
      titleTrailing: TextButton(
        style: TextButton.styleFrom(
          foregroundColor: qy.ink2,
          visualDensity: VisualDensity.compact,
        ),
        onPressed: widget.onDropAll,
        child: const Text('全部不带'),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < widget.blocks.length; i++) ...[
            if (i > 0) const SizedBox(height: 10),
            _buildBlockCard(context, widget.blocks[i]),
          ],
          const SizedBox(height: 8),
        ],
      ),
    );
  }

  Widget _buildBlockCard(BuildContext context, UiPerceivedBlock block) {
    final qy = context.qy;
    final included = _localInclude[block.uiId] ?? block.included;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: qy.bg,
        borderRadius: AppRadius.controlAll,
        border: Border.all(color: qy.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              if (!block.submitted)
                GestureDetector(
                  onTap: () {
                    final next = !included;
                    setState(() => _localInclude[block.uiId] = next);
                    widget.onToggleUi(block.uiId, next);
                  },
                  child: Container(
                    width: 18,
                    height: 18,
                    margin: const EdgeInsets.only(right: 8),
                    decoration: BoxDecoration(
                      color: included ? qy.ink : qy.surface,
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(
                        color: included ? qy.ink : qy.outline,
                        width: 1.5,
                      ),
                    ),
                    alignment: Alignment.center,
                    child: included
                        ? QiaoyueIcon(
                            QiaoyueIcons.confirm,
                            size: 12,
                            color: qy.onInkBtn,
                          )
                        : null,
                  ),
                ),
              Expanded(
                child: Text(
                  block.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    height: 19 / 14,
                    fontWeight: FontWeight.w600,
                    color: qy.ink,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: qy.tag,
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Text(
                  block.submitted ? '已提交' : perceptionReasonLabel(block.reason),
                  style: TextStyle(
                    fontSize: 11,
                    height: 14 / 11,
                    color: qy.ink2,
                  ),
                ),
              ),
            ],
          ),
          if (!block.submitted && block.fields.isNotEmpty) ...[
            const SizedBox(height: 8),
            const QiaoyueDashedDivider(),
            const SizedBox(height: 8),
            for (final f in block.fields) _buildFieldRow(qy, block.uiId, f),
          ],
          if (block.staleLabel != null) ...[
            const SizedBox(height: 6),
            Text(
              block.staleLabel!,
              style: QiaoyueTypography.mono(
                fontSize: 11,
                height: 16,
                color: qy.err,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildFieldRow(QiaoyueColors qy, String uiId, UiPerceivedField field) {
    final key = '$uiId.${field.name}';
    final excluded = _localExcludedFields.contains(key);
    final valueText = field.changed && field.initialText != null
        ? '${field.initialText} → ${field.currentText}'
        : field.currentText;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(
            child: Opacity(
              opacity: excluded ? 0.42 : 1,
              child: Row(
                children: [
                  Text(
                    field.label,
                    style: TextStyle(
                      fontSize: 12,
                      height: 17 / 12,
                      color: qy.ink2,
                    ),
                  ),
                  if (field.derived) ...[
                    const SizedBox(width: 4),
                    Text(
                      '派生',
                      style: TextStyle(
                        fontSize: 10,
                        height: 14 / 10,
                        color: qy.ink2,
                      ),
                    ),
                  ],
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      valueText,
                      textAlign: TextAlign.end,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: QiaoyueTypography.mono(
                        fontSize: 12,
                        height: 17,
                        color: qy.ink,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (!field.derived) ...[
            const SizedBox(width: 6),
            GestureDetector(
              onTap: () {
                setState(() {
                  if (!_localExcludedFields.remove(key)) {
                    _localExcludedFields.add(key);
                  }
                });
                widget.onToggleField(uiId, field.name);
              },
              child: QiaoyueIcon(
                excluded ? QiaoyueIcons.add : QiaoyueIcons.close,
                size: 13,
                color: qy.ink2,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
