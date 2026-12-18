import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import '../../../core/native/phase_core.dart';
import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/app_breathing_dots.dart';
import '../../../core/widgets/content_expansion_notification.dart';
import '../../../data/datasources/local/conversation_search_fts.dart';
import '../../../data/models/attachment.dart';
import '../../../data/models/chat_message.dart';
import '../../../data/models/message_part.dart';
import '../generative_ui/widgets/generative_ui_chat_scope.dart';
import '../writing_block/writing_block_chat_scope.dart';
import 'chat_jump_target.dart';
import 'chat_markdown_media.dart';
import 'chat_retry_message.dart';
import 'chat_return_to_bottom_button.dart';
import 'chat_selection_area.dart';
import 'chat_turn_tail_spacer.dart';
import 'message_branch_tree.dart';
import 'message_bubble.dart';
import 'qiaoyue_thread_rail.dart';
import 'rendering/block_ir.dart';
import 'turn_bead_flight.dart';
import 'turn_choreography.dart';
import 'turn_choreography_scope.dart';

class _TranscriptEntry {
  const _TranscriptEntry({required this.key, required this.widget});

  final Key key;
  final Widget widget;
}

class _TranscriptDocState {
  _TranscriptDocState({
    this.sessionId,
    this.lastText = '',
    this.lastStreaming = false,
    this.blocks = const [],
    this.footnotes = const {},
  });

  int? sessionId;
  String lastText;
  bool lastStreaming;
  List<RenderBlock> blocks;
  Map<String, FootnoteEntryIR> footnotes;
}

/// 一条消息的虚拟化切片缓存项：记录生成它时的输入，用于判断能否复用。
class _CachedMessageEntries {
  const _CachedMessageEntries({
    required this.message,
    required this.attachments,
    required this.isRunning,
    required this.awaitingBackgroundTasks,
    required this.showFailure,
    required this.canRegenerate,
    required this.onRegenerate,
    required this.onRetryFailure,
    required this.onRetryNow,
    required this.hasPrecedingAssistant,
    required this.userActionsExpanded,
    required this.isEditing,
    required this.canEdit,
    required this.onEditUserMessage,
    required this.branchInfo,
    required this.onSwitchBranch,
    required this.onForkMessage,
    required this.disableBranchSwitch,
    required this.highlightedKey,
    required this.windowSize,
    required this.trackProcessAnchor,
    required this.entries,
  });

  final ChatMessage message;
  final Map<String, Attachment> attachments;
  final bool isRunning;
  final bool awaitingBackgroundTasks;
  final bool showFailure;
  final bool canRegenerate;
  final Future<void> Function()? onRegenerate;
  final Future<void> Function()? onRetryFailure;
  final VoidCallback? onRetryNow;
  final bool hasPrecedingAssistant;
  final bool userActionsExpanded;
  final bool isEditing;
  final bool canEdit;
  final void Function(ChatMessage message, List<Attachment> attachments)?
  onEditUserMessage;
  final MessageBranchInfo? branchInfo;
  final void Function(MessageBranchInfo info, String targetRootId)?
  onSwitchBranch;
  final Future<void> Function(String tailMessageId)? onForkMessage;
  final bool disableBranchSwitch;
  final Key? highlightedKey;
  final int windowSize;
  final bool trackProcessAnchor;
  final List<_TranscriptEntry> entries;
}

class _PinAnchorState {
  _PinAnchorState({
    required this.turnId,
    required this.earliestPinIndex,
    required this.anchorRowKey,
    this.lastViewportTop,
  });

  final String turnId;
  final int earliestPinIndex;
  final GlobalKey anchorRowKey;
  double? lastViewportTop;
}

class _PinRevealState {
  _PinRevealState({required this.rowKey, required this.remainingMs});

  final GlobalKey rowKey;
  double remainingMs;
}

/// 仓库消息的纯 UI 阅读区；用户回看时保持位置，靠近底部才跟随增量。
///
/// 长会话采用 `anchor: 1.0` + `center` 双向视口，打开万级历史消息仅构建尾端数项（O(1)），
/// 同时保留正向 `pixels` / `extentAfter` 语义；超长已完成回复按 Markdown 块切片虚拟化。
class ChatTranscript extends StatefulWidget {
  const ChatTranscript({
    required this.conversationId,
    required this.messages,
    super.key,
    this.attachments = const {},
    this.workingDirectory,
    this.allowedLocalRoots = const [],
    this.guestPathMappings = const {},
    this.onRegenerate,
    this.onRetryFailure,
    this.onRetryNow,
    this.editingMessageId,
    this.onEditUserMessage,
    this.branchProjection = ConversationBranchProjection.empty,
    this.onSwitchBranch,
    this.onForkMessage,
    this.jumpTarget,
    this.onJumpTargetConsumed,
    this.isGenerating = false,
    this.runningRunId,
    this.awaitingBackgroundTasks = false,
    this.topPadding = 0,
    this.bottomPadding = 0,
    this.extraTopPaddingListenable,
    this.bottomPaddingListenable,
    this.windowSize = kDefaultChoreographyWindowSize,
  });

  final String conversationId;
  final List<ChatMessage> messages;

  /// 会话附件索引，随消息的 Part 引用还原成文件。
  final Map<String, Attachment> attachments;

  /// 当前会话工作目录，供 Markdown 相对路径图片与链接解析。
  final String? workingDirectory;

  /// 允许 Markdown 本地图片读取的根目录列表（附件/产物目录、共享交换目录等）。
  final List<String> allowedLocalRoots;

  /// Ubuntu guest 前缀到宿主机目录的映射（供 Markdown guest 绝对路径解析）。
  final Map<String, String> guestPathMappings;

  /// 从原用户消息重新生成最后一整轮回答；生成中时不提供。
  final Future<void> Function()? onRegenerate;

  /// 重试分支末尾的失败模型请求；未传时在失败卡片上回退到 [onRegenerate]。
  final Future<void> Function()? onRetryFailure;

  /// 自动重试倒计时期间点击「立即重试」跳过等待；非运行态为空。
  final VoidCallback? onRetryNow;

  /// 当前处于输入框编辑重发状态的用户消息 ID。
  final String? editingMessageId;

  /// 点按用户消息左侧「编辑」按钮时触发；生成中时不提供。
  final void Function(ChatMessage message, List<Attachment> attachments)?
  onEditUserMessage;

  /// 当前活跃分支的同级分支与 Fork 截断元信息映射。
  final ConversationBranchProjection branchProjection;

  /// 点击同级分支切换箭头时触发；会话忙时可置空以禁用。
  final void Function(MessageBranchInfo info, String targetRootId)?
  onSwitchBranch;

  /// 点击任意已完成助手消息的分叉按钮时触发，入参为该轮次的持久化尾消息 ID。
  final Future<void> Function(String tailMessageId)? onForkMessage;

  /// 全文搜索命中的一次性消息定位意图。
  final ChatJumpTarget? jumpTarget;

  /// 消费完 [jumpTarget] 后回告其 `nonce`，清理一次性状态。
  final ValueChanged<int>? onJumpTargetConsumed;

  /// 当前会话的整轮运行仍活动；工具轮收口或请求间隙不代表运行已结束。
  final bool isGenerating;

  /// 当前活跃运行 ID（新运行已声明尚未分配 ID 时为空串，未传为 null 以兼容静态测试）。
  final String? runningRunId;

  /// 当前会话末条助手消息是否挂起了将自动续答的后台任务（尚未完全结束）。
  final bool awaitingBackgroundTasks;

  /// 顶栏（以及未传 [extraTopPaddingListenable] 时的运行提示）高度。
  final double topPadding;

  /// 预留给悬浮输入栏的高度，末条消息可滚出遮挡区。
  final double bottomPadding;

  /// 动态运行提示高度，变更仅刷新顶部占位 sliver，不重建整个列表。
  final ValueListenable<double>? extraTopPaddingListenable;

  /// 动态输入栏高度，变更仅刷新底部占位与回到底部按钮位置，不重建消息树。
  final ValueListenable<double>? bottomPaddingListenable;

  /// 滚动窗口容量（规范允许 3–6，默认 5：最新 4 条展开预览，最旧 1 条先收起为单行）。
  final int windowSize;

  /// 列表停稳后延迟浮现「回到底部」按钮的等待时长，避免滚动阅读时反复闪现遮挡内容。
  static const returnButtonRevealDelay = Duration(milliseconds: 600);

  @override
  State<ChatTranscript> createState() => _ChatTranscriptState();
}

