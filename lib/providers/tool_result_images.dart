import '../core/media/media_input_spec.dart';
import '../data/models/chat_message.dart';
import '../data/models/chat_request.dart';

/// 视觉工具历史截图的保留策略。
///
/// 采用「高水位 + 分阶批量淘汰」而非固定步长滑动窗口，避免每新增一张截图
/// 就改写历史前缀导致 Prompt Cache 连续失效；同时支持按总字节高水位收紧。
class VisualImageRetentionPolicy {
  const VisualImageRetentionPolicy({
    required this.minKeepTurns,
    required this.maxKeepTurns,
    required this.evictBatchTurns,
    this.maxRetainedBytes,
    this.targetRetainedBytes,
  }) : assert(minKeepTurns >= 1),
       assert(maxKeepTurns >= minKeepTurns),
       assert(evictBatchTurns >= 1);

  /// 默认策略：≤6 轮全留；超限后按 4 轮为步长批量淘汰，始终保留最近 3–6 轮，
  /// 并以 4 MiB 原始字节高水位（回落至 3 MiB）防止大图堆积触发上游 413。
  static const stepped = VisualImageRetentionPolicy(
    minKeepTurns: 3,
    maxKeepTurns: 6,
    evictBatchTurns: 4,
    maxRetainedBytes: 4 * 1024 * 1024,
    targetRetainedBytes: 3 * 1024 * 1024,
  );

  /// 最小兜底策略：仅保留最新 1 轮视觉观察，用于上游报 413 / 容量超限时降级重试。
  static const minimal = VisualImageRetentionPolicy(
    minKeepTurns: 1,
    maxKeepTurns: 1,
    evictBatchTurns: 1,
  );

  final int minKeepTurns;
  final int maxKeepTurns;
  final int evictBatchTurns;
  final int? maxRetainedBytes;
  final int? targetRetainedBytes;
}

/// 按所选历史范围与保留策略投影设备/浏览器视觉观察截图；
/// 旧图片移入 `omittedImages`，用于校验 usage 前缀基准及生成显式省略占位文本。
///
/// 函数对 `images` 与 `omittedImages` 合并后再计算，保证幂等，支持
/// `ContextMeter` 对任意历史前缀还原当时的发送集合。
List<ResolvedMessage> projectVisualToolImages(
  List<ResolvedMessage> messages, {
  VisualImageRetentionPolicy policy = VisualImageRetentionPolicy.stepped,
}) {
  final visualTurns = <String>[];
  final turnBytes = <String, int>{};

  for (final result
      in messages.expand((m) => m.parts).whereType<ResolvedToolResult>()) {
    final turnId = result.visualImageTurnId;
    if (turnId == null) continue;
    if (result.images.isEmpty && result.omittedImages.isEmpty) continue;
    if (!turnBytes.containsKey(turnId)) {
      visualTurns.add(turnId);
      turnBytes[turnId] = 0;
    }
    var bytes = 0;
    for (final img in result.images) {
      bytes += img.size;
    }
    for (final img in result.omittedImages) {
      bytes += img.size;
    }
    turnBytes[turnId] = turnBytes[turnId]! + bytes;
  }
  if (visualTurns.isEmpty) return messages;

  final totalTurns = visualTurns.length;
  var cut = totalTurns <= policy.maxKeepTurns
      ? 0
      : ((totalTurns - policy.minKeepTurns) ~/ policy.evictBatchTurns) *
            policy.evictBatchTurns;
  if (cut >= totalTurns) cut = totalTurns - 1;

  // 字节高水位兜底：仅在保留窗口总字节超限时继续淘汰最旧轮次，且始终保留最新 1 轮。
  final maxBytes = policy.maxRetainedBytes;
  if (maxBytes != null && cut < totalTurns - 1) {
    var retainedBytes = 0;
    for (var i = cut; i < totalTurns; i++) {
      retainedBytes += turnBytes[visualTurns[i]]!;
    }
    if (retainedBytes > maxBytes) {
      final targetBytes = (policy.targetRetainedBytes ?? maxBytes).clamp(
        0,
        maxBytes,
      );
      while (cut < totalTurns - 1 && retainedBytes > targetBytes) {
        retainedBytes -= turnBytes[visualTurns[cut]]!;
        cut++;
      }
    }
  }

  final keptTurns = visualTurns.sublist(cut).toSet();

  ResolvedPart project(ResolvedPart part) {
    if (part is! ResolvedToolResult || part.visualImageTurnId == null) {
      return part;
    }
    if (part.images.isEmpty && part.omittedImages.isEmpty) return part;
    final keep = keptTurns.contains(part.visualImageTurnId);
    if (keep ? part.omittedImages.isEmpty : part.images.isEmpty) return part;
    final images = [...part.images, ...part.omittedImages];
    return ResolvedToolResult(
      callId: part.callId,
      content: part.content,
      isError: part.isError,
      images: keep ? images : const [],
      audios: part.audios,
      videos: part.videos,
      visualImageTurnId: part.visualImageTurnId,
      omittedImages: keep ? const [] : images,
      omittedAudios: part.omittedAudios,
      omittedVideos: part.omittedVideos,
      artifactIds: part.artifactIds,
      recordId: part.recordId,
      status: part.status,
      closed: part.closed,
      isUncertainOutcome: part.isUncertainOutcome,
    );
  }

  return [
    for (final message in messages)
      ResolvedMessage(
        role: message.role,
        parts: message.parts.map(project).toList(),
        sameModel: message.sameModel,
        sourceMessageId: message.sourceMessageId,
        runtimeContextSections: message.runtimeContextSections,
        isDynamicContext: message.isDynamicContext,
        snapshotVersion: message.snapshotVersion,
      ),
  ];
}

