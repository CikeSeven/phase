import 'package:flutter/material.dart';

import '../../core/theme/app_control_style.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_option_sheet.dart';
import '../../core/widgets/app_sheet.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/behavior_template_config.dart';
import '../chat/context/builtin_behavior_templates.dart';

/// 单个行为模板槽位的预览、复制编辑与恢复默认底板。
///
/// 职责边界：
/// - 展示当前内置模板只读原文，允许复制为自定义版本并切换继承 / 补充 / 替换；
/// - 恢复默认仅重置所选槽位，不改动助手人格、记忆或权限；
/// - 严禁把真实记忆或凭据写入可编辑模板。
Future<BehaviorTemplateSlot?> showBehaviorTemplateEditorSheet(
  BuildContext context, {
  required BehaviorTemplateSlotKind kind,
  required BehaviorTemplateSlot initialSlot,
}) {
  return showAppOptionSheet<BehaviorTemplateSlot>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (_) =>
        _BehaviorTemplateEditorSheet(kind: kind, initialSlot: initialSlot),
  );
}

class _BehaviorTemplateEditorSheet extends StatefulWidget {
  const _BehaviorTemplateEditorSheet({
    required this.kind,
    required this.initialSlot,
  });

  final BehaviorTemplateSlotKind kind;
  final BehaviorTemplateSlot initialSlot;

  @override
  State<_BehaviorTemplateEditorSheet> createState() =>
      _BehaviorTemplateEditorSheetState();
}

class _BehaviorTemplateEditorSheetState
    extends State<_BehaviorTemplateEditorSheet> {
  late BehaviorTemplateMode _mode = widget.initialSlot.mode;
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialSlot.customText,
  );
  late String? _baseVersion = widget.initialSlot.baseBuiltinVersion;

  String get _builtinText => BuiltinBehaviorTemplates.textForSlot(widget.kind);

  bool get _hasBuiltinUpdate =>
      _mode != BehaviorTemplateMode.inherit &&
      _baseVersion != null &&
      _baseVersion != BuiltinBehaviorTemplates.currentVersion;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _copyBuiltinToCustom() {
    setState(() {
      if (_mode == BehaviorTemplateMode.inherit) {
        _mode = BehaviorTemplateMode.replace;
      }
      _controller.text = _builtinText;
      _baseVersion = BuiltinBehaviorTemplates.currentVersion;
    });
  }

  void _resetSlot() {
    Navigator.of(context).pop(BehaviorTemplateSlot.inherited);
  }

  void _submit() {
    if (_mode == BehaviorTemplateMode.inherit) {
      Navigator.of(context).pop(BehaviorTemplateSlot.inherited);
      return;
    }
    final text = _controller.text.trim();
    if (text.isEmpty) {
      Navigator.of(context).pop(BehaviorTemplateSlot.inherited);
      return;
    }
    Navigator.of(context).pop(
      BehaviorTemplateSlot(
        mode: _mode,
        customText: text,
        baseBuiltinVersion:
            _baseVersion ?? BuiltinBehaviorTemplates.currentVersion,
        updatedAt: DateTime.now(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return AppSheet(
      title: widget.kind.label,
      subtitle: '替换范围仅限本段行为文案，宿主权限、审批与数据隔离仍由代码强制执行',
      footer: Row(
        children: [
          if (widget.initialSlot.isCustomized ||
              _mode != BehaviorTemplateMode.inherit)
            OutlinedButton(
              key: const ValueKey('behavior-template-reset'),
              style: AppControlStyle.secondaryOutlined(context, compact: true),
              onPressed: _resetSlot,
              child: const Text('恢复默认'),
            ),
          const Spacer(),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          const SizedBox(width: 8),
          FilledButton(
            key: const ValueKey('behavior-template-save'),
            style: AppControlStyle.inkPrimary(context, compact: true),
            onPressed: _submit,
            child: const Text('应用'),
          ),
        ],
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_hasBuiltinUpdate) ...[
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: qy.code,
                  borderRadius: AppRadius.innerAll,
                  border: Border.all(color: qy.line),
                ),
                child: Text(
                  '内置模板已升级至 ${BuiltinBehaviorTemplates.currentVersion}（当前自定义基于 $_baseVersion），你的修改已保留。',
                  style: TextStyle(fontSize: 12, color: qy.ink3),
                ),
              ),
              const SizedBox(height: 12),
            ],
            QiaoyueSegmentedControl<BehaviorTemplateMode>(
              key: const ValueKey('behavior-template-mode-segment'),
              value: _mode,
              options: const [
                (value: BehaviorTemplateMode.inherit, label: '继承默认'),
                (value: BehaviorTemplateMode.append, label: '补充规则'),
                (value: BehaviorTemplateMode.replace, label: '完全替换'),
              ],
              onChanged: (next) => setState(() {
                _mode = next;
                if (next != BehaviorTemplateMode.inherit) {
                  _baseVersion ??= BuiltinBehaviorTemplates.currentVersion;
                }
              }),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Text(
                  '内置原文（${BuiltinBehaviorTemplates.currentVersion} · 只读）',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: qy.ink2,
                  ),
                ),
                const Spacer(),
                TextButton.icon(
                  key: const ValueKey('behavior-template-copy-builtin'),
                  onPressed: _copyBuiltinToCustom,
                  icon: QiaoyueIcon(
                    QiaoyueIcons.copy,
                    size: 14,
                    color: qy.accent,
                  ),
                  label: Text(
                    '复制为自定义',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: qy.accent,
                    ),
                  ),
                ),
              ],
            ),
            Container(
              constraints: const BoxConstraints(maxHeight: 168),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: qy.code,
                borderRadius: AppRadius.innerAll,
                border: Border.all(color: qy.line),
              ),
              child: SingleChildScrollView(
                child: SelectableText(
                  _builtinText,
                  style: TextStyle(fontSize: 12.5, height: 1.5, color: qy.ink3),
                ),
              ),
            ),
            if (_mode != BehaviorTemplateMode.inherit) ...[
              const SizedBox(height: 14),
              Text(
                _mode == BehaviorTemplateMode.append
                    ? '补充规则（拼接在内置模板之后）'
                    : '自定义替换文案（仅替换本段行为模板）',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: qy.ink,
                ),
              ),
              const SizedBox(height: 6),
              TextField(
                key: const ValueKey('behavior-template-input'),
                controller: _controller,
                minLines: 4,
                maxLines: 8,
                decoration: InputDecoration(
                  hintText: _mode == BehaviorTemplateMode.append
                      ? '输入附加的行为要求，不复制真实记忆或凭据…'
                      : '输入替换后的行为模板文案…',
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
