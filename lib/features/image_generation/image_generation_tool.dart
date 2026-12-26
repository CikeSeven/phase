import 'dart:convert';

import '../../core/error/failure.dart';
import '../../data/models/image_generation.dart';
import '../../data/models/media_generation.dart';
import '../../data/models/tool_policy.dart';
import '../../data/models/tool_source.dart';
import '../../data/repositories/image_generation_repository.dart';
import '../../data/repositories/media_generation_repository.dart';
import '../media_generation/media_reference_loader.dart';
import '../tools/tool.dart';

class ImageGenerationTool extends Tool {
  const ImageGenerationTool(this.repository, this.binding, {this.catalog});

  static const toolName = 'generate_image';
  static const _maxPromptLength = 32000;
  static final _sizePattern = RegExp(
    r'^(?:auto|512|[124][kK]|[1-9][0-9]{2,3}[xX*][1-9][0-9]{2,3})$',
  );
  static const _aspectRatios = [
    '1:1',
    '16:9',
    '9:16',
    '4:3',
    '3:4',
    '3:2',
    '2:3',
    '5:4',
    '4:5',
    '21:9',
  ];
  static const _qualities = ['auto', 'low', 'medium', 'high', 'standard', 'hd'];
  static const _backgrounds = ['auto', 'opaque', 'transparent'];
  static const _formats = ['png', 'jpeg', 'webp'];

  final ImageGenerationRepository repository;
  final MediaGenerationBinding binding;
  final ImageGenerationCatalogBinding? catalog;

  List<ImageGenerationModelChoice> get _choices =>
      catalog?.choices ??
      [
        ImageGenerationModelChoice(
          selectorKey: binding.target.modelId,
          profileName: '',
          binding: binding,
          isDefault: true,
        ),
      ];

  ImageGenerationModelChoice get _defaultChoice =>
      catalog?.defaultChoice ?? _choices.first;

  bool get _hasMultipleModels => _choices.length > 1;

  static ImageGenerationOptions _optionsOf(MediaGenerationBinding b) =>
      b.image ??
      const ImageGenerationOptions(ImageGenerationProtocol.openaiImages);

  bool get _anySupportsReferenceImages => _choices.any(
    (c) => _optionsOf(c.binding).protocol.supportsReferenceImages,
  );

  bool get _anySupportsMask =>
      _choices.any((c) => _optionsOf(c.binding).protocol.supportsMask);

  bool get _anySupportsCount =>
      _choices.any((c) => _optionsOf(c.binding).protocol.supportsCount);

  bool get _anySupportsBackground =>
      _choices.any((c) => _optionsOf(c.binding).protocol.supportsBackground);

  bool get _anySupportsOutputFormat =>
      _choices.any((c) => _optionsOf(c.binding).protocol.supportsOutputFormat);

  bool get _anySupportsNegativePrompt => _choices.any(
    (c) => _optionsOf(c.binding).protocol.supportsNegativePrompt,
  );

  bool get _anySupportsQuality =>
      _choices.any((c) => _optionsOf(c.binding).protocol.supportsQuality);

  bool get _anySupportsSize =>
      _choices.any((c) => _optionsOf(c.binding).protocol.supportsSize);

  int get _maxReferenceImages => _choices.fold<int>(0, (acc, c) {
    final n = _optionsOf(c.binding).protocol.maxReferenceImages;
    return n > acc ? n : acc;
  });

  Map<String, MediaParameter> get _mergedCustomParameters {
    final merged = <String, MediaParameter>{};
    for (final choice in _choices) {
      for (final entry in _optionsOf(choice.binding).custom.entries) {
        merged.putIfAbsent(entry.key, () => entry.value);
      }
    }
    return merged;
  }

  /// 按 `model` 入参定位目标模型；未指定时返回默认模型，无法匹配时返回 null。
  ImageGenerationModelChoice? _resolveChoice(Object? rawModel) {
    if (rawModel == null) return _defaultChoice;
    if (rawModel is! String) return null;
    final trimmed = rawModel.trim();
    if (trimmed.isEmpty) return _defaultChoice;
    for (final choice in _choices) {
      if (choice.selectorKey == trimmed) return choice;
    }
    final byModelId = [
      for (final choice in _choices)
        if (choice.binding.target.modelId == trimmed) choice,
    ];
    if (byModelId.length == 1) return byModelId.single;
    return null;
  }

