import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/media/media_input_spec.dart';
import '../../../data/models/api_protocol.dart';
import 'file_text.dart';
import 'tool.dart';

/// 本地音频 / 视频文件的读取、校验与产物登记（与 `file_image.dart` 对称）。
///
/// 职责边界：
/// - 输入：磁盘文件、展示名、模型音视频能力标志与可选 MIME 提示；
/// - 输出：识别为音频/视频时返回携带已登记产物的 [ToolOutcome]，非音视频返回 null；
/// - 副作用：将校验通过的媒体字节通过 [ToolStorage.registerBytes] 登记为会话产物。
Future<ToolOutcome?> readMediaFileOnDisk(
  File file,
  String name,
  ToolContext context,
  RunCancellation cancellation, {
  required bool supportsAudio,
  required bool supportsVideo,
  ApiProtocol? protocol,
  String? mimeTypeHint,
}) async {
  final handle = await file.open();
  late final List<int> prefix;
  try {
    prefix = await handle.read(mediaHeaderProbeBytes);
  } finally {
    await handle.close();
  }
  final audioMime = detectAudioMimeType(
    prefix,
    path: name,
    mimeHint: mimeTypeHint,
  );
  if (audioMime != null) {
    if (!supportsAudio) {
      throw const FileToolException(
        'audioNotSupported',
        '当前模型未开启音频输入能力，无法直接读取音频文件（可在模型设置中开启「音频」能力，或通过命令行工具处理）',
      );
    }
    if (protocol != null && !protocol.supportsNativeAudio) {
      throw FileToolException(
        'audioProtocolNotSupported',
        '当前 ${protocol.displayLabel} 协议不支持通过 read_file 直接内联返回音频内容，请改用命令行工具处理或切换到支持原生音频的协议',
      );
    }
    return _readAudioFile(file, name, audioMime, context, cancellation);
  }
  final videoMime = detectVideoMimeType(
    prefix,
    path: name,
    mimeHint: mimeTypeHint,
  );
  if (videoMime != null) {
    if (!supportsVideo) {
      throw const FileToolException(
        'videoNotSupported',
        '当前模型未开启视频输入能力，无法直接读取视频文件（可在模型设置中开启「视频」能力，或通过命令行工具处理）',
      );
    }
    if (protocol != null && !protocol.supportsNativeVideo) {
      throw FileToolException(
        'videoProtocolNotSupported',
        '当前 ${protocol.displayLabel} 协议不支持通过 read_file 直接返回视频内容，请改用命令行工具（如 ffmpeg 抽帧）或切换到支持原生视频的协议处理',
      );
    }
    return _readVideoFile(
      file,
      name,
      videoMime,
      context,
      cancellation,
      protocol: protocol,
    );
  }
  return null;
}

Future<ToolOutcome> _readAudioFile(
  File file,
  String name,
  String mimeType,
  ToolContext context,
  RunCancellation cancellation,
) async {
  cancellation.throwIfCancelled();
  final size = await file.length();
  if (size <= 0) {
    throw const FileToolException('invalidAudio', '音频文件为空，无法读取');
  }
  if (size > maxPromptAudioInputBytes) {
    throw FileToolException(
      'audioTooLarge',
      '音频文件超过 ${formatMediaBytes(maxPromptAudioInputBytes)} 上限，无法直接读取',
    );
  }
  final bytes = await file.readAsBytes();
  cancellation.throwIfCancelled();
  if (bytes.isEmpty) {
    throw const FileToolException('invalidAudio', '音频文件为空，无法读取');
  }
  if (bytes.length > maxPromptAudioInputBytes) {
    throw FileToolException(
      'audioTooLarge',
      '音频文件超过 ${formatMediaBytes(maxPromptAudioInputBytes)} 上限，无法直接读取',
    );
  }
  final durationSeconds = mimeType == 'audio/wav'
      ? probeWavDurationSeconds(bytes)
      : null;
  final extension = extensionForMediaMime(mimeType);
  final stem = p.basenameWithoutExtension(name);
  final outputName = '${stem.isEmpty ? 'audio' : stem}$extension';
  final attachment = await context.storage.registerBytes(
    conversationId: context.conversationId,
    name: outputName,
    mimeType: mimeType,
    bytes: bytes,
  );
  return ToolOutcome.success(
    jsonEncode({
      'type': 'audio',
      'name': name,
      'mimeType': mimeType,
      'size': bytes.length,
      if (durationSeconds != null)
        'durationSeconds': double.parse(durationSeconds.toStringAsFixed(2)),
    }),
    artifacts: [attachment.id],
  );
}

Future<ToolOutcome> _readVideoFile(
  File file,
  String name,
  String mimeType,
  ToolContext context,
  RunCancellation cancellation, {
  ApiProtocol? protocol,
}) async {
  cancellation.throwIfCancelled();
  final size = await file.length();
  if (size <= 0) {
    throw const FileToolException('invalidVideo', '视频文件为空，无法读取');
  }
  // OpenAI Responses 走 client-side `video_read`（`input_video_reference`），
  // 原始视频无需整包内联或复制进内存，复用已有附件或零拷贝登记路径即可。
  if (protocol == ApiProtocol.openaiResponses) {
    final normalizedPath = p.normalize(file.path);
    final existing = context.attachments
        .where(
          (att) => att.isVideo && p.normalize(att.localPath) == normalizedPath,
        )
        .firstOrNull;
    final extension = extensionForMediaMime(mimeType);
    final stem = p.basenameWithoutExtension(name);
    final outputName = '${stem.isEmpty ? 'video' : stem}$extension';
    final attachment =
        existing ??
        await context.storage.registerArtifact(
          conversationId: context.conversationId,
          path: file.path,
          name: outputName,
        );
    return ToolOutcome.success(
      jsonEncode({
        'type': 'video',
        'name': name,
        'mimeType': mimeType,
        'size': size,
        'videoId': responsesVideoIdForAttachment(attachment.id),
      }),
      artifacts: [attachment.id],
    );
  }
  if (size > maxPromptVideoInputBytes) {
    throw FileToolException(
      'videoTooLarge',
      '视频文件超过 ${formatMediaBytes(maxPromptVideoInputBytes)} 上限，无法直接读取',
    );
  }
  final bytes = await file.readAsBytes();
  cancellation.throwIfCancelled();
  if (bytes.isEmpty) {
    throw const FileToolException('invalidVideo', '视频文件为空，无法读取');
  }
  if (bytes.length > maxPromptVideoInputBytes) {
    throw FileToolException(
      'videoTooLarge',
      '视频文件超过 ${formatMediaBytes(maxPromptVideoInputBytes)} 上限，无法直接读取',
    );
  }
  final extension = extensionForMediaMime(mimeType);
  final stem = p.basenameWithoutExtension(name);
  final outputName = '${stem.isEmpty ? 'video' : stem}$extension';
  final attachment = await context.storage.registerBytes(
    conversationId: context.conversationId,
    name: outputName,
    mimeType: mimeType,
    bytes: bytes,
  );
  return ToolOutcome.success(
    jsonEncode({
      'type': 'video',
      'name': name,
      'mimeType': mimeType,
      'size': bytes.length,
    }),
    artifacts: [attachment.id],
  );
}
