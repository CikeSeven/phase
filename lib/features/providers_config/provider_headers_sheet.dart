import 'package:flutter/material.dart';

import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/utils/id.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/provider_gateway.dart';
import '../../core/widgets/icons/icons.dart';

/// 自定义加密请求头的编辑草稿结果；头值密文仅随内存返回，由上层写入 SecureKeyStorage。
class ProviderHeadersDraftResult {
  const ProviderHeadersDraftResult({
    required this.headers,
    required this.pendingSecrets,
    required this.removedSecretRefs,
  });

  final List<ProviderHeaderMeta> headers;
  final Map<String, String> pendingSecrets;
  final Set<String> removedSecretRefs;
}

/// 服务商自定义加密请求头管理底板。
class ProviderHeadersSheet extends StatefulWidget {
  const ProviderHeadersSheet({
    required this.initialHeaders,
    required this.initialPendingSecrets,
    super.key,
  });

  final List<ProviderHeaderMeta> initialHeaders;
  final Map<String, String> initialPendingSecrets;

  @override
  State<ProviderHeadersSheet> createState() => _ProviderHeadersSheetState();
}

class _ProviderHeadersSheetState extends State<ProviderHeadersSheet> {
  late List<ProviderHeaderMeta> _headers = List.of(widget.initialHeaders);
  late final Map<String, String> _pendingSecrets = Map.of(
    widget.initialPendingSecrets,
  );
  final Set<String> _removedRefs = {};

  Future<void> _addOrEdit([ProviderHeaderMeta? existing]) async {
    final result = await showAppDialog<({String name, String value})>(
      context: context,
      builder: (context) => _HeaderEntryDialog(
        existing: existing,
        existingNames: {
          for (final item in _headers)
            if (existing == null || item.id != existing.id)
              item.name.toLowerCase(),
        },
      ),
    );
    if (result == null || !mounted) return;
    setState(() {
      final name = result.name.trim();
      final value = result.value;
      if (existing == null) {
        final refId = generateId();
        _headers = [
          ..._headers,
          ProviderHeaderMeta(id: generateId(), name: name, secretRef: refId),
        ];
        _pendingSecrets[refId] = value;
      } else {
        if (value.isNotEmpty) {
          final nextRef = generateId();
          _pendingSecrets.remove(existing.secretRef);
          _removedRefs.add(existing.secretRef);
          _pendingSecrets[nextRef] = value;
          final updated = existing.copyWith(name: name, secretRef: nextRef);
          _headers = [
            for (final item in _headers)
              if (item.id == existing.id) updated else item,
          ];
        } else {
          final updated = existing.copyWith(name: name);
          _headers = [
            for (final item in _headers)
              if (item.id == existing.id) updated else item,
          ];
        }
      }
    });
  }

  void _remove(ProviderHeaderMeta item) {
    setState(() {
      _headers = _headers.where((entry) => entry.id != item.id).toList();
      _pendingSecrets.remove(item.secretRef);
      _removedRefs.add(item.secretRef);
    });
  }

