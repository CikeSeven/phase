import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/error/failure.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_dropdown.dart';
import '../../core/widgets/app_loading_indicator.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/image_generation.dart';
import '../../data/models/media_generation.dart';
import '../../data/models/provider_profile.dart';
import '../../data/repositories/image_generation_repository.dart';

/// 供 AI 在 `generate_image` 中按需手动切换的备选生图模型管理区块。
///
/// - 输入：可用服务商列表、当前默认目标、已配备选模型清单与仓库拉取能力；
/// - 输出：通过 [onChanged] / [onPromoteToDefault] 回调更新备选清单或一键设为默认；
/// - 副作用：用户点击刷新按钮时调用远端模型列表接口（组件销毁自动取消）。
class MediaImagePresetsSection extends StatefulWidget {
  const MediaImagePresetsSection({
    super.key,
    required this.repository,
    required this.profiles,
    required this.defaultTarget,
    required this.presets,
    required this.enabled,
    required this.onChanged,
    required this.onPromoteToDefault,
  });

  final ImageGenerationRepository repository;
  final List<ProviderProfile> profiles;
  final MediaGenerationTarget? defaultTarget;
  final List<ImageModelPreset> presets;
  final bool enabled;
  final ValueChanged<List<ImageModelPreset>> onChanged;
  final ValueChanged<int> onPromoteToDefault;

  @override
  State<MediaImagePresetsSection> createState() =>
      _MediaImagePresetsSectionState();
}

class _MediaImagePresetsSectionState extends State<MediaImagePresetsSection> {
  bool _adding = false;
  bool _manualMode = false;
  bool _protocolManual = false;
  String _profileId = '';
  String _modelId = '';
  ImageGenerationProtocol _protocol = ImageGenerationProtocol.openaiImages;
  final _manualCtrl = TextEditingController();
  final _noteCtrl = TextEditingController();
  Completer<void>? _catalogRequest;
  List<ImageCatalogModel> _catalog = const [];
  String? _catalogError;
  String? _localError;

