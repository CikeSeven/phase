import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/icons/icons.dart';
import '../../data/models/attachment.dart';
import '../../data/models/chat_message.dart';
import '../../data/models/message_part.dart';
import '../content/content_toolbox.dart';
import '../generative_ui/widgets/ui_event_bubble.dart';
import 'attachment_chips.dart';
import 'branch_switcher.dart';
import 'chat_selection_area.dart';
import 'message_branch_tree.dart';
import 'user_message_text.dart';

/// 巧月用户消息气泡：
/// - 输入：用户消息、解析后的附件、错误态、入场动画开关、同级分支元信息及左侧操作栏受控状态。
/// - 输出：右对齐最大 78% 宽色块，支持长按选中文本（与助手消息一致）、超 6 行默认折叠并末行渐隐
///   且底部靠左提供展开/收起、点按正文在气泡左上角顶对齐展开编辑/复制，存在同级编辑分支时在气泡下方
///   右对齐展示 `< 1/2 >` 分支切换器。
/// - 副作用：触发剪贴板复制、编辑重发、分支切换回调或清理页面文本选区。
class UserMessageBubble extends StatefulWidget {
  const UserMessageBubble({
    required this.message,
    required this.attachments,
    required this.isError,
    required this.animateEntrance,
    this.actionsExpanded,
    this.isEditing = false,
    this.onToggleActions,
    this.onDismissActions,
    this.onEdit,
    this.branchInfo,
    this.onSwitchBranch,
    this.disableBranchSwitch = false,
    this.highlighted = false,
    super.key,
  });

  final ChatMessage message;
  final List<Attachment> attachments;
  final bool isError;
  final bool animateEntrance;

  /// 由消息列表统一协调的左侧按钮展开态；为 null 时退回气泡内部独立开关（便于单测与独立挂载）。
  final bool? actionsExpanded;

  /// 该条消息当前正处于输入框的编辑重发目标态。
  final bool isEditing;

  final VoidCallback? onToggleActions;
  final VoidCallback? onDismissActions;
  final VoidCallback? onEdit;

  /// 同级编辑分支元信息；`hasSiblings == true` 时在气泡下方右对齐渲染切换器。
  final MessageBranchInfo? branchInfo;
  final ValueChanged<String>? onSwitchBranch;
  final bool disableBranchSwitch;

  /// 全文搜索定位命中的短暂高亮态。
  final bool highlighted;

  @override
  State<UserMessageBubble> createState() => _UserMessageBubbleState();
}

