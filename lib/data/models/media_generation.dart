import 'dart:convert';

import '../../core/error/failure.dart';
import 'api_protocol.dart';
import 'image_generation.dart';
import 'video_generation.dart';

typedef MediaGenerationTarget = ({String profileId, String modelId});

/// 图像/视频自定义或预设参数声明（用于工具 Schema 暴露与入参校验）。
class MediaParameter {
  const MediaParameter(
    this.type,
    this.description, {
    this.required = false,
    this.allowed,
  });

  final String type;
  final String description;
  final bool required;
  final List<Object?>? allowed;

  bool accepts(Object? value) =>
      _matches(value, type) && (allowed?.contains(value) ?? true);

  static bool _matches(Object? value, String type) => switch (type) {
    'string' => value is String && value.length <= 2048,
    'integer' => value is int,
    'number' => value is num && value.isFinite,
    'boolean' => value is bool,
    _ => false,
  };

  Map<String, Object?> get schema => {
    'type': type,
    'description': description,
    'enum': ?allowed,
  };

  Map<String, Object?> toJson() => {...schema, if (required) 'required': true};

  static Map<String, MediaParameter> parseFields(
    Object? value, {
    Set<String> extraReserved = const {},
  }) {
    const invalid = OperationFailure(
      '自定义字段须为 JSON 对象，每个字段填写 type 和 description',
    );
    if (value is! Map<String, dynamic> || value.length > 16) throw invalid;
    const baseReserved = {
      'model',
      'prompt',
      'content',
      'description',
      'callback_url',
      'callback_secret',
      'webhook_url',
      'reference_images',
      'mask_image',
      'first_frame',
      'last_frame',
      'resume_task_id',
    };
    final namePattern = RegExp(r'^[A-Za-z_][A-Za-z0-9_]{0,63}$');
    final fields = <String, MediaParameter>{};
    for (final MapEntry(:key, :value) in value.entries) {
      if (!namePattern.hasMatch(key) ||
          baseReserved.contains(key) ||
          extraReserved.contains(key)) {
        throw OperationFailure('字段名 $key 不适用于自定义媒体参数');
      }
      if (value is! Map<String, dynamic> ||
          value.keys.any(
            (k) =>
                !const {'type', 'description', 'required', 'enum'}.contains(k),
          ) ||
          value['type'] is! String ||
          !const {
            'string',
            'integer',
            'number',
            'boolean',
          }.contains(value['type']) ||
          value['description'] is! String ||
          (value['description'] as String).trim().isEmpty ||
          (value['description'] as String).length > 400 ||
          (value.containsKey('required') && value['required'] is! bool)) {
        throw invalid;
      }
      final type = value['type'] as String;
      final choices = value['enum'];
      if (value.containsKey('enum') &&
          (choices is! List ||
              choices.isEmpty ||
              choices.length > 30 ||
              choices.any((choice) => !_matches(choice, type)) ||
              choices.toSet().length != choices.length)) {
        throw OperationFailure('字段 $key 的 enum 须包含互不重复且与类型一致的值');
      }
      fields[key] = MediaParameter(
        type,
        (value['description'] as String).trim(),
        required: value['required'] == true,
        allowed: choices is List ? List<Object?>.unmodifiable(choices) : null,
      );
    }
    return Map.unmodifiable(fields);
  }

  static Map<String, MediaParameter> parseCustomText(
    String text, {
    Set<String> extraReserved = const {},
  }) {
    if (text.trim().isEmpty) return const {};
    if (text.length > 16000) throw const OperationFailure('自定义字段内容超过长度上限');
    try {
      return parseFields(jsonDecode(text), extraReserved: extraReserved);
    } on FormatException {
      throw const OperationFailure('自定义字段格式有误，请输入有效的 JSON');
    }
  }
}

class MediaGenerationSettings {
  const MediaGenerationSettings(
    this.target, {
    this.image,
    this.video,
    this.imagePresets = const [],
  });

  static const int maxImagePresets = 12;

  final MediaGenerationTarget target;
  final ImageGenerationOptions? image;
  final VideoGenerationOptions? video;

  /// 除默认模型外，允许 AI 在调用 `generate_image` 时手动切换的备选模型列表。
  final List<ImageModelPreset> imagePresets;

  Map<String, Object?> toJson() => {
    'profileId': target.profileId,
    'modelId': target.modelId,
    if (image case final options?) 'image': options.toJson(),
    if (video case final options?) 'video': options.toJson(),
    if (imagePresets.isNotEmpty)
      'imagePresets': [
        for (final preset in imagePresets.take(maxImagePresets))
          preset.toJson(),
      ],
  };
}

enum MediaGenerationKind {
  image('图像生成', '图像模型', 'images/generations'),
  video('视频生成', '视频模型', 'videos');

  const MediaGenerationKind(this.label, this.modelLabel, this.endpoint);

  final String label;
  final String modelLabel;
  final String endpoint;
}

/// 支持绑定为图像/视频生成服务商的基础协议（OpenAI 协议族与 Google 原生协议）。
bool supportsMediaGeneration(ApiProtocol protocol) =>
    protocol == ApiProtocol.openaiCompletions ||
    protocol == ApiProtocol.openaiResponses ||
    protocol == ApiProtocol.googleGenerativeAi;