  @override
  void dispose() {
    _cancelCatalog();
    _manualCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  void _cancelCatalog() {
    if (_catalogRequest != null && !_catalogRequest!.isCompleted) {
      _catalogRequest!.complete();
    }
    _catalogRequest = null;
  }

  void _openAdder() {
    final initialProfile =
        widget.profiles
            .where((p) => p.id == widget.defaultTarget?.profileId)
            .firstOrNull ??
        widget.profiles.firstOrNull;
    setState(() {
      _adding = true;
      _manualMode = false;
      _protocolManual = false;
      _profileId = initialProfile?.id ?? '';
      _modelId = '';
      _manualCtrl.clear();
      _noteCtrl.clear();
      _catalog = const [];
      _catalogError = null;
      _localError = null;
      if (initialProfile != null) {
        _protocol = ImageGenerationProtocol.infer(
          apiProtocol: initialProfile.protocol,
          baseUrl: initialProfile.baseUrl,
        );
      }
    });
  }

  Future<void> _loadCatalog(ImageGenerationProtocol protocol) async {
    if (_profileId.isEmpty) return;
    _cancelCatalog();
    final req = Completer<void>();
    setState(() {
      _catalogRequest = req;
      _catalogError = null;
      _catalog = const [];
    });
    String? error;
    var models = const <ImageCatalogModel>[];
    try {
      models = await widget.repository.listModels(
        _profileId,
        protocol,
        req.future,
      );
    } on Failure catch (f) {
      error = f.userMessage;
    } finally {
      if (mounted && identical(req, _catalogRequest)) {
        setState(() {
          _catalog = models;
          _catalogError = error;
          _catalogRequest = null;
        });
      }
    }
  }

  List<ImageCatalogModel> _modelsFor(ProviderProfile? profile) {
    if (profile == null) return const [];
    final map = <String, ImageCatalogModel>{};
    for (final m in _catalog) {
      map[m.id] = m;
    }
    for (final m in profile.models) {
      map.putIfAbsent(
        m.id,
        () => ImageCatalogModel(
          m.id,
          m.label,
          isDedicatedImage: ImageCatalogModel.advertisesImage(m.id),
        ),
      );
    }
    final list = map.values.toList();
    list.sort((a, b) {
      if (a.isDedicatedImage == b.isDedicatedImage) return 0;
      return a.isDedicatedImage ? -1 : 1;
    });
    return list;
  }

  void _submit(ProviderProfile? profile, ImageGenerationProtocol protocol) {
    final modelId = _manualMode ? _manualCtrl.text.trim() : _modelId.trim();
    if (profile == null || modelId.isEmpty) {
      setState(() => _localError = '请选择服务商并指定图像模型');
      return;
    }
    if (modelId.length > 256) {
      setState(() => _localError = '模型 ID 过长');
      return;
    }
    final target = (profileId: profile.id, modelId: modelId);
    if (widget.defaultTarget == target) {
      setState(() => _localError = '该模型已是默认图像模型');
      return;
    }
    if (widget.presets.any((p) => p.target == target)) {
      setState(() => _localError = '备选列表中已包含该模型');
      return;
    }
    if (widget.presets.length >= MediaGenerationSettings.maxImagePresets) {
      setState(
        () => _localError =
            '最多可配置 ${MediaGenerationSettings.maxImagePresets} 个备选模型',
      );
      return;
    }
    final note = _noteCtrl.text.trim();
    final next = [
      ...widget.presets,
      ImageModelPreset(
        target: target,
        options: ImageGenerationOptions(protocol),
        note: note.isEmpty ? null : note,
      ),
    ];
    widget.onChanged(List.unmodifiable(next));
    _cancelCatalog();
    setState(() {
      _adding = false;
      _localError = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final profileById = {for (final p in widget.profiles) p.id: p};
    final selectedProfile = profileById[_profileId];
    final validProtocols = selectedProfile == null
        ? ImageGenerationProtocol.values
        : ImageGenerationProtocol.values
              .where((p) => p.compatibleWith(selectedProfile.protocol))
              .toList();
    final activeProtocol =
        selectedProfile != null && !validProtocols.contains(_protocol)
        ? ImageGenerationProtocol.infer(
            apiProtocol: selectedProfile.protocol,
            baseUrl: selectedProfile.baseUrl,
            modelId: _modelId,
          )
        : _protocol;
    final models = _modelsFor(selectedProfile);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        const QiaoyueFieldLabel('备选图像模型（AI 可按需切换）'),
        if (widget.presets.isNotEmpty)
          Container(
            decoration: BoxDecoration(
              color: qy.code,
              borderRadius: AppRadius.innerAll,
              border: Border.all(color: qy.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < widget.presets.length; i++) ...[
                  if (i > 0) const QiaoyueDashedDivider(),
                  _PresetRow(
                    preset: widget.presets[i],
                    profileName:
                        profileById[widget.presets[i].target.profileId]?.name ??
                        '已失效服务商',
                    enabled: widget.enabled,
                    index: i,
                    onPromote: () => widget.onPromoteToDefault(i),
                    onRemove: () {
                      final next = List<ImageModelPreset>.of(widget.presets)
                        ..removeAt(i);
                      widget.onChanged(List.unmodifiable(next));
                    },
                  ),
                ],
              ],
            ),
          ),
        if (_adding) ...[
          if (widget.presets.isNotEmpty) const SizedBox(height: AppSpacing.s),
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
                AppDropdown<String>(
                  label: '服务商',
                  value: selectedProfile?.id ?? '',
                  options: {
                    '': '选择服务商',
                    for (final item in widget.profiles) item.id: item.name,
                  },
                  onChanged: !widget.enabled
                      ? null
                      : (id) {
                          _cancelCatalog();
                          final picked = profileById[id];
                          setState(() {
                            _profileId = id;
                            _modelId = '';
                            _manualCtrl.clear();
                            _catalog = const [];
                            _catalogError = null;
                            _protocolManual = false;
                            _localError = null;
                            if (picked != null) {
                              _protocol = ImageGenerationProtocol.infer(
                                apiProtocol: picked.protocol,
                                baseUrl: picked.baseUrl,
                              );
                            }
                          });
                        },
                ),
                if (selectedProfile != null) ...[
                  AppDropdown<ImageGenerationProtocol>(
                    label: '图像接口协议',
                    value: activeProtocol,
                    options: {for (final p in validProtocols) p: p.label},
                    onChanged: !widget.enabled
                        ? null
                        : (v) => setState(() {
                            _protocol = v;
                            _protocolManual = true;
                            _localError = null;
                          }),
                  ),
                  Row(
                    children: [
                      const Expanded(child: QiaoyueFieldLabel('模型')),
                      TextButton(
                        key: const ValueKey('media-preset-toggle-manual'),
                        onPressed: !widget.enabled
                            ? null
                            : () => setState(() {
                                _manualMode = !_manualMode;
                                if (_manualMode &&
                                    _manualCtrl.text.trim().isEmpty) {
                                  _manualCtrl.text = _modelId;
                                }
                                _localError = null;
                              }),
                        child: Text(_manualMode ? '从列表选择' : '手动填写 ID'),
                      ),
                      IconButton(
                        tooltip: '拉取服务商模型列表',
                        onPressed: !widget.enabled || _catalogRequest != null
                            ? null
                            : () => unawaited(_loadCatalog(activeProtocol)),
                        icon: _catalogRequest != null
                            ? const AppLoadingIndicator.small(
                                semanticsLabel: '正在获取模型',
                              )
                            : QiaoyueIcon(
                                QiaoyueIcons.refresh,
                                size: 15,
                                color: qy.ink2,
                              ),
                      ),
                    ],
                  ),
                  if (_manualMode)
                    TextField(
                      key: const ValueKey('media-preset-model-input'),
                      controller: _manualCtrl,
                      enabled: widget.enabled,
                      autocorrect: false,
                      style: QiaoyueTypography.mono(
                        fontSize: 13,
                        height: 20,
                        color: qy.ink,
                      ),
                      onChanged: (v) => setState(() {
                        _modelId = v.trim();
                        if (!_protocolManual && _modelId.isNotEmpty) {
                          _protocol = ImageGenerationProtocol.infer(
                            apiProtocol: selectedProfile.protocol,
                            baseUrl: selectedProfile.baseUrl,
                            modelId: _modelId,
                          );
                        }
                        _localError = null;
                      }),
                      decoration: const InputDecoration(
                        hintText: '如 gemini-3-pro-image-preview、seedream-4-5',
                      ),
                    )
                  else
                    AppDropdown<String>(
                      label: '备选图像模型',
                      value: models.any((m) => m.id == _modelId)
                          ? _modelId
                          : '',
                      options: {
                        '': models.isNotEmpty ? '选择图像模型' : '暂无可选模型（可点右上角手动填写）',
                        for (final m in models) m.id: m.label,
                      },
                      onChanged: !widget.enabled || models.isEmpty
                          ? null
                          : (id) => setState(() {
                              _modelId = id;
                              _manualCtrl.text = id;
                              if (!_protocolManual && id.isNotEmpty) {
                                _protocol = ImageGenerationProtocol.infer(
                                  apiProtocol: selectedProfile.protocol,
                                  baseUrl: selectedProfile.baseUrl,
                                  modelId: id,
                                );
                              }
                              _localError = null;
                            }),
                    ),
                  if (_catalogError != null)
                    Text(
                      _catalogError!,
                      style: TextStyle(fontSize: 12, color: qy.ink2),
                    ),
                  TextField(
                    key: const ValueKey('media-preset-note-input'),
                    controller: _noteCtrl,
                    enabled: widget.enabled,
                    maxLength: 80,
                    decoration: const InputDecoration(
                      labelText: '用途备注（可选）',
                      hintText: '例如 擅长中文文字、写实风格、出图快',
                      counterText: '',
                    ),
                  ),
                ],
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () {
                        _cancelCatalog();
                        setState(() {
                          _adding = false;
                          _localError = null;
                        });
                      },
                      child: const Text('取消'),
                    ),
                    const SizedBox(width: 6),
                    FilledButton(
                      key: const ValueKey('media-preset-add-confirm'),
                      onPressed: widget.enabled
                          ? () => _submit(selectedProfile, activeProtocol)
                          : null,
                      child: const Text('添加'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ] else if (widget.presets.length <
            MediaGenerationSettings.maxImagePresets)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const ValueKey('media-preset-add-button'),
              onPressed: widget.enabled && widget.profiles.isNotEmpty
                  ? _openAdder
                  : null,
              icon: const QiaoyueIcon(QiaoyueIcons.add, size: 15),
              label: const Text('添加备选模型'),
            ),
          ),
        if (_localError != null) ...[
          const SizedBox(height: AppSpacing.xs),
          QiaoyueFieldError(_localError!),
        ],
      ],
    );
  }
}

