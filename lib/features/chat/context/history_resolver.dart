import 'dart:io';

import '../../../core/media/media_input_spec.dart';
import '../../../data/models/agent_run.dart';
import '../../../data/models/attachment.dart';
import '../../../data/models/chat_message.dart';
import '../../../data/models/chat_request.dart';
import '../../../data/models/message_part.dart';
import '../../../data/models/provider_profile.dart';
import '../../../data/models/tool_call_record.dart';
import '../../../data/models/tool_source.dart';
import '../../../data/models/tool_policy.dart';
import '../../../data/repositories/agent_run_repository.dart';
import '../../../data/repositories/conversation_repository.dart';
import '../../../providers/tool_result_images.dart';
import '../../generative_ui/engine/ui_history_projector.dart';
import '../../tools/tool.dart';
import '../../tools/tool_result_projection.dart';
import 'read_history_tool.dart';

class HistoryResolver {
  const HistoryResolver({
    required this.repository,
    required this.runs,
    required this.profile,
    required this.registry,
  });
  final ConversationRepository repository;
  final AgentRunRepository runs;
  final ProviderProfile profile;
  final ToolRegistry registry;

  /// 当前分支 + 工具记录 → 一次请求的内容（design 第二部分 §3）。
  ///
  /// 工具调用与结果按记录成组保留：调用引用的记录与结果消息都存在才进入
  /// 请求，缺少结果消息时按已知记录补回错误，不留下孤立调用。
  Future<List<ResolvedMessage>> resolve(
    List<ChatMessage> messages,
    Map<String, Attachment> attachments, {
    required String currentModelId,
  }) async {
    final records = await historyRecords(repository, messages);
    // Batch-load all unique runIds referenced by matching-model messages in a single SQL query
    // instead of N+1 sequential `runs.getById(...)` queries on 500–1000 message threads.
    final neededRunIds = <String>{
      for (final message in messages)
        if (message.modelLabel == currentModelId && message.runId != null)
          message.runId!,
    };
    final sourceRuns = neededRunIds.isEmpty
        ? const <String, AgentRun>{}
        : await runs.getByIds(neededRunIds);
    final attachmentTextCache = <String, String?>{};
    // 原始结果从工具记录统一投影；没有结果正文时沿用已保存的结果消息。
    final results = <String, ResolvedToolResult>{};
    for (final message in messages) {
      for (final part in message.parts) {
        if (part is! ToolResultPart) continue;
        final record = records[part.toolCallId];
        final callId = record?.providerCallId;
        if (record == null || callId == null) continue;
        final acceptsToolMedia =
            (record.source?.kind != ToolSourceKind.mcp &&
                const {
                  'read_file',
                  'video_read',
                  'delegate_task',
                  'generate_video',
                }.contains(record.toolName)) ||
            record.source?.kind == ToolSourceKind.mcp;
        results[part.toolCallId] = ResolvedToolResult(
          recordId: record.id,
          status: record.status.name,
          closed: !const {
            ToolCallStatus.prepared,
            ToolCallStatus.awaitingConfirmation,
            ToolCallStatus.executing,
          }.contains(record.status),
          isUncertainOutcome: record.hasUncertainOutcome,
          callId: callId,
          visualImageTurnId:
              record.source?.kind != ToolSourceKind.mcp &&
                  (visualOperationTools.contains(record.toolName) ||
                      record.toolName == 'browser')
              ? record.assistantMessageId
              : null,
          images:
              (record.source?.kind != ToolSourceKind.mcp &&
                      const {
                        'read_file',
                        'video_read',
                        'generate_image',
                        'browser',
                        'delegate_task',
                      }.contains(record.toolName)) ||
                  visualOperationTools.contains(record.toolName) ||
                  record.source?.kind == ToolSourceKind.mcp
              ? [
                  for (final id in record.artifacts)
                    if (attachments[id]?.isImage == true) attachments[id]!,
                ]
              : const [],
          audios: acceptsToolMedia
              ? [
                  for (final id in record.artifacts)
                    if (attachments[id]?.isAudio == true) attachments[id]!,
                ]
              : const [],
          videos: acceptsToolMedia
              ? [
                  for (final id in record.artifacts)
                    if (attachments[id]?.isVideo == true) attachments[id]!,
                ]
              : const [],
          content: toolResultText(
            record,
            fallback: message.text.isNotEmpty ? message.text : null,
          ),
          artifactIds: record.artifacts,
          isError: record.status != ToolCallStatus.succeeded,
        );
      }
    }

    // 仅近期 2 条含生成式 UI / 文案块的助手消息保留完整源码，更早历史投影为精简 JSON + sourceRef。
    final uiAssistantIds = [
      for (final message in messages)
        if (message.role == ChatRole.assistant &&
            message.parts.any(
              (p) => p is GeneratedUiPart || p is WritingBlockPart,
            ))
          message.id,
    ];
    final fullSourceUiMessageIds =
        uiAssistantIds.length <=
            UiHistoryProjector.defaultFullSourceTailAssistants
        ? uiAssistantIds.toSet()
        : uiAssistantIds
              .sublist(
                uiAssistantIds.length -
                    UiHistoryProjector.defaultFullSourceTailAssistants,
              )
              .toSet();

    // 独立进度消息历史投影：仅当前运行与最近 1 个已完成轮次保留完整中间进度文本，
    // 更早且已产生最终回答的历史轮次折叠冗长进度文本（不破坏工具配对与同源 providerData 回放）。
    final answeredRunIds = <String>{};
    final completedAssistantTailIds = <String>{};
    for (var i = messages.length - 1; i >= 0; i--) {
      final m = messages[i];
      if (m.role != ChatRole.assistant) continue;
      final hasAnswer = m.parts.any(
        (p) =>
            p is TextPart &&
            p.kind == TextPartKind.answer &&
            p.text.trim().isNotEmpty,
      );
      if (hasAnswer && m.runId != null) {
        answeredRunIds.add(m.runId!);
      }
      if (completedAssistantTailIds.length < 2) {
        completedAssistantTailIds.add(m.id);
      }
    }
    final latestAnsweredRunId = messages.reversed
        .where(
          (m) =>
              m.role == ChatRole.assistant &&
              m.runId != null &&
              answeredRunIds.contains(m.runId),
        )
        .map((m) => m.runId)
        .firstOrNull;

    final resolved = <ResolvedMessage>[];
    for (final message in messages) {
      // 被中断（停止生成）或出错收场的那一轮：已经产出的正文、已经执行的调用与
      // 结果照常进上下文——用户看到的和模型知道的要对得上，否则模型不知道文件
      // 已经写过、请求已经发过，下一轮可能重做一遍。
      final interrupted =
          message.role == ChatRole.assistant && _isInterrupted(message);
      var sameModel = message.modelLabel == currentModelId;
      if (sameModel && message.runId != null) {
        final source = sourceRuns[message.runId!]?.configuration;
        sameModel =
            source != null &&
            source.connection.profileId == profile.id &&
            source.connection.protocol == profile.protocol.name &&
            source.connection.baseUrl == profile.baseUrl &&
            source.modelSelection.modelId == currentModelId;
      } else if (message.runId == null) {
        sameModel = false;
      }
      final isOlderCompletedProgressTurn =
          message.role == ChatRole.assistant &&
          !completedAssistantTailIds.contains(message.id) &&
          message.runId != null &&
          message.runId != latestAnsweredRunId &&
          answeredRunIds.contains(message.runId);
      final parts = <ResolvedPart>[];
      // 有调用却没有结果的调用：补一条合成结果，而不是把调用删掉
      // （pi transform-messages 规则 5）。删掉会让模型以为自己没调用过，
      // 补上它才知道那次调用没有得到结果。
      final missingResults = <ResolvedToolCall, ToolCallRecord>{};
      for (final part in message.parts) {
        switch (part) {
          case TextPart(:final text, :final kind):
            if (message.role != ChatRole.tool && text.isNotEmpty) {
              final keepProviderReplay =
                  !interrupted && sameModel && part.providerData != null;
              if (kind == TextPartKind.progress &&
                  isOlderCompletedProgressTurn &&
                  !keepProviderReplay) {
                // 更早已完成轮次的中间过程播报折叠为单行，避免重复占用上下文
                final compact = text.trim().replaceAll(RegExp(r'\s+'), ' ');
                final brief = compact.length > 48
                    ? '${compact.substring(0, 48)}…'
                    : compact;
                parts.add(ResolvedText('[阶段进度：$brief]'));
              } else {
                parts.add(
                  ResolvedText(
                    text,
                    providerData: interrupted ? null : part.providerData,
                  ),
                );
              }
            }
          case RuntimeContextPart(:final text):
            if (message.role == ChatRole.system) parts.add(ResolvedText(text));
          case ReasoningPart(:final publicText, :final providerData):
            // 中断那一轮的思考是半截的：回放给模型会把它带回被打断的思路，
            // 而半截思考既没有完整签名也不该当正文发回去。
            if (interrupted) break;
            // 只有协议状态的块（redacted thinking、只带回加密载荷的推理）也要
            // 带上：它们没有可展示文本，但缺了下一轮请求会被判为配对缺失。
            if (publicText.isNotEmpty || providerData != null) {
              parts.add(
                ResolvedReasoning(publicText, providerData: providerData),
              );
            }
          case ImagePart(:final attachmentId):
            final attachment = attachments[attachmentId];
            if (attachment != null) {
              // 紧挨图片前附带附件 ID 与文件名标签（不暴露宿主绝对路径），
              // 让模型在调用生图/生视频等工具时可直接引用用户发送的图片。
              parts.add(
                ResolvedText(
                  formatAttachedImageTag(
                    id: attachment.id,
                    name: attachment.name,
                  ),
                ),
              );
              parts.add(ResolvedImage(attachment));
            }
          case DocumentPart(:final attachmentId):
            final attachment = attachments[attachmentId];
            if (attachment != null && attachment.isAudio) {
              parts.add(ResolvedAudio(attachment));
            } else if (attachment != null && attachment.isVideo) {
              parts.add(ResolvedVideo(attachment));
            } else {
              final text = await _resolveNonImageAttachment(
                attachment,
                attachmentTextCache,
              );
              if (text != null) parts.add(ResolvedText(text));
            }
          case ToolCallPart(:final toolCallId):
            final record = records[toolCallId];
            final callId = record?.providerCallId;
            // 记录缺失（调用没落库）的调用不进入请求：没有 id 就没法配对。
            if (record == null || callId == null) break;
            final call = ResolvedToolCall(
              recordId: record.id,
              historyReadOnly:
                  record.source?.kind != ToolSourceKind.mcp &&
                  historyReadOnlyTool(registry.byName(record.toolName)),
              isMcp: record.source?.kind == ToolSourceKind.mcp,
              callId: callId,
              toolName: record.toolName,
              arguments: record.arguments,
              originalArgumentsJson: record.originalArgumentsJson,
              providerData: record.providerData,
            );
            parts.add(call);
            if (!results.containsKey(toolCallId)) missingResults[call] = record;
          case ToolResultPart(:final toolCallId):
            // 结果由所在消息自己回填（协议要求它与调用分属不同角色）。
            final result = results[toolCallId];
            if (result != null) parts.add(result);
          case GeneratedUiPart():
            if (message.role == ChatRole.tool) break;
            final projected = UiHistoryProjector.projectPart(
              part,
              keepFullSource: fullSourceUiMessageIds.contains(message.id),
            );
            if (projected.isNotEmpty) parts.add(ResolvedText(projected));
          case WritingBlockPart():
            if (message.role == ChatRole.tool) break;
            final projected = UiHistoryProjector.projectWritingBlock(
              part,
              keepFullSource: fullSourceUiMessageIds.contains(message.id),
            );
            if (projected.isNotEmpty) parts.add(ResolvedText(projected));
          case UiEventPart():
            if (message.role == ChatRole.tool) break;
            final projected = UiHistoryProjector.projectUserEvent(part);
            if (projected.isNotEmpty) parts.add(ResolvedText(projected));
          case IncompleteToolCallPart():
          case ProviderPart():
            // 未完成流式调用与协议块均不进入请求。
            break;
        }
      }
      if (parts.isEmpty) continue;
      resolved.add(
        ResolvedMessage(
          role: message.role,
          sourceMessageId: message.id,
          parts: parts,
          runtimeContextSections: {
            if (message.role == ChatRole.system)
              for (final part in message.parts.whereType<RuntimeContextPart>())
                part.section,
          },
          // 协议状态绑定配置、协议与模型；名称相同不代表签名可以跨端点回放。
          sameModel: sameModel,
        ),
      );
      if (missingResults.isNotEmpty) {
        resolved.add(
          ResolvedMessage(
            role: ChatRole.tool,
            sourceMessageId: message.id,
            sameModel: sameModel,
            parts: [
              for (final entry in missingResults.entries)
                ResolvedToolResult(
                  recordId: entry.value.id,
                  status: entry.value.status.name,
                  closed: !const {
                    ToolCallStatus.prepared,
                    ToolCallStatus.awaitingConfirmation,
                    ToolCallStatus.executing,
                  }.contains(entry.value.status),
                  isUncertainOutcome: entry.value.hasUncertainOutcome,
                  callId: entry.key.callId,
                  artifactIds: entry.value.artifacts,
                  content: toolResultText(entry.value, fallback: _noResultText),
                  isError: entry.value.status != ToolCallStatus.succeeded,
                ),
            ],
          ),
        );
      }
    }
    // 按阶梯高水位保留近期视觉观察轮次，并按合并字节高水位控制历史音视频工具结果。
    return projectToolResultMedia(projectVisualToolImages(resolved));
  }