class _ChatTranscriptState extends State<ChatTranscript>
    with TickerProviderStateMixin
    implements _TranscriptScrollDelegate {
  /// 判定「还在底部」的容差：惯性回弹与亚像素抖动不解除底部跟随。
  static const _bottomThreshold = 8.0;

  /// 钉住期间用户滑回距底 6dp 以内即解除暂停收起并恢复跟随。
  static const _unpinBottomThreshold = 6.0;

  /// 流式生成中用户主动朝最新方向滑回底部时的恢复跟随容差（约一行正文高度），
  /// 避免惯性刚落底的瞬间 AI 新吐出一行而未接住跟随。
  static const _streamingAttachThreshold = 32.0;

  /// 流式生成中手势期间曾触达底部时的恢复跟随容差。
  static const _streamingTouchedBottomThreshold = 64.0;

  /// 显示「回到底部」按钮的最小回看距离，避免轻扫一下就出现按钮。
  static const _returnButtonThreshold = 96.0;

  /// 超过此切片数量时启用尾部锚定双向视口，避免首屏从 index 0 线性布局到末端。
  static const _tailAnchorThreshold = 16;

  /// 适度预热视口上下各约半屏内容，减少快速惯性滑动时的首次解析抖动。
  static const _cacheExtent = 480.0;

  late final _scrollController = _TranscriptScrollController(delegate: this);
  final _centerKey = UniqueKey();
  final _viewportKey = GlobalKey(debugLabel: 'chat-transcript-viewport');
  final _turnMetrics = TurnTailMetrics();
  final _beadController = TurnBeadFlightController();
  final _releasePinsEpoch = ValueNotifier<int>(0);
  final _processAnchorTracker = TurnProcessAnchorTracker();

  final _messageCache = <String, _CachedMessageEntries>{};
  final _docSessions = <String, _TranscriptDocState>{};
  final _liveThinkingBubbleIds = <String>{};
  final _knownMessageIds = <String>{};
  final _newlySentUserIds = <String>{};
  final _newlyArrivedFailureIds = <String>{};
  List<_TranscriptEntry> _entries = const [];
  Map<Key, int> _reverseIndices = const {};
  Map<Key, int> _forwardIndices = const {};

  Ticker? _pinTicker;
  Duration? _pinLastElapsed;
  _PinAnchorState? _pinAnchor;
  _PinRevealState? _pinReveal;
  bool _pinCompensationScheduled = false;
  DateTime? _lastUserInputAt;

  bool _tailAnchored = false;
  int _anchorIndex = 0;

  /// 当前需要「置顶 + 动态底部留白」的新发轮次用户消息 ID。
  /// 打开历史会话时为空（不额外留白），发送新消息或重新生成时激活。
  String? _pinnedTurnUserId;
  bool _pendingPinNewTurn = false;

  bool _followTail = true;
  bool _userScrolling = false;
  bool _reconcileScheduled = false;
  bool _programmaticScroll = false;
  bool _showReturnToBottom = false;
  Timer? _returnButtonRevealTimer;
  bool _scrollingTowardLatest = false;
  bool _returningToBottom = false;
  int _returnScrollRevision = 0;

  /// 本次用户手势的起点距底距离与拖动方向，用于松手后判断是否应恢复跟随；
  /// 相比比较绝对 `pixels`，能避免内容高度收缩（卡片收起）时把正常贴底误判为向上拖离。
  /// 手动展开 / 收起动画期间的阅读锚点有效期（覆盖 360–440ms 折展动画）。
  static const _readingAnchorDuration = Duration(milliseconds: 550);

  double? _dragStartExtentAfter;
  bool _draggedTowardHistory = false;
  bool _touchedBottomDuringScroll = false;
  ({BuildContext context, double y})? _readingAnchor;
  Timer? _readingAnchorTimer;

  /// 当前展开左侧编辑/复制按钮的用户消息 ID（同一时间最多展开一条）。
  String? _selectedUserMessageId;
  ChatSelectionController? _selectionController;

  /// 当前已挂载列表条目的渲染盒索引，供全文搜索跳转精准定位，不引入额外包装节点。
  final Map<Key, RenderBox> _entryBoxes = <Key, RenderBox>{};
  int? _lastConsumedJumpNonce;
  Key? _highlightedEntryKey;
  Timer? _highlightTimer;
  int _jumpRevision = 0;
  Key? _pendingJumpAlignKey;
  int _pendingJumpIndex = -1;
  int _pendingJumpAttempts = 0;
  bool _needsJumpOffsetReset = false;

  static const _jumpHighlightDuration = Duration(milliseconds: 1200);

  @override
  void initState() {
    super.initState();
    _beadController.attachTickerProvider(this);
    _recordInitialMessageState();
    _initPinnedTurnForInitialState();
    _rebuildEntries();
    final initialJump = _matchingPendingJumpTarget();
    if (initialJump == null ||
        !_activateJumpTarget(initialJump, isInitial: true)) {
      _initAnchorForConversation();
      _rebuildIndexMaps();
      _syncTurnTailMetrics();
      _scheduleReconcile();
    }
    widget.extraTopPaddingListenable?.addListener(_onDynamicPaddingChanged);
    widget.bottomPaddingListenable?.addListener(_onDynamicPaddingChanged);
  }

  void _recordInitialMessageState() {
    for (var i = 0; i < widget.messages.length; i++) {
      _knownMessageIds.add(widget.messages[i].id);
    }
  }

  void _disposeDocSessions() {
    if (PhaseCore.isInitialized) {
      for (final state in _docSessions.values) {
        final sid = state.sessionId;
        if (sid != null) {
          PhaseCore.doc.closeSession(sid);
        }
      }
    }
    _docSessions.clear();
  }

  ({List<RenderBlock> blocks, Map<String, FootnoteEntryIR> footnotes})
  _resolveDocBlocks(String messageId, String text, {required bool streaming}) {
    if (text.isEmpty || !PhaseCore.isInitialized) {
      return (blocks: const [], footnotes: const {});
    }
    final existing = _docSessions[messageId];
    if (existing != null &&
        existing.lastText == text &&
        existing.lastStreaming == streaming) {
      return (blocks: existing.blocks, footnotes: existing.footnotes);
    }

    if (streaming || existing?.sessionId != null) {
      final state =
          existing ??
          (_docSessions[messageId] = _TranscriptDocState(
            sessionId: PhaseCore.doc.createSession(),
          ));
      final sid = state.sessionId ??= PhaseCore.doc.createSession();
      final patch = PhaseCore.doc.setText(sid, text, finished: !streaming);
      if (patch != null && patch.ops.isNotEmpty) {
        final next = List<RenderBlock>.of(state.blocks);
        applyDocPatch(next, patch);
        state.blocks = next;
        state.footnotes = _collectFootnotes(next);
      }
      state.lastText = text;
      state.lastStreaming = streaming;
      if (!streaming) {
        PhaseCore.doc.closeSession(sid);
        state.sessionId = null;
      }
      return (blocks: state.blocks, footnotes: state.footnotes);
    }

    final blocks = PhaseCore.doc.parseFullSync(text);
    final footnotes = _collectFootnotes(blocks);
    _docSessions[messageId] = _TranscriptDocState(
      lastText: text,
      lastStreaming: false,
      blocks: blocks,
      footnotes: footnotes,
    );
    return (blocks: blocks, footnotes: footnotes);
  }

  static Map<String, FootnoteEntryIR> _collectFootnotes(
    List<RenderBlock> blocks,
  ) {
    Map<String, FootnoteEntryIR>? map;
    for (final block in blocks) {
      if (block.payload case final FootnoteListPayload fn) {
        map ??= <String, FootnoteEntryIR>{};
        for (final entry in fn.entries) {
          map[entry.id] = entry;
          map[entry.label] = entry;
        }
      }
    }
    return map ?? const {};
  }

  /// 全新会话发出第一条消息时挂载即启用轮次动态留白，保证思考/卡片起伏时视口稳定。
  void _initPinnedTurnForInitialState() {
    if (widget.isGenerating &&
        widget.messages.isNotEmpty &&
        widget.messages.length <= 2 &&
        widget.messages.first.role == ChatRole.user) {
      _pinnedTurnUserId = widget.messages.first.id;
    } else {
      _pinnedTurnUserId = null;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final selectionController = ChatSelectionScope.maybeOf(context);
    if (_selectionController != selectionController) {
      _selectionController?.removeListener(_onTextSelectionChanged);
      _selectionController = selectionController;
      _selectionController?.addListener(_onTextSelectionChanged);
    }
    if (AppMotion.reduce(context)) {
      _beadController.clearAll();
    }
    if (_returningToBottom && AppMotion.reduce(context)) {
      _cancelReturnToBottom(stopScroll: true);
      _followTail = true;
      _scheduleReconcile();
    }
  }

  void _onTextSelectionChanged() {
    if (_selectionController?.hasSelection == true &&
        _selectedUserMessageId != null) {
      _dismissUserActions();
    }
  }

  void _toggleUserActions(String messageId) {
    final next = _selectedUserMessageId == messageId ? null : messageId;
    if (next == _selectedUserMessageId) return;
    _setSelectedUserMessageId(next);
  }

  void _dismissUserActions() {
    if (_selectedUserMessageId == null) return;
    _setSelectedUserMessageId(null);
  }

  void _setSelectedUserMessageId(String? next) {
    if (!mounted) return;
    setState(() {
      _selectedUserMessageId = next;
      _rebuildEntriesPreservingAnchor();
    });
  }

  void _rebuildEntriesPreservingAnchor() {
    final oldAnchor = _anchorIndex;
    final oldReverseHead = _tailAnchored ? _snapshotReversePrefix() : null;
    _rebuildEntries();
    if (_tailAnchored && _anchorIndex > _entries.length) {
      _anchorIndex = _entries.length;
    }
    final reverseUnchanged =
        _tailAnchored &&
        oldAnchor == _anchorIndex &&
        oldReverseHead != null &&
        _sameReversePrefix(oldReverseHead);
    _rebuildIndexMaps(reuseReverse: reverseUnchanged);
    _syncTurnTailMetrics();
  }

  @override
  void didUpdateWidget(covariant ChatTranscript oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.extraTopPaddingListenable !=
        widget.extraTopPaddingListenable) {
      oldWidget.extraTopPaddingListenable?.removeListener(
        _onDynamicPaddingChanged,
      );
      widget.extraTopPaddingListenable?.addListener(_onDynamicPaddingChanged);
    }
    if (oldWidget.bottomPaddingListenable != widget.bottomPaddingListenable) {
      oldWidget.bottomPaddingListenable?.removeListener(
        _onDynamicPaddingChanged,
      );
      widget.bottomPaddingListenable?.addListener(_onDynamicPaddingChanged);
    }

    final conversationChanged =
        oldWidget.conversationId != widget.conversationId;
    final inputsChanged =
        conversationChanged ||
        !identical(oldWidget.messages, widget.messages) ||
        !identical(oldWidget.attachments, widget.attachments) ||
        !identical(oldWidget.branchProjection, widget.branchProjection) ||
        oldWidget.isGenerating != widget.isGenerating ||
        oldWidget.runningRunId != widget.runningRunId ||
        oldWidget.awaitingBackgroundTasks != widget.awaitingBackgroundTasks ||
        oldWidget.onRegenerate != widget.onRegenerate ||
        oldWidget.onRetryFailure != widget.onRetryFailure ||
        oldWidget.onRetryNow != widget.onRetryNow ||
        oldWidget.editingMessageId != widget.editingMessageId ||
        oldWidget.onEditUserMessage != widget.onEditUserMessage ||
        oldWidget.onSwitchBranch != widget.onSwitchBranch ||
        oldWidget.onForkMessage != widget.onForkMessage ||
        oldWidget.windowSize != widget.windowSize;

    String? newPinnedUserId;
    if (conversationChanged) {
      _clearPinState();
      _cancelPendingJump();
      _clearHighlightFlash(rebuild: false);
      _processAnchorTracker.clear();
      _beadController.clearAll();
      _cancelReturnToBottom();
      _messageCache.clear();
      _disposeDocSessions();
      _liveThinkingBubbleIds.clear();
      _knownMessageIds.clear();
      _recordInitialMessageState();
      _newlySentUserIds.clear();
      _newlyArrivedFailureIds.clear();
      _selectedUserMessageId = null;
      _initPinnedTurnForInitialState();
      _pendingPinNewTurn = false;
      _clearReadingAnchor();
      _lastUserInputAt = null;
      _followTail = true;
      _userScrolling = false;
      _hideReturnButton(rebuild: false);
      _scrollingTowardLatest = false;
      _resetDragTracking();
    } else {
      if (_selectedUserMessageId != null &&
          !widget.messages.any((m) => m.id == _selectedUserMessageId)) {
        _selectedUserMessageId = null;
      }
      if (!identical(oldWidget.messages, widget.messages)) {
        // 切换历史分支会原地替换较早消息且不处于生成态，不重播发送入场动画也不置顶留白。
        final oldMsgs = oldWidget.messages;
        final newMsgs = widget.messages;
        final sharedLen = math.min(oldMsgs.length, newMsgs.length);
        // 流式热路径：仅末尾单条消息内容原地增量更新时，跳过全量 knownMessageIds 哈希扫描。
        var isInPlaceTailUpdate =
            oldMsgs.length == newMsgs.length &&
            oldMsgs.isNotEmpty &&
            oldMsgs.last.id == newMsgs.last.id;
        if (isInPlaceTailUpdate) {
          for (var i = 0; i < oldMsgs.length - 1; i++) {
            if (!identical(oldMsgs[i], newMsgs[i])) {
              isInPlaceTailUpdate = false;
              break;
            }
          }
        }
        var oldIsPrefix = oldMsgs.length <= newMsgs.length;
        if (oldIsPrefix && !isInPlaceTailUpdate) {
          for (var i = 0; i < sharedLen; i++) {
            if (!identical(oldMsgs[i], newMsgs[i]) &&
                oldMsgs[i].id != newMsgs[i].id) {
              oldIsPrefix = false;
              break;
            }
          }
        }
        final tailStreaming =
            newMsgs.isNotEmpty &&
            newMsgs.last.status == MessageStatus.streaming;
        final isHistoricalBranchSwitch =
            !oldIsPrefix && !widget.isGenerating && !tailStreaming;

        if (!isInPlaceTailUpdate) {
          // 同会话新发出的用户消息启用 420ms 标准弹簧抬升入场，历史消息不重播。
          ChatMessage? latestNewUser;
          var newUserCount = 0;
          for (var i = 0; i < newMsgs.length; i++) {
            final m = newMsgs[i];
            if (i < oldMsgs.length && identical(oldMsgs[i], m)) continue;
            if (_knownMessageIds.add(m.id) && !isHistoricalBranchSwitch) {
              if (m.role == ChatRole.user) {
                _newlySentUserIds.add(m.id);
                latestNewUser = m;
                newUserCount++;
              } else if (m.role == ChatRole.system &&
                  m.status == MessageStatus.failed) {
                _newlyArrivedFailureIds.add(m.id);
              }
            }
          }
          final isSingleFreshTurn =
              !isHistoricalBranchSwitch &&
              newUserCount == 1 &&
              latestNewUser != null &&
              (identical(latestNewUser, newMsgs.last) ||
                  (newMsgs.length >= 2 &&
                      identical(latestNewUser, newMsgs[newMsgs.length - 2]) &&
                      newMsgs.last.role == ChatRole.assistant));
          if (isSingleFreshTurn) {
            newPinnedUserId = latestNewUser.id;
          }
        }
      }
      // 在当前会话点击「重新生成」时，分支末尾回到原用户消息并开始生成，同样置顶留白。
      if (newPinnedUserId == null &&
          !oldWidget.isGenerating &&
          widget.isGenerating &&
          widget.messages.isNotEmpty &&
          widget.messages.last.role == ChatRole.user) {
        newPinnedUserId = widget.messages.last.id;
      }
    }

    if (newPinnedUserId != null) {
      _pinnedTurnUserId = newPinnedUserId;
      _clearPinState();
      _cancelPendingJump();
      _processAnchorTracker.clear();
      _releasePinsEpoch.value++;
      _cancelReturnToBottom();
      _clearReadingAnchor();
      _userScrolling = false;
      _scrollingTowardLatest = false;
      _hideReturnButton(rebuild: false);
      _resetDragTracking();
      _followTail = true;
      _pendingPinNewTurn = true;
    }

    var jumpActivated = false;
    final pendingJump = _matchingPendingJumpTarget();
    if (inputsChanged) {
      if (!conversationChanged &&
          pendingJump == null &&
          _tryFastUpdateTail(oldWidget)) {
        // 仅末尾流式消息增量更新：零全表扫描，零反向索引重建。
      } else {
        final oldAnchor = _anchorIndex;
        final oldReverseHead = _tailAnchored ? _snapshotReversePrefix() : null;
        _rebuildEntries();
        if (pendingJump != null &&
            _activateJumpTarget(pendingJump, isInitial: conversationChanged)) {
          jumpActivated = true;
        } else if (conversationChanged) {
          _initAnchorForConversation();
          _rebuildIndexMaps();
        } else {
          if (_tailAnchored && _anchorIndex > _entries.length) {
            _anchorIndex = _entries.length;
          }
          final reverseUnchanged =
              _tailAnchored &&
              oldAnchor == _anchorIndex &&
              oldReverseHead != null &&
              _sameReversePrefix(oldReverseHead);
          _rebuildIndexMaps(reuseReverse: reverseUnchanged);
        }
        if (!jumpActivated) {
          _syncTurnTailMetrics();
        }
      }
    } else if (pendingJump != null) {
      jumpActivated = _activateJumpTarget(pendingJump, isInitial: false);
    }

    if (jumpActivated) {
      // 跳转定位接管本轮滚动与高亮，不触发尾部贴底覆盖。
    } else if (newPinnedUserId != null) {
      _scheduleReconcile();
    } else if (conversationChanged ||
        inputsChanged ||
        oldWidget.topPadding != widget.topPadding ||
        oldWidget.bottomPadding != widget.bottomPadding) {
      if (_readingAnchor != null) {
        _scheduleReconcile();
      } else if (_pinAnchor != null && !_followTail) {
        _schedulePinCompensation();
      } else if (_followTail) {
        _scheduleReconcile();
      }
    }
    if (!widget.isGenerating && _pinAnchor != null) {
      _clearPinState();
    }
    if (!conversationChanged &&
        newPinnedUserId == null &&
        !jumpActivated &&
        oldWidget.isGenerating != widget.isGenerating &&
        _scrollController.hasClients &&
        _scrollController.position.hasContentDimensions) {
      _syncReturnButton(_scrollController.position, allowSetState: false);
    }
  }

  void _resetDragTracking() {
    _dragStartExtentAfter = null;
    _draggedTowardHistory = false;
    _touchedBottomDuringScroll = false;
  }

  /// 同步当前锚定轮次的条目键与虚拟化标记到 [TurnTailMetrics]。
  void _syncTurnTailMetrics() {
    final pinnedId = _pinnedTurnUserId;
    if (pinnedId == null || _entries.isEmpty) {
      _turnMetrics.clear();
      return;
    }
    final messageIndex = widget.messages.lastIndexWhere(
      (m) => m.id == pinnedId,
    );
    if (messageIndex < 0) {
      _pinnedTurnUserId = null;
      _turnMetrics.clear();
      return;
    }
    final userKey = ValueKey(pinnedId);
    final entryStart = _entries.lastIndexWhere((entry) => entry.key == userKey);
    if (entryStart < 0) {
      _turnMetrics.clear();
      return;
    }
    final activeKeys = <Key>[
      for (var i = entryStart; i < _entries.length; i++) _entries[i].key,
    ];
    // 统一 Sliver 下活跃回复本身由多个块级切片组成，只要条目总数仍在单屏可测范围内
    // （≤ 24 片）即可精确累加高度驱动顶部锚定留白；超过 24 片时已远超一屏无需留白。
    final hasVirtualizedReply = activeKeys.length > 24;
    _turnMetrics.syncActiveKeys(activeKeys, virtualized: hasVirtualizedReply);
  }

  @override
  double? resolveSameFramePixels({
    required double currentPixels,
    required double minScrollExtent,
    required double maxScrollExtent,
    required double viewportDimension,
    required bool isIdle,
    required bool hasContentDimensions,
  }) {
    if (!mounted ||
        !isIdle ||
        _userScrolling ||
        _returningToBottom ||
        _pendingPinNewTurn ||
        _pendingJumpAlignKey != null ||
        _pinAnchor != null) {
      _processAnchorTracker.discardPendingDelta();
      return null;
    }

    // 手动展开/收起锚定期跳过跟底与过程区自动补偿，但仍保留越界钳位防止收起时回弹抖动。
    if (_readingAnchor != null) {
      _processAnchorTracker.discardPendingDelta();
      if (currentPixels > maxScrollExtent + 0.01 ||
          currentPixels < minScrollExtent - 0.01) {
        return currentPixels.clamp(minScrollExtent, maxScrollExtent);
      }
      return null;
    }

    // 场景 1：贴底跟随（含流式输出期与 AI 完成后 440ms 过程收起期），同帧零滞后锁定到底部。
    if (_followTail) {
      _processAnchorTracker.discardPendingDelta();
      return maxScrollExtent;
    }

    // 场景 2：用户主动离开底部并正在阅读末条回复的正文，过程区自动折叠/摘要展开时反向补偿同帧像素差，
    // 使屏幕内正在阅读的正文保持 0dp 零跳动。
    if (_processAnchorTracker.hasPendingDelta &&
        widget.messages.isNotEmpty &&
        _processAnchorTracker.turnId == widget.messages.last.id) {
      final delta = _processAnchorTracker.consumePendingDelta();
      final effectiveTopSpacer =
          AppSpacing.m +
          widget.topPadding +
          (widget.extraTopPaddingListenable?.value ?? 0.0);
      final effectiveBottomSpacer =
          AppSpacing.m +
          (widget.bottomPaddingListenable?.value ?? widget.bottomPadding);
      final visibleHeight = math.max(
        0.0,
        viewportDimension - effectiveTopSpacer - effectiveBottomSpacer,
      );
      final turnTailExtra = _turnMetrics.computeExtraSpace(visibleHeight);
      final bottomPad = effectiveBottomSpacer + turnTailExtra;
      final bubbleBottomY =
          viewportDimension + (maxScrollExtent - currentPixels) - bottomPad;
      final finalAnswerTopY =
          bubbleBottomY - _processAnchorTracker.belowProcessHeight;
      final prevTopY = finalAnswerTopY - delta;
      final prevBottomY = bubbleBottomY - delta;
      final answerVisible =
          prevTopY < viewportDimension - effectiveBottomSpacer &&
          prevBottomY > effectiveTopSpacer;
      if (answerVisible) {
        return (currentPixels + delta).clamp(minScrollExtent, maxScrollExtent);
      }
    }

    // 场景 3：静止态下上方内容收缩导致当前偏移越界时，同帧钳位回合法区间，避免触发回弹抖动。
    if (currentPixels > maxScrollExtent + 0.01 ||
        currentPixels < minScrollExtent - 0.01) {
      return currentPixels.clamp(minScrollExtent, maxScrollExtent);
    }
    return null;
  }

  void _triggerFollow() {
    _scheduleReconcile();
  }

  void _onPinUpdated({
    required String turnId,
    required int earliestPinIndex,
    required GlobalKey anchorRowKey,
    GlobalKey? revealRowKey,
  }) {
    if (!mounted) return;
    _pendingPinNewTurn = false;
    _cancelReturnToBottom(stopScroll: true);
    _clearReadingAnchor();
    _followTail = false;
    _userScrolling = false;
    _lastUserInputAt = null;
    _pinAnchor = _PinAnchorState(
      turnId: turnId,
      earliestPinIndex: earliestPinIndex,
      anchorRowKey: anchorRowKey,
      lastViewportTop: _rowTopInViewport(anchorRowKey),
    );
    if (revealRowKey != null) {
      final reduced = AppMotion.reduce(context);
      _pinReveal = _PinRevealState(
        rowKey: revealRowKey,
        remainingMs: reduced ? 0.0 : 900.0,
      );
      if (reduced) {
        _stopPinTicker();
        _schedulePinCompensation();
      } else {
        _ensurePinTicker();
      }
    } else {
      _pinReveal = null;
      _stopPinTicker();
    }
    if (_scrollController.hasClients &&
        _scrollController.position.hasContentDimensions) {
      _syncReturnButton(_scrollController.position);
    }
  }

  void _onPinCleared(String turnId, {required bool resumeFollow}) {
    if (!mounted) return;
    if (_pinAnchor != null && _pinAnchor!.turnId != turnId) return;
    _clearPinState();
    if (resumeFollow) {
      _followTail = true;
      _scrollingTowardLatest = false;
      _triggerFollow();
    }
    if (_scrollController.hasClients &&
        _scrollController.position.hasContentDimensions) {
      _syncReturnButton(_scrollController.position);
    }
  }

  void _onRequestFollow() {
    if (!mounted) return;
    if (_followTail &&
        !_userScrolling &&
        !_returningToBottom &&
        !_pendingPinNewTurn &&
        _pinAnchor == null) {
      _triggerFollow();
    }
  }

  void _clearPinState() {
    _pinAnchor = null;
    _pinReveal = null;
    _stopPinTicker();
  }

  void _ensurePinTicker() {
    if (!mounted || (_pinAnchor == null && _pinReveal == null)) {
      _stopPinTicker();
      return;
    }
    if (!TickerMode.valuesOf(context).enabled || AppMotion.reduce(context)) {
      _stopPinTicker();
      return;
    }
    _pinTicker ??= createTicker(_onPinTick);
    if (!_pinTicker!.isActive) {
      _pinLastElapsed = null;
      _pinTicker!.start();
    }
  }

  void _stopPinTicker() {
    _pinTicker?.stop();
    _pinLastElapsed = null;
  }

  void _schedulePinCompensation() {
    if (_pinCompensationScheduled || _pinAnchor == null) return;
    _pinCompensationScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pinCompensationScheduled = false;
      if (!mounted || _pinAnchor == null) return;
      _runPinAnchorAndRevealStep(deltaMs: 16.0);
    });
  }

  void _onPinTick(Duration elapsed) {
    if (!mounted || (_pinAnchor == null && _pinReveal == null)) {
      _stopPinTicker();
      return;
    }
    final deltaMs = _pinLastElapsed == null
        ? 16.0
        : ((elapsed - _pinLastElapsed!).inMicroseconds / 1000.0).clamp(
            0.0,
            50.0,
          );
    _pinLastElapsed = elapsed;
    _runPinAnchorAndRevealStep(deltaMs: deltaMs);
    if (_pinReveal == null) {
      _stopPinTicker();
    }
  }

  bool get _isUserRecentlyInteracting {
    if (_userScrolling) return true;
    final last = _lastUserInputAt;
    if (last == null) return false;
    return DateTime.now().difference(last).inMilliseconds < 350;
  }

  RenderBox? _renderBoxOf(GlobalKey? key) {
    final ro = key?.currentContext?.findRenderObject();
    if (ro is RenderBox && ro.attached && ro.hasSize && !ro.size.isEmpty) {
      return ro;
    }
    return null;
  }

  double? _rowTopInViewport(GlobalKey rowKey) {
    final vp = _renderBoxOf(_viewportKey);
    final row = _renderBoxOf(rowKey);
    if (vp == null || row == null) return null;
    final top = vp.globalToLocal(row.localToGlobal(Offset.zero)).dy;
    return top.isFinite ? top : null;
  }

  /// 对齐原型 `holdPinned` + `reveal`：
  /// 上方较早消息收起引起内容上移时，以最早钉住行为锚点反向补偿；
  /// 点开新项后 900ms 内把该项滚进顶栏下方的可视区；用户拖动时只刷新锚点绝不抢滚动。
  void _runPinAnchorAndRevealStep({required double deltaMs}) {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (!position.hasContentDimensions) return;
    final vp = _renderBoxOf(_viewportKey);
    if (vp == null) return;

    final busy = _isUserRecentlyInteracting;
    final anchor = _pinAnchor;
    final anchorTopBefore = anchor == null
        ? null
        : _rowTopInViewport(anchor.anchorRowKey);
    var totalAppliedScroll = 0.0;

    if (anchor != null &&
        anchorTopBefore != null &&
        anchor.lastViewportTop != null &&
        !busy) {
      final delta = anchorTopBefore - anchor.lastViewportTop!;
      if (delta.abs() > 0.5) {
        final target = (position.pixels + delta).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
        final applied = target - position.pixels;
        if (applied.abs() > 0.5) {
          _programmaticScroll = true;
          _scrollController.jumpTo(target);
          _programmaticScroll = false;
          totalAppliedScroll += applied;
        }
      }
    }

    final reveal = _pinReveal;
    if (reveal != null) {
      final reduced = AppMotion.reduce(context);
      final expiredAfterStep = reduced || (reveal.remainingMs - deltaMs) <= 0;
      reveal.remainingMs -= deltaMs;
      if (!busy) {
        final rowBox = _renderBoxOf(reveal.rowKey);
        if (rowBox != null) {
          final rawRowTop = vp
              .globalToLocal(rowBox.localToGlobal(Offset.zero))
              .dy;
          // 扣除本帧已执行的锚点补偿滚动，避免依赖尚未刷新的下一帧渲染变换。
          final rowTop = rawRowTop - totalAppliedScroll;
          final rowBottom = rowTop + rowBox.size.height;
          final topInset =
              widget.topPadding +
              (widget.extraTopPaddingListenable?.value ?? 0.0);
          final topLimit = topInset + 8.0;
          final bottomInset =
              widget.bottomPaddingListenable?.value ?? widget.bottomPadding;
          final bottomLimit = vp.size.height - bottomInset - 12.0;
          final room = rowTop - topLimit;
          final desired = room < 0
              ? room
              : math.min(math.max(0.0, rowBottom - bottomLimit), room);
          if (desired.abs() > 0.5) {
            final step = reduced
                ? desired
                : (desired > 0
                      ? math.max(1.0, desired * 0.25)
                      : math.min(-1.0, desired * 0.25));
            final target = (position.pixels + step).clamp(
              position.minScrollExtent,
              position.maxScrollExtent,
            );
            final applied = target - position.pixels;
            if (applied.abs() > 0.5) {
              _programmaticScroll = true;
              _scrollController.jumpTo(target);
              _programmaticScroll = false;
              totalAppliedScroll += applied;
            }
          }
        }
      }
      if (expiredAfterStep) {
        _pinReveal = null;
      }
    }

    // jumpTo 不会同步刷新 RenderObject 变换，按实测位移直接推算新视口顶边，杜绝跨帧往复抖动。
    if (anchor != null && anchorTopBefore != null) {
      anchor.lastViewportTop = anchorTopBefore - totalAppliedScroll;
    }
    _syncReturnButton(position);
  }

  @override
  void dispose() {
    _cancelReturnButtonReveal();
    _highlightTimer?.cancel();
    _highlightTimer = null;
    _clearReadingAnchor();
    _pendingJumpAlignKey = null;
    _disposeDocSessions();
    _entryBoxes.clear();
    _selectionController?.removeListener(_onTextSelectionChanged);
    _pinTicker?.dispose();
    _beadController.dispose();
    _releasePinsEpoch.dispose();
    _processAnchorTracker.clear();
    widget.extraTopPaddingListenable?.removeListener(_onDynamicPaddingChanged);
    widget.bottomPaddingListenable?.removeListener(_onDynamicPaddingChanged);
    _scrollController.dispose();
    super.dispose();
  }

  ChatJumpTarget? _matchingPendingJumpTarget() {
    final target = widget.jumpTarget;
    if (target == null) return null;
    if (target.conversationId != widget.conversationId) return null;
    if (target.nonce == _lastConsumedJumpNonce) return null;
    return target;
  }

  Key? _highlightedKeyFor(String messageId) {
    final key = _highlightedEntryKey;
    if (key is! ValueKey<String>) return null;
    final raw = key.value;
    if (raw == messageId ||
        raw.startsWith('$messageId#slice-') ||
        raw.startsWith('$messageId#blk-')) {
      return key;
    }
    return null;
  }

  ({int index, Key key})? _resolveJumpEntry(ChatJumpTarget target) {
    final visibleId =
        widget.branchProjection.rawToVisibleId[target.messageId] ??
        target.messageId;
    final query = target.query?.trim() ?? '';
    final terms = query.isEmpty
        ? const <String>[]
        : extractSearchHighlightTerms(query);
    if (terms.isNotEmpty) {
      final slicePrefix = '$visibleId#slice-';
      final blkPrefix = '$visibleId#blk-';
      for (var i = 0; i < _entries.length; i++) {
        final entry = _entries[i];
        final key = entry.key;
        if (key is ValueKey<String> &&
            (key.value.startsWith(slicePrefix) ||
                key.value.startsWith(blkPrefix)) &&
            entry.widget is MessageMarkdownSlice) {
          final lower = (entry.widget as MessageMarkdownSlice).searchableText
              .toLowerCase();
          if (terms.any(lower.contains)) {
            return (index: i, key: key);
          }
        }
      }
    }
    final exactKey = ValueKey<String>(visibleId);
    for (var i = 0; i < _entries.length; i++) {
      if (_entries[i].key == exactKey) {
        return (index: i, key: exactKey);
      }
    }
    return null;
  }

  void _setHighlightFlash(Key entryKey) {
    _highlightTimer?.cancel();
    _highlightedEntryKey = entryKey;
    _highlightTimer = Timer(_jumpHighlightDuration, () {
      _highlightTimer = null;
      _clearHighlightFlash(rebuild: true);
    });
  }

  void _clearHighlightFlash({required bool rebuild}) {
    _highlightTimer?.cancel();
    _highlightTimer = null;
    if (_highlightedEntryKey == null) return;
    if (!rebuild || !mounted) {
      _highlightedEntryKey = null;
      return;
    }
    setState(() {
      _highlightedEntryKey = null;
      _rebuildEntriesPreservingAnchor();
    });
  }

  void _cancelPendingJump() {
    if (_pendingJumpAlignKey == null) return;
    _pendingJumpAlignKey = null;
    _pendingJumpIndex = -1;
    _needsJumpOffsetReset = false;
    _jumpRevision++;
  }

  bool _activateJumpTarget(ChatJumpTarget target, {required bool isInitial}) {
    final resolved = _resolveJumpEntry(target);
    if (resolved == null) return false;
    final oldTailAnchored = _tailAnchored;
    final oldAnchorIndex = _anchorIndex;
    _lastConsumedJumpNonce = target.nonce;
    _clearPinState();
    _cancelReturnToBottom();
    _hideReturnButton(rebuild: false);
    _pendingPinNewTurn = false;
    _clearReadingAnchor();
    _followTail = false;
    _userScrolling = false;
    _scrollingTowardLatest = false;
    _resetDragTracking();
    _setHighlightFlash(resolved.key);
    _rebuildEntries();
    // 目标落在本会话前部（≤ 16 项）时切到顶对齐，避免反向 sliver 不足一屏触发坐标系回弹；
    // 目标落在深层历史时以该项为 center 锚点实现 O(1) 定位。
    if (resolved.index <= _tailAnchorThreshold) {
      _tailAnchored = false;
      _anchorIndex = 0;
    } else {
      _tailAnchored = true;
      _anchorIndex = resolved.index.clamp(0, _entries.length);
    }
    final anchorSpaceChanged =
        !isInitial &&
        (oldTailAnchored != _tailAnchored ||
            (_tailAnchored && oldAnchorIndex != _anchorIndex));
    _rebuildIndexMaps();
    _syncTurnTailMetrics();
    _pendingJumpAlignKey = resolved.key;
    _pendingJumpIndex = resolved.index;
    _pendingJumpAttempts = 0;
    _needsJumpOffsetReset = anchorSpaceChanged;
    final revision = ++_jumpRevision;
    final nonce = target.nonce;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      widget.onJumpTargetConsumed?.call(nonce);
    });
    _alignJumpTarget(revision);
    return true;
  }

  void _alignJumpTarget(int revision) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || revision != _jumpRevision) return;
      final targetKey = _pendingJumpAlignKey;
      if (targetKey == null || !_scrollController.hasClients) return;
      final position = _scrollController.position;
      if (!position.hasContentDimensions) {
        if (_pendingJumpAttempts++ < 5) _alignJumpTarget(revision);
        return;
      }

      if (_needsJumpOffsetReset) {
        _needsJumpOffsetReset = false;
        final resetOffset = 0.0.clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
        if ((position.pixels - resetOffset).abs() > 0.5) {
          _programmaticScroll = true;
          _scrollController.jumpTo(resetOffset);
          _programmaticScroll = false;
          _alignJumpTarget(revision);
          return;
        }
      }

      final box = _entryBoxes[targetKey];
      if (box == null || !box.attached || !box.hasSize) {
        if (_pendingJumpAttempts++ >= 6) {
          _pendingJumpAlignKey = null;
          return;
        }
        if (_tailAnchored) {
          final resetOffset = 0.0.clamp(
            position.minScrollExtent,
            position.maxScrollExtent,
          );
          if ((position.pixels - resetOffset).abs() > 0.5) {
            _programmaticScroll = true;
            _scrollController.jumpTo(resetOffset);
            _programmaticScroll = false;
          }
        } else if (_entries.length > 1 && _pendingJumpIndex >= 0) {
          final ratio = _pendingJumpIndex / (_entries.length - 1);
          final estimated =
              (position.minScrollExtent +
                      (position.maxScrollExtent - position.minScrollExtent) *
                          ratio)
                  .clamp(position.minScrollExtent, position.maxScrollExtent);
          if ((position.pixels - estimated).abs() > 0.5) {
            _programmaticScroll = true;
            _scrollController.jumpTo(estimated);
            _programmaticScroll = false;
          }
        }
        _alignJumpTarget(revision);
        return;
      }

      final vp = _renderBoxOf(_viewportKey);
      if (vp == null) return;
      final entryTopInVp = vp.globalToLocal(box.localToGlobal(Offset.zero)).dy;
      final topInset =
          widget.topPadding + (widget.extraTopPaddingListenable?.value ?? 0.0);
      final desiredTop = topInset + 16.0;
      final delta = entryTopInVp - desiredTop;
      final targetPixels = (position.pixels + delta).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if ((targetPixels - position.pixels).abs() > 0.5) {
        _programmaticScroll = true;
        _scrollController.jumpTo(targetPixels);
        _programmaticScroll = false;
        if (_pendingJumpAttempts++ < 2) {
          _alignJumpTarget(revision);
          return;
        }
      }
      _pendingJumpAlignKey = null;
      _syncReturnButton(position);
    });
  }

  void _onDynamicPaddingChanged() {
    if (!mounted) return;
    if (_returningToBottom || _pendingPinNewTurn) return;
    if (_readingAnchor != null) {
      _scheduleReconcile();
    } else if (_pinAnchor != null && !_followTail) {
      _schedulePinCompensation();
    } else if (_followTail) {
      _triggerFollow();
    }
  }

  void _initAnchorForConversation() {
    if (_entries.length > _tailAnchorThreshold) {
      _tailAnchored = true;
      // 历史完成态长回复只把最末 1 片（Footer）放在正向 sliver，其余数百块由反向 sliver
      // 从底部逆向按需挂载，确保打开 60KB/700+ 块巨型单条回复也严格保持 O(1)（避免正向线性布局全量块）。
      // 活跃流式回复保留尾端最多 16 片在正向 sliver，兼顾 O(1) 打开与尾部增量快路径。
      final lastMsgSlices = widget.messages.isEmpty
          ? 1
          : (_messageCache[widget.messages.last.id]?.entries.length ?? 1);
      final isLastLive =
          widget.isGenerating ||
          (widget.messages.isNotEmpty &&
              widget.messages.last.status == MessageStatus.streaming);
      final forwardTail = isLastLive ? math.min(lastMsgSlices, 16) : 1;
      final candidate = _entries.length - forwardTail;
      _anchorIndex = candidate > 0
          ? candidate
          : (_entries.length - 1).clamp(0, _entries.length);
    } else {
      _tailAnchored = false;
      _anchorIndex = 0;
    }
  }

  static const _waitingForReplyKey = ValueKey('transcript-waiting-for-reply');
  static const _waitingForReplyEntry = _TranscriptEntry(
    key: _waitingForReplyKey,
    widget: Align(
      key: _waitingForReplyKey,
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: EdgeInsets.all(AppSpacing.s),
        child: AppBreathingDots(label: '正在思考'),
      ),
    ),
  );

  bool _shouldShowWaitingForReply(List<ChatMessage> messages) {
    if (!widget.isGenerating || messages.isEmpty) return false;
    final last = messages.last;
    if (last.role == ChatRole.user) return true;
    final runId = widget.runningRunId;
    return runId != null &&
        last.role == ChatRole.assistant &&
        last.runId != runId;
  }

  /// 流式增量快路径：若仅末尾一条消息变化，O(K_tail) 就地替换尾部切片并仅刷新前向索引，
  /// 历史倒序索引零重建，支持流式单块与多块统一 Sliver 虚拟化。
  bool _tryFastUpdateTail(ChatTranscript oldWidget) {
    final oldMsgs = oldWidget.messages;
    final newMsgs = widget.messages;
    final count = newMsgs.length;
    if (count < 2 ||
        oldMsgs.length != count ||
        !identical(oldWidget.attachments, widget.attachments) ||
        oldWidget.isGenerating != widget.isGenerating ||
        oldWidget.runningRunId != widget.runningRunId ||
        oldWidget.awaitingBackgroundTasks != widget.awaitingBackgroundTasks ||
        oldWidget.windowSize != widget.windowSize ||
        oldWidget.onRegenerate != widget.onRegenerate ||
        oldWidget.onRetryFailure != widget.onRetryFailure ||
        oldWidget.onRetryNow != widget.onRetryNow ||
        oldWidget.editingMessageId != widget.editingMessageId ||
        oldWidget.onEditUserMessage != widget.onEditUserMessage ||
        oldWidget.onSwitchBranch != widget.onSwitchBranch ||
        oldWidget.onForkMessage != widget.onForkMessage ||
        _shouldShowWaitingForReply(newMsgs) ||
        _entries.isEmpty) {
      return false;
    }
    final sameBranches = identical(
      oldWidget.branchProjection,
      widget.branchProjection,
    );
    for (var i = 0; i < count - 1; i++) {
      if (!identical(oldMsgs[i], newMsgs[i])) return false;
      if (!sameBranches &&
          oldWidget.branchProjection.byVisibleId[oldMsgs[i].id] !=
              widget.branchProjection.byVisibleId[newMsgs[i].id]) {
        return false;
      }
    }
    final oldTailCached = _messageCache[oldMsgs.last.id];
    if (oldTailCached == null || oldTailCached.entries.isEmpty) {
      return false;
    }
    final oldTailCount = oldTailCached.entries.length;
    if (_entries.length < oldTailCount) return false;
    final tailStart = _entries.length - oldTailCount;
    // If tail-anchored and tail crosses anchor boundary, fall back to full rebuild.
    if (_tailAnchored && tailStart < _anchorIndex) return false;
    for (var i = 0; i < oldTailCount; i++) {
      if (_entries[tailStart + i].key != oldTailCached.entries[i].key) {
        return false;
      }
    }

    final updatedEntries = _entriesForMessage(count - 1);
    var keysChanged = updatedEntries.length != oldTailCount;
    if (!keysChanged) {
      for (var i = 0; i < oldTailCount; i++) {
        if (_entries[tailStart + i].key != updatedEntries[i].key) {
          keysChanged = true;
          break;
        }
      }
    }
    _entries.replaceRange(tailStart, _entries.length, updatedEntries);
    if (keysChanged) {
      _rebuildForwardIndexMap();
      _syncTurnTailMetrics();
    }
    return true;
  }

  List<_TranscriptEntry>? _snapshotReversePrefix() {
    if (!_tailAnchored || _anchorIndex == 0 || _anchorIndex > _entries.length) {
      return null;
    }
    return _entries.sublist(0, _anchorIndex);
  }

  bool _sameReversePrefix(List<_TranscriptEntry> previous) {
    if (_anchorIndex != previous.length || _entries.length < _anchorIndex) {
      return false;
    }
    for (var i = 0; i < _anchorIndex; i++) {
      if (!identical(_entries[i], previous[i])) return false;
    }
    return true;
  }

  void _rebuildEntries() {
    final messages = widget.messages;
    if (messages.isEmpty) {
      _entries = const [];
      _messageCache.clear();
      return;
    }

    final entries = <_TranscriptEntry>[];
    for (var index = 0; index < messages.length; index++) {
      entries.addAll(_entriesForMessage(index));
    }
    if (_shouldShowWaitingForReply(messages)) {
      entries.add(_waitingForReplyEntry);
    }
    _entries = entries;

    if (_messageCache.length > messages.length * 2) {
      final live = {for (final item in messages) item.id};
      _messageCache.removeWhere((id, _) => !live.contains(id));
    }
  }

  void _rebuildForwardIndexMap() {
    if (_entries.isEmpty) {
      _forwardIndices = const {};
      return;
    }
    final start = _tailAnchored ? _anchorIndex.clamp(0, _entries.length) : 0;
    final forwardMap = <Key, int>{};
    for (var i = start; i < _entries.length; i++) {
      forwardMap[TurnEntrySlotKey(_entries[i].key)] = i - start;
    }
    _forwardIndices = forwardMap;
  }

  void _rebuildIndexMaps({bool reuseReverse = false}) {
    if (_entries.isEmpty) {
      _reverseIndices = const {};
      _forwardIndices = const {};
      return;
    }
    if (!_tailAnchored) {
      _reverseIndices = const {};
      _rebuildForwardIndexMap();
      return;
    }
    final anchor = _anchorIndex.clamp(0, _entries.length);
    if (!reuseReverse) {
      final reverseMap = <Key, int>{};
      for (var i = 0; i < anchor; i++) {
        reverseMap[TurnEntrySlotKey(_entries[anchor - 1 - i].key)] = i;
      }
      _reverseIndices = reverseMap;
    }
    _rebuildForwardIndexMap();
  }

  List<_TranscriptEntry> _entriesForMessage(int index) {
    final messages = widget.messages;
    final message = messages[index];
    final previous = index > 0 ? messages[index - 1] : null;
    final following = index + 1 < messages.length ? messages[index + 1] : null;
    final hasPrecedingAssistant = previous?.role == ChatRole.assistant;
    final showFailure =
        following?.role != ChatRole.system ||
        following?.status != MessageStatus.failed;
    final isRunning =
        widget.isGenerating &&
        index == messages.length - 1 &&
        (widget.runningRunId == null || message.runId == widget.runningRunId);
    final awaitingBackgroundTasks =
        widget.awaitingBackgroundTasks &&
        index == messages.length - 1 &&
        message.role == ChatRole.assistant;
    final trackProcessAnchor = index == messages.length - 1;
    // 只有分支最后一条回答可以重新生成。
    final canRegenerate =
        widget.onRegenerate != null &&
        !widget.isGenerating &&
        !awaitingBackgroundTasks &&
        message.role == ChatRole.assistant &&
        index == messages.length - 1;
    final effectiveOnRegenerate = canRegenerate ? widget.onRegenerate : null;
    final failureRetryHandler = widget.onRetryFailure ?? widget.onRegenerate;
    final canRetryTailFailure =
        failureRetryHandler != null &&
        !widget.isGenerating &&
        !awaitingBackgroundTasks &&
        index == messages.length - 1 &&
        message.status == MessageStatus.failed &&
        !isTurnLimitNoticeMessage(message) &&
        (message.role == ChatRole.system ||
            (message.role == ChatRole.assistant && showFailure));
    final effectiveOnRetryFailure = canRetryTailFailure
        ? failureRetryHandler
        : null;
    final effectiveOnRetryNow =
        message is ChatRetryMessage &&
            widget.isGenerating &&
            index == messages.length - 1
        ? widget.onRetryNow
        : null;
    final isUser = message.role == ChatRole.user;
    final userActionsExpanded = isUser && _selectedUserMessageId == message.id;
    final isEditing = isUser && widget.editingMessageId == message.id;
    final canEdit =
        isUser && widget.onEditUserMessage != null && !widget.isGenerating;
    final effectiveOnEdit = canEdit ? widget.onEditUserMessage : null;
    final branchInfo = widget.branchProjection.byVisibleId[message.id];
    final disableBranchSwitch =
        widget.isGenerating || widget.onSwitchBranch == null;
    final effectiveOnSwitchBranch = disableBranchSwitch
        ? null
        : widget.onSwitchBranch;
    final effectiveOnFork =
        !widget.isGenerating &&
            message.role == ChatRole.assistant &&
            (branchInfo?.canFork ?? false)
        ? widget.onForkMessage
        : null;
    final highlightedKey = _highlightedKeyFor(message.id);

    final cached = _messageCache[message.id];
    if (cached != null &&
        identical(cached.message, message) &&
        identical(cached.attachments, widget.attachments) &&
        cached.isRunning == isRunning &&
        cached.awaitingBackgroundTasks == awaitingBackgroundTasks &&
        cached.showFailure == showFailure &&
        cached.canRegenerate == canRegenerate &&
        cached.onRegenerate == effectiveOnRegenerate &&
        cached.onRetryFailure == effectiveOnRetryFailure &&
        cached.onRetryNow == effectiveOnRetryNow &&
        cached.hasPrecedingAssistant == hasPrecedingAssistant &&
        cached.userActionsExpanded == userActionsExpanded &&
        cached.isEditing == isEditing &&
        cached.canEdit == canEdit &&
        cached.onEditUserMessage == effectiveOnEdit &&
        cached.branchInfo == branchInfo &&
        cached.onSwitchBranch == effectiveOnSwitchBranch &&
        cached.onForkMessage == effectiveOnFork &&
        cached.disableBranchSwitch == disableBranchSwitch &&
        cached.highlightedKey == highlightedKey &&
        cached.windowSize == widget.windowSize &&
        cached.trackProcessAnchor == trackProcessAnchor) {
      return cached.entries;
    }

    final built = _buildEntriesForMessage(
      index: index,
      message: message,
      isRunning: isRunning,
      awaitingBackgroundTasks: awaitingBackgroundTasks,
      showFailure: showFailure,
      canRegenerate: canRegenerate,
      onRegenerate: effectiveOnRegenerate,
      onRetryFailure: effectiveOnRetryFailure,
      onRetryNow: effectiveOnRetryNow,
      hasPrecedingAssistant: hasPrecedingAssistant,
      userActionsExpanded: userActionsExpanded,
      isEditing: isEditing,
      onEditUserMessage: effectiveOnEdit,
      branchInfo: branchInfo,
      onSwitchBranch: effectiveOnSwitchBranch,
      onForkMessage: effectiveOnFork,
      disableBranchSwitch: disableBranchSwitch,
      highlightedKey: highlightedKey,
      trackProcessAnchor: trackProcessAnchor,
    );
    _messageCache[message.id] = _CachedMessageEntries(
      message: message,
      attachments: widget.attachments,
      isRunning: isRunning,
      awaitingBackgroundTasks: awaitingBackgroundTasks,
      showFailure: showFailure,
      canRegenerate: canRegenerate,
      onRegenerate: effectiveOnRegenerate,
      onRetryFailure: effectiveOnRetryFailure,
      onRetryNow: effectiveOnRetryNow,
      hasPrecedingAssistant: hasPrecedingAssistant,
      userActionsExpanded: userActionsExpanded,
      isEditing: isEditing,
      canEdit: canEdit,
      onEditUserMessage: effectiveOnEdit,
      branchInfo: branchInfo,
      onSwitchBranch: effectiveOnSwitchBranch,
      onForkMessage: effectiveOnFork,
      disableBranchSwitch: disableBranchSwitch,
      highlightedKey: highlightedKey,
      windowSize: widget.windowSize,
      trackProcessAnchor: trackProcessAnchor,
      entries: built,
    );
    return built;
  }

  List<_TranscriptEntry> _buildEntriesForMessage({
    required int index,
    required ChatMessage message,
    required bool isRunning,
    required bool awaitingBackgroundTasks,
    required bool showFailure,
    required bool canRegenerate,
    required Future<void> Function()? onRegenerate,
    required Future<void> Function()? onRetryFailure,
    required VoidCallback? onRetryNow,
    required bool hasPrecedingAssistant,
    required bool userActionsExpanded,
    required bool isEditing,
    required void Function(ChatMessage message, List<Attachment> attachments)?
    onEditUserMessage,
    required MessageBranchInfo? branchInfo,
    required void Function(MessageBranchInfo info, String targetRootId)?
    onSwitchBranch,
    required Future<void> Function(String tailMessageId)? onForkMessage,
    required bool disableBranchSwitch,
    required Key? highlightedKey,
    required bool trackProcessAnchor,
  }) {
    final isError = showFailure && message.status == MessageStatus.failed;
    final hasTools = message.parts.any(
      (part) =>
          part is ToolCallPart ||
          part is IncompleteToolCallPart ||
          (part is ProviderPart && part.isNativeWebSearch),
    );
    final hasThinking = message.parts.any(
      (part) => part is ReasoningPart && part.publicText.trim().isNotEmpty,
    );
    final hasGeneratedUi = message.parts.any((part) => part is GeneratedUiPart);
    final hasWritingBlocks = message.parts.any(
      (part) => part is WritingBlockPart,
    );
    final isLive = isRunning || message.status == MessageStatus.streaming;
    final bodyText = message.text;
    final pendingJump = _matchingPendingJumpTarget();
    final pendingJumpVisibleId = pendingJump == null
        ? null
        : (widget.branchProjection.rawToVisibleId[pendingJump.messageId] ??
              pendingJump.messageId);

    // 统一 Sliver 虚拟化路径（流式与完成态共用同一稳定 blockId Sliver 树，零销毁重组）：
    // - 常规会话（≤ 24 条）对末 6 条、巨型会话对末 2 条消息开启块级虚拟化；
    // - 已完成的纯推理模型回复（hasThinking && !hasTools）同样按「Header + 思考面板 + 逐块 Markdown + Footer」
    //   拆分 Sliver，杜绝切换推理模型长会话时一次性同步构建上百个公式/代码/图表块导致的严重卡顿。
    // - 含有 GeneratedUiPart 或 WritingBlockPart 的消息必须走富组件路径，避免正文+自定义块被纯文本分支吞掉。
    final tailWindow = widget.messages.length <= 24 ? 6 : 2;
    final shouldProjectSlivers =
        isLive ||
        index >= widget.messages.length - tailWindow ||
        highlightedKey != null ||
        message.id == pendingJumpVisibleId ||
        _docSessions.containsKey(message.id);
    final useUnifiedPlainSlivers =
        shouldProjectSlivers &&
        message is! ChatRetryMessage &&
        message.role == ChatRole.assistant &&
        !isError &&
        !hasTools &&
        !hasThinking &&
        !hasGeneratedUi &&
        !hasWritingBlocks &&
        bodyText.trim().isNotEmpty;
    if (hasThinking && isLive) {
      _liveThinkingBubbleIds.add(message.id);
    }
    final useCompletedThinkingSlivers =
        shouldProjectSlivers &&
        !isLive &&
        !_liveThinkingBubbleIds.contains(message.id) &&
        message is! ChatRetryMessage &&
        message.role == ChatRole.assistant &&
        !isError &&
        !hasTools &&
        !hasGeneratedUi &&
        !hasWritingBlocks &&
        hasThinking &&
        bodyText.length >= 1200;

    if (useUnifiedPlainSlivers) {
      final doc = _resolveDocBlocks(message.id, bodyText, streaming: isLive);
      if (doc.blocks.isNotEmpty) {
        final slices = <_TranscriptEntry>[];
        final headerKey = ValueKey(message.id);
        final headerBottomLine = isLive
            ? QiaoyueLineTone.accent
            : QiaoyueLineTone.thread;
        slices.add(
          _TranscriptEntry(
            key: headerKey,
            widget: MessageHeaderSlice(
              key: headerKey,
              message: message,
              activeTurn: isRunning,
              bottomLine: headerBottomLine,
              highlighted: highlightedKey == headerKey,
            ),
          ),
        );

        for (var i = 0; i < doc.blocks.length; i++) {
          final block = doc.blocks[i];
          final isLast = i == doc.blocks.length - 1;
          final sliceKey = ValueKey('${message.id}#blk-${block.blockId}');
          final lineTone = isLive && isLast
              ? QiaoyueLineTone.accent
              : QiaoyueLineTone.thread;
          slices.add(
            _TranscriptEntry(
              key: sliceKey,
              widget: MessageMarkdownSlice(
                key: sliceKey,
                text: block.plainText,
                block: block,
                streaming: isLive && !block.settled,
                footnotesById: doc.footnotes,
                topLine: isLive && i == 0 ? QiaoyueLineTone.accent : lineTone,
                bottomLine: lineTone,
                addBottomGap: !isLast,
                isFirstSlice: i == 0,
                isFirstMarkdown: i == 0,
                highlighted: highlightedKey == sliceKey,
              ),
            ),
          );
        }

        final footerKey = ValueKey('${message.id}#footer');
        slices.add(
          _TranscriptEntry(
            key: footerKey,
            widget: MessageFooterSlice(
              key: footerKey,
              message: message,
              isRunning: isRunning,
              showStreamingCursor: isRunning && message.text.isNotEmpty,
              canRegenerate: canRegenerate,
              onRegenerate: onRegenerate,
              branchInfo: branchInfo,
              onSwitchBranch: onSwitchBranch,
              onFork: onForkMessage,
              disableBranchSwitch: disableBranchSwitch,
            ),
          ),
        );
        return slices;
      }
    }

    if (useCompletedThinkingSlivers) {
      final segments = splitMessageContentSegments(message);
      final grouped = groupMessageRenderBlocks(
        message: message,
        segments: segments,
        streaming: false,
      );
      final thinkingCount = segments.whereType<MessageThinkingSegment>().length;
      final slices = <_TranscriptEntry>[];
      final headerKey = ValueKey(message.id);
      slices.add(
        _TranscriptEntry(
          key: headerKey,
          widget: MessageHeaderSlice(
            key: headerKey,
            message: message,
            stepCount: thinkingCount,
            bottomLine: QiaoyueLineTone.thread,
            highlighted: highlightedKey == headerKey,
          ),
        ),
      );

      var textSegIndex = 0;
      var activityIndex = 0;
      var isFirstMarkdown = true;
      for (var g = 0; g < grouped.length; g++) {
        final item = grouped[g];
        final isLastGroup = g == grouped.length - 1;
        if (item case final MessageActivityGroupSpec group) {
          final actKey = ValueKey('${message.id}#act-${activityIndex++}');
          slices.add(
            _TranscriptEntry(
              key: actKey,
              widget: MessageActivitySlice(
                key: actKey,
                conversationId: message.conversationId,
                attachments: widget.attachments,
                spec: group,
              ),
            ),
          );
        } else if (item case final MessageTextSegment segment) {
          final docKey = textSegIndex == 0
              ? message.id
              : '${message.id}#seg-$textSegIndex';
          final doc = _resolveDocBlocks(docKey, segment.text, streaming: false);
          for (var i = 0; i < doc.blocks.length; i++) {
            final block = doc.blocks[i];
            final isLastBlock = i == doc.blocks.length - 1;
            final sliceKey = ValueKey(
              textSegIndex == 0
                  ? '${message.id}#blk-${block.blockId}'
                  : '${message.id}#seg-$textSegIndex-blk-${block.blockId}',
            );
            slices.add(
              _TranscriptEntry(
                key: sliceKey,
                widget: MessageMarkdownSlice(
                  key: sliceKey,
                  text: block.plainText,
                  block: block,
                  footnotesById: doc.footnotes,
                  topLine: QiaoyueLineTone.thread,
                  bottomLine: QiaoyueLineTone.thread,
                  addBottomGap: !isLastBlock || !isLastGroup,
                  isFirstSlice: i == 0,
                  isFirstMarkdown: isFirstMarkdown,
                  highlighted: highlightedKey == sliceKey,
                ),
              ),
            );
            isFirstMarkdown = false;
          }
          textSegIndex++;
        } else if (item case final MessageGeneratedUiSegment segment) {
          final uiKey = ValueKey('${message.id}#ui-${segment.part.blockId}');
          slices.add(
            _TranscriptEntry(
              key: uiKey,
              widget: Padding(
                padding: const EdgeInsets.only(right: AppSpacing.page),
                child: GenerativeUiRailRow(
                  key: uiKey,
                  part: segment.part,
                  conversationId: message.conversationId,
                  messageId: message.id,
                  topLine: QiaoyueLineTone.thread,
                  bottomLine: QiaoyueLineTone.thread,
                ),
              ),
            ),
          );
        } else if (item case final MessageWritingBlockSegment segment) {
          final draftKey = ValueKey(
            '${message.id}#draft-${segment.part.blockId}',
          );
          slices.add(
            _TranscriptEntry(
              key: draftKey,
              widget: Padding(
                padding: const EdgeInsets.only(right: AppSpacing.page),
                child: WritingBlockRailRow(
                  key: draftKey,
                  part: segment.part,
                  conversationId: message.conversationId,
                  messageId: message.id,
                  topLine: QiaoyueLineTone.thread,
                  bottomLine: QiaoyueLineTone.thread,
                ),
              ),
            ),
          );
        }
      }

      if (slices.length > 1) {
        final footerKey = ValueKey('${message.id}#footer');
        slices.add(
          _TranscriptEntry(
            key: footerKey,
            widget: MessageFooterSlice(
              key: footerKey,
              message: message,
              canRegenerate: canRegenerate,
              onRegenerate: onRegenerate,
              branchInfo: branchInfo,
              onSwitchBranch: onSwitchBranch,
              onFork: onForkMessage,
              disableBranchSwitch: disableBranchSwitch,
            ),
          ),
        );
        return slices;
      }
    }

    final bubbleKey = ValueKey(message.id);
    final isUser = message.role == ChatRole.user;
    return [
      _TranscriptEntry(
        key: bubbleKey,
        widget: MessageBubble(
          key: bubbleKey,
          message: message,
          attachments: widget.attachments,
          isRunning: isRunning,
          awaitingBackgroundTasks: awaitingBackgroundTasks,
          showFailure: showFailure,
          windowSize: widget.windowSize,
          trackProcessAnchor: trackProcessAnchor,
          animateUserEntrance: isUser && _newlySentUserIds.contains(message.id),
          userActionsExpanded: isUser ? userActionsExpanded : null,
          isEditing: isEditing,
          onToggleUserActions: isUser
              ? () => _toggleUserActions(message.id)
              : null,
          onDismissUserActions: isUser ? _dismissUserActions : null,
          onEditUserMessage: isUser && onEditUserMessage != null
              ? () => onEditUserMessage(
                  message,
                  resolveMessageAttachments(message, widget.attachments),
                )
              : null,
          branchInfo: branchInfo,
          onSwitchBranch: onSwitchBranch,
          onFork: onForkMessage,
          disableBranchSwitch: disableBranchSwitch,
          highlighted: highlightedKey == bubbleKey,
          onRegenerate: onRegenerate,
          onRetryFailure: onRetryFailure,
          onRetryNow: onRetryNow,
          hasPrecedingAssistant: hasPrecedingAssistant,
          animateFailureEntrance: _newlyArrivedFailureIds.contains(message.id),
        ),
      ),
    ];
  }

  bool _shouldShowReturnButton(ScrollMetrics metrics) {
    if (_followTail || _returningToBottom || _userScrolling) return false;
    if (_pinAnchor != null || widget.isGenerating) {
      return metrics.extentAfter > 8.0;
    }
    return metrics.extentAfter > _returnButtonThreshold;
  }

  bool _needsReturnButtonSync(ScrollMetrics metrics) {
    final shouldShow = _shouldShowReturnButton(metrics);
    if (shouldShow) {
      return !_showReturnToBottom && _returnButtonRevealTimer == null;
    }
    return _showReturnToBottom || _returnButtonRevealTimer != null;
  }

  void _cancelReturnButtonReveal() {
    _returnButtonRevealTimer?.cancel();
    _returnButtonRevealTimer = null;
  }

  void _hideReturnButton({bool rebuild = true}) {
    _cancelReturnButtonReveal();
    if (!_showReturnToBottom) return;
    if (!rebuild || !mounted) {
      _showReturnToBottom = false;
      return;
    }
    setState(() => _showReturnToBottom = false);
  }

  /// 滚动中或回到阈值内立即隐藏并取消计时；停稳满足条件后延迟浮现，避免滑动期间遮挡消息。
  void _syncReturnButton(ScrollMetrics metrics, {bool allowSetState = true}) {
    if (!_shouldShowReturnButton(metrics)) {
      _hideReturnButton(rebuild: allowSetState);
      return;
    }
    if (_showReturnToBottom || _returnButtonRevealTimer != null) return;
    _returnButtonRevealTimer = Timer(
      ChatTranscript.returnButtonRevealDelay,
      () {
        _returnButtonRevealTimer = null;
        if (!mounted || !_scrollController.hasClients) return;
        final position = _scrollController.position;
        if (!position.hasContentDimensions) return;
        if (!_shouldShowReturnButton(position)) return;
        if (!_showReturnToBottom) {
          setState(() => _showReturnToBottom = true);
        }
      },
    );
  }

  void _clearReadingAnchor() {
    _readingAnchorTimer?.cancel();
    _readingAnchorTimer = null;
    _readingAnchor = null;
  }

  void _scheduleReconcile() {
    if (_reconcileScheduled) return;
    _reconcileScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _reconcileScheduled = false;
      if (!mounted || !_scrollController.hasClients) return;
      final position = _scrollController.position;
      if (!position.hasContentDimensions) return;

      // 超大屏短内容时，若尾部锚定导致负方向未填满视口，回退到顶部对齐模式（跳转对齐进行中暂不打断）。
      if (_tailAnchored &&
          _pendingJumpAlignKey == null &&
          position.minScrollExtent >= -0.5) {
        setState(() {
          _tailAnchored = false;
          _anchorIndex = 0;
          _rebuildIndexMaps();
        });
        _scheduleReconcile();
        return;
      }

      if (_pendingPinNewTurn) {
        _pendingPinNewTurn = false;
        if (!_userScrolling && _followTail) {
          final canAnimate =
              !AppMotion.reduce(context) &&
              TickerMode.valuesOf(context).enabled &&
              position.extentAfter > 0.5;
          if (canAnimate) {
            unawaited(_animateToLatest(forNewTurn: true));
            return;
          }
        }
      }

      if (!_userScrolling && !_returningToBottom) {
        var target = _followTail ? position.maxScrollExtent : position.pixels;
        final anchor = _readingAnchor;
        if (anchor != null) {
          if (!anchor.context.mounted) {
            _clearReadingAnchor();
          } else {
            final box = anchor.context.findRenderObject();
            if (box is RenderBox && box.attached && box.hasSize) {
              target =
                  position.pixels +
                  box.localToGlobal(Offset.zero).dy -
                  anchor.y;
            }
            if (AppMotion.reduce(context)) {
              _clearReadingAnchor();
            }
          }
        }
        target = target.clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
        if ((target - position.pixels).abs() > 0.5) {
          _programmaticScroll = true;
          _scrollController.jumpTo(target);
          _programmaticScroll = false;
          if (_pinAnchor != null) {
            _pinAnchor!.lastViewportTop = _rowTopInViewport(
              _pinAnchor!.anchorRowKey,
            );
          }
          // 惰性列表的末端估算会在新行布局后修正，下一帧再对齐实际边界。
          _scheduleReconcile();
        }
      }
      _syncReturnButton(position);
    });
  }

  bool _onContentExpansion(ContentExpansionNotification notification) {
    _pendingPinNewTurn = false;
    _cancelReturnToBottom(stopScroll: true);
    _followTail = false;
    _userScrolling = false;
    _scrollingTowardLatest = false;
    _resetDragTracking();
    _clearReadingAnchor();
    final anchorContext = notification.anchor;
    final box = anchorContext?.mounted == true
        ? anchorContext!.findRenderObject()
        : null;
    if (box is RenderBox && box.attached && box.hasSize) {
      _readingAnchor = (
        context: anchorContext!,
        y: box.localToGlobal(Offset.zero).dy,
      );
      if (!AppMotion.reduce(context)) {
        _readingAnchorTimer = Timer(
          _readingAnchorDuration,
          _clearReadingAnchor,
        );
      }
    }
    _scheduleReconcile();
    return true;
  }

  void _beginUserScroll(ScrollMetrics metrics) {
    _lastUserInputAt = DateTime.now();
    _pendingPinNewTurn = false;
    _cancelPendingJump();
    _clearReadingAnchor();
    _followTail = false;
    if (_userScrolling) return;
    _userScrolling = true;
    _dragStartExtentAfter = metrics.extentAfter;
    _draggedTowardHistory = false;
    _touchedBottomDuringScroll =
        !metrics.outOfRange && metrics.extentAfter <= _bottomThreshold;
  }

  bool _onScroll(ScrollNotification notification) {
    if (_programmaticScroll) return false;
    if (notification.depth != 0) {
      // 用户在内层工具卡片或思考全文区域主动拖动时，暂停外层自动跟底，避免流式输出顶走正在查阅的卡片。
      final isInnerUserDrag =
          (notification is ScrollStartNotification &&
              notification.dragDetails != null) ||
          (notification is ScrollUpdateNotification &&
              notification.dragDetails != null);
      if (isInnerUserDrag) {
        _lastUserInputAt = DateTime.now();
        _pendingPinNewTurn = false;
        _cancelPendingJump();
        _cancelReturnToBottom();
        _clearReadingAnchor();
        _followTail = false;
      }
      return false;
    }
    if (_returningToBottom) {
      final userInput =
          notification is ScrollStartNotification &&
              notification.dragDetails != null ||
          notification is ScrollUpdateNotification &&
              notification.dragDetails != null ||
          notification is UserScrollNotification &&
              notification.direction != ScrollDirection.idle;
      if (!userInput) return false;
      _cancelReturnToBottom();
    }

    // 卡片收起/消失、阶段折叠、键盘或输入栏收缩会导致 maxScrollExtent 瞬间小于 pixels，
    // 进而触发框架内部的 goBallistic(0.0) 越界回弹（dragDetails == null 且 outOfRange）；
    // 这不是用户手势，绝不能中断 _followTail 或把回弹误判为向上回看。
    if (!_userScrolling) {
      final isSystemOutOfRangeCorrection =
          (notification is ScrollStartNotification &&
              notification.dragDetails == null &&
              notification.metrics.outOfRange) ||
          (notification is ScrollUpdateNotification &&
              notification.dragDetails == null &&
              notification.metrics.outOfRange);
      if (isSystemOutOfRangeCorrection) {
        return false;
      }
      if (notification is ScrollEndNotification) {
        _syncReturnButton(notification.metrics);
        if (_followTail && notification.metrics.extentAfter > 0.5) {
          _triggerFollow();
        }
        return false;
      }
    }

    var needsReconcile = false;
    if (notification is ScrollStartNotification) {
      _beginUserScroll(notification.metrics);
    } else if (notification is UserScrollNotification &&
        notification.direction != ScrollDirection.idle) {
      _beginUserScroll(notification.metrics);
      // 正向坐标下 reverse 表示 offset 增大（向最新消息），forward 表示向历史消息。
      final towardLatest = notification.direction == ScrollDirection.reverse;
      _scrollingTowardLatest = towardLatest;
      if (!towardLatest) {
        _draggedTowardHistory = true;
      }
    } else if (notification is ScrollUpdateNotification &&
        _userScrolling &&
        !notification.metrics.outOfRange) {
      _lastUserInputAt = DateTime.now();
      final delta = notification.scrollDelta ?? 0;
      // 同时覆盖内层思考/工具滚到边界后移交给外层的滚动。
      if (delta.abs() > 0.5) {
        final towardLatest = delta > 0;
        _scrollingTowardLatest = towardLatest;
        if (!towardLatest) {
          _draggedTowardHistory = true;
        }
      }
      if (notification.metrics.extentAfter <= _bottomThreshold) {
        _touchedBottomDuringScroll = true;
      }
      if (_pinAnchor != null) {
        _pinAnchor!.lastViewportTop = _rowTopInViewport(
          _pinAnchor!.anchorRowKey,
        );
      }
    } else if (notification is ScrollEndNotification && _userScrolling) {
      _lastUserInputAt = DateTime.now();
      _userScrolling = false;
      final metrics = notification.metrics;
      final startExtentAfter = _dragStartExtentAfter;
      // 比较距底增量而非绝对 pixels，防止拖动中途卡片收起缩小 maxScrollExtent 造成误判。
      final movedAwayFromTail =
          !_scrollingTowardLatest &&
          (_draggedTowardHistory ||
              (startExtentAfter != null &&
                  metrics.extentAfter > startExtentAfter + 0.5));
      if (_pinAnchor != null) {
        // 钉住期间用户主动滑回底部（≤ 6dp）即解除全部钉住并恢复跟随；其余位置自由停驻。
        final returnedToBottom =
            !movedAwayFromTail && metrics.extentAfter <= _unpinBottomThreshold;
        if (returnedToBottom) {
          _followTail = true;
          _scrollingTowardLatest = false;
          _clearPinState();
          _releasePinsEpoch.value++;
        } else {
          _followTail = false;
          _pinAnchor!.lastViewportTop = _rowTopInViewport(
            _pinAnchor!.anchorRowKey,
          );
        }
      } else {
        final attachThreshold = widget.isGenerating && _scrollingTowardLatest
            ? (_touchedBottomDuringScroll
                  ? _streamingTouchedBottomThreshold
                  : _streamingAttachThreshold)
            : _bottomThreshold;
        // 向上回看哪怕只离开底部一小段也不拉回；滑到底部或停在底部时恢复跟随。
        _followTail =
            !(movedAwayFromTail && metrics.extentAfter > 0.5) &&
            metrics.extentAfter <= attachThreshold;
        if (_followTail) _scrollingTowardLatest = false;
      }
      _resetDragTracking();
      needsReconcile = _followTail && metrics.extentAfter > 0.5;
    }
    _syncReturnButton(notification.metrics);
    if (needsReconcile) {
      _triggerFollow();
    }
    return false;
  }

  void _cancelReturnToBottom({bool stopScroll = false}) {
    _pendingPinNewTurn = false;
    if (!_returningToBottom) return;
    _returnScrollRevision++;
    _returningToBottom = false;
    _followTail = false;
    if (stopScroll && _scrollController.hasClients) {
      _programmaticScroll = true;
      _scrollController.jumpTo(_scrollController.position.pixels);
      _programmaticScroll = false;
    }
  }

  bool _ownsReturnScroll(int revision, ScrollPosition position) =>
      mounted &&
      _returningToBottom &&
      revision == _returnScrollRevision &&
      _scrollController.hasClients &&
      identical(position, _scrollController.position);

  Future<void> _returnToBottom() {
    if (_pinAnchor != null) {
      _clearPinState();
      _releasePinsEpoch.value++;
    }
    return _animateToLatest(forNewTurn: false);
  }

  /// 平滑滚动到最新位置：
  /// - `forNewTurn == true`：用户发出新消息后将新消息平滑滚至视口顶部（底下留白）；
  /// - `forNewTurn == false`：用户点击「回到底部」按钮快速顺滑回到末尾。
  Future<void> _animateToLatest({required bool forNewTurn}) async {
    if (_returningToBottom || !_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (!position.hasContentDimensions) return;
    _pendingPinNewTurn = false;
    _clearReadingAnchor();
    _userScrolling = false;
    _scrollingTowardLatest = false;
    _resetDragTracking();
    _hideReturnButton();
    if (AppMotion.reduce(context) || !TickerMode.valuesOf(context).enabled) {
      _followTail = true;
      _scheduleReconcile();
      return;
    }

    _followTail = false;
    _returningToBottom = true;
    final revision = ++_returnScrollRevision;
    var firstLeg = true;
    var legs = 0;
    try {
      while (_ownsReturnScroll(revision, position)) {
        final distance = position.extentAfter;
        if (distance <= 1) {
          _followTail = true;
          break;
        }
        // 跨越大量历史回到底部时，先一步跃迁到距末端约 2.5 屏处，再平滑收尾，
        // 避免遍历构建中间成百上千条历史消息。
        final viewport = math.max(1.0, position.viewportDimension);
        if (firstLeg && distance > viewport * 4) {
          final approachOffset = (position.maxScrollExtent - viewport * 2.5)
              .clamp(position.minScrollExtent, position.maxScrollExtent);
          _programmaticScroll = true;
          position.jumpTo(approachOffset);
          _programmaticScroll = false;
          await WidgetsBinding.instance.endOfFrame;
          if (!_ownsReturnScroll(revision, position)) return;
        }
        final remaining = position.extentAfter;
        if (remaining <= 1) {
          _followTail = true;
          break;
        }
        if (legs >= 4) {
          _followTail = true;
          break;
        }
        final screens = remaining / viewport;
        final milliseconds = firstLeg
            ? (forNewTurn
                  ? (320 + math.sqrt(screens) * 80).round().clamp(320, 520)
                  : (360 + math.sqrt(screens) * 90).round().clamp(360, 620))
            : (screens * 150).round().clamp(100, 240);
        final curve = firstLeg
            ? (forNewTurn
                  ? AppMotion.pageEnterCurve
                  : Curves.easeInOutCubicEmphasized)
            : Curves.easeOutCubic;
        legs++;
        await position.animateTo(
          position.maxScrollExtent,
          duration: Duration(milliseconds: milliseconds),
          curve: curve,
        );
        if (!_ownsReturnScroll(revision, position)) return;
        // 等待惰性消息布局更新实际尾端，剩余距离继续缓停或交棒给平滑跟随。
        await WidgetsBinding.instance.endOfFrame;
        firstLeg = false;
      }
    } finally {
      if (mounted && revision == _returnScrollRevision) {
        _returningToBottom = false;
        if (_followTail) {
          _triggerFollow();
        } else {
          _scheduleReconcile();
        }
      }
    }
  }

  Widget _buildTopSpacerSliver() {
    final extra = widget.extraTopPaddingListenable;
    if (extra == null) {
      return SliverToBoxAdapter(
        child: SizedBox(height: AppSpacing.m + widget.topPadding),
      );
    }
    return SliverToBoxAdapter(
      child: ValueListenableBuilder<double>(
        valueListenable: extra,
        builder: (_, extraTop, _) =>
            SizedBox(height: AppSpacing.m + widget.topPadding + extraTop),
      ),
    );
  }

  Widget _buildBottomSpacerSliver() {
    final dynamicBottom = widget.bottomPaddingListenable;
    if (dynamicBottom == null) {
      return SliverToBoxAdapter(
        child: SizedBox(height: AppSpacing.m + widget.bottomPadding),
      );
    }
    return SliverToBoxAdapter(
      child: ValueListenableBuilder<double>(
        valueListenable: dynamicBottom,
        builder: (_, bottom, _) => SizedBox(height: AppSpacing.m + bottom),
      ),
    );
  }

  Widget _buildTurnTailSpacerSliver() => TurnTailSpacerSliver(
    metrics: _turnMetrics,
    version: _turnMetrics.version,
    baseTopSpacerHeight: AppSpacing.m + widget.topPadding,
    baseBottomSpacerHeight: AppSpacing.m + widget.bottomPadding,
    extraTopListenable: widget.extraTopPaddingListenable,
    dynamicBottomListenable: widget.bottomPaddingListenable,
    bottomGap: AppSpacing.m,
  );

  Widget _buildTrackedEntry(_TranscriptEntry entry) => TurnItemHeightTracker(
    key: TurnEntrySlotKey(entry.key),
    metrics: _turnMetrics,
    entryKey: entry.key,
    tracked: _turnMetrics.isTracked(entry.key),
    entryRegistry: _entryBoxes,
    child: entry.widget,
  );

  List<Widget> _buildSlivers() {
    final topSpacer = _buildTopSpacerSliver();
    final bottomSpacer = _buildBottomSpacerSliver();
    final turnTailSpacer = _buildTurnTailSpacerSliver();

    if (!_tailAnchored) {
      final forwardIndices = _forwardIndices;
      final entries = _entries;
      return [
        topSpacer,
        SliverList(
          delegate: SliverChildBuilderDelegate(
            (context, index) => _buildTrackedEntry(entries[index]),
            childCount: entries.length,
            findChildIndexCallback: (key) => forwardIndices[key],
          ),
        ),
        bottomSpacer,
        turnTailSpacer,
      ];
    }

    final entries = _entries;
    final anchor = _anchorIndex.clamp(0, entries.length);
    final reverseIndices = _reverseIndices;
    final forwardIndices = _forwardIndices;
    final forwardCount = entries.length - anchor;

    return [
      topSpacer,
      if (anchor > 0)
        SliverList(
          delegate: SliverChildBuilderDelegate(
            (context, index) => _buildTrackedEntry(entries[anchor - 1 - index]),
            childCount: anchor,
            findChildIndexCallback: (key) => reverseIndices[key],
          ),
        ),
      SliverList(
        key: _centerKey,
        delegate: SliverChildBuilderDelegate(
          (context, index) => _buildTrackedEntry(entries[anchor + index]),
          childCount: forwardCount,
          findChildIndexCallback: (key) => forwardIndices[key],
        ),
      ),
      bottomSpacer,
      turnTailSpacer,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final returnButton = ChatReturnToBottomButton(
      key: ValueKey('return-to-bottom-${widget.conversationId}'),
      visible: _showReturnToBottom,
      onPressed: _returnToBottom,
    );
    final dynamicBottom = widget.bottomPaddingListenable;

    return ChatMarkdownMediaScope(
      attachments: widget.attachments,
      workingDirectory: widget.workingDirectory,
      allowedLocalRoots: widget.allowedLocalRoots,
      guestPathMappings: widget.guestPathMappings,
      child: ChatTranscriptChoreographyScope(
        beadController: _beadController,
        releasePinsEpoch: _releasePinsEpoch,
        processAnchorTracker: _processAnchorTracker,
        onPinUpdated: _onPinUpdated,
        onPinCleared: _onPinCleared,
        onRequestFollow: _onRequestFollow,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 840),
            child: Stack(
              key: _viewportKey,
              fit: StackFit.expand,
              children: [
                NotificationListener<SizeChangedLayoutNotification>(
                  onNotification: (_) {
                    if (_readingAnchor != null) {
                      _scheduleReconcile();
                    } else if (_pinAnchor != null && !_followTail) {
                      _schedulePinCompensation();
                    } else if (_followTail &&
                        _scrollController.hasClients &&
                        _scrollController.position.hasContentDimensions &&
                        _scrollController.position.extentAfter > 0.5) {
                      _scheduleReconcile();
                    }
                    return false;
                  },
                  child: NotificationListener<ScrollMetricsNotification>(
                    onNotification: (notification) {
                      if (notification.depth == 0 && !_programmaticScroll) {
                        if (_readingAnchor != null) {
                          _scheduleReconcile();
                        } else if (_pinAnchor != null && !_followTail) {
                          _schedulePinCompensation();
                        } else if ((_followTail &&
                                notification.metrics.extentAfter > 0.5) ||
                            (_tailAnchored &&
                                notification.metrics.minScrollExtent >= -0.5) ||
                            _needsReturnButtonSync(notification.metrics)) {
                          _scheduleReconcile();
                        }
                      }
                      return false;
                    },
                    child: NotificationListener<ScrollNotification>(
                      onNotification: _onScroll,
                      child: NotificationListener<ContentExpansionNotification>(
                        onNotification: _onContentExpansion,
                        child: Listener(
                          // 手指按下或滚轮向上回滚即刻交出滚动控制权，绝不和用户抢滚动。
                          onPointerDown: (_) {
                            _lastUserInputAt = DateTime.now();
                            _clearReadingAnchor();
                            _cancelPendingJump();
                            _cancelReturnToBottom();
                          },
                          onPointerSignal: (event) {
                            if (event is PointerScrollEvent) {
                              _lastUserInputAt = DateTime.now();
                              _clearReadingAnchor();
                              if (event.scrollDelta.dy < 0) {
                                _pendingPinNewTurn = false;
                                _cancelPendingJump();
                                _cancelReturnToBottom();
                                _followTail = false;
                              }
                            }
                          },
                          child: GestureDetector(
                            behavior: HitTestBehavior.translucent,
                            onTap: _selectedUserMessageId == null
                                ? null
                                : _dismissUserActions,
                            child: RepaintBoundary(
                              child: CustomScrollView(
                                key: ValueKey(
                                  'transcript-${widget.conversationId}',
                                ),
                                controller: _scrollController,
                                scrollCacheExtent:
                                    const ScrollCacheExtent.pixels(
                                      _cacheExtent,
                                    ),
                                anchor: _tailAnchored ? 1.0 : 0.0,
                                center: _tailAnchored ? _centerKey : null,
                                slivers: _buildSlivers(),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                TurnBeadFlightOverlay(controller: _beadController),
                Positioned(
                  right: AppSpacing.l,
                  bottom: dynamicBottom == null
                      ? AppSpacing.m + widget.bottomPadding
                      : 0,
                  child: dynamicBottom == null
                      ? returnButton
                      : ValueListenableBuilder<double>(
                          valueListenable: dynamicBottom,
                          child: returnButton,
                          builder: (_, bottom, child) => Padding(
                            padding: EdgeInsets.only(
                              bottom: AppSpacing.m + bottom,
                            ),
                            child: child,
                          ),
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

abstract interface class _TranscriptScrollDelegate {
  /// 在 `RenderViewport.performLayout()` 的同一 layout pass 内计算目标滚动偏移，
  /// 返回非空且与当前偏移有差值时立即 `correctPixels` 并重跑布局，在绘制前消除一切跳动。
  double? resolveSameFramePixels({
    required double currentPixels,
    required double minScrollExtent,
    required double maxScrollExtent,
    required double viewportDimension,
    required bool isIdle,
    required bool hasContentDimensions,
  });
}

class _TranscriptScrollController extends ScrollController {
  _TranscriptScrollController({required this.delegate})
    : super(keepScrollOffset: false);

  final _TranscriptScrollDelegate delegate;

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _TranscriptScrollPosition(
    physics: physics,
    context: context,
    initialPixels: initialScrollOffset,
    keepScrollOffset: keepScrollOffset,
    oldPosition: oldPosition,
    debugLabel: debugLabel,
    delegate: delegate,
  );
}

class _TranscriptScrollPosition extends ScrollPositionWithSingleContext {
  _TranscriptScrollPosition({
    required super.physics,
    required super.context,
    required this.delegate,
    super.initialPixels,
    super.keepScrollOffset,
    super.oldPosition,
    super.debugLabel,
  });

  /// 单次 layout pass 内最多允许的同帧校正轮次，防止极端估测抖动导致无限重排。
  static const _maxSameFrameCorrections = 4;

  final _TranscriptScrollDelegate delegate;
  int _sameFrameCorrections = 0;

  @override
  bool applyViewportDimension(double viewportDimension) {
    _sameFrameCorrections = 0;
    return super.applyViewportDimension(viewportDimension);
  }

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    if (hasPixels &&
        hasViewportDimension &&
        minScrollExtent.isFinite &&
        maxScrollExtent.isFinite &&
        minScrollExtent <= maxScrollExtent &&
        _sameFrameCorrections < _maxSameFrameCorrections) {
      final target = delegate.resolveSameFramePixels(
        currentPixels: pixels,
        minScrollExtent: minScrollExtent,
        maxScrollExtent: maxScrollExtent,
        viewportDimension: viewportDimension,
        isIdle: activity is IdleScrollActivity || activity == null,
        hasContentDimensions: hasContentDimensions,
      );
      if (target != null && (target - pixels).abs() > 0.01) {
        _sameFrameCorrections++;
        correctPixels(target);
        return false;
      }
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }
}
