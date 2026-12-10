import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/app_control_style.dart';
import '../../../../core/theme/qiaoyue_colors.dart';
import '../../../../core/widgets/app_breathing_dots.dart';
import '../../../../core/widgets/app_expansion.dart';
import '../../../../core/widgets/app_loading_indicator.dart';
import '../../../../core/widgets/app_snack_bar.dart';
import '../../../../data/models/side_ask.dart';
import '../../../../data/repositories/side_ask_repository.dart';
import '../../../chat/chat_markdown.dart';
import 'side_ask_controller.dart';
import '../../../../core/widgets/icons/icons.dart';

/// 单条侧问线程的流式问答消息列表（沿用巧月用户气泡 + 助手无气泡排版）。
class SideAskMessageList extends ConsumerStatefulWidget {
  const SideAskMessageList({
    required this.threadId,
    required this.onRetry,
    super.key,
  });

  final String threadId;
  final VoidCallback onRetry;

  @override
  ConsumerState<SideAskMessageList> createState() => _SideAskMessageListState();
}

class _SideAskMessageListState extends ConsumerState<SideAskMessageList> {
  final ScrollController _scrollController = ScrollController();
  int _lastMessageCount = 0;
  int _lastLiveLength = 0;
  double? _lastViewportHeight;
  bool _stickToBottom = true;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScrollChanged);
  }

  @override
  void didUpdateWidget(covariant SideAskMessageList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.threadId != widget.threadId) {
      _lastMessageCount = 0;
      _lastLiveLength = 0;
      _lastViewportHeight = null;
      _stickToBottom = true;
    }
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScrollChanged);
    _scrollController.dispose();
    super.dispose();
  }

  void _onScrollChanged() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    _stickToBottom = pos.maxScrollExtent - pos.pixels <= 80;
  }

  void _scrollToBottomPostFrame({required bool force}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final position = _scrollController.position;
      final nearBottom =
          _stickToBottom || position.maxScrollExtent - position.pixels <= 140;
      if (force || nearBottom) {
        _scrollController.jumpTo(position.maxScrollExtent);
      }
    });
  }

  void _maybeAutoScroll(int messageCount, int liveLength) {
    final addedMessage = messageCount > _lastMessageCount;
    final grewStream = liveLength > _lastLiveLength;
    _lastMessageCount = messageCount;
    _lastLiveLength = liveLength;
    if (!addedMessage && !grewStream) return;
    _scrollToBottomPostFrame(force: addedMessage);
  }

  Future<void> _copyText(String content) async {
    final clean = content.trim();
    if (clean.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: clean));
    if (!mounted || Scaffold.maybeOf(context) == null) return;
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(buildAppSnackBar(content: const Text('已复制回答')));
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final messagesAsync = ref.watch(sideAskMessagesProvider(widget.threadId));
    final live = ref.watch(
      sideAskControllerProvider.select((map) => map[widget.threadId]),
    );

    return messagesAsync.when(
      loading: () => const Center(child: AppLoadingIndicator()),
      error: (_, _) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            '读取侧问消息失败，请返回重试。',
            style: TextStyle(fontSize: 14, color: qy.ink2),
          ),
        ),
      ),
      data: (messages) {
        final liveLen =
            (live?.content.length ?? 0) + (live?.reasoning.length ?? 0);
        _maybeAutoScroll(messages.length, liveLen);

        if (messages.isEmpty) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                '在下方输入想追问的内容。',
                style: TextStyle(fontSize: 14, color: qy.ink2),
              ),
            ),
          );
        }

        return LayoutBuilder(
          builder: (context, constraints) {
            final height = constraints.maxHeight;
            if (_lastViewportHeight != null &&
                height < _lastViewportHeight! &&
                _stickToBottom) {
              _scrollToBottomPostFrame(force: false);
            }
            _lastViewportHeight = height;
            return ListView.separated(
              key: ValueKey('workbench-sideask-messages-${widget.threadId}'),
              controller: _scrollController,
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
              itemCount: messages.length,
              separatorBuilder: (_, _) => const SizedBox(height: 16),
              itemBuilder: (context, index) {
                final msg = messages[index];
                final isLast = index == messages.length - 1;
                if (msg.isUser) {
                  return _SideAskUserBubble(message: msg);
                }
                final matchingLive =
                    live != null && live.assistantMessageId == msg.id
                    ? live
                    : null;
                return _SideAskAssistantBlock(
                  message: msg,
                  live: matchingLive,
                  canRetry: isLast && live == null,
                  onCopy: (text) => _copyText(text),
                  onRetry: widget.onRetry,
                );
              },
            );
          },
        );
      },
    );
  }
}

class _SideAskUserBubble extends StatelessWidget {
  const _SideAskUserBubble({required this.message});

