import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/theme/app_control_style.dart';
import '../../core/theme/app_motion.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_breathing_dots.dart';
import '../../core/widgets/content_expansion_notification.dart';
import '../../core/widgets/qiaoyue_motion.dart';
import '../../data/models/attachment.dart';
import '../../data/models/chat_message.dart';
import '../../data/models/message_part.dart';
import '../../data/models/tool_call_record.dart';
import '../../data/repositories/tool_call_repository.dart';
import '../content/content_toolbox.dart';
import '../tools/ask_question_tool.dart';
import '../tools/tool_card.dart';
import 'activity_card_group.dart';
import 'branch_switcher.dart';
import 'chat_controller.dart';
import 'chat_markdown.dart';
import 'chat_retry_message.dart';
import 'chat_retry_message_bubble.dart';
import 'chat_selection_area.dart';
import 'choreography_primitives.dart';
import 'model_picker_sheet.dart';
import 'qiaoyue_thread_rail.dart';
import 'rendering/block_ir.dart';
import 'streaming_tool_call.dart';
import 'streaming_tool_card.dart';
import 'system_message_bubble.dart';
import 'thinking_panel.dart';
import 'tool_call_card.dart';
import 'turn_bead_flight.dart';
import 'turn_choreography.dart';
import 'turn_choreography_providers.dart';
import 'turn_choreography_scope.dart';
import 'turn_section_widgets.dart';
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

