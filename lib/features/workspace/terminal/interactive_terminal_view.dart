import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:xterm2/xterm.dart';

import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_snack_bar.dart';
import 'qiaoyue_terminal_theme.dart';
import 'terminal_backend.dart';
import 'terminal_session.dart';
import '../../../core/widgets/icons/icons.dart';

/// 巧月风格交互式 PTY 终端视图。
///
/// 由三部分组成：
/// 1. 紧凑状态顶栏（后端徽章、会话状态圆点、工作目录/标题、`cols×rows` 等宽尺寸与常用操作）；
/// 2. `xterm2` 终端渲染画布（支持选择复制、粘贴、回滚、自动 `SIGWINCH`）；
/// 3. 移动端 Extra-Keys 快捷键工具栏（`ESC`、`TAB`、可锁定 `CTRL`/`ALT`、`^C`、方向键与高频符号）。
class InteractiveTerminalView extends StatefulWidget {
  const InteractiveTerminalView({
    super.key,
    required this.session,
    required this.onRestart,
    this.onClose,
    this.autofocus = false,
  });

  final TerminalSession session;
  final VoidCallback onRestart;
  final VoidCallback? onClose;
  final bool autofocus;

  @override
  State<InteractiveTerminalView> createState() =>
      _InteractiveTerminalViewState();
}

class _InteractiveTerminalViewState extends State<InteractiveTerminalView> {
  final FocusNode _focusNode = FocusNode(debugLabel: 'interactive_terminal');
  bool _rebuildScheduled = false;

  @override
  void initState() {
    super.initState();
    widget.session.addListener(_onSessionChanged);
    widget.session.controller.addListener(_onSessionChanged);
  }

  @override
  void didUpdateWidget(covariant InteractiveTerminalView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != widget.session) {
      oldWidget.session.removeListener(_onSessionChanged);
      oldWidget.session.controller.removeListener(_onSessionChanged);
      widget.session.addListener(_onSessionChanged);
      widget.session.controller.addListener(_onSessionChanged);
    }
  }

  @override
  void dispose() {
    widget.session.removeListener(_onSessionChanged);
    widget.session.controller.removeListener(_onSessionChanged);
    _focusNode.dispose();
    super.dispose();
  }

  void _onSessionChanged() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      if (_rebuildScheduled) return;
      _rebuildScheduled = true;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        _rebuildScheduled = false;
        if (mounted) setState(() {});
      });
      return;
    }
    setState(() {});
  }

  Future<void> _copySelection() async {
    final text = widget.session.selectedText();
    if (text == null || text.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(buildAppSnackBar(content: const Text('长按拖动以选中终端文本')));
      }
      return;
    }
    await Clipboard.setData(ClipboardData(text: text));
    widget.session.controller.clearSelection();
    if (mounted) {
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(buildAppSnackBar(content: const Text('已复制选中文本')));
    }
  }

  Future<void> _pasteClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text == null || text.isEmpty) return;
    widget.session.paste(text);
    _focusNode.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final snap = widget.session.snapshot;
    final hasSelection = widget.session.controller.selection != null;

    return ColoredBox(
      color: qy.term,
      child: Column(
        children: [
          _TerminalHeaderBar(
            snapshot: snap,
            hasSelection: hasSelection,
            onCopy: _copySelection,
            onPaste: _pasteClipboard,
            onClear: widget.session.clearScreen,
            onRestart: widget.onRestart,
            onClose: widget.onClose,
          ),
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(
                  child: TerminalView(
                    widget.session.terminal,
                    controller: widget.session.controller,
                    focusNode: _focusNode,
                    autofocus: widget.autofocus,
                    alwaysShowCursor: true,
                    theme: qiaoyueTerminalTheme(qy),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 6,
                    ),
                    textStyle: TerminalStyle(
                      fontSize: 12.5,
                      height: 1.35,
                      fontFamily: 'monospace',
                      fontFamilyFallback: const [
                        'JetBrains Mono',
                        'Roboto Mono',
                        'Noto Sans Mono CJK SC',
                        'monospace',
                      ],
                    ),
                    onCopy: (text) async {
                      await Clipboard.setData(ClipboardData(text: text));
                    },
                    onPaste: _pasteClipboard,
                  ),
                ),
                if (snap.status == TerminalSessionStatus.exited ||
                    snap.status == TerminalSessionStatus.error)
                  Positioned(
                    left: 12,
                    right: 12,
                    bottom: 12,
                    child: _TerminalStatusBanner(
                      snapshot: snap,
                      onRestart: widget.onRestart,
                    ),
                  ),
              ],
            ),
          ),
          _TerminalExtraKeysBar(
            ctrlState: snap.ctrlState,
            altState: snap.altState,
            onEscape: () => _sendKey(TerminalKey.escape),
            onTab: () => _sendKey(TerminalKey.tab),
            onToggleCtrl: () {
              widget.session.toggleCtrl();
              _focusNode.requestFocus();
            },
            onLockCtrl: () {
              widget.session.toggleCtrl(lock: true);
              _focusNode.requestFocus();
            },
            onToggleAlt: () {
              widget.session.toggleAlt();
              _focusNode.requestFocus();
            },
            onLockAlt: () {
              widget.session.toggleAlt(lock: true);
              _focusNode.requestFocus();
            },
            onInterrupt: () {
              widget.session.sendInterrupt();
              _focusNode.requestFocus();
            },
            onKey: _sendKey,
            onText: (text) {
              widget.session.sendText(text);
              _focusNode.requestFocus();
            },
          ),
        ],
      ),
    );
  }

  void _sendKey(TerminalKey key) {
    widget.session.sendKey(key);
    _focusNode.requestFocus();
  }
}