  final SideAskMessage message;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth * 0.82;
        return Align(
          alignment: Alignment.centerRight,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: qy.user,
                borderRadius: BorderRadius.circular(12),
              ),
              child: SelectableText(
                message.content,
                style: TextStyle(fontSize: 15, height: 24 / 15, color: qy.ink),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _SideAskAssistantBlock extends StatefulWidget {
  const _SideAskAssistantBlock({
    required this.message,
    required this.live,
    required this.canRetry,
    required this.onCopy,
    required this.onRetry,
  });

  final SideAskMessage message;
  final SideAskLiveStream? live;
  final bool canRetry;
  final ValueChanged<String> onCopy;
  final VoidCallback onRetry;

  @override
  State<_SideAskAssistantBlock> createState() => _SideAskAssistantBlockState();
}

class _SideAskAssistantBlockState extends State<_SideAskAssistantBlock> {
  bool _reasoningExpanded = false;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final live = widget.live;
    final isStreaming = live != null;
    final content = live != null ? live.content : widget.message.content;
    final reasoning = live != null
        ? live.reasoning
        : (widget.message.reasoning ?? '');
    final status = isStreaming
        ? SideAskMessageStatus.streaming
        : widget.message.status;

    final dotColor = switch (status) {
      SideAskMessageStatus.streaming => qy.accent,
      SideAskMessageStatus.failed => qy.err,
      SideAskMessageStatus.completed ||
      SideAskMessageStatus.cancelled => qy.thread,
    };
    final statusLabel = switch (status) {
      SideAskMessageStatus.streaming =>
        reasoning.trim().isNotEmpty && content.trim().isEmpty ? '思考中…' : '回复中…',
      SideAskMessageStatus.cancelled => '已停止',
      SideAskMessageStatus.failed => '回复失败',
      SideAskMessageStatus.completed => null,
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: dotColor,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '相月',
              style: QiaoyueTypography.serif(
                fontSize: 13.5,
                height: 20,
                fontWeight: FontWeight.w600,
                color: qy.ink,
              ),
            ),
            if (statusLabel != null) ...[
              const SizedBox(width: 8),
              Text(
                statusLabel,
                style: TextStyle(
                  fontSize: 12,
                  height: 18 / 12,
                  color: status == SideAskMessageStatus.failed
                      ? qy.err
                      : (status == SideAskMessageStatus.streaming
                            ? qy.accent
                            : qy.ink2),
                ),
              ),
            ],
          ],
        ),
        if (reasoning.trim().isNotEmpty) ...[
          const SizedBox(height: 8),
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () =>
                setState(() => _reasoningExpanded = !_reasoningExpanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AppExpansionArrow(
                    expanded: _reasoningExpanded,
                    color: qy.ink2,
                    size: 14,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    isStreaming ? '思考过程（实时）' : '思考过程',
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 18 / 12.5,
                      color: qy.ink2,
                    ),
                  ),
                ],
              ),
            ),
          ),
          AppExpansionBody(
            expanded: _reasoningExpanded,
            builder: (_) => Container(
              margin: const EdgeInsets.only(top: 4),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: qy.code,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: qy.line),
              ),
              child: SelectableText(
                reasoning.trim(),
                style: TextStyle(fontSize: 13, height: 20 / 13, color: qy.ink3),
              ),
            ),
          ),
        ],
        const SizedBox(height: 6),
        if (isStreaming && content.trim().isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 4),
            child: AppBreathingDots(label: '正在生成侧问回复'),
          )
        else if (content.trim().isNotEmpty)
          SelectionArea(
            child: ChatMarkdown(text: content, streaming: isStreaming),
          ),
        if (status == SideAskMessageStatus.failed) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: qy.errBg,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: qy.errBorder),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: QiaoyueIcon(
                        QiaoyueIcons.error,
                        size: 15,
                        color: qy.err,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        widget.message.errorMessage?.trim().isNotEmpty == true
                            ? widget.message.errorMessage!.trim()
                            : '侧问回复未能完成，请重试。',
                        style: TextStyle(
                          fontSize: 13,
                          height: 19 / 13,
                          color: qy.err,
                        ),
                      ),
                    ),
                  ],
                ),
                if (widget.canRetry) ...[
                  const SizedBox(height: 10),
                  FilledButton(
                    key: ValueKey('sideask-retry-${widget.message.id}'),
                    style: AppControlStyle.inkPrimary(context, compact: true),
                    onPressed: widget.onRetry,
                    child: const Text('重试'),
                  ),
                ],
              ],
            ),
          ),
        ],
        if (!isStreaming && content.trim().isNotEmpty) ...[
          const SizedBox(height: 4),
          Row(
            children: [
              Semantics(
                button: true,
                label: '复制回答',
                child: Tooltip(
                  message: '复制回答',
                  child: InkWell(
                    key: ValueKey('sideask-copy-${widget.message.id}'),
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => widget.onCopy(content),
                    child: SizedBox(
                      width: 32,
                      height: 36,
                      child: Center(
                        child: QiaoyueIcon(
                          QiaoyueIcons.copy,
                          size: 15,
                          color: qy.ink2,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (widget.canRetry &&
                  status == SideAskMessageStatus.cancelled) ...[
                const SizedBox(width: 4),
                Semantics(
                  button: true,
                  label: '重新生成',
                  child: Tooltip(
                    message: '重新生成',
                    child: InkWell(
                      key: ValueKey('sideask-retry-${widget.message.id}'),
                      borderRadius: BorderRadius.circular(8),
                      onTap: widget.onRetry,
                      child: SizedBox(
                        width: 32,
                        height: 36,
                        child: Center(
                          child: QiaoyueIcon(
                            QiaoyueIcons.retry,
                            size: 15,
                            color: qy.ink2,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ],
    );
  }
}
