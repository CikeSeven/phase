import 'package:json_annotation/json_annotation.dart';

import 'reasoning_effort.dart';

part 'profile_model.g.dart';

/// 服务商下的一个模型配置；能力由用户显式设置并在请求时遵守。
@JsonSerializable()
class ProfileModel {
  const ProfileModel({
    required this.id,
    this.displayName,
    this.enabled = true,
    // 工具与图片按原型的宽松默认开启，确定不支持的模型由用户关闭；
    // 推理、音频与视频仅在显式声明支持时随请求下发（对齐 Codex default_input_modalities）。
    this.supportsReasoning = false,
    this.reasoningEfforts,
    this.supportsTools = true,
    this.supportsImages = true,
    this.supportsAudio = false,
    this.supportsVideo = false,
    this.contextWindow,
    this.maxOutputTokens,
    this.temperature,
    this.topP,
    this.extraBody,
  });

  /// 请求中使用的模型 id（如 `deepseek-reasoner`）。
  final String id;

  /// 展示名；为空时展示 [id]。
  final String? displayName;

  /// 只有启用的模型才进入聊天选择列表。
  final bool enabled;

  final bool supportsReasoning;

  /// 自定义支持的推理等级范围；为空时按模型默认规则解析。
  @JsonKey(
    fromJson: parseReasoningEffortsJson,
    toJson: encodeReasoningEffortsJson,
    includeIfNull: false,
  )
  final List<ReasoningEffort>? reasoningEfforts;
  final bool supportsTools;
  final bool supportsImages;
  final bool supportsAudio;
  final bool supportsVideo;

  /// 上下文窗口用于本地预算；空值按目录、本地默认依次解析。
  /// 输出上限空值不覆盖协议默认，目录值不进入请求参数。
  final int? contextWindow;
  final int? maxOutputTokens;

  /// 采样温度；未设置时不下发该字段。
  final double? temperature;

  /// 核采样阈值 `top_p`；未设置时不下发该字段。
  final double? topP;

  /// 透传给模型网关的扩展 JSON 对象参数；未设置时不下发。
  final Map<String, dynamic>? extraBody;

  String get label => displayName?.isNotEmpty == true ? displayName! : id;

  /// 当前模型生效的可选推理等级列表；不支持推理时为空列表。
  ///
  /// 优先级：用户自定义 [reasoningEfforts] > [catalogEfforts]（models.dev 目录）> 全档默认。
  List<ReasoningEffort> effectiveReasoningEfforts({
    List<ReasoningEffort>? catalogEfforts,
  }) => resolveSupportedReasoningEfforts(
    supportsReasoning: supportsReasoning,
    configuredEfforts: reasoningEfforts,
    catalogEfforts: catalogEfforts,
  );

  /// 是否显式覆盖了默认推理等级范围。
  bool get hasCustomReasoningEfforts =>
      reasoningEfforts != null && reasoningEfforts!.isNotEmpty;

  bool get hasSamplingOrExtraOverrides =>
      temperature != null ||
      topP != null ||
      (extraBody != null && extraBody!.isNotEmpty);

  /// 能力设置的局部更新；未提供的字段保持不变。
  ProfileModel withSettings({
    String? displayName,
    bool? enabled,
    bool? supportsReasoning,
    List<ReasoningEffort>? reasoningEfforts,
    bool clearReasoningEfforts = false,
    bool? supportsTools,
    bool? supportsImages,
    bool? supportsAudio,
    bool? supportsVideo,
    int? contextWindow,
    int? maxOutputTokens,
    bool clearContextWindow = false,
    bool clearMaxOutputTokens = false,
    double? temperature,
    bool clearTemperature = false,
    double? topP,
    bool clearTopP = false,
    Map<String, dynamic>? extraBody,
    bool clearExtraBody = false,
  }) {
    final nextReasoningEfforts = clearReasoningEfforts
        ? null
        : reasoningEfforts != null
        ? (() {
            final normalized = normalizeReasoningEfforts(reasoningEfforts);
            return normalized.isEmpty ? null : normalized;
          })()
        : this.reasoningEfforts;
    return ProfileModel(
      id: id,
      displayName: displayName ?? this.displayName,
      enabled: enabled ?? this.enabled,
      supportsReasoning: supportsReasoning ?? this.supportsReasoning,
      reasoningEfforts: nextReasoningEfforts,
      supportsTools: supportsTools ?? this.supportsTools,
      supportsImages: supportsImages ?? this.supportsImages,
      supportsAudio: supportsAudio ?? this.supportsAudio,
      supportsVideo: supportsVideo ?? this.supportsVideo,
      contextWindow: clearContextWindow
          ? null
          : contextWindow ?? this.contextWindow,
      maxOutputTokens: clearMaxOutputTokens
          ? null
          : maxOutputTokens ?? this.maxOutputTokens,
      temperature: clearTemperature ? null : temperature ?? this.temperature,
      topP: clearTopP ? null : topP ?? this.topP,
      extraBody: clearExtraBody ? null : extraBody ?? this.extraBody,
    );
  }

  factory ProfileModel.fromJson(Map<String, dynamic> json) =>
      _$ProfileModelFromJson(json);

  Map<String, dynamic> toJson() => _$ProfileModelToJson(this);
}