class _UserMessageBubbleState extends State<UserMessageBubble>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: AppMotion.userMsgIn,
    value: widget.animateEntrance ? 0 : 1,
  );
  bool _started = false;
  bool _localExpanded = false;

  bool get _isExpanded => widget.actionsExpanded ?? _localExpanded;

  bool get _hasText {
    for (final part in widget.message.parts) {
      if (part is TextPart && part.text.isNotEmpty) return true;
    }
    return false;
  }

  bool get _hasCopyableText {
    for (final part in widget.message.parts) {
      if (part is TextPart && part.text.trim().isNotEmpty) return true;
    }
    return false;
  }

  bool get _hasAnyAction => _hasCopyableText || widget.onEdit != null;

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
  void didUpdateWidget(covariant UserMessageBubble oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.message.id != widget.message.id && _localExpanded) {
      _localExpanded = false;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _dismissActions() {
    if (widget.actionsExpanded != null) {
      widget.onDismissActions?.call();
    } else if (_localExpanded) {
      setState(() => _localExpanded = false);
    }
  }

  void _handleBubbleTap() {
    final selection = ChatSelectionScope.maybeOf(context);
    if (selection != null && selection.hasSelection) {
      selection.clearSelection();
      return;
    }
    if (!_hasAnyAction) return;
    if (widget.actionsExpanded != null) {
      widget.onToggleActions?.call();
    } else {
      setState(() => _localExpanded = !_localExpanded);
    }
  }

  void _handleEdit() {
    _dismissActions();
    ChatSelectionScope.maybeOf(context)?.clearSelection();
    widget.onEdit?.call();
  }

  void _handleSemanticsCopy() {
    _dismissActions();
    unawaited(copyContentText(context, widget.message.text));
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final reduced = AppMotion.reduce(context);
    final hasText = _hasText;
    final hasCopyableText = _hasCopyableText;
    final bubbleEvents = [
      for (final p in widget.message.parts)
        if (p is UiEventPart && p.kind != UiEventKind.stateSnapshot) p,
    ];
    final snapshotEvents = [
      for (final p in widget.message.parts)
        if (p is UiEventPart && p.kind == UiEventKind.stateSnapshot) p,
    ];
    final userText = hasText
        ? [
            for (final p in widget.message.parts)
              if (p is TextPart && p.text.isNotEmpty) p.text,
          ].join('\n')
        : '';
    final showActions = _isExpanded && _hasAnyAction;
    final showOutline = showActions || widget.isEditing || widget.highlighted;
    final outlineColor = widget.isError
        ? qy.errBorder
        : widget.highlighted
        ? qy.accent
        : qy.outline;
    final hasSiblings = widget.branchInfo?.hasSiblings ?? false;

    final customActions = <CustomSemanticsAction, VoidCallback>{
      if (widget.onEdit != null)
        const CustomSemanticsAction(label: '编辑消息'): _handleEdit,
      if (hasCopyableText)
        const CustomSemanticsAction(label: '复制消息'): _handleSemanticsCopy,
    };

    Widget bubbleMaterial = Material(
      color: widget.isError
          ? qy.errBg
          : widget.highlighted
          ? qy.halo
          : qy.user,
      animationDuration: reduced ? Duration.zero : AppMotion.colorTransition,
      shape: RoundedRectangleBorder(
        borderRadius: AppRadius.controlAll,
        side: BorderSide(
          color: showOutline ? outlineColor : Colors.transparent,
          width: 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: ValueKey('user-message-bubble-${widget.message.id}'),
        borderRadius: AppRadius.controlAll,
        onTap: _hasAnyAction ? _handleBubbleTap : null,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.attachments.isNotEmpty)
              Padding(
                padding: EdgeInsets.fromLTRB(
                  14,
                  10,
                  14,
                  userText.isNotEmpty || bubbleEvents.isNotEmpty
                      ? AppSpacing.s
                      : 10,
                ),
                child: SelectionContainer.disabled(
                  child: MessageAttachments(attachments: widget.attachments),
                ),
              ),
            if (userText.isNotEmpty)
              UserMessageText(
                messageId: widget.message.id,
                text: userText,
                style: TextStyle(
                  fontSize: 15,
                  height: 24 / 15,
                  color: widget.isError ? qy.err : qy.ink,
                ),
                toggleColor: widget.isError ? qy.err : qy.ink2,
                topPadding: widget.attachments.isNotEmpty ? 0 : 10,
                bottomPadding: bubbleEvents.isNotEmpty ? 0 : 10,
              ),
            if (bubbleEvents.isNotEmpty)
              Padding(
                padding: EdgeInsets.fromLTRB(
                  14,
                  userText.isNotEmpty
                      ? AppSpacing.xs
                      : (widget.attachments.isNotEmpty ? 0 : 10),
                  14,
                  10,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var i = 0; i < bubbleEvents.length; i++) ...[
                      if (i > 0) const SizedBox(height: AppSpacing.xs),
                      SelectionContainer.disabled(
                        child: UiEventPartView(part: bubbleEvents[i]),
                      ),
                    ],
                  ],
                ),
              ),
          ],
        ),
      ),
    );

    // ChatSelectionArea 放在 InkWell 外层：短按由内层 InkWell 胜出展开操作按钮，
    // 长按因 InkWell 未注册长按识别器，直接交由 SelectionArea 选中文本。
    if (userText.isNotEmpty) {
      bubbleMaterial = ChatSelectionArea(child: bubbleMaterial);
    }

    final bubble = Semantics(
      customSemanticsActions: customActions.isEmpty ? null : customActions,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          AppSpacing.page,
          AppSpacing.s,
          AppSpacing.page,
          hasSiblings ? AppSpacing.xs : AppSpacing.s,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            LayoutBuilder(
              builder: (context, constraints) => Row(
                mainAxisAlignment: MainAxisAlignment.end,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _UserMessageActionCluster(
                    messageId: widget.message.id,
                    visible: showActions,
                    canEdit: widget.onEdit != null,
                    copyText: hasCopyableText ? widget.message.text : null,
                    onEdit: _handleEdit,
                    onCopyFeedbackFinished: _dismissActions,
                  ),
                  Flexible(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: constraints.maxWidth * 0.78,
                      ),
                      child: bubbleMaterial,
                    ),
                  ),
                ],
              ),
            ),
            for (final snap in snapshotEvents) UiEventPartView(part: snap),
            if (hasSiblings)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: BranchSwitcher(
                  branchInfo: widget.branchInfo!,
                  onSwitchToRoot: widget.onSwitchBranch,
                  disabled: widget.disableBranchSwitch,
                ),
              ),
          ],
        ),
      ),
    );

    if (!widget.animateEntrance || reduced) return bubble;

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

