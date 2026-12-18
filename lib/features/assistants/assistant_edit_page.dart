import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/app_expansion.dart';
import '../../../core/widgets/app_icon_badge.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/app_scaffold.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/icons/icons.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/assistant.dart';
import '../../../data/models/behavior_template_config.dart';
import '../../../data/models/memory_entry.dart';
import '../../../data/models/model_selection.dart';
import '../../../data/models/personalization.dart';
import '../../../data/repositories/assistant_repository.dart';
import '../../../data/repositories/personalization_repository.dart';
import '../chat/chat_controller.dart';
import '../chat/context/prompt_assembly.dart';
import '../tools/tool.dart';
import 'assistant_behavior_templates_section.dart';
import 'assistant_capabilities_section.dart';
import 'assistant_context_policy_section.dart';
import 'assistant_display_helpers.dart';
import 'assistant_model_sheet.dart';
import 'assistant_persona_polish_service.dart';

/// 巧月助手新增 / 编辑页：
/// 首屏收敛为名称、单字标识、简介、「身份与人格」（附按需 AI 润色）、默认模型，
/// 以及「工具与能力」「记忆与个性化」「高级设置」三个可展开分组。
class AssistantEditPage extends ConsumerStatefulWidget {
  const AssistantEditPage({super.key, this.assistantId});

  /// null 表示新增。
  final String? assistantId;

  @override
  ConsumerState<AssistantEditPage> createState() => _AssistantEditPageState();
}

