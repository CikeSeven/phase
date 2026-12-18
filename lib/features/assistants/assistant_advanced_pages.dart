import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/error/failure.dart';
import '../../core/router/settings_material_page.dart';
import '../../core/theme/app_control_style.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_empty_state.dart';
import '../../core/widgets/app_loading_indicator.dart';
import '../../core/widgets/app_scaffold.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/assistant.dart';
import '../../data/models/behavior_template_config.dart';
import '../../data/repositories/assistant_repository.dart';
import '../chat/chat_controller.dart';
import 'assistant_behavior_templates_section.dart';

/// 推入助手「自定义系统提示词」独立编辑页。
Future<void> openAssistantSystemPromptPage(
  BuildContext context, {
  required String assistantId,
}) => Navigator.of(context).push<void>(
  SettingsMaterialPage(
    child: AssistantSystemPromptPage(assistantId: assistantId),
  ).createRoute(context),
);

/// 推入助手「对话行为模板」独立子页。
Future<void> openAssistantBehaviorTemplatesPage(
  BuildContext context, {
  required String assistantId,
}) => Navigator.of(context).push<void>(
  SettingsMaterialPage(
    child: AssistantBehaviorTemplatesPage(assistantId: assistantId),
  ).createRoute(context),
);

/// 助手「自定义系统提示词」专注编辑页。
class AssistantSystemPromptPage extends ConsumerStatefulWidget {
  const AssistantSystemPromptPage({required this.assistantId, super.key});

  final String assistantId;

  @override
  ConsumerState<AssistantSystemPromptPage> createState() =>
      _AssistantSystemPromptPageState();
}

class _AssistantSystemPromptPageState
    extends ConsumerState<AssistantSystemPromptPage> {
  final _controller = TextEditingController();
  Assistant? _assistant;
  String _initialPrompt = '';
  bool _loading = true;
  bool _saving = false;
  String? _loadError;

  bool get _hasChanges => _controller.text != _initialPrompt;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _controller.dispose();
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
      setState(() {
        _assistant = assistant;
        _initialPrompt = assistant.systemPrompt;
        _controller.text = _initialPrompt;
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

  void _discard() => setState(() => _controller.text = _initialPrompt);

  Future<void> _confirmLeave() async {
    final leave = await showQiaoyueConfirmDialog(
      context: context,
      title: '放弃未保存的更改？',
      message: '已修改自定义系统提示词，离开后不会保存。',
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
    final assistant = _assistant;
    if (_saving || _loading || _loadError != null || assistant == null) return;
    FocusScope.of(context).unfocus();
    setState(() => _saving = true);
    try {
      await ref
          .read(chatControllerProvider.notifier)
          .updateAssistant(
            id: assistant.id,
            name: assistant.name,
            systemPrompt: _controller.text,
          );
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: const Text('已保存系统提示词')));
      Navigator.of(context).pop();
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '保存系统提示词失败。'),
          ),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return PopScope(
      canPop: _saving || !_hasChanges,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_saving && _hasChanges) {
          unawaited(_confirmLeave());
        }
      },
      child: AppScaffold(
        title: '自定义系统提示词',
        subtitle: _assistant?.name,
        actions: [
          if (!_loading && _loadError == null)
            IconButton(
              key: const ValueKey('save-system-prompt'),
              tooltip: _saving ? '正在保存' : '保存系统提示词',
              onPressed: _saving ? null : _save,
              icon: _saving
                  ? const AppLoadingIndicator.small(semanticsLabel: '正在保存')
                  : const QiaoyueIcon(QiaoyueIcons.confirm),
            ),
        ],
        bottomBar: !_loading && _loadError == null && _hasChanges
            ? QiaoyueSaveBar(
                dirtyCount: 1,
                saving: _saving,
                onDiscard: _discard,
                onSave: _saving ? null : _save,
              )
            : null,
        body: _loading
            ? const Center(child: AppLoadingIndicator())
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
            : SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        const Expanded(child: QiaoyueFieldLabel('追加系统提示词')),
                        Text(
                          '${_controller.text.length} 字',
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
                      controller: _controller,
                      enabled: !_saving,
                      minLines: 8,
                      maxLines: 20,
                      keyboardType: TextInputType.multiline,
                      onChanged: (_) => setState(() {}),
                      style: TextStyle(
                        fontSize: 14,
                        height: 22 / 14,
                        color: qy.ink,
                      ),
                      decoration: const InputDecoration(
                        hintText: '独立追加到稳定系统提示词，不覆盖行为模板',
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}

/// 助手「对话行为模板」子页：支持共享 / Chat / Agent 三槽位即时持久化与装配预览。
class AssistantBehaviorTemplatesPage extends ConsumerStatefulWidget {
  const AssistantBehaviorTemplatesPage({required this.assistantId, super.key});

  final String assistantId;

  @override
  ConsumerState<AssistantBehaviorTemplatesPage> createState() =>
      _AssistantBehaviorTemplatesPageState();
}

class _AssistantBehaviorTemplatesPageState
    extends ConsumerState<AssistantBehaviorTemplatesPage> {
  bool _saving = false;

  Future<void> _saveTemplates(
    Assistant assistant,
    AssistantBehaviorTemplateConfig next,
  ) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await ref
          .read(chatControllerProvider.notifier)
          .updateAssistant(
            id: assistant.id,
            name: assistant.name,
            systemPrompt: assistant.systemPrompt,
            behaviorTemplateConfig: next,
            clearBehaviorTemplateConfig: !next.hasAnyCustomization,
          );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '保存行为模板失败。'),
          ),
        );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final assistantsAsync = ref.watch(assistantsProvider);
    final assistant = assistantsAsync.value
        ?.where((a) => a.id == widget.assistantId)
        .firstOrNull;

    return AppScaffold(
      title: '对话行为模板',
      subtitle: assistant?.name,
      body: assistantsAsync.when(
        skipLoadingOnReload: true,
        loading: () => const Center(child: AppLoadingIndicator()),
        error: (error, _) => AppEmptyState(
          icon: QiaoyueIcons.error,
          title: '无法读取助手',
          message: error is Failure ? error.userMessage : '读取失败。',
        ),
        data: (_) {
          if (assistant == null) {
            return const AppEmptyState(
              icon: QiaoyueIcons.assistant,
              title: '助手已不存在',
              message: '返回助手列表查看其余助手。',
            );
          }
          final config =
              assistant.behaviorTemplateConfig ??
              AssistantBehaviorTemplateConfig.inherited;
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
            child: AssistantBehaviorTemplatesSection(
              config: config,
              draftAssistant: assistant,
              enabled: !_saving,
              onChanged: (next) => unawaited(_saveTemplates(assistant, next)),
            ),
          );
        },
      ),
    );
  }
}