/// 用户消息左侧顶对齐的编辑/复制操作按钮组，沿临界弹簧自气泡左缘滑出。
class _UserMessageActionCluster extends StatefulWidget {
  const _UserMessageActionCluster({
    required this.messageId,
    required this.visible,
    required this.canEdit,
    required this.copyText,
    required this.onEdit,
    required this.onCopyFeedbackFinished,
  });

  final String messageId;
  final bool visible;
  final bool canEdit;
  final String? copyText;
  final VoidCallback onEdit;
  final VoidCallback onCopyFeedbackFinished;

  @override
  State<_UserMessageActionCluster> createState() =>
      _UserMessageActionClusterState();
}

class _UserMessageActionClusterState extends State<_UserMessageActionCluster>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: AppMotion.expansionOpen,
    reverseDuration: AppMotion.menuClose,
    value: widget.visible ? 1 : 0,
  );
  // 收起用翻转令牌起手即收；CurvedAnimation 锁定本轮方向，中途反向不跳变。
  late final CurvedAnimation _reveal = CurvedAnimation(
    parent: _controller,
    curve: AppMotion.criticalCurve,
    reverseCurve: AppMotion.criticalFastReverseCurve,
  );
  late final CurvedAnimation _fade = CurvedAnimation(
    parent: _controller,
    curve: const Interval(0, 1 / 1.8, curve: Curves.easeOut),
    reverseCurve: const Interval(1 - 1 / 1.8, 1, curve: Curves.easeIn),
  );
  bool _reduced = false;

  @override
  void initState() {
    super.initState();
    _controller.addStatusListener(_onStatusChanged);
  }

  void _onStatusChanged(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && mounted) {
      setState(() {});
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = AppMotion.reduce(context);
    if (_reduced) {
      _controller.value = widget.visible ? 1 : 0;
    }
  }

  @override
  void didUpdateWidget(covariant _UserMessageActionCluster oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visible != widget.visible) {
      if (_reduced) {
        _controller.value = widget.visible ? 1 : 0;
      } else if (widget.visible) {
        _controller.forward();
      } else {
        _controller.reverse();
      }
    }
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_onStatusChanged);
    _reveal.dispose();
    _fade.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.visible && _controller.isDismissed) {
      return const SizedBox.shrink();
    }
    final buttonStyle = ContentToolbox.compactButtonStyle(context);
    final buttons = Padding(
      // 40dp 按钮搭配 2dp 顶边距：单行 44dp 气泡下恰好居中，多行气泡下紧贴气泡顶缘。
      padding: const EdgeInsets.only(right: AppSpacing.xs, top: 2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.canEdit)
            IconButton(
              key: ValueKey('edit-user-message-${widget.messageId}'),
              tooltip: '编辑消息',
              style: buttonStyle,
              onPressed: widget.onEdit,
              icon: const QiaoyueIcon(
                QiaoyueIcons.edit,
                size: ContentToolbox.iconSize,
              ),
            ),
          if (widget.copyText case final text?)
            ContentCopyButton(
              buttonKey: ValueKey('copy-user-message-${widget.messageId}'),
              text: text,
              style: buttonStyle,
              active: widget.visible,
              onFeedbackFinished: widget.onCopyFeedbackFinished,
            ),
        ],
      ),
    );

    if (_reduced) {
      return widget.visible ? buttons : const SizedBox.shrink();
    }

    return ExcludeFocus(
      excluding: !widget.visible,
      child: IgnorePointer(
        ignoring: !widget.visible,
        child: ExcludeSemantics(
          excluding: !widget.visible,
          child: AnimatedBuilder(
            animation: _controller,
            child: buttons,
            builder: (context, child) {
              final t = _reveal.value.clamp(0.0, 1.0);
              final opacity = _fade.value;
              return ClipRect(
                child: Align(
                  alignment: Alignment.topRight,
                  widthFactor: t,
                  child: Opacity(
                    opacity: opacity,
                    child: Transform.translate(
                      offset: Offset(6 * (1 - t), 0),
                      child: child,
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
