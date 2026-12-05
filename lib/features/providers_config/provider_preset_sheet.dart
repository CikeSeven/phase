import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../providers/presets/provider_preset.dart';
import 'provider_logo.dart';
import 'provider_ui.dart';

/// 从真实预设注册表中搜索并选择服务商（遵循 Set-Provider-Add.dc.html）。
class ProviderPresetSheet extends StatefulWidget {
  const ProviderPresetSheet({required this.selectedId, super.key});

  final String selectedId;

  @override
  State<ProviderPresetSheet> createState() => _ProviderPresetSheetState();
}

class _ProviderPresetSheetState extends State<ProviderPresetSheet> {
  final _searchController = TextEditingController();
  bool _closed = false;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final query = _searchController.text.trim().toLowerCase();
    final presets = providerPresets.where((preset) {
      return [
        preset.name,
        preset.id,
        preset.baseUrl,
        ProviderUi.protocolLabel(preset.protocol),
      ].any((value) => value.toLowerCase().contains(query));
    }).toList();

    return AppSheet(
      title: '新增服务商',
      titleTrailing: Text(
        '从预设开始',
        style: TextStyle(fontSize: 13, color: qy.ink2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          QiaoyueSearchBar(
            key: const ValueKey('preset-search'),
            controller: _searchController,
            hintText: '搜索预设',
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: presets.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '没有匹配的预设',
                          style: TextStyle(fontSize: 14, color: qy.ink2),
                        ),
                        const SizedBox(height: 8),
                        TextButton(
                          onPressed: () => setState(_searchController.clear),
                          child: const Text('显示全部预设'),
                        ),
                      ],
                    ),
                  )
                : ListView(
                    key: const ValueKey('preset-scroll'),
                    padding: const EdgeInsets.only(bottom: 16),
                    children: [
                      QiaoyueGroupedCard(
                        children: [
                          for (final preset in presets)
                            _buildPresetRow(context, preset),
                        ],
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildPresetRow(BuildContext context, ProviderPreset preset) {
    final qy = context.qy;
    final selected = preset.id == widget.selectedId;
    final subtitle = preset.baseUrl.isEmpty
        ? '任意 OpenAI 兼容接口'
        : '${ProviderUi.protocolLabel(preset.protocol)} · '
              '${preset.requiresApiKey ? '需要 API Key' : '无需 API Key'}';

    return QiaoyueSettingsRow(
      key: ValueKey('preset-${preset.id}'),
      leading: ProviderLogo(presetId: preset.id, size: 36, logoSize: 20),
      title: preset.name,
      subtitle: subtitle,
      trailing: selected
          ? Icon(LucideIcons.check, size: 18, color: qy.accent)
          : null,
      showChevron: !selected,
      onTap: () {
        if (_closed) return;
        _closed = true;
        Navigator.of(context).pop(preset);
      },
    );
  }
}
