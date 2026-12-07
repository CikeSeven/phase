import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/app_breathing_dots.dart';
import '../../../core/widgets/content_expansion_notification.dart';
import '../../../data/models/attachment.dart';
import '../../../data/models/chat_message.dart';
import '../../../data/models/message_part.dart';
import 'chat_markdown_blocks.dart';
import 'chat_retry_message.dart';
import 'chat_return_to_bottom_button.dart';
import 'message_bubble.dart';

class _TranscriptEntry {
  const _TranscriptEntry({required this.key, required this.widget});

  final Key key;
  final Widget widget;
}

/// 一条消息的虚拟化切片缓存项：记录生成它时的输入，用于判断能否复用。
class _CachedMessageEntries {
  const _CachedMessageEntries({
    required this.message,
    required this.attachments,
    required this.isRunning,
    required this.showFailure,
    required this.canRegenerate,
    required this.onRegenerate,
    required this.entries,
  });

  final ChatMessage message;
  final Map<String, Attachment> attachments;
  final bool isRunning;
  final bool showFailure;
  final bool canRegenerate;
  final Future<void> Function()? onRegenerate;
  final List<_TranscriptEntry> entries;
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
    this.onRegenerate,
    this.isGenerating = false,
    this.topPadding = 0,
    this.bottomPadding = 0,
    this.extraTopPaddingListenable,
    this.bottomPaddingListenable,
  });

  final String conversationId;
  final List<ChatMessage> messages;

  /// 会话附件索引，随消息的 Part 引用还原成文件。
  final Map<String, Attachment> attachments;

  /// 从原用户消息重新生成最后一整轮回答；生成中时不提供。
  final Future<void> Function()? onRegenerate;

  /// 当前会话的整轮运行仍活动；工具轮收口或请求间隙不代表运行已结束。
  final bool isGenerating;

  /// 顶栏（以及未传 [extraTopPaddingListenable] 时的运行提示）高度。
  final double topPadding;

  /// 预留给悬浮输入栏的高度，末条消息可滚出遮挡区。
  final double bottomPadding;

  /// 动态运行提示高度，变更仅刷新顶部占位 sliver，不重建整个列表。
  final ValueListenable<double>? extraTopPaddingListenable;

  /// 动态输入栏高度，变更仅刷新底部占位与回到底部按钮位置，不重建消息树。
  final ValueListenable<double>? bottomPaddingListenable;

  @override
  State<ChatTranscript> createState() => _ChatTranscriptState();
}