class _TerminalHeaderBar extends StatelessWidget {
  const _TerminalHeaderBar({
    required this.snapshot,
    required this.hasSelection,
    required this.onCopy,
    required this.onPaste,
    required this.onClear,
    required this.onRestart,
    this.onClose,
  });

  final TerminalSessionSnapshot snapshot;
  final bool hasSelection;
  final VoidCallback onCopy;
  final VoidCallback onPaste;
  final VoidCallback onClear;
  final VoidCallback onRestart;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    // 终端底色在浅/深主题下均为深色墨底（qy.term），语义状态点固定使用暗底高对比令牌。
    final dotColor = switch (snapshot.status) {
      TerminalSessionStatus.connected => QiaoyueColors.dark.ready,
      TerminalSessionStatus.connecting => qy.termPrompt,
      TerminalSessionStatus.exited => qy.termDim,
      TerminalSessionStatus.error => QiaoyueColors.dark.err,
    };

    return LayoutBuilder(
      builder: (context, constraints) {
        final showDimensions = constraints.maxWidth >= 360;
        return Container(
          constraints: const BoxConstraints(minHeight: 40),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: qy.term,
            border: Border(bottom: BorderSide(color: qy.termLine)),
          ),
          child: Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: dotColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 7),
              Flexible(
                flex: 0,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: qy.termLine,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    snapshot.backendKind.badgeLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: QiaoyueTypography.mono(
                      fontSize: 11,
                      height: 14,
                      fontWeight: FontWeight.w600,
                      color: qy.termInk,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  snapshot.title?.isNotEmpty == true
                      ? snapshot.title!
                      : snapshot.cwd,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: QiaoyueTypography.mono(
                    fontSize: 11.5,
                    height: 16,
                    color: qy.termDim,
                  ),
                ),
              ),
              if (showDimensions) ...[
                const SizedBox(width: 6),
                Text(
                  '${snapshot.cols}×${snapshot.rows}',
                  style: QiaoyueTypography.mono(
                    fontSize: 11,
                    height: 14,
                    color: qy.termDim,
                  ),
                ),
              ],
              const SizedBox(width: 4),
              _TermHeaderIconButton(
                tooltip: '复制选中',
                icon: QiaoyueIcons.copy,
                color: hasSelection ? qy.termPrompt : qy.termDim,
                onPressed: onCopy,
              ),
              _TermHeaderIconButton(
                tooltip: '粘贴',
                icon: QiaoyueIcons.paste,
                color: qy.termDim,
                onPressed: onPaste,
              ),
              _TermHeaderIconButton(
                tooltip: '清屏',
                icon: QiaoyueIcons.eraser,
                color: qy.termDim,
                onPressed: onClear,
              ),
              _TermHeaderIconButton(
                tooltip: '重启终端',
                icon: QiaoyueIcons.restart,
                color: qy.termDim,
                onPressed: onRestart,
              ),
              if (onClose != null)
                _TermHeaderIconButton(
                  tooltip: '关闭终端',
                  icon: QiaoyueIcons.close,
                  color: qy.termDim,
                  onPressed: onClose!,
                ),
            ],
          ),
        );
      },
    );
  }
}

