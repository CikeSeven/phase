import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_breathing_dots.dart';
import '../../../core/widgets/qiaoyue_motion.dart';
import '../../../data/models/attachment.dart';
import '../../../data/models/chat_message.dart';
import '../../../data/models/message_part.dart';
import '../content/content_toolbox.dart';
import 'activity_card_group.dart';
import 'attachment_chips.dart';
import 'chat_markdown.dart';
import 'chat_retry_message.dart';
import 'chat_retry_message_bubble.dart';
import 'chat_selection_area.dart';
import 'model_picker_sheet.dart';
import 'qiaoyue_thread_rail.dart';
import 'streaming_tool_card.dart';
import 'system_message_bubble.dart';
import 'thinking_panel.dart';
import 'tool_call_card.dart';

/// 判断消息是否包含非空正文文本，不触发整条文本拼接分配。
bool messageHasText(ChatMessage message) {
  for (final part in message.parts) {
    if (part is TextPart && part.text.isNotEmpty) return true;
  }
  return false;
}

/// 统计消息内正文文本总字符数，不触发字符串拼接分配。
int messageTextLength(ChatMessage message) {
  var total = 0;
  for (final part in message.parts) {
    if (part is TextPart) total += part.text.length;
  }
  return total;
}

/// 复制整条消息正文并展示统一提示。
Future<void> copyMessageText(BuildContext context, ChatMessage message) =>
    copyContentText(context, message.text);

/// 渲染分段：连续的同类内容、或单个工具调用。
sealed class MessageContentSegment {
  const MessageContentSegment();
}

enum _SegmentKind { none, text, thinking }

class MessageTextSegment extends MessageContentSegment {
  const MessageTextSegment(this.text);

  final String text;
}

class MessageThinkingSegment extends MessageContentSegment {
  const MessageThinkingSegment(this.reasoning, this.parts);

  final String reasoning;
  final List<ReasoningPart> parts;
}

class MessageToolSegment extends MessageContentSegment {
  const MessageToolSegment(this.toolCallId);

  final String toolCallId;
}

class MessageIncompleteToolSegment extends MessageContentSegment {
  const MessageIncompleteToolSegment(this.part);

  final IncompleteToolCallPart part;
}

/// 一组连续的活动卡片（思考与工具调用）描述，供整条气泡或虚拟化切片共用。
class MessageActivityGroupSpec {
  const MessageActivityGroupSpec({
    required this.groupKey,
    required this.items,
    required this.reasoningParts,
    required this.activeReasoningPart,
    required this.fallbackThinkingDurationMs,
    required this.toolCallCount,
  });

  final Key groupKey;
  final List<MessageActivityItemSpec> items;
  final List<ReasoningPart> reasoningParts;
  final ReasoningPart? activeReasoningPart;
  final int? fallbackThinkingDurationMs;
  final int toolCallCount;
}

sealed class MessageActivityItemSpec {
  const MessageActivityItemSpec();
}

class MessageThinkingItemSpec extends MessageActivityItemSpec {
  const MessageThinkingItemSpec({
    required this.key,
    required this.reasoning,
    required this.streaming,
    required this.startedAt,
    required this.duration,
  });

  final Key key;
  final String reasoning;
  final bool streaming;
  final DateTime? startedAt;
  final Duration? duration;
}

class MessageToolItemSpec extends MessageActivityItemSpec {
  const MessageToolItemSpec({required this.key, required this.toolCallId});

  final Key key;
  final String toolCallId;
}

class MessageIncompleteToolItemSpec extends MessageActivityItemSpec {
  const MessageIncompleteToolItemSpec({required this.key, required this.part});

  final Key key;
  final IncompleteToolCallPart part;
}

