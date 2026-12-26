import 'dart:convert';
import 'dart:typed_data';

import '../../core/error/failure.dart';
import 'api_protocol.dart';
import 'media_generation.dart';

/// 图像生成与编辑接口协议。
///
/// 覆盖 OpenAI Images/Edits、Google Gemini 原生生图（Nano Banana）、Google Imagen、
/// OpenRouter 多模态对话生图、火山方舟 Seedream、阿里云百炼 DashScope 与 xAI Grok。
enum ImageGenerationProtocol {
  openaiImages('OpenAI 图像接口', 'images/generations', '标准文生图与 multipart 改图'),
  geminiNative(
    'Gemini 原生生图',
    'v1beta/models',
    'generateContent 图像输出，支持多参考图与高分比例',
  ),
  googleImagen(
    'Google Imagen',
    'v1beta/models',
    'Imagen 3 / 4 高清文生图（:predict）',
  ),
  openRouterChat(
    'OpenRouter 对话生图',
    'chat/completions',
    '经 modalities=["image","text"] 生成与参考图编辑',
  ),
  volcengineSeedream(
    '火山方舟 Seedream',
    'images/generations',
    '支持单/多图参考、1K–4K 分辨率与水印开关',
  ),
  dashScope(
    '阿里云百炼万相 / Qwen',
    'services/aigc/text2image/image-synthesis',
    'DashScope 异步生图与负面提示词控制',
  ),
  xaiImages('xAI Grok 图像', 'images/generations', 'Grok 图像生成与参考图编辑');

  const ImageGenerationProtocol(this.label, this.endpoint, this.summary);

  final String label;
  final String endpoint;
  final String summary;

  bool get supportsReferenceImages => this != googleImagen && this != dashScope;

  bool get supportsMask => this == openaiImages;

  bool get supportsCount =>
      this == openaiImages ||
      this == googleImagen ||
      this == volcengineSeedream ||
      this == dashScope ||
      this == xaiImages;

  bool get supportsBackground => this == openaiImages;

  bool get supportsOutputFormat => this == openaiImages || this == googleImagen;

  bool get supportsNegativePrompt => this == dashScope;

  bool get supportsQuality => this == openaiImages || this == xaiImages;

  bool get supportsSize =>
      this == openaiImages ||
      this == geminiNative ||
      this == googleImagen ||
      this == openRouterChat ||
      this == volcengineSeedream ||
      this == dashScope ||
      this == xaiImages;

  int get maxReferenceImages => switch (this) {
    openaiImages => 16,
    geminiNative => 16,
    openRouterChat => 16,
    volcengineSeedream => 16,
    xaiImages => 16,
    googleImagen || dashScope => 0,
  };

  /// 该协议是否使用分辨率档位（1K / 2K / 4K）而非像素宽高（WxH）。
  bool get usesTierSize =>
      this == geminiNative ||
      this == googleImagen ||
      this == openRouterChat ||
      this == volcengineSeedream ||
      this == xaiImages;

  List<String> get capabilityLabels => [
    '文生图',
    if (supportsReferenceImages) '参考图改图',
    if (supportsMask) '蒙版重绘',
    if (supportsCount) '多图生成',
    if (supportsBackground) '透明背景',
  ];

  /// 依据服务商协议、基础地址与模型 ID 推断最佳默认图像协议。
  static ImageGenerationProtocol infer({
    required ApiProtocol apiProtocol,
    required String baseUrl,
    String? modelId,
  }) {
    final lowerModel = (modelId ?? '').trim().toLowerCase();
    if (apiProtocol == ApiProtocol.googleGenerativeAi) {
      return lowerModel.contains('imagen') ? googleImagen : geminiNative;
    }
    final base = Uri.tryParse(baseUrl);
    final host = (base?.host ?? '').toLowerCase();
    if (host == 'openrouter.ai' || host.endsWith('.openrouter.ai')) {
      return openRouterChat;
    }
    if (host.endsWith('.volces.com') ||
        host.endsWith('.bytepluses.com') ||
        lowerModel.contains('seedream')) {
      return volcengineSeedream;
    }
    if (host.contains('dashscope') ||
        host.endsWith('.maas.aliyuncs.com') ||
        lowerModel.startsWith('wanx') ||
        lowerModel.startsWith('wan2.') ||
        lowerModel.startsWith('qwen-image')) {
      return dashScope;
    }
    if (host == 'api.x.ai' ||
        host.endsWith('.x.ai') ||
        lowerModel.contains('grok-2-image') ||
        lowerModel.contains('grok-imagine-image')) {
      return xaiImages;
    }
    return openaiImages;
  }

