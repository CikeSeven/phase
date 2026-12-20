import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_dialog.dart';
import '../../core/widgets/app_icon_badge.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/datasources/local/model_catalog_cache.dart';
import '../../data/models/model_catalog.dart';
import '../../data/models/profile_model.dart';
import '../../data/models/reasoning_effort.dart';
import 'model_reasoning_dialog.dart';
import 'provider_ui.dart';

/// 添加模型草稿；重复校验读取当前列表，兼容弹窗期间完成的模型拉取。
class ProviderModelDialog extends ConsumerStatefulWidget {
  const ProviderModelDialog({
    required this.containsId,
    this.presetId = 'custom',
    super.key,
  });

  final bool Function(String id) containsId;
  final String presetId;

  @override
  ConsumerState<ProviderModelDialog> createState() =>
      _ProviderModelDialogState();
}

class _ProviderModelDialogState extends ConsumerState<ProviderModelDialog> {
  final _formKey = GlobalKey<FormState>();
  final _idController = TextEditingController();
  bool _supportsReasoning = true;
  Set<ReasoningEffort>? _customReasoningEfforts;
  String? _reasoningError;
  bool _supportsTools = true;
  bool _supportsImages = true;
  bool _supportsAudio = false;
  bool _supportsVideo = false;
  bool _touchedReasoning = false;
  bool _touchedImages = false;
  bool _touchedAudio = false;
  bool _touchedVideo = false;
  bool _submitted = false;

  List<ReasoningEffort> _defaultsFor(ModelCatalog? catalog, String modelId) {
    final trimmed = modelId.trim();
    if (trimmed.isEmpty) return ReasoningEffort.values;
    return catalog?.lookupReasoningEfforts(widget.presetId, trimmed) ??
        ReasoningEffort.values;
  }

  /// 未手动切换的能力按 models.dev 目录实时匹配；用户手动改过某项后锁定该项。
  ({bool reasoning, bool images, bool audio, bool video}) _resolvedCapabilities(
    ModelCatalog? catalog,
    String modelId,
  ) {
    final trimmed = modelId.trim();
    final catalogReasoning = trimmed.isEmpty
        ? null
        : catalog?.lookupSupportsReasoning(widget.presetId, trimmed);
    final modalities = trimmed.isEmpty
        ? null
        : catalog?.lookupInputModalities(widget.presetId, trimmed);
    return (
      reasoning: _touchedReasoning
          ? _supportsReasoning
          : (catalogReasoning ?? _supportsReasoning),
      images: _touchedImages
          ? _supportsImages
          : (modalities?.image ?? _supportsImages),
      audio: _touchedAudio
          ? _supportsAudio
          : (modalities?.audio ?? _supportsAudio),
      video: _touchedVideo
          ? _supportsVideo
          : (modalities?.video ?? _supportsVideo),
    );
  }

  @override
  void initState() {
    super.initState();
    _idController.addListener(_onModelIdChanged);
  }

  @override
  void dispose() {
    _idController.removeListener(_onModelIdChanged);
    _idController.dispose();
    super.dispose();
  }

  void _onModelIdChanged() {
    if (_customReasoningEfforts == null ||
        !_touchedReasoning ||
        !_touchedImages ||
        !_touchedAudio ||
        !_touchedVideo) {
      setState(() {});
    }
  }

  void _toggleReasoningEffort(
    ReasoningEffort effort,
    List<ReasoningEffort> defaults,
  ) {
    final current = _customReasoningEfforts ?? defaults.toSet();
    setState(() {
      if (current.contains(effort)) {
        if (current.length <= 1) {
          _reasoningError = '至少保留一个推理等级';
          return;
        }
        final next = {...current}..remove(effort);
        _customReasoningEfforts =
            sameReasoningEfforts(normalizeReasoningEfforts(next), defaults)
            ? null
            : next;
      } else {
        final next = {...current, effort};
        _customReasoningEfforts =
            sameReasoningEfforts(normalizeReasoningEfforts(next), defaults)
            ? null
            : next;
      }
      _reasoningError = null;
    });
  }

  void _resetReasoningEfforts() {
    setState(() {
      _customReasoningEfforts = null;
      _reasoningError = null;
    });
  }