/// 正文、思考与工具卡片按 Part 顺序分段。
List<MessageContentSegment> splitMessageContentSegments(ChatMessage message) {
  final segments = <MessageContentSegment>[];
  final text = StringBuffer();
  final thinking = StringBuffer();
  final thinkingParts = <ReasoningPart>[];
  var pending = _SegmentKind.none;

  void flushText() {
    if (text.isEmpty) return;
    final content = text.toString();
    if (content.trim().isNotEmpty) segments.add(MessageTextSegment(content));
    text.clear();
  }

  void flushThinking() {
    if (thinking.isEmpty) return;
    segments.add(
      MessageThinkingSegment(thinking.toString(), List.of(thinkingParts)),
    );
    thinking.clear();
    thinkingParts.clear();
  }

  void flush() {
    switch (pending) {
      case _SegmentKind.text:
        flushText();
      case _SegmentKind.thinking:
        flushThinking();
      case _SegmentKind.none:
        break;
    }
    pending = _SegmentKind.none;
  }

  for (final part in message.parts) {
    switch (part) {
      case TextPart(text: final partText):
        if (partText.isEmpty) break;
        if (pending != _SegmentKind.text) flush();
        pending = _SegmentKind.text;
        text.write(partText);
      case ReasoningPart(:final publicText):
        if (publicText.isEmpty) break;
        if (pending != _SegmentKind.thinking) flush();
        pending = _SegmentKind.thinking;
        thinking.write(publicText);
        thinkingParts.add(part);
      case ToolCallPart(:final toolCallId):
        flush();
        segments.add(MessageToolSegment(toolCallId));
      case IncompleteToolCallPart():
        flush();
        segments.add(MessageIncompleteToolSegment(part));
      default:
        break;
    }
  }
  flush();
  return segments;
}

/// 把分段规整为“正文块 / 活动卡片组”序列，供 [MessageBubble] 与超长消息虚拟化切片共用。
List<Object> groupMessageRenderBlocks({
  required ChatMessage message,
  required List<MessageContentSegment> segments,
  required bool streaming,
}) {
  final blocks = <Object>[];
  var items = <MessageActivityItemSpec>[];
  var reasoningParts = <ReasoningPart>[];
  var toolCallIds = <String>{};
  ReasoningPart? activeReasoningPart;
  final lastThinkingIndex = segments.lastIndexWhere(
    (segment) => segment is MessageThinkingSegment,
  );
  final liveThinkingIndex =
      streaming && lastThinkingIndex == segments.length - 1
      ? lastThinkingIndex
      : -1;
  var thinkingCount = 0;
  for (final segment in segments) {
    if (segment is MessageThinkingSegment) thinkingCount++;
  }
  final onlyThinking = thinkingCount == 1;
  var thinkingOrdinal = 0;
  var incompleteToolOrdinal = 0;

  void flushGroup() {
    if (items.isEmpty) return;
    final firstKey = switch (items.first) {
      MessageThinkingItemSpec(:final key) => key,
      MessageToolItemSpec(:final key) => key,
      MessageIncompleteToolItemSpec(:final key) => key,
    };
    blocks.add(
      MessageActivityGroupSpec(
        groupKey: firstKey,
        items: items,
        reasoningParts: reasoningParts,
        activeReasoningPart: activeReasoningPart,
        fallbackThinkingDurationMs: onlyThinking && !streaming
            ? message.thinkingDurationMs
            : null,
        toolCallCount: toolCallIds.length,
      ),
    );
    items = <MessageActivityItemSpec>[];
    reasoningParts = <ReasoningPart>[];
    toolCallIds = <String>{};
    activeReasoningPart = null;
  }

  for (var index = 0; index < segments.length; index++) {
    final segment = segments[index];
    switch (segment) {
      case MessageTextSegment():
        flushGroup();
        blocks.add(segment);
      case MessageThinkingSegment(:final reasoning, :final parts):
        reasoningParts.addAll(parts);
        final live =
            index == liveThinkingIndex && parts.last.durationMs == null;
        if (live) activeReasoningPart = parts.last;
        items.add(
          MessageThinkingItemSpec(
            key: ValueKey('thinking-${message.id}-${thinkingOrdinal++}'),
            reasoning: reasoning,
            streaming: live,
            startedAt: parts.last.durationMs == null
                ? parts.last.startedAt
                : null,
            duration: _thinkingDuration(
              parts,
              fallback: onlyThinking && !streaming
                  ? message.thinkingDurationMs
                  : null,
            ),
          ),
        );
      case MessageToolSegment(:final toolCallId):
        toolCallIds.add(toolCallId);
        items.add(
          MessageToolItemSpec(
            key: ValueKey('tool-$toolCallId'),
            toolCallId: toolCallId,
          ),
        );
      case MessageIncompleteToolSegment(:final part):
        items.add(
          MessageIncompleteToolItemSpec(
            key: ValueKey(
              'incomplete-tool-${message.id}-${part.partId ?? incompleteToolOrdinal++}',
            ),
            part: part,
          ),
        );
    }
  }
  flushGroup();
  return blocks;
}

