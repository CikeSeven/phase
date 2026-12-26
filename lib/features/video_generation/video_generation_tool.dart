import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/error/failure.dart';
import '../../core/media/video_thumbnail_cache.dart';
import '../../data/models/image_generation.dart';
import '../../data/models/tool_policy.dart';
import '../../data/models/tool_source.dart';
import '../../data/models/video_generation.dart';
import '../../data/repositories/media_generation_repository.dart';
import '../../data/repositories/video_generation_repository.dart';
import '../media_generation/media_reference_loader.dart';
import '../tools/tool.dart';

class VideoGenerationTool extends Tool {
  const VideoGenerationTool(this.repository, this.binding);

  static const toolName = 'generate_video';
  static const _maxPromptLength = 16000;
  static const _maxReferenceImages = 16;

  final VideoGenerationRepository repository;
  final MediaGenerationBinding binding;

  VideoGenerationOptions get _options => binding.video!;

  @override
  String get name => toolName;

  @override
  String get description =>
      '调用已配置的视频模型生成视频（支持文生视频、首帧/尾帧图生视频、参考图视频及中断任务续查），返回 MP4 附件。'
      '生成后若需向用户展示，在正文中使用 ![说明](attachment:<ID>) 引用返回的视频附件。';

  @override
  String get promptSnippet =>
      '用户要求生成视频或图生视频时使用；描述画面、主体、动作、镜头和声音，可按需传入首帧/尾帧/参考图附件名或工作区相对路径；若前次任务超时，可传 resume_task_id 继续取回视频。';

