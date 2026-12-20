import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_dialog.dart';
import '../../core/widgets/app_elastic_switch.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/datasources/local/model_catalog_cache.dart';
import '../../data/models/model_catalog.dart';
import '../../data/models/profile_model.dart';
import '../../data/models/reasoning_effort.dart';
import 'model_budget_dialog.dart';
import 'model_reasoning_dialog.dart';

/// 单行持有参数弹窗状态，模型修改交给编辑页。列表回收行时一并释放控件。
class ProviderModelRow extends StatefulWidget {
  const ProviderModelRow({
    required this.showDivider,
    required this.presetId,
    required this.model,
    required this.enabled,
    required this.onModelChanged,
    required this.onRemove,
    super.key,
  });

  final bool showDivider;
  final String presetId;
  final ProfileModel model;
  final bool enabled;
  final ValueChanged<ProfileModel> onModelChanged;
  final ValueChanged<ProfileModel> onRemove;

  @override
  State<ProviderModelRow> createState() => _ProviderModelRowState();
}

class _ProviderModelRowState extends State<ProviderModelRow> {
  bool _editing = false;

  Future<void> _editReasoningEfforts() async {
    if (_editing || !widget.enabled) return;
    _editing = true;
    try {
      final draft = await showAppDialog<ModelReasoningOverride>(
        context: context,
        builder: (context) => ModelReasoningDialog(
          presetId: widget.presetId,
          model: widget.model,
        ),
      );
      if (!mounted || !widget.enabled || draft == null) return;
      final model = widget.model;
      final next = draft.reasoningEfforts;
      final unchanged =
          (model.reasoningEfforts == null && next == null) ||
          (model.reasoningEfforts != null &&
              next != null &&
              sameReasoningEfforts(model.reasoningEfforts!, next));
      if (unchanged) return;
      widget.onModelChanged(
        model.withSettings(
          reasoningEfforts: next,
          clearReasoningEfforts: next == null,
        ),
      );
    } finally {
      _editing = false;
    }
  }

  Future<void> _editLimits() async {
    if (_editing || !widget.enabled) return;
    _editing = true;
    try {
      final draft = await showAppDialog<ModelBudgetOverride>(
        context: context,
        builder: (context) =>
            ModelBudgetDialog(presetId: widget.presetId, model: widget.model),
      );
      if (!mounted || !widget.enabled || draft == null) return;
      final model = widget.model;
      final extraUnchanged =
          jsonEncode(model.extraBody) == jsonEncode(draft.extraBody);
      if (model.contextWindow == draft.contextWindow &&
          model.maxOutputTokens == draft.maxOutputTokens &&
          model.temperature == draft.temperature &&
          model.topP == draft.topP &&
          extraUnchanged) {
        return;
      }
      widget.onModelChanged(
        model.withSettings(
          contextWindow: draft.contextWindow,
          clearContextWindow: draft.contextWindow == null,
          maxOutputTokens: draft.maxOutputTokens,
          clearMaxOutputTokens: draft.maxOutputTokens == null,
          temperature: draft.temperature,
          clearTemperature: draft.temperature == null,
          topP: draft.topP,
          clearTopP: draft.topP == null,
          extraBody: draft.extraBody,
          clearExtraBody: draft.extraBody == null,
        ),
      );
    } finally {
      _editing = false;
    }
  }

  // SliverList 更新委托时会再次请求所有可见行。复用未变化行的控件树，
  // Builder 自己订阅主题等继承依赖，事件始终通过 widget 读取最新回调。
  late Widget _content = Builder(builder: _buildContent);

