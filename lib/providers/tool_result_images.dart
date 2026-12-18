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
      visualImageTurnId: part.visualImageTurnId,
      omittedImages: keep ? const [] : images,
      artifactIds: part.artifactIds,
      recordId: part.recordId,
      status: part.status,
      closed: part.closed,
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

/// 为包含被省略历史截图的工具结果附加显式占位说明，未省略时原样返回正文。
String toolResultTextWithOmittedImages(ResolvedToolResult result) {
  if (result.omittedImages.isEmpty) return result.content;
  final names = [
    for (final image in result.omittedImages)
      if (image.name.trim().isNotEmpty) image.name.trim(),
  ];
  final label = names.isEmpty
      ? '${result.omittedImages.length} 张'
      : names.join('、');
  final notice = '[历史截图已省略：$label，当前上下文仅保留近期画面]';
  return result.content.isEmpty ? notice : '${result.content}\n$notice';
}

/// For adapters using user image input, keep the complete tool-result group
/// contiguous, then add its images as explicitly labelled observations, not instructions.
/// Responses, Anthropic and Gemini 3+ instead use native multimodal tool results.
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
    }
  }
  flush();
  return output;
}
