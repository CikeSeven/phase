import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/theme/app_control_style.dart';
import '../../core/theme/app_motion.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_breathing_dots.dart';
import '../../core/widgets/qiaoyue_motion.dart';
import '../../data/models/attachment.dart';
import '../../data/models/chat_message.dart';
import '../../data/models/message_part.dart';
import '../../data/models/tool_call_record.dart';
import '../../data/repositories/tool_call_repository.dart';
import '../content/content_toolbox.dart';
import '../tools/tool_card.dart';
import 'activity_card_group.dart';
import 'attachment_chips.dart';
import 'chat_controller.dart';
import 'chat_markdown.dart';
import 'chat_retry_message.dart';
import 'chat_retry_message_bubble.dart';
import 'chat_selection_area.dart';
import 'choreography_primitives.dart';
import 'message_actions_sheet.dart';
import 'model_picker_sheet.dart';
import 'qiaoyue_thread_rail.dart';
import 'streaming_tool_call.dart';
import 'streaming_tool_card.dart';
import 'system_message_bubble.dart';
import 'thinking_panel.dart';
import 'tool_call_card.dart';
import 'turn_choreography.dart';
import 'turn_choreography_providers.dart';
import 'turn_section_widgets.dart';
import 'turn_stitch_and_outcome.dart';
import 'usage/usage_panel.dart';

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

/// 一组连续的活动卡片（思考与工具调用）描述，供纯问答或超长消息虚拟化切片共用。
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

/// 把分段规整为“正文块 / 活动卡片组”序列，供纯问答气泡与超长消息虚拟化切片共用。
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

/// 巧月消息渲染（严格对标「相月消息编排」交互原型）：
/// - 用户消息：右对齐最大 78% 色块（圆角 12、内边距 10/14），新发送时 420ms 标准弹簧抬升入场；
/// - 助手消息：无气泡直落画布，左侧 26dp 丝线轨道贯通「抬头 → 针脚汇总 → 改动产出条 →
///   可折展阶段段落（旁白 / 思考三行窗 / 查阅聚合 / 工具卡）→ 最终回答 → 结尾操作栏」。
class MessageBubble extends StatelessWidget {
  const MessageBubble({
    required this.message,
    this.attachments = const {},
    this.onRegenerate,
    this.isRunning = false,
    this.showFailure = true,
    this.animateUserEntrance = false,
    this.toolRecordsOverride,
    this.streamingToolsOverride,
    this.runTimingOverride,
    super.key,
  });

  final ChatMessage message;
  final Map<String, Attachment> attachments;
  final Future<void> Function()? onRegenerate;
  final bool isRunning;
  final bool showFailure;

  /// 新发送的用户消息启用 420ms 标准弹簧上移淡入（`.um` `msgIn`）。
  final bool animateUserEntrance;

  /// 可选注入（测试或预加载路径），绕过 Riverpod 订阅直接编译编排模型。
  final Map<String, ToolCallRecord>? toolRecordsOverride;
  final Map<String, StreamingToolCall>? streamingToolsOverride;
  final TurnRunTiming? runTimingOverride;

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
    if (_isUser) {
      return _UserMessageBubble(
        message: message,
        attachments: _resolveMessageAttachments(),
        isError: showFailure && message.status == MessageStatus.failed,
        animateEntrance: animateUserEntrance || isRunning,
      );
    }

    return _AssistantTurnOrchestrator(
      message: message,
      attachments: attachments,
      isRunning: isRunning,
      showFailure: showFailure,
      canRegenerate: canRegenerate,
      onRegenerate: onRegenerate,
      toolRecordsOverride: toolRecordsOverride,
      streamingToolsOverride: streamingToolsOverride,
      runTimingOverride: runTimingOverride,
    );
  }
}

class _UserMessageBubble extends StatefulWidget {
  const _UserMessageBubble({
    required this.message,
    required this.attachments,
    required this.isError,
    required this.animateEntrance,
  });