  @override
  void didUpdateWidget(ProviderModelRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.model, oldWidget.model) ||
        widget.enabled != oldWidget.enabled ||
        widget.presetId != oldWidget.presetId ||
        widget.showDivider != oldWidget.showDivider) {
      _content = Builder(builder: _buildContent);
    }
  }

  @override
  Widget build(BuildContext context) => _content;

  Widget _buildContent(BuildContext context) {
    final qy = context.qy;
    final model = widget.model;
    return Material(
      type: MaterialType.transparency,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.showDivider) const QiaoyueDashedDivider(),
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Tooltip(
                          message: model.id,
                          child: Text(
                            model.id,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: QiaoyueTypography.mono(
                              fontSize: 14,
                              height: 20,
                              fontWeight: FontWeight.w500,
                              color: model.enabled ? qy.ink : qy.ink2,
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            _MiniToggleTag(
                              key: ValueKey('tools-${model.id}'),
                              label: '工具',
                              active: model.supportsTools,
                              enabled: widget.enabled,
                              onTap: () => widget.onModelChanged(
                                model.withSettings(
                                  supportsTools: !model.supportsTools,
                                ),
                              ),
                            ),
                            _MiniToggleTag(
                              key: ValueKey('images-${model.id}'),
                              label: '图片',
                              active: model.supportsImages,
                              enabled: widget.enabled,
                              onTap: () => widget.onModelChanged(
                                model.withSettings(
                                  supportsImages: !model.supportsImages,
                                ),
                              ),
                            ),
                            _MiniToggleTag(
                              key: ValueKey('audio-${model.id}'),
                              label: '音频',
                              active: model.supportsAudio,
                              enabled: widget.enabled,
                              onTap: () => widget.onModelChanged(
                                model.withSettings(
                                  supportsAudio: !model.supportsAudio,
                                ),
                              ),
                            ),
                            _MiniToggleTag(
                              key: ValueKey('video-${model.id}'),
                              label: '视频',
                              active: model.supportsVideo,
                              enabled: widget.enabled,
                              onTap: () => widget.onModelChanged(
                                model.withSettings(
                                  supportsVideo: !model.supportsVideo,
                                ),
                              ),
                            ),
                            _MiniToggleTag(
                              key: ValueKey('reasoning-${model.id}'),
                              label: '推理',
                              active: model.supportsReasoning,
                              enabled: widget.enabled,
                              onTap: () => widget.onModelChanged(
                                model.withSettings(
                                  supportsReasoning: !model.supportsReasoning,
                                ),
                              ),
                            ),
                            if (model.supportsReasoning)
                              _buildReasoningRangeButton(context),
                            _buildLimitsButton(context),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  AppElasticSwitch(
                    key: ValueKey('enabled-${model.id}'),
                    value: model.enabled,
                    onChanged: widget.enabled
                        ? (value) => widget.onModelChanged(
                            model.withSettings(enabled: value),
                          )
                        : null,
                  ),
                  IconButton(
                    key: ValueKey('remove-${model.id}'),
                    tooltip: '移除模型',
                    visualDensity: VisualDensity.compact,
                    onPressed: widget.enabled
                        ? () => widget.onRemove(model)
                        : null,
                    color: qy.ink2,
                    icon: const QiaoyueIcon(QiaoyueIcons.remove, size: 17),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildReasoningRangeButton(BuildContext context) {
    final model = widget.model;
    final qy = context.qy;
    return InkWell(
      key: ValueKey('model-reasoning-efforts-${model.id}'),
      onTap: widget.enabled ? _editReasoningEfforts : null,
      borderRadius: AppRadius.tagAll,
      child: Container(
        constraints: const BoxConstraints(minHeight: 22),
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: qy.tag,
          borderRadius: AppRadius.tagAll,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: _ReasoningRangeLabel(
                presetId: widget.presetId,
                model: model,
              ),
            ),
            if (widget.enabled) ...[
              const SizedBox(width: 3),
              QiaoyueIcon(QiaoyueIcons.reasoning, size: 11, color: qy.ink2),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildLimitsButton(BuildContext context) {
    final model = widget.model;
    final qy = context.qy;
    return InkWell(
      key: ValueKey('model-limits-${model.id}'),
      onTap: widget.enabled ? _editLimits : null,
      borderRadius: AppRadius.tagAll,
      child: Container(
        constraints: const BoxConstraints(minHeight: 22),
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: qy.tag,
          borderRadius: AppRadius.tagAll,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: _WindowLabel(presetId: widget.presetId, model: model),
            ),
            if (widget.enabled) ...[
              const SizedBox(width: 3),
              QiaoyueIcon(QiaoyueIcons.modelParams, size: 11, color: qy.ink2),
            ],
          ],
        ),
      ),
    );
  }
}

class _ReasoningRangeLabel extends ConsumerWidget {
  const _ReasoningRangeLabel({required this.presetId, required this.model});

  final String presetId;
  final ProfileModel model;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // 自定义范围不订阅目录；跟随目录时仅在摘要变化时重绘。
    final summary = model.hasCustomReasoningEfforts
        ? formatReasoningEffortsSummary(model.effectiveReasoningEfforts())
        : ref.watch<String>(
            modelCatalogProvider.select((catalog) {
              final catalogEfforts = catalog.value?.lookupReasoningEfforts(
                presetId,
                model.id,
              );
              return formatReasoningEffortsSummary(
                model.effectiveReasoningEfforts(catalogEfforts: catalogEfforts),
              );
            }),
          );
    return Text(
      summary,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 11, color: context.qy.ink3),
    );
  }
}

class _WindowLabel extends ConsumerWidget {
  const _WindowLabel({required this.presetId, required this.model});

  final String presetId;
  final ProfileModel model;

  String _formatWindow(int effective) {
    if (effective >= 1000000) {
      final m = effective / 1000000;
      return '${m == m.roundToDouble() ? m.round() : m.toStringAsFixed(1)}M 上下文';
    }
    if (effective >= 1000) {
      return '${(effective / 1000).round()}K 上下文';
    }
    return '$effective 上下文';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // 手填窗口不订阅目录。异步加载或刷新只更新窗口实际变化的文字。
    final window =
        model.contextWindow ??
        ref.watch<int>(
          modelCatalogProvider.select(
            (catalog) =>
                catalog.value?.lookup(presetId, model.id)?.contextWindow ??
                ModelCatalog.localDefaultWindow,
          ),
        );
    final label = _formatWindow(window);
    return Text(
      model.hasSamplingOrExtraOverrides ? '$label · 已调参' : label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 11,
        color: context.qy.ink3,
        fontFeatures: QiaoyueTypography.tabularFeatures,
      ),
    );
  }
}

class _MiniToggleTag extends StatelessWidget {
  const _MiniToggleTag({
    required this.label,
    required this.active,
    required this.enabled,
    required this.onTap,
    super.key,
  });

  final String label;
  final bool active;
  final bool enabled;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final tag = Container(
      constraints: const BoxConstraints(minHeight: 22),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: active ? qy.tag : Colors.transparent,
        borderRadius: AppRadius.tagAll,
        border: active ? null : Border.all(color: qy.line),
      ),
      alignment: Alignment.center,
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: active ? FontWeight.w500 : FontWeight.w400,
          color: active ? qy.ink3 : qy.ink2.withValues(alpha: 0.7),
        ),
      ),
    );
    return Semantics(
      button: onTap != null,
      selected: active,
      toggled: onTap != null ? active : null,
      enabled: enabled && onTap != null,
      child: onTap == null
          ? tag
          : InkWell(
              onTap: enabled ? onTap : null,
              borderRadius: AppRadius.tagAll,
              child: tag,
            ),
    );
  }
}
