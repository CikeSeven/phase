import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_breathing_dots.dart';
import '../../core/widgets/content_expansion_notification.dart';
import '../../data/models/attachment.dart';
import '../../data/models/chat_message.dart';
import '../../data/models/message_part.dart';
import '../../data/models/provider_gateway.dart';
import '../../data/models/tool_call_record.dart';
import '../../data/repositories/tool_call_repository.dart';
import '../content/content_toolbox.dart';
import '../tools/ask_question_tool.dart';
import '../tools/tool_card.dart';
import '../web_search/native_web_search_card.dart';
import 'activity_card_group.dart';
import 'branch_switcher.dart';
import 'chat_controller.dart';
import 'chat_markdown.dart';
import 'chat_retry_message.dart';
import 'chat_retry_message_bubble.dart';
import 'chat_selection_area.dart';
import 'choreography_primitives.dart';
import 'failed_reply_card.dart';
import 'qiaoyue_thread_rail.dart';
import 'rendering/block_ir.dart';
import 'streaming_tool_call.dart';
import 'streaming_tool_card.dart';
import 'system_message_bubble.dart';
import 'thinking_panel.dart';
import 'tool_artifact_viewer.dart';
import 'tool_call_card.dart';
import 'turn_bead_flight.dart';
import 'turn_choreography.dart';
import 'turn_choreography_providers.dart';
import '../generative_ui/widgets/generative_ui_chat_scope.dart';
import '../writing_block/writing_block_chat_scope.dart';
import 'turn_choreography_scope.dart';
import 'turn_section_widgets.dart';
import 'turn_stage_state.dart';
import 'turn_stitch_row.dart';
import 'user_message_bubble.dart';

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

/// 复制整条消息正文到剪贴板（失败时弹出统一错误提示）。
Future<void> copyMessageText(BuildContext context, ChatMessage message) =>
    copyContentText(context, message.text);