  @override
  Set<String> get requiredCapabilities => const {'video_generation'};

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
      binding.revision,
    ]),
  );

  @override
  Map<String, dynamic> get inputSchema {
    final fields = _options.parameters;
    final properties = <String, Object?>{
      'prompt': {
        'type': 'string',
        'description': '描述视频主体、场景、动作、镜头运动和声音（新建生成时必填）。',
        'maxLength': _maxPromptLength,
      },
      'description': toolDescriptionSchemaProperty,
      if (_options.effectiveSupportsFirstFrame)
        'first_frame': {
          'type': 'string',
          'description': '可选首帧参考图（会话图片附件 ID，见 <attached_image> 的 id、附件名或工作区相对路径），用于图生视频或首尾帧起始画面。',
        },
      if (_options.effectiveSupportsLastFrame)
        'last_frame': {
          'type': 'string',
          'description': '可选尾帧参考图（会话图片附件 ID、附件名或工作区相对路径，需配合 first_frame 使用）。',
        },
      if (_options.effectiveSupportsReferenceImages)
        'reference_images': {
          'type': 'array',
          'maxItems': _maxReferenceImages,
          'items': {'type': 'string'},
          'description':
              '可选主体/风格参考图列表（最多 $_maxReferenceImages 张，填会话图片附件 ID、附件名或工作区相对路径，与 first_frame/last_frame 互斥）。',
        },
      if (_options.protocol.supportsResume)
        'resume_task_id': {
          'type': 'string',
          'description': '可选：续查此前超时或中断的远端视频任务编号，传入时将直接查询状态并下载成品。',
        },
      for (final MapEntry(:key, :value) in fields.entries) key: value.schema,
    };
    return {
      'type': 'object',
      'additionalProperties': false,
      'required': [
        for (final entry in fields.entries)
          if (entry.value.required) entry.key,
      ],
      'properties': properties,
    };
  }

  Set<String> get _allowedKeys => {
    'prompt',
    'description',
    if (_options.effectiveSupportsFirstFrame) 'first_frame',
    if (_options.effectiveSupportsLastFrame) 'last_frame',
    if (_options.effectiveSupportsReferenceImages) 'reference_images',
    if (_options.protocol.supportsResume) 'resume_task_id',
    ..._options.parameters.keys,
  };

  @override
  String? validateArguments(Map<String, dynamic> arguments) {
    if (arguments.keys.any((key) => !_allowedKeys.contains(key))) {
      return '视频参数包含未配置的字段';
    }
    if (arguments.containsKey('description') &&
        arguments['description'] is! String) {
      return '调用描述须为字符串';
    }

    final resumeId = arguments['resume_task_id'];
    final isResume = resumeId is String && resumeId.trim().isNotEmpty;
    if (arguments.containsKey('resume_task_id') &&
        (resumeId is! String || resumeId.trim().isEmpty)) {
      return 'resume_task_id 须为非空任务编号';
    }

    if (!isResume) {
      final prompt = arguments['prompt'];
      if (prompt is! String ||
          prompt.trim().isEmpty ||
          prompt.length > _maxPromptLength) {
        return '请输入 1–16,000 字符的视频提示词';
      }
    } else if (arguments.containsKey('prompt') &&
        arguments['prompt'] is! String) {
      return '视频提示词须为字符串';
    }

    final hasFirst =
        arguments['first_frame'] is String &&
        (arguments['first_frame'] as String).trim().isNotEmpty;
    final hasLast =
        arguments['last_frame'] is String &&
        (arguments['last_frame'] as String).trim().isNotEmpty;
    if (arguments.containsKey('first_frame') && !hasFirst) {
      return 'first_frame 须为非空附件名或工作区路径';
    }
    if (arguments.containsKey('last_frame') && !hasLast) {
      return 'last_frame 须为非空附件名或工作区路径';
    }
    if (hasLast && !hasFirst) {
      return '指定尾帧 last_frame 时须同时提供首帧 first_frame';
    }

    var hasRefs = false;
    if (arguments.containsKey('reference_images')) {
      final refs = arguments['reference_images'];
      if (refs is! List ||
          refs.length > _maxReferenceImages ||
          refs.any((e) => e is! String || e.trim().isEmpty)) {
        return 'reference_images 须为最多 $_maxReferenceImages 项的非空路径或附件名列表';
      }
      hasRefs = refs.isNotEmpty;
    }
    if (hasRefs && (hasFirst || hasLast)) {
      return '首尾帧（first_frame/last_frame）与主体参考图（reference_images）不可同时混用';
    }

    final fields = _options.parameters;
    for (final MapEntry(:key, :value) in fields.entries) {
      if (arguments.containsKey(key)) {
        if (!value.accepts(arguments[key])) return '视频参数 $key 的类型或取值无效';
      } else if (!isResume && value.required) {
        return '请填写视频参数 $key';
      }
    }
    return null;
  }

  @override
  String describeAction(Map<String, dynamic> args) {
    final resumeId = (args['resume_task_id'] as String?)?.trim();
    if (resumeId != null && resumeId.isNotEmpty) {
      return '${binding.target.modelId} · 续查任务 $resumeId';
    }
    final summary = [
      binding.target.modelId,
      if (args['first_frame'] != null && args['last_frame'] != null)
        '首尾帧'
      else if (args['first_frame'] != null)
        '首帧图生',
      if (args['reference_images'] is List &&
          (args['reference_images'] as List).isNotEmpty)
        '参考图 ${(args['reference_images'] as List).length} 张',
      for (final MapEntry(:key, :value) in args.entries)
        if (!const {
          'prompt',
          'description',
          'first_frame',
          'last_frame',
          'reference_images',
          'resume_task_id',
        }.contains(key))
          '$key = $value',
    ].join(' · ');
    return '$summary\n${args['prompt'] ?? ''}';
  }

  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> args,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) async {
    final error = validateArguments(args);
    if (error != null) {
      return ToolOutcome.failure(error, errorCode: 'invalidArguments');
    }
    await context.checkPermission?.call();
    cancellation.throwIfCancelled();

    final resumeId = (args['resume_task_id'] as String?)?.trim();
    final firstRef = (args['first_frame'] as String?)?.trim();
    final lastRef = (args['last_frame'] as String?)?.trim();
    final rawRefs = args['reference_images'] is List
        ? (args['reference_images'] as List)
              .whereType<String>()
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty)
              .toList()
        : const <String>[];
    final prompt = (args['prompt'] as String? ?? '').trim();

    Directory? staging;
    try {
      MediaInputImage? firstFrame;
      MediaInputImage? lastFrame;
      final referenceImages = <MediaInputImage>[];
      if (resumeId == null || resumeId.isEmpty) {
        if (firstRef != null && firstRef.isNotEmpty) {
          onProgress?.call('正在读取首帧参考图');
          firstFrame = await MediaReferenceLoader.load(
            firstRef,
            context,
            cancellation,
          );
        }
        if (lastRef != null && lastRef.isNotEmpty) {
          onProgress?.call('正在读取尾帧参考图');
          lastFrame = await MediaReferenceLoader.load(
            lastRef,
            context,
            cancellation,
          );
        }
        if (rawRefs.isNotEmpty) {
          onProgress?.call('正在读取参考图（${rawRefs.length} 张）');
          for (final ref in rawRefs) {
            referenceImages.add(
              await MediaReferenceLoader.load(
                ref,
                context,
                cancellation,
                batchCount: rawRefs.length,
              ),
            );
          }
        }
      }
      cancellation.throwIfCancelled();

      final directory = Directory(context.artifactsDirectory);
      final parent = await directory.parent.create(recursive: true);
      staging = await parent.createTemp('.video-');
      final file = File(p.join(staging.path, 'video.mp4'));

      final passthrough = <String, Object?>{
        for (final key in _options.parameters.keys)
          if (args.containsKey(key)) key: args[key],
      };
      final request = VideoGenerationRequest(
        prompt: prompt,
        parameters: passthrough,
        firstFrame: firstFrame,
        lastFrame: lastFrame,
        referenceImages: referenceImages,
        resumeTaskId: resumeId,
      );

      final result = await repository.generate(
        binding: binding,
        request: request,
        destination: file,
        cancellation: cancellation.whenCancelled,
        checkCancellation: cancellation.throwIfCancelled,
        onProgress: onProgress,
      );
      cancellation.throwIfCancelled();

      final name = '生成视频-${context.toolCallId}.mp4';
      await directory.create(recursive: true);
      final destination = await file.rename(p.join(directory.path, name));
      final attachment = await context.storage.registerArtifact(
        conversationId: context.conversationId,
        path: destination.path,
        name: name,
      );

      // 预热首帧封面与元信息缓存（不阻塞失败，桌面无 ffmpeg 时优雅降级）。
      onProgress?.call('正在生成视频封面预览');
      VideoPreviewMetadata preview = const VideoPreviewMetadata();
      try {
        preview = await VideoThumbnailCache.resolve(destination.path);
      } on Object {
        preview = const VideoPreviewMetadata();
      }

      final durationSeconds =
          preview.durationSeconds ??
          result.remoteDurationSeconds ??
          (args['duration'] as num?)?.toDouble() ??
          (args['seconds'] as num?)?.toDouble();
      final aspectRatio =
          (args['aspect_ratio'] as String?) ?? (args['ratio'] as String?);
      final resolution =
          (args['resolution'] as String?) ??
          (args['size'] as String?) ??
          result.remoteResolution;
      final resolvedRefNames = [
        for (final ref in referenceImages) ref.fileName,
      ];

      return ToolOutcome.success(
        jsonEncode({
          'kind': 'generate_video',
          'model': binding.target.modelId,
          'protocol': _options.protocol.name,
          'mode': request.mode,
          'taskId': result.taskId,
          if (durationSeconds != null && durationSeconds > 0)
            'durationSeconds': double.parse(durationSeconds.toStringAsFixed(2)),
          if (preview.width != null && preview.width! > 0)
            'width': preview.width,
          if (preview.height != null && preview.height! > 0)
            'height': preview.height,
          if (preview.hasAudio != null) 'hasAudio': preview.hasAudio,
          if (aspectRatio != null && aspectRatio.isNotEmpty)
            'aspectRatio': aspectRatio,
          if (resolution != null && resolution.isNotEmpty)
            'resolution': resolution,
          if (firstFrame != null) 'firstFrame': firstFrame.fileName,
          if (lastFrame != null) 'lastFrame': lastFrame.fileName,
          if (resolvedRefNames.isNotEmpty) 'referenceImages': resolvedRefNames,
          'video': {
            'attachmentId': attachment.id,
            'attachment': 'attachment:${attachment.id}',
            'name': attachment.name,
            'sizeBytes': attachment.size,
          },
        }),
        artifacts: [attachment.id],
      );
    } on CancelledFailure {
      return const ToolOutcome.cancelled('视频等待已停止');
    } on MediaApiFailure catch (error) {
      return ToolOutcome.failure(
        jsonEncode({
          'kind': 'generate_video',
          'model': binding.target.modelId,
          'protocol': _options.protocol.name,
          if (error.statusCode != null) 'statusCode': error.statusCode,
          if (error.taskId != null) 'taskId': error.taskId,
          if (error.taskId != null) 'resumable': true,
          'error': error.userMessage,
        }),
        errorCode: 'videoGenerationFailed',
      );
    } on Failure catch (error) {
      return ToolOutcome.failure(
        jsonEncode({
          'kind': 'generate_video',
          'model': binding.target.modelId,
          'protocol': _options.protocol.name,
          'error': error.userMessage,
        }),
        errorCode: 'videoGenerationFailed',
      );
    } on FileSystemException {
      return ToolOutcome.failure(
        jsonEncode({
          'kind': 'generate_video',
          'model': binding.target.modelId,
          'protocol': _options.protocol.name,
          'error': '无法保存视频，请检查可用存储空间',
        }),
        errorCode: 'videoStorageFailed',
      );
    } finally {
      try {
        await staging?.delete(recursive: true);
      } on FileSystemException {
        // The staging directory is outside the conversation's artifact list.
      }
    }
  }
}
