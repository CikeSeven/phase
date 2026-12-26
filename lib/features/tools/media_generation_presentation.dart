import 'dart:convert';

import 'package:path/path.dart' as p;

import '../../core/media/media_input_spec.dart';
import '../../data/models/attachment.dart';
import '../../data/models/image_generation.dart';
import '../../data/models/tool_call_record.dart';
import '../../data/models/video_generation.dart';

/// 输入参考图在界面中的结构化摘要（含可选已匹配的会话附件，支持缩略图与点击预览）。
class MediaInputRefBadge {
  const MediaInputRefBadge({
    required this.roleLabel,
    required this.name,
    this.rawRef,
    this.attachment,
  });

  final String roleLabel;
  final String name;
  final String? rawRef;
  final Attachment? attachment;
}

/// 生成单张图片的元信息摘要。
class GeneratedImageMeta {
  const GeneratedImageMeta({
    this.attachmentId,
    this.name,
    this.width,
    this.height,
    this.sizeBytes,
    this.mimeType,
  });

  final String? attachmentId;
  final String? name;
  final int? width;
  final int? height;
  final int? sizeBytes;
  final String? mimeType;
}

/// `generate_image` / `generate_video` 统一展示视图模型（兼容新结构化 JSON 回执与历史纯文本记录）。
class MediaGenerationViewModel {
  const MediaGenerationViewModel({
    required this.isVideo,
    required this.modeLabel,
    required this.prompt,
    required this.specPills,
    required this.inputRefs,
    this.modelId,
    this.protocolLabel,
    this.negativePrompt,
    this.revisedPrompt,
    this.modelText,
    this.taskId,
    this.resumable = false,
    this.statusCode,
    this.errorMessage,
    this.transparentBackground = false,
    this.images = const [],
    this.durationSeconds,
    this.width,
    this.height,
    this.hasAudio,
    this.resolution,
    this.aspectRatio,
  });

  final bool isVideo;
  final String modeLabel;
  final String prompt;
  final List<String> specPills;
  final List<MediaInputRefBadge> inputRefs;
  final String? modelId;
  final String? protocolLabel;
  final String? negativePrompt;
  final String? revisedPrompt;
  final String? modelText;
  final String? taskId;
  final bool resumable;
  final int? statusCode;
  final String? errorMessage;
  final bool transparentBackground;
  final List<GeneratedImageMeta> images;
  final double? durationSeconds;
  final int? width;
  final int? height;
  final bool? hasAudio;
  final String? resolution;
  final String? aspectRatio;
}

bool isMediaGenerationToolName(String toolName) =>
    toolName == 'generate_image' || toolName == 'generate_video';

/// 按调用入参细分的中文动作标题（符合 `docs/rules/tool_cards.md`）。
String mediaGenerationRecordLabel(ToolCallRecord record) {
  final args = record.arguments;
  if (record.toolName == 'generate_image') {
    if (_nonEmptyString(args['mask_image']) != null) return '局部重绘图片';
    if (_stringList(args['reference_images']).isNotEmpty) return '参考图生成';
    return '生成图片';
  }
  if (_nonEmptyString(args['resume_task_id']) != null) return '查询视频任务';
  final hasFirst = _nonEmptyString(args['first_frame']) != null;
  final hasLast = _nonEmptyString(args['last_frame']) != null;
  if (hasFirst && hasLast) return '首尾帧生成视频';
  if (hasFirst) return '图生视频';
  if (_stringList(args['reference_images']).isNotEmpty) return '参考图生成视频';
  return '生成视频';
}