/// 从会话附件索引中按消息 Part 顺序还原该条消息引用的附件。
List<Attachment> resolveMessageAttachments(
  ChatMessage message,
  Map<String, Attachment> attachments,
) {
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

class MessageNativeSearchSegment extends MessageContentSegment {
  const MessageNativeSearchSegment(this.part, this.snapshot);

  final ProviderPart part;
  final NativeWebSearchSnapshot snapshot;
}

class MessageGeneratedUiSegment extends MessageContentSegment {
  const MessageGeneratedUiSegment(this.part);

  final GeneratedUiPart part;
}

class MessageWritingBlockSegment extends MessageContentSegment {
  const MessageWritingBlockSegment(this.part);

  final WritingBlockPart part;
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

class MessageNativeSearchItemSpec extends MessageActivityItemSpec {
  const MessageNativeSearchItemSpec({
    required this.key,
    required this.part,
    required this.snapshot,
    required this.retrievedAt,
  });

  final Key key;
  final ProviderPart part;
  final NativeWebSearchSnapshot snapshot;
  final DateTime retrievedAt;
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
      case ProviderPart():
        final snapshot = NativeWebSearchSnapshot.tryParse(part.data);
        if (snapshot != null) {
          flush();
          segments.add(MessageNativeSearchSegment(part, snapshot));
        }
      case GeneratedUiPart():
        flush();
        segments.add(MessageGeneratedUiSegment(part));
      case WritingBlockPart():
        flush();
        segments.add(MessageWritingBlockSegment(part));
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
  var nativeSearchOrdinal = 0;
  final seenNativeSearchKeys = <String, int>{};

  void flushGroup() {
    if (items.isEmpty) return;
    final firstKey = switch (items.first) {
      MessageThinkingItemSpec(:final key) => key,
      MessageToolItemSpec(:final key) => key,
      MessageIncompleteToolItemSpec(:final key) => key,
      MessageNativeSearchItemSpec(:final key) => key,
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
      case MessageGeneratedUiSegment():
        flushGroup();
        blocks.add(segment);
      case MessageWritingBlockSegment():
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
      case MessageNativeSearchSegment(:final part, :final snapshot):
        final rawKey = part.partId ?? '${nativeSearchOrdinal++}';
        final seenCount = (seenNativeSearchKeys[rawKey] ?? 0) + 1;
        seenNativeSearchKeys[rawKey] = seenCount;
        final uniqueKey = seenCount == 1 ? rawKey : '$rawKey#$seenCount';
        final id = 'native-search-${message.id}-$uniqueKey';
        toolCallIds.add(id);
        items.add(
          MessageNativeSearchItemSpec(
            key: ValueKey(id),
            part: part,
            snapshot: snapshot,
            retrievedAt: message.createdAt,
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
      case MessageNativeSearchItemSpec():
        final isSearching = activeTurn && item.snapshot.isSearching;
        cards.add(
          QiaoyueThreadRow(
            topLine: isSearching
                ? QiaoyueLineTone.accent
                : QiaoyueLineTone.thread,
            bottomLine: bottomLine,
            knot: isSearching
                ? QiaoyueKnotKind.toolRunning
                : item.snapshot.isFailed
                ? QiaoyueKnotKind.toolFailed
                : QiaoyueKnotKind.toolDone,
            knotY: NativeWebSearchCard.knotYFor(
              isSearching: isSearching,
              hasBodyContent: NativeWebSearchCard.hasBodyContentFor(
                item.snapshot,
                isSearching: isSearching,
              ),
              displayMode: ToolCardDisplayMode.standalone,
            ),
            animateEntrance: activeTurn,
            child: NativeWebSearchCard(
              key: item.key,
              snapshot: item.snapshot,
              retrievedAt: item.retrievedAt,
              isActive: isSearching,
            ),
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
/// - 助手消息：无气泡直落画布，左侧 26dp 丝线轨道贯通「抬头 → 针脚汇总 →
///   可折展阶段段落（旁白 / 思考三行窗 / 查阅聚合 / 工具卡）→ 最终回答 → 结尾操作栏」。
class MessageBubble extends StatelessWidget {
  const MessageBubble({
    required this.message,
    this.attachments = const {},
    this.onRegenerate,
    this.onRetryFailure,
    this.onRetryNow,
    this.hasPrecedingAssistant = true,
    this.animateFailureEntrance = false,
    this.isRunning = false,
    this.awaitingBackgroundTasks = false,
    this.showFailure = true,
    this.animateUserEntrance = false,
    this.userActionsExpanded,
    this.isEditing = false,
    this.onToggleUserActions,
    this.onDismissUserActions,
    this.onEditUserMessage,
    this.branchInfo,
    this.onSwitchBranch,
    this.onFork,
    this.disableBranchSwitch = false,
    this.highlighted = false,
    this.windowSize = kDefaultChoreographyWindowSize,
    this.trackProcessAnchor = false,
    this.toolRecordsOverride,
    this.streamingToolsOverride,
    this.runTimingOverride,
    super.key,
  });

  final ChatMessage message;
  final Map<String, Attachment> attachments;
  final Future<void> Function()? onRegenerate;

  /// 重试失败的模型请求（保留已完成工具步骤；若未传则失败助手卡回退到 [onRegenerate]）。
  final Future<void> Function()? onRetryFailure;

  /// 自动重试退避期间跳过剩余等待、立即发起下一次请求。
  final VoidCallback? onRetryNow;

  /// 紧邻前一条可见消息是否属于助手回复，决定失败/重试卡上方是否绘制连接虚线。
  final bool hasPrecedingAssistant;

  /// 新出现的失败重试卡是否播放回弹入场动效。
  final bool animateFailureEntrance;
  final bool isRunning;

  /// 该条助手消息是否挂起了将自动续答的后台任务（此时大轮尚未完全结束）。
  final bool awaitingBackgroundTasks;
  final bool showFailure;

  /// 新发送的用户消息启用 420ms 标准弹簧上移淡入（`.um` `msgIn`）。
  final bool animateUserEntrance;

  /// 用户消息左侧编辑/复制按钮的受控展开态；未传时由气泡独立开关。
  final bool? userActionsExpanded;

  /// 该条用户消息正处于输入框的编辑重发目标态。
  final bool isEditing;

  final VoidCallback? onToggleUserActions;
  final VoidCallback? onDismissUserActions;
  final VoidCallback? onEditUserMessage;

  /// 当前可见消息在会话树中的同级分支与 Fork 元信息。
  final MessageBranchInfo? branchInfo;
  final void Function(MessageBranchInfo info, String targetRootId)?
  onSwitchBranch;
  final Future<void> Function(String tailMessageId)? onFork;
  final bool disableBranchSwitch;

  /// 全文搜索跳转定位命中的短暂高亮态。
  final bool highlighted;

  /// 滚动窗口容量（规范允许 3–6，默认 5：最新 4 条展开预览，最旧 1 条先收起为单行）。
  final int windowSize;

  /// 是否作为当前会话末条助手回合向阅读区上报过程区高度变化（用于非贴底阅读零跳动锚定）。
  final bool trackProcessAnchor;

  /// 可选注入（测试或预加载路径），绕过 Riverpod 订阅直接编译编排模型。
  final Map<String, ToolCallRecord>? toolRecordsOverride;
  final Map<String, StreamingToolCall>? streamingToolsOverride;
  final TurnRunTiming? runTimingOverride;

  bool get canRegenerate =>
      onRegenerate != null &&
      !isRunning &&
      !awaitingBackgroundTasks &&
      message.role == ChatRole.assistant &&
      message.status != MessageStatus.streaming;

  bool get _isUser => message.role == ChatRole.user;

  @override
  Widget build(BuildContext context) {
    if (message case final ChatRetryMessage retryMessage) {
      return ChatRetryMessageBubble(
        message: retryMessage,
        onRetryNow: onRetryNow,
        hasPrecedingAssistant: hasPrecedingAssistant,
      );
    }
    if (message.role == ChatRole.system) {
      return SystemMessageBubble(
        message: message,
        onRetry: onRetryFailure,
        showSwitchModel: onRetryFailure != null,
        hasPrecedingAssistant: hasPrecedingAssistant,
        animateEntrance: animateFailureEntrance,
      );
    }
    if (_isUser) {
      final info = branchInfo;
      return UserMessageBubble(
        message: message,
        attachments: resolveMessageAttachments(message, attachments),
        isError: showFailure && message.status == MessageStatus.failed,
        animateEntrance: animateUserEntrance || isRunning,
        actionsExpanded: userActionsExpanded,
        isEditing: isEditing,
        onToggleActions: onToggleUserActions,
        onDismissActions: onDismissUserActions,
        onEdit: onEditUserMessage,
        branchInfo: info,
        onSwitchBranch: info != null && onSwitchBranch != null
            ? (targetRootId) => onSwitchBranch!(info, targetRootId)
            : null,
        disableBranchSwitch: disableBranchSwitch,
        highlighted: highlighted,
      );
    }

    return _AssistantTurnOrchestrator(
      message: message,
      attachments: attachments,
      isRunning: isRunning,
      awaitingBackgroundTasks: awaitingBackgroundTasks,
      showFailure: showFailure,
      canRegenerate: canRegenerate,
      onRegenerate: onRegenerate,
      onRetryFailure: onRetryFailure,
      branchInfo: branchInfo,
      onSwitchBranch: onSwitchBranch,
      onFork: onFork,
      disableBranchSwitch: disableBranchSwitch,
      highlighted: highlighted,
      windowSize: windowSize,
      trackProcessAnchor: trackProcessAnchor,
      toolRecordsOverride: toolRecordsOverride,
      streamingToolsOverride: streamingToolsOverride,
      runTimingOverride: runTimingOverride,
    );
  }
}

class _AssistantTurnOrchestrator extends StatefulWidget {
  const _AssistantTurnOrchestrator({
    required this.message,
    required this.attachments,
    required this.isRunning,
    required this.awaitingBackgroundTasks,
    required this.showFailure,
    required this.canRegenerate,
    required this.onRegenerate,
    required this.onRetryFailure,
    required this.branchInfo,
    required this.onSwitchBranch,
    required this.onFork,
    required this.disableBranchSwitch,
    required this.highlighted,
    required this.windowSize,
    required this.trackProcessAnchor,
    this.toolRecordsOverride,
    this.streamingToolsOverride,
    this.runTimingOverride,
  });

  final ChatMessage message;
  final Map<String, Attachment> attachments;
  final bool isRunning;
  final bool awaitingBackgroundTasks;
  final bool showFailure;
  final bool canRegenerate;
  final Future<void> Function()? onRegenerate;
  final Future<void> Function()? onRetryFailure;
  final MessageBranchInfo? branchInfo;
  final void Function(MessageBranchInfo info, String targetRootId)?
  onSwitchBranch;
  final Future<void> Function(String tailMessageId)? onFork;
  final bool disableBranchSwitch;
  final bool highlighted;
  final int windowSize;
  final bool trackProcessAnchor;
  final Map<String, ToolCallRecord>? toolRecordsOverride;
  final Map<String, StreamingToolCall>? streamingToolsOverride;
  final TurnRunTiming? runTimingOverride;

  @override
  State<_AssistantTurnOrchestrator> createState() =>
      _AssistantTurnOrchestratorState();
}

class _AssistantTurnOrchestratorState extends State<_AssistantTurnOrchestrator>
    with AutomaticKeepAliveClientMixin {
  final GlobalKey _turnHeaderKey = GlobalKey(debugLabel: 'turn-header');
  final GlobalKey _stitchRowKey = GlobalKey(debugLabel: 'turn-stitch-row');
  final GlobalKey _finalAnswerAnchorKey = GlobalKey(
    debugLabel: 'turn-final-answer-anchor',
  );
  final GlobalKey _stitchStripKey = GlobalKey(debugLabel: 'turn-stitch-strip');
  final GlobalKey _stitchCursorKey = GlobalKey(
    debugLabel: 'turn-stitch-cursor',
  );
  final ValueNotifier<int> _cursorNudge = ValueNotifier<int>(0);

  final Set<int> _pinnedSteps = <int>{};
  final Set<String> _animatingFoldIds = <String>{};
  final Set<String> _collapsedAtFoldIds = <String>{};
  Set<String> _prevWindowCollapsedIds = const <String>{};
  // 记录上一帧真实挂载在滚动窗口/退场队列中的 QiaoyueCollapsible.rollingRow 键；
  // 只有上一帧已挂载的条目才能触发退场收起，后台期间批量新增的步骤直接归入历史面板，避免无动画可完而永久滞留。
  Set<String> _prevMountedRollingKeys = const <String>{};
  final Map<String, int> _stitchLandDelaysMs = <String, int>{};
  final Map<String, GlobalKey> _stepKeys = <String, GlobalKey>{};
  final Map<String, GlobalKey> _stitchKeys = <String, GlobalKey>{};
  final Set<String> _topLandedStitchIds = <String>{};
  final Map<String, TurnStageLocalState> _stageStates =
      <String, TurnStageLocalState>{};
  final Set<String> _expandedStageIds = <String>{};
  final List<TurnEvictingItem> _evictingItems = <TurnEvictingItem>[];
  List<TurnStage> _prevStages = const <TurnStage>[];
  bool _wasStagedMode = false;
  bool _wasTopStageSettled = false;

  ChatTranscriptChoreographyScope? _scope;
  final _heightMeasure = _TurnHeightMeasureBox();
  bool _processExpanded = false;
  bool _collapsingManualProcess = false;
  bool _hasMountedHistoryPanel = false;
  bool _pureManualExpansion = false;
  bool _initializedFoldState = false;
  bool _hasSeenActiveTurn = false;
  bool _wasTurnOngoing = false;
  int _prevFoldCount = 0;
  bool _cursorFadingOut = false;
  int _cursorFadeDelayMs = 0;
  int _lastBatchMaxLandMs = 0;

  // 编译视图模型缓存：避免动画完成裁剪或无关重建时重复编译整轮步骤。
  TurnChoreography? _cachedChoreography;
  ChatMessage? _cacheMsg;
  bool _cacheActive = false;
  bool _cacheAwaitingBg = false;
  bool _cacheError = false;
  bool _cacheStopped = false;
  bool _cacheEndActions = false;
  int _cacheWindowSize = kDefaultChoreographyWindowSize;
  int _cachePinIndex = -1;
  bool _cacheProcessExpanded = false;
  Map<String, ToolCallRecord>? _cacheRecords;
  Map<String, StreamingToolCall>? _cacheStreaming;
  DateTime? _cacheRunCreated;
  DateTime? _cacheRunFinished;
  Map<String, ToolCallRecord> _lastKnownRecords = const {};

  @override
  bool get wantKeepAlive =>
      _processExpanded ||
      _collapsingManualProcess ||
      _expandedStageIds.isNotEmpty ||
      _pinnedSteps.isNotEmpty ||
      _animatingFoldIds.isNotEmpty ||
      _evictingItems.isNotEmpty ||
      _cursorFadingOut ||
      _stageStates.values.any((s) => s.cursorFadingOut);

  int get _earliestPinIndex =>
      _pinnedSteps.isEmpty ? -1 : _pinnedSteps.reduce(math.min);

  void _disposeStageStates() {
    for (final st in _stageStates.values) {
      st.dispose();
    }
    _stageStates.clear();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextScope = ChatTranscriptChoreographyScope.maybeOf(context);
    if (!identical(_scope, nextScope)) {
      _scope?.releasePinsEpoch.removeListener(_onReleasePinsSignal);
      _scope = nextScope;
      _scope?.releasePinsEpoch.addListener(_onReleasePinsSignal);
    }
  }

  @override
  void didUpdateWidget(covariant _AssistantTurnOrchestrator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.message.id != widget.message.id) {
      _scope?.beadController.clearForTurn(oldWidget.message.id);
      _scope?.onPinCleared(oldWidget.message.id, resumeFollow: false);
      _resetLocalState();
    }
  }

  void _resetLocalState() {
    _processExpanded = false;
    _collapsingManualProcess = false;
    _hasMountedHistoryPanel = false;
    _pureManualExpansion = false;
    _heightMeasure.reset();
    _pinnedSteps.clear();
    _animatingFoldIds.clear();
    _collapsedAtFoldIds.clear();
    _prevWindowCollapsedIds = const <String>{};
    _prevMountedRollingKeys = const <String>{};
    _stitchLandDelaysMs.clear();
    _stepKeys.clear();
    _stitchKeys.clear();
    _topLandedStitchIds.clear();
    _disposeStageStates();
    _expandedStageIds.clear();
    _evictingItems.clear();
    _prevStages = const <TurnStage>[];
    _wasStagedMode = false;
    _wasTopStageSettled = false;
    _initializedFoldState = false;
    _hasSeenActiveTurn = false;
    _wasTurnOngoing = false;
    _prevFoldCount = 0;
    _cursorFadingOut = false;
    _cursorFadeDelayMs = 0;
    _lastBatchMaxLandMs = 0;
    _cachedChoreography = null;
    _lastKnownRecords = const {};
    updateKeepAlive();
  }

  /// 在 `idsKey` 增长导致 `turnToolCallsProvider` 短暂处于 loading 时复用已知记录，
  /// 避免整轮工具卡闪烁为空并在内容相同时保持 Map 引用稳定以命中编译缓存。
  Map<String, ToolCallRecord> _stabilizeRecords(
    Map<String, ToolCallRecord>? watched,
    Map<String, ToolCallRecord> cached,
  ) {
    final incoming = watched ?? cached;
    if (watched == null && _lastKnownRecords.isNotEmpty) {
      if (cached.isEmpty) return _lastKnownRecords;
      var same = true;
      for (final entry in cached.entries) {
        if (!identical(_lastKnownRecords[entry.key], entry.value)) {
          same = false;
          break;
        }
      }
      if (same) return _lastKnownRecords;
      _lastKnownRecords = {..._lastKnownRecords, ...cached};
      return _lastKnownRecords;
    }
    if (incoming.length == _lastKnownRecords.length) {
      var identicalEntries = true;
      for (final entry in incoming.entries) {
        if (!identical(_lastKnownRecords[entry.key], entry.value)) {
          identicalEntries = false;
          break;
        }
      }
      if (identicalEntries) return _lastKnownRecords;
    }
    _lastKnownRecords = incoming;
    return _lastKnownRecords;
  }

  @override
  void dispose() {
    _scope?.releasePinsEpoch.removeListener(_onReleasePinsSignal);
    _scope?.beadController.clearForTurn(widget.message.id);
    if (_pinnedSteps.isNotEmpty) {
      final scope = _scope;
      final turnId = widget.message.id;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        scope?.onPinCleared(turnId, resumeFollow: false);
      });
    }
    _disposeStageStates();
    _cursorNudge.dispose();
    super.dispose();
  }

  void _onReleasePinsSignal() {
    if (!mounted || _pinnedSteps.isEmpty) return;
    setState(() {
      _pinnedSteps.clear();
      _cachedChoreography = null;
    });
    updateKeepAlive();
    _scope?.onPinCleared(widget.message.id, resumeFollow: true);
  }

  GlobalKey _keyForStep(String stableId) =>
      _stepKeys.putIfAbsent(stableId, () => GlobalKey(debugLabel: stableId));

  GlobalKey _keyForStitch(String stitchId) =>
      _stitchKeys.putIfAbsent(stitchId, () => GlobalKey(debugLabel: stitchId));

  TurnStageLocalState _stateForStage(String stageId) =>
      _stageStates.putIfAbsent(stageId, () => TurnStageLocalState(stageId));

  void _finishFoldAnimation(String stableId) {
    if (!mounted) return;
    if (!_animatingFoldIds.remove(stableId)) return;
    _collapsedAtFoldIds.remove(stableId);
    _stepKeys.remove(stableId);
    setState(() {});
    updateKeepAlive();
  }

  void _finishEvictingItem(String evictKey) {
    if (!mounted) return;
    final before = _evictingItems.length;
    _evictingItems.removeWhere((item) => item.evictKey == evictKey);
    if (_evictingItems.length == before) return;
    if (evictKey.startsWith('step-wrap-')) {
      final stepId = evictKey.substring('step-wrap-'.length);
      _animatingFoldIds.remove(stepId);
      _collapsedAtFoldIds.remove(stepId);
      _stepKeys.remove(stepId);
    }
    setState(() {});
    updateKeepAlive();
  }

  void _onStitchSettled(String stitchId) {
    if (!mounted) return;
    final removed = _stitchLandDelaysMs.remove(stitchId) != null;
    _stitchKeys.remove(stitchId);
    if (removed) {
      setState(() {});
    }
  }

  void _onStageStitchSettled(String stageId, String stitchId) {
    if (!mounted) return;
    final st = _stageStates[stageId];
    if (st == null) return;
    final removed = st.stitchLandDelaysMs.remove(stitchId) != null;
    st.stitchKeys.remove(stitchId);
    if (removed) {
      setState(() {});
    }
  }

  void _onCursorFadeComplete() {
    if (!mounted || !_cursorFadingOut) return;
    setState(() {
      _cursorFadingOut = false;
      _stitchLandDelaysMs.clear();
      _stitchKeys.clear();
    });
    updateKeepAlive();
  }

  void _onStageCursorFadeComplete(String stageId) {
    if (!mounted) return;
    final st = _stageStates[stageId];
    if (st == null || !st.cursorFadingOut) return;
    setState(() {
      st.cursorFadingOut = false;
      st.stitchLandDelaysMs.clear();
      st.stitchKeys.clear();
    });
    updateKeepAlive();
  }

  void _toggleStageExpanded(String stageId, {GlobalKey? anchorKey}) {
    ContentExpansionNotification(
      anchor: (anchorKey ?? _stitchRowKey).currentContext,
    ).dispatch(context);
    setState(() {
      if (!_expandedStageIds.remove(stageId)) {
        _expandedStageIds.add(stageId);
        // 展开某段历史过程时立刻结算该段仍在退场收起中的已折叠步骤，避免缺行或乱序。
        final stage = _prevStages
            .where((s) => s.stableId == stageId)
            .firstOrNull;
        if (stage != null) {
          for (final step in stage.steps) {
            if (step.folded && _animatingFoldIds.remove(step.stableId)) {
              _collapsedAtFoldIds.remove(step.stableId);
              _stepKeys.remove(step.stableId);
            }
          }
        }
      }
      _cachedChoreography = null;
    });
    updateKeepAlive();
  }

  void _toggleProcessExpanded() {
    // 展开/收起针脚历史过程前通知阅读区暂停自动跟底并锚定针脚行位置，避免列表自行滚到底部。
    ContentExpansionNotification(anchor: _stitchRowKey.currentContext)
        .dispatch(context);
    setState(() {
      final nextExpanded = !_processExpanded;
      _processExpanded = nextExpanded;
      if (nextExpanded) {
        // 用户主动展开历史过程时立刻结算所有仍在退场中的已折叠步骤与终局退场队列，
        // 避免返回应用瞬间点开针脚行时历史面板缺失尚未收完的步骤或与退场项乱序并存。
        for (final id in _animatingFoldIds) {
          _stepKeys.remove(id);
        }
        _animatingFoldIds.clear();
        _collapsedAtFoldIds.clear();
        _evictingItems.clear();
      }
      _collapsingManualProcess = !nextExpanded && _hasMountedHistoryPanel;
      _cachedChoreography = null;
    });
    updateKeepAlive();
  }

  void _collapseProcess() {
    if (!_processExpanded) return;
    BuildContext? anchor = _stitchRowKey.currentContext;
    final stitchBox = anchor?.findRenderObject();
    if (stitchBox is RenderBox && stitchBox.attached && stitchBox.hasSize) {
      if (stitchBox.localToGlobal(Offset.zero).dy < 0) {
        // 针脚行已滚出视口顶部，用户点底部「收起过程」时优先锚定下方正文，让针脚行平滑回到可视区。
        anchor = _finalAnswerAnchorKey.currentContext;
      }
    } else {
      anchor = _finalAnswerAnchorKey.currentContext;
    }
    ContentExpansionNotification(anchor: anchor).dispatch(context);
    setState(() {
      _processExpanded = false;
      _collapsingManualProcess = _hasMountedHistoryPanel;
      _cachedChoreography = null;
    });
    updateKeepAlive();
  }

  void _onManualHistoryCollapsed() {
    if (!mounted || !_collapsingManualProcess || _processExpanded) return;
    setState(() {
      _collapsingManualProcess = false;
    });
    updateKeepAlive();
  }

  void _togglePinStep(
    int stepIndex,
    String stableId,
    TurnChoreography choreography,
  ) {
    final wasPinned = _pinnedSteps.contains(stepIndex);
    final stepAnchor = _stepKeys[stableId]?.currentContext;
    setState(() {
      if (wasPinned) {
        _pinnedSteps.remove(stepIndex);
      } else {
        _pinnedSteps.add(stepIndex);
      }
      _cachedChoreography = null;
    });
    updateKeepAlive();

    if (_pinnedSteps.isEmpty) {
      // 用户主动点按收起工具/思考行时仅解除钉住，不强制拉回消息列表底部；保持该行锚点稳定。
      _scope?.onPinCleared(widget.message.id, resumeFollow: false);
      ContentExpansionNotification(anchor: stepAnchor).dispatch(context);
      return;
    }

    final minIdx = _earliestPinIndex;
    final anchorRow = minIdx >= 0 && minIdx < choreography.steps.length
        ? choreography.steps[minIdx]
        : null;
    if (anchorRow == null) return;
    _scope?.onPinUpdated(
      turnId: widget.message.id,
      earliestPinIndex: minIdx,
      anchorRowKey: _keyForStep(anchorRow.stableId),
      revealRowKey: wasPinned ? null : _keyForStep(stableId),
    );
  }

  TurnChoreography _resolveChoreography({
    required ChatMessage message,
    required bool activeTurn,
    required bool awaitingBackgroundTasks,
    required bool isError,
    required bool isStopped,
    required bool showEndActions,
    required Map<String, ToolCallRecord> records,
    required Map<String, StreamingToolCall> streamingCalls,
    required TurnRunTiming? timing,
  }) {
    final pinIndex = activeTurn ? _earliestPinIndex : -1;
    final cached = _cachedChoreography;
    if (cached != null &&
        identical(_cacheMsg, message) &&
        _cacheActive == activeTurn &&
        _cacheAwaitingBg == awaitingBackgroundTasks &&
        _cacheError == isError &&
        _cacheStopped == isStopped &&
        _cacheEndActions == showEndActions &&
        _cacheWindowSize == widget.windowSize &&
        _cachePinIndex == pinIndex &&
        _cacheProcessExpanded == _processExpanded &&
        identical(_cacheRecords, records) &&
        identical(_cacheStreaming, streamingCalls) &&
        _cacheRunCreated == timing?.createdAt &&
        _cacheRunFinished == timing?.finishedAt) {
      return cached;
    }

    final compiled = compileTurnChoreography(
      message: message,
      isRunning: activeTurn,
      awaitingBackgroundTasks: awaitingBackgroundTasks,
      isError: isError,
      isStopped: isStopped,
      showEndActions: showEndActions,
      windowSize: widget.windowSize,
      pinIndex: pinIndex,
      processExpanded: _processExpanded,
      expandedStageIds: _expandedStageIds,
      records: records,
      streamingCalls: streamingCalls,
      runCreatedAt: timing?.createdAt,
      runFinishedAt: timing?.finishedAt,
    );

    _cachedChoreography = compiled;
    _cacheMsg = message;
    _cacheActive = activeTurn;
    _cacheAwaitingBg = awaitingBackgroundTasks;
    _cacheError = isError;
    _cacheStopped = isStopped;
    _cacheEndActions = showEndActions;
    _cacheWindowSize = widget.windowSize;
    _cachePinIndex = pinIndex;
    _cacheProcessExpanded = _processExpanded;
    _cacheRecords = records;
    _cacheStreaming = streamingCalls;
    _cacheRunCreated = timing?.createdAt;
    _cacheRunFinished = timing?.finishedAt;
    return compiled;
  }

  /// 捕获本帧新折入针脚行的步骤及大轮完全结束时的跨段针脚迁移，
  /// 记录着陆时序、两拍退场集合、历史正文收起项与珠子飞行请求。
  void _syncFoldingAndBeads({
    required TurnChoreography choreography,
    required bool activeTurn,
    required bool awaitingBackgroundTasks,
    required bool reduced,
  }) {
    final turnOngoing = activeTurn || awaitingBackgroundTasks;
    if (turnOngoing) {
      _hasSeenActiveTurn = true;
    }
    if (activeTurn && !choreography.isStagedMode) {
      _cursorFadingOut = false;
    }

    final nextWindowCollapsedIds = <String>{
      if (choreography.isStagedMode) ...[
        for (final stage in choreography.stages)
          for (final step in stage.steps)
            if (!step.folded && step.windowCollapsed) step.stableId,
      ] else ...[
        for (final step in choreography.steps)
          if (!step.folded && step.windowCollapsed) step.stableId,
      ],
    };

    if (!_initializedFoldState) {
      _initializedFoldState = true;
      _wasTurnOngoing = turnOngoing;
      _wasStagedMode = choreography.isStagedMode;
      _prevStages = choreography.stages;
      _prevWindowCollapsedIds = nextWindowCollapsedIds;
      if (choreography.isStagedMode && choreography.stages.isNotEmpty) {
        final topStage = choreography.stages.first;
        _prevFoldCount = topStage.foldCount;
        _wasTopStageSettled = topStage.isSettledStage;
        for (final s in topStage.foldedStitches) {
          _topLandedStitchIds.add(s.id);
        }
        for (var i = 1; i < choreography.stages.length; i++) {
          final stage = choreography.stages[i];
          final st = _stateForStage(stage.stableId);
          st.prevFoldCount = stage.foldCount;
          st.lastFoldedStitches = stage.foldedStitches;
          for (final s in stage.foldedStitches) {
            st.landedStitchIds.add(s.id);
          }
        }
      } else {
        _prevFoldCount = choreography.foldCount;
        _wasTopStageSettled = false;
        for (final s in choreography.foldedStitches) {
          _topLandedStitchIds.add(s.id);
        }
      }
      return;
    }

    final justCompletelyFinished = _wasTurnOngoing && !turnOngoing;
    _wasTurnOngoing = turnOngoing;

    if (justCompletelyFinished && _pinnedSteps.isNotEmpty) {
      _pinnedSteps.clear();
      final scope = _scope;
      final turnId = widget.message.id;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        scope?.onPinCleared(turnId, resumeFollow: false);
      });
    }

    // 路径 A：活跃多段模式或等待后台任务挂起态——各段维护独立滚动窗口与段内飞珠。
    if (choreography.isStagedMode) {
      _evictingItems.clear();
      _syncStagedModeBeads(
        choreography: choreography,
        activeTurn: activeTurn,
        reduced: reduced,
      );
      _pruneFoldAnimationState(choreography);
      _wasStagedMode = true;
      _prevStages = choreography.stages;
      _prevWindowCollapsedIds = nextWindowCollapsedIds;
      return;
    }

    // 路径 B：大轮完全结束，由多段模式合拢为顶部单一总针脚汇总行（触发跨段针脚迁移 + 历史正文收起）。
    if (_wasStagedMode) {
      _syncFinalConsolidationBeads(
        choreography: choreography,
        reduced: reduced,
      );
      _wasStagedMode = false;
      _wasTopStageSettled = false;
      _prevFoldCount = choreography.foldCount;
      _prevStages = choreography.stages;
      _prevWindowCollapsedIds = nextWindowCollapsedIds;
      return;
    }

    // 路径 C：单段流式 / 单段收尾（保持原有 O(W) 折叠与珠子飞行体验）。
    if (activeTurn && _evictingItems.isNotEmpty) {
      _evictingItems.clear();
    }
    final fc = choreography.foldCount;
    if (fc < _prevFoldCount) {
      _prevFoldCount = fc;
      _animatingFoldIds.clear();
      _collapsedAtFoldIds.clear();
      _stitchLandDelaysMs.clear();
      _topLandedStitchIds
        ..clear()
        ..addAll(choreography.foldedStitches.map((s) => s.id));
      _scope?.beadController.clearForTurn(widget.message.id);
    }

    var batchMaxLandMs = 0;
    if (fc > _prevFoldCount && _hasSeenActiveTurn) {
      batchMaxLandMs = _spawnStepFoldBeads(
        steps: choreography.steps,
        from: _prevFoldCount,
        to: fc,
        foldedStitches: choreography.foldedStitches,
        landedIds: _topLandedStitchIds,
        landDelaysMs: _stitchLandDelaysMs,
        keyForStitch: _keyForStitch,
        stripKey: _stitchStripKey,
        cursorKey: _stitchCursorKey,
        headerKey: _turnHeaderKey,
        fallbackStart: _turnHeaderBottomRailGlobal(),
        onLand: _onBeadLanded,
        reduced: reduced,
      );
      _prevFoldCount = fc;
      _lastBatchMaxLandMs = batchMaxLandMs;
    } else if (fc > _prevFoldCount) {
      _prevFoldCount = fc;
      for (final s in choreography.foldedStitches) {
        _topLandedStitchIds.add(s.id);
      }
    }

    _pruneFoldAnimationState(choreography);

    if (justCompletelyFinished && _hasSeenActiveTurn) {
      if (reduced || !choreography.hasStitchRow) {
        _cursorFadingOut = false;
        _stitchLandDelaysMs.clear();
        _stitchKeys.clear();
      } else {
        _cursorFadingOut = true;
        final waitLand = batchMaxLandMs > 0
            ? batchMaxLandMs
            : _lastBatchMaxLandMs;
        _cursorFadeDelayMs =
            waitLand + AppMotion.cursorFadeOutDelay.inMilliseconds;
      }
    }
    _prevStages = choreography.stages;
    _prevWindowCollapsedIds = nextWindowCollapsedIds;
  }

  /// 清理已不在当前折叠集合中、或上一帧未挂载过滚动行的退场条目，
  /// 避免后台批量步进、聚类合并或切段后出现无动画可完成而滞留的孤立 ID。
  void _pruneFoldAnimationState(TurnChoreography choreography) {
    if (_evictingItems.isNotEmpty) {
      _evictingItems.removeWhere(
        (item) => !_prevMountedRollingKeys.contains(item.evictKey),
      );
    }
    if (_animatingFoldIds.isEmpty) return;

    final validFoldedIds = <String>{
      if (choreography.isStagedMode) ...[
        for (final stage in choreography.stages)
          for (final step in stage.steps)
            if (step.folded) step.stableId,
      ] else ...[
        for (final step in choreography.steps)
          if (step.folded) step.stableId,
        for (final item in _evictingItems)
          if (item is EvictingStepItem) item.step.stableId,
      ],
    };

    final staleIds = <String>[];
    for (final id in _animatingFoldIds) {
      if (!validFoldedIds.contains(id) ||
          !_prevMountedRollingKeys.contains('step-wrap-$id')) {
        staleIds.add(id);
      }
    }
    for (final id in staleIds) {
      _animatingFoldIds.remove(id);
      _collapsedAtFoldIds.remove(id);
      _stepKeys.remove(id);
    }
  }

  /// 多段活跃/等待后台任务模式下的逐段滚动窗口折入与珠子排程。
  void _syncStagedModeBeads({
    required TurnChoreography choreography,
    required bool activeTurn,
    required bool reduced,
  }) {
    if (choreography.stages.isEmpty) return;

    // 首段（stageIndex == 0）复用顶部锚定针脚行，以便大轮结束时零跳变演进为总针脚行。
    final topStage = choreography.stages.first;
    final topFc = topStage.foldCount;
    if (!topStage.isSettledStage && activeTurn) {
      _cursorFadingOut = false;
    }
    if (topFc < _prevFoldCount) {
      _prevFoldCount = topFc;
      _stitchLandDelaysMs.clear();
      _topLandedStitchIds
        ..clear()
        ..addAll(topStage.foldedStitches.map((s) => s.id));
    }
    var topBatchMaxLandMs = 0;
    if (topFc > _prevFoldCount && _hasSeenActiveTurn) {
      topBatchMaxLandMs = _spawnStepFoldBeads(
        steps: topStage.steps,
        from: _prevFoldCount,
        to: topFc,
        foldedStitches: topStage.foldedStitches,
        landedIds: _topLandedStitchIds,
        landDelaysMs: _stitchLandDelaysMs,
        keyForStitch: _keyForStitch,
        stripKey: _stitchStripKey,
        cursorKey: _stitchCursorKey,
        headerKey: _turnHeaderKey,
        fallbackStart: _turnHeaderBottomRailGlobal(),
        onLand: _onBeadLanded,
        reduced: reduced,
      );
      _prevFoldCount = topFc;
      _lastBatchMaxLandMs = topBatchMaxLandMs;
    } else if (topFc > _prevFoldCount) {
      _prevFoldCount = topFc;
      for (final s in topStage.foldedStitches) {
        _topLandedStitchIds.add(s.id);
      }
    }
    if (!_wasTopStageSettled && topStage.isSettledStage && _hasSeenActiveTurn) {
      if (reduced || !topStage.hasStitchRow) {
        _cursorFadingOut = false;
        _stitchLandDelaysMs.clear();
        _stitchKeys.clear();
      } else {
        _cursorFadingOut = true;
        final waitLand = topBatchMaxLandMs > 0
            ? topBatchMaxLandMs
            : _lastBatchMaxLandMs;
        _cursorFadeDelayMs =
            waitLand + AppMotion.cursorFadeOutDelay.inMilliseconds;
      }
    }
    _wasTopStageSettled = topStage.isSettledStage;

    // 后续各分段（stageIndex >= 1）各自维护独立针脚行与段内飞珠排程。
    final liveStageIds = <String>{};
    for (var i = 1; i < choreography.stages.length; i++) {
      final stage = choreography.stages[i];
      liveStageIds.add(stage.stableId);
      final st = _stateForStage(stage.stableId);
      final wasSettled =
          i < _prevStages.length && _prevStages[i].isSettledStage;
      if (!stage.isSettledStage && activeTurn) {
        st.cursorFadingOut = false;
      }
      final fc = stage.foldCount;
      if (fc < st.prevFoldCount) {
        st.prevFoldCount = fc;
        st.stitchLandDelaysMs.clear();
        st.landedStitchIds
          ..clear()
          ..addAll(stage.foldedStitches.map((s) => s.id));
      }
      var stageBatchMaxLandMs = 0;
      if (fc > st.prevFoldCount && _hasSeenActiveTurn) {
        stageBatchMaxLandMs = _spawnStepFoldBeads(
          steps: stage.steps,
          from: st.prevFoldCount,
          to: fc,
          foldedStitches: stage.foldedStitches,
          landedIds: st.landedStitchIds,
          landDelaysMs: st.stitchLandDelaysMs,
          keyForStitch: st.keyForStitch,
          stripKey: st.stripKey,
          cursorKey: st.cursorKey,
          headerKey: st.stitchRowKey,
          fallbackStart: _stageRowBottomRailGlobal(st.stitchRowKey),
          onLand: () {
            if (mounted) st.cursorNudge.value++;
          },
          reduced: reduced,
        );
        st.prevFoldCount = fc;
        st.lastBatchMaxLandMs = stageBatchMaxLandMs;
      } else if (fc > st.prevFoldCount) {
        st.prevFoldCount = fc;
        for (final s in stage.foldedStitches) {
          st.landedStitchIds.add(s.id);
        }
      }
      if (!wasSettled && stage.isSettledStage && _hasSeenActiveTurn) {
        if (reduced || !stage.hasStitchRow) {
          st.cursorFadingOut = false;
          st.stitchLandDelaysMs.clear();
          st.stitchKeys.clear();
        } else {
          st.cursorFadingOut = true;
          final waitLand = stageBatchMaxLandMs > 0
              ? stageBatchMaxLandMs
              : st.lastBatchMaxLandMs;
          st.cursorFadeDelayMs =
              waitLand + AppMotion.cursorFadeOutDelay.inMilliseconds;
        }
      }
      st.lastFoldedStitches = stage.foldedStitches;
    }

    // 清理不再存在的阶段局部状态。
    final staleIds = [
      for (final id in _stageStates.keys)
        if (!liveStageIds.contains(id)) id,
    ];
    for (final id in staleIds) {
      _stageStates.remove(id)?.dispose();
    }
  }

  /// 大轮完全结束时的终局大合拢：
  /// 1. 在旧帧 RenderBox 拆卸前采样各下方分段针脚条中每一针与窗口步骤结的精确坐标；
  /// 2. 统一编排新针脚沿丝线三段归槽飞入顶部总针脚汇总行；
  /// 3. 将历史正文、下方分段针脚行与未收窗口步骤转入退场队列播放 440ms 起手即动收起动画。
  void _syncFinalConsolidationBeads({
    required TurnChoreography choreography,
    required bool reduced,
  }) {
    _expandedStageIds.clear();
    _evictingItems.clear();
    final prevAnimatingFoldIds = Set<String>.of(_animatingFoldIds);
    _animatingFoldIds.clear();

    if (!_hasSeenActiveTurn || reduced || !choreography.hasStitchRow) {
      _collapsedAtFoldIds.clear();
      _stepKeys.clear();
      _stitchLandDelaysMs.clear();
      _stitchKeys.clear();
      _cursorFadingOut = false;
      _topLandedStitchIds
        ..clear()
        ..addAll(choreography.foldedStitches.map((s) => s.id));
      _disposeStageStates();
      return;
    }

    // 1. 采样下方各分段针脚条中已收束针脚的精确屏幕中心与左侧丝线横坐标。
    final migratedOrigins =
        <String, ({Offset center, double? railX, bool isStageFirst})>{};
    final windowStepOrigins =
        <String, ({Offset center, ChoreographyRow step})>{};
    final prevWindowStepIds = <String>{};

    for (var sIdx = 0; sIdx < _prevStages.length; sIdx++) {
      final prevStage = _prevStages[sIdx];
      if (sIdx >= 1 && prevStage.hasStitchRow) {
        final st = _stageStates[prevStage.stableId];
        final stripRo = st?.stripKey.currentContext?.findRenderObject();
        final rowRo = st?.stitchRowKey.currentContext?.findRenderObject();
        double? railX;
        if (rowRo is RenderBox && rowRo.attached && rowRo.hasSize) {
          final rx = rowRo.localToGlobal(const Offset(12.0, 0)).dx;
          if (rx.isFinite) railX = rx;
        }
        if (stripRo is RenderBox &&
            stripRo.attached &&
            stripRo.hasSize &&
            !stripRo.size.isEmpty) {
          final localCenters = computeStitchLocalCenters(
            prevStage.foldedStitches,
            stripRo.size.width,
          );
          var firstInStage = true;
          for (final s in prevStage.foldedStitches) {
            if (s.isGap) continue;
            final local = localCenters[s.id];
            if (local == null) continue;
            final global = stripRo.localToGlobal(local);
            if (!global.dx.isFinite || !global.dy.isFinite) continue;
            migratedOrigins[s.id] = (
              center: global,
              railX: railX,
              isStageFirst: firstInStage,
            );
            firstInStage = false;
          }
        }
      }

      for (final step in prevStage.steps) {
        if (!step.folded) {
          prevWindowStepIds.add(step.stableId);
          final wasCollapsed = _prevWindowCollapsedIds.contains(step.stableId);
          final knotCenter = _captureKnotGlobalCenter(
            step,
            wasCollapsed: wasCollapsed,
          );
          if (knotCenter != null) {
            windowStepOrigins[step.stableId] = (center: knotCenter, step: step);
          }
        }
      }
    }

    // 2. 筛选需要飞入顶部总针脚汇总行的全部新针脚（保留 Stage 0 原位已落定针脚不动）。
    final pendingStitches = <({TurnStitch stitch, String? precedingGapId})>[];
    String? pendingGapId;
    for (final s in choreography.foldedStitches) {
      if (s.isGap) {
        if (!_topLandedStitchIds.contains(s.id)) {
          pendingGapId = s.id;
        }
        continue;
      }
      if (_topLandedStitchIds.contains(s.id)) {
        pendingGapId = null;
        continue;
      }
      pendingStitches.add((stitch: s, precedingGapId: pendingGapId));
      pendingGapId = null;
    }

    // 3. 筛选需飞入顶部总针脚行的针脚（曾渲染在下方分段针脚条或上一帧窗口中）；
    // 后台期间直接新增且未挂载过的步骤针脚直接落定，不凭空从抬头起飞。
    final flyingStitches = <({TurnStitch stitch, String? precedingGapId})>[];
    for (final entry in pendingStitches) {
      final stitch = entry.stitch;
      _topLandedStitchIds.add(stitch.id);
      if (entry.precedingGapId != null) {
        _topLandedStitchIds.add(entry.precedingGapId!);
      }
      final hashIdx = stitch.id.lastIndexOf('#');
      final stepStableId = hashIdx > 0
          ? stitch.id.substring(0, hashIdx)
          : stitch.id;
      if (migratedOrigins.containsKey(stitch.id) ||
          prevWindowStepIds.contains(stepStableId)) {
        flyingStitches.add(entry);
      }
    }

    // 编排统一错峰节拍并生成飞行珠子请求。
    final requests = <BeadSpawnRequest>[];
    final landBaseMs =
        (AppMotion.beadFlight.inMilliseconds * AppMotion.beadLandFraction)
            .round();
    final totalFlying = flyingStitches.length;
    // 大轮终局合拢使用紧凑波次节拍（48ms，多针时压入 400ms 窗口），
    // 让全部迁移针脚在历史正文与子针脚行 440ms 收起期间顺畅汇入顶部丝线。
    const consolidationStaggerMs = 48;
    final staggerMs = totalFlying <= 8
        ? consolidationStaggerMs
        : (400 / totalFlying).round().clamp(18, consolidationStaggerMs);
    final headerFallback = _turnHeaderBottomRailGlobal();
    final stepById = <String, ChoreographyRow>{
      for (final step in choreography.steps) step.stableId: step,
    };

    var batchMaxLandMs = 0;
    for (var idx = 0; idx < totalFlying; idx++) {
      final entry = flyingStitches[idx];
      final stitch = entry.stitch;
      if (idx >= TurnBeadFlightController.maxConcurrentBeads) continue;

      final startDelayMs = idx * staggerMs;
      final landMs = startDelayMs + landBaseMs;
      _stitchLandDelaysMs[stitch.id] = landMs;
      if (entry.precedingGapId != null) {
        _stitchLandDelaysMs[entry.precedingGapId!] = landMs;
      }
      if (landMs > batchMaxLandMs) batchMaxLandMs = landMs;

      final hashIdx = stitch.id.lastIndexOf('#');
      final stepStableId = hashIdx > 0
          ? stitch.id.substring(0, hashIdx)
          : stitch.id;

      final migrated = migratedOrigins[stitch.id];
      final windowOrigin = windowStepOrigins[stepStableId];
      final Offset? startPos;
      final BeadStartKind startKind;
      final bool isLead;
      final double? viaRailX;

      if (migrated != null) {
        startPos = migrated.center;
        startKind = BeadStartKind.stitch;
        isLead = migrated.isStageFirst || idx == 0;
        viaRailX = migrated.railX;
      } else if (windowOrigin != null) {
        startPos = windowOrigin.center;
        final isFirstInStep = stitch.indexInStep == 0;
        startKind = isFirstInStep
            ? (windowOrigin.step is ThinkingChoreographyRow
                  ? BeadStartKind.think
                  : BeadStartKind.diamond)
            : BeadStartKind.follower;
        isLead = isFirstInStep;
        viaRailX = null;
      } else {
        startPos = headerFallback;
        final step = stepById[stepStableId];
        final isFirstInStep = stitch.indexInStep == 0;
        startKind = isFirstInStep
            ? (step is ThinkingChoreographyRow
                  ? BeadStartKind.think
                  : BeadStartKind.diamond)
            : BeadStartKind.follower;
        isLead = isFirstInStep || idx == 0;
        viaRailX = null;
      }

      if (startPos != null) {
        requests.add(
          BeadSpawnRequest(
            turnId: widget.message.id,
            stitchId: stitch.id,
            lead: isLead,
            order: idx,
            startDelayMs: startDelayMs,
            globalStart: startPos,
            viaGlobalRailX: viaRailX,
            startKind: startKind,
            targetKind: stitch.kind,
            targetStitchKey: _keyForStitch(stitch.id),
            fallbackStripKey: _stitchStripKey,
            fallbackCursorKey: _stitchCursorKey,
            headerKey: _turnHeaderKey,
            onLand: _onBeadLanded,
          ),
        );
      }
    }

    // 4. 构建终局退场列表：仅对上一帧确实挂载在树中的活跃项播放起手即动收起动画。
    final keepLastTextInFinalSlot =
        choreography.hasFinalAnswer &&
        _prevStages.isNotEmpty &&
        _prevStages.last.hasText;
    for (var sIdx = 0; sIdx < _prevStages.length; sIdx++) {
      final prevStage = _prevStages[sIdx];
      final stitchEvictKey = 'stage-stitch-wrap-${prevStage.stableId}';
      if (sIdx >= 1 &&
          prevStage.hasStitchRow &&
          _prevMountedRollingKeys.contains(stitchEvictKey)) {
        _evictingItems.add(
          EvictingStageStitchItem(evictKey: stitchEvictKey, stage: prevStage),
        );
      }
      for (final step in prevStage.steps) {
        final stepEvictKey = 'step-wrap-${step.stableId}';
        if ((!step.folded || prevAnimatingFoldIds.contains(step.stableId)) &&
            _prevMountedRollingKeys.contains(stepEvictKey)) {
          final wasCollapsed =
              _prevWindowCollapsedIds.contains(step.stableId) ||
              _collapsedAtFoldIds.contains(step.stableId);
          _animatingFoldIds.add(step.stableId);
          _evictingItems.add(
            EvictingStepItem(
              evictKey: stepEvictKey,
              step: step,
              collapseDelay: wasCollapsed
                  ? Duration.zero
                  : AppMotion.rollingRowCollapseDelay,
            ),
          );
        }
      }
      final textEvictKey = 'stage-text-wrap-${prevStage.stableId}';
      final isRetainedFinalText =
          keepLastTextInFinalSlot && sIdx == _prevStages.length - 1;
      if (prevStage.hasText &&
          !isRetainedFinalText &&
          _prevMountedRollingKeys.contains(textEvictKey)) {
        _evictingItems.add(
          EvictingStageTextItem(
            evictKey: textEvictKey,
            stageId: prevStage.stableId,
            text: prevStage.text!,
            topLine: prevStage.textTopLine,
            bottomLine: prevStage.textBottomLine,
          ),
        );
      }
    }
    _collapsedAtFoldIds.removeWhere((id) => !_animatingFoldIds.contains(id));
    _stepKeys.removeWhere((id, _) => !_animatingFoldIds.contains(id));

    _disposeStageStates();
    if (requests.isNotEmpty) {
      _lastBatchMaxLandMs = batchMaxLandMs;
      _cursorFadingOut = true;
      _cursorFadeDelayMs =
          batchMaxLandMs + AppMotion.cursorFadeOutDelay.inMilliseconds;
      final scope = _scope;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        scope?.beadController.spawnBatch(requests, reduced: reduced);
      });
    } else if (_cursorFadingOut || prevWindowStepIds.isNotEmpty) {
      _cursorFadingOut = true;
      _cursorFadeDelayMs =
          _lastBatchMaxLandMs + AppMotion.cursorFadeOutDelay.inMilliseconds;
    }
  }

  int _spawnStepFoldBeads({
    required List<ChoreographyRow> steps,
    required int from,
    required int to,
    required List<TurnStitch> foldedStitches,
    required Set<String> landedIds,
    required Map<String, int> landDelaysMs,
    required GlobalKey Function(String stitchId) keyForStitch,
    required GlobalKey stripKey,
    required GlobalKey cursorKey,
    required GlobalKey headerKey,
    required Offset? fallbackStart,
    required VoidCallback onLand,
    required bool reduced,
  }) {
    final requests = <BeadSpawnRequest>[];
    var order = 0;
    var batchMaxLandMs = 0;
    final landBaseMs =
        (AppMotion.beadFlight.inMilliseconds * AppMotion.beadLandFraction)
            .round();
    final staggerMs = AppMotion.beadStagger.inMilliseconds;
    final gapIds = <String>{
      for (final s in foldedStitches)
        if (s.isGap) s.id,
    };

    for (var i = from; i < to && i < steps.length; i++) {
      final step = steps[i];
      // 仅上一帧已在滚动窗口中挂载过的步骤才播放两拍收起与珠子飞行；
      // 应用切后台或单帧批量跳步新增的已折叠步骤从未展开过，直接归入历史面板并立刻落定针脚。
      final wasMountedInWindow = _prevMountedRollingKeys.contains(
        'step-wrap-${step.stableId}',
      );
      final wasCollapsed = _prevWindowCollapsedIds.contains(step.stableId);
      if (!reduced && wasMountedInWindow) {
        _animatingFoldIds.add(step.stableId);
        if (wasCollapsed) {
          _collapsedAtFoldIds.add(step.stableId);
        }
      } else {
        _animatingFoldIds.remove(step.stableId);
        _collapsedAtFoldIds.remove(step.stableId);
        _stepKeys.remove(step.stableId);
      }

      if (step.stitches.isEmpty) continue;
      final gapId = 'gap-${step.stableId}';
      if (reduced || !wasMountedInWindow) {
        if (gapIds.contains(gapId)) landedIds.add(gapId);
        for (var k = 0; k < step.stitches.length; k++) {
          landedIds.add('${step.stableId}#$k');
        }
        continue;
      }

      final knotCenter =
          _captureKnotGlobalCenter(step, wasCollapsed: wasCollapsed) ??
          fallbackStart;
      final leadKind = step is ThinkingChoreographyRow
          ? BeadStartKind.think
          : BeadStartKind.diamond;

      for (var k = 0; k < step.stitches.length; k++) {
        final stitchId = '${step.stableId}#$k';
        final landMs = order * staggerMs + landBaseMs;
        landedIds.add(stitchId);
        landDelaysMs[stitchId] = landMs;
        if (k == 0 && gapIds.contains(gapId)) {
          landedIds.add(gapId);
          landDelaysMs[gapId] = landMs;
        }
        if (landMs > batchMaxLandMs) batchMaxLandMs = landMs;
        if (knotCenter != null) {
          requests.add(
            BeadSpawnRequest(
              turnId: widget.message.id,
              stitchId: stitchId,
              lead: k == 0,
              order: order,
              globalStart: knotCenter,
              startKind: k == 0 ? leadKind : BeadStartKind.follower,
              targetKind: step.stitches[k],
              targetStitchKey: keyForStitch(stitchId),
              fallbackStripKey: stripKey,
              fallbackCursorKey: cursorKey,
              headerKey: headerKey,
              onLand: onLand,
            ),
          );
        }
        order++;
      }
    }

    if (requests.isNotEmpty) {
      final scope = _scope;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        scope?.beadController.spawnBatch(requests, reduced: reduced);
      });
    }
    return batchMaxLandMs;
  }

  void _onBeadLanded() {
    if (!mounted) return;
    _cursorNudge.value++;
  }

  Offset? _captureKnotGlobalCenter(
    ChoreographyRow step, {
    bool wasCollapsed = false,
  }) {
    final key = _stepKeys[step.stableId];
    final ro = key?.currentContext?.findRenderObject();
    if (ro is! RenderBox || !ro.attached || !ro.hasSize || ro.size.isEmpty) {
      return null;
    }
    final knotY = switch (step) {
      ToolChoreographyRow(:final record, :final compactWhileRunning) =>
        record == null
            ? 18.0
            : ToolCallCard.knotYFor(
                status: record.status,
                displayMode: wasCollapsed
                    ? ToolCardDisplayMode.windowCollapsed
                    : ToolCardDisplayMode.windowPreview,
                compactWhileRunning: compactWhileRunning,
              ),
      NativeWebSearchChoreographyRow(:final isActive, :final snapshot) =>
        NativeWebSearchCard.knotYFor(
          isSearching: isActive,
          hasBodyContent: NativeWebSearchCard.hasBodyContentFor(
            snapshot,
            isSearching: isActive,
          ),
          displayMode: wasCollapsed
              ? ToolCardDisplayMode.windowCollapsed
              : ToolCardDisplayMode.windowPreview,
        ),
      _ => 18.0,
    };
    final pos = ro.localToGlobal(Offset(12.0, knotY));
    if (!pos.dx.isFinite || !pos.dy.isFinite) return null;
    return pos;
  }

  Offset? _stageRowBottomRailGlobal(GlobalKey rowKey) {
    final ro = rowKey.currentContext?.findRenderObject();
    if (ro is! RenderBox || !ro.attached || !ro.hasSize) return null;
    final pos = ro.localToGlobal(Offset(12.0, ro.size.height + 6.0));
    if (!pos.dx.isFinite || !pos.dy.isFinite) return null;
    return pos;
  }

  Offset? _turnHeaderBottomRailGlobal() {
    final ro = _turnHeaderKey.currentContext?.findRenderObject();
    if (ro is! RenderBox || !ro.attached || !ro.hasSize) return null;
    final pos = ro.localToGlobal(Offset(12.0, ro.size.height + 6.0));
    if (!pos.dx.isFinite || !pos.dy.isFinite) return null;
    return pos;
  }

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

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final toolIds = _extractToolIds();
    final hasTools = toolIds.isNotEmpty;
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
              records = _stabilizeRecords(watched, cached);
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
      hasProviderScope: _hasProviderScope(context),
    );
  }

  Widget _buildTurnBody(
    BuildContext context, {
    required Map<String, ToolCallRecord> records,
    required Map<String, StreamingToolCall> streamingCalls,
    required TurnRunTiming? timing,
    required bool hasProviderScope,
  }) {
    final qy = context.qy;
    final reduced = AppMotion.reduce(context);
    final message = widget.message;
    final isFailed = message.status == MessageStatus.failed;
    final isError = widget.showFailure && isFailed;
    final isStopped =
        message.status == MessageStatus.cancelled ||
        (timing?.isStopped ?? false);
    final streaming = message.status == MessageStatus.streaming;
    final activeTurn = widget.isRunning || streaming;
    final awaitingBg =
        widget.awaitingBackgroundTasks && !isFailed && !isStopped;
    final hasText = messageHasText(message);
    final hasCopyableText = message.parts.any(
      (part) => part is TextPart && part.text.trim().isNotEmpty,
    );
    final canFork =
        !widget.isRunning &&
        !streaming &&
        !awaitingBg &&
        widget.onFork != null &&
        (widget.branchInfo?.canFork ?? false);
    final hasBranchSwitcher = widget.branchInfo?.hasSiblings ?? false;
    final showEndActions =
        !widget.isRunning &&
        !streaming &&
        !awaitingBg &&
        (hasCopyableText ||
            widget.canRegenerate ||
            canFork ||
            hasBranchSwitcher);

    final choreography = _resolveChoreography(
      message: message,
      activeTurn: activeTurn,
      awaitingBackgroundTasks: awaitingBg,
      isError: isError,
      isStopped: isStopped,
      showEndActions: showEndActions,
      records: records,
      streamingCalls: streamingCalls,
      timing: timing,
    );

    final copyableText = (choreography.finalAnswer?.trim().isNotEmpty ?? false)
        ? choreography.finalAnswer!
        : (hasText ? message.text : '');

    // 纯问答路径（零工具调用）：保留极简直落与独立思考预览窗。
    if (!choreography.hasProcess) {
      _prevMountedRollingKeys = const <String>{};
      return _buildPureAnswerBody(
        context,
        qy: qy,
        choreography: choreography,
        activeTurn: activeTurn,
        streaming: streaming,
        isError: isError,
        isStopped: isStopped,
        canFork: canFork,
        showEndActions: showEndActions,
        timing: timing,
        copyableText: copyableText,
      );
    }

    _syncFoldingAndBeads(
      choreography: choreography,
      activeTurn: activeTurn,
      awaitingBackgroundTasks: choreography.awaitingBackgroundTasks,
      reduced: reduced,
    );

    final isStaged =
        choreography.isStagedMode && choreography.stages.isNotEmpty;
    final topStage = isStaged ? choreography.stages.first : null;
    final topHasStitchRow = isStaged
        ? topStage!.hasStitchRow
        : choreography.hasStitchRow;
    final topStitchRunning = isStaged
        ? (!topStage!.isSettledStage && activeTurn)
        : activeTurn;
    final topLiveStrip =
        _hasSeenActiveTurn &&
        (topStitchRunning ||
            _cursorFadingOut ||
            _stitchLandDelaysMs.isNotEmpty);
    final topShowCursor =
        topHasStitchRow && (topStitchRunning || _cursorFadingOut);

    // 区分已彻底收进针脚的历史前缀与当前窗口/正在两拍退场的步骤，保证活跃树规模恒为 O(W)。
    final historySteps = <ChoreographyRow>[];
    final windowAndEvictingSteps = <ChoreographyRow>[];
    if (!isStaged) {
      for (final step in choreography.steps) {
        if (step.folded) {
          if (_animatingFoldIds.contains(step.stableId)) {
            windowAndEvictingSteps.add(step);
          } else {
            historySteps.add(step);
          }
        } else {
          windowAndEvictingSteps.add(step);
        }
      }
    }

    final hasHistorySteps = !isStaged && historySteps.isNotEmpty;
    _hasMountedHistoryPanel = hasHistorySteps;
    if (!hasHistorySteps && _collapsingManualProcess) {
      _collapsingManualProcess = false;
    }

    final showAwaitingBgRow =
        !activeTurn && choreography.awaitingBackgroundTasks;
    final showCollapseButton =
        !isStaged &&
        _processExpanded &&
        !activeTurn &&
        choreography.hasFoldedSteps;
    final hasBelowCollapse =
        choreography.hasFinalAnswer || isError || showEndActions;
    final hasBelowFinalAnswer = isError || showEndActions || showAwaitingBgRow;

    final turnHeader = KeyedSubtree(
      key: _turnHeaderKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TurnHeaderRow(
            label: message.modelLabel ?? '相月',
            activeTurn: activeTurn,
            awaitingBackgroundTasks: choreography.awaitingBackgroundTasks,
            isError: isFailed,
            isStopped: isStopped,
            stepCount: choreography.totalStepCount,
            startedAt: timing?.createdAt ?? message.createdAt,
            totalDuration: choreography.totalDuration,
            bottomLine: choreography.headerBottomLine,
            animateEntrance: activeTurn,
          ),
          QiaoyueCollapsible.rollingPanel(
            key: const ValueKey('turn-stitch-collapsible'),
            expanded: topHasStitchRow,
            maintainState: false,
            builder: (context) => isStaged
                ? TurnStitchRow.stage(
                    key: _stitchRowKey,
                    stage: topStage!,
                    running: topStitchRunning,
                    stopped: false,
                    failed: false,
                    expanded: _expandedStageIds.contains(topStage.stableId),
                    onToggle: () => _toggleStageExpanded(topStage.stableId),
                    animateEntrance: topLiveStrip,
                    stitchLandDelaysMs: _stitchLandDelaysMs,
                    stitchKeyFor: topLiveStrip ? _keyForStitch : null,
                    stripKey: _stitchStripKey,
                    cursorKey: _stitchCursorKey,
                    cursorNudge: _cursorNudge,
                    showCursor: topShowCursor,
                    cursorFadingOut: _cursorFadingOut,
                    cursorFadeDelayMs: _cursorFadeDelayMs,
                    onCursorFadeComplete: _onCursorFadeComplete,
                    onStitchSettled: _onStitchSettled,
                  )
                : TurnStitchRow(
                    key: _stitchRowKey,
                    choreography: choreography,
                    running: activeTurn,
                    stopped: isStopped,
                    failed: isError,
                    expanded: _processExpanded,
                    onToggle: _toggleProcessExpanded,
                    animateEntrance: topLiveStrip,
                    stitchLandDelaysMs: _stitchLandDelaysMs,
                    stitchKeyFor: topLiveStrip ? _keyForStitch : null,
                    stripKey: _stitchStripKey,
                    cursorKey: _stitchCursorKey,
                    cursorNudge: _cursorNudge,
                    showCursor: topShowCursor,
                    cursorFadingOut: _cursorFadingOut,
                    cursorFadeDelayMs: _cursorFadeDelayMs,
                    onCursorFadeComplete: _onCursorFadeComplete,
                    onStitchSettled: _onStitchSettled,
                  ),
          ),
        ],
      ),
    );

    final nextMountedRollingKeys = <String>{};
    final processChildren = <Widget>[
      turnHeader,
      if (isStaged)
        ..._buildStagedProcessChildren(
          context,
          choreography: choreography,
          activeTurn: activeTurn,
          reduced: reduced,
          hasProviderScope: hasProviderScope,
          mountedRollingKeys: nextMountedRollingKeys,
        )
      else ...[
        if (hasHistorySteps)
          QiaoyueCollapsible.rollingPanel(
            key: const ValueKey('turn-history-panel'),
            expanded: _processExpanded,
            maintainState: false,
            onCollapsed: _onManualHistoryCollapsed,
            builder: (context) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final step in historySteps)
                  _buildStepWidget(
                    context,
                    row: step,
                    choreography: choreography,
                    activeTurn: false,
                    isEvicting: false,
                    reduced: reduced,
                    hasProviderScope: hasProviderScope,
                  ),
              ],
            ),
          ),
        if (_evictingItems.isNotEmpty)
          for (final item in _evictingItems)
            () {
              nextMountedRollingKeys.add(item.evictKey);
              return _buildEvictingItemWidget(
                context,
                item: item,
                choreography: choreography,
                reduced: reduced,
                hasProviderScope: hasProviderScope,
              );
            }()
        else
          for (final step in windowAndEvictingSteps)
            () {
              final rowKey = 'step-wrap-${step.stableId}';
              nextMountedRollingKeys.add(rowKey);
              return QiaoyueCollapsible.rollingRow(
                key: ValueKey(rowKey),
                expanded: !step.folded,
                maintainState: !step.folded,
                notifyIfMountedCollapsed: step.folded,
                // 已在窗口顶部收起为单行的条目无需再等第一拍合体部，直接随珠子起飞收起整行。
                collapseDelay:
                    step.folded && _collapsedAtFoldIds.contains(step.stableId)
                    ? Duration.zero
                    : AppMotion.rollingRowCollapseDelay,
                onCollapsed: () => _finishFoldAnimation(step.stableId),
                builder: (context) => KeyedSubtree(
                  key: _keyForStep(step.stableId),
                  child: _buildStepWidget(
                    context,
                    row: step,
                    choreography: choreography,
                    activeTurn: activeTurn,
                    isEvicting: step.folded,
                    reduced: reduced,
                    hasProviderScope: hasProviderScope,
                  ),
                ),
              );
            }(),
        if (showCollapseButton)
          CollapseProcessRow(
            onCollapse: _collapseProcess,
            hasBelow: hasBelowCollapse,
          ),
      ],
    ];
    _prevMountedRollingKeys = nextMountedRollingKeys;

    final processSection = _TurnHeightProbe(
      onMeasured: _onMeasuredProcessHeight,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: processChildren,
      ),
    );

    return SizeChangedLayoutNotifier(
      child: Semantics(
        customSemanticsActions: copyableText.trim().isEmpty
            ? null
            : {
                CustomSemanticsAction(label: '复制消息'): () =>
                    copyContentText(context, copyableText),
              },
        child: _TurnBubbleAnchorReporter(
          tracker: _scope?.processAnchorTracker,
          enabled: widget.trackProcessAnchor,
          turnId: message.id,
          readProcessHeight: _readToolProcessHeight,
          hasFinalAnswer: choreography.hasFinalAnswer,
          suppressAutoAnchor:
              _processExpanded ||
              _collapsingManualProcess ||
              _expandedStageIds.isNotEmpty,
          child: _SearchJumpHighlight(
            highlighted: widget.highlighted,
            child: Padding(
              padding: const EdgeInsets.only(
                top: AppSpacing.s,
                bottom: AppSpacing.s,
                right: AppSpacing.page,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  processSection,
                  ..._buildChoreographedFinalRows(
                    message: message,
                    choreography: choreography,
                    qy: qy,
                    activeTurn: activeTurn,
                    isError: isError,
                    hasBelowFinalAnswer: hasBelowFinalAnswer,
                    showAwaitingBgRow: showAwaitingBgRow,
                  ),
                  if (activeTurn && choreography.finalAnswerStreaming)
                    QiaoyueThreadRow(
                      key: const ValueKey('turn-streaming-tail-row'),
                      topLine: QiaoyueLineTone.accent,
                      bottomLine: QiaoyueLineTone.none,
                      knot: QiaoyueKnotKind.none,
                      animateEntrance: true,
                      growHeightOnEntrance: false,
                      slideContentOnEntrance: false,
                      child: Align(
                        key: const ValueKey('generation-cursor'),
                        alignment: Alignment.centerLeft,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: _GenerationCursor(color: qy.accent),
                        ),
                      ),
                    ),
                  if (showAwaitingBgRow) const AwaitingBackgroundTasksRow(),
                  if (isError)
                    QiaoyueThreadRow(
                      key: const ValueKey('turn-error-row'),
                      topLine: QiaoyueLineTone.dashed,
                      bottomLine: showEndActions
                          ? QiaoyueLineTone.dashed
                          : QiaoyueLineTone.none,
                      knot: QiaoyueKnotKind.retryDashed,
                      knotY: 23,
                      child: FailedReplyCard(
                        reason: FailedReplyCard.defaultReason,
                        onRetry: widget.canRegenerate
                            ? (widget.onRetryFailure ?? widget.onRegenerate)
                            : null,
                        showSwitchModel: true,
                        animate: true,
                        selectableReason: false,
                        margin: const EdgeInsets.symmetric(vertical: 6),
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
                        messageId: message.id,
                        copyText: copyableText,
                        canRegenerate: widget.canRegenerate,
                        onRegenerate: widget.onRegenerate,
                        onFork: canFork
                            ? () => widget.onFork!(
                                widget.branchInfo!.branchTailMessageId,
                              )
                            : null,
                        branchInfo: widget.branchInfo,
                        disableBranchSwitch:
                            widget.disableBranchSwitch || activeTurn,
                        onSwitchBranch: widget.onSwitchBranch,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 构建多段活跃/等待后台任务模式下的全部过程段与非末段历史正文。
  List<Widget> _buildStagedProcessChildren(
    BuildContext context, {
    required TurnChoreography choreography,
    required bool activeTurn,
    required bool reduced,
    required bool hasProviderScope,
    required Set<String> mountedRollingKeys,
  }) {
    final children = <Widget>[];
    final stages = choreography.stages;
    for (var sIdx = 0; sIdx < stages.length; sIdx++) {
      final stage = stages[sIdx];
      final isLastStage = sIdx == stages.length - 1;
      final stageExpanded = _expandedStageIds.contains(stage.stableId);

      // 非首段（sIdx >= 1）拥有独立针脚汇总行，大轮结束时以同 Key 平滑收起。
      if (sIdx >= 1 && stage.hasStitchRow) {
        final st = _stateForStage(stage.stableId);
        final stageRunning = !stage.isSettledStage && activeTurn;
        final stageLiveStrip =
            _hasSeenActiveTurn &&
            (stageRunning ||
                st.cursorFadingOut ||
                st.stitchLandDelaysMs.isNotEmpty);
        final stageShowCursor = stageRunning || st.cursorFadingOut;
        final stitchWrapKey = 'stage-stitch-wrap-${stage.stableId}';
        mountedRollingKeys.add(stitchWrapKey);
        children.add(
          QiaoyueCollapsible.rollingRow(
            key: ValueKey(stitchWrapKey),
            expanded: true,
            maintainState: true,
            collapseDelay: Duration.zero,
            builder: (context) => TurnStitchRow.stage(
              key: st.stitchRowKey,
              toggleKey: ValueKey(
                'turn-stitch-toggle-stage-${stage.stageIndex}',
              ),
              stage: stage,
              running: stageRunning,
              stopped: false,
              failed: false,
              expanded: stageExpanded,
              onToggle: () => _toggleStageExpanded(
                stage.stableId,
                anchorKey: st.stitchRowKey,
              ),
              animateEntrance: stageLiveStrip,
              stitchLandDelaysMs: st.stitchLandDelaysMs,
              stitchKeyFor: stageLiveStrip ? st.keyForStitch : null,
              stripKey: st.stripKey,
              cursorKey: st.cursorKey,
              cursorNudge: st.cursorNudge,
              showCursor: stageShowCursor,
              cursorFadingOut: st.cursorFadingOut,
              cursorFadeDelayMs: st.cursorFadeDelayMs,
              onCursorFadeComplete: () =>
                  _onStageCursorFadeComplete(stage.stableId),
              onStitchSettled: (stitchId) =>
                  _onStageStitchSettled(stage.stableId, stitchId),
            ),
          ),
        );
      }

      final stageHistorySteps = <ChoreographyRow>[];
      final stageWindowSteps = <ChoreographyRow>[];
      for (final step in stage.steps) {
        if (step.folded) {
          if (_animatingFoldIds.contains(step.stableId)) {
            stageWindowSteps.add(step);
          } else {
            stageHistorySteps.add(step);
          }
        } else {
          stageWindowSteps.add(step);
        }
      }

      if (stageHistorySteps.isNotEmpty) {
        children.add(
          QiaoyueCollapsible.rollingPanel(
            key: ValueKey('stage-history-${stage.stableId}'),
            expanded: stageExpanded,
            maintainState: false,
            builder: (context) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final step in stageHistorySteps)
                  _buildStepWidget(
                    context,
                    row: step,
                    choreography: choreography,
                    activeTurn: false,
                    isEvicting: false,
                    reduced: reduced,
                    hasProviderScope: hasProviderScope,
                  ),
              ],
            ),
          ),
        );
      }

      for (final step in stageWindowSteps) {
        final rowKey = 'step-wrap-${step.stableId}';
        mountedRollingKeys.add(rowKey);
        children.add(
          QiaoyueCollapsible.rollingRow(
            key: ValueKey(rowKey),
            expanded: !step.folded,
            maintainState: !step.folded,
            notifyIfMountedCollapsed: step.folded,
            collapseDelay:
                step.folded && _collapsedAtFoldIds.contains(step.stableId)
                ? Duration.zero
                : AppMotion.rollingRowCollapseDelay,
            onCollapsed: () => _finishFoldAnimation(step.stableId),
            builder: (context) => KeyedSubtree(
              key: _keyForStep(step.stableId),
              child: _buildStepWidget(
                context,
                row: step,
                choreography: choreography,
                activeTurn: activeTurn,
                isEvicting: step.folded,
                reduced: reduced,
                hasProviderScope: hasProviderScope,
              ),
            ),
          ),
        );
      }

      // 非末段的正文在大轮完全结束前以完整 Markdown 外露展示；末段正文留给外层 `_finalAnswerAnchorKey`。
      if (!isLastStage && stage.hasText) {
        final textWrapKey = 'stage-text-wrap-${stage.stableId}';
        mountedRollingKeys.add(textWrapKey);
        children.add(
          QiaoyueCollapsible.rollingRow(
            key: ValueKey(textWrapKey),
            expanded: true,
            maintainState: true,
            collapseDelay: Duration.zero,
            builder: (context) => TurnStageTextRow(
              stageId: stage.stableId,
              text: stage.text!,
              topLine: stage.textTopLine,
              bottomLine: stage.textBottomLine,
              streaming: stage.textStreaming,
              // 阶段正文在进入下一工具段前已位于末段阅读位，转入历史段包装时禁播入场淡入以避免闪烁。
              animateEntrance: false,
            ),
          ),
        );
      }
    }
    return children;
  }

  /// 构建大轮完全结束合拢期的一条退场动画项（与活跃期共用稳定 Key，起手即动平滑收起）。
  Widget _buildEvictingItemWidget(
    BuildContext context, {
    required TurnEvictingItem item,
    required TurnChoreography choreography,
    required bool reduced,
    required bool hasProviderScope,
  }) {
    return QiaoyueCollapsible.rollingRow(
      key: ValueKey(item.evictKey),
      expanded: false,
      maintainState: false,
      notifyIfMountedCollapsed: true,
      collapseDelay: item.collapseDelay,
      onCollapsed: () => _finishEvictingItem(item.evictKey),
      builder: (context) => switch (item) {
        EvictingStageTextItem() => TurnStageTextRow(
          stageId: item.stageId,
          text: item.text,
          topLine: item.topLine,
          bottomLine: item.bottomLine,
        ),
        EvictingStageStitchItem() => TurnStitchRow.stage(
          toggleKey: ValueKey(
            'turn-stitch-toggle-evict-${item.stage.stageIndex}',
          ),
          stage: item.stage,
          running: false,
          stopped: false,
          failed: false,
          expanded: false,
          onToggle: () {},
          animateEntrance: false,
          hideStitches: true,
        ),
        EvictingStepItem() => _buildStepWidget(
          context,
          row: item.step,
          choreography: choreography,
          activeTurn: false,
          isEvicting: true,
          reduced: reduced,
          hasProviderScope: hasProviderScope,
        ),
      },
    );
  }

  Widget _buildStepWidget(
    BuildContext context, {
    required ChoreographyRow row,
    required TurnChoreography choreography,
    required bool activeTurn,
    required bool isEvicting,
    required bool reduced,
    required bool hasProviderScope,
  }) {
    final isInActiveWindow = activeTurn && !row.folded;
    final isPinned = isInActiveWindow && _pinnedSteps.contains(row.index);
    final canPin = isInActiveWindow && !row.isActive;
    final hideKnot = isEvicting && !reduced;
    final animateRow = isInActiveWindow;

    return switch (row) {
      ThinkingChoreographyRow() => ProcessThinkingRow(
        key: ValueKey(row.stableId),
        row: row,
        inWindow: isInActiveWindow,
        pinned: isPinned,
        hideKnot: hideKnot,
        onTogglePin: canPin
            ? () => _togglePinStep(row.index, row.stableId, choreography)
            : null,
        animateEntrance: animateRow,
      ),
      NarrationChoreographyRow() => ProcessNarrationRow(
        key: ValueKey(row.stableId),
        row: row,
        inWindow: isInActiveWindow,
        pinned: isPinned,
        onTogglePin: canPin
            ? () => _togglePinStep(row.index, row.stableId, choreography)
            : null,
        animateEntrance: animateRow,
      ),
      ClusterChoreographyRow() => InspectClusterRow(
        key: ValueKey(row.stableId),
        row: row,
        attachments: widget.attachments,
        inWindow: isInActiveWindow,
        pinned: isPinned,
        hideKnot: hideKnot,
        onTogglePin: canPin
            ? () => _togglePinStep(row.index, row.stableId, choreography)
            : null,
        animateEntrance: animateRow,
      ),
      ToolChoreographyRow() => _buildToolStepRow(
        row: row,
        choreography: choreography,
        isInActiveWindow: isInActiveWindow,
        isEvicting: isEvicting,
        isPinned: isPinned,
        canPin: canPin,
        hideKnot: hideKnot,
        animateRow: animateRow,
        hasProviderScope: hasProviderScope,
      ),
      IncompleteToolChoreographyRow() => IncompleteToolCallRow(
        key: ValueKey(row.stableId),
        part: row.part,
        topLine: row.topLine,
        bottomLine: row.bottomLine,
        activeTurn: animateRow,
        hideKnot: hideKnot,
      ),
      NativeWebSearchChoreographyRow() => _buildNativeSearchStepRow(
        row: row,
        choreography: choreography,
        isInActiveWindow: isInActiveWindow,
        isEvicting: isEvicting,
        isPinned: isPinned,
        canPin: canPin,
        hideKnot: hideKnot,
        animateRow: animateRow,
      ),
    };
  }

  Widget _buildNativeSearchStepRow({
    required NativeWebSearchChoreographyRow row,
    required TurnChoreography choreography,
    required bool isInActiveWindow,
    required bool isEvicting,
    required bool isPinned,
    required bool canPin,
    required bool hideKnot,
    required bool animateRow,
  }) {
    final displayMode = isEvicting
        ? ToolCardDisplayMode.windowClosing
        : isInActiveWindow
        ? (isPinned
              ? ToolCardDisplayMode.windowPinned
              : row.windowCollapsed
              ? ToolCardDisplayMode.windowCollapsed
              : ToolCardDisplayMode.windowPreview)
        : ToolCardDisplayMode.standalone;
    final onTogglePin = canPin
        ? () => _togglePinStep(row.index, row.stableId, choreography)
        : null;
    final isSearching = row.isActive;
    final knot = isSearching
        ? QiaoyueKnotKind.toolRunning
        : row.isFailed
        ? QiaoyueKnotKind.toolFailed
        : isPinned
        ? QiaoyueKnotKind.toolDoneActive
        : QiaoyueKnotKind.toolDone;

    return QiaoyueThreadRow(
      key: ValueKey(row.stableId),
      topLine: isSearching ? QiaoyueLineTone.accent : row.topLine,
      bottomLine: row.bottomLine,
      knot: knot,
      knotY: NativeWebSearchCard.knotYFor(
        isSearching: isSearching,
        hasBodyContent: NativeWebSearchCard.hasBodyContentFor(
          row.snapshot,
          isSearching: isSearching,
        ),
        displayMode: displayMode,
      ),
      hideKnot: hideKnot,
      animateEntrance: animateRow,
      child: NativeWebSearchCard(
        snapshot: row.snapshot,
        retrievedAt: widget.message.createdAt,
        isActive: isSearching,
        displayMode: displayMode,
        onTogglePinned: onTogglePin,
      ),
    );
  }

  Widget _buildToolStepRow({
    required ToolChoreographyRow row,
    required TurnChoreography choreography,
    required bool isInActiveWindow,
    required bool isEvicting,
    required bool isPinned,
    required bool canPin,
    required bool hideKnot,
    required bool animateRow,
    required bool hasProviderScope,
  }) {
    final displayMode = isEvicting
        ? ToolCardDisplayMode.windowClosing
        : isInActiveWindow
        ? (isPinned
              ? ToolCardDisplayMode.windowPinned
              : row.windowCollapsed
              ? ToolCardDisplayMode.windowCollapsed
              : ToolCardDisplayMode.windowPreview)
        : ToolCardDisplayMode.standalone;
    final onTogglePin = canPin
        ? () => _togglePinStep(row.index, row.stableId, choreography)
        : null;

    if (!hasProviderScope && row.record != null) {
      return _buildStandaloneToolRow(
        row: row,
        record: row.record!,
        activeTurn: animateRow,
        displayMode: displayMode,
        pinned: isPinned,
        hideKnot: hideKnot,
        onTogglePinned: onTogglePin,
      );
    }

    return ToolCallCard(
      key: ValueKey(row.stableId),
      grouped: true,
      showThreadRail: true,
      topLine: row.topLine,
      bottomLine: row.bottomLine,
      activeTurn: animateRow,
      conversationId: widget.message.conversationId,
      toolCallId: row.toolCallId,
      attachments: widget.attachments,
      initialRecord: row.record,
      initialStreaming: row.streaming,
      compactWhileRunning: row.compactWhileRunning,
      displayMode: displayMode,
      pinned: isPinned,
      hideKnot: hideKnot,
      onTogglePinned: onTogglePin,
    );
  }

  Widget _buildStandaloneToolRow({
    required ToolChoreographyRow row,
    required ToolCallRecord record,
    required bool activeTurn,
    required ToolCardDisplayMode displayMode,
    required bool pinned,
    required bool hideKnot,
    required VoidCallback? onTogglePinned,
  }) {
    final awaitingQuestion =
        record.toolName == AskQuestionTool.toolName &&
        record.status == ToolCallStatus.executing;
    final knot = awaitingQuestion
        ? QiaoyueKnotKind.toolConfirming
        : switch (record.status) {
            ToolCallStatus.awaitingConfirmation =>
              QiaoyueKnotKind.toolConfirming,
            ToolCallStatus.executing ||
            ToolCallStatus.prepared => QiaoyueKnotKind.toolRunning,
            ToolCallStatus.failed => QiaoyueKnotKind.toolFailed,
            ToolCallStatus.rejected ||
            ToolCallStatus.cancelled => QiaoyueKnotKind.toolMuted,
            ToolCallStatus.succeeded =>
              pinned
                  ? QiaoyueKnotKind.toolDoneActive
                  : QiaoyueKnotKind.toolDone,
          };
    return QiaoyueThreadRow(
      key: ValueKey(row.stableId),
      topLine: row.topLine,
      bottomLine: row.bottomLine,
      knot: knot,
      knotY: ToolCallCard.knotYFor(
        status: record.status,
        displayMode: displayMode,
        compactWhileRunning: row.compactWhileRunning,
      ),
      hideKnot: hideKnot,
      animateEntrance: activeTurn,
      child: ToolCard(
        record: record,
        grouped: true,
        compactWhileRunning: row.compactWhileRunning,
        displayMode: displayMode,
        onTogglePinned: onTogglePinned,
        artifacts: [
          for (final id in record.artifacts)
            if (widget.attachments[id] != null) widget.attachments[id]!,
        ],
        conversationAttachments: widget.attachments,
        onOpenArtifact: (attachment) => showToolArtifact(context, attachment),
        onOpenImage: (attachment, tag) =>
            showToolArtifact(context, attachment, heroTag: tag),
        onOpenGallery: (images, index, vm) => showToolArtifactGallery(
          context,
          images,
          initialIndex: index,
          viewModel: vm,
        ),
      ),
    );
  }

  List<Widget> _buildChoreographedFinalRows({
    required ChatMessage message,
    required TurnChoreography choreography,
    required QiaoyueColors qy,
    required bool activeTurn,
    required bool isError,
    required bool hasBelowFinalAnswer,
    required bool showAwaitingBgRow,
  }) {
    final rawSegments = splitMessageContentSegments(message);
    var effectiveEnd = rawSegments.length;
    while (effectiveEnd > 0) {
      final tail = rawSegments[effectiveEnd - 1];
      if (tail is MessageNativeSearchSegment &&
          !(activeTurn && tail.snapshot.isSearching)) {
        effectiveEnd--;
      } else {
        break;
      }
    }
    final segments = effectiveEnd == rawSegments.length
        ? rawSegments
        : rawSegments.sublist(0, effectiveEnd);
    final lastNonFinalIdx = segments.lastIndexWhere(
      (s) =>
          s is! MessageTextSegment &&
          s is! MessageGeneratedUiSegment &&
          s is! MessageWritingBlockSegment,
    );
    final trailing = lastNonFinalIdx < 0
        ? segments
        : segments.sublist(lastNonFinalIdx + 1);
    final hasRichBlocksInTrailing = trailing.any(
      (s) => s is MessageGeneratedUiSegment || s is MessageWritingBlockSegment,
    );

    final tailBottomLine =
        (hasBelowFinalAnswer ||
            (activeTurn && choreography.finalAnswerStreaming))
        ? (isError
              ? QiaoyueLineTone.dashed
              : (activeTurn && choreography.finalAnswerStreaming) ||
                    showAwaitingBgRow
              ? QiaoyueLineTone.accent
              : choreography.finalAnswerBottomLine)
        : QiaoyueLineTone.none;

    if (!hasRichBlocksInTrailing) {
      if (!choreography.hasFinalAnswer) return const [];
      return [
        KeyedSubtree(
          key: _finalAnswerAnchorKey,
          child: QiaoyueThreadRow(
            key: const ValueKey('turn-final-answer-row'),
            topLine: choreography.finalAnswerTopLine,
            bottomLine: tailBottomLine,
            knot: QiaoyueKnotKind.none,
            animateEntrance: activeTurn,
            growHeightOnEntrance: false,
            slideContentOnEntrance: false,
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
        ),
      ];
    }

    final rows = <Widget>[];
    for (var i = 0; i < trailing.length; i++) {
      final seg = trailing[i];
      final isFirst = i == 0;
      final isLast = i == trailing.length - 1;
      final topLine = isFirst
          ? choreography.finalAnswerTopLine
          : QiaoyueLineTone.thread;
      final bottomLine = isLast ? tailBottomLine : QiaoyueLineTone.thread;
      Widget row;
      if (seg is MessageGeneratedUiSegment) {
        row = GenerativeUiRailRow(
          part: seg.part,
          conversationId: message.conversationId,
          messageId: message.id,
          topLine: topLine,
          bottomLine: bottomLine,
          animateEntrance: activeTurn,
        );
      } else if (seg is MessageWritingBlockSegment) {
        row = WritingBlockRailRow(
          part: seg.part,
          conversationId: message.conversationId,
          messageId: message.id,
          topLine: topLine,
          bottomLine: bottomLine,
          animateEntrance: activeTurn,
        );
      } else if (seg is MessageTextSegment) {
        row = QiaoyueThreadRow(
          key: ValueKey('turn-final-text-$i'),
          topLine: topLine,
          bottomLine: bottomLine,
          knot: QiaoyueKnotKind.none,
          animateEntrance: activeTurn,
          growHeightOnEntrance: false,
          slideContentOnEntrance: false,
          child: ChatSelectionArea(
            child: Padding(
              padding: const EdgeInsets.only(top: 6, bottom: 4),
              child: ChatMarkdown(
                text: seg.text,
                textColor: qy.ink,
                streaming: choreography.finalAnswerStreaming && isLast,
              ),
            ),
          ),
        );
      } else {
        continue;
      }
      if (isFirst) {
        row = KeyedSubtree(key: _finalAnswerAnchorKey, child: row);
      }
      rows.add(row);
    }
    return rows;
  }

  Widget _buildPureAnswerBody(
    BuildContext context, {
    required QiaoyueColors qy,
    required TurnChoreography choreography,
    required bool activeTurn,
    required bool streaming,
    required bool isError,
    required bool isStopped,
    required bool canFork,
    required bool showEndActions,
    required TurnRunTiming? timing,
    required String copyableText,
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
    final firstTextIdx = blocks.indexWhere((b) => b is MessageTextSegment);
    final hasPureText = firstTextIdx >= 0;
    final preTextGroupKeys = <Key>[
      if (hasPureText)
        for (var i = 0; i < firstTextIdx; i++)
          if (blocks[i] case final MessageActivityGroupSpec group)
            group.groupKey,
    ];
    _heightMeasure.purePreTextGroupKeys = preTextGroupKeys;

    Widget buildPureBlock(int i) {
      final block = blocks[i];
      if (block case final MessageTextSegment segment) {
        return QiaoyueThreadRow(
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
          growHeightOnEntrance: false,
          slideContentOnEntrance: false,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: ChatMarkdown(
              text: segment.text,
              key: i == 0 && segments.first is MessageTextSegment
                  ? const ValueKey('message-markdown')
                  : null,
              textColor: qy.ink,
              streaming: streaming,
            ),
          ),
        );
      }
      if (block case final MessageGeneratedUiSegment segment) {
        return GenerativeUiRailRow(
          part: segment.part,
          conversationId: message.conversationId,
          messageId: message.id,
          topLine: QiaoyueLineTone.thread,
          bottomLine: _lineAfterBlock(
            index: i,
            total: blocks.length,
            isError: isError,
            streaming: showStreamingTail,
            showEndActions: showEndActions,
          ),
          animateEntrance: activeTurn,
        );
      }
      if (block case final MessageWritingBlockSegment segment) {
        return WritingBlockRailRow(
          part: segment.part,
          conversationId: message.conversationId,
          messageId: message.id,
          topLine: QiaoyueLineTone.thread,
          bottomLine: _lineAfterBlock(
            index: i,
            total: blocks.length,
            isError: isError,
            streaming: showStreamingTail,
            showEndActions: showEndActions,
          ),
          animateEntrance: activeTurn,
        );
      }
      final group = block as MessageActivityGroupSpec;
      final groupKey = group.groupKey;
      // 始终用同一探针包裹活动组并沿用 groupKey，保证块顺序变化或首段正文到来时思考面板状态零丢失。
      return _TurnHeightProbe(
        key: groupKey,
        onMeasured: (height) =>
            _heightMeasure.pureGroupHeights[groupKey] = height,
        child: _buildActivityGroupWidget(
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
      );
    }

    return SizeChangedLayoutNotifier(
      child: Semantics(
        customSemanticsActions: copyableText.trim().isEmpty
            ? null
            : {
                CustomSemanticsAction(label: '复制消息'): () =>
                    copyContentText(context, copyableText),
              },
        child: NotificationListener<ContentExpansionNotification>(
          onNotification: (_) {
            if (!_pureManualExpansion && mounted) {
              setState(() => _pureManualExpansion = true);
            }
            return false;
          },
          child: _TurnBubbleAnchorReporter(
            tracker: _scope?.processAnchorTracker,
            enabled: widget.trackProcessAnchor,
            turnId: message.id,
            readProcessHeight: _readPureProcessHeight,
            hasFinalAnswer: hasPureText,
            suppressAutoAnchor: _pureManualExpansion,
            child: _SearchJumpHighlight(
              highlighted: widget.highlighted,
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
                    _TurnHeightProbe(
                      onMeasured: _onMeasuredPureHeaderHeight,
                      child: TurnHeaderRow(
                        label: message.modelLabel ?? '相月',
                        activeTurn: activeTurn,
                        isError: message.status == MessageStatus.failed,
                        isStopped: isStopped,
                        stepCount: segments
                            .whereType<MessageThinkingSegment>()
                            .length,
                        startedAt: timing?.createdAt ?? message.createdAt,
                        totalDuration: choreography.totalDuration,
                        bottomLine: headerBottomLine,
                        animateEntrance: activeTurn,
                      ),
                    ),
                    ChatSelectionArea(
                      child: KeyedSubtree(
                        key: const ValueKey('message-body'),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (var i = 0; i < blocks.length; i++)
                              buildPureBlock(i),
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
                        child: FailedReplyCard(
                          reason: FailedReplyCard.defaultReason,
                          onRetry: widget.canRegenerate
                              ? (widget.onRetryFailure ?? widget.onRegenerate)
                              : null,
                          showSwitchModel: true,
                          animate: true,
                          selectableReason: false,
                          margin: const EdgeInsets.symmetric(vertical: 6),
                        ),
                      ),
                    if (showStreamingTail)
                      QiaoyueThreadRow(
                        key: const ValueKey('pure-streaming-tail-row'),
                        topLine: QiaoyueLineTone.accent,
                        bottomLine: QiaoyueLineTone.none,
                        knot: QiaoyueKnotKind.none,
                        animateEntrance: true,
                        growHeightOnEntrance: false,
                        slideContentOnEntrance: false,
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
                          messageId: message.id,
                          copyText: copyableText,
                          canRegenerate: widget.canRegenerate,
                          onRegenerate: widget.onRegenerate,
                          onFork: canFork
                              ? () => widget.onFork!(
                                  widget.branchInfo!.branchTailMessageId,
                                )
                              : null,
                          branchInfo: widget.branchInfo,
                          disableBranchSwitch:
                              widget.disableBranchSwitch || activeTurn,
                          onSwitchBranch: widget.onSwitchBranch,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _onMeasuredProcessHeight(double height) {
    _heightMeasure.processHeight = height;
  }

  void _onMeasuredPureHeaderHeight(double height) {
    _heightMeasure.pureHeaderHeight = height;
  }

  double _readToolProcessHeight() =>
      AppSpacing.s + _heightMeasure.processHeight;

  double _readPureProcessHeight() {
    var total = AppSpacing.s + _heightMeasure.pureHeaderHeight;
    for (final key in _heightMeasure.purePreTextGroupKeys) {
      total += _heightMeasure.pureGroupHeights[key] ?? 0.0;
    }
    return total;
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

/// 助手消息统一 Sliver 虚拟化头部切片（流式与完成态共用同一组件与稳定 Key）。
class MessageHeaderSlice extends StatelessWidget {
  const MessageHeaderSlice({
    required this.message,
    this.activeTurn = false,
    this.stepCount = 0,
    this.bottomLine = QiaoyueLineTone.thread,
    this.highlighted = false,
    super.key,
  });

  final ChatMessage message;
  final bool activeTurn;
  final int stepCount;
  final QiaoyueLineTone bottomLine;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    return _SearchJumpHighlight(
      highlighted: highlighted,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(0, AppSpacing.s, AppSpacing.page, 0),
        child: TurnHeaderRow(
          label: message.modelLabel ?? '相月',
          activeTurn: activeTurn,
          isError: message.status == MessageStatus.failed,
          isStopped: message.status == MessageStatus.cancelled,
          stepCount: stepCount,
          startedAt: message.createdAt,
          totalDuration: message.thinkingDurationMs == null
              ? null
              : Duration(milliseconds: message.thinkingDurationMs!),
          bottomLine: bottomLine,
        ),
      ),
    );
  }
}

/// 助手消息单块 Markdown 虚拟化切片：直接消费 Rust 预解析的 [RenderBlock]（零重解析）。
class MessageMarkdownSlice extends StatelessWidget {
  const MessageMarkdownSlice({
    required this.text,
    this.block,
    this.streaming = false,
    this.footnotesById = const {},
    this.topLine = QiaoyueLineTone.thread,
    this.bottomLine = QiaoyueLineTone.thread,
    this.addBottomGap = false,
    this.isFirstSlice = false,
    this.isFirstMarkdown = false,
    this.highlighted = false,
    super.key,
  });

  final String text;
  final RenderBlock? block;
  final bool streaming;
  final Map<String, FootnoteEntryIR> footnotesById;
  final QiaoyueLineTone topLine;
  final QiaoyueLineTone bottomLine;
  final bool addBottomGap;
  final bool isFirstSlice;
  final bool isFirstMarkdown;
  final bool highlighted;

  String get searchableText => block?.plainText ?? text;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final Widget body = block != null
        ? ChatMarkdownBlockView(
            key: isFirstMarkdown ? const ValueKey('message-markdown') : null,
            block: block!,
            streaming: streaming,
            textColor: qy.ink,
            footnotesById: footnotesById,
          )
        : ChatMarkdown(
            key: isFirstMarkdown ? const ValueKey('message-markdown') : null,
            text: text,
            streaming: streaming,
            textColor: qy.ink,
          );
    final hasSelectionAncestor = SelectionContainer.maybeOf(context) != null;
    final selectable = hasSelectionAncestor
        ? body
        : ChatSelectionArea(child: body);

    return _SearchJumpHighlight(
      highlighted: highlighted,
      child: Padding(
        padding: const EdgeInsets.only(right: AppSpacing.page),
        child: QiaoyueThreadRow(
          topLine: topLine,
          bottomLine: bottomLine,
          knot: QiaoyueKnotKind.none,
          child: Padding(
            padding: EdgeInsets.only(
              top: isFirstSlice ? 5 : 0,
              bottom: addBottomGap ? ChatMarkdown.blockGap : 5,
            ),
            child: selectable,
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

/// 助手消息底部操作 / 流式生成尾标切片。
class MessageFooterSlice extends StatelessWidget {
  const MessageFooterSlice({
    required this.message,
    required this.canRegenerate,
    this.isRunning = false,
    this.showStreamingCursor = false,
    this.onRegenerate,
    this.branchInfo,
    this.onSwitchBranch,
    this.onFork,
    this.disableBranchSwitch = false,
    super.key,
  });

  final ChatMessage message;
  final bool canRegenerate;
  final bool isRunning;
  final bool showStreamingCursor;
  final Future<void> Function()? onRegenerate;
  final MessageBranchInfo? branchInfo;
  final void Function(MessageBranchInfo info, String targetRootId)?
  onSwitchBranch;
  final Future<void> Function(String tailMessageId)? onFork;
  final bool disableBranchSwitch;

  @override
  Widget build(BuildContext context) {
    if (isRunning) {
      if (!showStreamingCursor) return const SizedBox.shrink();
      final qy = context.qy;
      return Padding(
        padding: const EdgeInsets.fromLTRB(0, 0, AppSpacing.page, AppSpacing.s),
        child: QiaoyueThreadRow(
          key: const ValueKey('turn-streaming-tail-row'),
          topLine: QiaoyueLineTone.accent,
          bottomLine: QiaoyueLineTone.none,
          knot: QiaoyueKnotKind.none,
          animateEntrance: false,
          growHeightOnEntrance: false,
          slideContentOnEntrance: false,
          child: Align(
            key: const ValueKey('generation-cursor'),
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(top: 4),
              child: _GenerationCursor(color: qy.accent),
            ),
          ),
        ),
      );
    }

    final copyText = messageHasText(message) ? message.text : '';
    final canFork = onFork != null && (branchInfo?.canFork ?? false);
    final hasBranchSwitcher = branchInfo?.hasSiblings ?? false;
    if (copyText.trim().isEmpty &&
        !canRegenerate &&
        !canFork &&
        !hasBranchSwitcher) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 0, AppSpacing.page, AppSpacing.s),
      child: QiaoyueThreadRow(
        topLine: QiaoyueLineTone.thread,
        bottomLine: QiaoyueLineTone.none,
        knot: QiaoyueKnotKind.endDone,
        knotY: 20,
        contentStart: AppSpacing.turnEndStart,
        child: _AssistantActionBar(
          messageId: message.id,
          copyText: copyText,
          canRegenerate: canRegenerate,
          onRegenerate: onRegenerate,
          onFork: canFork
              ? () => onFork!(branchInfo!.branchTailMessageId)
              : null,
          branchInfo: branchInfo,
          disableBranchSwitch: disableBranchSwitch,
          onSwitchBranch: onSwitchBranch,
        ),
      ),
    );
  }
}

/// 全文搜索命中定位时的短暂茜晕底色提示，遵循减少动画偏好且退场起手即淡。
class _SearchJumpHighlight extends StatelessWidget {
  const _SearchJumpHighlight({required this.highlighted, required this.child});

  final bool highlighted;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final reduced = AppMotion.reduce(context);
    return AnimatedContainer(
      duration: reduced ? Duration.zero : AppMotion.colorTransition,
      curve: Curves.easeOut,
      decoration: BoxDecoration(
        color: highlighted ? qy.halo : Colors.transparent,
        borderRadius: AppRadius.cardAll,
      ),
      child: child,
    );
  }
}

class _AssistantActionBar extends StatefulWidget {
  const _AssistantActionBar({
    required this.messageId,
    required this.copyText,
    required this.canRegenerate,
    required this.onRegenerate,
    this.onFork,
    this.branchInfo,
    this.disableBranchSwitch = false,
    this.onSwitchBranch,
  });

  final String messageId;
  final String copyText;
  final bool canRegenerate;
  final Future<void> Function()? onRegenerate;
  final Future<void> Function()? onFork;
  final MessageBranchInfo? branchInfo;
  final bool disableBranchSwitch;
  final void Function(MessageBranchInfo info, String targetRootId)?
  onSwitchBranch;

  @override
  State<_AssistantActionBar> createState() => _AssistantActionBarState();
}

class _AssistantActionBarState extends State<_AssistantActionBar> {
  bool _forking = false;

  Future<void> _handleFork() async {
    final onFork = widget.onFork;
    if (_forking || onFork == null) return;
    setState(() => _forking = true);
    try {
      await onFork();
    } finally {
      if (mounted) setState(() => _forking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasCopy = widget.copyText.trim().isNotEmpty;
    final info = widget.branchInfo;
    final hasBranchSwitcher = info?.hasSiblings ?? false;
    final hasFork = widget.onFork != null;
    if (!hasCopy && !widget.canRegenerate && !hasFork && !hasBranchSwitcher) {
      return const SizedBox.shrink();
    }
    return ContentToolbox(
      text: hasCopy ? widget.copyText : null,
      onFork: hasFork ? _handleFork : null,
      forkMessageId: widget.messageId,
      forkBusy: _forking,
      onRegenerate: widget.canRegenerate ? widget.onRegenerate : null,
      trailing: hasBranchSwitcher
          ? BranchSwitcher(
              branchInfo: info!,
              onSwitchToRoot: widget.onSwitchBranch == null
                  ? null
                  : (rootId) => widget.onSwitchBranch!(info, rootId),
              disabled: widget.disableBranchSwitch || _forking,
            )
          : null,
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

class _TurnHeightMeasureBox {
  double processHeight = 0.0;
  double pureHeaderHeight = 0.0;
  List<Key> purePreTextGroupKeys = const [];
  final Map<Key, double> pureGroupHeights = <Key, double>{};

  void reset() {
    processHeight = 0.0;
    pureHeaderHeight = 0.0;
    purePreTextGroupKeys = const [];
    pureGroupHeights.clear();
  }
}

/// 零重建同步采集子树布局高度的渲染探针。
class _TurnHeightProbe extends SingleChildRenderObjectWidget {
  const _TurnHeightProbe({
    required this.onMeasured,
    required super.child,
    super.key,
  });

  final ValueChanged<double> onMeasured;

  @override
  _RenderTurnHeightProbe createRenderObject(BuildContext context) =>
      _RenderTurnHeightProbe(onMeasured);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderTurnHeightProbe renderObject,
  ) {
    renderObject.onMeasured = onMeasured;
  }
}

class _RenderTurnHeightProbe extends RenderProxyBox {
  _RenderTurnHeightProbe(this.onMeasured);

  ValueChanged<double> onMeasured;

  @override
  void performLayout() {
    super.performLayout();
    onMeasured(size.height);
  }
}

/// 在布局阶段把末条助手气泡的过程区高度与总高度同步回报给 [TurnProcessAnchorTracker]。
class _TurnBubbleAnchorReporter extends SingleChildRenderObjectWidget {
  const _TurnBubbleAnchorReporter({
    required this.tracker,
    required this.enabled,
    required this.turnId,
    required this.readProcessHeight,
    required this.hasFinalAnswer,
    required this.suppressAutoAnchor,
    required super.child,
  });

  final TurnProcessAnchorTracker? tracker;
  final bool enabled;
  final String turnId;
  final double Function() readProcessHeight;
  final bool hasFinalAnswer;
  final bool suppressAutoAnchor;

  @override
  _RenderTurnBubbleAnchorReporter createRenderObject(BuildContext context) =>
      _RenderTurnBubbleAnchorReporter(
        tracker,
        enabled,
        turnId,
        readProcessHeight,
        hasFinalAnswer,
        suppressAutoAnchor,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderTurnBubbleAnchorReporter renderObject,
  ) {
    renderObject.updateConfig(
      tracker: tracker,
      enabled: enabled,
      turnId: turnId,
      readProcessHeight: readProcessHeight,
      hasFinalAnswer: hasFinalAnswer,
      suppressAutoAnchor: suppressAutoAnchor,
    );
  }
}

class _RenderTurnBubbleAnchorReporter extends RenderProxyBox {
  _RenderTurnBubbleAnchorReporter(
    this._tracker,
    this._enabled,
    this._turnId,
    this._readProcessHeight,
    this._hasFinalAnswer,
    this._suppressAutoAnchor,
  );

  TurnProcessAnchorTracker? _tracker;
  bool _enabled;
  String _turnId;
  double Function() _readProcessHeight;
  bool _hasFinalAnswer;
  bool _suppressAutoAnchor;

  void updateConfig({
    required TurnProcessAnchorTracker? tracker,
    required bool enabled,
    required String turnId,
    required double Function() readProcessHeight,
    required bool hasFinalAnswer,
    required bool suppressAutoAnchor,
  }) {
    final oldTracker = _tracker;
    final oldTurnId = _turnId;
    final wasEnabled = _enabled;
    final configChanged =
        !identical(oldTracker, tracker) ||
        wasEnabled != enabled ||
        oldTurnId != turnId ||
        _hasFinalAnswer != hasFinalAnswer ||
        _suppressAutoAnchor != suppressAutoAnchor;

    if (wasEnabled &&
        (!enabled || oldTurnId != turnId || !identical(oldTracker, tracker))) {
      oldTracker?.detachTurn(oldTurnId);
    }

    _tracker = tracker;
    _enabled = enabled;
    _turnId = turnId;
    _readProcessHeight = readProcessHeight;
    _hasFinalAnswer = hasFinalAnswer;
    _suppressAutoAnchor = suppressAutoAnchor;

    if (configChanged) {
      markNeedsLayout();
    }
  }

  @override
  void performLayout() {
    super.performLayout();
    if (_enabled) {
      _tracker?.reportLayout(
        turnId: _turnId,
        processHeight: _readProcessHeight(),
        totalBubbleHeight: size.height,
        hasFinalAnswer: _hasFinalAnswer,
        suppressAutoAnchor: _suppressAutoAnchor,
      );
    }
  }

  @override
  void detach() {
    if (_enabled) {
      _tracker?.detachTurn(_turnId);
    }
    super.detach();
  }
}
