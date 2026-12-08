import 'gateway_validation.dart';
import 'reasoning_effort.dart';

/// 一次运行使用的模型与参数；会话/助手保存默认值，运行创建时固定下来。
class ModelSelection {
  const ModelSelection({
    required this.profileId,
    required this.modelId,
    this.reasoningEffort = ReasoningEffort.off,
    this.temperature,
    this.topP,
    this.maxOutputTokens,
    this.extraBody,
  });

  final String profileId;
  final String modelId;

  /// 推理等级；模型不支持推理时不下发任何推理字段。
  final ReasoningEffort reasoningEffort;

  final double? temperature;
  final double? topP;
  final int? maxOutputTokens;
  final Map<String, dynamic>? extraBody;

  ModelSelection copyWith({
    String? profileId,
    String? modelId,
    ReasoningEffort? reasoningEffort,
    double? temperature,
    double? topP,
    int? maxOutputTokens,
    Map<String, dynamic>? extraBody,
  }) {
    return ModelSelection(
      profileId: profileId ?? this.profileId,
      modelId: modelId ?? this.modelId,
      reasoningEffort: reasoningEffort ?? this.reasoningEffort,
      temperature: temperature ?? this.temperature,
      topP: topP ?? this.topP,
      maxOutputTokens: maxOutputTokens ?? this.maxOutputTokens,
      extraBody: extraBody ?? this.extraBody,
    );
  }

  Map<String, dynamic> toJson() => {
    'profileId': profileId,
    'modelId': modelId,
    'reasoningEffort': reasoningEffort.name,
    if (temperature != null) 'temperature': temperature,
    if (topP != null) 'topP': topP,
    if (maxOutputTokens != null) 'maxOutputTokens': maxOutputTokens,
    if (extraBody != null && extraBody!.isNotEmpty) 'extraBody': extraBody,
  };

  factory ModelSelection.fromJson(Map<String, dynamic> json) => ModelSelection(
    profileId: json['profileId'] as String,
    modelId: json['modelId'] as String,
    reasoningEffort: ReasoningEffort.fromName(
      json['reasoningEffort'] as String?,
    ),
    temperature: (json['temperature'] as num?)?.toDouble(),
    topP: (json['topP'] as num?)?.toDouble(),
    maxOutputTokens: json['maxOutputTokens'] as int?,
    extraBody: sanitizeExtraBody(json['extraBody']),
  );
}