  @override
  String get name => toolName;

  @override
  String get description {
    final defaultId = _defaultChoice.selectorKey;
    final base = _anySupportsReferenceImages
        ? '调用已配置的图像模型生成图片，或基于参考图进行编辑重绘，并将结果保存为会话图片附件。'
        : '调用已配置的图像模型，根据提示词生成图片并返回会话图片附件。';
    const presentationHint =
        '生成后若需向用户展示，在正文中使用 ![说明](attachment:<ID>) 引用返回的图片附件。';
    if (_hasMultipleModels) {
      final names = _choices.map((c) => c.selectorKey).join('、');
      return '$base 默认模型：$defaultId；可通过 model 参数在已配置模型（$names）间按需切换。$presentationHint';
    }
    return '$base 当前模型：$defaultId。$presentationHint';
  }

  @override
  String get promptSnippet {
    if (_hasMultipleModels) {
      return '用户要求画图、生图、改图或切换生图模型时使用；省略 model 使用默认模型，传入 model 可在已配置图像模型间选择，并支持提示词、画幅规格及最多 $_maxReferenceImages 张参考图。';
    }
    return _anySupportsReferenceImages
        ? '用户要求画图、生图、改图或基于参考图创作时使用；传入提示词、比例/规格及可选参考图附件 ID/文件名或工作区相对路径。'
        : '用户要求画图或生成图片时使用，传入提示词与画幅规格参数。';
  }

  @override
  Set<String> get requiredCapabilities => const {'image_generation'};

  @override
  ToolPolicy get defaultPolicy => ToolPolicy.ask;

  @override
  ToolSource get source => ToolSource(
    kind: ToolSourceKind.builtIn,
    id: 'builtIn',
    originalName: name,
    definitionRevision: definitionDigest([
      name,
      description,
      inputSchema,
      catalog?.revision ?? binding.revision,
    ]),
  );

  String _modelEnumDescription() {
    final summaries = <String>[];
    for (final choice in _choices) {
      final protocol = _optionsOf(choice.binding).protocol;
      final tags = [
        if (choice.isDefault) '默认',
        protocol.label,
        if (protocol.supportsReferenceImages)
          '最多 ${protocol.maxReferenceImages} 张参考图',
        if (protocol.supportsMask) '蒙版重绘',
        if (protocol.supportsBackground) '透明背景',
        if (choice.note != null && choice.note!.isNotEmpty) choice.note!,
      ].join('，');
      summaries.add('${choice.selectorKey}（$tags）');
    }
    return '可选：指定本次生图模型（不填默认使用 ${_defaultChoice.selectorKey}）。可用模型：${summaries.join('；')}。';
  }