/// 复制整条消息正文并展示统一提示。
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
/// - 助手消息：无气泡直落画布，左侧 26dp 丝线轨道贯通「抬头 → 针脚汇总 →
///   可折展阶段段落（旁白 / 思考三行窗 / 查阅聚合 / 工具卡）→ 最终回答 → 结尾操作栏」。
class MessageBubble extends StatelessWidget {
  const MessageBubble({
    required this.message,
    this.attachments = const {},
    this.onRegenerate,
    this.isRunning = false,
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
  final bool isRunning;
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
      message.role == ChatRole.assistant &&
      message.status != MessageStatus.streaming;

  bool get _isUser => message.role == ChatRole.user;

  @override
  Widget build(BuildContext context) {
    if (message case final ChatRetryMessage retryMessage) {
      return ChatRetryMessageBubble(message: retryMessage);
    }
    if (message.role == ChatRole.system) {
      return SystemMessageBubble(message: message);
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
      showFailure: showFailure,
      canRegenerate: canRegenerate,
      onRegenerate: onRegenerate,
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
    required this.showFailure,
    required this.canRegenerate,
    required this.onRegenerate,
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
  final bool showFailure;
  final bool canRegenerate;
  final Future<void> Function()? onRegenerate;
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
  final Map<String, int> _stitchLandDelaysMs = <String, int>{};
  final Map<String, GlobalKey> _stepKeys = <String, GlobalKey>{};
  final Map<String, GlobalKey> _stitchKeys = <String, GlobalKey>{};

  ChatTranscriptChoreographyScope? _scope;
  final _heightMeasure = _TurnHeightMeasureBox();
  bool _processExpanded = false;
  bool _collapsingManualProcess = false;
  bool _hasMountedHistoryPanel = false;
  bool _pureManualExpansion = false;
  bool _initializedFoldState = false;
  bool _hasSeenActiveTurn = false;
  bool _wasActiveTurn = false;
  int _prevFoldCount = 0;
  bool _cursorFadingOut = false;
  int _cursorFadeDelayMs = 0;
  int _lastBatchMaxLandMs = 0;

  // 编译视图模型缓存：避免动画完成裁剪或无关重建时重复编译整轮步骤。
  TurnChoreography? _cachedChoreography;
  ChatMessage? _cacheMsg;
  bool _cacheActive = false;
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
      _pinnedSteps.isNotEmpty ||
      _animatingFoldIds.isNotEmpty ||
      _cursorFadingOut;

  int get _earliestPinIndex =>
      _pinnedSteps.isEmpty ? -1 : _pinnedSteps.reduce(math.min);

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
    _stitchLandDelaysMs.clear();
    _stepKeys.clear();
    _stitchKeys.clear();
    _initializedFoldState = false;
    _hasSeenActiveTurn = false;
    _wasActiveTurn = false;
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

  void _finishFoldAnimation(String stableId) {
    if (!mounted) return;
    if (!_animatingFoldIds.remove(stableId)) return;
    _collapsedAtFoldIds.remove(stableId);
    _stepKeys.remove(stableId);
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

  void _onCursorFadeComplete() {
    if (!mounted || !_cursorFadingOut) return;
    setState(() {
      _cursorFadingOut = false;
      _stitchLandDelaysMs.clear();
      _stitchKeys.clear();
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
      isError: isError,
      isStopped: isStopped,
      showEndActions: showEndActions,
      windowSize: widget.windowSize,
      pinIndex: pinIndex,
      processExpanded: _processExpanded,
      records: records,
      streamingCalls: streamingCalls,
      runCreatedAt: timing?.createdAt,
      runFinishedAt: timing?.finishedAt,
    );

    _cachedChoreography = compiled;
    _cacheMsg = message;
    _cacheActive = activeTurn;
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

  /// 捕获本帧新折入针脚行的步骤，记录着陆时序、两拍退场集合与珠子飞行请求。
  void _syncFoldingAndBeads({
    required TurnChoreography choreography,
    required bool activeTurn,
    required bool reduced,
  }) {
    if (activeTurn) {
      _hasSeenActiveTurn = true;
      _cursorFadingOut = false;
    }

    final nextWindowCollapsedIds = <String>{
      for (final step in choreography.steps)
        if (!step.folded && step.windowCollapsed) step.stableId,
    };

    final fc = choreography.foldCount;
    if (!_initializedFoldState) {
      _initializedFoldState = true;
      _prevFoldCount = fc;
      _wasActiveTurn = activeTurn;
      _prevWindowCollapsedIds = nextWindowCollapsedIds;
      return;
    }

    if (fc < _prevFoldCount) {
      _prevFoldCount = fc;
      _animatingFoldIds.clear();
      _collapsedAtFoldIds.clear();
      _stitchLandDelaysMs.clear();
      _scope?.beadController.clearForTurn(widget.message.id);
    }

    final justFinished = _wasActiveTurn && !activeTurn;
    _wasActiveTurn = activeTurn;

    if (justFinished && _pinnedSteps.isNotEmpty) {
      _pinnedSteps.clear();
      final scope = _scope;
      final turnId = widget.message.id;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        scope?.onPinCleared(turnId, resumeFollow: false);
      });
    }

    var batchMaxLandMs = 0;
    if (fc > _prevFoldCount && _hasSeenActiveTurn) {
      final from = _prevFoldCount;
      final requests = <BeadSpawnRequest>[];
      var order = 0;
      final landBaseMs =
          (AppMotion.beadFlight.inMilliseconds * AppMotion.beadLandFraction)
              .round();
      final staggerMs = AppMotion.beadStagger.inMilliseconds;
      final headerFallback = _turnHeaderBottomRailGlobal();
      final gapIds = <String>{
        for (final s in choreography.foldedStitches)
          if (s.isGap) s.id,
      };

      for (var i = from; i < fc && i < choreography.steps.length; i++) {
        final step = choreography.steps[i];
        final wasCollapsed = _prevWindowCollapsedIds.contains(step.stableId);
        if (!reduced) {
          _animatingFoldIds.add(step.stableId);
          if (wasCollapsed) {
            _collapsedAtFoldIds.add(step.stableId);
          }
        } else {
          _stepKeys.remove(step.stableId);
        }

        if (reduced || step.stitches.isEmpty) continue;

        final knotCenter =
            _captureKnotGlobalCenter(step, wasCollapsed: wasCollapsed) ??
            headerFallback;
        final leadKind = step is ThinkingChoreographyRow
            ? BeadStartKind.think
            : BeadStartKind.diamond;

        for (var k = 0; k < step.stitches.length; k++) {
          final stitchId = 's-$i-$k';
          final landMs = order * staggerMs + landBaseMs;
          _stitchLandDelaysMs[stitchId] = landMs;
          if (k == 0 && gapIds.contains('gap-$i')) {
            _stitchLandDelaysMs['gap-$i'] = landMs;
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
                targetStitchKey: _keyForStitch(stitchId),
                fallbackStripKey: _stitchStripKey,
                fallbackCursorKey: _stitchCursorKey,
                headerKey: _turnHeaderKey,
                onLand: _onBeadLanded,
              ),
            );
          }
          order++;
        }
      }
      _prevFoldCount = fc;
      _lastBatchMaxLandMs = batchMaxLandMs;

      if (requests.isNotEmpty) {
        final scope = _scope;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          scope?.beadController.spawnBatch(requests, reduced: reduced);
        });
      }
    } else if (fc > _prevFoldCount) {
      _prevFoldCount = fc;
    }

    if (justFinished && _hasSeenActiveTurn) {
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
    _prevWindowCollapsedIds = nextWindowCollapsedIds;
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
      _ => 18.0,
    };
    final pos = ro.localToGlobal(Offset(12.0, knotY));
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
    final isError =
        widget.showFailure && message.status == MessageStatus.failed;
    final isStopped =
        message.status == MessageStatus.cancelled ||
        (timing?.isStopped ?? false);
    final streaming = message.status == MessageStatus.streaming;
    final activeTurn = widget.isRunning || streaming;
    final hasText = messageHasText(message);
    final hasCopyableText = message.parts.any(
      (part) => part is TextPart && part.text.trim().isNotEmpty,
    );
    final canFork =
        !widget.isRunning &&
        !streaming &&
        widget.onFork != null &&
        (widget.branchInfo?.canFork ?? false);
    final hasBranchSwitcher = widget.branchInfo?.hasSiblings ?? false;
    final showEndActions =
        !widget.isRunning &&
        !streaming &&
        (hasCopyableText ||
            widget.canRegenerate ||
            canFork ||
            hasBranchSwitcher);

    final choreography = _resolveChoreography(
      message: message,
      activeTurn: activeTurn,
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
      reduced: reduced,
    );

    final liveStrip = _hasSeenActiveTurn && (activeTurn || _cursorFadingOut);
    final showCursor =
        choreography.hasStitchRow && (activeTurn || _cursorFadingOut);

    // 区分已彻底收进针脚的历史前缀与当前窗口/正在两拍退场的步骤，保证活跃树规模恒为 O(W)。
    final historySteps = <ChoreographyRow>[];
    final windowAndEvictingSteps = <ChoreographyRow>[];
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

    final hasHistorySteps = historySteps.isNotEmpty;
    _hasMountedHistoryPanel = hasHistorySteps;
    if (!hasHistorySteps && _collapsingManualProcess) {
      _collapsingManualProcess = false;
    }

    final showCollapseButton =
        _processExpanded && !activeTurn && choreography.hasFoldedSteps;
    final hasBelowCollapse =
        choreography.hasFinalAnswer || isError || showEndActions;
    final hasBelowFinalAnswer = isError || showEndActions;

    final turnHeader = KeyedSubtree(
      key: _turnHeaderKey,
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
          QiaoyueCollapsible.rollingPanel(
            key: const ValueKey('turn-stitch-collapsible'),
            expanded: choreography.hasStitchRow,
            maintainState: false,
            builder: (context) => TurnStitchRow(
              key: _stitchRowKey,
              choreography: choreography,
              running: activeTurn,
              stopped: isStopped,
              failed: isError,
              expanded: _processExpanded,
              onToggle: _toggleProcessExpanded,
              animateEntrance: liveStrip,
              stitchLandDelaysMs: _stitchLandDelaysMs,
              stitchKeyFor: liveStrip ? _keyForStitch : null,
              stripKey: _stitchStripKey,
              cursorKey: _stitchCursorKey,
              cursorNudge: _cursorNudge,
              showCursor: showCursor,
              cursorFadingOut: _cursorFadingOut,
              cursorFadeDelayMs: _cursorFadeDelayMs,
              onCursorFadeComplete: _onCursorFadeComplete,
              onStitchSettled: _onStitchSettled,
            ),
          ),
        ],
      ),
    );

