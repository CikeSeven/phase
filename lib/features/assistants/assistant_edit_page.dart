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
import '../../../core/widgets/app_elastic_switch.dart';
import '../../../core/widgets/app_empty_state.dart';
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
import '../chat/chat_controller.dart';
import '../mcp/assistant_mcp_section.dart';
import '../skills/assistant_skills_section.dart';
import 'assistant_behavior_templates_section.dart';
import 'assistant_context_policy_section.dart';
import 'assistant_model_sheet.dart';

/// 巧月助手新增 / 编辑页：四分区结构（身份、行为、记忆与上下文策略、模型与能力），
/// 含底部浮动保存条与未保存离开确认。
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
  final _identityController = TextEditingController();
  final _personaController = TextEditingController();
  final _styleOverrideController = TextEditingController();
  final _promptController = TextEditingController();

  String _initialName = '';
  String _initialAvatar = '';
  String _initialBio = '';
  String _initialIdentity = '';
  String _initialPersona = '';
  String _initialStyleOverride = '';
  String _initialPrompt = '';
  ModelSelection? _initialModel;
  Set<String> _initialMcpIds = const {};
  Set<String> _initialSkillIds = const {};
  MemoryScope _initialMemoryScope = MemoryScope.disabled;
  AssistantContextPolicy _initialContextPolicy =
      AssistantContextPolicy.fromLegacyScope(MemoryScope.disabled);
  bool _initialAutoConsolidationIsLegacyDefault = true;
  bool _initialGenerativeUiEnabled = true;
  AssistantBehaviorTemplateConfig _initialBehaviorTemplateConfig =
      AssistantBehaviorTemplateConfig.inherited;
  bool _initialWritingBlockEnabled = true;

  ModelSelection? _defaultModel;
  Set<String> _mcpServerIds = {};
  Set<String> _skillIds = {};
  MemoryScope _memoryScope = MemoryScope.disabled;
  AssistantContextPolicy _contextPolicy =
      AssistantContextPolicy.fromLegacyScope(MemoryScope.disabled);
  bool _autoConsolidationIsLegacyDefault = true;
  bool _generativeUiEnabled = true;
  AssistantBehaviorTemplateConfig _behaviorTemplateConfig =
      AssistantBehaviorTemplateConfig.inherited;
  bool _writingBlockEnabled = true;
  bool _clearDefaultModel = false;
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
    if (_identityController.text != _initialIdentity) count++;
    if (_personaController.text != _initialPersona) count++;
    if (_styleOverrideController.text != _initialStyleOverride) count++;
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
    _nameController.dispose();
    _avatarController.dispose();
    _bioController.dispose();
    _identityController.dispose();
    _personaController.dispose();
    _styleOverrideController.dispose();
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
      setState(() {
        _initialName = assistant.name;
        _initialAvatar = assistant.avatar ?? '';
        _initialBio = assistant.bio;
        _initialIdentity = assistant.identity;
        _initialPersona = assistant.persona;
        _initialStyleOverride = assistant.styleOverride ?? '';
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
        _identityController.text = _initialIdentity;
        _personaController.text = _initialPersona;
        _styleOverrideController.text = _initialStyleOverride;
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
    setState(() {
      _nameController.text = _initialName;
      _avatarController.text = _initialAvatar;
      _bioController.text = _initialBio;
      _identityController.text = _initialIdentity;
      _personaController.text = _initialPersona;
      _styleOverrideController.text = _initialStyleOverride;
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
    });
  }

  void _onMemoryAccessScopeChanged(MemoryAccessScope access) {
    final previous =
        _contextPolicy.memoryReadScope ??
        MemoryAccessScope.fromLegacy(_memoryScope);
    final nextProactive = access == MemoryAccessScope.none
        ? false
        : (previous == MemoryAccessScope.none
              ? true
              : _contextPolicy.proactiveInjectionEnabled);
    // 仅在由旧版单列 disabled 兼容默认切换至开启时解除默认关闭，绝不覆盖用户显式设置的关闭覆盖。
    final clearLegacyAutoConsolidation =
        _autoConsolidationIsLegacyDefault &&
        previous == MemoryAccessScope.none &&
        access != MemoryAccessScope.none &&
        _contextPolicy.autoConsolidationEnabled == false;
    setState(() {
      _memoryScope = access.toLegacy();
      if (clearLegacyAutoConsolidation) {
        _autoConsolidationIsLegacyDefault = false;
      }
      _contextPolicy = _contextPolicy.copyWith(
        memoryReadScope: access,
        memoryWriteScope: access,
        proactiveInjectionEnabled: nextProactive,
        clearAutoConsolidationEnabled: clearLegacyAutoConsolidation,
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
    final styleText = _styleOverrideController.text.trim();
    try {
      if (_isNew) {
        await controller.createAssistant(
          name: _nameController.text,
          avatar: avatarText.isEmpty ? null : avatarText,
          bio: _bioController.text,
          identity: _identityController.text,
          persona: _personaController.text,
          styleOverride: styleText.isEmpty ? null : styleText,
          systemPrompt: _promptController.text,
          defaultModelSelection: _defaultModel,
          mcpServerIds: _mcpServerIds,
          skillIds: _skillIds,
          memoryScope: _memoryScope,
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
          identity: _identityController.text,
          persona: _personaController.text,
          styleOverride: styleText.isEmpty ? null : styleText,
          clearStyleOverride: styleText.isEmpty,
          systemPrompt: _promptController.text,
          defaultModelSelection: _defaultModel,
          clearDefaultModel: _clearDefaultModel,
          mcpServerIds: _mcpServerIds,
          skillIds: _skillIds,
          memoryScope: _memoryScope,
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

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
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
                      const QiaoyueSectionHeader(title: '身份'),
                      const SizedBox(height: 8),
                      const QiaoyueFieldLabel('名称', requiredField: true),
                      TextFormField(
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
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          SizedBox(
                            width: 108,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                const QiaoyueFieldLabel('单字标识'),
                                TextFormField(
                                  key: const ValueKey('assistant-avatar'),
                                  controller: _avatarController,
                                  maxLength: 2,
                                  onChanged: (_) => setState(() {}),
                                  decoration: const InputDecoration(
                                    hintText: '如 码',
                                    counterText: '',
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                const QiaoyueFieldLabel('简介'),
                                TextFormField(
                                  key: const ValueKey('assistant-bio'),
                                  controller: _bioController,
                                  onChanged: (_) => setState(() {}),
                                  decoration: const InputDecoration(
                                    hintText: '一句话说明适用场景',
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      const QiaoyueFieldLabel('身份说明'),
                      TextFormField(
                        key: const ValueKey('assistant-identity'),
                        controller: _identityController,
                        minLines: 2,
                        maxLines: 4,
                        onChanged: (_) => setState(() {}),
                        decoration: const InputDecoration(
                          hintText: '助手角色定位，切换底层模型时保持一致',
                        ),
                      ),
                      const SizedBox(height: 20),
                      const QiaoyueSectionHeader(title: '行为与风格'),
                      const SizedBox(height: 8),
                      const QiaoyueFieldLabel('人格特征'),
                      TextFormField(
                        key: const ValueKey('assistant-persona'),
                        controller: _personaController,
                        minLines: 2,
                        maxLines: 5,
                        onChanged: (_) => setState(() {}),
                        decoration: const InputDecoration(
                          hintText: '性格特质、思考方式与协作边界',
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          const Expanded(child: QiaoyueFieldLabel('交流风格覆盖')),
                          Text(
                            _styleOverrideController.text.trim().isEmpty
                                ? '继承全局'
                                : '已覆盖',
                            style: TextStyle(fontSize: 12, color: qy.ink2),
                          ),
                          if (_styleOverrideController.text.trim().isNotEmpty)
                            TextButton(
                              onPressed: _saving
                                  ? null
                                  : () => setState(
                                      () => _styleOverrideController.clear(),
                                    ),
                              child: const Text('恢复继承'),
                            ),
                        ],
                      ),
                      TextFormField(
                        key: const ValueKey('assistant-style-override'),
                        controller: _styleOverrideController,
                        minLines: 1,
                        maxLines: 3,
                        onChanged: (_) => setState(() {}),
                        decoration: const InputDecoration(
                          hintText: '留空继承全局语气与详略设置',
                        ),
                      ),
                      const SizedBox(height: 12),
                      const QiaoyueFieldLabel('系统提示词'),
                      TextFormField(
                        key: const ValueKey('assistant-prompt'),
                        controller: _promptController,
                        minLines: 4,
                        maxLines: 12,
                        keyboardType: TextInputType.multiline,
                        onChanged: (_) => setState(() {}),
                        style: TextStyle(
                          fontSize: 14,
                          height: 22 / 14,
                          color: qy.ink,
                        ),
                        decoration: const InputDecoration(
                          hintText: '写给模型的角色与规则，随每次请求发送',
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '随每次请求发送给模型',
                              style: TextStyle(fontSize: 12, color: qy.ink2),
                            ),
                          ),
                          const SizedBox(width: 8),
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
                      const SizedBox(height: 20),
                      AssistantBehaviorTemplatesSection(
                        config: _behaviorTemplateConfig,
                        draftAssistant: Assistant(
                          id: widget.assistantId ?? 'draft',
                          name: _nameController.text.trim().isEmpty
                              ? defaultAssistantName
                              : _nameController.text.trim(),
                          avatar: _avatarController.text.trim().isEmpty
                              ? null
                              : _avatarController.text.trim(),
                          bio: _bioController.text,
                          identity: _identityController.text,
                          persona: _personaController.text,
                          styleOverride:
                              _styleOverrideController.text.trim().isEmpty
                              ? null
                              : _styleOverrideController.text.trim(),
                          systemPrompt: _promptController.text,
                          memoryScope: _memoryScope,
                          contextPolicy: _contextPolicy,
                          generativeUiEnabled: _generativeUiEnabled,
                          behaviorTemplateConfig:
                              _behaviorTemplateConfig.hasAnyCustomization
                              ? _behaviorTemplateConfig
                              : null,
                          writingBlockEnabled: _writingBlockEnabled,
                          createdAt: DateTime.now(),
                        ),
                        enabled: !_saving,
                        onChanged: (next) =>
                            setState(() => _behaviorTemplateConfig = next),
                      ),
                      const SizedBox(height: 20),
                      AssistantContextPolicySection(
                        memoryScope: _memoryScope,
                        policy: _contextPolicy,
                        enabled: !_saving,
                        onAccessScopeChanged: _onMemoryAccessScopeChanged,
                        onPolicyChanged: (next) => setState(() {
                          _contextPolicy = next;
                          _autoConsolidationIsLegacyDefault = false;
                          if (next.memoryReadScope != null) {
                            _memoryScope = next.memoryReadScope!.toLegacy();
                          }
                        }),
                      ),
                      const SizedBox(height: 20),
                      const QiaoyueSectionHeader(title: '模型与能力'),
                      const SizedBox(height: 8),
                      QiaoyueGroupedCard(
                        children: [
                          QiaoyueSettingsRow(
                            icon: QiaoyueIcons.cloud,
                            title: '默认模型',
                            subtitle: '会话没有单独选择时使用',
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
                                      maxWidth: 160,
                                    ),
                                    padding: const EdgeInsets.fromLTRB(
                                      10,
                                      4,
                                      6,
                                      4,
                                    ),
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
                          QiaoyueSettingsRow(
                            icon: QiaoyueIcons.widget,
                            title: '生成式 UI',
                            subtitle: _generativeUiEnabled ? '已开启' : '已关闭',
                            showChevron: false,
                            trailing: AppElasticSwitch(
                              key: const ValueKey(
                                'assistant-generative-ui-switch',
                              ),
                              value: _generativeUiEnabled,
                              onChanged: _saving
                                  ? null
                                  : (v) => setState(
                                      () => _generativeUiEnabled = v,
                                    ),
                            ),
                            onTap: _saving
                                ? null
                                : () => setState(
                                    () => _generativeUiEnabled =
                                        !_generativeUiEnabled,
                                  ),
                          ),
                          QiaoyueSettingsRow(
                            icon: QiaoyueIcons.writingBlock,
                            title: '可编辑文案块',
                            subtitle: _writingBlockEnabled
                                ? '起草独立成稿时提供原生可编辑块'
                                : '已关闭',
                            showChevron: false,
                            trailing: AppElasticSwitch(
                              key: const ValueKey(
                                'assistant-writing-block-switch',
                              ),
                              value: _writingBlockEnabled,
                              onChanged: _saving
                                  ? null
                                  : (v) => setState(
                                      () => _writingBlockEnabled = v,
                                    ),
                            ),
                            onTap: _saving
                                ? null
                                : () => setState(
                                    () => _writingBlockEnabled =
                                        !_writingBlockEnabled,
                                  ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      AssistantSkillsSection(
                        ids: _skillIds,
                        onChanged: _saving
                            ? null
                            : (ids) => setState(() => _skillIds = ids),
                      ),
                      const SizedBox(height: 20),
                      AssistantMcpSection(
                        serverIds: _mcpServerIds,
                        onChanged: _saving
                            ? null
                            : (ids) => setState(() => _mcpServerIds = ids),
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
}
