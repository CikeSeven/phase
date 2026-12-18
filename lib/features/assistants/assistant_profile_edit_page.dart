import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/error/failure.dart';
import '../../core/router/settings_material_page.dart';
import '../../core/theme/app_control_style.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_dialog.dart';
import '../../core/widgets/app_empty_state.dart';
import '../../core/widgets/app_loading_indicator.dart';
import '../../core/widgets/app_scaffold.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/model_selection.dart';
import '../../data/repositories/assistant_repository.dart';
import '../chat/chat_controller.dart';
import '../chat/context/prompt_assembly.dart';
import '../tools/tool.dart';
import 'assistant_display_helpers.dart';
import 'assistant_persona_polish_service.dart';

/// 推入助手「基础资料与人格」编辑子页。
Future<void> openAssistantProfileEditPage(
  BuildContext context, {
  required String assistantId,
}) => Navigator.of(context).push<void>(
  SettingsMaterialPage(
    child: AssistantProfileEditPage(assistantId: assistantId),
  ).createRoute(context),
);

/// 自定义助手 1–2 字标识弹窗；返回 null 表示取消，空串表示恢复名称首字。
Future<String?> showAssistantAvatarDialog(
  BuildContext context, {
  required String assistantName,
  required String initialAvatar,
}) async {
  final controller = TextEditingController(text: initialAvatar);
  final result = await showAppDialog<String?>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setDialogState) {
        final previewText = controller.text.trim();
        return AppDialog(
          title: '自定义标识',
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: AssistantAvatarBadge(
                  name: assistantName,
                  avatar: previewText.isEmpty ? null : previewText,
                  size: 56,
                  borderRadius: AppRadius.controlAll,
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                key: const ValueKey('assistant-avatar'),
                controller: controller,
                autofocus: true,
                maxLength: 2,
                onChanged: (_) => setDialogState(() {}),
                decoration: const InputDecoration(
                  hintText: '输入 1–2 个字，留空使用名称首字',
                  counterText: '',
                ),
              ),
            ],
          ),
          actions: [
            if (initialAvatar.trim().isNotEmpty || previewText.isNotEmpty)
              TextButton(
                onPressed: () => Navigator.of(context).pop(''),
                child: const Text('恢复首字'),
              ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('取消'),
            ),
            FilledButton(
              style: AppControlStyle.inkPrimary(context, compact: true),
              onPressed: () =>
                  Navigator.of(context).pop(controller.text.trim()),
              child: const Text('应用'),
            ),
          ],
        );
      },
    ),
  );
  controller.dispose();
  return result;
}

/// 助手基础资料与人格表单段（供新建助手与资料编辑页共用）。
///
/// 职责边界：
/// - 输入：名称、标识、简介、人格控制器及润色状态回调；
/// - 输出：名称+可点按标识徽章、简介输入框、「身份与人格」多行输入框及按需 AI 润色预览卡；
/// - 副作用：通过回调同步输入变化与润色操作，不直接落库。
class AssistantProfileFields extends StatelessWidget {
  const AssistantProfileFields({
    required this.nameController,
    required this.avatarText,
    required this.bioController,
    required this.personaController,
    required this.enabled,
    required this.polishing,
    required this.polishPreview,
    required this.polishError,
    required this.canUndoPolish,
    required this.onEditAvatar,
    required this.onNameChanged,
    required this.onBioChanged,
    required this.onPersonaChanged,
    required this.onPolishPersona,
    required this.onAcceptPolish,
    required this.onDismissPolish,
    required this.onUndoPolish,
    super.key,
  });

