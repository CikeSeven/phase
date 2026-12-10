import 'package:flutter/material.dart';

import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/utils/id.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_elastic_switch.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/provider_gateway.dart';
import '../../core/widgets/icons/icons.dart';

/// 多 API Key 管理底板的编辑结果（未落盘的密钥只留在内存，由上层安全写入）。
class ProviderApiKeysDraftResult {
  const ProviderApiKeysDraftResult({
    required this.apiKeys,
    required this.activeApiKeyId,
    required this.rotationMode,
    required this.pendingSecrets,
    required this.removedKeyIds,
  });

  final List<ProviderApiKeyMeta> apiKeys;
  final String? activeApiKeyId;
  final ApiKeyRotationMode rotationMode;
  final Map<String, String> pendingSecrets;
  final Set<String> removedKeyIds;
}

/// 服务商多 API Key 管理底板：支持显式切换、顺序轮询、启停与增删。
class ProviderApiKeysSheet extends StatefulWidget {
  const ProviderApiKeysSheet({
    required this.initialKeys,
    required this.initialActiveKeyId,
    required this.initialRotationMode,
    required this.initialPendingSecrets,
    this.legacyApiKey,
    super.key,
  });

  final List<ProviderApiKeyMeta> initialKeys;
  final String? initialActiveKeyId;
  final ApiKeyRotationMode initialRotationMode;
  final Map<String, String> initialPendingSecrets;

  /// 单 Key 模式下已有的密钥；用于池为空时一键迁移为第 1 把密钥。
  final String? legacyApiKey;

  @override
  State<ProviderApiKeysSheet> createState() => _ProviderApiKeysSheetState();
}

class _ProviderApiKeysSheetState extends State<ProviderApiKeysSheet> {
  late List<ProviderApiKeyMeta> _keys = List.of(widget.initialKeys);
  late String? _activeKeyId = widget.initialActiveKeyId;
  late ApiKeyRotationMode _rotationMode = widget.initialRotationMode;
  late final Map<String, String> _pendingSecrets = Map.of(
    widget.initialPendingSecrets,
  );
  final Set<String> _removedKeyIds = {};

  void _ensureValidActiveKey() {
    final enabled = _keys.where((k) => k.enabled).toList();
    if (enabled.isEmpty) {
      _activeKeyId = null;
      return;
    }
    if (_activeKeyId == null || !enabled.any((k) => k.id == _activeKeyId)) {
      _activeKeyId = enabled.first.id;
    }
  }

  void _importLegacyKey() {
    final legacy = widget.legacyApiKey?.trim() ?? '';
    if (legacy.isEmpty) return;
    final id = generateId();
    setState(() {
      _keys = [
        ProviderApiKeyMeta(
          id: id,
          label: '主密钥',
          enabled: true,
          hint: ProviderApiKeyMeta.maskHint(legacy),
        ),
        ..._keys,
      ];
      _pendingSecrets[id] = legacy;
      _activeKeyId ??= id;
      _ensureValidActiveKey();
    });
  }

  Future<void> _addOrEditKey([ProviderApiKeyMeta? existing]) async {
    final result = await showAppDialog<({String label, String secret})>(
      context: context,
      builder: (context) => _ApiKeyEntryDialog(existing: existing),
    );
    if (result == null || !mounted) return;
    setState(() {
      if (existing == null) {
        final id = generateId();
        final secret = result.secret.trim();
        _keys = [
          ..._keys,
          ProviderApiKeyMeta(
            id: id,
            label: result.label.trim(),
            enabled: true,
            hint: ProviderApiKeyMeta.maskHint(secret),
          ),
        ];
        _pendingSecrets[id] = secret;
        _activeKeyId ??= id;
      } else {
        final secret = result.secret.trim();
        final updated = existing.copyWith(
          label: result.label.trim(),
          hint: secret.isNotEmpty
              ? ProviderApiKeyMeta.maskHint(secret)
              : existing.hint,
        );
        _keys = [
          for (final item in _keys)
            if (item.id == existing.id) updated else item,
        ];
        if (secret.isNotEmpty) {
          _pendingSecrets[existing.id] = secret;
        }
      }
      _ensureValidActiveKey();
    });
  }

