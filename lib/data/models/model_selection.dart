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

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ModelSelection &&
        other.profileId == profileId &&
        other.modelId == modelId &&
        other.reasoningEffort == reasoningEffort &&
        other.temperature == temperature &&
        other.topP == topP &&
        other.maxOutputTokens == maxOutputTokens &&
        _jsonEquals(other.extraBody, extraBody);
  }

  @override
  int get hashCode => Object.hash(
    profileId,
    modelId,
    reasoningEffort,
    temperature,
    topP,
    maxOutputTokens,
    _jsonHash(extraBody),
  );
}

bool _jsonEquals(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (!b.containsKey(entry.key) ||
          !_jsonEquals(entry.value, b[entry.key])) {
        return false;
      }
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_jsonEquals(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

int _jsonHash(Object? value) {
  if (value is Map) {
    final keys = value.keys.toList()..sort((a, b) => '$a'.compareTo('$b'));
    return Object.hashAll([
      for (final key in keys) Object.hash(key, _jsonHash(value[key])),
    ]);
  }
  if (value is List) {
    return Object.hashAll([for (final item in value) _jsonHash(item)]);
  }
  return value.hashCode;
}
