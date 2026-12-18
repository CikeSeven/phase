import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/error/failure.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_loading_indicator.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/icons/icons.dart';
import '../../data/models/attachment.dart';
import 'content_file_saver.dart';

/// 复制正文到剪贴板；成功时不弹 Toast（由按钮原位复制动效回执），仅失败时提示。
Future<bool> copyContentText(BuildContext context, String text) async {
  try {
    await Clipboard.setData(ClipboardData(text: text));
    return true;
  } on PlatformException {
    if (context.mounted) _showFeedback(context, '复制失败，请重试');
    return false;
  }
}

void _showFeedback(BuildContext context, String message) {
  ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(buildAppSnackBar(content: Text(message)));
}

/// 巧月 32×40 紧凑图标操作按钮栏（复制 / 保存 / 分叉 / 重新生成 / 尾随分支切换）。
///
/// 使用 [MaterialTapTargetSize.shrinkWrap] 避免移动端 48dp 隐式扩张拉大相邻图标间距；
/// 32dp 宽搭配 16dp 图标可保持 16dp 视觉间隔且按钮热区无缝衔接。
class ContentToolbox extends StatelessWidget {
  const ContentToolbox({
    this.text,
    this.attachment,
    this.onFork,
    this.forkMessageId,
    this.forkBusy = false,
    this.onRegenerate,
    this.trailing,
    super.key,
  });

  static const double buttonWidth = 32;
  static const double buttonHeight = 40;
  static const double iconSize = 16;

  final String? text;
  final Attachment? attachment;
  final VoidCallback? onFork;
  final String? forkMessageId;
  final bool forkBusy;
  final VoidCallback? onRegenerate;
  final Widget? trailing;

  static ButtonStyle compactButtonStyle(BuildContext context) {
    final qy = context.qy;
    return IconButton.styleFrom(
      minimumSize: const Size(buttonWidth, buttonHeight),
      maximumSize: const Size(buttonWidth, buttonHeight),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.standard,
      foregroundColor: qy.ink2,
      shape: const RoundedRectangleBorder(borderRadius: AppRadius.innerAll),
    );
  }

  @override
  Widget build(BuildContext context) {
    final buttonStyle = compactButtonStyle(context);
    final hasLeadingButtons =
        (text?.trim().isNotEmpty ?? false) ||
        attachment != null ||
        onFork != null ||
        onRegenerate != null;
    return Wrap(
      spacing: 0,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (text case final content? when content.trim().isNotEmpty)
          ContentCopyButton(
            buttonKey: const ValueKey('copy-message'),
            text: content,
            style: buttonStyle,
          ),
        if (attachment case final file?) _SaveButton(attachment: file),
        if (onFork != null)
          IconButton(
            key: ValueKey(
              forkMessageId == null
                  ? 'fork-message'
                  : 'fork-message-$forkMessageId',
            ),
            tooltip: '从此处分叉',
            style: buttonStyle,
            onPressed: forkBusy ? null : onFork,
            icon: forkBusy
                ? const AppLoadingIndicator.small(semanticsLabel: '正在分叉会话')
                : const QiaoyueIcon(QiaoyueIcons.fork, size: iconSize),
          ),
        if (onRegenerate != null)
          IconButton(
            key: const ValueKey('regenerate-message'),
            tooltip: '重新生成',
            style: buttonStyle,
            onPressed: onRegenerate,
            icon: const QiaoyueIcon(QiaoyueIcons.regenerate, size: iconSize),
          ),
        if (trailing case final tail?)
          Padding(
            padding: EdgeInsets.only(left: hasLeadingButtons ? 2 : 0),
            child: tail,
          ),
      ],
    );
  }
}