  void _submit() {
    if (_submitted || !_formKey.currentState!.validate()) return;
    final id = _idController.text.trim();
    final catalog = ref.read(modelCatalogProvider).value;
    final caps = _resolvedCapabilities(catalog, id);
    final defaults = _defaultsFor(catalog, id);
    final selected = _customReasoningEfforts ?? defaults.toSet();
    final normalizedEfforts = normalizeReasoningEfforts(selected);
    if (caps.reasoning && normalizedEfforts.isEmpty) {
      setState(() => _reasoningError = '至少保留一个推理等级');
      return;
    }
    final customEfforts =
        !caps.reasoning || sameReasoningEfforts(normalizedEfforts, defaults)
        ? null
        : normalizedEfforts;
    _submitted = true;
    Navigator.of(context).pop(
      ProfileModel(
        id: id,
        supportsReasoning: caps.reasoning,
        reasoningEfforts: customEfforts,
        supportsTools: _supportsTools,
        supportsImages: caps.images,
        supportsAudio: caps.audio,
        supportsVideo: caps.video,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final catalog = ref.watch(modelCatalogProvider).value;
    final caps = _resolvedCapabilities(catalog, _idController.text);
    final defaults = _defaultsFor(catalog, _idController.text);
    final selectedEfforts = _customReasoningEfforts ?? defaults.toSet();
    final canResetEfforts = !sameReasoningEfforts(
      normalizeReasoningEfforts(selectedEfforts),
      defaults,
    );
    return AppDialog(
      title: '添加模型',
      icon: QiaoyueIcons.add,
      tone: AppTone.teal,
      content: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const QiaoyueFieldLabel('模型 ID', requiredField: true),
            TextFormField(
              key: const ValueKey('new-model-id'),
              controller: _idController,
              autofocus: true,
              autocorrect: false,
              style: QiaoyueTypography.mono(
                fontSize: 14,
                height: 22,
                color: qy.ink,
              ),
              decoration: const InputDecoration(
                hintText: '如：deepseek-reasoner',
              ),
              textInputAction: TextInputAction.done,
              onFieldSubmitted: (_) => _submit(),
              validator: (value) {
                final id = value?.trim() ?? '';
                if (id.isEmpty) return '填写模型 ID';
                if (widget.containsId(id)) return '该模型 ID 已存在';
                return null;
              },
            ),
            const SizedBox(height: AppSpacing.l),
            const QiaoyueFieldLabel('模型能力'),
            Wrap(
              spacing: AppSpacing.s,
              runSpacing: AppSpacing.xs,
              children: [
                CapabilityChip(
                  key: const ValueKey('new-model-reasoning'),
                  icon: QiaoyueIcons.reasoning,
                  label: '推理',
                  tooltip: '该模型是否支持推理（思考）',
                  selected: caps.reasoning,
                  onSelected: (value) => setState(() {
                    _touchedReasoning = true;
                    _supportsReasoning = value;
                    if (!value) _reasoningError = null;
                  }),
                ),
                CapabilityChip(
                  key: const ValueKey('new-model-tools'),
                  icon: QiaoyueIcons.tool,
                  label: '工具',
                  tooltip: '该模型是否支持工具调用',
                  selected: _supportsTools,
                  onSelected: (value) => setState(() {
                    _supportsTools = value;
                  }),
                ),
                CapabilityChip(
                  key: const ValueKey('new-model-images'),
                  icon: QiaoyueIcons.image,
                  label: '图片',
                  tooltip: '该模型是否支持图片输入',
                  selected: caps.images,
                  onSelected: (value) => setState(() {
                    _touchedImages = true;
                    _supportsImages = value;
                  }),
                ),
                CapabilityChip(
                  key: const ValueKey('new-model-audio'),
                  icon: QiaoyueIcons.fileAudio,
                  label: '音频',
                  tooltip: '该模型是否支持原生音频输入',
                  selected: caps.audio,
                  onSelected: (value) => setState(() {
                    _touchedAudio = true;
                    _supportsAudio = value;
                  }),
                ),
                CapabilityChip(
                  key: const ValueKey('new-model-video'),
                  icon: QiaoyueIcons.video,
                  label: '视频',
                  tooltip: '该模型是否支持原生视频输入',
                  selected: caps.video,
                  onSelected: (value) => setState(() {
                    _touchedVideo = true;
                    _supportsVideo = value;
                  }),
                ),
              ],
            ),
            if (caps.reasoning) ...[
              const SizedBox(height: AppSpacing.l),
              ReasoningEffortsSelector(
                selected: selectedEfforts,
                canReset: canResetEfforts,
                onToggle: (effort) => _toggleReasoningEffort(effort, defaults),
                onReset: _resetReasoningEfforts,
                error: _reasoningError,
                optionKeyPrefix: 'new-model-reasoning-effort',
                resetKey: const ValueKey('new-model-reset-reasoning-efforts'),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('confirm-add-model'),
          onPressed: _submit,
          child: const Text('添加'),
        ),
      ],
    );
  }
}