  @override
  Map<String, dynamic> get inputSchema {
    final custom = _mergedCustomParameters;
    final onlyTierSize = _choices.every(
      (c) => _optionsOf(c.binding).protocol.usesTierSize,
    );
    final properties = <String, Object?>{
      'prompt': {
        'type': 'string',
        'description': '描述图片主体、构图、光线、风格、文字细节，或基于参考图的修改要求。',
        'minLength': 1,
        'maxLength': _maxPromptLength,
      },
      'description': toolDescriptionSchemaProperty,
      if (_hasMultipleModels)
        'model': {
          'type': 'string',
          'enum': [for (final c in _choices) c.selectorKey],
          'description': _modelEnumDescription(),
        },
      'aspect_ratio': {
        'type': 'string',
        'enum': _aspectRatios,
        'description': '画面宽高比，如 1:1、16:9、9:16、4:3、3:4。',
      },
      if (_anySupportsSize)
        'size': {
          'type': 'string',
          'description': onlyTierSize
              ? '分辨率档位，如 1K、2K、4K。'
              : '像素宽度x高度（如 1536x1024）、分辨率档位（如 1K/2K/4K）或 auto。',
        },
      if (_anySupportsQuality)
        'quality': {
          'type': 'string',
          'enum': _qualities,
          'description': '输出画质档位。',
        },
      if (_anySupportsBackground)
        'background': {
          'type': 'string',
          'enum': _backgrounds,
          'description': '背景类型；透明背景需配 PNG 或 WebP。',
        },
      if (_anySupportsOutputFormat)
        'output_format': {
          'type': 'string',
          'enum': _formats,
          'description': '输出图片格式。',
        },
      if (_anySupportsCount)
        'count': {
          'type': 'integer',
          'minimum': 1,
          'maximum': 4,
          'description': '一次生成的图片张数（1–4，默认 1）。',
        },
      if (_anySupportsNegativePrompt)
        'negative_prompt': {
          'type': 'string',
          'description': '不希望出现在画面中的元素。',
          'maxLength': 4000,
        },
      if (_anySupportsReferenceImages)
        'reference_images': {
          'type': 'array',
          'maxItems': _maxReferenceImages,
          'items': {'type': 'string'},
          'description':
              '参考图或待编辑原图（最多 $_maxReferenceImages 张），填会话图片附件 ID（见 <attached_image> 的 id）、附件名或工作区相对路径。',
        },
      if (_anySupportsMask)
        'mask_image': {
          'type': 'string',
          'description': '可选局部重绘透明 PNG 蒙版（会话图片附件 ID、附件名或工作区相对路径，配合首张参考图使用）。',
        },
      for (final MapEntry(:key, :value) in custom.entries) key: value.schema,
    };
    final defaultCustom = _optionsOf(_defaultChoice.binding).custom;
    return {
      'type': 'object',
      'additionalProperties': false,
      'required': [
        'prompt',
        if (!_hasMultipleModels)
          for (final entry in defaultCustom.entries)
            if (entry.value.required) entry.key,
      ],
      'properties': properties,
    };
  }

  Set<String> _allowedKeysFor(ImageGenerationOptions options) {
    final protocol = options.protocol;
    return {
      'prompt',
      'description',
      if (_hasMultipleModels) 'model',
      'aspect_ratio',
      if (protocol.supportsSize) 'size',
      if (protocol.supportsQuality) 'quality',
      if (protocol.supportsBackground) 'background',
      if (protocol.supportsOutputFormat) 'output_format',
      if (protocol.supportsCount) 'count',
      if (protocol.supportsNegativePrompt) 'negative_prompt',
      if (protocol.supportsReferenceImages) 'reference_images',
      if (protocol.supportsMask) 'mask_image',
      ...options.custom.keys,
    };
  }