  void _submit() {
    Navigator.of(context).pop(
      ProviderHeadersDraftResult(
        headers: List.unmodifiable(_headers),
        pendingSecrets: Map.unmodifiable(_pendingSecrets),
        removedSecretRefs: Set.unmodifiable(_removedRefs),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return AppSheet(
      title: '自定义请求头',
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(
            child: _headers.isEmpty
                ? Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: Text(
                      '可为代理网关、企业鉴权或路由参数附加额外 HTTP 请求头；同名头将覆盖协议默认头。',
                      style: TextStyle(
                        fontSize: 13,
                        height: 20 / 13,
                        color: qy.ink2,
                      ),
                    ),
                  )
                : ListView(
                    shrinkWrap: true,
                    children: [
                      QiaoyueGroupedCard(
                        children: [
                          for (final item in _headers)
                            Padding(
                              key: ValueKey('custom-header-${item.name}'),
                              padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          item.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: QiaoyueTypography.mono(
                                            fontSize: 13.5,
                                            height: 20,
                                            fontWeight: FontWeight.w500,
                                            color: qy.ink,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          _pendingSecrets.containsKey(
                                                item.secretRef,
                                              )
                                              ? '待保存 · 已隐藏内容'
                                              : '已加密存储',
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: qy.ink2,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: '编辑请求头',
                                    visualDensity: VisualDensity.compact,
                                    onPressed: () => _addOrEdit(item),
                                    icon: QiaoyueIcon(
                                      QiaoyueIcons.edit,
                                      size: 16,
                                      color: qy.ink2,
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: '删除请求头',
                                    visualDensity: VisualDensity.compact,
                                    onPressed: () => _remove(item),
                                    icon: QiaoyueIcon(
                                      QiaoyueIcons.delete,
                                      size: 16,
                                      color: qy.ink2,
                                    ),
                                  ),
                                ],
                              ),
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
                  key: const ValueKey('add-custom-header'),
                  style: AppControlStyle.secondaryOutlined(context),
                  onPressed: () => _addOrEdit(),
                  icon: const QiaoyueIcon(QiaoyueIcons.add, size: 16),
                  label: const Text('添加请求头'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton(
                  key: const ValueKey('save-custom-headers'),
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

class _HeaderEntryDialog extends StatefulWidget {
  const _HeaderEntryDialog({required this.existingNames, this.existing});

  final ProviderHeaderMeta? existing;
  final Set<String> existingNames;

  @override
  State<_HeaderEntryDialog> createState() => _HeaderEntryDialogState();
}

class _HeaderEntryDialogState extends State<_HeaderEntryDialog> {
  late final _nameController = TextEditingController(
    text: widget.existing?.name ?? '',
  );
  final _valueController = TextEditingController();
  bool _visible = false;
  String? _error;

  @override
  void dispose() {
    _nameController.dispose();
    _valueController.dispose();
    super.dispose();
  }

  void _save() {
    final nameError = validateHeaderName(_nameController.text);
    if (nameError != null) {
      setState(() => _error = nameError);
      return;
    }
    final normalizedName = _nameController.text.trim();
    if (widget.existingNames.contains(normalizedName.toLowerCase())) {
      setState(() => _error = '已存在同名请求头');
      return;
    }
    final valueError = validateHeaderValue(
      _valueController.text,
      allowEmpty: widget.existing != null,
    );
    if (valueError != null) {
      setState(() => _error = valueError);
      return;
    }
    Navigator.of(context)
        .pop((name: normalizedName, value: _valueController.text));
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final editing = widget.existing != null;
    final monoStyle = QiaoyueTypography.mono(
      fontSize: 14,
      height: 22,
      color: qy.ink,
    );
    return AppDialog(
      title: editing ? '编辑请求头' : '添加请求头',
      icon: QiaoyueIcons.fileKey,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const QiaoyueFieldLabel('请求头名称', requiredField: true),
          TextField(
            key: const ValueKey('custom-header-name-input'),
            controller: _nameController,
            autocorrect: false,
            style: monoStyle,
            decoration: const InputDecoration(hintText: '如：X-Custom-Auth'),
            textInputAction: TextInputAction.next,
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
          ),
          const SizedBox(height: 14),
          QiaoyueFieldLabel('请求头内容', requiredField: !editing),
          TextField(
            key: const ValueKey('custom-header-value-input'),
            controller: _valueController,
            obscureText: !_visible,
            autocorrect: false,
            enableSuggestions: false,
            style: monoStyle,
            decoration: InputDecoration(
              hintText: editing ? '留空保留原加密内容' : '输入头内容',
              suffixIcon: IconButton(
                tooltip: _visible ? '隐藏内容' : '显示内容',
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
          key: const ValueKey('confirm-custom-header'),
          onPressed: _save,
          child: Text(editing ? '保存' : '添加'),
        ),
      ],
    );
  }
}
