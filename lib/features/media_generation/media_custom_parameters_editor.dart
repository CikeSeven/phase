import 'dart:convert';

import 'package:flutter/material.dart';

import '../../core/error/failure.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_dropdown.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/media_generation.dart';

/// 可视化媒体自定义参数编辑器：
/// 支持逐项添加/删除参数（字段名、类型、必填、说明、可选枚举值），
/// 并提供高级 JSON 视图切换，免去手机端纯手写 JSON Schema 的门槛。
class MediaCustomParametersEditor extends StatefulWidget {
  const MediaCustomParametersEditor({
    super.key,
    required this.parameters,
    required this.enabled,
    required this.onChanged,
  });

  final Map<String, MediaParameter> parameters;
  final bool enabled;
  final ValueChanged<Map<String, MediaParameter>> onChanged;

  @override
  State<MediaCustomParametersEditor> createState() =>
      _MediaCustomParametersEditorState();
}

class _MediaCustomParametersEditorState
    extends State<MediaCustomParametersEditor> {
  bool _adding = false;
  bool _jsonMode = false;
  final _nameCtrl = TextEditingController();
  final _descCtrl = TextEditingController();
  final _enumCtrl = TextEditingController();
  final _jsonCtrl = TextEditingController();
  String _type = 'string';
  bool _required = false;
  String? _localError;

  @override
  void initState() {
    super.initState();
    _syncJsonText();
  }

  @override
  void didUpdateWidget(covariant MediaCustomParametersEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_jsonMode && oldWidget.parameters != widget.parameters) {
      _syncJsonText();
    }
  }

  void _syncJsonText() {
    _jsonCtrl.text = widget.parameters.isEmpty
        ? ''
        : const JsonEncoder.withIndent('  ').convert({
            for (final MapEntry(:key, :value) in widget.parameters.entries)
              key: value.toJson(),
          });
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _descCtrl.dispose();
    _enumCtrl.dispose();
    _jsonCtrl.dispose();
    super.dispose();
  }

  void _submitNewField() {
    final key = _nameCtrl.text.trim();
    final desc = _descCtrl.text.trim();
    if (key.isEmpty || desc.isEmpty) {
      setState(() => _localError = '请填写字段名和参数说明');
      return;
    }
    List<Object?>? parsedEnum;
    final rawEnum = _enumCtrl.text.trim();
    if (rawEnum.isNotEmpty) {
      final parts = rawEnum
          .split(RegExp(r'[,，]'))
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      if (parts.isNotEmpty) {
        final typed = <Object?>[];
        for (final p in parts) {
          final parsed = switch (_type) {
            'integer' => int.tryParse(p),
            'number' => num.tryParse(p),
            'boolean' =>
              p.toLowerCase() == 'true'
                  ? true
                  : p.toLowerCase() == 'false'
                  ? false
                  : null,
            _ => p,
          };
          if (parsed == null) {
            setState(() => _localError = '枚举值「$p」与所选类型不匹配');
            return;
          }
          typed.add(parsed);
        }
        parsedEnum = typed;
      }
    }

    final candidate = <String, dynamic>{
      for (final MapEntry(:key, :value) in widget.parameters.entries)
        key: value.toJson(),
      key: {
        'type': _type,
        'description': desc,
        if (_required) 'required': true,
        'enum': ?parsedEnum,
      },
    };
    try {
      final validated = MediaParameter.parseFields(candidate);
      widget.onChanged(validated);
      setState(() {
        _nameCtrl.clear();
        _descCtrl.clear();
        _enumCtrl.clear();
        _type = 'string';
        _required = false;
        _adding = false;
        _localError = null;
      });
    } on Failure catch (error) {
      setState(() => _localError = error.userMessage);
    }
  }

  void _applyJson() {
    try {
      final parsed = MediaParameter.parseCustomText(_jsonCtrl.text);
      widget.onChanged(parsed);
      setState(() {
        _localError = null;
        _jsonMode = false;
      });
    } on Failure catch (error) {
      setState(() => _localError = error.userMessage);
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final entries = widget.parameters.entries.toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            const Expanded(child: QiaoyueFieldLabel('自定义参数（可选）')),
            TextButton(
              onPressed: !widget.enabled
                  ? null
                  : () {
                      setState(() {
                        if (!_jsonMode) _syncJsonText();
                        _jsonMode = !_jsonMode;
                        _adding = false;
                        _localError = null;
                      });
                    },
              child: Text(_jsonMode ? '表单视图' : 'JSON'),
            ),
          ],
        ),
        if (_jsonMode) ...[
          TextField(
            key: const ValueKey('media-custom-json-field'),
            controller: _jsonCtrl,
            enabled: widget.enabled,
            minLines: 2,
            maxLines: 6,
            autocorrect: false,
            smartQuotesType: SmartQuotesType.disabled,
            style: QiaoyueTypography.mono(
              fontSize: 12.5,
              height: 19,
              color: qy.ink,
            ),
            decoration: const InputDecoration(
              hintText:
                  '{"watermark":{"type":"boolean","description":"是否添加水印"}}',
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Align(
            alignment: Alignment.centerRight,
            child: OutlinedButton(
              onPressed: widget.enabled ? _applyJson : null,
              child: const Text('应用 JSON'),
            ),
          ),
        ] else ...[
          if (entries.isNotEmpty)
            Container(
              decoration: BoxDecoration(
                color: qy.code,
                borderRadius: AppRadius.innerAll,
                border: Border.all(color: qy.line),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < entries.length; i++) ...[
                    if (i > 0) const QiaoyueDashedDivider(),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        entries[i].key,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: QiaoyueTypography.mono(
                                          fontSize: 12,
                                          height: 17,
                                          fontWeight: FontWeight.w600,
                                          color: qy.ink,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    QiaoyueStatusPill(
                                      label: _typeLabel(entries[i].value.type),
                                      tone: QiaoyuePillTone.neutral,
                                    ),
                                    if (entries[i].value.required) ...[
                                      const SizedBox(width: 4),
                                      const QiaoyueStatusPill(
                                        label: '必填',
                                        tone: QiaoyuePillTone.progress,
                                      ),
                                    ],
                                  ],
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  entries[i].value.description,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: qy.ink2,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: '移除参数',
                            onPressed: !widget.enabled
                                ? null
                                : () {
                                    final next = Map<String, MediaParameter>.of(
                                      widget.parameters,
                                    )..remove(entries[i].key);
                                    widget.onChanged(Map.unmodifiable(next));
                                  },
                            icon: QiaoyueIcon(
                              QiaoyueIcons.remove,
                              size: 16,
                              color: qy.ink2,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          if (_adding) ...[
            if (entries.isNotEmpty) const SizedBox(height: AppSpacing.s),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: qy.surface,
                borderRadius: AppRadius.innerAll,
                border: Border.all(color: qy.line),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: AppSpacing.s,
                children: [
                  TextField(
                    key: const ValueKey('media-custom-key-input'),
                    controller: _nameCtrl,
                    enabled: widget.enabled,
                    autocorrect: false,
                    decoration: const InputDecoration(
                      labelText: '字段名',
                      hintText: '例如 watermark、seed、style',
                    ),
                  ),
                  AppDropdown<String>(
                    label: '类型',
                    value: _type,
                    options: const {
                      'string': '文本 (string)',
                      'integer': '整数 (integer)',
                      'number': '小数 (number)',
                      'boolean': '开关 (boolean)',
                    },
                    onChanged: widget.enabled
                        ? (v) => setState(() => _type = v)
                        : null,
                  ),
                  TextField(
                    key: const ValueKey('media-custom-desc-input'),
                    controller: _descCtrl,
                    enabled: widget.enabled,
                    decoration: const InputDecoration(
                      labelText: '参数说明',
                      hintText: '供模型理解该字段含义',
                    ),
                  ),
                  if (_type != 'boolean')
                    TextField(
                      controller: _enumCtrl,
                      enabled: widget.enabled,
                      decoration: const InputDecoration(
                        labelText: '可选值（逗号分隔，可留空）',
                        hintText: '例如 vivid, natural',
                      ),
                    ),
                  Row(
                    children: [
                      Checkbox(
                        value: _required,
                        onChanged: widget.enabled
                            ? (v) => setState(() => _required = v ?? false)
                            : null,
                      ),
                      const Expanded(child: Text('设为必填参数')),
                      TextButton(
                        onPressed: () => setState(() {
                          _adding = false;
                          _localError = null;
                        }),
                        child: const Text('取消'),
                      ),
                      FilledButton(
                        key: const ValueKey('media-custom-add-confirm'),
                        onPressed: widget.enabled ? _submitNewField : null,
                        child: const Text('添加'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ] else
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const ValueKey('media-custom-add-button'),
                onPressed: widget.enabled
                    ? () => setState(() {
                        _adding = true;
                        _localError = null;
                      })
                    : null,
                icon: const QiaoyueIcon(QiaoyueIcons.add, size: 15),
                label: const Text('添加自定义参数'),
              ),
            ),
        ],
        if (_localError != null) ...[
          const SizedBox(height: AppSpacing.xs),
          QiaoyueFieldError(_localError!),
        ],
      ],
    );
  }

  static String _typeLabel(String type) => switch (type) {
    'integer' => '整数',
    'number' => '小数',
    'boolean' => '开关',
    _ => '文本',
  };
}
