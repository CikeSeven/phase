import 'package:flutter/material.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../data/models/attachment.dart';
import '../../data/models/chat_message.dart';
import '../../core/widgets/icons/icons.dart';

/// 输入栏当前正在编辑重发的目标用户消息快照。
///
/// [revision] 在每次点击「编辑」时递增，确保重复编辑同一条消息时也能重新回填原文与聚焦输入框。
class ChatEditingTarget {
  const ChatEditingTarget({
    required this.message,
    required this.attachments,
    required this.revision,
  });

  final ChatMessage message;
  final List<Attachment> attachments;
  final int revision;

  /// 用于单行引用的预览文本：折叠换行与多余空白，无正文时回退展示附件名称。
  String get previewText {
    final normalized = message.text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (normalized.isNotEmpty) return normalized;
    if (attachments.isEmpty) return '空消息';
    if (attachments.length == 1) return attachments.first.name;
    return '${attachments.first.name} 等 ${attachments.length} 个附件';
  }
}

/// 从输入栏上半部分背后伸出的单行编辑引用栏。
///
/// 视觉沿用旧版后台任务面板的分层结构：`user` 浅石底 + `1dp line` 顶/左右描边 +
/// 顶部 `16dp` 圆角，底部向下方输入表面后方延伸 `-24dp`，与前景 `surface` 输入栏自然衔接。
/// 右侧提供取消图标按钮，点按取消编辑重发并清空输入。
class ChatEditingBanner extends StatefulWidget {
  const ChatEditingBanner({
    required this.target,
    required this.onCancel,
    this.disabled = false,
    super.key,
  });

  final ChatEditingTarget? target;
  final VoidCallback onCancel;
  final bool disabled;

  @override
  State<ChatEditingBanner> createState() => _ChatEditingBannerState();
}

class _ChatEditingBannerState extends State<ChatEditingBanner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: AppMotion.expansionOpen,
    reverseDuration: AppMotion.menuClose,
    value: widget.target != null ? 1 : 0,
  );
  // 收起用翻转令牌起手即收；CurvedAnimation 锁定本轮方向，中途反向不跳变。
  late final CurvedAnimation _height = CurvedAnimation(
    parent: _controller,
    curve: AppMotion.criticalCurve,
    reverseCurve: AppMotion.criticalFastReverseCurve,
  );
  late final CurvedAnimation _fade = CurvedAnimation(
    parent: _controller,
    curve: const Interval(0, 1 / 2.2, curve: Curves.easeOut),
    reverseCurve: const Interval(1 - 1 / 2.2, 1, curve: Curves.easeIn),
  );
  ChatEditingTarget? _displayedTarget;
  bool _reduced = false;

  bool get _visible => widget.target != null;

  @override
  void initState() {
    super.initState();
    _displayedTarget = widget.target;
    _controller.addStatusListener(_onStatusChanged);
  }

  void _onStatusChanged(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && !_visible && mounted) {
      setState(() => _displayedTarget = null);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = AppMotion.reduce(context);
    if (_reduced) {
      _controller.value = _visible ? 1 : 0;
      if (!_visible) _displayedTarget = null;
    }
  }

  @override
  void didUpdateWidget(covariant ChatEditingBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.target != null) {
      _displayedTarget = widget.target;
    }
    if ((oldWidget.target != null) != _visible) {
      if (_reduced) {
        _controller.value = _visible ? 1 : 0;
        if (!_visible) _displayedTarget = null;
      } else if (_visible) {
        _controller.forward();
      } else {
        _controller.reverse();
      }
    }
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_onStatusChanged);
    _height.dispose();
    _fade.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shown = _displayedTarget;
    if (shown == null || (!_visible && _controller.isDismissed)) {
      return const SizedBox.shrink();
    }
    final qy = context.qy;

    final row = Material(
      type: MaterialType.transparency,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.m + 2,
          2,
          AppSpacing.xs,
          2,
        ),
        child: Row(
          children: [
            ExcludeSemantics(
              child: QiaoyueIcon(QiaoyueIcons.edit, size: 14, color: qy.ink2),
            ),
            const SizedBox(width: AppSpacing.s),
            Expanded(
              child: AnimatedSwitcher(
                duration: _reduced ? Duration.zero : AppMotion.effects,
                switchInCurve: Curves.easeOut,
                // switchOutCurve 被倒放：easeIn 倒放即起手即淡的 easeOut 淡出。
                switchOutCurve: Curves.easeIn,
                layoutBuilder: (currentChild, previousChildren) => Stack(
                  alignment: AlignmentDirectional.centerStart,
                  children: [...previousChildren, ?currentChild],
                ),
                child: Align(
                  key: ValueKey('${shown.message.id}-${shown.revision}'),
                  alignment: AlignmentDirectional.centerStart,
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: '编辑消息：',
                          style: TextStyle(
                            fontSize: 13,
                            height: 18 / 13,
                            fontWeight: FontWeight.w600,
                            color: qy.ink2,
                          ),
                        ),
                        TextSpan(
                          text: shown.previewText,
                          style: TextStyle(
                            fontSize: 13,
                            height: 18 / 13,
                            fontWeight: FontWeight.w400,
                            color: qy.ink,
                          ),
                        ),
                      ],
                    ),
                    key: const ValueKey('chat-editing-preview'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.xs),
            IconButton(
              key: const ValueKey('chat-cancel-edit'),
              tooltip: '取消编辑',
              style: IconButton.styleFrom(
                minimumSize: const Size.square(40),
                maximumSize: const Size.square(40),
                padding: EdgeInsets.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                foregroundColor: qy.ink2,
                shape: const RoundedRectangleBorder(
                  borderRadius: AppRadius.innerAll,
                ),
              ),
              onPressed: widget.disabled ? null : widget.onCancel,
              icon: const QiaoyueIcon(QiaoyueIcons.close, size: 15),
            ),
          ],
        ),
      ),
    );

    final background = Positioned(
      left: 0,
      right: 0,
      top: 0,
      bottom: -24,
      child: DecoratedBox(
        key: const ValueKey('chat-editing-banner-surface'),
        decoration: BoxDecoration(
          color: qy.user,
          borderRadius: const BorderRadius.vertical(
            top: Radius.circular(AppRadius.panel),
          ),
          border: Border(
            top: BorderSide(color: qy.line, width: 1),
            left: BorderSide(color: qy.line, width: 1),
            right: BorderSide(color: qy.line, width: 1),
          ),
        ),
      ),
    );

    if (_reduced) {
      return RepaintBoundary(
        key: const ValueKey('chat-editing-banner'),
        child: Stack(clipBehavior: Clip.none, children: [background, row]),
      );
    }

    return ExcludeFocus(
      excluding: !_visible,
      child: IgnorePointer(
        ignoring: !_visible,
        child: ExcludeSemantics(
          excluding: !_visible,
          child: RepaintBoundary(
            key: const ValueKey('chat-editing-banner'),
            child: AnimatedBuilder(
              animation: _controller,
              child: row,
              builder: (context, child) {
                final heightFactor = _height.value.clamp(0.0, 1.0);
                final opacity = _fade.value;
                return Opacity(
                  opacity: opacity,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      background,
                      ClipRect(
                        child: Align(
                          alignment: Alignment.topCenter,
                          heightFactor: heightFactor,
                          child: child,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
