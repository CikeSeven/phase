import '../../core/error/failure.dart';
import 'api_protocol.dart';
import 'image_generation.dart';
import 'media_generation.dart';

typedef VideoParameter = MediaParameter;

/// 视频生成接口协议。
///
/// 保留历史枚举名（`seedance`、`openRouter`、`compatible`）以确保已存设置无缝迁移，
/// 并新增 Google Veo、OpenAI Sora、阿里云百炼通义万相与 xAI Grok 视频原生协议。
enum VideoGenerationProtocol {
  seedance(
    '火山方舟 / BytePlus',
    'contents/generations/tasks',
    '支持文生、首尾帧与多参考图，带音频与水印控制',
  ),
  openRouter('OpenRouter', 'videos', '统一视频聚合接口，自动拉取模型支持规格与首尾帧能力'),
  googleVeo('Google Gemini Veo', 'v1beta/models', 'Veo 2/3 长时异步生成，支持首尾帧与原声'),
  openaiSora('OpenAI Sora', 'videos', 'OpenAI /v1/videos 异步生成，支持首帧参考图'),
  dashScope(
    '阿里云百炼通义万相',
    'services/aigc/video-generation/video-synthesis',
    'DashScope 异步生成，支持首帧与首尾帧插值',
  ),
  xaiVideo('xAI Grok 视频', 'videos/generations', 'Grok Imagine 异步生成，支持首帧图生视频'),
  compatible('OpenAI 兼容网关', 'videos', '通用兼容聚合网关（支持状态与下载链接智能识别）');

  const VideoGenerationProtocol(this.label, this.endpoint, this.summary);

  final String label;
  final String endpoint;
  final String summary;

  bool get supportsFirstFrame => true;

  bool get supportsLastFrame =>
      this == seedance ||
      this == openRouter ||
      this == googleVeo ||
      this == dashScope;

  bool get supportsReferenceImages => this == seedance || this == openRouter;

  bool get supportsRemoteCancel => this == seedance || this == openaiSora;

  bool get supportsResume => true;

  List<String> get capabilityLabels => [
    '文生视频',
    if (supportsFirstFrame) '首帧图生',
    if (supportsLastFrame) '首尾帧',
    if (supportsReferenceImages) '参考图',
    if (this == seedance ||
        this == openRouter ||
        this == googleVeo ||
        this == dashScope)
      '原声音频',
  ];

  bool compatibleWith(ApiProtocol apiProtocol) {
    if (apiProtocol == ApiProtocol.googleGenerativeAi) {
      return this == googleVeo;
    }
    return this != googleVeo;
  }

  static VideoGenerationProtocol forBaseUrl(String url) =>
      infer(apiProtocol: ApiProtocol.openaiCompletions, baseUrl: url);

  static VideoGenerationProtocol infer({
    required ApiProtocol apiProtocol,
    required String baseUrl,
    String? modelId,
  }) {
    if (apiProtocol == ApiProtocol.googleGenerativeAi) return googleVeo;
    final lowerModel = (modelId ?? '').trim().toLowerCase();
    final base = Uri.tryParse(baseUrl);
    final host = (base?.host ?? '').toLowerCase();
    if (host == 'openrouter.ai' || host.endsWith('.openrouter.ai')) {
      return openRouter;
    }
    if (host == 'api.openai.com' || lowerModel.startsWith('sora')) {
      return openaiSora;
    }
    if (host.endsWith('.volces.com') ||
        host.endsWith('.bytepluses.com') ||
        lowerModel.contains('seedance') ||
        (base?.pathSegments.contains('v3') ?? false)) {
      return seedance;
    }
    if (host.contains('dashscope') ||
        host.endsWith('.maas.aliyuncs.com') ||
        lowerModel.startsWith('wanx') ||
        lowerModel.startsWith('wan2.')) {
      return dashScope;
    }
    if (host == 'api.x.ai' ||
        host.endsWith('.x.ai') ||
        lowerModel.contains('grok-imagine-video')) {
      return xaiVideo;
    }
    return compatible;
  }

