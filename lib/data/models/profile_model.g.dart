// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'profile_model.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

ProfileModel _$ProfileModelFromJson(Map<String, dynamic> json) => ProfileModel(
  id: json['id'] as String,
  displayName: json['displayName'] as String?,
  enabled: json['enabled'] as bool? ?? true,
  supportsReasoning: json['supportsReasoning'] as bool? ?? false,
  reasoningEfforts: parseReasoningEffortsJson(json['reasoningEfforts']),
  supportsTools: json['supportsTools'] as bool? ?? true,
  supportsImages: json['supportsImages'] as bool? ?? true,
  supportsAudio: json['supportsAudio'] as bool? ?? false,
  supportsVideo: json['supportsVideo'] as bool? ?? false,
  contextWindow: (json['contextWindow'] as num?)?.toInt(),
  maxOutputTokens: (json['maxOutputTokens'] as num?)?.toInt(),
  temperature: (json['temperature'] as num?)?.toDouble(),
  topP: (json['topP'] as num?)?.toDouble(),
  extraBody: json['extraBody'] as Map<String, dynamic>?,
);

Map<String, dynamic> _$ProfileModelToJson(
  ProfileModel instance,
) => <String, dynamic>{
  'id': instance.id,
  'displayName': instance.displayName,
  'enabled': instance.enabled,
  'supportsReasoning': instance.supportsReasoning,
  'reasoningEfforts': ?encodeReasoningEffortsJson(instance.reasoningEfforts),
  'supportsTools': instance.supportsTools,
  'supportsImages': instance.supportsImages,
  'supportsAudio': instance.supportsAudio,
  'supportsVideo': instance.supportsVideo,
  'contextWindow': instance.contextWindow,
  'maxOutputTokens': instance.maxOutputTokens,
  'temperature': instance.temperature,
  'topP': instance.topP,
  'extraBody': instance.extraBody,
};
