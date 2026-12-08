import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_elastic_switch.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/datasources/local/model_catalog_cache.dart';
import '../../../data/models/model_catalog.dart';
import '../../../data/models/profile_model.dart';
import 'model_budget_dialog.dart';

/// 巧月模型管理分区：单一分组卡片展示模型 ID、能力标签、上下文限制与启用开关。
class ProviderModelEditor extends StatefulWidget {
  const ProviderModelEditor({
    required this.presetId,
    required this.models,
    required this.enabled,
    required this.onAdd,
    required this.onModelChanged,
    required this.onRemove,
    super.key,
  });

  final String presetId;
  final List<ProfileModel> models;
  final bool enabled;
  final VoidCallback onAdd;
  final ValueChanged<ProfileModel> onModelChanged;
  final ValueChanged<ProfileModel> onRemove;

  @override
  State<ProviderModelEditor> createState() => _ProviderModelEditorState();
}

class _ProviderModelEditorState extends State<ProviderModelEditor> {
  final _searchController = TextEditingController();

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final query = _searchController.text.trim().toLowerCase();
    final models = widget.models
        .where((model) => model.id.toLowerCase().contains(query))
        .toList();
    final enabledCount = widget.models.where((model) => model.enabled).length;

    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
      sliver: SliverMainAxisGroup(
        slivers: [
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                QiaoyueSectionHeader(
                  title: '模型 · 启用 $enabledCount / ${widget.models.length}',
                  trailing: InkWell(
                    key: const ValueKey('add-provider-model'),
                    onTap: widget.enabled ? widget.onAdd : null,
                    borderRadius: BorderRadius.circular(8),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 2,
                      ),
                      child: Text(
                        '添加模型',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: widget.enabled ? qy.accent : qy.ink2,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                if (widget.models.length > 4 || query.isNotEmpty) ...[
                  QiaoyueSearchBar(
                    key: const ValueKey('provider-model-search'),
                    controller: _searchController,
                    hintText: '搜索模型 ID',
                    onChanged: (_) => setState(() {}),
                  ),
                  const SizedBox(height: 8),
                ],
              ],
            ),
          ),
          if (models.isEmpty)
            SliverToBoxAdapter(
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 20,
                ),
                decoration: BoxDecoration(
                  color: qy.surface,
                  borderRadius: AppRadius.panelAll,
                  border: Border.all(color: qy.line),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.models.isEmpty ? '暂无模型' : '没有匹配的模型',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                        color: qy.ink,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      widget.models.isEmpty
                          ? '点击上方「测试连接」拉取远端模型，或点击「添加模型」手动录入。'
                          : '换一个关键词，或清空搜索查看全部模型。',
                      style: TextStyle(fontSize: 13, color: qy.ink2),
                    ),
                    if (query.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      TextButton(
                        onPressed: widget.enabled
                            ? () => setState(_searchController.clear)
                            : null,
                        child: const Text('显示全部模型'),
                      ),
                    ],
                  ],
                ),
              ),
            )
          else
            SliverList.builder(
              itemCount: models.length,
              itemBuilder: (context, index) {
                final model = models[index];
                final isFirst = index == 0;
                final isLast = index == models.length - 1;
                final radius = BorderRadius.vertical(
                  top: isFirst ? AppRadius.panelAll.topLeft : Radius.zero,
                  bottom: isLast ? AppRadius.panelAll.bottomLeft : Radius.zero,
                );
                final side = BorderSide(color: qy.line);
                return DecoratedBox(
                  decoration: BoxDecoration(
                    color: qy.surface,
                    borderRadius: radius,
                    border: Border(
                      left: side,
                      right: side,
                      top: isFirst ? side : BorderSide.none,
                      bottom: isLast ? side : BorderSide.none,
                    ),
                  ),
                  child: ClipRRect(
                    borderRadius: radius,
                    child: Material(
                      type: MaterialType.transparency,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (!isFirst) const QiaoyueDashedDivider(),
                          _ModelRow(
                            key: ValueKey('provider-model-${model.id}'),
                            presetId: widget.presetId,
                            model: model,
                            enabled: widget.enabled,
                            onModelChanged: widget.onModelChanged,
                            onRemove: widget.onRemove,
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
              child: Text(
                '关闭的模型不会出现在模型选择里，也不会删除远端模型。',
                style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink2),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ModelRow extends ConsumerStatefulWidget {
  const _ModelRow({
    required this.presetId,
    required this.model,
    required this.enabled,
    required this.onModelChanged,
    required this.onRemove,
    super.key,
  });

  final String presetId;
  final ProfileModel model;
  final bool enabled;
  final ValueChanged<ProfileModel> onModelChanged;
  final ValueChanged<ProfileModel> onRemove;

  @override
  ConsumerState<_ModelRow> createState() => _ModelRowState();
}

class _ModelRowState extends ConsumerState<_ModelRow> {
  bool _editing = false;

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

  String _formatWindow(int? window, ModelCatalog? catalog) {
    final effective =
        window ??
        catalog?.lookup(widget.presetId, widget.model.id)?.contextWindow ??
        ModelCatalog.localDefaultWindow;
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
  Widget build(BuildContext context) {
    final qy = context.qy;
    final catalog = ref.watch(modelCatalogProvider).value;
    final model = widget.model;
    final windowLabel = _formatWindow(model.contextWindow, catalog);

    return ConstrainedBox(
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
                      if (model.supportsReasoning)
                        _MiniToggleTag(
                          label: '推理',
                          active: true,
                          enabled: false,
                          onTap: null,
                        ),
                      InkWell(
                        key: ValueKey('model-limits-${model.id}'),
                        onTap: widget.enabled ? _editLimits : null,
                        borderRadius: AppRadius.tagAll,
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 22),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: qy.tag,
                            borderRadius: AppRadius.tagAll,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  model.hasSamplingOrExtraOverrides
                                      ? '$windowLabel · 已调参'
                                      : windowLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: qy.ink3,
                                    fontFeatures:
                                        QiaoyueTypography.tabularFeatures,
                                  ),
                                ),
                              ),
                              if (widget.enabled) ...[
                                const SizedBox(width: 3),
                                Icon(
                                  LucideIcons.slidersHorizontal,
                                  size: 11,
                                  color: qy.ink2,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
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
              onPressed: widget.enabled ? () => widget.onRemove(model) : null,
              color: qy.ink2,
              icon: const Icon(LucideIcons.trash2, size: 17),
            ),
          ],
        ),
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
    return Semantics(
      button: onTap != null,
      selected: active,
      toggled: onTap != null ? active : null,
      enabled: enabled && onTap != null,
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: AppRadius.tagAll,
        child: Container(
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
        ),
      ),
    );
  }
}