/// 按合并字节高水位投影历史工具结果中的音频与视频附件（对齐 Codex `compact_audio.rs` 思路）。
///
/// 始终保留最新一笔含音频/视频的工具结果；当总字节超过 [maxRetainedBytes] 时，
/// 从最旧记录起整笔移入 `omittedAudios` / `omittedVideos` 直至回落到 [targetRetainedBytes]。
/// 幂等：每次调用先合并已保留与已省略集合再重算。
List<ResolvedMessage> projectToolResultMedia(
  List<ResolvedMessage> messages, {
  int maxRetainedBytes = maxRetainedToolMediaBytes,
  int targetRetainedBytes = targetRetainedToolMediaBytes,
}) {
  final entries = <({String key, int bytes})>[];
  var slot = 0;
  for (final message in messages) {
    for (final part in message.parts) {
      if (part is! ResolvedToolResult) continue;
      final totalMediaCount =
          part.audios.length +
          part.omittedAudios.length +
          part.videos.length +
          part.omittedVideos.length;
      if (totalMediaCount == 0) continue;
      var bytes = 0;
      for (final a in part.audios) {
        bytes += a.size;
      }
      for (final a in part.omittedAudios) {
        bytes += a.size;
      }
      for (final v in part.videos) {
        bytes += v.size;
      }
      for (final v in part.omittedVideos) {
        bytes += v.size;
      }
      entries.add((key: '${part.recordId ?? part.callId}#$slot', bytes: bytes));
      slot++;
    }
  }
  if (entries.isEmpty) return messages;

  var totalBytes = 0;
  for (final entry in entries) {
    totalBytes += entry.bytes;
  }
  var cut = 0;
  if (totalBytes > maxRetainedBytes && entries.length > 1) {
    final target = targetRetainedBytes.clamp(0, maxRetainedBytes);
    var retained = totalBytes;
    while (cut < entries.length - 1 && retained > target) {
      retained -= entries[cut].bytes;
      cut++;
    }
  }
  final keptKeys = {for (var i = cut; i < entries.length; i++) entries[i].key};

  var index = 0;
  var changed = false;
  final projected = <ResolvedMessage>[];
  for (final message in messages) {
    List<ResolvedPart>? nextParts;
    for (var i = 0; i < message.parts.length; i++) {
      final part = message.parts[i];
      if (part is! ResolvedToolResult) continue;
      final hasAny =
          part.audios.isNotEmpty ||
          part.omittedAudios.isNotEmpty ||
          part.videos.isNotEmpty ||
          part.omittedVideos.isNotEmpty;
      if (!hasAny) continue;
      final key = '${part.recordId ?? part.callId}#$index';
      index++;
      final keep = keptKeys.contains(key);
      final alreadyMatches = keep
          ? part.omittedAudios.isEmpty && part.omittedVideos.isEmpty
          : part.audios.isEmpty && part.videos.isEmpty;
      if (alreadyMatches) continue;
      final audios = [...part.audios, ...part.omittedAudios];
      final videos = [...part.videos, ...part.omittedVideos];
      nextParts ??= List<ResolvedPart>.of(message.parts);
      nextParts[i] = ResolvedToolResult(
        callId: part.callId,
        content: part.content,
        isError: part.isError,
        images: part.images,
        audios: keep ? audios : const [],
        videos: keep ? videos : const [],
        visualImageTurnId: part.visualImageTurnId,
        omittedImages: part.omittedImages,
        omittedAudios: keep ? const [] : audios,
        omittedVideos: keep ? const [] : videos,
        artifactIds: part.artifactIds,
        recordId: part.recordId,
        status: part.status,
        closed: part.closed,
        isUncertainOutcome: part.isUncertainOutcome,
      );
      changed = true;
    }
    projected.add(
      nextParts == null
          ? message
          : ResolvedMessage(
              role: message.role,
              parts: nextParts,
              sameModel: message.sameModel,
              sourceMessageId: message.sourceMessageId,
              runtimeContextSections: message.runtimeContextSections,
              isDynamicContext: message.isDynamicContext,
              snapshotVersion: message.snapshotVersion,
            ),
    );
  }
  return changed ? projected : messages;
}