/// 收起态单行副标题（绝不输出原始 JSON 或内部英文键名）。
String? mediaGenerationDetail(ToolCallRecord record) {
  final args = record.arguments;
  if (record.toolName == 'generate_video') {
    final resumeId = _nonEmptyString(args['resume_task_id']);
    if (resumeId != null) return '任务 $resumeId';
  }
  final prompt = _nonEmptyString(args['prompt']);
  if (prompt == null) return null;
  return prompt.replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// 收起态右侧等宽精简结果摘要。
String? mediaGenerationRightSummary(
  ToolCallRecord record, {
  List<Attachment> artifacts = const [],
}) {
  if (!isMediaGenerationToolName(record.toolName)) return null;
  if (record.status != ToolCallStatus.succeeded) return null;
  final vm = parseMediaGenerationRecord(record);
  if (!vm.isVideo) {
    final count = vm.images.isNotEmpty
        ? vm.images.length
        : artifacts.where((a) => a.isImage).length;
    final firstMeta = vm.images.firstOrNull;
    final firstAtt = artifacts.where((a) => a.isImage).firstOrNull;
    final w = firstMeta?.width ?? firstAtt?.width;
    final h = firstMeta?.height ?? firstAtt?.height;
    if (count > 1) {
      return w != null && h != null ? '$count 张 · $w×$h' : '$count 张';
    }
    if (w != null && h != null) return '$w×$h';
    if (count == 1) return '1 张';
    return null;
  }

  final parts = <String>[
    if (vm.durationSeconds != null && vm.durationSeconds! > 0)
      formatMediaDuration(vm.durationSeconds!),
    if (vm.width != null &&
        vm.height != null &&
        vm.width! > 0 &&
        vm.height! > 0)
      '${vm.width}×${vm.height}'
    else if (vm.resolution != null && vm.resolution!.isNotEmpty)
      vm.resolution!,
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

/// 解包回执为纯文本中文摘要（供 `tool_output_presentation.dart` 与复制输出复用）。
String presentMediaGenerationOutput(
  ToolCallRecord record,
  Map<String, dynamic>? decoded,
) {
  final vm = parseMediaGenerationRecord(record, preDecoded: decoded);
  if (record.status == ToolCallStatus.failed) {
    final buf = StringBuffer(
      vm.errorMessage ?? (vm.isVideo ? '视频生成失败' : '图像生成失败'),
    );
    if (vm.taskId != null && vm.taskId!.isNotEmpty) {
      buf.write('\n任务编号：${vm.taskId}');
      if (vm.resumable) buf.write('（可使用 resume_task_id 续查进度与下载）');
    }
    return buf.toString();
  }
  if (!vm.isVideo) {
    final count = vm.images.length;
    final lines = <String>[
      count > 1 ? '已生成 $count 张图片' : '已生成图片',
      if (vm.specPills.isNotEmpty) '规格：${vm.specPills.join(' · ')}',
      if (vm.revisedPrompt != null && vm.revisedPrompt!.isNotEmpty)
        '优化提示词：${vm.revisedPrompt}',
      if (vm.modelText != null && vm.modelText!.isNotEmpty) vm.modelText!,
    ];
    return lines.join('\n');
  }
  final lines = <String>[
    '已生成视频',
    if (vm.specPills.isNotEmpty) '规格：${vm.specPills.join(' · ')}',
    if (vm.taskId != null && vm.taskId!.isNotEmpty) '任务编号：${vm.taskId}',
  ];
  return lines.join('\n');
}

/// 统一解析入参与回执，完整兼容历史记录字段名与新结构化 JSON。
MediaGenerationViewModel parseMediaGenerationRecord(
  ToolCallRecord record, {
  Map<String, dynamic>? preDecoded,
  Map<String, Attachment> attachments = const {},
}) {
  final isVideo = record.toolName == 'generate_video';
  final args = record.arguments;
  Map<String, dynamic>? decoded = preDecoded;
  if (decoded == null) {
    final raw = record.result?.trim() ?? '';
    if (raw.startsWith('{')) {
      try {
        final parsed = jsonDecode(raw);
        if (parsed is Map<String, dynamic>) decoded = parsed;
      } on FormatException {
        decoded = null;
      }
    }
  }

  final prompt = _nonEmptyString(args['prompt']) ?? '';
  final negativePrompt = _nonEmptyString(args['negative_prompt']);
  final modelId =
      _nonEmptyString(decoded?['model']) ?? _nonEmptyString(args['model']);
  final rawProtocol = _nonEmptyString(decoded?['protocol']);
  final protocolLabel = rawProtocol == null
      ? null
      : _protocolDisplayLabel(rawProtocol, isVideo: isVideo);

  Attachment? resolveRefAttachment(String raw, String? fallbackName) {
    if (attachments.isEmpty) return null;
    final direct = attachments[raw];
    if (direct != null) return direct;
    final values = attachments.values.toList();
    for (var i = values.length - 1; i >= 0; i--) {
      if (values[i].name == raw) return values[i];
    }
    if (fallbackName != null && fallbackName != raw) {
      for (var i = values.length - 1; i >= 0; i--) {
        if (values[i].name == fallbackName) return values[i];
      }
    }
    return null;
  }

  MediaInputRefBadge buildRefBadge(
    String roleLabel,
    String rawRef, {
    String? decodedName,
  }) {
    final att = resolveRefAttachment(rawRef, decodedName);
    final displayName = att?.name ?? decodedName ?? _safeRefLabel(rawRef);
    return MediaInputRefBadge(
      roleLabel: roleLabel,
      name: _safeRefLabel(displayName),
      rawRef: rawRef,
      attachment: att,
    );
  }

  final argFirst = _nonEmptyString(args['first_frame']);
  final argLast = _nonEmptyString(args['last_frame']);
  final argMask = _nonEmptyString(args['mask_image']);
  final decodedFirst = _nonEmptyString(decoded?['firstFrame']);
  final decodedLast = _nonEmptyString(decoded?['lastFrame']);
  final decodedMask = _nonEmptyString(decoded?['maskImage']);
  final argRefs = _stringList(args['reference_images']);
  final decodedRefs = _stringList(decoded?['referenceImages']);

  final inputRefs = <MediaInputRefBadge>[
    if (argFirst != null)
      buildRefBadge('首帧', argFirst, decodedName: decodedFirst)
    else if (decodedFirst != null)
      buildRefBadge('首帧', decodedFirst),
    if (argLast != null)
      buildRefBadge('尾帧', argLast, decodedName: decodedLast)
    else if (decodedLast != null)
      buildRefBadge('尾帧', decodedLast),
    if (argMask != null)
      buildRefBadge('蒙版', argMask, decodedName: decodedMask)
    else if (decodedMask != null)
      buildRefBadge('蒙版', decodedMask),
    for (var i = 0; i < argRefs.length; i++)
      buildRefBadge(
        '参考',
        argRefs[i],
        decodedName: decodedRefs.length == argRefs.length
            ? decodedRefs[i]
            : null,
      ),
  ];

  final specPills = <String>[];
  void addPill(String? value) {
    if (value == null) return;
    final clean = value.trim();
    if (clean.isNotEmpty && !specPills.contains(clean)) {
      specPills.add(clean);
    }
  }

  final images = <GeneratedImageMeta>[];
  if (decoded?['images'] is List) {
    for (final item in (decoded!['images'] as List).whereType<Map>()) {
      images.add(
        GeneratedImageMeta(
          attachmentId: _nonEmptyString(item['attachmentId']),
          name: _nonEmptyString(item['name']),
          width: (item['width'] as num?)?.toInt(),
          height: (item['height'] as num?)?.toInt(),
          sizeBytes: (item['sizeBytes'] as num?)?.toInt(),
          mimeType: _nonEmptyString(item['mimeType']),
        ),
      );
    }
  }

  final aspectRatio =
      _nonEmptyString(decoded?['aspectRatio']) ??
      _nonEmptyString(args['aspect_ratio']) ??
      _nonEmptyString(args['ratio']) ??
      _nonEmptyString(args['aspectRatio']);
  final resolution =
      _nonEmptyString(decoded?['resolution']) ??
      _nonEmptyString(args['resolution']) ??
      _nonEmptyString(args['size']) ??
      _nonEmptyString(decoded?['size']);
  final width = (decoded?['width'] as num?)?.toInt();
  final height = (decoded?['height'] as num?)?.toInt();
  final durationSeconds =
      (decoded?['durationSeconds'] as num?)?.toDouble() ??
      (args['duration'] as num?)?.toDouble() ??
      (args['seconds'] as num?)?.toDouble();
  final hasAudio =
      (decoded?['hasAudio'] as bool?) ??
      (args['generate_audio'] as bool?) ??
      (args['generateAudio'] as bool?) ??
      (args['audio'] as bool?);
  final background =
      _nonEmptyString(decoded?['background']) ??
      _nonEmptyString(args['background']);
  final outputFormat =
      _nonEmptyString(decoded?['outputFormat']) ??
      _nonEmptyString(args['output_format']);
  final quality =
      _nonEmptyString(decoded?['quality']) ?? _nonEmptyString(args['quality']);
  final count = images.isNotEmpty
      ? images.length
      : ((args['count'] as num?)?.toInt() ?? 1);

  if (!isVideo) {
    addPill(aspectRatio);
    if (images.isNotEmpty &&
        images.first.width != null &&
        images.first.height != null) {
      addPill('${images.first.width}×${images.first.height}');
    } else if (resolution != null && resolution != 'auto') {
      addPill(resolution.replaceAll('*', '×'));
    }
    if (quality != null && quality != 'auto') {
      addPill(_qualityLabel(quality));
    }
    if (background == 'transparent') addPill('透明背景');
    if (outputFormat != null) addPill(outputFormat.toUpperCase());
    if (count > 1) addPill('$count 张');
  } else {
    if (durationSeconds != null && durationSeconds > 0) {
      addPill(
        durationSeconds % 1 == 0
            ? '${durationSeconds.round()}s'
            : '${durationSeconds.toStringAsFixed(1)}s',
      );
    }
    addPill(aspectRatio);
    if (width != null && height != null && width > 0 && height > 0) {
      addPill('$width×$height');
    } else if (resolution != null) {
      addPill(resolution.replaceAll('*', '×'));
    }
    if (hasAudio == true) addPill('含音频');
    if (args['watermark'] == false) addPill('无水印');
  }

  final taskId =
      _nonEmptyString(decoded?['taskId']) ??
      _nonEmptyString(args['resume_task_id']);
  final errorMessage = record.status == ToolCallStatus.failed
      ? (_nonEmptyString(decoded?['error']) ??
            _nonEmptyString(decoded?['message']) ??
            (decoded == null ? _nonEmptyString(record.result) : null) ??
            (isVideo ? '视频生成失败' : '图像生成失败'))
      : null;

  return MediaGenerationViewModel(
    isVideo: isVideo,
    modeLabel: mediaGenerationRecordLabel(record),
    prompt: prompt,
    specPills: specPills,
    inputRefs: inputRefs,
    modelId: modelId,
    protocolLabel: protocolLabel,
    negativePrompt: negativePrompt,
    revisedPrompt: _nonEmptyString(decoded?['revisedPrompt']),
    modelText: _nonEmptyString(decoded?['text']),
    taskId: taskId,
    resumable: decoded?['resumable'] == true,
    statusCode: (decoded?['statusCode'] as num?)?.toInt(),
    errorMessage: errorMessage,
    transparentBackground: background == 'transparent',
    images: images,
    durationSeconds: durationSeconds,
    width: width,
    height: height,
    hasAudio: hasAudio,
    resolution: resolution,
    aspectRatio: aspectRatio,
  );
}

String _qualityLabel(String raw) => switch (raw.toLowerCase()) {
  'low' => '快速画质',
  'medium' => '标准画质',
  'standard' => '标准画质',
  'high' || 'hd' => '高画质',
  _ => raw,
};

String? _protocolDisplayLabel(String name, {required bool isVideo}) {
  if (!isVideo) {
    for (final p in ImageGenerationProtocol.values) {
      if (p.name == name) return p.label;
    }
  } else {
    for (final p in VideoGenerationProtocol.values) {
      if (p.name == name) return p.label;
    }
  }
  return null;
}

String _safeRefLabel(String raw) {
  final stripped = raw.split('?').first.trim();
  final base = p.basename(stripped);
  return base.isEmpty ? stripped : base;
}

String? _nonEmptyString(Object? value) {
  if (value is! String) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

List<String> _stringList(Object? value) {
  if (value is! List) return const [];
  return [
    for (final item in value)
      if (item is String && item.trim().isNotEmpty) item.trim(),
  ];
}