Widget _buildActivityGroupWidget({
  required String conversationId,
  required Map<String, Attachment> attachments,
  required MessageActivityGroupSpec spec,
  required bool activeTurn,
  required bool hasNextRow,
}) {
  final cards = <Widget>[];
  for (var i = 0; i < spec.items.length; i++) {
    final item = spec.items[i];
    final isLastItem = i == spec.items.length - 1;
    final bottomLine = (!isLastItem || hasNextRow)
        ? QiaoyueLineTone.thread
        : QiaoyueLineTone.none;

    switch (item) {
      case MessageThinkingItemSpec():
        cards.add(
          QiaoyueThreadRow(
            topLine: item.streaming
                ? QiaoyueLineTone.accent
                : QiaoyueLineTone.thread,
            bottomLine: bottomLine,
            knot: item.streaming
                ? QiaoyueKnotKind.thinkingLive
                : QiaoyueKnotKind.thinkingDone,
            knotY: 18,
            animateEntrance: activeTurn,
            child: ThinkingPanel(
              key: item.key,
              grouped: true,
              reasoning: item.reasoning,
              streaming: item.streaming,
              startedAt: item.startedAt,
              duration: item.duration,
            ),
          ),
        );
      case MessageToolItemSpec():
        cards.add(
          ToolCallCard(
            key: item.key,
            grouped: true,
            showThreadRail: true,
            topLine: QiaoyueLineTone.thread,
            bottomLine: bottomLine,
            activeTurn: activeTurn,
            conversationId: conversationId,
            toolCallId: item.toolCallId,
            attachments: attachments,
          ),
        );
      case MessageIncompleteToolItemSpec():
        cards.add(
          IncompleteToolCallRow(
            key: item.key,
            part: item.part,
            topLine: QiaoyueLineTone.thread,
            bottomLine: bottomLine,
            activeTurn: activeTurn,
          ),
        );
    }
  }
  return ActivityCardGroup(
    key: spec.groupKey,
    reasoningParts: spec.reasoningParts,
    activeReasoningPart: spec.activeReasoningPart,
    fallbackThinkingDurationMs: spec.fallbackThinkingDurationMs,
    toolCallCount: spec.toolCallCount,
    children: cards,
  );
}

/// 巧月消息渲染：用户消息右对齐 78% 色块（无尖角）；助手消息无气泡直落画布，左侧 32dp 丝线串联。
class MessageBubble extends StatelessWidget {
  const MessageBubble({
    required this.message,
    this.attachments = const {},
    this.onRegenerate,
    this.isRunning = false,
    this.showFailure = true,
    super.key,
  });

  final ChatMessage message;
  final Map<String, Attachment> attachments;
  final Future<void> Function()? onRegenerate;
  final bool isRunning;
  final bool showFailure;

  bool get canRegenerate =>
      onRegenerate != null &&
      !isRunning &&
      message.role == ChatRole.assistant &&
      message.status != MessageStatus.streaming;

