import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_option_sheet.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/qiaoyue_motion.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/model_selection.dart';
import '../../../data/models/profile_model.dart';
import '../../../data/models/provider_profile.dart';
import '../../../data/models/reasoning_effort.dart';
import '../../data/repositories/provider_profile_repository.dart';

/// 选择助手的默认模型（含服务商与推理等级）；返回 null 表示取消。
///
/// 传入 [onClear] 且当前已设默认模型时，顶栏右侧提供「跟随当前」快捷清除入口。
Future<ModelSelection?> showAssistantModelSheet(
  BuildContext context, {
  required ModelSelection? current,
  VoidCallback? onClear,
}) {
  return showAppOptionSheet<ModelSelection>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (context) =>
        _AssistantModelSheet(current: current, onClear: onClear),
  );
}

class _AssistantModelSheet extends ConsumerStatefulWidget {
  const _AssistantModelSheet({this.current, this.onClear});

  final ModelSelection? current;
  final VoidCallback? onClear;

  @override
  ConsumerState<_AssistantModelSheet> createState() =>
      _AssistantModelSheetState();
}

class _AssistantModelSheetState extends ConsumerState<_AssistantModelSheet> {
  final _searchController = TextEditingController();
  var _query = '';
  late ReasoningEffort _effort =
      widget.current?.reasoningEffort ?? ReasoningEffort.off;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<({ProviderProfile profile, ProfileModel model})> _options(
    List<ProviderProfile> profiles,
  ) {
    final query = _query.trim().toLowerCase();
    return [
      for (final profile in profiles)
        for (final model in profile.enabledModels)
          if (query.isEmpty ||
              model.id.toLowerCase().contains(query) ||
              model.label.toLowerCase().contains(query) ||
              profile.name.toLowerCase().contains(query))
            (profile: profile, model: model),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final profiles = ref.watch(providerProfilesProvider).value ?? const [];
    final options = _options(profiles);

    return AppSheet(
      title: '默认模型',
      subtitle: '会话未单独选择模型时使用它',
      titleTrailing: widget.current != null && widget.onClear != null
          ? TextButton(
              key: const ValueKey('clear-default-model'),
              onPressed: () {
                Navigator.of(context).pop();
                widget.onClear!();
              },
              style: TextButton.styleFrom(
                foregroundColor: qy.accent,
                minimumSize: const Size(44, 36),
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              child: const Text('跟随当前'),
            )
          : null,
      footer: _EffortRow(
        effort: _effort,
        onChanged: (effort) => setState(() => _effort = effort),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          QiaoyueSearchBar(
            key: const ValueKey('assistant-model-search'),
            controller: _searchController,
            hintText: '搜索模型名或服务商',
            onChanged: (value) => setState(() => _query = value),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: options.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        '没有可选的模型，先在「服务商与模型」中启用模型。',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 13.5, color: qy.ink2),
                      ),
                    ),
                  )
                : ListView.builder(
                    key: const ValueKey('assistant-model-options'),
                    padding: const EdgeInsets.only(bottom: 12),
                    itemCount: options.length,
                    itemBuilder: (context, index) {
                      final option = options[index];
                      final isFirst = index == 0;
                      final isLast = index == options.length - 1;
                      return Container(
                        decoration: BoxDecoration(
                          color: qy.surface,
                          borderRadius: BorderRadius.vertical(
                            top: isFirst
                                ? const Radius.circular(14)
                                : Radius.zero,
                            bottom: isLast
                                ? const Radius.circular(14)
                                : Radius.zero,
                          ),
                          border: Border(
                            top: isFirst
                                ? BorderSide(color: qy.line)
                                : BorderSide.none,
                            left: BorderSide(color: qy.line),
                            right: BorderSide(color: qy.line),
                            bottom: isLast
                                ? BorderSide(color: qy.line)
                                : BorderSide.none,
                          ),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (!isFirst)
                              Divider(
                                height: 1,
                                thickness: 1,
                                indent: 16,
                                color: qy.line,
                              ),
                            _ModelOption(
                              profile: option.profile,
                              model: option.model,
                              selected:
                                  widget.current?.profileId ==
                                      option.profile.id &&
                                  widget.current?.modelId == option.model.id,
                              onTap: () => Navigator.of(context).pop(
                                ModelSelection(
                                  profileId: option.profile.id,
                                  modelId: option.model.id,
                                  reasoningEffort: _effort,
                                  temperature: widget.current?.temperature,
                                  maxOutputTokens:
                                      widget.current?.maxOutputTokens,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _ModelOption extends StatelessWidget {
  const _ModelOption({
    required this.profile,
    required this.model,
    required this.selected,
    required this.onTap,
  });

  final ProviderProfile profile;
  final ProfileModel model;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Semantics(
      button: true,
      selected: selected,
      label: '${profile.name} ${model.label}',
      child: QiaoyueSettingsRow(
        key: ValueKey('assistant-model-${profile.id}-${model.id}'),
        title: model.label,
        subtitle: profile.name,
        trailing: QiaoyueBounceCheck(selected: selected, color: qy.accent),
        showChevron: false,
        onTap: onTap,
      ),
    );
  }
}

class _EffortRow extends StatelessWidget {
  const _EffortRow({required this.effort, required this.onChanged});

  final ReasoningEffort effort;
  final ValueChanged<ReasoningEffort> onChanged;

  @override
  Widget build(BuildContext context) {
    const levels = [ReasoningEffort.off, ...ReasoningEffort.levels];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const QiaoyueFieldLabel('推理等级'),
        QiaoyueSegmentedControl<ReasoningEffort>(
          value: effort,
          options: [
            for (final value in levels) (value: value, label: value.label),
          ],
          onChanged: onChanged,
        ),
      ],
    );
  }
}