/// 当前消息列表中是否保留了超过 1 轮视觉工具截图（可用于 413 / 超限降级）。
bool hasReducibleVisualToolImages(List<ResolvedMessage> messages) {
  final keptTurns = <String>{};
  for (final result
      in messages.expand((m) => m.parts).whereType<ResolvedToolResult>()) {
    final turnId = result.visualImageTurnId;
    if (turnId != null && result.images.isNotEmpty) {
      keptTurns.add(turnId);
      if (keptTurns.length > 1) return true;
    }
  }
  return false;
}

/// 当前消息列表中是否保留了超过 1 笔工具结果音频或视频（可用于 413 / 合并音频超限降级重试）。
bool hasReducibleToolMedia(List<ResolvedMessage> messages) {
  var count = 0;
  for (final result
      in messages.expand((m) => m.parts).whereType<ResolvedToolResult>()) {
    if (result.audios.isNotEmpty || result.videos.isNotEmpty) {
      count++;
      if (count > 1) return true;
    }
  }
  return false;
}

/// 为包含被省略历史媒体（截图/音频/视频）的工具结果附加显式占位说明，未省略时原样返回正文。
String toolResultTextWithOmittedImages(ResolvedToolResult result) {
  if (result.omittedImages.isEmpty &&
      result.omittedAudios.isEmpty &&
      result.omittedVideos.isEmpty) {
    return result.content;
  }
  final notices = <String>[];
  if (result.omittedImages.isNotEmpty) {
    final names = [
      for (final image in result.omittedImages)
        if (image.name.trim().isNotEmpty) image.name.trim(),
    ];
    final label = names.isEmpty
        ? '${result.omittedImages.length} 张'
        : names.join('、');
    notices.add('[历史截图已省略：$label，当前上下文仅保留近期画面]');
  }
  if (result.omittedAudios.isNotEmpty) {
    final names = [
      for (final audio in result.omittedAudios)
        if (audio.name.trim().isNotEmpty) audio.name.trim(),
    ];
    final label = names.isEmpty
        ? '${result.omittedAudios.length} 段'
        : names.join('、');
    notices.add('[历史音频已省略：$label，以控制合并音频预算]');
  }
  if (result.omittedVideos.isNotEmpty) {
    final names = [
      for (final video in result.omittedVideos)
        if (video.name.trim().isNotEmpty) video.name.trim(),
    ];
    final label = names.isEmpty
        ? '${result.omittedVideos.length} 段'
        : names.join('、');
    notices.add('[历史视频已省略：$label，以控制合并媒体预算]');
  }
  final suffix = notices.join('\n');
  return result.content.isEmpty ? suffix : '${result.content}\n$suffix';
}

/// For adapters using user-message media input, keep the complete tool-result group
/// contiguous, then add its images/audios/videos as explicitly labelled observations, not instructions.
/// Responses (images + audio), Anthropic (images), and Gemini 3+ (images + audio + video)
/// instead use native multimodal tool results.
List<ResolvedMessage> expandToolResultImages(List<ResolvedMessage> messages) {
  final output = <ResolvedMessage>[];
  final observations = <ResolvedPart>[];
  void flush() {
    if (observations.isEmpty) return;
    output.add(
      ResolvedMessage(role: ChatRole.user, parts: List.of(observations)),
    );
    observations.clear();
  }

  for (final message in messages) {
    if (message.role != ChatRole.tool) flush();
    output.add(message);
    for (final result in message.parts.whereType<ResolvedToolResult>()) {
      for (final attachment in result.images) {
        observations.addAll([
          ResolvedText(
            '工具 ${result.callId} 返回的图片，来源和说明见该工具结果。文件：${attachment.name}',
          ),
          ResolvedImage(attachment),
        ]);
      }
      for (final attachment in result.audios) {
        observations.addAll([
          ResolvedText(
            '工具 ${result.callId} 返回的音频，来源和说明见该工具结果。文件：${attachment.name}',
          ),
          ResolvedAudio(attachment),
        ]);
      }
      for (final attachment in result.videos) {
        observations.addAll([
          ResolvedText(
            '工具 ${result.callId} 返回的视频，来源和说明见该工具结果。文件：${attachment.name}',
          ),
          ResolvedVideo(attachment),
        ]);
      }
    }
  }
  flush();
  return output;
}