  Map<String, MediaParameter> get parameters => switch (this) {
    seedance => const {
      'duration': MediaParameter('integer', '时长（秒）。取值依所选模型而定。'),
      'ratio': MediaParameter('string', '画面宽高比，如 16:9、9:16、1:1 或 adaptive。'),
      'resolution': MediaParameter('string', '画面分辨率，如 480p、720p 或 1080p。'),
      'generate_audio': MediaParameter('boolean', '是否生成同步音频。'),
      'watermark': MediaParameter('boolean', '是否添加水印。'),
    },
    openRouter => const {
      'duration': MediaParameter('integer', '时长（秒）。取值依所选模型而定。'),
      'aspect_ratio': MediaParameter('string', '画面宽高比，如 16:9、9:16 或 1:1。'),
      'resolution': MediaParameter('string', '画面分辨率，如 720p 或 1080p。'),
      'generate_audio': MediaParameter('boolean', '是否生成音频。'),
    },
    googleVeo => const {
      'aspect_ratio': MediaParameter(
        'string',
        '画面宽高比。',
        allowed: ['16:9', '9:16'],
      ),
      'resolution': MediaParameter(
        'string',
        '画面分辨率。',
        allowed: ['720p', '1080p'],
      ),
      'duration': MediaParameter(
        'integer',
        '视频时长（秒），通常为 4、6 或 8 秒。',
        allowed: [4, 5, 6, 8],
      ),
      'generate_audio': MediaParameter('boolean', '是否生成同步音频（Veo 3+ 支持）。'),
      'negative_prompt': MediaParameter('string', '不希望出现在视频中的内容。'),
    },
    openaiSora => const {
      'seconds': MediaParameter('integer', '视频时长（秒），如 4、8 或 12。'),
      'size': MediaParameter('string', '视频像素宽高，如 1280x720、720x1280、1792x1024。'),
    },
    dashScope => const {
      'resolution': MediaParameter('string', '画面分辨率档位，如 480P、720P 或 1080P。'),
      'size': MediaParameter('string', '视频像素宽高（星号分隔，如 1280*720）。'),
      'duration': MediaParameter('integer', '视频时长（秒），如 5 或 10。'),
      'negative_prompt': MediaParameter('string', '不希望出现在视频中的元素。'),
      'audio': MediaParameter('boolean', '是否生成配音/音效（部分模型支持）。'),
      'prompt_extend': MediaParameter('boolean', '是否启用提示词智能扩写。'),
      'watermark': MediaParameter('boolean', '是否添加水印。'),
    },
    xaiVideo => const {
      'duration': MediaParameter('integer', '视频时长（秒），通常 1–15 秒。'),
      'aspect_ratio': MediaParameter('string', '画面宽高比，如 16:9、9:16 或 1:1。'),
      'resolution': MediaParameter('string', '画面分辨率，如 480p、720p 或 1080p。'),
    },
    compatible => const {
      'seconds': MediaParameter('integer', '时长（秒）。取值依所选网关模型而定。'),
      'size': MediaParameter('string', '视频的宽度x高度，如 1280x720。'),
      'aspect_ratio': MediaParameter('string', '画面宽高比，如 16:9 或 9:16。'),
      'resolution': MediaParameter('string', '画面分辨率，如 720p 或 1080p。'),
    },
  };
}

class VideoGenerationOptions {
  const VideoGenerationOptions(
    this.protocol, {
    this.preset,
    this.custom = const {},
    this.supportsFirstFrame,
    this.supportsLastFrame,
    this.supportsReferenceImages,
  });

  final VideoGenerationProtocol protocol;
  final Map<String, MediaParameter>? preset;
  final Map<String, MediaParameter> custom;
  final bool? supportsFirstFrame;
  final bool? supportsLastFrame;
  final bool? supportsReferenceImages;