/// 紧凑消息复制图标按钮：写入剪贴板后在原位播放 `QiaoyueMotions.copy` 丝线动效，
/// 成功时不弹 Toast，仅在剪贴板写入失败时提示。
class ContentCopyButton extends StatefulWidget {
  const ContentCopyButton({
    required this.text,
    this.buttonKey,
    this.tooltip = '复制文本',
    this.copiedTooltip = '已复制',
    this.style,
    this.iconSize = ContentToolbox.iconSize,
    this.active = true,
    this.onFeedbackFinished,
    super.key,
  });

  final String text;
  final Key? buttonKey;
  final String tooltip;
  final String copiedTooltip;
  final ButtonStyle? style;
  final double iconSize;

  /// 外层容器是否处于可见交互态；收起或切走时取消回执计时，避免滞后触发 [onFeedbackFinished]。
  final bool active;
  final VoidCallback? onFeedbackFinished;

  @override
  State<ContentCopyButton> createState() => _ContentCopyButtonState();
}

class _ContentCopyButtonState extends State<ContentCopyButton> {
  Timer? _feedbackTimer;
  bool _copying = false;
  bool _copied = false;
  int _copyRevision = 0;

  void _resetFeedback() {
    _feedbackTimer?.cancel();
    _feedbackTimer = null;
    _copied = false;
  }

  @override
  void didUpdateWidget(covariant ContentCopyButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text || (oldWidget.active && !widget.active)) {
      _resetFeedback();
    }
  }

  @override
  void dispose() {
    _feedbackTimer?.cancel();
    super.dispose();
  }

  Future<void> _handleCopy() async {
    if (_copying || !widget.active) return;
    _copying = true;
    final snapshot = widget.text;
    try {
      final copied = await copyContentText(context, snapshot);
      if (!mounted || !widget.active || widget.text != snapshot) return;
      _feedbackTimer?.cancel();
      if (!copied) {
        if (_copied) setState(() => _copied = false);
        return;
      }
      setState(() {
        _copied = true;
        _copyRevision++;
      });
      _feedbackTimer = Timer(QiaoyueMotions.copy.duration, () {
        _feedbackTimer = null;
        if (!mounted || !widget.active) return;
        setState(() => _copied = false);
        widget.onFeedbackFinished?.call();
      });
    } finally {
      _copying = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Semantics(
      liveRegion: _copied,
      child: IconButton(
        key: widget.buttonKey,
        tooltip: _copied ? widget.copiedTooltip : widget.tooltip,
        style: widget.style ?? ContentToolbox.compactButtonStyle(context),
        onPressed: _handleCopy,
        icon: QiaoyueAnimatedIcon.trigger(
          QiaoyueMotions.copy,
          trigger: _copied ? _copyRevision : null,
          icon: _copied ? QiaoyueIcons.confirm : QiaoyueIcons.copy,
          size: widget.iconSize,
          color: _copied ? qy.ready : qy.ink2,
        ),
      ),
    );
  }
}

class _SaveButton extends StatefulWidget {
  const _SaveButton({required this.attachment});

  final Attachment attachment;

  @override
  State<_SaveButton> createState() => _SaveButtonState();
}

class _SaveButtonState extends State<_SaveButton> {
  bool _saving = false;

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final saved = await saveContentFile(widget.attachment);
      if (mounted && saved) _showFeedback(context, '已保存文件');
    } on Failure catch (error) {
      if (mounted) _showFeedback(context, error.userMessage);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return IconButton(
      key: ValueKey('save-content-${widget.attachment.id}'),
      tooltip: switch (widget.attachment.mimeType) {
        final mime when mime.startsWith('image/') => '保存图片',
        final mime when mime.startsWith('video/') => '保存视频',
        _ => '保存文件',
      },
      style: ContentToolbox.compactButtonStyle(context),
      onPressed: _saving ? null : _save,
      icon: _saving
          ? const AppLoadingIndicator.small(semanticsLabel: '正在保存')
          : const QiaoyueIcon(
              QiaoyueIcons.exportOut,
              size: ContentToolbox.iconSize,
            ),
    );
  }
}
