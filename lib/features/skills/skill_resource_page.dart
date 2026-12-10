import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_bottom_bar.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/app_scaffold.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/skill_installation.dart';
import '../../../data/repositories/skill_repository.dart';
import 'skill_controller.dart';
import '../../core/widgets/icons/icons.dart';

/// Skill 资源文件查看与在线编辑页：直接读写 `/skills/<slug>/<path>`。
class SkillResourcePage extends ConsumerStatefulWidget {
  const SkillResourcePage({
    super.key,
    required this.id,
    required this.path,
    this.initialEdit = false,
  });

  final String id;
  final String path;
  final bool initialEdit;

  @override
  ConsumerState<SkillResourcePage> createState() => _SkillResourcePageState();
}

class _SkillResourcePageState extends ConsumerState<SkillResourcePage> {
  final _editor = TextEditingController();
  SkillInstallation? _entry;
  String _content = '';
  bool _editable = false;
  bool _editing = false;
  bool _loading = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load(enterEdit: widget.initialEdit);
  }

  @override
  void dispose() {
    _editor.dispose();
    super.dispose();
  }

  Future<void> _load({bool enterEdit = false}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final repository = await ref.read(skillRepositoryProvider.future);
      final loaded = await repository.readResourceText(widget.id, widget.path);
      if (!mounted) return;
      _editor.text = loaded.content;
      setState(() {
        _entry = loaded.entry;
        _content = loaded.content;
        _editable = loaded.editable;
        _editing = enterEdit && loaded.editable;
        _loading = false;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error is Failure ? error.userMessage : '资源读取失败';
          _loading = false;
        });
      }
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref
          .read(skillControllerProvider(widget.id).notifier)
          .writeResource(widget.path, _editor.text);
      if (!mounted) return;
      setState(() {
        _content = _editor.text;
        _editing = false;
        _saving = false;
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(buildAppSnackBar(content: const Text('已保存文件修改')));
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error is Failure ? error.userMessage : '保存失败';
          _saving = false;
        });
      }
    }
  }

  void _toggleEdit() {
    if (_editing) {
      _editor.text = _content;
      setState(() {
        _editing = false;
        _error = null;
      });
    } else {
      _editor.text = _content;
      setState(() {
        _editing = true;
        _error = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final monoStyle = QiaoyueTypography.mono(
      fontSize: 13,
      height: 20,
      color: qy.ink,
      tabular: false,
    );

    return AppScaffold(
      title: _editing ? '编辑文件' : '资源查看',
      subtitle: widget.path,
      actions: [
        if (!_loading && _entry != null && _editable)
          IconButton(
            key: const ValueKey('skill-resource-toggle-edit'),
            tooltip: _editing ? '取消编辑' : '编辑文件',
            onPressed: _saving ? null : _toggleEdit,
            icon: QiaoyueIcon(
              _editing ? QiaoyueIcons.close : QiaoyueIcons.edit,
            ),
          ),
      ],
      bottomBar: _editing
          ? AppBottomBar(
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      style: AppControlStyle.secondaryOutlined(context),
                      onPressed: _saving ? null : _toggleEdit,
                      child: const Text('取消'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: FilledButton.icon(
                      key: const ValueKey('skill-resource-save'),
                      style: AppControlStyle.inkPrimary(context),
                      onPressed: _saving ? null : _save,
                      icon: _saving
                          ? const AppLoadingIndicator.small()
                          : const QiaoyueIcon(QiaoyueIcons.confirm, size: 18),
                      label: Text(_saving ? '保存中…' : '保存'),
                    ),
                  ),
                ],
              ),
            )
          : null,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
        children: [
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 32),
              child: Center(child: AppLoadingIndicator()),
            ),
          if (_error != null) ...[
            QiaoyueStatusBanner(
              icon: QiaoyueIcons.error,
              title: _error!,
              tone: QiaoyuePillTone.warning,
              action: _entry == null
                  ? TextButton(onPressed: _load, child: const Text('重试'))
                  : null,
            ),
            const SizedBox(height: 12),
          ],
          if (!_loading && _entry != null) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _entry!.snapshot.name,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w500,
                      color: qy.ink,
                    ),
                  ),
                  Text(
                    '${_entry!.snapshot.guestPath}/${widget.path}',
                    style: QiaoyueTypography.mono(
                      fontSize: 12,
                      height: 18,
                      color: qy.ink2,
                      tabular: false,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            if (_editing)
              TextField(
                key: const ValueKey('skill-resource-editor'),
                controller: _editor,
                enabled: !_saving,
                minLines: 14,
                maxLines: null,
                keyboardType: TextInputType.multiline,
                style: monoStyle,
                decoration: const InputDecoration(hintText: '输入文件内容…'),
              )
            else
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: qy.code,
                  borderRadius: AppRadius.panelAll,
                  border: Border.all(color: qy.line),
                ),
                child: SelectableText(
                  _content.isEmpty ? '（空文件）' : _content,
                  style: monoStyle,
                ),
              ),
          ],
        ],
      ),
    );
  }
}