  void _removeKey(ProviderApiKeyMeta key) {
    setState(() {
      _keys = _keys.where((item) => item.id != key.id).toList();
      _pendingSecrets.remove(key.id);
      _removedKeyIds.add(key.id);
      _ensureValidActiveKey();
    });
  }

  void _submit() {
    _ensureValidActiveKey();
    Navigator.of(context).pop(
      ProviderApiKeysDraftResult(
        apiKeys: List.unmodifiable(_keys),
        activeApiKeyId: _activeKeyId,
        rotationMode: _rotationMode,
        pendingSecrets: Map.unmodifiable(_pendingSecrets),
        removedKeyIds: Set.unmodifiable(_removedKeyIds),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final canImportLegacy =
        _keys.isEmpty && (widget.legacyApiKey?.trim().isNotEmpty ?? false);

    return AppSheet(
      title: '多 API Key',
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          QiaoyueSegmentedControl<ApiKeyRotationMode>(
            key: const ValueKey('provider-key-rotation-mode'),
            value: _rotationMode,
            options: const [
              (value: ApiKeyRotationMode.manual, label: '手动指定'),
              (value: ApiKeyRotationMode.roundRobin, label: '顺序轮询'),
            ],
            onChanged: (value) => setState(() => _rotationMode = value),
          ),
          const SizedBox(height: 12),
          Flexible(
            child: _keys.isEmpty
                ? Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          '当前使用单密钥模式。添加多把密钥后可显式切换，或开启顺序轮询与限流自动切钥。',
                          style: TextStyle(
                            fontSize: 13,
                            height: 20 / 13,
                            color: qy.ink2,
                          ),
                        ),
                        if (canImportLegacy) ...[
                          const SizedBox(height: 12),
                          OutlinedButton.icon(
                            key: const ValueKey('import-legacy-api-key'),
                            style: AppControlStyle.secondaryOutlined(
                              context,
                              compact: true,
                            ),
                            onPressed: _importLegacyKey,
                            icon: const QiaoyueIcon(
                              QiaoyueIcons.importIn,
                              size: 15,
                            ),
                            label: const Text('导入当前单密钥作为第 1 把'),
                          ),
                        ],
                      ],
                    ),
                  )
                : ListView(
                    shrinkWrap: true,
                    children: [
                      QiaoyueGroupedCard(
                        children: [
                          for (var i = 0; i < _keys.length; i++)
                            _ApiKeyRow(
                              key: ValueKey('pool-key-${_keys[i].id}'),
                              index: i,
                              meta: _keys[i],
                              selected:
                                  _rotationMode == ApiKeyRotationMode.manual &&
                                  _keys[i].id == _activeKeyId,
                              selectable:
                                  _rotationMode == ApiKeyRotationMode.manual &&
                                  _keys[i].enabled,
                              onSelect: () =>
                                  setState(() => _activeKeyId = _keys[i].id),
                              onToggleEnabled: (enabled) => setState(() {
                                _keys = [
                                  for (final item in _keys)
                                    if (item.id == _keys[i].id)
                                      item.copyWith(enabled: enabled)
                                    else
                                      item,
                                ];
                                _ensureValidActiveKey();
                              }),
                              onEdit: () => _addOrEditKey(_keys[i]),
                              onDelete: () => _removeKey(_keys[i]),
                            ),
                        ],
                      ),
                    ],
                  ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  key: const ValueKey('add-pool-api-key'),
                  style: AppControlStyle.secondaryOutlined(context),
                  onPressed: () => _addOrEditKey(),
                  icon: const QiaoyueIcon(QiaoyueIcons.add, size: 16),
                  label: const Text('添加密钥'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton(
                  key: const ValueKey('save-pool-api-keys'),
                  style: AppControlStyle.inkPrimary(context),
                  onPressed: _submit,
                  child: const Text('应用'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ApiKeyRow extends StatelessWidget {
  const _ApiKeyRow({
    required this.index,
    required this.meta,
    required this.selected,
    required this.selectable,
    required this.onSelect,
    required this.onToggleEnabled,
    required this.onEdit,
    required this.onDelete,
    super.key,
  });

  final int index;
  final ProviderApiKeyMeta meta;
  final bool selected;
  final bool selectable;
  final VoidCallback onSelect;
  final ValueChanged<bool> onToggleEnabled;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final title = meta.label.isEmpty ? '密钥 #${index + 1}' : meta.label;
    return InkWell(
      onTap: selectable ? onSelect : null,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
        child: Row(
          children: [
            if (selectable || selected) ...[
              QiaoyueIcon(
                selected ? QiaoyueIcons.radioOn : QiaoyueIcons.radioOff,
                size: 18,
                color: selected ? qy.accent : qy.outline,
              ),
              const SizedBox(width: 10),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w500,
                      color: meta.enabled ? qy.ink : qy.ink2,
                    ),
                  ),
                  if (meta.hint != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      meta.hint!,
                      style: QiaoyueTypography.mono(
                        fontSize: 12,
                        height: 17,
                        color: qy.ink2,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            AppElasticSwitch(value: meta.enabled, onChanged: onToggleEnabled),
            IconButton(
              tooltip: '编辑密钥',
              visualDensity: VisualDensity.compact,
              onPressed: onEdit,
              icon: QiaoyueIcon(QiaoyueIcons.edit, size: 16, color: qy.ink2),
            ),
            IconButton(
              tooltip: '删除密钥',
              visualDensity: VisualDensity.compact,
              onPressed: onDelete,
              icon: QiaoyueIcon(QiaoyueIcons.delete, size: 16, color: qy.ink2),
            ),
          ],
        ),
      ),
    );
  }
}

class _ApiKeyEntryDialog extends StatefulWidget {
  const _ApiKeyEntryDialog({this.existing});

  final ProviderApiKeyMeta? existing;

  @override
  State<_ApiKeyEntryDialog> createState() => _ApiKeyEntryDialogState();
}

class _ApiKeyEntryDialogState extends State<_ApiKeyEntryDialog> {
  late final _labelController = TextEditingController(
    text: widget.existing?.label ?? '',
  );
  final _secretController = TextEditingController();
  bool _visible = false;
  String? _error;

  @override
  void dispose() {
    _labelController.dispose();
    _secretController.dispose();
    super.dispose();
  }

  void _save() {
    final secret = _secretController.text.trim();
    if (widget.existing == null && secret.isEmpty) {
      setState(() => _error = '填写 API Key');
      return;
    }
    if (secret.contains('\r') || secret.contains('\n')) {
      setState(() => _error = 'API Key 不能包含换行');
      return;
    }
    Navigator.of(context).pop((label: _labelController.text, secret: secret));
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final editing = widget.existing != null;
    return AppDialog(
      title: editing ? '编辑密钥' : '添加 API Key',
      icon: QiaoyueIcons.key,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const QiaoyueFieldLabel('备注名称'),
          TextField(
            key: const ValueKey('pool-key-label-input'),
            controller: _labelController,
            decoration: const InputDecoration(hintText: '可选，如：主力 Key / 备用 1'),
            textInputAction: TextInputAction.next,
          ),
          const SizedBox(height: 14),
          QiaoyueFieldLabel('API Key', requiredField: !editing),
          TextField(
            key: const ValueKey('pool-key-secret-input'),
            controller: _secretController,
            obscureText: !_visible,
            autocorrect: false,
            enableSuggestions: false,
            style: QiaoyueTypography.mono(
              fontSize: 14,
              height: 22,
              color: qy.ink,
            ),
            decoration: InputDecoration(
              hintText: editing ? '留空保留原密钥' : 'sk-...',
              suffixIcon: IconButton(
                tooltip: _visible ? '隐藏密钥' : '显示密钥',
                onPressed: () => setState(() => _visible = !_visible),
                icon: QiaoyueAnimatedIcon.trigger(
                  QiaoyueMotions.blink,
                  trigger: _visible,
                  icon: _visible ? QiaoyueIcons.hide : QiaoyueIcons.preview,
                  size: 18,
                  color: qy.ink2,
                ),
              ),
            ),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            onSubmitted: (_) => _save(),
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            QiaoyueFieldError(_error!),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('confirm-pool-key'),
          onPressed: _save,
          child: Text(editing ? '保存' : '添加'),
        ),
      ],
    );
  }
}