  bool get _isUser => message.role == ChatRole.user;

  List<Attachment> _resolveMessageAttachments() {
    if (attachments.isEmpty) return const [];
    List<Attachment>? found;
    for (final part in message.parts) {
      final Attachment? attachment = switch (part) {
        ImagePart(:final attachmentId) => attachments[attachmentId],
        DocumentPart(:final attachmentId) => attachments[attachmentId],
        _ => null,
      };
      if (attachment != null) {
        (found ??= <Attachment>[]).add(attachment);
      }
    }
    return found ?? const [];
  }

  @override
  Widget build(BuildContext context) {
    if (message case final ChatRetryMessage retryMessage) {
      return ChatRetryMessageBubble(message: retryMessage);
    }
    if (message.role == ChatRole.system) {
      return SystemMessageBubble(message: message);
    }
    final qy = context.qy;
    final isError = showFailure && message.status == MessageStatus.failed;
    final streaming = message.status == MessageStatus.streaming;
    final activeTurn = isRunning || streaming;
    final hasText = messageHasText(message);

    if (_isUser) {
      final userText = hasText ? message.text : '';
      final messageAttachments = _resolveMessageAttachments();
      return QiaoyueReveal(
        kind: QiaoyueRevealKind.rise,
        alignment: Alignment.bottomRight,
        animate: isRunning,
        child: Semantics(
          customSemanticsActions: !hasText
              ? null
              : {
                  CustomSemanticsAction(label: '复制消息'): () =>
                      copyMessageText(context, message),
                },
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.page,
              AppSpacing.l,
              AppSpacing.page,
              AppSpacing.xs,
            ),
            child: LayoutBuilder(
              builder: (context, constraints) => Align(
                alignment: Alignment.centerRight,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: constraints.maxWidth * 0.78,
                  ),
                  child: Material(
                    color: isError ? qy.errBg : qy.user,
                    borderRadius: AppRadius.controlAll,
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onLongPress: !hasText
                          ? null
                          : () => copyMessageText(context, message),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (messageAttachments.isNotEmpty) ...[
                              MessageAttachments(
                                attachments: messageAttachments,
                              ),
                              if (userText.isNotEmpty)
                                const SizedBox(height: AppSpacing.s),
                            ],
                            if (userText.isNotEmpty)
                              Text(
                                userText,
                                style: TextStyle(
                                  fontSize: 15,
                                  height: 24 / 15,
                                  color: isError ? qy.err : qy.ink,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    final segments = splitMessageContentSegments(message);
    final blocks = groupMessageRenderBlocks(
      message: message,
      segments: segments,
      streaming: streaming,
    );
    final showEndActions =
        !isRunning && !streaming && (hasText || canRegenerate);
    // 末尾已是流式工具节点时，工具卡片自身承载活跃茜色呼吸结，不再重复绘制生成光标。
    final showStreamingTail =
        streaming && (segments.isEmpty || segments.last is! MessageToolSegment);
    final hasBodyOrTail =
        blocks.isNotEmpty || isError || showStreamingTail || showEndActions;
    final headerBottomLine = !hasBodyOrTail
        ? QiaoyueLineTone.none
        : isError && blocks.isEmpty
        ? QiaoyueLineTone.dashed
        : activeTurn &&
              (blocks.isEmpty ||
                  (segments.isNotEmpty && segments.first is MessageToolSegment))
        ? QiaoyueLineTone.accent
        : QiaoyueLineTone.thread;

    final stepCount = segments
        .where(
          (segment) =>
              segment is MessageThinkingSegment ||
              segment is MessageToolSegment ||
              segment is MessageIncompleteToolSegment,
        )
        .length;
    final metaLabel = _metaLabel(
      isError: isError,
      activeTurn: activeTurn,
      message: message,
      stepCount: stepCount,
    );

    return SizeChangedLayoutNotifier(
      child: Semantics(
        customSemanticsActions: !hasText
            ? null
            : {
                CustomSemanticsAction(label: '复制消息'): () =>
                    copyMessageText(context, message),
              },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.page,
            AppSpacing.m,
            AppSpacing.page,
            AppSpacing.m,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              QiaoyueThreadRow(
                topLine: QiaoyueLineTone.none,
                bottomLine: headerBottomLine,
                knot: isError
                    ? QiaoyueKnotKind.startMuted
                    : QiaoyueKnotKind.startAccent,
                knotY: 11,
                animateEntrance: activeTurn,
                child: _AssistantHeaderRow(
                  label: message.modelLabel ?? '相月',
                  meta: metaLabel,
                  isError: isError,
                ),
              ),
              ChatSelectionArea(
                child: KeyedSubtree(
                  key: const ValueKey('message-body'),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < blocks.length; i++) ...[
                        if (blocks[i] case final MessageTextSegment segment)
                          QiaoyueThreadRow(
                            topLine: QiaoyueLineTone.thread,
                            bottomLine: _lineAfterBlock(
                              index: i,
                              total: blocks.length,
                              isError: isError,
                              streaming: showStreamingTail,
                              showEndActions: showEndActions,
                            ),
                            knot: QiaoyueKnotKind.none,
                            animateEntrance: activeTurn,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 5),
                              child: ChatMarkdown(
                                text: segment.text,
                                key:
                                    i == 0 &&
                                        segments.first is MessageTextSegment
                                    ? const ValueKey('message-markdown')
                                    : null,
                                textColor: qy.ink,
                                streaming: streaming,
                              ),
                            ),
                          )
                        else if (blocks[i]
                            case final MessageActivityGroupSpec group)
                          _buildActivityGroupWidget(
                            conversationId: message.conversationId,
                            attachments: attachments,
                            spec: group,
                            activeTurn: activeTurn,
                            hasNextRow:
                                i < blocks.length - 1 ||
                                isError ||
                                showStreamingTail ||
                                showEndActions,
                          ),
                      ],
                    ],
                  ),
                ),
              ),
              if (isError)
                QiaoyueThreadRow(
                  topLine: QiaoyueLineTone.dashed,
                  bottomLine: showEndActions
                      ? QiaoyueLineTone.dashed
                      : QiaoyueLineTone.none,
                  knot: QiaoyueKnotKind.retryDashed,
                  knotY: 23,
                  child: _IncompleteReplyCard(
                    onRetry: canRegenerate ? onRegenerate : null,
                  ),
                ),
              if (showStreamingTail)
                QiaoyueThreadRow(
                  topLine: QiaoyueLineTone.accent,
                  bottomLine: QiaoyueLineTone.none,
                  knot: QiaoyueKnotKind.none,
                  animateEntrance: true,
                  child: Align(
                    key: const ValueKey('generation-cursor'),
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child:
                          message.parts.every(
                            (p) => p is TextPart && p.text.isEmpty,
                          )
                          ? const AppBreathingDots(label: '正在思考')
                          : _GenerationCursor(color: qy.accent),
                    ),
                  ),
                ),
              if (showEndActions)
                QiaoyueThreadRow(
                  topLine: QiaoyueLineTone.thread,
                  bottomLine: QiaoyueLineTone.none,
                  knot: QiaoyueKnotKind.endDone,
                  knotY: 20,
                  child: _AssistantActionBar(
                    message: message,
                    hasText: hasText,
                    canRegenerate: canRegenerate,
                    onRegenerate: onRegenerate,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  static QiaoyueLineTone _lineAfterBlock({
    required int index,
    required int total,
    required bool isError,
    required bool streaming,
    required bool showEndActions,
  }) {
    if (index < total - 1) return QiaoyueLineTone.thread;
    if (isError) return QiaoyueLineTone.dashed;
    if (streaming) return QiaoyueLineTone.accent;
    if (showEndActions) return QiaoyueLineTone.thread;
    return QiaoyueLineTone.none;
  }

  static String? _metaLabel({
    required bool isError,
    required bool activeTurn,
    required ChatMessage message,
    int stepCount = 0,
  }) {
    if (isError) return '已中断';
    if (message.status == MessageStatus.cancelled) return '已停止';
    if (activeTurn) return '第 ${math.max(1, stepCount)} 步';
    final ms = message.thinkingDurationMs;
    if (ms != null && ms >= 100) {
      return '用时 ${(ms / 1000).toStringAsFixed(1)} 秒';
    }
    return null;
  }
}

/// 巧月回复未完成重试卡（赭色底 + 描边 + 墨色重试 + 描边换个模型，420ms 回弹入场）。
class _IncompleteReplyCard extends StatelessWidget {
  const _IncompleteReplyCard({this.onRetry});

  final Future<void> Function()? onRetry;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return QiaoyueReveal(
      kind: QiaoyueRevealKind.card,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 6),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: qy.errBg,
          borderRadius: AppRadius.cardAll,
          border: Border.all(color: qy.errBorder),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(LucideIcons.circleAlert, size: 16, color: qy.err),
                const SizedBox(width: 8),
                Text(
                  '回复未完成',
                  style: TextStyle(
                    fontSize: 14,
                    height: 20 / 14,
                    fontWeight: FontWeight.w600,
                    color: qy.err,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              '连接中断或模型未返回完整结果，可重新生成或切换其他模型。',
              style: TextStyle(fontSize: 13, height: 19 / 13, color: qy.ink3),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (onRetry != null)
                  FilledButton(
                    style: AppControlStyle.inkPrimary(context, compact: true),
                    onPressed: onRetry,
                    child: const Text('重试'),
                  ),
                OutlinedButton(
                  style: AppControlStyle.secondaryOutlined(
                    context,
                    compact: true,
                  ),
                  onPressed: () => showModelPickerSheet(context),
                  child: const Text('换个模型'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 超长已完成助手消息的头部切片。
class MessageHeaderSlice extends StatelessWidget {
  const MessageHeaderSlice({required this.message, super.key});

  final ChatMessage message;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.page,
        AppSpacing.m,
        AppSpacing.page,
        0,
      ),
      child: QiaoyueThreadRow(
        topLine: QiaoyueLineTone.none,
        bottomLine: QiaoyueLineTone.thread,
        knot: QiaoyueKnotKind.startAccent,
        knotY: 11,
        child: _AssistantHeaderRow(label: message.modelLabel ?? '相月'),
      ),
    );
  }
}

/// 超长已完成助手消息的单块 Markdown 虚拟化切片。
class MessageMarkdownSlice extends StatelessWidget {
  const MessageMarkdownSlice({
    required this.text,
    this.addBottomGap = false,
    this.isFirstMarkdown = false,
    super.key,
  });

  final String text;
  final bool addBottomGap;
  final bool isFirstMarkdown;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.page),
      child: QiaoyueThreadRow(
        topLine: QiaoyueLineTone.thread,
        bottomLine: QiaoyueLineTone.thread,
        knot: QiaoyueKnotKind.none,
        child: Padding(
          padding: EdgeInsets.only(top: 4, bottom: addBottomGap ? 10 : 4),
          child: ChatSelectionArea(
            child: ChatMarkdown(
              key: isFirstMarkdown ? const ValueKey('message-markdown') : null,
              text: text,
              textColor: qy.ink,
            ),
          ),
        ),
      ),
    );
  }
}

/// 超长已完成助手消息的活动卡片组切片。
class MessageActivitySlice extends StatelessWidget {
  const MessageActivitySlice({
    required this.conversationId,
    required this.attachments,
    required this.spec,
    this.addBottomGap = false,
    super.key,
  });

  final String conversationId;
  final Map<String, Attachment> attachments;
  final MessageActivityGroupSpec spec;
  final bool addBottomGap;

  @override
  Widget build(BuildContext context) {
    return SizeChangedLayoutNotifier(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.page),
        child: _buildActivityGroupWidget(
          conversationId: conversationId,
          attachments: attachments,
          spec: spec,
          activeTurn: false,
          hasNextRow: true,
        ),
      ),
    );
  }
}

/// 超长已完成助手消息的底部操作切片。
class MessageFooterSlice extends StatelessWidget {
  const MessageFooterSlice({
    required this.message,
    required this.canRegenerate,
    this.onRegenerate,
    super.key,
  });

  final ChatMessage message;
  final bool canRegenerate;
  final Future<void> Function()? onRegenerate;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.page,
        0,
        AppSpacing.page,
        AppSpacing.m,
      ),
      child: QiaoyueThreadRow(
        topLine: QiaoyueLineTone.thread,
        bottomLine: QiaoyueLineTone.none,
        knot: QiaoyueKnotKind.endDone,
        knotY: 20,
        child: _AssistantActionBar(
          message: message,
          hasText: messageHasText(message),
          canRegenerate: canRegenerate,
          onRegenerate: onRegenerate,
        ),
      ),
    );
  }
}