  bool get effectiveSupportsFirstFrame =>
      supportsFirstFrame ?? protocol.supportsFirstFrame;

  bool get effectiveSupportsLastFrame =>
      supportsLastFrame ?? protocol.supportsLastFrame;

  bool get effectiveSupportsReferenceImages =>
      supportsReferenceImages ?? protocol.supportsReferenceImages;

  Map<String, MediaParameter> get parameters => {
    ...(preset ?? protocol.parameters),
    ...custom,
  };

  Map<String, Object?> toJson() => {
    'protocol': protocol.name,
    if (preset case final fields?)
      'preset': {
        for (final entry in fields.entries) entry.key: entry.value.toJson(),
      },
    'custom': {
      for (final MapEntry(:key, :value) in custom.entries) key: value.toJson(),
    },
    'supportsFirstFrame': ?supportsFirstFrame,
    'supportsLastFrame': ?supportsLastFrame,
    'supportsReferenceImages': ?supportsReferenceImages,
  };

  factory VideoGenerationOptions.fromJson(Map<String, dynamic> value) =>
      VideoGenerationOptions(
        VideoGenerationProtocol.values.byName(value['protocol'] as String),
        preset: value.containsKey('preset')
            ? MediaParameter.parseFields(value['preset'])
            : null,
        custom: MediaParameter.parseFields(
          value['custom'] ?? <String, dynamic>{},
        ),
        supportsFirstFrame: value['supportsFirstFrame'] as bool?,
        supportsLastFrame: value['supportsLastFrame'] as bool?,
        supportsReferenceImages: value['supportsReferenceImages'] as bool?,
      );

  static Map<String, MediaParameter> parseCustomText(String text) =>
      MediaParameter.parseCustomText(text);
}

class VideoCatalogModel {
  const VideoCatalogModel(
    this.id,
    this.label, {
    this.preset,
    this.supportsFirstFrame,
    this.supportsLastFrame,
    this.supportsReferenceImages,
  });

  final String id;
  final String label;
  final Map<String, MediaParameter>? preset;
  final bool? supportsFirstFrame;
  final bool? supportsLastFrame;
  final bool? supportsReferenceImages;

  static final _videoId = RegExp(
    r'seedance|\b(?:veo|sora|kling|wan|wanx|hailuo|vidu|luma|runway|pika|cogvideo|hunyuan-video)(?:[-_/ .]|\d|$)|(?:^|[-_/])video(?:[-_/]|$)',
    caseSensitive: false,
  );

  static bool advertisesVideo(Object? id) =>
      id is String && _videoId.hasMatch(id);

  static List<VideoCatalogModel> readList(
    Object? data,
    VideoGenerationProtocol protocol, {
    bool isGoogle = false,
  }) {
    if (data is! List) throw const OperationFailure('服务商未返回有效的视频模型列表');
    final candidates = <VideoCatalogModel>[];
    final identified = <VideoCatalogModel>[];
    final ids = <String>{};
    for (final item in data.whereType<Map<String, dynamic>>()) {
      final rawId = isGoogle ? item['name'] : item['id'];
      if (rawId is! String || rawId.isEmpty || rawId.length > 256) continue;
      final id = isGoogle && rawId.startsWith('models/')
          ? rawId.substring('models/'.length)
          : rawId;
      if (!ids.add(id)) continue;
      final rawLabel = isGoogle ? item['displayName'] : item['name'];
      final label = rawLabel is String && rawLabel.trim().isNotEmpty
          ? rawLabel.trim()
          : id;
      final modalities = item['modalities'] ?? item['architecture'];
      final outputs = modalities is Map
          ? modalities['output_modalities']
          : null;
      final methods = item['supportedGenerationMethods'];
      final isVideo =
          protocol == VideoGenerationProtocol.openRouter ||
          item['domain'] == 'VideoGeneration' ||
          (outputs is List && outputs.contains('video')) ||
          (methods is List && methods.contains('predictLongRunning')) ||
          advertisesVideo(id);
      final openRouterMeta = protocol == VideoGenerationProtocol.openRouter
          ? _routerMeta(item)
          : null;
      final model = VideoCatalogModel(
        id,
        label,
        preset: openRouterMeta != null
            ? openRouterMeta.preset
            : isVideo
            ? protocol.parameters
            : null,
        supportsFirstFrame: openRouterMeta?.supportsFirstFrame,
        supportsLastFrame: openRouterMeta?.supportsLastFrame,
        supportsReferenceImages: openRouterMeta?.supportsReferenceImages,
      );
      if (outputs is! List || outputs.isEmpty) candidates.add(model);
      if (isVideo) identified.add(model);
    }
    return identified.isNotEmpty ||
            protocol != VideoGenerationProtocol.compatible
        ? identified
        : candidates;
  }