class _PresetRow extends StatelessWidget {
  const _PresetRow({
    required this.preset,
    required this.profileName,
    required this.enabled,
    required this.index,
    required this.onPromote,
    required this.onRemove,
  });

  final ImageModelPreset preset;
  final String profileName;
  final bool enabled;
  final int index;
  final VoidCallback onPromote;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  preset.target.modelId,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: QiaoyueTypography.mono(
                    fontSize: 12.5,
                    height: 17,
                    fontWeight: FontWeight.w600,
                    color: qy.ink,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '$profileName · ${preset.options.protocol.label}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: qy.ink2),
                ),
                if (preset.note != null && preset.note!.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    preset.note!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: qy.ink3),
                  ),
                ],
              ],
            ),
          ),
          IconButton(
            key: ValueKey('media-preset-promote-$index'),
            tooltip: '设为默认模型',
            onPressed: enabled ? onPromote : null,
            icon: QiaoyueIcon(QiaoyueIcons.pin, size: 15, color: qy.ink2),
          ),
          IconButton(
            key: ValueKey('media-preset-remove-$index'),
            tooltip: '移除备选模型',
            onPressed: enabled ? onRemove : null,
            icon: QiaoyueIcon(QiaoyueIcons.remove, size: 15, color: qy.ink2),
          ),
        ],
      ),
    );
  }
}
