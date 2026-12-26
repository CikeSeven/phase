import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/error/failure.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_dialog.dart';
import '../../core/widgets/app_dropdown.dart';
import '../../core/widgets/app_loading_indicator.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/image_generation.dart';
import '../../data/models/media_generation.dart';
import '../../data/models/provider_profile.dart';
import '../../data/models/video_generation.dart';
import '../../data/repositories/image_generation_repository.dart';
import '../../data/repositories/media_generation_repository.dart';
import '../../data/repositories/provider_profile_repository.dart';
import '../../data/repositories/video_generation_repository.dart';
import 'media_custom_parameters_editor.dart';
import 'media_generation_settings_sections.dart';
import 'media_image_models_section.dart';

/// 图像与视频生成设置对话框：
/// - 支持 OpenAI 协议族与 Google 原生协议服务商；
/// - 自动推断最佳生图 / 生视频协议并展示原生能力胶囊；
/// - 支持「拉取远端模型目录 / 服务商已配模型」下拉与「手动输入模型 ID」双模式；
/// - 图像支持默认比例/尺寸/画质/格式偏好，图像与视频共用可视化自定义参数编辑器。
class MediaGenerationSettingsDialog extends ConsumerStatefulWidget {
  const MediaGenerationSettingsDialog({required this.repository, super.key});

  final MediaGenerationRepository repository;

  @override
  ConsumerState<MediaGenerationSettingsDialog> createState() =>
      _MediaGenerationSettingsDialogState();
}

