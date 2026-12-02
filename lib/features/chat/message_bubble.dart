import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/app_icon_badge.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../data/models/attachment.dart';
import '../../../data/models/chat_message.dart';
import '../../../data/models/message_part.dart';
import 'activity_card_group.dart';
import 'attachment_chips.dart';
import 'chat_markdown.dart';
import 'chat_retry_message.dart';
import 'chat_retry_message_bubble.dart';
import 'chat_selection_area.dart';
import 'system_message_bubble.dart';
import 'thinking_panel.dart';
import 'tool_call_card.dart';

final ButtonStyle _messageActionStyle = IconButton.styleFrom(
  minimumSize: const Size(32, 48),
  fixedSize: const Size(32, 48),
  maximumSize: const Size(32, 48),
  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  padding: EdgeInsets.zero,
  alignment: Alignment.center,
);

const _userBubbleBorderRadius = BorderRadius.only(
  topLeft: Radius.circular(AppRadius.large),
  topRight: Radius.circular(AppRadius.large),
  bottomLeft: Radius.circular(AppRadius.large),
  bottomRight: Radius.circular(AppRadius.small),
);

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
Future<void> copyMessageText(BuildContext context, ChatMessage message) async {
  String feedback;
  try {
    await Clipboard.setData(ClipboardData(text: message.text));
    feedback = '已复制';
  } on PlatformException {
    feedback = '复制失败，请重试';
  }
  if (!context.mounted) return;
  ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(buildAppSnackBar(content: Text(feedback)));
}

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

/// 正文、思考与工具卡片按 Part 顺序分段：连续的同类内容合成一段，
/// 工具调用各成一段（卡片只引用记录 id，不复制参数）。
///
/// 工具循环每轮落一条助手消息，跨轮合并后各轮之间隔着工具调用，于是每轮的
/// 思考各自成区、落在它那一轮的卡片之后——不会全部叠到回答区顶部。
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

  /// 按内容出现的先后收口：先出现的那一类先成段。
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
  // 正文或工具开始后，前面的思考不再处于接收状态。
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

  void flushGroup() {
    if (items.isEmpty) return;
    final firstKey = switch (items.first) {
      MessageThinkingItemSpec(:final key) => key,
      MessageToolItemSpec(:final key) => key,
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
            // 用思考区序号而非段序号，正文先后变化不改变其身份。
            key: ValueKey('thinking-${message.id}-${thinkingOrdinal++}'),
            reasoning: reasoning,
            streaming: live,
            startedAt: parts.last.durationMs == null
                ? parts.last.startedAt
                : null,
            // 逐段汇总；仅有一段且无块级计时时，沿用消息已记录的总值。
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
    }
  }
  flushGroup();
  return blocks;
}

Widget _buildActivityGroupWidget({
  required String conversationId,
  required Map<String, Attachment> attachments,
  required MessageActivityGroupSpec spec,
}) {
  final cards = <Widget>[
    for (final item in spec.items)
      switch (item) {
        MessageThinkingItemSpec() => ThinkingPanel(
          key: item.key,
          grouped: true,
          reasoning: item.reasoning,
          streaming: item.streaming,
          startedAt: item.startedAt,
          duration: item.duration,
        ),
        MessageToolItemSpec() => ToolCallCard(
          key: item.key,
          grouped: true,
          conversationId: conversationId,
          toolCallId: item.toolCallId,
          attachments: attachments,
        ),
      },
  ];
  return ActivityCardGroup(
    key: spec.groupKey,
    reasoningParts: spec.reasoningParts,
    activeReasoningPart: spec.activeReasoningPart,
    fallbackThinkingDurationMs: spec.fallbackThinkingDurationMs,
    toolCallCount: spec.toolCallCount,
    children: cards,
  );
}