  /// 调用没有得到结果时的合成回执。
  static const _noResultText = '调用未返回完整结果（尚未执行或运行已中断）。';

  /// 这一轮是否被中途打断（用户停止或出错收场）：它的思考块不完整，
  /// 不进上下文；已产出的正文与已执行的调用照常保留。
  static bool _isInterrupted(ChatMessage message) =>
      message.status == MessageStatus.failed ||
      message.status == MessageStatus.cancelled;

  /// 解析非图片附件：新文件/视频附件只传递路径与元数据，不读取或灌入正文；
  /// 历史文本/文档附件保留原有读取行为（改为异步非阻塞读取 + 单次解析内缓存）。
  Future<String?> _resolveNonImageAttachment(
    Attachment? attachment,
    Map<String, String?> cache,
  ) async {
    if (attachment == null) return null;
    if (cache.containsKey(attachment.id)) return cache[attachment.id];
    if (attachment.isPathReference) {
      final tag = attachment.isVideo
          ? 'attached_video'
          : attachment.isAudio
          ? 'attached_audio'
          : 'attached_file';
      final sizeLabel = _formatSize(attachment.size);
      final value =
          '<$tag name="${_xmlEscape(attachment.name)}" '
          'path="${_xmlEscape(attachment.localPath)}" '
          'mime="${_xmlEscape(attachment.mimeType)}" '
          'size="$sizeLabel" />';
      cache[attachment.id] = value;
      return value;
    }
    final error = attachment.extractionError;
    if (error != null) {
      final value = '【附件「${attachment.name}」未能提取文字：$error】';
      cache[attachment.id] = value;
      return value;
    }
    final path = attachment.extractedTextPath ?? attachment.localPath;
    try {
      final content = await File(path).readAsString();
      cache[attachment.id] = content;
      return content;
    } on FileSystemException {
      final value = '【附件「${attachment.name}」无法读取】';
      cache[attachment.id] = value;
      return value;
    } on FormatException {
      final value = '【附件「${attachment.name}」不是可读取的 UTF-8 文本】';
      cache[attachment.id] = value;
      return value;
    }
  }

  static String _xmlEscape(String value) => value
      .replaceAll('&', '&amp;')
      .replaceAll('"', '&quot;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');

  static String _formatSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}

/// 分支里引用到的工具记录：消息只存记录 id，参数与结果按 id 读回。
Future<Map<String, ToolCallRecord>> historyRecords(
  ConversationRepository repository,
  List<ChatMessage> messages,
) async {
  final ids = <String>{};
  for (final message in messages) {
    for (final part in message.parts) {
      switch (part) {
        case ToolCallPart(:final toolCallId):
        case ToolResultPart(:final toolCallId):
          ids.add(toolCallId);
        default:
          break;
      }
    }
  }
  if (ids.isEmpty) return const {};
  return repository.toolCallsByIds(ids);
}