  static ({
    Map<String, MediaParameter> preset,
    bool? supportsFirstFrame,
    bool? supportsLastFrame,
    bool? supportsReferenceImages,
  })
  _routerMeta(Map<String, dynamic> item) {
    final fields = VideoGenerationProtocol.openRouter.parameters;
    final result = <String, MediaParameter>{};
    for (final (field, key) in const [
      ('duration', 'supported_durations'),
      ('aspect_ratio', 'supported_aspect_ratios'),
      ('resolution', 'supported_resolutions'),
    ]) {
      final supported = item[key];
      final base = fields[field]!;
      if (supported is List && supported.isNotEmpty) {
        final choices = supported.where(base.accepts).toSet().take(30).toList();
        if (choices.isNotEmpty) {
          result[field] = MediaParameter(
            base.type,
            base.description,
            allowed: choices,
          );
        }
      }
    }
    if (item['generate_audio'] == true) {
      result['generate_audio'] = fields['generate_audio']!;
    }
    final supportedParams = item['supported_parameters'];
    final paramSet = supportedParams is List
        ? supportedParams.whereType<String>().toSet()
        : null;
    final rawFrameImages = item['supported_frame_images'];
    final supportsFirst = paramSet != null
        ? paramSet.contains('frame_images') ||
              paramSet.contains('input_reference')
        : (rawFrameImages is bool ? rawFrameImages : null);
    final supportsLast = paramSet != null
        ? paramSet.contains('frame_images')
        : (rawFrameImages is bool ? rawFrameImages : null);
    final supportsRefs = paramSet?.contains('input_references');
    return (
      preset: result,
      supportsFirstFrame: supportsFirst,
      supportsLastFrame: supportsLast,
      supportsReferenceImages: supportsRefs,
    );
  }
}

/// 一次视频生成或任务续查的完整请求参数。
class VideoGenerationRequest {
  const VideoGenerationRequest({
    required this.prompt,
    this.parameters = const {},
    this.firstFrame,
    this.lastFrame,
    this.referenceImages = const [],
    this.resumeTaskId,
  });

  final String prompt;
  final Map<String, Object?> parameters;
  final MediaInputImage? firstFrame;
  final MediaInputImage? lastFrame;
  final List<MediaInputImage> referenceImages;
  final String? resumeTaskId;

  bool get isResume => resumeTaskId?.trim().isNotEmpty ?? false;

  String get mode {
    if (isResume) return 'resume';
    if (firstFrame != null && lastFrame != null) return 'first_last_frame';
    if (firstFrame != null) return 'image_to_video';
    if (referenceImages.isNotEmpty) return 'reference_to_video';
    return 'text_to_video';
  }
}

/// 视频生成完成后的远端回执信息（含任务 ID 与可选远端元数据）。
class VideoGenerationResult {
  const VideoGenerationResult({
    required this.taskId,
    this.remoteDurationSeconds,
    this.remoteResolution,
  });

  final String taskId;
  final double? remoteDurationSeconds;
  final String? remoteResolution;
}
