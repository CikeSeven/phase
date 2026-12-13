import 'package:flutter/material.dart';

import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/profile_model.dart';
import 'provider_model_row.dart';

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

  /// 列表是只读快照。增删或修改模型时由调用方传入新列表。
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
  String _query = '';
  List<String>? _searchIds;
  List<int>? _matches;
  late int _enabledCount;

  @override
  void initState() {
    super.initState();
    _updateModels();
  }

  @override
  void didUpdateWidget(ProviderModelEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.models, widget.models)) {
      _updateModels(oldWidget.models);
    }
  }

  void _updateModels([List<ProfileModel> previous = const []]) {
    final models = widget.models;
    var idsChanged = _searchIds == null || previous.length != models.length;
    _enabledCount = 0;
    for (var i = 0; i < models.length; i++) {
      if (models[i].enabled) _enabledCount++;
      if (!idsChanged && models[i].id != previous[i].id) idsChanged = true;
    }
    // 开关和能力修改只替换模型对象，搜索结果仍指向当前快照的相同位置。
    if (idsChanged) {
      _searchIds = null;
      _filter();
    }
  }

  void _filter() {
    // 默认列表直接复用原始快照。只在首次搜索时规范化 ID，连续输入复用。
    if (_query.isEmpty) {
      _matches = null;
      return;
    }
    final ids = _searchIds ??= [
      for (final model in widget.models) model.id.toLowerCase(),
    ];
    _matches = [
      for (var i = 0; i < ids.length; i++)
        if (ids[i].contains(_query)) i,
    ];
  }

  void _onSearch(String text) {
    final query = text.trim().toLowerCase();
    setState(() {
      if (query == _query) return;
      _query = query;
      _filter();
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final models = widget.models;
    final matches = _matches;
    final count = matches?.length ?? models.length;

    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
      sliver: SliverMainAxisGroup(
        slivers: [
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                QiaoyueSectionHeader(
                  title: '模型 · 启用 $_enabledCount / ${widget.models.length}',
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
                if (widget.models.length > 4 || _query.isNotEmpty) ...[
                  QiaoyueSearchBar(
                    key: const ValueKey('provider-model-search'),
                    controller: _searchController,
                    hintText: '搜索模型 ID',
                    onChanged: _onSearch,
                  ),
                  const SizedBox(height: 8),
                ],
              ],
            ),
          ),
          if (count == 0)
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
                    if (_query.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      TextButton(
                        onPressed: widget.enabled
                            ? () {
                                _searchController.clear();
                                _onSearch('');
                              }
                            : null,
                        child: const Text('显示全部模型'),
                      ),
                    ],
                  ],
                ),
              ),
            )
          else
            DecoratedSliver(
              decoration: BoxDecoration(
                color: qy.surface,
                borderRadius: AppRadius.panelAll,
                border: Border.all(color: qy.line),
              ),
              sliver: SliverList.builder(
                itemCount: count,
                itemBuilder: (context, index) {
                  final model = models[matches?[index] ?? index];
                  return ProviderModelRow(
                    key: ValueKey('provider-model-${model.id}'),
                    showDivider: index > 0,
                    presetId: widget.presetId,
                    model: model,
                    enabled: widget.enabled,
                    onModelChanged: widget.onModelChanged,
                    onRemove: widget.onRemove,
                  );
                },
              ),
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