class _TermHeaderIconButton extends StatelessWidget {
  const _TermHeaderIconButton({
    required this.tooltip,
    required this.icon,
    required this.color,
    required this.onPressed,
  });

  final String tooltip;
  final QiaoyueIconData icon;
  final Color color;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkResponse(
        onTap: onPressed,
        radius: 16,
        child: SizedBox(
          width: 30,
          height: 30,
          child: Center(child: QiaoyueIcon(icon, size: 15, color: color)),
        ),
      ),
    );
  }
}

class _TerminalStatusBanner extends StatelessWidget {
  const _TerminalStatusBanner({
    required this.snapshot,
    required this.onRestart,
  });

  final TerminalSessionSnapshot snapshot;
  final VoidCallback onRestart;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final darkErr = QiaoyueColors.dark.err;
    final isError = snapshot.status == TerminalSessionStatus.error;
    final message = isError
        ? (snapshot.errorMessage ?? '终端连接异常')
        : (snapshot.exitInfo?.describe() ?? '终端会话已结束');

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: qy.term,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isError ? darkErr.withValues(alpha: 0.6) : qy.termLine,
        ),
      ),
      child: Row(
        children: [
          QiaoyueIcon(
            isError ? QiaoyueIcons.error : QiaoyueIcons.terminal,
            size: 16,
            color: isError ? darkErr : qy.termDim,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                height: 18 / 12.5,
                color: isError ? darkErr : qy.termInk,
              ),
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: onRestart,
            style: TextButton.styleFrom(
              foregroundColor: qy.termInk,
              backgroundColor: qy.termLine,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              minimumSize: const Size(0, 32),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            child: const Text(
              '重新启动',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}

class _TerminalExtraKeysBar extends StatelessWidget {
  const _TerminalExtraKeysBar({
    required this.ctrlState,
    required this.altState,
    required this.onEscape,
    required this.onTab,
    required this.onToggleCtrl,
    required this.onLockCtrl,
    required this.onToggleAlt,
    required this.onLockAlt,
    required this.onInterrupt,
    required this.onKey,
    required this.onText,
  });

  final TerminalModifierState ctrlState;
  final TerminalModifierState altState;
  final VoidCallback onEscape;
  final VoidCallback onTab;
  final VoidCallback onToggleCtrl;
  final VoidCallback onLockCtrl;
  final VoidCallback onToggleAlt;
  final VoidCallback onLockAlt;
  final VoidCallback onInterrupt;
  final ValueChanged<TerminalKey> onKey;
  final ValueChanged<String> onText;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final scaledBarHeight =
        MediaQuery.textScalerOf(context).scale(16).clamp(16.0, 36.0) + 24.0;
    return Container(
      height: scaledBarHeight,
      decoration: BoxDecoration(
        color: qy.term,
        border: Border(top: BorderSide(color: qy.termLine)),
      ),
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
        children: [
          _ExtraKeyChip(label: 'ESC', onTap: onEscape),
          _ExtraKeyChip(label: 'TAB', onTap: onTab),
          _ExtraKeyChip(
            label: ctrlState == TerminalModifierState.locked ? 'CTRL*' : 'CTRL',
            active: ctrlState != TerminalModifierState.off,
            onTap: onToggleCtrl,
            onLongPress: onLockCtrl,
          ),
          _ExtraKeyChip(
            label: altState == TerminalModifierState.locked ? 'ALT*' : 'ALT',
            active: altState != TerminalModifierState.off,
            onTap: onToggleAlt,
            onLongPress: onLockAlt,
          ),
          _ExtraKeyChip(label: '^C', danger: true, onTap: onInterrupt),
          _ExtraKeyIconChip(
            icon: QiaoyueIcons.arrowUp,
            semanticsLabel: '方向上',
            onTap: () => onKey(TerminalKey.arrowUp),
          ),
          _ExtraKeyIconChip(
            icon: QiaoyueIcons.arrowDown,
            semanticsLabel: '方向下',
            onTap: () => onKey(TerminalKey.arrowDown),
          ),
          _ExtraKeyIconChip(
            icon: QiaoyueIcons.back,
            semanticsLabel: '方向左',
            onTap: () => onKey(TerminalKey.arrowLeft),
          ),
          _ExtraKeyIconChip(
            icon: QiaoyueIcons.arrowRight,
            semanticsLabel: '方向右',
            onTap: () => onKey(TerminalKey.arrowRight),
          ),
          _ExtraKeyChip(label: 'HOME', onTap: () => onKey(TerminalKey.home)),
          _ExtraKeyChip(label: 'END', onTap: () => onKey(TerminalKey.end)),
          _ExtraKeyChip(label: 'PGUP', onTap: () => onKey(TerminalKey.pageUp)),
          _ExtraKeyChip(
            label: 'PGDN',
            onTap: () => onKey(TerminalKey.pageDown),
          ),
          _ExtraKeyChip(label: '|', onTap: () => onText('|')),
          _ExtraKeyChip(label: '/', onTap: () => onText('/')),
          _ExtraKeyChip(label: '-', onTap: () => onText('-')),
          _ExtraKeyChip(label: '~', onTap: () => onText('~')),
          _ExtraKeyChip(label: '_', onTap: () => onText('_')),
        ],
      ),
    );
  }
}

class _ExtraKeyChip extends StatelessWidget {
  const _ExtraKeyChip({
    required this.label,
    required this.onTap,
    this.onLongPress,
    this.active = false,
    this.danger = false,
  });

  final String label;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool active;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final bg = active ? qy.termPrompt.withValues(alpha: 0.22) : qy.termLine;
    final fg = active ? qy.termPrompt : (danger ? qy.termPrompt : qy.termInk);
    final border = active
        ? qy.termPrompt.withValues(alpha: 0.7)
        : Colors.transparent;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2.5),
      child: Material(
        color: bg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(6),
          side: BorderSide(color: border),
        ),
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          borderRadius: BorderRadius.circular(6),
          child: Container(
            constraints: const BoxConstraints(minWidth: 36),
            padding: const EdgeInsets.symmetric(horizontal: 9),
            alignment: Alignment.center,
            child: Text(
              label,
              style: QiaoyueTypography.mono(
                fontSize: 11.5,
                height: 15,
                fontWeight: FontWeight.w600,
                color: fg,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ExtraKeyIconChip extends StatelessWidget {
  const _ExtraKeyIconChip({
    required this.icon,
    required this.semanticsLabel,
    required this.onTap,
  });

  final QiaoyueIconData icon;
  final String semanticsLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2.5),
      child: Semantics(
        button: true,
        label: semanticsLabel,
        child: Material(
          color: qy.termLine,
          borderRadius: BorderRadius.circular(6),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(6),
            child: SizedBox(
              width: 34,
              child: Center(
                child: QiaoyueIcon(icon, size: 14, color: qy.termInk),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