  @override
  String? validateArguments(Map<String, dynamic> arguments) {
    final prompt = arguments['prompt'];
    if (prompt is! String ||
        prompt.trim().isEmpty ||
        prompt.length > _maxPromptLength) {
      return '请输入 1–32,000 字符的生图提示词';
    }
    if (arguments.containsKey('model') && !_hasMultipleModels) {
      return '当前仅配置了一个默认图像模型（${_defaultChoice.selectorKey}），无需传入 model 参数';
    }
    final choice = _resolveChoice(arguments['model']);
    if (choice == null) {
      final names = _choices.map((c) => c.selectorKey).join('、');
      return '未找到图像模型「${arguments['model']}」，可用模型：$names';
    }

    final options = _optionsOf(choice.binding);
    final protocol = options.protocol;
    final allowedKeys = _allowedKeysFor(options);
    final unsupported = arguments.keys
        .where((key) => !allowedKeys.contains(key))
        .toList();
    if (unsupported.isNotEmpty) {
      if (_hasMultipleModels) {
        return '所选模型「${choice.selectorKey}」（${protocol.label}）不支持参数 ${unsupported.join('、')}';
      }
      return '图像生成参数包含当前接口不支持的字段（${unsupported.join('、')}）';
    }
    if (arguments.containsKey('description') &&
        arguments['description'] is! String) {
      return '调用描述须为字符串';
    }
    if (arguments.containsKey('aspect_ratio')) {
      final ratio = arguments['aspect_ratio'];
      if (ratio is! String || !_aspectRatios.contains(ratio)) {
        return '画面比例无效，支持 ${_aspectRatios.join(' / ')}';
      }
    }
    if (arguments.containsKey('size')) {
      final size = arguments['size'];
      if (size is! String || !_sizePattern.hasMatch(size.trim())) {
        return '尺寸须为宽度x高度、1K/2K/4K 或 auto';
      }
    }
    if (arguments.containsKey('quality') &&
        !_qualities.contains(arguments['quality'])) {
      return '画质参数无效';
    }
    if (arguments.containsKey('background') &&
        !_backgrounds.contains(arguments['background'])) {
      return '背景类型参数无效';
    }
    if (arguments.containsKey('output_format') &&
        !_formats.contains(arguments['output_format'])) {
      return '图片输出格式无效';
    }
    if (arguments['background'] == 'transparent' &&
        arguments['output_format'] == 'jpeg') {
      return '透明背景需要 PNG 或 WebP 格式';
    }
    if (arguments.containsKey('count')) {
      final count = arguments['count'];
      if (count is! int || count < 1 || count > 4) {
        return '单次生成张数须为 1–4 的整数';
      }
    }
    if (arguments.containsKey('negative_prompt')) {
      final neg = arguments['negative_prompt'];
      if (neg is! String || neg.length > 4000) {
        return '负面提示词须为不超过 4,000 字符的文本';
      }
    }
    if (arguments.containsKey('reference_images')) {
      final refs = arguments['reference_images'];
      if (refs is! List ||
          refs.length > protocol.maxReferenceImages ||
          refs.any((e) => e is! String || e.trim().isEmpty)) {
        return '参考图须为最多 ${protocol.maxReferenceImages} 项的非空附件 ID、附件名或工作区相对路径列表';
      }
    }
    if (arguments.containsKey('mask_image')) {
      final mask = arguments['mask_image'];
      if (mask is! String || mask.trim().isEmpty) {
        return '蒙版图片须为非空附件名或工作区路径';
      }
      final refs = arguments['reference_images'];
      if (refs is! List || refs.isEmpty) {
        return '使用蒙版重绘时须同时提供 reference_images 原图';
      }
    }
    for (final MapEntry(:key, :value) in options.custom.entries) {
      if (arguments.containsKey(key)) {
        if (!value.accepts(arguments[key])) return '图像参数 $key 的类型或取值无效';
      } else if (value.required) {
        return '请填写图像参数 $key';
      }
    }
    return null;
  }