  final TextEditingController nameController;
  final String avatarText;
  final TextEditingController bioController;
  final TextEditingController personaController;
  final bool enabled;
  final bool polishing;
  final String? polishPreview;
  final String? polishError;
  final bool canUndoPolish;
  final VoidCallback onEditAvatar;
  final ValueChanged<String> onNameChanged;
  final ValueChanged<String> onBioChanged;
  final ValueChanged<String> onPersonaChanged;
  final VoidCallback onPolishPersona;
  final VoidCallback onAcceptPolish;
  final VoidCallback onDismissPolish;
  final VoidCallback onUndoPolish;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const QiaoyueFieldLabel('名称', requiredField: true),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Tooltip(
              message: '点按自定义 1–2 字标识',
              child: Semantics(
                button: true,
                label: '自定义助手标识',
                child: InkWell(
                  key: const ValueKey('assistant-avatar-button'),
                  onTap: enabled ? onEditAvatar : null,
                  borderRadius: AppRadius.controlAll,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      AssistantAvatarBadge(
                        name: nameController.text,
                        avatar: avatarText.trim().isEmpty
                            ? null
                            : avatarText.trim(),
                        size: 48,
                        borderRadius: AppRadius.controlAll,
                      ),
                      Positioned(
                        right: -3,
                        bottom: -3,
                        child: Container(
                          width: 18,
                          height: 18,
                          decoration: BoxDecoration(
                            color: qy.surface,
                            shape: BoxShape.circle,
                            border: Border.all(color: qy.line),
                          ),
                          alignment: Alignment.center,
                          child: QiaoyueIcon(
                            QiaoyueIcons.edit,
                            size: 10,
                            color: qy.ink2,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextFormField(
                key: const ValueKey('assistant-name'),
                controller: nameController,
                enabled: enabled,
                textInputAction: TextInputAction.next,
                onChanged: onNameChanged,
                decoration: const InputDecoration(hintText: '如「代码助手」'),
                validator: (value) {
                  final name = value?.trim() ?? '';
                  if (name.isEmpty) return '填写助手名称';
                  if (name.length > 100) return '名称最多 100 个字符';
                  return null;
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        const QiaoyueFieldLabel('简介'),
        TextFormField(
          key: const ValueKey('assistant-bio'),
          controller: bioController,
          enabled: enabled,
          onChanged: onBioChanged,
          decoration: const InputDecoration(hintText: '仅列表展示，留空按身份与人格自动归纳'),
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            const Expanded(child: QiaoyueFieldLabel('身份与人格')),
            if (canUndoPolish && !polishing)
              TextButton.icon(
                key: const ValueKey('assistant-undo-polish'),
                onPressed: enabled ? onUndoPolish : null,
                style: TextButton.styleFrom(
                  foregroundColor: qy.ink2,
                  minimumSize: const Size(44, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                icon: QiaoyueIcon(
                  QiaoyueIcons.discard,
                  size: 14,
                  color: qy.ink2,
                ),
                label: const Text('撤销润色', style: TextStyle(fontSize: 12.5)),
              ),
            TextButton.icon(
              key: const ValueKey('assistant-polish-persona'),
              onPressed: enabled ? onPolishPersona : null,
              style: TextButton.styleFrom(
                foregroundColor: qy.accent,
                minimumSize: const Size(44, 34),
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              icon: polishing
                  ? const AppLoadingIndicator.small(semanticsLabel: '正在润色')
                  : QiaoyueIcon(
                      QiaoyueIcons.polishDraft,
                      size: 14,
                      color: qy.accent,
                    ),
              label: Text(
                polishing ? '取消' : '帮我完善',
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        TextFormField(
          key: const ValueKey('assistant-persona'),
          controller: personaController,
          enabled: enabled,
          minLines: 4,
          maxLines: 10,
          keyboardType: TextInputType.multiline,
          onChanged: onPersonaChanged,
          decoration: const InputDecoration(hintText: '助手角色定位、思考方式与协作边界'),
        ),
        if (polishError != null) QiaoyueFieldError(polishError!),
        if (polishPreview != null) ...[
          const SizedBox(height: 10),
          Container(
            key: const ValueKey('assistant-polish-preview'),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: qy.code,
              borderRadius: AppRadius.panelAll,
              border: Border.all(color: qy.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    QiaoyueIcon(
                      QiaoyueIcons.polishDraft,
                      size: 14,
                      color: qy.accent,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '润色建议',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: qy.ink,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                SelectableText(
                  polishPreview!,
                  style: TextStyle(
                    fontSize: 13.5,
                    height: 20 / 13.5,
                    color: qy.ink3,
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    OutlinedButton(
                      key: const ValueKey('assistant-dismiss-polish'),
                      style: AppControlStyle.secondaryOutlined(
                        context,
                        compact: true,
                      ),
                      onPressed: onDismissPolish,
                      child: const Text('放弃'),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      key: const ValueKey('assistant-accept-polish'),
                      style: AppControlStyle.inkPrimary(context, compact: true),
                      onPressed: onAcceptPolish,
                      child: const Text('采用建议'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

/// 助手「身份与人格」独立编辑页：仅编辑名称、标识、简介与身份人格，不触碰记忆或扩展配置。
///
/// 职责边界：
/// - 输入：目标助手 ID [assistantId]；
/// - 输出：独立表单编辑、AI 润色与底部浮动保存条；
/// - 副作用：经 [ChatController.updateAssistant] 局部更新基础资料与人格字段。
class AssistantProfileEditPage extends ConsumerStatefulWidget {
  const AssistantProfileEditPage({required this.assistantId, super.key});

  final String assistantId;

  @override
  ConsumerState<AssistantProfileEditPage> createState() =>
      _AssistantProfileEditPageState();
}

class _AssistantProfileEditPageState
    extends ConsumerState<AssistantProfileEditPage> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _bioController = TextEditingController();
  final _personaController = TextEditingController();

  String _initialName = '';
  String _initialAvatar = '';
  String _initialBio = '';
  String _initialPersona = '';
  String _systemPrompt = '';
  ModelSelection? _defaultModel;

  String _avatar = '';
  bool _bioManuallyEdited = false;

  bool _polishing = false;
  RunCancellation? _polishCancellation;
  String? _polishPreview;
  String? _polishError;
  String? _personaBeforePolish;

  bool _loading = true;
  bool _saving = false;
  String? _loadError;

  int get _dirtyCount {
    var count = 0;
    if (_nameController.text != _initialName) count++;
    if (_avatar != _initialAvatar) count++;
    if (_bioController.text != _initialBio) count++;
    if (_personaController.text != _initialPersona) count++;
    return count;
  }

  bool get _hasChanges => _dirtyCount > 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _polishCancellation?.cancel();
    _nameController.dispose();
    _bioController.dispose();
    _personaController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final repo = await ref.read(assistantRepositoryProvider.future);
      final assistant = await repo.getById(widget.assistantId);
      if (assistant == null) {
        if (mounted) {
          setState(() {
            _loadError = '助手已不存在。';
            _loading = false;
          });
        }
        return;
      }
      if (!mounted) return;
      final mergedPersona = mergeAssistantIdentityAndPersona(
        assistant.identity,
        assistant.persona,
      );
      setState(() {
        _initialName = assistant.name;
        _initialAvatar = assistant.avatar ?? '';
        _initialBio = assistant.bio;
        _initialPersona = mergedPersona;
        _systemPrompt = assistant.systemPrompt;
        _defaultModel = assistant.defaultModelSelection;

        _nameController.text = _initialName;
        _avatar = _initialAvatar;
        _bioController.text = _initialBio;
        _personaController.text = _initialPersona;
        _bioManuallyEdited = assistant.bio.trim().isNotEmpty;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loadError = error is Failure ? error.userMessage : '读取助手失败。';
        _loading = false;
      });
    }
  }

  void _discard() {
    _polishCancellation?.cancel();
    setState(() {
      _nameController.text = _initialName;
      _avatar = _initialAvatar;
      _bioController.text = _initialBio;
      _personaController.text = _initialPersona;
      _bioManuallyEdited = _initialBio.trim().isNotEmpty;
      _polishing = false;
      _polishCancellation = null;
      _polishPreview = null;
      _polishError = null;
      _personaBeforePolish = null;
    });
  }

  void _onPersonaChanged(String value) {
    if (!_bioManuallyEdited) {
      final derived = deriveAssistantBioFromPersona(value);
      if (_bioController.text != derived) {
        _bioController.text = derived;
      }
    }
    setState(() {
      if (_polishError != null) _polishError = null;
    });
  }

  Future<void> _editAvatar() async {
    if (_saving) return;
    final picked = await showAssistantAvatarDialog(
      context,
      assistantName: _nameController.text,
      initialAvatar: _avatar,
    );
    if (picked == null || !mounted) return;
    setState(() => _avatar = picked);
  }

  Future<void> _polishPersona() async {
    if (_saving) return;
    if (_polishing) {
      _polishCancellation?.cancel();
      setState(() {
        _polishing = false;
        _polishCancellation = null;
      });
      return;
    }
    final cancellation = RunCancellation();
    setState(() {
      _polishing = true;
      _polishCancellation = cancellation;
      _polishError = null;
      _polishPreview = null;
    });
    try {
      final result = await AssistantPersonaPolishService.polish(
        ref,
        name: _nameController.text,
        draft: _personaController.text,
        bio: _bioController.text,
        preferredModel: _defaultModel,
        cancellation: cancellation,
      );
      if (!mounted || cancellation.isCancelled) return;
      setState(() {
        _polishing = false;
        _polishCancellation = null;
        _polishPreview = result;
      });
    } catch (error) {
      if (!mounted || cancellation.isCancelled) return;
      setState(() {
        _polishing = false;
        _polishCancellation = null;
        _polishError = error is Failure ? error.userMessage : '润色失败，稍后重试。';
      });
    }
  }

  void _acceptPolish() {
    final preview = _polishPreview;
    if (preview == null) return;
    final previous = _personaController.text;
    _personaController.text = preview;
    if (!_bioManuallyEdited) {
      _bioController.text = deriveAssistantBioFromPersona(preview);
    }
    setState(() {
      _personaBeforePolish = previous;
      _polishPreview = null;
      _polishError = null;
    });
  }

  void _undoPolish() {
    final previous = _personaBeforePolish;
    if (previous == null) return;
    _personaController.text = previous;
    if (!_bioManuallyEdited) {
      _bioController.text = deriveAssistantBioFromPersona(previous);
    }
    setState(() => _personaBeforePolish = null);
  }

  Future<void> _confirmLeave() async {
    final leave = await showQiaoyueConfirmDialog(
      context: context,
      title: '放弃未保存的更改？',
      message: '已修改 $_dirtyCount 处内容，离开后不会保存。',
      confirmLabel: '放弃更改',
      cancelLabel: '继续编辑',
      danger: true,
      outlinedDanger: true,
    );
    if (leave && mounted) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _save() async {
    if (_saving || _loading || _loadError != null) return;
    if (!_formKey.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    setState(() => _saving = true);
    final avatarText = _avatar.trim();
    try {
      // 不传 memoryScope / contextPolicy，保持旧版禁用助手的不扩权语义。
      await ref
          .read(chatControllerProvider.notifier)
          .updateAssistant(
            id: widget.assistantId,
            name: _nameController.text,
            avatar: avatarText.isEmpty ? null : avatarText,
            clearAvatar: avatarText.isEmpty,
            bio: _bioController.text,
            identity: '',
            persona: _personaController.text,
            systemPrompt: _systemPrompt,
          );
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: const Text('已保存身份与人格')));
      Navigator.of(context).pop();
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '保存助手失败。'),
          ),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _saving || !_hasChanges,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_saving && _hasChanges) {
          unawaited(_confirmLeave());
        }
      },
      child: AppScaffold(
        title: '身份与人格',
        actions: [
          if (!_loading && _loadError == null)
            IconButton(
              key: const ValueKey('save-assistant'),
              tooltip: _saving ? '正在保存助手' : '保存助手',
              onPressed: _saving ? null : _save,
              icon: _saving
                  ? const AppLoadingIndicator.small(semanticsLabel: '正在保存助手')
                  : const QiaoyueIcon(QiaoyueIcons.confirm),
            ),
        ],
        bottomBar: !_loading && _loadError == null && _hasChanges
            ? QiaoyueSaveBar(
                dirtyCount: _dirtyCount,
                saving: _saving,
                onDiscard: _discard,
                onSave: _saving ? null : _save,
              )
            : null,
        body: _loading
            ? const Center(child: AppLoadingIndicator(semanticsLabel: '正在读取助手'))
            : _loadError != null
            ? AppEmptyState(
                icon: QiaoyueIcons.error,
                title: '无法读取助手',
                message: _loadError!,
                action: FilledButton.icon(
                  style: AppControlStyle.inkPrimary(context, compact: true),
                  onPressed: _load,
                  icon: const QiaoyueIcon(QiaoyueIcons.retry, size: 16),
                  label: const Text('重试'),
                ),
              )
            : Form(
                key: _formKey,
                child: SingleChildScrollView(
                  key: const ValueKey('assistant-profile-scroll'),
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  child: AssistantProfileFields(
                    nameController: _nameController,
                    avatarText: _avatar,
                    bioController: _bioController,
                    personaController: _personaController,
                    enabled: !_saving,
                    polishing: _polishing,
                    polishPreview: _polishPreview,
                    polishError: _polishError,
                    canUndoPolish: _personaBeforePolish != null,
                    onEditAvatar: _editAvatar,
                    onNameChanged: (_) => setState(() {}),
                    onBioChanged: (_) => setState(() {
                      _bioManuallyEdited = true;
                    }),
                    onPersonaChanged: _onPersonaChanged,
                    onPolishPersona: _polishPersona,
                    onAcceptPolish: _acceptPolish,
                    onDismissPolish: () =>
                        setState(() => _polishPreview = null),
                    onUndoPolish: _undoPolish,
                  ),
                ),
              ),
      ),
    );
  }
}