class _AssistantEditPageState extends ConsumerState<AssistantEditPage> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _avatarController = TextEditingController();
  final _bioController = TextEditingController();
  final _personaController = TextEditingController();
  final _promptController = TextEditingController();

  String _initialName = '';
  String _initialAvatar = '';
  String _initialBio = '';
  String _initialPersona = '';
  AssistantStyleOverride _initialStyleOverride = const AssistantStyleOverride();
  String _initialPrompt = '';
  ModelSelection? _initialModel;
  Set<String> _initialMcpIds = const {};
  Set<String> _initialSkillIds = const {};
  MemoryScope _initialMemoryScope = MemoryScope.disabled;
  AssistantContextPolicy _initialContextPolicy = const AssistantContextPolicy();
  bool _initialAutoConsolidationIsLegacyDefault = false;
  bool _initialGenerativeUiEnabled = true;
  AssistantBehaviorTemplateConfig _initialBehaviorTemplateConfig =
      AssistantBehaviorTemplateConfig.inherited;
  bool _initialWritingBlockEnabled = true;

  AssistantStyleOverride _styleOverride = const AssistantStyleOverride();
  ModelSelection? _defaultModel;
  Set<String> _mcpServerIds = {};
  Set<String> _skillIds = {};
  MemoryScope _memoryScope = MemoryScope.disabled;
  AssistantContextPolicy _contextPolicy = const AssistantContextPolicy();
  bool _autoConsolidationIsLegacyDefault = false;
  bool _generativeUiEnabled = true;
  AssistantBehaviorTemplateConfig _behaviorTemplateConfig =
      AssistantBehaviorTemplateConfig.inherited;
  bool _writingBlockEnabled = true;
  bool _clearDefaultModel = false;
  bool _bioManuallyEdited = false;

  bool _capabilitiesExpanded = false;
  bool _memoryExpanded = false;
  bool _advancedExpanded = false;

  bool _polishing = false;
  RunCancellation? _polishCancellation;
  String? _polishPreview;
  String? _polishError;
  String? _personaBeforePolish;

  bool _loading = true;
  bool _saving = false;
  String? _loadError;

  bool get _isNew => widget.assistantId == null;
  bool get _canDelete => !_isNew && widget.assistantId != defaultAssistantId;

  int get _dirtyCount {
    var count = 0;
    if (_nameController.text != _initialName) count++;
    if (_avatarController.text != _initialAvatar) count++;
    if (_bioController.text != _initialBio) count++;
    if (_personaController.text != _initialPersona) count++;
    if (_styleOverride != _initialStyleOverride) count++;
    if (_promptController.text != _initialPrompt) count++;
    if (_defaultModel != _initialModel) count++;
    if (!setEquals(_mcpServerIds, _initialMcpIds)) count++;
    if (!setEquals(_skillIds, _initialSkillIds)) count++;
    if (_memoryScope != _initialMemoryScope) count++;
    if (_contextPolicy != _initialContextPolicy) count++;
    if (_generativeUiEnabled != _initialGenerativeUiEnabled) count++;
    if (_behaviorTemplateConfig != _initialBehaviorTemplateConfig) count++;
    if (_writingBlockEnabled != _initialWritingBlockEnabled) count++;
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
    _avatarController.dispose();
    _bioController.dispose();
    _personaController.dispose();
    _promptController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_isNew) {
      setState(() => _loading = false);
      return;
    }
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final repository = await ref.read(assistantRepositoryProvider.future);
      final assistant = await repository.getById(widget.assistantId!);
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
      final parsedStyle = AssistantStyleOverride.parse(assistant.styleOverride);
      setState(() {
        _initialName = assistant.name;
        _initialAvatar = assistant.avatar ?? '';
        _initialBio = assistant.bio;
        _initialPersona = mergedPersona;
        _initialStyleOverride = parsedStyle;
        _initialPrompt = assistant.systemPrompt;
        _initialModel = assistant.defaultModelSelection;
        _initialMcpIds = {...assistant.mcpServerIds};
        _initialSkillIds = {...assistant.skillIds};
        _initialMemoryScope = assistant.memoryScope;
        _initialContextPolicy = assistant.resolvedContextPolicy;
        _initialAutoConsolidationIsLegacyDefault =
            assistant.contextPolicy == null &&
            assistant.memoryScope == MemoryScope.disabled;
        _initialGenerativeUiEnabled = assistant.generativeUiEnabled;
        _initialBehaviorTemplateConfig =
            assistant.behaviorTemplateConfig ??
            AssistantBehaviorTemplateConfig.inherited;
        _initialWritingBlockEnabled = assistant.writingBlockEnabled;

        _nameController.text = _initialName;
        _avatarController.text = _initialAvatar;
        _bioController.text = _initialBio;
        _personaController.text = _initialPersona;
        _styleOverride = _initialStyleOverride;
        _promptController.text = _initialPrompt;
        _defaultModel = _initialModel;
        _mcpServerIds = {..._initialMcpIds};
        _skillIds = {..._initialSkillIds};
        _memoryScope = _initialMemoryScope;
        _contextPolicy = _initialContextPolicy;
        _autoConsolidationIsLegacyDefault =
            _initialAutoConsolidationIsLegacyDefault;
        _generativeUiEnabled = _initialGenerativeUiEnabled;
        _behaviorTemplateConfig = _initialBehaviorTemplateConfig;
        _writingBlockEnabled = _initialWritingBlockEnabled;
        _clearDefaultModel = false;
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
      _avatarController.text = _initialAvatar;
      _bioController.text = _initialBio;
      _personaController.text = _initialPersona;
      _styleOverride = _initialStyleOverride;
      _promptController.text = _initialPrompt;
      _defaultModel = _initialModel;
      _mcpServerIds = {..._initialMcpIds};
      _skillIds = {..._initialSkillIds};
      _memoryScope = _initialMemoryScope;
      _contextPolicy = _initialContextPolicy;
      _autoConsolidationIsLegacyDefault =
          _initialAutoConsolidationIsLegacyDefault;
      _generativeUiEnabled = _initialGenerativeUiEnabled;
      _behaviorTemplateConfig = _initialBehaviorTemplateConfig;
      _writingBlockEnabled = _initialWritingBlockEnabled;
      _clearDefaultModel = false;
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
    final controller = TextEditingController(text: _avatarController.text);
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
                    name: _nameController.text,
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
              if (_avatarController.text.trim().isNotEmpty ||
                  previewText.isNotEmpty)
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
                child: const Text('确定'),
              ),
            ],
          );
        },
      ),
    );
    controller.dispose();
    if (result == null || !mounted) return;
    setState(() => _avatarController.text = result);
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
        _polishError = error is Failure ? error.userMessage : '润色失败，请稍后重试。';
      });
    }
  }

  void _acceptPolishPreview() {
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

  void _onMemoryAccessScopeChanged(MemoryAccessScope? access) {
    if (access == null) {
      final clearLegacy = _autoConsolidationIsLegacyDefault;
      setState(() {
        if (clearLegacy) {
          _autoConsolidationIsLegacyDefault = false;
          _contextPolicy = _contextPolicy.copyWith(
            clearMemoryReadScope: true,
            clearMemoryWriteScope: true,
            clearMemoryWriteDisabled: true,
            clearProactiveInjectionEnabled: true,
            clearAutoConsolidationEnabled: true,
            clearBackgroundUpdateMode: true,
          );
        } else {
          _contextPolicy = _contextPolicy.copyWith(clearMemoryReadScope: true);
        }
      });
      return;
    }

    final previous = _contextPolicy.memoryReadScope;
    final clearLegacy =
        _autoConsolidationIsLegacyDefault &&
        previous == MemoryAccessScope.none &&
        access != MemoryAccessScope.none;
    final syncWrite =
        clearLegacy ||
        access == MemoryAccessScope.none ||
        _contextPolicy.memoryWriteScope == previous;
    final nextProactive = access == MemoryAccessScope.none
        ? false
        : (previous == MemoryAccessScope.none
              ? true
              : _contextPolicy.proactiveInjectionEnabled);

    setState(() {
      _memoryScope = access.toLegacy();
      if (clearLegacy) {
        _autoConsolidationIsLegacyDefault = false;
      }
      _contextPolicy = _contextPolicy.copyWith(
        memoryReadScope: access,
        memoryWriteScope: syncWrite ? access : _contextPolicy.memoryWriteScope,
        proactiveInjectionEnabled: nextProactive,
        clearMemoryWriteDisabled: clearLegacy,
        clearAutoConsolidationEnabled: clearLegacy,
        clearBackgroundUpdateMode: clearLegacy,
      );
    });
  }

  Future<void> _confirmLeave() async {
    final leave = await showQiaoyueConfirmDialog(
      context: context,
      title: '放弃未保存的更改？',
      message: '已修改 $_dirtyCount 处内容，离开后不会保存。',
      confirmLabel: '放弃',
      cancelLabel: '继续编辑',
      danger: true,
    );
    if (leave && mounted) {
      context.pop();
    }
  }

  Future<void> _pickDefaultModel() async {
    final picked = await showAssistantModelSheet(
      context,
      current: _defaultModel,
    );
    if (picked == null || !mounted) return;
    setState(() {
      _defaultModel = picked;
      _clearDefaultModel = false;
    });
  }

  Future<void> _save() async {
    if (_saving || _loading || _loadError != null) return;
    if (!_formKey.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    setState(() => _saving = true);
    final controller = ref.read(chatControllerProvider.notifier);
    final avatarText = _avatarController.text.trim();
    final encodedStyle = _styleOverride.encode();
    final resolvedMemoryScope =
        _contextPolicy.memoryReadScope?.toLegacy() ?? _memoryScope;
    try {
      if (_isNew) {
        await controller.createAssistant(
          name: _nameController.text,
          avatar: avatarText.isEmpty ? null : avatarText,
          bio: _bioController.text,
          identity: '',
          persona: _personaController.text,
          styleOverride: encodedStyle,
          systemPrompt: _promptController.text,
          defaultModelSelection: _defaultModel,
          mcpServerIds: _mcpServerIds,
          skillIds: _skillIds,
          memoryScope: resolvedMemoryScope,
          contextPolicy: _contextPolicy,
          generativeUiEnabled: _generativeUiEnabled,
          behaviorTemplateConfig: _behaviorTemplateConfig,
          writingBlockEnabled: _writingBlockEnabled,
        );
      } else {
        await controller.updateAssistant(
          id: widget.assistantId!,
          name: _nameController.text,
          avatar: avatarText.isEmpty ? null : avatarText,
          clearAvatar: avatarText.isEmpty,
          bio: _bioController.text,
          identity: '',
          persona: _personaController.text,
          styleOverride: encodedStyle,
          clearStyleOverride: encodedStyle == null,
          systemPrompt: _promptController.text,
          defaultModelSelection: _defaultModel,
          clearDefaultModel: _clearDefaultModel,
          mcpServerIds: _mcpServerIds,
          skillIds: _skillIds,
          memoryScope: resolvedMemoryScope,
          contextPolicy: _contextPolicy,
          generativeUiEnabled: _generativeUiEnabled,
          behaviorTemplateConfig: _behaviorTemplateConfig,
          clearBehaviorTemplateConfig:
              !_behaviorTemplateConfig.hasAnyCustomization,
          writingBlockEnabled: _writingBlockEnabled,
        );
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(buildAppSnackBar(content: const Text('已保存助手')));
      context.pop();
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        buildAppSnackBar(
          content: Text(error is Failure ? error.userMessage : '保存助手失败。'),
        ),
      );
    }
  }

  Future<void> _confirmDelete() async {
    if (!_canDelete || _saving || _loading || _loadError != null) return;
    final assistant = widget.assistantId;
    if (assistant == null) return;
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (context) => AppDialog(
        title: '删除助手？',
        description: '用这个助手的会话将改为使用「相月」。',
        icon: QiaoyueIcons.delete,
        tone: AppTone.error,
        content: Text(_nameController.text.trim()),
        actions: [
          TextButton(
            key: const ValueKey('cancel-delete-assistant'),
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('confirm-delete-assistant'),
            style: AppControlStyle.dangerPrimary(context, compact: true),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await ref
          .read(chatControllerProvider.notifier)
          .deleteAssistant(assistant);
      if (!mounted) return;
      context.pop();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        buildAppSnackBar(
          content: Text(error is Failure ? error.userMessage : '删除助手失败。'),
        ),
      );
    }
  }

  String _capabilitiesSummary(GlobalPersonalizationSettings global) {
    final parts = <String>[
      if (_generativeUiEnabled) '生成式 UI',
      if (_writingBlockEnabled) '文案块',
      if (_contextPolicy.uiPerceptionEnabled != null)
        _contextPolicy.uiPerceptionEnabled! ? '界面感知开启' : '界面感知关闭',
      if (_skillIds.isNotEmpty) '${_skillIds.length} 个 Skill',
      if (_mcpServerIds.isNotEmpty) '${_mcpServerIds.length} 个 MCP',
    ];
    if (parts.isEmpty) {
      return global.uiPerceptionEnabled ? '界面感知继承开启' : '已关闭扩展能力';
    }
    return parts.join(' · ');
  }

  String _memorySummary(GlobalPersonalizationSettings global) {
    final effective = resolveEffectiveContextPolicy(
      global: global,
      assistantPolicy: _contextPolicy,
      legacyAssistantMemoryScope: _memoryScope,
      hasProject: true,
    );
    final hasOverride =
        _contextPolicy.hasAnyOverride || _styleOverride.isNotEmpty;
    final prefix = hasOverride ? '已覆盖' : '继承全局';
    return '$prefix · 读取 ${effective.memoryReadScope.label} · ${effective.backgroundUpdateMode.label}';
  }

  String _advancedSummary() {
    final hasPrompt = _promptController.text.trim().isNotEmpty;
    final hasTemplates = _behaviorTemplateConfig.hasAnyCustomization;
    if (!hasPrompt && !hasTemplates) return '默认行为模板';
    final parts = <String>[
      if (hasPrompt) '自定义提示词',
      if (hasTemplates) '已调整行为模板',
    ];
    return parts.join(' · ');
  }

  Assistant _buildDraftAssistant() => Assistant(
    id: widget.assistantId ?? 'draft',
    name: _nameController.text.trim().isEmpty
        ? defaultAssistantName
        : _nameController.text.trim(),
    avatar: _avatarController.text.trim().isEmpty
        ? null
        : _avatarController.text.trim(),
    bio: _bioController.text,
    identity: '',
    persona: _personaController.text,
    styleOverride: _styleOverride.encode(),
    systemPrompt: _promptController.text,
    memoryScope: _contextPolicy.memoryReadScope?.toLegacy() ?? _memoryScope,
    contextPolicy: _contextPolicy,
    generativeUiEnabled: _generativeUiEnabled,
    behaviorTemplateConfig: _behaviorTemplateConfig.hasAnyCustomization
        ? _behaviorTemplateConfig
        : null,
    writingBlockEnabled: _writingBlockEnabled,
    createdAt: DateTime.now(),
  );

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final global =
        ref.watch(personalizationSettingsProvider).value ??
        const GlobalPersonalizationSettings();
    final headerTitle = _isNew
        ? '新建助手'
        : (_nameController.text.trim().isEmpty
              ? '编辑助手'
              : _nameController.text.trim());

    return PopScope(
      canPop: _saving || !_hasChanges,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_saving && _hasChanges) {
          unawaited(_confirmLeave());
        }
      },
      child: AppScaffold(
        title: headerTitle,
        subtitle: _isNew ? null : '助手',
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
        bottomBar: !_loading && _loadError == null && (_hasChanges || _isNew)
            ? QiaoyueSaveBar(
                dirtyCount: _dirtyCount == 0 ? 1 : _dirtyCount,
                saving: _saving,
                saveLabel: _isNew ? '创建' : '保存',
                onDiscard: _isNew ? null : _discard,
                onSave: _saving ? null : _save,
              )
            : null,
        body: _loading
            ? const Center(child: AppLoadingIndicator(semanticsLabel: '正在读取助手'))
            : _loadError != null
            ? AppEmptyState(
                icon: QiaoyueIcons.error,
                title: '无法读取助手',
                message: '$_loadError\n读取成功前不可编辑或保存。',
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
                  key: const ValueKey('assistant-edit-scroll'),
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildNameAndAvatarSection(qy),
                      const SizedBox(height: 12),
                      const QiaoyueFieldLabel('简介'),
                      TextFormField(
                        key: const ValueKey('assistant-bio'),
                        controller: _bioController,
                        onChanged: (_) => setState(() {
                          _bioManuallyEdited = true;
                        }),
                        decoration: const InputDecoration(
                          hintText: '仅列表展示，留空可按身份与人格自动归纳',
                        ),
                      ),
                      const SizedBox(height: 14),
                      _buildPersonaSection(qy),
                      const SizedBox(height: 16),
                      _buildDefaultModelCard(qy),
                      const SizedBox(height: 16),
                      _CollapsibleSectionCard(
                        rowKey: const ValueKey(
                          'assistant-section-capabilities',
                        ),
                        icon: QiaoyueIcons.extensions,
                        title: '工具与能力',
                        subtitle: _capabilitiesSummary(global),
                        expanded: _capabilitiesExpanded,
                        onToggle: () => setState(
                          () => _capabilitiesExpanded = !_capabilitiesExpanded,
                        ),
                        bodyBuilder: (_) => AssistantCapabilitiesSection(
                          generativeUiEnabled: _generativeUiEnabled,
                          writingBlockEnabled: _writingBlockEnabled,
                          uiPerceptionOverride:
                              _contextPolicy.uiPerceptionEnabled,
                          skillIds: _skillIds,
                          mcpServerIds: _mcpServerIds,
                          enabled: !_saving,
                          onGenerativeUiChanged: (v) =>
                              setState(() => _generativeUiEnabled = v),
                          onWritingBlockChanged: (v) =>
                              setState(() => _writingBlockEnabled = v),
                          onUiPerceptionChanged: (v) => setState(() {
                            _contextPolicy = v == null
                                ? _contextPolicy.copyWith(
                                    clearUiPerceptionEnabled: true,
                                  )
                                : _contextPolicy.copyWith(
                                    uiPerceptionEnabled: v,
                                  );
                          }),
                          onSkillsChanged: (ids) =>
                              setState(() => _skillIds = ids),
                          onMcpChanged: (ids) =>
                              setState(() => _mcpServerIds = ids),
                        ),
                      ),
                      const SizedBox(height: 12),
                      _CollapsibleSectionCard(
                        rowKey: const ValueKey('assistant-section-memory'),
                        icon: QiaoyueIcons.memory,
                        title: '记忆与个性化',
                        subtitle: _memorySummary(global),
                        expanded: _memoryExpanded,
                        onToggle: () =>
                            setState(() => _memoryExpanded = !_memoryExpanded),
                        bodyBuilder: (_) => AssistantContextPolicySection(
                          memoryScope: _memoryScope,
                          policy: _contextPolicy,
                          styleOverride: _styleOverride,
                          enabled: !_saving,
                          onAccessScopeChanged: _onMemoryAccessScopeChanged,
                          onPolicyChanged: (next) => setState(() {
                            _contextPolicy = next;
                            _autoConsolidationIsLegacyDefault = false;
                            if (next.memoryReadScope != null) {
                              _memoryScope = next.memoryReadScope!.toLegacy();
                            }
                          }),
                          onStyleOverrideChanged: (next) =>
                              setState(() => _styleOverride = next),
                        ),
                      ),
                      const SizedBox(height: 12),
                      _CollapsibleSectionCard(
                        rowKey: const ValueKey('assistant-section-advanced'),
                        icon: QiaoyueIcons.settings,
                        title: '高级设置',
                        subtitle: _advancedSummary(),
                        expanded: _advancedExpanded,
                        onToggle: () => setState(
                          () => _advancedExpanded = !_advancedExpanded,
                        ),
                        bodyBuilder: (_) => _buildAdvancedBody(qy),
                      ),
                      if (_canDelete) ...[
                        const SizedBox(height: 24),
                        const QiaoyueSectionHeader(title: '危险操作', danger: true),
                        const SizedBox(height: 8),
                        QiaoyueGroupedCard(
                          children: [
                            QiaoyueSettingsRow(
                              key: const ValueKey('delete-assistant'),
                              icon: QiaoyueIcons.delete,
                              title: '删除助手',
                              subtitle: '用这个助手的会话改为使用「相月」',
                              danger: true,
                              showChevron: false,
                              onTap: _saving ? null : _confirmDelete,
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
      ),
    );
  }

  Widget _buildNameAndAvatarSection(QiaoyueColors qy) {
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
                  onTap: _saving ? null : _editAvatar,
                  borderRadius: AppRadius.controlAll,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      AssistantAvatarBadge(
                        name: _nameController.text,
                        avatar: _avatarController.text.trim().isEmpty
                            ? null
                            : _avatarController.text.trim(),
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
                controller: _nameController,
                textInputAction: TextInputAction.next,
                onChanged: (_) => setState(() {}),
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
      ],
    );
  }

  Widget _buildPersonaSection(QiaoyueColors qy) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Expanded(child: QiaoyueFieldLabel('身份与人格')),
            if (_personaBeforePolish != null && !_polishing)
              TextButton.icon(
                key: const ValueKey('assistant-undo-polish'),
                onPressed: _saving ? null : _undoPolish,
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
              onPressed: _saving ? null : _polishPersona,
              style: TextButton.styleFrom(
                foregroundColor: qy.accent,
                minimumSize: const Size(44, 34),
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              icon: _polishing
                  ? const AppLoadingIndicator.small(semanticsLabel: '正在润色')
                  : QiaoyueIcon(
                      QiaoyueIcons.polishDraft,
                      size: 14,
                      color: qy.accent,
                    ),
              label: Text(
                _polishing ? '取消' : '帮我完善',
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
          controller: _personaController,
          minLines: 3,
          maxLines: 8,
          keyboardType: TextInputType.multiline,
          onChanged: _onPersonaChanged,
          decoration: const InputDecoration(hintText: '助手角色定位、思考方式与协作边界'),
        ),
        if (_polishError != null) QiaoyueFieldError(_polishError!),
        if (_polishPreview != null) ...[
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
                  _polishPreview!,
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
                      onPressed: () => setState(() => _polishPreview = null),
                      child: const Text('放弃'),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      key: const ValueKey('assistant-accept-polish'),
                      style: AppControlStyle.inkPrimary(context, compact: true),
                      onPressed: _acceptPolishPreview,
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

  Widget _buildDefaultModelCard(QiaoyueColors qy) {
    return QiaoyueGroupedCard(
      children: [
        QiaoyueSettingsRow(
          icon: QiaoyueIcons.cloud,
          title: '默认模型',
          showChevron: false,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              InkWell(
                key: const ValueKey('pick-default-model'),
                onTap: _saving ? null : _pickDefaultModel,
                borderRadius: AppRadius.tagAll,
                child: Container(
                  constraints: const BoxConstraints(
                    minHeight: 32,
                    maxWidth: 168,
                  ),
                  padding: const EdgeInsets.fromLTRB(10, 4, 6, 4),
                  decoration: BoxDecoration(
                    color: qy.code,
                    borderRadius: AppRadius.tagAll,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          _defaultModel == null
                              ? '跟随当前选择'
                              : _defaultModel!.modelId,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: qy.ink,
                          ),
                        ),
                      ),
                      const SizedBox(width: 2),
                      QiaoyueIcon(
                        QiaoyueIcons.dropdown,
                        size: 14,
                        color: qy.ink2,
                      ),
                    ],
                  ),
                ),
              ),
              if (_defaultModel != null) ...[
                const SizedBox(width: 4),
                InkWell(
                  key: const ValueKey('clear-default-model'),
                  onTap: _saving
                      ? null
                      : () => setState(() {
                          _defaultModel = null;
                          _clearDefaultModel = true;
                        }),
                  borderRadius: BorderRadius.circular(14),
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: QiaoyueIcon(
                      QiaoyueIcons.close,
                      size: 15,
                      color: qy.ink2,
                    ),
                  ),
                ),
              ],
            ],
          ),
          onTap: _saving ? null : _pickDefaultModel,
        ),
      ],
    );
  }

  Widget _buildAdvancedBody(QiaoyueColors qy) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Expanded(child: QiaoyueFieldLabel('自定义系统提示词')),
            Text(
              '${_promptController.text.length} 字',
              style: TextStyle(
                fontSize: 12,
                color: qy.ink2,
                fontFeatures: QiaoyueTypography.tabularFeatures,
              ),
            ),
          ],
        ),
        TextFormField(
          key: const ValueKey('assistant-prompt'),
          controller: _promptController,
          minLines: 4,
          maxLines: 12,
          keyboardType: TextInputType.multiline,
          onChanged: (_) => setState(() {}),
          style: TextStyle(fontSize: 14, height: 22 / 14, color: qy.ink),
          decoration: const InputDecoration(hintText: '独立追加到稳定系统提示词，不覆盖行为模板'),
        ),
        const SizedBox(height: 16),
        AssistantBehaviorTemplatesSection(
          config: _behaviorTemplateConfig,
          draftAssistant: _buildDraftAssistant(),
          enabled: !_saving,
          onChanged: (next) => setState(() => _behaviorTemplateConfig = next),
        ),
      ],
    );
  }
}

class _CollapsibleSectionCard extends StatelessWidget {
  const _CollapsibleSectionCard({
    required this.rowKey,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.expanded,
    required this.onToggle,
    required this.bodyBuilder,
  });

  final Key rowKey;
  final QiaoyueIconData icon;
  final String title;
  final String subtitle;
  final bool expanded;
  final VoidCallback onToggle;
  final WidgetBuilder bodyBuilder;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        QiaoyueGroupedCard(
          children: [
            QiaoyueSettingsRow(
              key: rowKey,
              icon: icon,
              title: title,
              subtitle: subtitle,
              showChevron: false,
              trailing: AppExpansionArrow(expanded: expanded, color: qy.ink2),
              onTap: onToggle,
            ),
          ],
        ),
        AppExpansionBody(
          expanded: expanded,
          builder: (context) => Padding(
            padding: const EdgeInsets.only(top: 12),
            child: bodyBuilder(context),
          ),
        ),
      ],
    );
  }
}