  @override
  String describeAction(Map<String, dynamic> arguments) {
    final targetChoice = _resolveChoice(arguments['model']) ?? _defaultChoice;
    final refs = arguments['reference_images'];
    final refCount = refs is List ? refs.length : 0;
    final parameters = [
      targetChoice.binding.target.modelId,
      if (refCount > 0) '参考图 $refCount 张',
      for (final field in const [
        'aspect_ratio',
        'size',
        'quality',
        'background',
        'output_format',
      ])
        if (arguments[field] case final String value when value.isNotEmpty)
          value,
      if (arguments['count'] case final int c when c > 1) '$c 张',
    ].join(' · ');
    return '$parameters\n${arguments['prompt'] ?? ''}';
  }

  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) async {
    final error = validateArguments(arguments);
    if (error != null) {
      return ToolOutcome.failure(error, errorCode: 'invalidArguments');
    }
    await context.checkPermission?.call();
    cancellation.throwIfCancelled();

    final targetChoice = _resolveChoice(arguments['model']) ?? _defaultChoice;
    final targetBinding = targetChoice.binding;
    final options = _optionsOf(targetBinding);
    final protocol = options.protocol;

    final rawRefs = arguments['reference_images'] is List
        ? (arguments['reference_images'] as List)
              .whereType<String>()
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty)
              .toList()
        : const <String>[];
    final rawMask = (arguments['mask_image'] as String?)?.trim();
    final effectiveAspectRatio =
        (arguments['aspect_ratio'] as String?) ?? options.defaultAspectRatio;
    final effectiveSize = (arguments['size'] as String?) ?? options.defaultSize;
    final effectiveQuality =
        (arguments['quality'] as String?) ?? options.defaultQuality;
    final effectiveFormat =
        (arguments['output_format'] as String?) ?? options.defaultOutputFormat;
    final effectiveBackground = arguments['background'] as String?;
    final effectiveCount = (arguments['count'] as int?) ?? 1;
    final effectiveNegative = (arguments['negative_prompt'] as String?)?.trim();

    try {
      final loadedRefs = <MediaInputImage>[];
      if (rawRefs.isNotEmpty) {
        onProgress?.call('正在读取参考图（${rawRefs.length} 张）');
        for (final ref in rawRefs) {
          loadedRefs.add(
            await MediaReferenceLoader.load(
              ref,
              context,
              cancellation,
              batchCount: rawRefs.length,
            ),
          );
        }
      }
      MediaInputImage? loadedMask;
      if (rawMask != null && rawMask.isNotEmpty) {
        loadedMask = await MediaReferenceLoader.load(
          rawMask,
          context,
          cancellation,
          requirePng: true,
        );
      }
      cancellation.throwIfCancelled();

      onProgress?.call(loadedRefs.isEmpty ? '正在生成图片' : '正在基于参考图创作');
      final extra = <String, Object?>{
        for (final key in options.custom.keys)
          if (arguments.containsKey(key)) key: arguments[key],
      };
      final result = await repository.generate(
        binding: targetBinding,
        expectedCatalogRevision: catalog?.revision,
        request: ImageGenerationRequest(
          prompt: (arguments['prompt'] as String).trim(),
          aspectRatio: effectiveAspectRatio,
          size: effectiveSize,
          quality: effectiveQuality,
          background: effectiveBackground,
          outputFormat: effectiveFormat,
          count: effectiveCount,
          negativePrompt: effectiveNegative,
          referenceImages: loadedRefs,
          maskImage: loadedMask,
          extraParameters: extra,
        ),
        cancellation: cancellation.whenCancelled,
        checkCancellation: cancellation.throwIfCancelled,
        onProgress: onProgress,
      );
      cancellation.throwIfCancelled();

      final artifactIds = <String>[];
      final imageSummaries = <Map<String, Object?>>[];
      for (var i = 0; i < result.images.length; i++) {
        final img = result.images[i];
        final suffix = result.images.length > 1 ? '-${i + 1}' : '';
        final attachment = await context.storage.registerBytes(
          conversationId: context.conversationId,
          name: '生成图片-${context.toolCallId}$suffix.${img.extension}',
          mimeType: img.mimeType,
          bytes: img.bytes,
        );
        artifactIds.add(attachment.id);
        imageSummaries.add({
          'attachmentId': attachment.id,
          'attachment': 'attachment:${attachment.id}',
          'name': attachment.name,
          'mimeType': attachment.mimeType,
          'sizeBytes': img.bytes.length,
          'width': ?(img.width ?? attachment.width),
          'height': ?(img.height ?? attachment.height),
        });
      }

      final mode = loadedMask != null
          ? 'inpaint'
          : loadedRefs.isNotEmpty
          ? 'edit'
          : 'generate';
      return ToolOutcome.success(
        jsonEncode({
          'kind': 'generate_image',
          'model': targetBinding.target.modelId,
          'protocol': protocol.name,
          'mode': mode,
          'aspectRatio': ?effectiveAspectRatio,
          'size': ?effectiveSize,
          'quality': ?effectiveQuality,
          'background': ?effectiveBackground,
          'outputFormat': ?effectiveFormat,
          if (loadedRefs.isNotEmpty)
            'referenceImages': [for (final ref in loadedRefs) ref.fileName],
          if (loadedMask != null) 'maskImage': loadedMask.fileName,
          if (result.revisedPrompt != null && result.revisedPrompt!.isNotEmpty)
            'revisedPrompt': result.revisedPrompt,
          if (result.text != null && result.text!.isNotEmpty)
            'text': result.text,
          'images': imageSummaries,
        }),
        artifacts: artifactIds,
      );
    } on CancelledFailure {
      return const ToolOutcome.cancelled('图像生成已停止');
    } on MediaApiFailure catch (error) {
      return ToolOutcome.failure(
        jsonEncode({
          'kind': 'generate_image',
          'model': targetBinding.target.modelId,
          'protocol': protocol.name,
          if (error.statusCode != null) 'statusCode': error.statusCode,
          'error': error.userMessage,
          if (error.taskId != null) 'taskId': error.taskId,
        }),
        errorCode: 'imageGenerationFailed',
      );
    } on Failure catch (error) {
      return ToolOutcome.failure(
        jsonEncode({
          'kind': 'generate_image',
          'model': targetBinding.target.modelId,
          'protocol': protocol.name,
          'error': error.userMessage,
        }),
        errorCode: 'imageGenerationFailed',
      );
    }
  }
}