  final ChatMessage message;
  final List<Attachment> attachments;
  final bool isError;
  final bool animateEntrance;

  @override
  State<_UserMessageBubble> createState() => _UserMessageBubbleState();
}

class _UserMessageBubbleState extends State<_UserMessageBubble>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: AppMotion.userMsgIn,
    value: widget.animateEntrance ? 0 : 1,
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!widget.animateEntrance || AppMotion.reduce(context)) {
      _controller.value = 1;
      _started = true;
    } else if (!_started) {
      _started = true;
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final hasText = messageHasText(widget.message);
    final userText = hasText ? widget.message.text : '';

    final bubble = Semantics(
      customSemanticsActions: !hasText
          ? null
          : {
              CustomSemanticsAction(label: '复制消息'): () =>
                  copyMessageText(context, widget.message),
            },
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.page,
          AppSpacing.s,
          AppSpacing.page,
          AppSpacing.s,
        ),
        child: LayoutBuilder(
          builder: (context, constraints) => Align(
            alignment: Alignment.centerRight,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: constraints.maxWidth * 0.78,
              ),
              child: Material(
                color: widget.isError ? qy.errBg : qy.user,
                borderRadius: AppRadius.controlAll,
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onLongPress: !hasText
                      ? null
                      : () => copyMessageText(context, widget.message),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (widget.attachments.isNotEmpty) ...[
                          MessageAttachments(attachments: widget.attachments),
                          if (userText.isNotEmpty)
                            const SizedBox(height: AppSpacing.s),
                        ],
                        if (userText.isNotEmpty)
                          Text(
                            userText,
                            style: TextStyle(
                              fontSize: 15,
                              height: 24 / 15,
                              color: widget.isError ? qy.err : qy.ink,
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
    );

    if (!widget.animateEntrance || AppMotion.reduce(context)) return bubble;

    return AnimatedBuilder(
      animation: _controller,
      child: bubble,
      builder: (context, child) {
        final raw = _controller.value;
        final settled = raw >= 1;
        final opacity = settled
            ? 1.0
            : Curves.easeOut.transform((raw * 1.8).clamp(0.0, 1.0));
        final t = settled ? 1.0 : AppMotion.userMsgCurve.transform(raw);
        return Opacity(
          opacity: opacity,
          child: Transform.translate(
            offset: settled ? Offset.zero : Offset(0, 14 * (1 - t)),
            child: child,
          ),
        );
      },
    );
  }
}

class _AssistantTurnOrchestrator extends StatefulWidget {
  const _AssistantTurnOrchestrator({
    required this.message,
    required this.attachments,
    required this.isRunning,
    required this.showFailure,
    required this.canRegenerate,
    required this.onRegenerate,
    this.toolRecordsOverride,
    this.streamingToolsOverride,
    this.runTimingOverride,
  });

  final ChatMessage message;
  final Map<String, Attachment> attachments;
  final bool isRunning;
  final bool showFailure;
  final bool canRegenerate;
  final Future<void> Function()? onRegenerate;
  final Map<String, ToolCallRecord>? toolRecordsOverride;
  final Map<String, StreamingToolCall>? streamingToolsOverride;
  final TurnRunTiming? runTimingOverride;

  @override
  State<_AssistantTurnOrchestrator> createState() =>
      _AssistantTurnOrchestratorState();
}

class _AssistantTurnOrchestratorState extends State<_AssistantTurnOrchestrator>
    with AutomaticKeepAliveClientMixin {
  bool _processExpanded = false;

  @override
  bool get wantKeepAlive => _processExpanded;

  List<String> _extractToolIds() {
    final ids = <String>[];
    final seen = <String>{};
    for (final part in widget.message.parts) {
      if (part is ToolCallPart && seen.add(part.toolCallId)) {
        ids.add(part.toolCallId);
      }
    }
    return ids;
  }

  bool _hasProviderScope(BuildContext context) {
    try {
      ProviderScope.containerOf(context, listen: false);
      return true;
    } catch (_) {
      return false;
    }
  }

  void _toggleProcessExpanded() {
    setState(() => _processExpanded = !_processExpanded);
    updateKeepAlive();
  }

  void _collapseProcess() {
    if (!_processExpanded) return;
    setState(() => _processExpanded = false);
    updateKeepAlive();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final toolIds = _extractToolIds();
    final hasTools = toolIds.isNotEmpty;
    final hasIncomplete = widget.message.parts.any(
      (p) => p is IncompleteToolCallPart,
    );
    final needsWatchers =
        (hasTools || widget.message.runId != null) &&
        widget.toolRecordsOverride == null &&
        _hasProviderScope(context);

    if (needsWatchers) {
      final idsKey = toolIds.join(',');
      return Consumer(
        builder: (context, ref, _) {
          Map<String, ToolCallRecord> records = const {};
          if (hasTools) {
            final repo = ref.watch(toolCallRepositoryProvider).value;
            if (toolIds.length == 1) {
              final id = toolIds.single;
              final cached = repo == null
                  ? null
                  : ToolCallRepository.peekCached(repo, id);
              final watched =
                  ref.watch(toolCallRecordProvider(id)).value ?? cached;
              if (watched != null) records = {id: watched};
            } else {
              final cached = repo == null
                  ? const <String, ToolCallRecord>{}
                  : ToolCallRepository.peekManyCached(repo, toolIds);
              final watched = ref.watch(turnToolCallsProvider(idsKey)).value;
              records = watched ?? cached;
            }
          }
          final streamingCalls = hasTools
              ? ref.watch(
                  chatControllerProvider.select((state) {
                    final session =
                        state.sessions[widget.message.conversationId];
                    if (session != null) return session.streamingToolCalls;
                    return state.activeConversationId ==
                            widget.message.conversationId
                        ? state.streamingToolCalls
                        : const <String, StreamingToolCall>{};
                  }),
                )
              : const <String, StreamingToolCall>{};
          final runId = widget.message.runId;
          final timing =
              widget.runTimingOverride ??
              (runId == null
                  ? null
                  : ref.watch(turnRunTimingProvider(runId)).value);

          return _buildTurnBody(
            context,
            records: records,
            streamingCalls: streamingCalls,
            timing: timing,
            hasToolProcess: hasTools || hasIncomplete,
            hasProviderScope: true,
          );
        },
      );
    }

    return _buildTurnBody(
      context,
      records: widget.toolRecordsOverride ?? const {},
      streamingCalls: widget.streamingToolsOverride ?? const {},
      timing: widget.runTimingOverride,
      hasToolProcess: hasTools || hasIncomplete,
      hasProviderScope: _hasProviderScope(context),
    );
  }

  Widget _buildTurnBody(
    BuildContext context, {
    required Map<String, ToolCallRecord> records,
    required Map<String, StreamingToolCall> streamingCalls,
    required TurnRunTiming? timing,
    required bool hasToolProcess,
    required bool hasProviderScope,
  }) {
    final qy = context.qy;
    final message = widget.message;
    final isError =
        widget.showFailure && message.status == MessageStatus.failed;
    final isStopped =
        message.status == MessageStatus.cancelled ||
        (timing?.isStopped ?? false);
    final streaming = message.status == MessageStatus.streaming;
    final activeTurn = widget.isRunning || streaming;
    final hasText = messageHasText(message);
    final showEndActions =
        !widget.isRunning &&
        !streaming &&
        (hasText || widget.canRegenerate || hasToolProcess);

    final choreography = compileTurnChoreography(
      message: message,
      isRunning: activeTurn,
      isError: isError,
      isStopped: isStopped,
      showEndActions: showEndActions,
      records: records,
      streamingCalls: streamingCalls,
      runCreatedAt: timing?.createdAt,
      runFinishedAt: timing?.finishedAt,
    );

    final copyableText = (choreography.finalAnswer?.trim().isNotEmpty ?? false)
        ? choreography.finalAnswer!
        : (hasText ? message.text : '');

    // 纯问答路径（零工具调用）：保留原有分段顺序（含多段思考/正文交错）+ 原型三行思考预览窗与极简轨距。
    if (!choreography.hasProcess) {
      return _buildPureAnswerBody(
        context,
        qy: qy,
        choreography: choreography,
        activeTurn: activeTurn,
        streaming: streaming,
        isError: isError,
        isStopped: isStopped,
        showEndActions: showEndActions,
        timing: timing,
        copyableText: copyableText,
        hasProviderScope: hasProviderScope,
      );
    }

    final showCollapseButton =
        _processExpanded && !activeTurn && choreography.hasFoldedSections;
    final hasUnfoldedSections = choreography.sections.any(
      (s) => !s.folded || _processExpanded,
    );
    final hasBelowOutcome =
        hasUnfoldedSections ||
        showCollapseButton ||
        choreography.hasFinalAnswer ||
        isError ||
        showEndActions;
    final hasBelowCollapse =
        choreography.hasFinalAnswer || isError || showEndActions;
    final hasBelowFinalAnswer = isError || showEndActions;

    return SizeChangedLayoutNotifier(
      child: Semantics(
        customSemanticsActions: copyableText.trim().isEmpty
            ? null
            : {
                CustomSemanticsAction(label: '复制消息'): () =>
                    copyContentText(context, copyableText),
              },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            0,
            AppSpacing.s,
            AppSpacing.page,
            AppSpacing.s,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TurnHeaderRow(
                label: message.modelLabel ?? '相月',
                activeTurn: activeTurn,
                isError: isError,
                isStopped: isStopped,
                stepCount: choreography.totalStepCount,
                startedAt: timing?.createdAt ?? message.createdAt,
                totalDuration: choreography.totalDuration,
                bottomLine: choreography.headerBottomLine,
                animateEntrance: activeTurn,
              ),
              if (choreography.hasStitchRow)
                TurnStitchRow(
                  choreography: choreography,
                  running: activeTurn,
                  stopped: isStopped,
                  failed: isError,
                  expanded: _processExpanded,
                  onToggle: _toggleProcessExpanded,
                  animateEntrance: activeTurn,
                ),
              if (choreography.hasOutcomeBar)
                TurnOutcomeBar(
                  choreography: choreography,
                  running: activeTurn,
                  records: records,
                  animateEntrance: activeTurn,
                  hasBelow: hasBelowOutcome,
                ),
              for (final section in choreography.sections)
                QiaoyueCollapsible.section(
                  key: ValueKey('sec-wrap-${section.stableId}'),
                  expanded: !section.folded || _processExpanded,
                  maintainState: !section.folded,
                  builder: (context) => _buildSectionContent(
                    context,
                    section: section,
                    activeTurn: activeTurn,
                    hasProviderScope: hasProviderScope,
                  ),
                ),
              if (showCollapseButton)
                CollapseProcessRow(
                  onCollapse: _collapseProcess,
                  hasBelow: hasBelowCollapse,
                ),
              if (choreography.hasFinalAnswer)
                QiaoyueThreadRow(
                  key: const ValueKey('turn-final-answer-row'),
                  topLine: QiaoyueLineTone.thread,
                  bottomLine:
                      (hasBelowFinalAnswer ||
                          (activeTurn && choreography.finalAnswerStreaming))
                      ? (isError
                            ? QiaoyueLineTone.dashed
                            : activeTurn && choreography.finalAnswerStreaming
                            ? QiaoyueLineTone.accent
                            : QiaoyueLineTone.thread)
                      : QiaoyueLineTone.none,
                  knot: QiaoyueKnotKind.none,
                  animateEntrance: activeTurn,
                  child: ChatSelectionArea(
                    child: KeyedSubtree(
                      key: const ValueKey('message-body'),
                      child: Padding(
                        padding: const EdgeInsets.only(top: 6, bottom: 4),
                        child: ChatMarkdown(
                          key: const ValueKey('message-markdown'),
                          text: choreography.finalAnswer!,
                          textColor: qy.ink,
                          streaming: choreography.finalAnswerStreaming,
                        ),
                      ),
                    ),
                  ),
                ),
              if (activeTurn && choreography.finalAnswerStreaming)
                QiaoyueThreadRow(
                  key: const ValueKey('turn-streaming-tail-row'),
                  topLine: QiaoyueLineTone.accent,
                  bottomLine: QiaoyueLineTone.none,
                  knot: QiaoyueKnotKind.none,
                  animateEntrance: true,
                  child: Align(
                    key: const ValueKey('generation-cursor'),
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: _GenerationCursor(color: qy.accent),
                    ),
                  ),
                ),
              if (isError)
                QiaoyueThreadRow(
                  key: const ValueKey('turn-error-row'),
                  topLine: QiaoyueLineTone.dashed,
                  bottomLine: showEndActions
                      ? QiaoyueLineTone.dashed
                      : QiaoyueLineTone.none,
                  knot: QiaoyueKnotKind.retryDashed,
                  knotY: 23,
                  child: _IncompleteReplyCard(
                    onRetry: widget.canRegenerate ? widget.onRegenerate : null,
                  ),
                ),
              if (showEndActions)
                QiaoyueThreadRow(
                  key: const ValueKey('turn-end-actions-row'),
                  topLine: QiaoyueLineTone.thread,
                  bottomLine: QiaoyueLineTone.none,
                  knot: QiaoyueKnotKind.endDone,
                  knotY: 20,
                  contentStart: AppSpacing.turnEndStart,
                  animateEntrance: false,
                  child: _AssistantActionBar(
                    message: message,
                    copyText: copyableText,
                    canRegenerate: widget.canRegenerate,
                    onRegenerate: widget.onRegenerate,
                    canViewUsage: hasProviderScope && message.runId != null,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSectionContent(
    BuildContext context, {
    required ChoreographySection section,
    required bool activeTurn,
    required bool hasProviderScope,
  }) {
    final animateRows = activeTurn && !section.folded;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (section.hasHeader)
          ChoreographySectionHeader(
            key: ValueKey('hdr-${section.stableId}'),
            section: section,
            animateEntrance: animateRows,
          ),
        for (final row in section.rows)
          switch (row) {
            ClusterChoreographyRow() => InspectClusterRow(
              key: ValueKey(row.stableId),
              row: row,
              attachments: widget.attachments,
              animateEntrance: animateRows,
            ),
            InlineThinkingChoreographyRow() => QiaoyueThreadRow(
              key: ValueKey(row.stableId),
              topLine: row.topLine,
              bottomLine: row.bottomLine,
              knot: row.streaming
                  ? QiaoyueKnotKind.thinkingLive
                  : QiaoyueKnotKind.thinkingDone,
              knotY: 14,
              animateEntrance: animateRows,
              child: ThinkingPanel(
                key: ValueKey('panel-${row.stableId}'),
                grouped: true,
                compact: true,
                reasoning: row.reasoning,
                streaming: row.streaming,
                startedAt: row.startedAt,
                duration: row.duration,
              ),
            ),
            ToolChoreographyRow() =>
              (!hasProviderScope && row.record != null)
                  ? _buildStandaloneToolRow(
                      row: row,
                      record: row.record!,
                      activeTurn: animateRows,
                    )
                  : ToolCallCard(
                      key: ValueKey(row.stableId),
                      grouped: true,
                      showThreadRail: true,
                      topLine: row.topLine,
                      bottomLine: row.bottomLine,
                      activeTurn: animateRows,
                      conversationId: widget.message.conversationId,
                      toolCallId: row.toolCallId,
                      attachments: widget.attachments,
                      initialRecord: row.record,
                      initialStreaming: row.streaming,
                      compactWhileRunning: row.compactWhileRunning,
                    ),
            IncompleteToolChoreographyRow() => IncompleteToolCallRow(
              key: ValueKey(row.stableId),
              part: row.part,
              topLine: row.topLine,
              bottomLine: row.bottomLine,
              activeTurn: animateRows,
            ),
          },
      ],
    );
  }

  Widget _buildStandaloneToolRow({
    required ToolChoreographyRow row,
    required ToolCallRecord record,
    required bool activeTurn,
  }) {
    final isElevated =
        ToolCard.isElevatedStatus(record.status) &&
        !(row.compactWhileRunning &&
            record.status != ToolCallStatus.awaitingConfirmation);
    final knot = switch (record.status) {
      ToolCallStatus.awaitingConfirmation => QiaoyueKnotKind.toolConfirming,
      ToolCallStatus.executing ||
      ToolCallStatus.prepared => QiaoyueKnotKind.toolRunning,
      ToolCallStatus.failed => QiaoyueKnotKind.toolFailed,
      ToolCallStatus.rejected ||
      ToolCallStatus.cancelled => QiaoyueKnotKind.toolMuted,
      ToolCallStatus.succeeded => QiaoyueKnotKind.toolDone,
    };
    return QiaoyueThreadRow(
      key: ValueKey(row.stableId),
      topLine: row.topLine,
      bottomLine: row.bottomLine,
      knot: knot,
      knotY: isElevated ? 23 : 18,
      animateEntrance: activeTurn,
      child: ToolCard(
        record: record,
        grouped: true,
        compactWhileRunning: row.compactWhileRunning,
      ),
    );
  }

  Widget _buildPureAnswerBody(
    BuildContext context, {
    required QiaoyueColors qy,
    required TurnChoreography choreography,
    required bool activeTurn,
    required bool streaming,
    required bool isError,
    required bool isStopped,
    required bool showEndActions,
    required TurnRunTiming? timing,
    required String copyableText,
    required bool hasProviderScope,
  }) {
    final message = widget.message;
    final segments = splitMessageContentSegments(message);
    final blocks = groupMessageRenderBlocks(
      message: message,
      segments: segments,
      streaming: streaming,
    );
    final showStreamingTail = streaming;
    final hasBodyOrTail =
        blocks.isNotEmpty || isError || showStreamingTail || showEndActions;
    final headerBottomLine = !hasBodyOrTail
        ? QiaoyueLineTone.none
        : isError && blocks.isEmpty
        ? QiaoyueLineTone.dashed
        : choreography.headerBottomLine;

    return SizeChangedLayoutNotifier(
      child: Semantics(
        customSemanticsActions: copyableText.trim().isEmpty
            ? null
            : {
                CustomSemanticsAction(label: '复制消息'): () =>
                    copyContentText(context, copyableText),
              },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            0,
            AppSpacing.s,
            AppSpacing.page,
            AppSpacing.s,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TurnHeaderRow(
                label: message.modelLabel ?? '相月',
                activeTurn: activeTurn,
                isError: isError,
                isStopped: isStopped,
                stepCount: segments.whereType<MessageThinkingSegment>().length,
                startedAt: timing?.createdAt ?? message.createdAt,
                totalDuration: choreography.totalDuration,
                bottomLine: headerBottomLine,
                animateEntrance: activeTurn,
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
                            key: ValueKey('pure-text-row-$i'),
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
                            attachments: widget.attachments,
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
                  key: const ValueKey('pure-error-row'),
                  topLine: QiaoyueLineTone.dashed,
                  bottomLine: showEndActions
                      ? QiaoyueLineTone.dashed
                      : QiaoyueLineTone.none,
                  knot: QiaoyueKnotKind.retryDashed,
                  knotY: 23,
                  child: _IncompleteReplyCard(
                    onRetry: widget.canRegenerate ? widget.onRegenerate : null,
                  ),
                ),
              if (showStreamingTail)
                QiaoyueThreadRow(
                  key: const ValueKey('pure-streaming-tail-row'),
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
                  key: const ValueKey('pure-end-actions-row'),
                  topLine: QiaoyueLineTone.thread,
                  bottomLine: QiaoyueLineTone.none,
                  knot: QiaoyueKnotKind.endDone,
                  knotY: 20,
                  contentStart: AppSpacing.turnEndStart,
                  child: _AssistantActionBar(
                    message: message,
                    copyText: copyableText,
                    canRegenerate: widget.canRegenerate,
                    onRegenerate: widget.onRegenerate,
                    canViewUsage: hasProviderScope && message.runId != null,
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
      padding: const EdgeInsets.fromLTRB(0, AppSpacing.s, AppSpacing.page, 0),
      child: TurnHeaderRow(
        label: message.modelLabel ?? '相月',
        activeTurn: false,
        isError: false,
        isStopped: message.status == MessageStatus.cancelled,
        stepCount: 0,
        startedAt: message.createdAt,
        totalDuration: message.thinkingDurationMs == null
            ? null
            : Duration(milliseconds: message.thinkingDurationMs!),
        bottomLine: QiaoyueLineTone.thread,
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
      padding: const EdgeInsets.only(right: AppSpacing.page),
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
        padding: const EdgeInsets.only(right: AppSpacing.page),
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
      padding: const EdgeInsets.fromLTRB(0, 0, AppSpacing.page, AppSpacing.s),
      child: QiaoyueThreadRow(
        topLine: QiaoyueLineTone.thread,
        bottomLine: QiaoyueLineTone.none,
        knot: QiaoyueKnotKind.endDone,
        knotY: 20,
        contentStart: AppSpacing.turnEndStart,
        child: _AssistantActionBar(
          message: message,
          copyText: messageHasText(message) ? message.text : '',
          canRegenerate: canRegenerate,
          onRegenerate: onRegenerate,
          canViewUsage: message.runId != null,
        ),
      ),
    );
  }
}

class _AssistantActionBar extends StatelessWidget {
  const _AssistantActionBar({
    required this.message,
    required this.copyText,
    required this.canRegenerate,
    required this.onRegenerate,
    required this.canViewUsage,
  });

  final ChatMessage message;
  final String copyText;
  final bool canRegenerate;
  final Future<void> Function()? onRegenerate;
  final bool canViewUsage;

  Future<void> _openMore(BuildContext context) async {
    final action = await showMessageActionsSheet(
      context,
      canCopy: copyText.trim().isNotEmpty,
      canRegenerate: canRegenerate,
      canViewUsage: canViewUsage,
    );
    if (!context.mounted || action == null) return;
    switch (action) {
      case MessageAction.copy:
        await copyContentText(context, copyText);
      case MessageAction.regenerate:
        await onRegenerate?.call();
      case MessageAction.usage:
        if (message.runId case final String runId) {
          await showUsageSheet(
            context,
            conversationId: message.conversationId,
            runId: runId,
          );
        }
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final hasCopy = copyText.trim().isNotEmpty;
    if (!hasCopy && !canRegenerate && !canViewUsage) {
      return const SizedBox.shrink();
    }
    return ContentToolbox(
      text: hasCopy ? copyText : null,
      onRegenerate: canRegenerate ? onRegenerate : null,
      extraAction: IconButton(
        key: const ValueKey('more-message-actions'),
        tooltip: '更多',
        style: IconButton.styleFrom(
          minimumSize: const Size.square(40),
          maximumSize: const Size.square(40),
          padding: EdgeInsets.zero,
          foregroundColor: qy.ink2,
          shape: const RoundedRectangleBorder(borderRadius: AppRadius.innerAll),
        ),
        onPressed: () => _openMore(context),
        icon: const Icon(LucideIcons.ellipsis, size: 17),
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
