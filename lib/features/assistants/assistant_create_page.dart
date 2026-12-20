import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/error/failure.dart';
import '../../core/widgets/app_elastic_switch.dart';
import '../../core/widgets/app_loading_indicator.dart';
import '../../core/widgets/app_scaffold.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/model_selection.dart';
import '../../data/models/personalization.dart';
import '../../data/repositories/provider_profile_repository.dart';
import '../chat/chat_controller.dart';
import '../tools/tool.dart';
import 'assistant_display_helpers.dart';
import 'assistant_model_sheet.dart';
import 'assistant_persona_polish_service.dart';
import 'assistant_profile_edit_page.dart';

/// 极简新建助手页（路由 `/assistants/new`）：
/// 仅收敛名称、单字标识、简介、身份与人格、默认模型与对话隐私开关；
/// 默认落库空覆盖 [AssistantContextPolicy] 继承全局策略，创建后直接进入助手详情中心页。
class AssistantCreatePage extends ConsumerStatefulWidget {
  const AssistantCreatePage({super.key});

  @override
  ConsumerState<AssistantCreatePage> createState() =>
      _AssistantCreatePageState();
}

class _AssistantCreatePageState extends ConsumerState<AssistantCreatePage> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _bioController = TextEditingController();
  final _personaController = TextEditingController();

  String _avatar = '';
  ModelSelection? _defaultModel;
  bool _conversationPrivacyEnabled = false;
  bool _bioManuallyEdited = false;

  bool _polishing = false;
  RunCancellation? _polishCancellation;
  String? _polishPreview;
  String? _polishError;
  String? _personaBeforePolish;
  bool _saving = false;

  int get _dirtyCount {
    var count = 0;
    if (_nameController.text.isNotEmpty) count++;
    if (_avatar.isNotEmpty) count++;
    if (_bioController.text.isNotEmpty) count++;
    if (_personaController.text.isNotEmpty) count++;
    if (_defaultModel != null) count++;
    if (_conversationPrivacyEnabled) count++;
    return count;
  }

  bool get _hasChanges => _dirtyCount > 0;

  @override
  void dispose() {
    _polishCancellation?.cancel();
    _nameController.dispose();
    _bioController.dispose();
    _personaController.dispose();
    super.dispose();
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

  Future<void> _pickDefaultModel() async {
    if (_saving) return;
    final picked = await showAssistantModelSheet(
      context,
      current: _defaultModel,
      onClear: _defaultModel == null
          ? null
          : () => setState(() => _defaultModel = null),
    );
    if (picked == null || !mounted) return;
    setState(() => _defaultModel = picked);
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
      message: '已填写 $_dirtyCount 处内容，离开后不会保存。',
      confirmLabel: '放弃更改',
      cancelLabel: '继续编辑',
      danger: true,
      outlinedDanger: true,
    );
    if (leave && mounted) {
      context.pop();
    }
  }

  Future<void> _create() async {
    if (_saving) return;
    if (!_formKey.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    setState(() => _saving = true);
    final avatarText = _avatar.trim();
    try {
      final created = await ref
          .read(chatControllerProvider.notifier)
          .createAssistant(
            name: _nameController.text,
            avatar: avatarText.isEmpty ? null : avatarText,
            bio: _bioController.text,
            identity: '',
            persona: _personaController.text,
            defaultModelSelection: _defaultModel,
            contextPolicy: const AssistantContextPolicy(),
            conversationPrivacyEnabled: _conversationPrivacyEnabled,
          );
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: const Text('已创建助手')));
      final router = GoRouter.maybeOf(context);
      if (router != null) {
        router.pushReplacement('/assistants/${created.id}');
      } else {
        Navigator.of(context).pop(created);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '创建助手失败。'),
          ),
        );
    }
  }

  String _modelSubtitle() {
    final selection = _defaultModel;
    if (selection == null) return '跟随当前选择';
    final profiles = ref.watch(providerProfilesProvider).value ?? const [];
    final profile = profiles
        .where((p) => p.id == selection.profileId)
        .firstOrNull;
    final model = profile?.models
        .where((m) => m.id == selection.modelId)
        .firstOrNull;
    return model?.label ?? selection.modelId;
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
        title: '新建助手',
        actions: [
          IconButton(
            key: const ValueKey('save-assistant'),
            tooltip: _saving ? '正在创建助手' : '创建助手',
            onPressed: _saving ? null : _create,
            icon: _saving
                ? const AppLoadingIndicator.small(semanticsLabel: '正在创建助手')
                : const QiaoyueIcon(QiaoyueIcons.confirm),
          ),
        ],
        bottomBar: QiaoyueSaveBar(
          dirtyCount: _dirtyCount == 0 ? 1 : _dirtyCount,
          saving: _saving,
          saveLabel: '创建',
          onSave: _saving ? null : _create,
        ),
        body: Form(
          key: _formKey,
          child: SingleChildScrollView(
            key: const ValueKey('assistant-create-scroll'),
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AssistantProfileFields(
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
                  onDismissPolish: () => setState(() => _polishPreview = null),
                  onUndoPolish: _undoPolish,
                ),
                const SizedBox(height: 16),
                QiaoyueGroupedCard(
                  children: [
                    QiaoyueSettingsRow(
                      key: const ValueKey('pick-default-model'),
                      icon: QiaoyueIcons.cloud,
                      title: '默认模型',
                      subtitle: _modelSubtitle(),
                      onTap: _saving ? null : _pickDefaultModel,
                    ),
                    QiaoyueSettingsRow(
                      key: const ValueKey(
                        'assistant-create-conversation-privacy-row',
                      ),
                      icon: QiaoyueIcons.lock,
                      title: '对话隐私',
                      subtitle: '仅读取此助手会话，不与其他助手互通',
                      showChevron: false,
                      trailing: AppElasticSwitch(
                        key: const ValueKey(
                          'assistant-create-conversation-privacy-switch',
                        ),
                        value: _conversationPrivacyEnabled,
                        onChanged: _saving
                            ? null
                            : (v) => setState(
                                () => _conversationPrivacyEnabled = v,
                              ),
                      ),
                      onTap: _saving
                          ? null
                          : () => setState(
                              () => _conversationPrivacyEnabled =
                                  !_conversationPrivacyEnabled,
                            ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