    final processSection = _TurnHeightProbe(
      onMeasured: _onMeasuredProcessHeight,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          turnHeader,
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
          for (final step in windowAndEvictingSteps)
            QiaoyueCollapsible.rollingRow(
              key: ValueKey('step-wrap-${step.stableId}'),
              expanded: !step.folded,
              maintainState: !step.folded,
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
            ),
          if (showCollapseButton)
            CollapseProcessRow(
              onCollapse: _collapseProcess,
              hasBelow: hasBelowCollapse,
            ),
        ],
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
          suppressAutoAnchor: _processExpanded || _collapsingManualProcess,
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
                  if (choreography.hasFinalAnswer)
                    KeyedSubtree(
                      key: _finalAnswerAnchorKey,
                      child: QiaoyueThreadRow(
                        key: const ValueKey('turn-final-answer-row'),
                        topLine: choreography.finalAnswerTopLine,
                        bottomLine:
                            (hasBelowFinalAnswer ||
                                (activeTurn &&
                                    choreography.finalAnswerStreaming))
                            ? (isError
                                  ? QiaoyueLineTone.dashed
                                  : activeTurn &&
                                        choreography.finalAnswerStreaming
                                  ? QiaoyueLineTone.accent
                                  : choreography.finalAnswerBottomLine)
                            : QiaoyueLineTone.none,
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
                        onRetry: widget.canRegenerate
                            ? widget.onRegenerate
                            : null,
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
    };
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
                        isError: isError,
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
                        child: _IncompleteReplyCard(
                          onRetry: widget.canRegenerate
                              ? widget.onRegenerate
                              : null,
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
          isError: false,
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