  /// 当前协议是否适用于给定底层服务商协议。
  bool compatibleWith(ApiProtocol apiProtocol) {
    if (apiProtocol == ApiProtocol.googleGenerativeAi) {
      return this == geminiNative || this == googleImagen;
    }
    return this != geminiNative && this != googleImagen;
  }
}

/// 图像生成默认配置与自定义透传字段。
class ImageGenerationOptions {
  const ImageGenerationOptions(
    this.protocol, {
    this.defaultAspectRatio,
    this.defaultSize,
    this.defaultQuality,
    this.defaultOutputFormat,
    this.custom = const {},
  });

  final ImageGenerationProtocol protocol;
  final String? defaultAspectRatio;
  final String? defaultSize;
  final String? defaultQuality;
  final String? defaultOutputFormat;
  final Map<String, MediaParameter> custom;

  Map<String, Object?> toJson() => {
    'protocol': protocol.name,
    if (defaultAspectRatio != null && defaultAspectRatio!.isNotEmpty)
      'defaultAspectRatio': defaultAspectRatio,
    if (defaultSize != null && defaultSize!.isNotEmpty)
      'defaultSize': defaultSize,
    if (defaultQuality != null && defaultQuality!.isNotEmpty)
      'defaultQuality': defaultQuality,
    if (defaultOutputFormat != null && defaultOutputFormat!.isNotEmpty)
      'defaultOutputFormat': defaultOutputFormat,
    if (custom.isNotEmpty)
      'custom': {
        for (final MapEntry(:key, :value) in custom.entries)
          key: value.toJson(),
      },
  };

  factory ImageGenerationOptions.fromJson(Map<String, dynamic> value) {
    final rawProtocol = value['protocol'] as String? ?? 'openaiImages';
    final protocol = ImageGenerationProtocol.values.firstWhere(
      (item) => item.name == rawProtocol,
      orElse: () => ImageGenerationProtocol.openaiImages,
    );
    return ImageGenerationOptions(
      protocol,
      defaultAspectRatio: _cleanOptional(value['defaultAspectRatio']),
      defaultSize: _cleanOptional(value['defaultSize']),
      defaultQuality: _cleanOptional(value['defaultQuality']),
      defaultOutputFormat: _cleanOptional(value['defaultOutputFormat']),
      custom: value['custom'] is Map<String, dynamic>
          ? MediaParameter.parseFields(value['custom'])
          : const {},
    );
  }

  static String? _cleanOptional(Object? raw) {
    if (raw is! String) return null;
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  /// 按当前协议清理不兼容的默认规格选项，避免切换协议后残留无效字段。
  ImageGenerationOptions normalizedForProtocol() {
    final cleanSize = defaultSize != null && defaultSize!.isNotEmpty
        ? (protocol.usesTierSize
              ? (const {
                      '512',
                      '1K',
                      '2K',
                      '4K',
                    }.contains(defaultSize!.toUpperCase())
                    ? defaultSize!.toUpperCase()
                    : null)
              : (RegExp(r'^[1-9][0-9]{2,3}[xX*][1-9][0-9]{2,3}$')
                        .hasMatch(defaultSize!)
                    ? defaultSize!
                    : null))
        : null;
    return ImageGenerationOptions(
      protocol,
      defaultAspectRatio: defaultAspectRatio,
      defaultSize: cleanSize,
      defaultQuality: protocol.supportsQuality ? defaultQuality : null,
      defaultOutputFormat: protocol.supportsOutputFormat
          ? defaultOutputFormat
          : null,
      custom: custom,
    );
  }
}

/// 供 AI 在 `generate_image` 中手动切换的备选生图模型配置（支持跨服务商与独立协议）。
class ImageModelPreset {
  const ImageModelPreset({
    required this.target,
    required this.options,
    this.note,
  });

  final MediaGenerationTarget target;
  final ImageGenerationOptions options;

  /// 可选用途备注（如「擅长中文排版」「写实人像」），会向 AI 展示以辅助选型。
  final String? note;

  Map<String, Object?> toJson() => {
    'profileId': target.profileId,
    'modelId': target.modelId,
    'image': options.toJson(),
    if (note != null && note!.trim().isNotEmpty) 'note': note!.trim(),
  };