class _ChatTranscriptState extends State<ChatTranscript>
    with SingleTickerProviderStateMixin {
  /// 判定「还在底部」的容差：惯性回弹与亚像素抖动不解除底部跟随。
  static const _bottomThreshold = 8.0;

  /// 显示「回到底部」按钮的最小回看距离，避免轻扫一下就出现按钮。
  static const _returnButtonThreshold = 96.0;

  /// 超过此切片数量时启用尾部锚定双向视口，避免首屏从 index 0 线性布局到末端。
  static const _tailAnchorThreshold = 16;

  /// 适度预热视口上下各约半屏内容，减少快速惯性滑动时的首次解析抖动。
  static const _cacheExtent = 480.0;

  final _scrollController = ScrollController(keepScrollOffset: false);
  final _centerKey = UniqueKey();

  final _messageCache = <String, _CachedMessageEntries>{};
  final _knownMessageIds = <String>{};
  final _newlySentUserIds = <String>{};
  List<_TranscriptEntry> _entries = const [];
  Map<Key, int> _reverseIndices = const {};
  Map<Key, int> _forwardIndices = const {};

  Ticker? _followTicker;
  Duration? _followLastElapsed;
  int _followIdleFrames = 0;

  bool _tailAnchored = false;
  int _anchorIndex = 0;

  bool _followTail = true;
  bool _userScrolling = false;
  bool _reconcileScheduled = false;
  bool _programmaticScroll = false;
  bool _showReturnToBottom = false;
  bool _scrollingTowardLatest = false;
  bool _returningToBottom = false;
  int _returnScrollRevision = 0;

  /// 本次手势开始时的滚动位置与「是否被拖离尾部」，用于判断松手后
  /// 该不该恢复底部跟随（停在底部上方的回看不应该被拉回去）。
  double? _dragStartPixels;
  bool _draggedAway = false;
  ({BuildContext context, double y})? _readingAnchor;

  @override
  void initState() {
    super.initState();
    for (final m in widget.messages) {
      _knownMessageIds.add(m.id);
    }
    _rebuildEntries();
    _initAnchorForConversation();
    _rebuildIndexMaps();
    widget.extraTopPaddingListenable?.addListener(_onDynamicPaddingChanged);
    widget.bottomPaddingListenable?.addListener(_onDynamicPaddingChanged);
    _scheduleReconcile();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (AppMotion.reduce(context)) {
      _stopFollowTicker();
    }
    if (_returningToBottom && AppMotion.reduce(context)) {
      _cancelReturnToBottom(stopScroll: true);
      _followTail = true;
      _scheduleReconcile();
    }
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
        oldWidget.isGenerating != widget.isGenerating ||
        oldWidget.onRegenerate != widget.onRegenerate;

    if (conversationChanged) {
      _stopFollowTicker();
      _cancelReturnToBottom();
      _messageCache.clear();
      _knownMessageIds
        ..clear()
        ..addAll(widget.messages.map((m) => m.id));
      _newlySentUserIds.clear();
      _readingAnchor = null;
      _followTail = true;
      _userScrolling = false;
      _showReturnToBottom = false;
      _scrollingTowardLatest = false;
      _dragStartPixels = null;
      _draggedAway = false;
    } else if (!identical(oldWidget.messages, widget.messages)) {
      // 同会话新发出的用户消息启用 420ms 标准弹簧抬升入场，历史消息不重播。
      for (final m in widget.messages) {
        if (_knownMessageIds.add(m.id) && m.role == ChatRole.user) {
          _newlySentUserIds.add(m.id);
        }
      }
    }

    if (inputsChanged) {
      if (!conversationChanged && _tryFastUpdateTail(oldWidget)) {
        // 仅末尾流式消息增量更新：零全表扫描，零反向索引重建。
      } else {
        final oldAnchor = _anchorIndex;
        final oldReverseHead = _tailAnchored ? _snapshotReversePrefix() : null;
        _rebuildEntries();
        if (conversationChanged) {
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
      }
    }

    if (conversationChanged ||
        inputsChanged ||
        oldWidget.topPadding != widget.topPadding ||
        oldWidget.bottomPadding != widget.bottomPadding) {
      if (_followTail || _readingAnchor != null) {
        if (_shouldUseSmoothFollow) {
          _ensureFollowTicker();
        } else {
          _scheduleReconcile();
        }
      }
    }
    if (!widget.isGenerating) {
      _stopFollowTicker();
    }
  }

  bool get _shouldUseSmoothFollow =>
      mounted &&
      widget.isGenerating &&
      _followTail &&
      !_userScrolling &&
      !_returningToBottom &&
      _readingAnchor == null &&
      !AppMotion.reduce(context) &&
      TickerMode.valuesOf(context).enabled;

  void _ensureFollowTicker() {
    if (!_shouldUseSmoothFollow) {
      _stopFollowTicker();
      return;
    }
    _followIdleFrames = 0;
    _followTicker ??= createTicker(_onFollowTick);
    if (!_followTicker!.isActive) {
      _followLastElapsed = null;
      _followTicker!.start();
    }
  }

  void _stopFollowTicker() {
    _followTicker?.stop();
    _followLastElapsed = null;
    _followIdleFrames = 0;
  }

  /// 对齐交互原型 `followStep`：内容沿弹簧长高或折展时按帧平滑插值贴底，不跳帧。
  void _onFollowTick(Duration elapsed) {
    if (!_shouldUseSmoothFollow || !_scrollController.hasClients) {
      _stopFollowTicker();
      return;
    }
    final position = _scrollController.position;
    if (!position.hasContentDimensions) return;
    final dtSec = _followLastElapsed == null
        ? (1 / 60)
        : ((elapsed - _followLastElapsed!).inMicroseconds / 1000000.0).clamp(
            0.001,
            0.05,
          );
    _followLastElapsed = elapsed;

    final diff = position.maxScrollExtent - position.pixels;
    if (diff.abs() > 0.5) {
      _followIdleFrames = 0;
      final factor = 1.0 - math.pow(1.0 - 0.22, dtSec * 60.0);
      final step = diff.abs() < 2.0 ? diff : diff * factor;
      final target = (position.pixels + step).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      _programmaticScroll = true;
      _scrollController.jumpTo(target);
      _programmaticScroll = false;
      _syncReturnButton(position);
    } else {
      _followIdleFrames++;
      if (_followIdleFrames >= 4) {
        _stopFollowTicker();
      }
    }
  }

  @override
  void dispose() {
    _followTicker?.dispose();
    widget.extraTopPaddingListenable?.removeListener(_onDynamicPaddingChanged);
    widget.bottomPaddingListenable?.removeListener(_onDynamicPaddingChanged);
    _scrollController.dispose();
    super.dispose();
  }

  void _onDynamicPaddingChanged() {
    if (!mounted) return;
    if (_followTail || _readingAnchor != null) {
      _scheduleReconcile();
    }
  }

  void _initAnchorForConversation() {
    if (_entries.length > _tailAnchorThreshold) {
      _tailAnchored = true;
      // 保留末项在正向 sliver 中，流式增长与末条卡片展开均向下扩展，不扰动上方历史坐标。
      _anchorIndex = _entries.length - 1;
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

  /// 流式增量快路径：若仅末尾一条消息变化且仍占单个切片，O(1) 就地更新尾部。
  bool _tryFastUpdateTail(ChatTranscript oldWidget) {
    final oldMsgs = oldWidget.messages;
    final newMsgs = widget.messages;
    final count = newMsgs.length;
    if (count < 2 ||
        oldMsgs.length != count ||
        !identical(oldWidget.attachments, widget.attachments) ||
        oldWidget.isGenerating != widget.isGenerating ||
        oldWidget.onRegenerate != widget.onRegenerate ||
        (widget.isGenerating && newMsgs.last.role == ChatRole.user) ||
        _entries.isEmpty) {
      return false;
    }
    for (var i = 0; i < count - 1; i++) {
      if (!identical(oldMsgs[i], newMsgs[i])) return false;
    }
    final oldTailCached = _messageCache[oldMsgs.last.id];
    if (oldTailCached == null || oldTailCached.entries.length != 1) {
      return false;
    }
    final oldTailKey = oldTailCached.entries.single.key;
    if (_entries.last.key != oldTailKey) return false;

    final updatedEntries = _entriesForMessage(count - 1);
    if (updatedEntries.length != 1) return false;
    final updated = updatedEntries.single;
    _entries[_entries.length - 1] = updated;
    if (updated.key != oldTailKey) {
      _rebuildForwardIndexMap();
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
    if (widget.isGenerating && messages.last.role == ChatRole.user) {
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
      forwardMap[_entries[i].key] = i - start;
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
        reverseMap[_entries[anchor - 1 - i].key] = i;
      }
      _reverseIndices = reverseMap;
    }
    _rebuildForwardIndexMap();
  }

  List<_TranscriptEntry> _entriesForMessage(int index) {
    final messages = widget.messages;
    final message = messages[index];
    final following = index + 1 < messages.length ? messages[index + 1] : null;
    final showFailure =
        following?.role != ChatRole.system ||
        following?.status != MessageStatus.failed;
    final isRunning = widget.isGenerating && index == messages.length - 1;
    // 只有分支最后一条回答可以重新生成。
    final canRegenerate =
        widget.onRegenerate != null &&
        !widget.isGenerating &&
        message.role == ChatRole.assistant &&
        index == messages.length - 1;
    final effectiveOnRegenerate = canRegenerate ? widget.onRegenerate : null;

    final cached = _messageCache[message.id];
    if (cached != null &&
        identical(cached.message, message) &&
        identical(cached.attachments, widget.attachments) &&
        cached.isRunning == isRunning &&
        cached.showFailure == showFailure &&
        cached.canRegenerate == canRegenerate &&
        cached.onRegenerate == effectiveOnRegenerate) {
      return cached.entries;
    }

    final built = _buildEntriesForMessage(
      message: message,
      isRunning: isRunning,
      showFailure: showFailure,
      canRegenerate: canRegenerate,
      onRegenerate: effectiveOnRegenerate,
    );
    _messageCache[message.id] = _CachedMessageEntries(
      message: message,
      attachments: widget.attachments,
      isRunning: isRunning,
      showFailure: showFailure,
      canRegenerate: canRegenerate,
      onRegenerate: effectiveOnRegenerate,
      entries: built,
    );
    return built;
  }

  List<_TranscriptEntry> _buildEntriesForMessage({
    required ChatMessage message,
    required bool isRunning,
    required bool showFailure,
    required bool canRegenerate,
    required Future<void> Function()? onRegenerate,
  }) {
    final isError = showFailure && message.status == MessageStatus.failed;
    final hasTools = message.parts.any(
      (part) => part is ToolCallPart || part is IncompleteToolCallPart,
    );
    final canVirtualize =
        message is! ChatRetryMessage &&
        message.role == ChatRole.assistant &&
        !isRunning &&
        !isError &&
        !hasTools &&
        message.status != MessageStatus.streaming &&
        messageTextLength(message) >
            ChatMarkdownBlocks.virtualizeThresholdChars;

    if (canVirtualize) {
      final segments = splitMessageContentSegments(message);
      final blocks = groupMessageRenderBlocks(
        message: message,
        segments: segments,
        streaming: false,
      );
      final bodySpecs = <Object>[];
      for (final block in blocks) {
        if (block case final MessageTextSegment textSegment) {
          if (textSegment.text.length > ChatMarkdownBlocks.targetChunkChars) {
            bodySpecs.addAll(ChatMarkdownBlocks.splitChunks(textSegment.text));
          } else {
            bodySpecs.add(textSegment.text);
          }
        } else {
          bodySpecs.add(block);
        }
      }

      if (bodySpecs.length >= 3) {
        final slices = <_TranscriptEntry>[];
        final headerKey = ValueKey(message.id);
        slices.add(
          _TranscriptEntry(
            key: headerKey,
            widget: MessageHeaderSlice(key: headerKey, message: message),
          ),
        );

        var assignedFirstMarkdown = false;
        final firstSegmentIsText =
            segments.isNotEmpty && segments.first is MessageTextSegment;
        for (var i = 0; i < bodySpecs.length; i++) {
          final spec = bodySpecs[i];
          final addBottomGap = i < bodySpecs.length - 1;
          final sliceKey = ValueKey('${message.id}#slice-$i');
          if (spec is String) {
            final isFirst = !assignedFirstMarkdown && firstSegmentIsText;
            assignedFirstMarkdown = true;
            slices.add(
              _TranscriptEntry(
                key: sliceKey,
                widget: MessageMarkdownSlice(
                  key: sliceKey,
                  text: spec,
                  addBottomGap: addBottomGap,
                  isFirstMarkdown: isFirst,
                ),
              ),
            );
          } else if (spec is MessageActivityGroupSpec) {
            slices.add(
              _TranscriptEntry(
                key: sliceKey,
                widget: MessageActivitySlice(
                  key: sliceKey,
                  conversationId: message.conversationId,
                  attachments: widget.attachments,
                  spec: spec,
                  addBottomGap: addBottomGap,
                ),
              ),
            );
          }
        }

        final footerKey = ValueKey('${message.id}#footer');
        slices.add(
          _TranscriptEntry(
            key: footerKey,
            widget: MessageFooterSlice(
              key: footerKey,
              message: message,
              canRegenerate: canRegenerate,
              onRegenerate: onRegenerate,
            ),
          ),
        );
        return slices;
      }
    }

    final bubbleKey = ValueKey(message.id);
    return [
      _TranscriptEntry(
        key: bubbleKey,
        widget: MessageBubble(
          key: bubbleKey,
          message: message,
          attachments: widget.attachments,
          isRunning: isRunning,
          showFailure: showFailure,
          animateUserEntrance:
              message.role == ChatRole.user &&
              _newlySentUserIds.contains(message.id),
          onRegenerate: onRegenerate,
        ),
      ),
    ];
  }

  bool _shouldShowReturnButton(ScrollMetrics metrics) =>
      !_followTail &&
      !_returningToBottom &&
      _scrollingTowardLatest &&
      metrics.extentAfter > _returnButtonThreshold;

  void _syncReturnButton(ScrollMetrics metrics) {
    final showButton = _shouldShowReturnButton(metrics);
    if (showButton != _showReturnToBottom) {
      setState(() => _showReturnToBottom = showButton);
    }
  }

  void _scheduleReconcile() {
    if (_reconcileScheduled) return;
    _reconcileScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _reconcileScheduled = false;
      if (!mounted || !_scrollController.hasClients) return;
      final position = _scrollController.position;
      if (!position.hasContentDimensions) return;

      // 超大屏短内容时，若尾部锚定导致负方向未填满视口，回退到顶部对齐模式。
      if (_tailAnchored && position.minScrollExtent >= -0.5) {
        setState(() {
          _tailAnchored = false;
          _anchorIndex = 0;
          _rebuildIndexMaps();
        });
        _scheduleReconcile();
        return;
      }

      if (!_userScrolling && !_returningToBottom) {
        var target = _followTail ? position.maxScrollExtent : position.pixels;
        final anchor = _readingAnchor;
        _readingAnchor = null;
        if (anchor != null && anchor.context.mounted) {
          final box = anchor.context.findRenderObject();
          if (box is RenderBox && box.attached && box.hasSize) {
            target =
                position.pixels + box.localToGlobal(Offset.zero).dy - anchor.y;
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
          // 惰性列表的末端估算会在新行布局后修正，下一帧再对齐实际边界。
          _scheduleReconcile();
        }
      }
      _syncReturnButton(position);
    });
  }

  bool _onContentExpansion(ContentExpansionNotification notification) {
    _stopFollowTicker();
    _cancelReturnToBottom(stopScroll: true);
    _followTail = false;
    _userScrolling = false;
    _scrollingTowardLatest = false;
    final box = notification.anchor.findRenderObject();
    _readingAnchor = box is RenderBox && box.attached && box.hasSize
        ? (context: notification.anchor, y: box.localToGlobal(Offset.zero).dy)
        : null;
    _scheduleReconcile();
    return true;
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0 || _programmaticScroll) return false;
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
    var needsReconcile = false;
    if (notification is ScrollStartNotification) {
      _stopFollowTicker();
      _readingAnchor = null;
      _userScrolling = true;
      _followTail = false;
      _dragStartPixels = notification.metrics.pixels;
      // 用户想继续贴底时（例如在底部上滑想看内容），放开后仍应跟随。
      _draggedAway = false;
    } else if (notification is UserScrollNotification &&
        notification.direction != ScrollDirection.idle) {
      _stopFollowTicker();
      _readingAnchor = null;
      _userScrolling = true;
      _followTail = false;
      // 正向坐标下 reverse 表示 offset 增大，即向最新消息滚动。
      _scrollingTowardLatest =
          notification.direction == ScrollDirection.reverse;
    } else if (notification is ScrollUpdateNotification &&
        _userScrolling &&
        !notification.metrics.outOfRange) {
      final delta = notification.scrollDelta ?? 0;
      // 同时覆盖内层思考/工具滚到边界后移交给外层的滚动。
      if (delta.abs() > 0.5) _scrollingTowardLatest = delta > 0;
    } else if (notification is ScrollEndNotification && _userScrolling) {
      _userScrolling = false;
      final metrics = notification.metrics;
      // 手势是否把列表拖离了尾部：底部回弹不改变滚动位置，不算拖开。
      final start = _dragStartPixels;
      if (start != null && metrics.pixels < start - 0.5) {
        _draggedAway = true;
      }
      // 只有停在底部（且整段手势没往上拖）才恢复跟随；停在底部上方的
      // 一小段距离同样算"用户在回看"，不把视图拉回去。
      _followTail = !_draggedAway && metrics.extentAfter <= _bottomThreshold;
      if (_followTail) _scrollingTowardLatest = false;
      _dragStartPixels = null;
      needsReconcile = _followTail && metrics.extentAfter > 0.5;
    }
    _syncReturnButton(notification.metrics);
    if (needsReconcile) {
      if (_shouldUseSmoothFollow) {
        _ensureFollowTicker();
      } else {
        _scheduleReconcile();
      }
    }
    return false;
  }

  void _cancelReturnToBottom({bool stopScroll = false}) {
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

  Future<void> _returnToBottom() async {
    if (_returningToBottom || !_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (!position.hasContentDimensions) return;
    _readingAnchor = null;
    _userScrolling = false;
    _scrollingTowardLatest = false;
    _dragStartPixels = null;
    _draggedAway = false;
    setState(() => _showReturnToBottom = false);
    if (AppMotion.reduce(context)) {
      _followTail = true;
      _scheduleReconcile();
      return;
    }

    _followTail = false;
    _returningToBottom = true;
    final revision = ++_returnScrollRevision;
    var firstLeg = true;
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
        final screens = remaining / viewport;
        final milliseconds = firstLeg
            ? (360 + math.sqrt(screens) * 90).round().clamp(360, 620)
            : (screens * 150).round().clamp(100, 240);
        await position.animateTo(
          position.maxScrollExtent,
          duration: Duration(milliseconds: milliseconds),
          curve: firstLeg
              ? Curves.easeInOutCubicEmphasized
              : Curves.easeOutCubic,
        );
        if (!_ownsReturnScroll(revision, position)) return;
        // 等待惰性消息布局更新实际尾端，剩余距离继续缓停，而不是最后跳一下。
        await WidgetsBinding.instance.endOfFrame;
        firstLeg = false;
      }
    } finally {
      if (mounted && revision == _returnScrollRevision) {
        _returningToBottom = false;
        _scheduleReconcile();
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

  List<Widget> _buildSlivers() {
    final topSpacer = _buildTopSpacerSliver();
    final bottomSpacer = _buildBottomSpacerSliver();

    if (!_tailAnchored) {
      final forwardIndices = _forwardIndices;
      final entries = _entries;
      return [
        topSpacer,
        SliverList(
          delegate: SliverChildBuilderDelegate(
            (context, index) => entries[index].widget,
            childCount: entries.length,
            findChildIndexCallback: (key) => forwardIndices[key],
          ),
        ),
        bottomSpacer,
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
            (context, index) => entries[anchor - 1 - index].widget,
            childCount: anchor,
            findChildIndexCallback: (key) => reverseIndices[key],
          ),
        ),
      SliverList(
        key: _centerKey,
        delegate: SliverChildBuilderDelegate(
          (context, index) => entries[anchor + index].widget,
          childCount: forwardCount,
          findChildIndexCallback: (key) => forwardIndices[key],
        ),
      ),
      bottomSpacer,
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

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 840),
        child: Stack(
          fit: StackFit.expand,
          children: [
            NotificationListener<SizeChangedLayoutNotification>(
              onNotification: (_) {
                if (_shouldUseSmoothFollow) {
                  _ensureFollowTicker();
                } else if (_followTail || _readingAnchor != null) {
                  _scheduleReconcile();
                }
                return false;
              },
              child: NotificationListener<ScrollMetricsNotification>(
                onNotification: (notification) {
                  if (notification.depth == 0) {
                    if (_shouldUseSmoothFollow) {
                      _ensureFollowTicker();
                    } else if (_followTail ||
                        _readingAnchor != null ||
                        (_tailAnchored &&
                            notification.metrics.minScrollExtent >= -0.5) ||
                        _shouldShowReturnButton(notification.metrics) !=
                            _showReturnToBottom) {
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
                      // 手指按下即撤销续滚，避免 animateTo 完成后再次抢走手势。
                      onPointerDown: (_) => _cancelReturnToBottom(),
                      child: RepaintBoundary(
                        child: CustomScrollView(
                          key: ValueKey('transcript-${widget.conversationId}'),
                          controller: _scrollController,
                          scrollCacheExtent: const ScrollCacheExtent.pixels(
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
                        padding: EdgeInsets.only(bottom: AppSpacing.m + bottom),
                        child: child,
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