class _MediaGenerationSettingsDialogState
    extends ConsumerState<MediaGenerationSettingsDialog> {
  final _manualModelCtrl = TextEditingController();
  Completer<void>? _catalogRequest;
  List<ImageCatalogModel> _imageCatalog = const [];
  List<VideoCatalogModel> _videoCatalog = const [];
  String? _catalogError;

  late final MediaGenerationSettings? _initial;
  ImageGenerationProtocol _imageProtocol = ImageGenerationProtocol.openaiImages;
  VideoGenerationProtocol _videoProtocol = VideoGenerationProtocol.seedance;
  String _profileId = '';
  String _modelId = '';
  bool _manualModelMode = false;
  bool _protocolManuallySelected = false;

  String _defaultAspectRatio = '';
  String _defaultSize = '';
  String _defaultQuality = '';
  String _defaultFormat = '';
  Map<String, MediaParameter> _customParams = const {};
  List<ImageModelPreset> _imagePresets = const [];

  bool _saving = false;
  String? _error;

  bool get _isVideo => widget.repository.kind == MediaGenerationKind.video;

  @override
  void initState() {
    super.initState();
    _initial = widget.repository.read();
    if (_initial case final settings?) {
      _profileId = settings.target.profileId;
      _modelId = settings.target.modelId;
      _manualModelCtrl.text = _modelId;
      if (settings.image case final options?) {
        _imageProtocol = options.protocol;
        _defaultAspectRatio = options.defaultAspectRatio ?? '';
        _defaultSize = options.defaultSize ?? '';
        _defaultQuality = options.defaultQuality ?? '';
        _defaultFormat = options.defaultOutputFormat ?? '';
        _customParams = options.custom;
      }
      _imagePresets = settings.imagePresets;
      if (settings.video case final options?) {
        _videoProtocol = options.protocol;
        _customParams = options.custom;
      }
    }
    if (_isVideo && _profileId.isNotEmpty) unawaited(_loadCatalog());
  }

  @override
  void dispose() {
    if (_catalogRequest != null && !_catalogRequest!.isCompleted) {
      _catalogRequest!.complete();
    }
    _manualModelCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadCatalog() async {
    if (_profileId.isEmpty) return;
    if (_catalogRequest != null && !_catalogRequest!.isCompleted) {
      _catalogRequest!.complete();
    }
    final request = Completer<void>();
    setState(() {
      _catalogRequest = request;
      _catalogError = null;
      if (_isVideo) {
        _videoCatalog = const [];
      } else {
        _imageCatalog = const [];
      }
    });
    String? failure;
    var images = const <ImageCatalogModel>[];
    var videos = const <VideoCatalogModel>[];
    try {
      final repo = widget.repository;
      if (repo is VideoGenerationRepository) {
        videos = await repo.listModels(
          _profileId,
          _videoProtocol,
          request.future,
        );
      } else if (repo is ImageGenerationRepository) {
        images = await repo.listModels(
          _profileId,
          _imageProtocol,
          request.future,
        );
      }
    } on Failure catch (error) {
      failure = error.userMessage;
    } finally {
      if (mounted && identical(request, _catalogRequest)) {
        setState(() {
          if (_isVideo) {
            _videoCatalog = videos;
          } else {
            _imageCatalog = images;
          }
          _catalogError = failure;
          _catalogRequest = null;
        });
      }
    }
  }

  List<ImageCatalogModel> _imageModelsFor(ProviderProfile? profile) {
    if (profile == null) return const [];
    final choices = <String, ImageCatalogModel>{};
    for (final m in _imageCatalog) {
      choices[m.id] = m;
    }
    for (final m in profile.models) {
      choices.putIfAbsent(
        m.id,
        () => ImageCatalogModel(
          m.id,
          m.label,
          isDedicatedImage: ImageCatalogModel.advertisesImage(m.id),
        ),
      );
    }
    final initial = _initial;
    if (initial != null && initial.target.profileId == profile.id) {
      final id = initial.target.modelId;
      choices.putIfAbsent(id, () => ImageCatalogModel(id, id));
    }
    if (_profileId == profile.id && _modelId.isNotEmpty) {
      choices.putIfAbsent(
        _modelId,
        () => ImageCatalogModel(_modelId, _modelId),
      );
    }
    final list = choices.values.toList();
    list.sort((a, b) {
      if (a.isDedicatedImage == b.isDedicatedImage) return 0;
      return a.isDedicatedImage ? -1 : 1;
    });
    return list;
  }

  List<VideoCatalogModel> _videoModelsFor(ProviderProfile? profile) {
    if (profile == null) return const [];
    final choices = {for (final model in _videoCatalog) model.id: model};
    if (choices.isEmpty) {
      final known = profile.models
          .where((model) => VideoCatalogModel.advertisesVideo(model.id))
          .toList();
      for (final model in known.isEmpty ? profile.models : known) {
        choices[model.id] = VideoCatalogModel(
          model.id,
          model.label,
          preset: _videoProtocol.parameters,
        );
      }
    }
    final initial = _initial;
    if (initial != null &&
        initial.target.profileId == profile.id &&
        initial.video?.protocol == _videoProtocol) {
      final id = initial.target.modelId;
      choices.putIfAbsent(
        id,
        () => VideoCatalogModel(
          id,
          id,
          preset: initial.video?.preset,
          supportsFirstFrame: initial.video?.supportsFirstFrame,
          supportsLastFrame: initial.video?.supportsLastFrame,
          supportsReferenceImages: initial.video?.supportsReferenceImages,
        ),
      );
    }
    return choices.values.toList();
  }

  Future<void> _save(
    MediaGenerationTarget? target, {
    VideoCatalogModel? selectedVideo,
  }) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      if (target == null) {
        await widget.repository.save(null);
      } else if (_isVideo) {
        await widget.repository.save(
          MediaGenerationSettings(
            target,
            video: VideoGenerationOptions(
              _videoProtocol,
              preset: selectedVideo?.preset,
              custom: _customParams,
              supportsFirstFrame: selectedVideo?.supportsFirstFrame,
              supportsLastFrame: selectedVideo?.supportsLastFrame,
              supportsReferenceImages: selectedVideo?.supportsReferenceImages,
            ),
          ),
        );
      } else {
        final cleanedPresets = [
          for (final p in _imagePresets)
            if (p.target != target)
              ImageModelPreset(
                target: p.target,
                options: p.options.normalizedForProtocol(),
                note: p.note,
              ),
        ];
        await widget.repository.save(
          MediaGenerationSettings(
            target,
            image: ImageGenerationOptions(
              _imageProtocol,
              defaultAspectRatio: _defaultAspectRatio.isEmpty
                  ? null
                  : _defaultAspectRatio,
              defaultSize: _defaultSize.isEmpty ? null : _defaultSize,
              defaultQuality: _defaultQuality.isEmpty ? null : _defaultQuality,
              defaultOutputFormat: _defaultFormat.isEmpty
                  ? null
                  : _defaultFormat,
              custom: _customParams,
            ).normalizedForProtocol(),
            imagePresets: cleanedPresets,
          ),
        );
      }
      if (mounted) Navigator.of(context).pop();
    } on Failure catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = error.userMessage;
      });
    }
  }

  void _onSelectProfile(ProviderProfile? selected, String id) {
    setState(() {
      _profileId = id;
      _modelId = '';
      _manualModelCtrl.clear();
      _customParams = const {};
      _protocolManuallySelected = false;
      _error = null;
      _catalogError = null;
      _imageCatalog = const [];
      _videoCatalog = const [];
      if (selected != null) {
        if (_isVideo) {
          _videoProtocol = VideoGenerationProtocol.infer(
            apiProtocol: selected.protocol,
            baseUrl: selected.baseUrl,
          );
        } else {
          _imageProtocol = ImageGenerationProtocol.infer(
            apiProtocol: selected.protocol,
            baseUrl: selected.baseUrl,
          );
        }
      }
    });
    if (_isVideo && id.isNotEmpty) unawaited(_loadCatalog());
  }

  void _promoteImagePresetToDefault(
    int index,
    ProviderProfile? currentProfile,
    String currentModelId,
    ImageGenerationProtocol currentProtocol,
  ) {
    if (index < 0 || index >= _imagePresets.length) return;
    final promoted = _imagePresets[index];
    final nextPresets = List<ImageModelPreset>.of(_imagePresets)
      ..removeAt(index);
    if (currentProfile != null && currentModelId.isNotEmpty) {
      final previousTarget = (
        profileId: currentProfile.id,
        modelId: currentModelId,
      );
      if (previousTarget != promoted.target &&
          !nextPresets.any((p) => p.target == previousTarget)) {
        nextPresets.insert(
          0,
          ImageModelPreset(
            target: previousTarget,
            options: ImageGenerationOptions(
              currentProtocol,
              defaultAspectRatio: _defaultAspectRatio.isEmpty
                  ? null
                  : _defaultAspectRatio,
              defaultSize: _defaultSize.isEmpty ? null : _defaultSize,
              defaultQuality: _defaultQuality.isEmpty ? null : _defaultQuality,
              defaultOutputFormat: _defaultFormat.isEmpty
                  ? null
                  : _defaultFormat,
              custom: _customParams,
            ).normalizedForProtocol(),
          ),
        );
      }
    }
    setState(() {
      _profileId = promoted.target.profileId;
      _modelId = promoted.target.modelId;
      _manualModelCtrl.text = promoted.target.modelId;
      _imageProtocol = promoted.options.protocol;
      _protocolManuallySelected = true;
      _defaultAspectRatio = promoted.options.defaultAspectRatio ?? '';
      _defaultSize = promoted.options.defaultSize ?? '';
      _defaultQuality = promoted.options.defaultQuality ?? '';
      _defaultFormat = promoted.options.defaultOutputFormat ?? '';
      _customParams = promoted.options.custom;
      _imagePresets = List.unmodifiable(nextPresets);
      _imageCatalog = const [];
      _catalogError = null;
      _error = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final kind = widget.repository.kind;
    final state = ref.watch(providerProfilesProvider);
    final profiles = (state.value ?? const <ProviderProfile>[])
        .where((profile) => supportsMediaGeneration(profile.protocol))
        .toList();
    final profile = profiles.where((item) => item.id == _profileId).firstOrNull;

    final imageModels = !_isVideo
        ? _imageModelsFor(profile)
        : const <ImageCatalogModel>[];
    final videoModels = _isVideo
        ? _videoModelsFor(profile)
        : const <VideoCatalogModel>[];

    final effectiveModelId = _manualModelMode
        ? _manualModelCtrl.text.trim()
        : (_isVideo
              ? videoModels.where((m) => m.id == _modelId).firstOrNull?.id ?? ''
              : imageModels.where((m) => m.id == _modelId).firstOrNull?.id ??
                    '');
    final selectedVideo = videoModels
        .where((m) => m.id == effectiveModelId)
        .firstOrNull;

    final validImageProtocols = profile == null
        ? ImageGenerationProtocol.values
        : ImageGenerationProtocol.values
              .where((p) => p.compatibleWith(profile.protocol))
              .toList();
    final activeImageProtocol =
        profile != null && !validImageProtocols.contains(_imageProtocol)
        ? ImageGenerationProtocol.infer(
            apiProtocol: profile.protocol,
            baseUrl: profile.baseUrl,
            modelId: effectiveModelId,
          )
        : _imageProtocol;
    final validVideoProtocols = profile == null
        ? VideoGenerationProtocol.values
        : VideoGenerationProtocol.values
              .where((p) => p.compatibleWith(profile.protocol))
              .toList();
    final activeVideoProtocol =
        profile != null && !validVideoProtocols.contains(_videoProtocol)
        ? VideoGenerationProtocol.infer(
            apiProtocol: profile.protocol,
            baseUrl: profile.baseUrl,
            modelId: effectiveModelId,
          )
        : _videoProtocol;

    final capabilityLabels = _isVideo
        ? activeVideoProtocol.capabilityLabels
        : activeImageProtocol.capabilityLabels;

    return PopScope(
      canPop: !_saving,
      child: AppDialog(
        title: kind.label,
        icon: _isVideo ? QiaoyueIcons.video : QiaoyueIcons.image,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: AppSpacing.m,
          children: [
            if (state.isLoading && !state.hasValue)
              const Center(
                child: AppLoadingIndicator(semanticsLabel: '正在读取服务商'),
              )
            else if (state.hasError)
              TextButton(
                onPressed: () => ref.invalidate(providerProfilesProvider),
                child: const Text('读取服务商失败，重试'),
              )
            else if (profiles.isEmpty)
              Text(
                '请先在「服务商与模型」中添加 OpenAI 兼容或 Google 服务商。',
                style: TextStyle(fontSize: 14, color: qy.ink2),
              )
            else ...[
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const QiaoyueFieldLabel('服务商'),
                  AppDropdown<String>(
                    label: '服务商',
                    value: profile?.id ?? '',
                    options: {
                      '': '选择服务商',
                      for (final item in profiles) item.id: item.name,
                    },
                    onChanged: _saving
                        ? null
                        : (id) => _onSelectProfile(
                            profiles.where((p) => p.id == id).firstOrNull,
                            id,
                          ),
                  ),
                ],
              ),
              if (profile != null) ...[
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    QiaoyueFieldLabel(_isVideo ? '视频接口协议' : '图像接口协议'),
                    if (_isVideo)
                      AppDropdown<VideoGenerationProtocol>(
                        label: '视频接口协议',
                        value: activeVideoProtocol,
                        options: {
                          for (final p in validVideoProtocols) p: p.label,
                        },
                        onChanged: _saving
                            ? null
                            : (value) {
                                if (value == activeVideoProtocol) return;
                                setState(() {
                                  _videoProtocol = value;
                                  _modelId = '';
                                  _manualModelCtrl.clear();
                                  _customParams = const {};
                                  _error = null;
                                });
                                unawaited(_loadCatalog());
                              },
                      )
                    else
                      AppDropdown<ImageGenerationProtocol>(
                        label: '图像接口协议',
                        value: activeImageProtocol,
                        options: {
                          for (final p in validImageProtocols) p: p.label,
                        },
                        onChanged: _saving
                            ? null
                            : (value) {
                                if (value == activeImageProtocol) return;
                                setState(() {
                                  _imageProtocol = value;
                                  _protocolManuallySelected = true;
                                  _error = null;
                                });
                              },
                      ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final cap in capabilityLabels)
                          QiaoyueStatusPill(
                            label: cap,
                            tone: QiaoyuePillTone.neutral,
                          ),
                      ],
                    ),
                  ],
                ),
                _buildModelSelector(
                  context,
                  imageModels: imageModels,
                  videoModels: videoModels,
                  profile: profile,
                ),
                if (!_isVideo)
                  MediaImageDefaultsSection(
                    protocol: activeImageProtocol,
                    enabled: !_saving,
                    aspectRatio: _defaultAspectRatio,
                    size: _defaultSize,
                    quality: _defaultQuality,
                    format: _defaultFormat,
                    onAspectRatioChanged: (v) =>
                        setState(() => _defaultAspectRatio = v),
                    onSizeChanged: (v) => setState(() => _defaultSize = v),
                    onQualityChanged: (v) =>
                        setState(() => _defaultQuality = v),
                    onFormatChanged: (v) => setState(() => _defaultFormat = v),
                  ),
                if (_isVideo && selectedVideo != null)
                  MediaVideoPresetSection(
                    selected: selectedVideo,
                    protocol: activeVideoProtocol,
                  ),
                if (effectiveModelId.isNotEmpty)
                  MediaCustomParametersEditor(
                    parameters: _customParams,
                    enabled: !_saving,
                    onChanged: (next) => setState(() {
                      _customParams = next;
                      _error = null;
                    }),
                  ),
                if (!_isVideo &&
                    widget.repository is ImageGenerationRepository &&
                    effectiveModelId.isNotEmpty)
                  MediaImagePresetsSection(
                    repository: widget.repository as ImageGenerationRepository,
                    profiles: profiles,
                    defaultTarget: (
                      profileId: profile.id,
                      modelId: effectiveModelId,
                    ),
                    presets: _imagePresets,
                    enabled: !_saving,
                    onChanged: (next) => setState(() {
                      _imagePresets = next;
                      _error = null;
                    }),
                    onPromoteToDefault: (index) => _promoteImagePresetToDefault(
                      index,
                      profile,
                      effectiveModelId,
                      activeImageProtocol,
                    ),
                  ),
              ],
            ],
            if (_error != null)
              Semantics(liveRegion: true, child: QiaoyueFieldError(_error!)),
          ],
        ),
        actions: [
          if (_initial != null)
            TextButton(
              onPressed: _saving ? null : () => _save(null),
              child: Text('关闭${kind.label}', style: TextStyle(color: qy.err)),
            ),
          TextButton(
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed:
                _saving ||
                    profile == null ||
                    effectiveModelId.isEmpty ||
                    state.hasError
                ? null
                : () {
                    _imageProtocol = activeImageProtocol;
                    _videoProtocol = activeVideoProtocol;
                    unawaited(
                      _save((
                        profileId: profile.id,
                        modelId: effectiveModelId,
                      ), selectedVideo: selectedVideo),
                    );
                  },
            child: Text(_saving ? '保存中…' : '保存'),
          ),
        ],
      ),
    );
  }

  Widget _buildModelSelector(
    BuildContext context, {
    required List<ImageCatalogModel> imageModels,
    required List<VideoCatalogModel> videoModels,
    required ProviderProfile profile,
  }) {
    final qy = context.qy;
    final hasDropdownItems = _isVideo
        ? videoModels.isNotEmpty
        : imageModels.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: QiaoyueFieldLabel(widget.repository.kind.modelLabel),
            ),
            TextButton(
              key: const ValueKey('media-toggle-manual-model'),
              onPressed: _saving
                  ? null
                  : () => setState(() {
                      _manualModelMode = !_manualModelMode;
                      if (_manualModelMode &&
                          _manualModelCtrl.text.trim().isEmpty) {
                        _manualModelCtrl.text = _modelId;
                      }
                      _error = null;
                    }),
              child: Text(_manualModelMode ? '从列表选择' : '手动填写 ID'),
            ),
            IconButton(
              key: const ValueKey('media-refresh-catalog'),
              tooltip: '从服务商拉取模型列表',
              onPressed: _saving || _catalogRequest != null
                  ? null
                  : _loadCatalog,
              icon: _catalogRequest != null
                  ? const AppLoadingIndicator.small(semanticsLabel: '正在获取模型')
                  : QiaoyueIcon(QiaoyueIcons.refresh, size: 16, color: qy.ink2),
            ),
          ],
        ),
        if (_manualModelMode)
          TextField(
            key: const ValueKey('media-manual-model-input'),
            controller: _manualModelCtrl,
            enabled: !_saving,
            autocorrect: false,
            style: QiaoyueTypography.mono(
              fontSize: 13,
              height: 20,
              color: qy.ink,
            ),
            onChanged: (value) => setState(() {
              _modelId = value.trim();
              if (!_isVideo &&
                  !_protocolManuallySelected &&
                  _modelId.isNotEmpty) {
                _imageProtocol = ImageGenerationProtocol.infer(
                  apiProtocol: profile.protocol,
                  baseUrl: profile.baseUrl,
                  modelId: _modelId,
                );
              }
              _error = null;
            }),
            decoration: InputDecoration(
              hintText: _isVideo
                  ? '如 veo-3.1-generate-preview、sora-2、ep-xxxx'
                  : '如 gemini-2.5-flash-image、gpt-image-1',
            ),
          )
        else if (_isVideo)
          AppDropdown<String>(
            label: '视频模型',
            value: videoModels.any((m) => m.id == _modelId) ? _modelId : '',
            options: {
              '': hasDropdownItems ? '选择视频模型' : '暂无可选模型（可点右上角手动填写）',
              for (final m in videoModels) m.id: m.label,
            },
            onChanged: _saving || !hasDropdownItems
                ? null
                : (id) => setState(() {
                    _modelId = id;
                    _manualModelCtrl.text = id;
                    _error = null;
                  }),
          )
        else
          AppDropdown<String>(
            label: '图像模型',
            value: imageModels.any((m) => m.id == _modelId) ? _modelId : '',
            options: {
              '': hasDropdownItems ? '选择图像模型' : '暂无可选模型（可点右上角手动填写）',
              for (final m in imageModels)
                m.id: m.isDedicatedImage && m.label != m.id
                    ? '${m.label} (${m.id})'
                    : m.label,
            },
            onChanged: _saving || !hasDropdownItems
                ? null
                : (id) {
                    setState(() {
                      _modelId = id;
                      _manualModelCtrl.text = id;
                      if (!_protocolManuallySelected && id.isNotEmpty) {
                        _imageProtocol = ImageGenerationProtocol.infer(
                          apiProtocol: profile.protocol,
                          baseUrl: profile.baseUrl,
                          modelId: id,
                        );
                      }
                      _error = null;
                    });
                  },
          ),
        if (_catalogError != null) ...[
          const SizedBox(height: 6),
          Text(_catalogError!, style: TextStyle(fontSize: 12, color: qy.ink2)),
        ],
      ],
    );
  }
}