class _AssistantHeaderRow extends StatelessWidget {
  const _AssistantHeaderRow({
    required this.label,
    this.meta,
    this.isError = false,
  });

  final String label;
  final String? meta;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: QiaoyueTypography.serif(
                fontSize: 14,
                height: 22,
                fontWeight: FontWeight.w600,
                color: qy.ink,
              ),
            ),
          ),
          if (meta != null) ...[
            const SizedBox(width: 8),
            Text(
              meta!,
              style: TextStyle(
                fontSize: 12,
                height: 18 / 12,
                color: isError ? qy.err : qy.ink2,
                fontFeatures: QiaoyueTypography.tabularFeatures,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _AssistantActionBar extends StatelessWidget {
  const _AssistantActionBar({
    required this.message,
    required this.hasText,
    required this.canRegenerate,
    required this.onRegenerate,
  });

  final ChatMessage message;
  final bool hasText;
  final bool canRegenerate;
  final Future<void> Function()? onRegenerate;

  @override
  Widget build(BuildContext context) {
    final text = hasText ? message.text : '';
    if (text.trim().isEmpty && !canRegenerate) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: ContentToolbox(
        text: text,
        onRegenerate: canRegenerate ? onRegenerate : null,
      ),
    );
  }
}

class _GenerationCursor extends StatefulWidget {
  const _GenerationCursor({required this.color});

  final Color color;

  @override
  State<_GenerationCursor> createState() => _GenerationCursorState();
}

class _GenerationCursorState extends State<_GenerationCursor>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      value: 1,
      duration: const Duration(milliseconds: 900),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduceMotion =
        MediaQuery.disableAnimationsOf(context) ||
        !TickerMode.valuesOf(context).enabled;
    if (reduceMotion) {
      _controller.stop();
      _controller.value = 1;
    } else if (!_controller.isAnimating) {
      _controller.repeat(reverse: true, min: 0.25, max: 1);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: ExcludeSemantics(
        child: FadeTransition(
          opacity: _controller,
          child: Container(
            width: 2,
            height: 16,
            decoration: BoxDecoration(
              color: widget.color,
              borderRadius: BorderRadius.circular(1),
            ),
          ),
        ),
      ),
    );
  }
}

Duration? _thinkingDuration(List<ReasoningPart> parts, {int? fallback}) {
  var total = 0;
  var hasKnown = false;
  for (final part in parts) {
    final ms = part.durationMs;
    if (ms != null) {
      total += ms;
      hasKnown = true;
    }
  }
  if (!hasKnown) {
    return fallback == null ? null : Duration(milliseconds: fallback);
  }
  return Duration(milliseconds: total);
}