/// 用户消息保留右侧色面，AI 正文使用完整的阅读宽度。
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

  /// 当前会话的附件索引，用于把 Part 里的附件引用还原成文件。
  final Map<String, Attachment> attachments;

  /// 从原用户消息重新生成整轮回答；仅当前分支最后一条回答会传入。
  final Future<void> Function()? onRegenerate;

  /// 整轮运行尚未收尾，包括工具执行与等待，不等同于单次模型流式响应。
  final bool isRunning;

  /// 独立系统消息已说明失败时，助手正文保留普通阅读样式。
  final bool showFailure;

  bool get canRegenerate =>
      onRegenerate != null &&
      !isRunning &&
      message.role == ChatRole.assistant &&
      message.status != MessageStatus.streaming;

  bool get _isUser => message.role == ChatRole.user;

  /// 用户消息的附件与正文；助手消息的正文与思考分开渲染。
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

  List<Widget> _buildAssistantBlocks({
    required List<MessageContentSegment> segments,
    required Color textColor,
    required bool streaming,
  }) {
    final blocks = groupMessageRenderBlocks(
      message: message,
      segments: segments,
      streaming: streaming,
    );
    final children = <Widget>[];
    for (var i = 0; i < blocks.length; i++) {
      final block = blocks[i];
      if (block case final MessageTextSegment segment) {
        children.add(
          ChatMarkdown(
            text: segment.text,
            key: i == 0 && segments.first is MessageTextSegment
                ? const ValueKey('message-markdown')
                : null,
            textColor: textColor,
            streaming: streaming,
          ),
        );
      } else if (block case final MessageActivityGroupSpec group) {
        children.add(
          _buildActivityGroupWidget(
            conversationId: message.conversationId,
            attachments: attachments,
            spec: group,
          ),
        );
      }
    }
    return children;
  }

  @override
  Widget build(BuildContext context) {
    if (message case final ChatRetryMessage retryMessage) {
      return ChatRetryMessageBubble(message: retryMessage);
    }
    if (message.role == ChatRole.system) {
      return SystemMessageBubble(message: message);
    }
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isError = showFailure && message.status == MessageStatus.failed;
    final streaming = message.status == MessageStatus.streaming;
    final hasText = messageHasText(message);
    final textColor = isError
        ? colors.onErrorContainer
        : _isUser
        ? colors.onPrimaryContainer
        : colors.onSurface;
    final textStyle = theme.textTheme.bodyLarge?.copyWith(
      color: textColor,
      height: 1.5,
    );

    if (_isUser) {
      final userText = hasText ? message.text : '';
      final messageAttachments = _resolveMessageAttachments();
      return Semantics(
        customSemanticsActions: !hasText
            ? null
            : {
                CustomSemanticsAction(label: '复制消息'): () =>
                    copyMessageText(context, message),
              },
        child: Padding(
          padding: const EdgeInsets.only(
            left: AppSpacing.l,
            top: AppSpacing.m,
            right: AppSpacing.l,
            bottom: AppSpacing.xs,
          ),
          child: LayoutBuilder(
            builder: (context, constraints) => Align(
              alignment: Alignment.centerRight,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: constraints.maxWidth * 0.88,
                ),
                child: Material(
                  color:
                      (isError
                              ? colors.errorContainer
                              : colors.primaryContainer)
                          .withValues(alpha: 0.82),
                  borderRadius: _userBubbleBorderRadius,
                  child: InkWell(
                    onLongPress: !hasText
                        ? null
                        : () => copyMessageText(context, message),
                    borderRadius: _userBubbleBorderRadius,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.l,
                        vertical: AppSpacing.m,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (messageAttachments.isNotEmpty) ...[
                            MessageAttachments(attachments: messageAttachments),
                            if (userText.isNotEmpty)
                              const SizedBox(height: AppSpacing.s),
                          ],
                          if (userText.isNotEmpty)
                            Text(userText, style: textStyle),
                        ],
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
    return SizeChangedLayoutNotifier(
      child: Semantics(
        customSemanticsActions: !hasText
            ? null
            : {
                CustomSemanticsAction(label: '复制消息'): () =>
                    copyMessageText(context, message),
              },
        child: Padding(
          // 同一问答紧凑排列，下一条用户消息仍保留分组留白。
          padding: const EdgeInsets.only(
            left: AppSpacing.l,
            top: AppSpacing.xs,
            right: AppSpacing.l,
            bottom: AppSpacing.m,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _AssistantHeaderRow(
                label: message.modelLabel ?? '相月',
                theme: theme,
                colors: colors,
              ),
              ChatSelectionArea(
                child: Container(
                  key: const ValueKey('message-body'),
                  padding: isError
                      ? const EdgeInsets.all(AppSpacing.l)
                      : EdgeInsets.zero,
                  decoration: isError
                      ? BoxDecoration(
                          color: colors.errorContainer.withValues(alpha: 0.72),
                          borderRadius: AppRadius.mediumAll,
                          border: Border.all(
                            color: colors.error.withValues(alpha: 0.24),
                          ),
                        )
                      : const BoxDecoration(),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (isError) ...[
                        Row(
                          children: [
                            Icon(
                              LucideIcons.circleAlert,
                              size: 18,
                              color: colors.onErrorContainer,
                            ),
                            const SizedBox(width: AppSpacing.s),
                            Expanded(
                              child: Text(
                                '回复未完成',
                                style: theme.textTheme.labelLarge?.copyWith(
                                  color: colors.onErrorContainer,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.s),
                      ],
                      ..._buildAssistantBlocks(
                        segments: segments,
                        textColor: textColor,
                        streaming: streaming,
                      ),
                    ],
                  ),
                ),
              ),
              if (streaming)
                Align(
                  key: const ValueKey('generation-cursor'),
                  alignment: Alignment.centerLeft,
                  child: _GenerationCursor(
                    style: textStyle?.copyWith(color: colors.onSurfaceVariant),
                  ),
                ),
              if (!isRunning && !streaming)
                _AssistantActionBar(
                  message: message,
                  hasText: hasText,
                  canRegenerate: canRegenerate,
                  onRegenerate: onRegenerate,
                ),
            ],
          ),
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
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(
        left: AppSpacing.l,
        top: AppSpacing.xs,
        right: AppSpacing.l,
      ),
      child: _AssistantHeaderRow(
        label: message.modelLabel ?? '相月',
        theme: theme,
        colors: theme.colorScheme,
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
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.only(
        left: AppSpacing.l,
        right: AppSpacing.l,
        bottom: addBottomGap ? AppSpacing.s : 0,
      ),
      child: ChatSelectionArea(
        child: ChatMarkdown(
          key: isFirstMarkdown ? const ValueKey('message-markdown') : null,
          text: text,
          textColor: colors.onSurface,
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
        padding: EdgeInsets.only(
          left: AppSpacing.l,
          right: AppSpacing.l,
          bottom: addBottomGap ? AppSpacing.s : 0,
        ),
        child: _buildActivityGroupWidget(
          conversationId: conversationId,
          attachments: attachments,
          spec: spec,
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
      padding: const EdgeInsets.only(
        left: AppSpacing.l,
        right: AppSpacing.l,
        bottom: AppSpacing.m,
      ),
      child: _AssistantActionBar(
        message: message,
        hasText: messageHasText(message),
        canRegenerate: canRegenerate,
        onRegenerate: onRegenerate,
      ),
    );
  }
}

class _AssistantHeaderRow extends StatelessWidget {
  const _AssistantHeaderRow({
    required this.label,
    required this.theme,
    required this.colors,
  });

  final String label;
  final ThemeData theme;
  final ColorScheme colors;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: Row(
        children: [
          const AppIconBadge(
            icon: LucideIcons.sparkles,
            tone: AppTone.teal,
            size: 32,
            iconSize: 18,
          ),
          const SizedBox(width: AppSpacing.s),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ),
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
    return Transform.translate(
      offset: const Offset(-4, 0),
      child: Padding(
        padding: const EdgeInsets.only(top: AppSpacing.xs),
        child: Row(
          children: [
            IconButton(
              key: const ValueKey('copy-message'),
              tooltip: '复制全文',
              style: _messageActionStyle,
              onPressed: !hasText
                  ? null
                  : () => copyMessageText(context, message),
              icon: const Icon(LucideIcons.copy, size: 20),
            ),
            if (canRegenerate) ...[
              const SizedBox(width: AppSpacing.s),
              IconButton(
                key: const ValueKey('regenerate-message'),
                tooltip: '重新生成',
                style: _messageActionStyle,
                onPressed: onRegenerate,
                icon: const Icon(LucideIcons.rotateCw, size: 20),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _GenerationCursor extends StatefulWidget {
  const _GenerationCursor({this.style});

  final TextStyle? style;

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
        MediaQuery.accessibleNavigationOf(context) ||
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
          child: Text('▍', style: widget.style),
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