  static ImageModelPreset? tryFromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final profileId = raw['profileId'];
    final modelId = raw['modelId'];
    if (profileId is! String ||
        profileId.trim().isEmpty ||
        modelId is! String ||
        modelId.trim().isEmpty ||
        modelId.length > 256) {
      return null;
    }
    final rawImage = raw['image'];
    final options = rawImage is Map<String, dynamic>
        ? ImageGenerationOptions.fromJson(rawImage)
        : const ImageGenerationOptions(ImageGenerationProtocol.openaiImages);
    final rawNote = raw['note'];
    final cleanNote = rawNote is String && rawNote.trim().isNotEmpty
        ? rawNote.trim()
        : null;
    return ImageModelPreset(
      target: (profileId: profileId.trim(), modelId: modelId.trim()),
      options: options,
      note: cleanNote != null && cleanNote.length > 160
          ? cleanNote.substring(0, 160)
          : cleanNote,
    );
  }
}

/// 远端模型目录中的图像模型候选条目。
class ImageCatalogModel {
  const ImageCatalogModel(this.id, this.label, {this.isDedicatedImage = false});

  final String id;
  final String label;
  final bool isDedicatedImage;

  static final _imageId = RegExp(
    r'gpt-image|dall-e|imagen|seedream|cogview|kolors|wanx|qwen-image|flux|ideogram|recraft|midjourney|stable-diffusion|sdxl|grok-2-image|grok-imagine-image|(?:^|[-_/])image(?:[-_/]|$)',
    caseSensitive: false,
  );

  static bool advertisesImage(Object? id) =>
      id is String && _imageId.hasMatch(id);

  static List<ImageCatalogModel> readList(
    Object? data, {
    bool isGoogle = false,
  }) {
    if (data is! List) throw const OperationFailure('服务商未返回有效的图像模型列表');
    final identified = <ImageCatalogModel>[];
    final others = <ImageCatalogModel>[];
    final seen = <String>{};
    for (final item in data.whereType<Map<String, dynamic>>()) {
      final rawId = isGoogle ? item['name'] : item['id'];
      if (rawId is! String || rawId.isEmpty || rawId.length > 256) continue;
      final id = isGoogle && rawId.startsWith('models/')
          ? rawId.substring('models/'.length)
          : rawId;
      if (!seen.add(id)) continue;
      final rawLabel = isGoogle ? item['displayName'] : item['name'];
      final label = rawLabel is String && rawLabel.trim().isNotEmpty
          ? rawLabel.trim()
          : id;
      final modalities = item['modalities'] ?? item['architecture'];
      final outputs = modalities is Map
          ? modalities['output_modalities']
          : null;
      final methods = item['supportedGenerationMethods'];
      final isImage =
          (outputs is List && outputs.contains('image')) ||
          (methods is List && methods.contains('predict')) ||
          item['domain'] == 'ImageGeneration' ||
          advertisesImage(id);
      final model = ImageCatalogModel(id, label, isDedicatedImage: isImage);
      if (isImage) {
        identified.add(model);
      } else {
        others.add(model);
      }
    }
    return [...identified, ...others];
  }
}

/// 标准化后的输入参考图或蒙版图片（已做魔数校验与体积控制）。
class MediaInputImage {
  const MediaInputImage({
    required this.bytes,
    required this.mimeType,
    required this.fileName,
    this.width,
    this.height,
  });

  final Uint8List bytes;
  final String mimeType;
  final String fileName;
  final int? width;
  final int? height;

  String toDataUrl() => 'data:$mimeType;base64,${base64Encode(bytes)}';
}

class ImageGenerationRequest {
  const ImageGenerationRequest({
    required this.prompt,
    this.aspectRatio,
    this.size,
    this.quality,
    this.background,
    this.outputFormat,
    this.count = 1,
    this.negativePrompt,
    this.referenceImages = const [],
    this.maskImage,
    this.extraParameters = const {},
  });

  final String prompt;
  final String? aspectRatio;
  final String? size;
  final String? quality;
  final String? background;
  final String? outputFormat;
  final int count;
  final String? negativePrompt;
  final List<MediaInputImage> referenceImages;
  final MediaInputImage? maskImage;
  final Map<String, Object?> extraParameters;

  bool get isEdit => referenceImages.isNotEmpty || maskImage != null;
}

typedef GeneratedImage = ({
  Uint8List bytes,
  String mimeType,
  String extension,
  int? width,
  int? height,
});

/// 一次图像生成或编辑调用的完整输出（支持多图、改写提示词与模型附带说明文本）。
class ImageGenerationResult {
  const ImageGenerationResult({
    required this.images,
    this.revisedPrompt,
    this.text,
  });

  final List<GeneratedImage> images;
  final String? revisedPrompt;
  final String? text;
}
