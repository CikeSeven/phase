/// 聊天全屏展开输入框内容视图。
///
/// 输入：共享 [TextEditingController]、形变进度 [morphProgress]、编辑消息目标、
/// 附件计数、发送受理锁监听源以及收起/发送回调。
/// 输出：巧月风格全屏多行编辑界面——顶部提供收起按钮与可选历史消息编辑预览，
/// 中部铺满剩余空间的无框多行输入区，底部展示极简等宽字数/附件计数与同款发送按钮。
/// 副作用：持有独立 [FocusNode] 并监听软键盘收起以同步释放焦点，销毁时释放资源。
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show clampDouble, lerpDouble;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/generating_send_mode.dart';
import '../settings/generating_send_mode_controller.dart';
import 'chat_controller.dart';
import 'chat_editing_banner.dart';
import 'chat_input_motion_physics.dart';
import 'chat_send_button.dart';

/// 聊天全屏输入框内容区；由 [ChatFullscreenComposerRoute] 的形变容器承载。
class ChatFullscreenComposerSheet extends ConsumerStatefulWidget {
  const ChatFullscreenComposerSheet({
    required this.controller,
    required this.morphProgress,
    required this.attachmentCount,
    required this.acceptingListenable,
    required this.initialFocus,
    required this.onCollapse,
    required this.onSubmitIdle,
    required this.onSubmitGenerating,
    this.editingTargetListenable,
    this.onFocusChanged,
    super.key,
  });

  final TextEditingController controller;
  final ValueListenable<double> morphProgress;
  final ValueListenable<ChatEditingTarget?>? editingTargetListenable;
  final int attachmentCount;
  final ValueListenable<bool> acceptingListenable;
  final bool initialFocus;
  final VoidCallback onCollapse;
  final VoidCallback onSubmitIdle;
  final ValueChanged<GeneratingSendAction> onSubmitGenerating;
  final ValueChanged<bool>? onFocusChanged;

  @override
  ConsumerState<ChatFullscreenComposerSheet> createState() =>
      _ChatFullscreenComposerSheetState();
}

class _ChatFullscreenComposerSheetState
    extends ConsumerState<ChatFullscreenComposerSheet>
    with WidgetsBindingObserver {
  static const double _contentMaxWidth = 840;

  final FocusNode _focusNode = FocusNode();
  bool _hasFocus = false;
  double _lastKeyboardInset = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _focusNode.addListener(_handleFocusChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final view = View.maybeOf(context);
    if (view != null) {
      _lastKeyboardInset = view.viewInsets.bottom;
    }
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    if (!mounted) return;
    final view = View.maybeOf(context);
    if (view == null) return;
    final inset = view.viewInsets.bottom;
    // 用户主动收起软键盘时同步释放焦点，避免退场后误将键盘再次拉起。
    if (_lastKeyboardInset > 0 && inset == 0 && _focusNode.hasFocus) {
      _focusNode.unfocus();
    }
    _lastKeyboardInset = inset;
  }

  void _handleFocusChanged() {
    final hasFocus = _focusNode.hasFocus;
    if (_hasFocus != hasFocus && mounted) {
      setState(() => _hasFocus = hasFocus);
    } else {
      _hasFocus = hasFocus;
    }
    widget.onFocusChanged?.call(hasFocus);
  }

  void _dismissKeyboard() {
    if (_focusNode.hasFocus) {
      _focusNode.unfocus();
    }
    unawaited(SystemChannels.textInput.invokeMethod<void>('TextInput.hide'));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _focusNode.removeListener(_handleFocusChanged);
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final media = MediaQuery.of(context);
    final active = ref.watch(activeConversationProvider);
    final conversationId = active.conversationId;
    final activityPhase = ref.watch(
      chatControllerProvider.select(
        (state) => state.conversationPhase(conversationId),
      ),
    );
    final isGenerating = activityPhase.isGenerating;
    final awaitingBackgroundTasks = activityPhase.isAwaitingBackgroundTasks;
    final generatingSendMode = ref.watch(generatingSendModeControllerProvider);
    final savingMode = ref.watch(
      chatControllerProvider.select((s) => s.savingPermissionMode),
    );
    final permissions = ref.watch(conversationPermissionsProvider);
    final modeReady =
        !permissions.isLoading && !permissions.hasError && !savingMode;

    final editingTarget = widget.editingTargetListenable?.value;
    final isEditingHistory =
        editingTarget != null &&
        editingTarget.message.conversationId == conversationId;
    final inQueueComposerMode =
        (isGenerating || awaitingBackgroundTasks) && !isEditingHistory;
    final hintText = isGenerating
        ? generatingSendMode.generatingHintText
        : (awaitingBackgroundTasks && !isEditingHistory)
        ? generatingSendMode.awaitingBackgroundTasksHintText
        : '输入消息…';

    final isInputActive = _hasFocus || media.viewInsets.bottom > 0;

    return PopScope<void>(
      canPop: !isInputActive,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || !isInputActive) return;
        _dismissKeyboard();
      },
      child: Material(
        type: MaterialType.transparency,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compactHeight = constraints.maxHeight < 220;
            final topInset = media.padding.top;
            final bottomSafeInset = media.viewInsets.bottom > 0
                ? 0.0
                : media.padding.bottom;

            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: _contentMaxWidth),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ValueListenableBuilder<double>(
                      valueListenable: widget.morphProgress,
                      builder: (context, rawT, _) {
                        final t = clampDouble(rawT, 0, 1);
                        if (t <= 0.01) return const SizedBox.shrink();
                        // 展开稍后淡入、退场起手即淡（t 迅速降至 0.45 以下）。
                        final headerOpacity = clampDouble(
                          (t - 0.18) / 0.62,
                          0,
                          1,
                        );
                        final barHeight = compactHeight ? 44.0 : 52.0;
                        final effectiveTopInset = math.min(
                          topInset,
                          math.max(0.0, constraints.maxHeight - barHeight - 88),
                        );
                        return ClipRect(
                          child: Align(
                            alignment: Alignment.bottomCenter,
                            heightFactor: t,
                            child: Opacity(
                              opacity: headerOpacity,
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  SizedBox(height: effectiveTopInset),
                                  SizedBox(
                                    height: barHeight,
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: AppSpacing.s,
                                      ),
                                      child: Row(
                                        children: [
                                          IconButton(
                                            key: const ValueKey(
                                              'chat-collapse-composer',
                                            ),
                                            tooltip: '收起',
                                            style: IconButton.styleFrom(
                                              minimumSize: const Size.square(
                                                44,
                                              ),
                                              foregroundColor: qy.ink,
                                            ),
                                            onPressed: widget.onCollapse,
                                            icon: const QiaoyueIcon(
                                              QiaoyueIcons.exitFullscreen,
                                              size: 20,
                                            ),
                                          ),
                                          if (isEditingHistory) ...[
                                            const SizedBox(
                                              width: AppSpacing.xs,
                                            ),
                                            Expanded(
                                              child: Text.rich(
                                                TextSpan(
                                                  children: [
                                                    TextSpan(
                                                      text: '编辑消息：',
                                                      style: TextStyle(
                                                        fontSize: 13,
                                                        height: 18 / 13,
                                                        fontWeight:
                                                            FontWeight.w600,
                                                        color: qy.ink2,
                                                      ),
                                                    ),
                                                    TextSpan(
                                                      text: editingTarget
                                                          .previewText,
                                                      style: TextStyle(
                                                        fontSize: 13,
                                                        height: 18 / 13,
                                                        fontWeight:
                                                            FontWeight.w400,
                                                        color: qy.ink,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ),
                                  if (!compactHeight)
                                    const Padding(
                                      padding: EdgeInsets.symmetric(
                                        horizontal: AppSpacing.l,
                                      ),
                                      child: QiaoyueDashedDivider(),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                    Expanded(
                      child: ValueListenableBuilder<double>(
                        valueListenable: widget.morphProgress,
                        builder: (context, rawT, child) {
                          final t = clampDouble(rawT, 0, 1);
                          final horizontalPadding = lerpDouble(
                            AppSpacing.m + AppSpacing.xs,
                            AppSpacing.page,
                            t,
                          )!;
                          return Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: horizontalPadding,
                            ),
                            child: child,
                          );
                        },
                        child: TextField(
                          key: const ValueKey('chat-fullscreen-message-input'),
                          controller: widget.controller,
                          focusNode: _focusNode,
                          autofocus: widget.initialFocus,
                          expands: true,
                          minLines: null,
                          maxLines: null,
                          keyboardType: TextInputType.multiline,
                          textInputAction: TextInputAction.newline,
                          textAlignVertical: TextAlignVertical.top,
                          style: TextStyle(
                            fontSize: 16,
                            height: 24 / 16,
                            color: qy.ink,
                          ),
                          decoration: InputDecoration(
                            hintText: hintText,
                            hintStyle: TextStyle(
                              fontSize: 16,
                              height: 24 / 16,
                              color: qy.ink2,
                            ),
                            filled: false,
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            disabledBorder: InputBorder.none,
                            errorBorder: InputBorder.none,
                            focusedErrorBorder: InputBorder.none,
                            contentPadding: const EdgeInsets.fromLTRB(
                              0,
                              AppSpacing.m,
                              0,
                              AppSpacing.s,
                            ),
                          ),
                        ),
                      ),
                    ),
                    ValueListenableBuilder<double>(
                      valueListenable: widget.morphProgress,
                      builder: (context, rawT, _) {
                        final t = clampDouble(rawT, 0, 1);
                        final metaOpacity = clampDouble(
                          (t - 0.15) / 0.65,
                          0,
                          1,
                        );
                        return Padding(
                          padding: EdgeInsets.fromLTRB(
                            AppSpacing.m,
                            AppSpacing.xs,
                            AppSpacing.m,
                            6 + bottomSafeInset * t,
                          ),
                          child: AnimatedBuilder(
                            animation: Listenable.merge([
                              widget.controller,
                              widget.acceptingListenable,
                            ]),
                            builder: (context, _) {
                              final text = widget.controller.text;
                              final charCount = text.characters.length;
                              final canSend =
                                  hasNonWhitespaceText(text) ||
                                  widget.attachmentCount > 0;
                              final accepting =
                                  widget.acceptingListenable.value;
                              final showStop = isGenerating && !canSend;
                              final canActInQueueMode =
                                  inQueueComposerMode &&
                                  canSend &&
                                  !accepting &&
                                  conversationId != null &&
                                  modeReady;
                              final canSendIdle =
                                  !inQueueComposerMode &&
                                  canSend &&
                                  !accepting &&
                                  modeReady;

                              return Row(
                                children: [
                                  Expanded(
                                    child: Opacity(
                                      opacity: metaOpacity,
                                      child: Padding(
                                        padding: const EdgeInsets.only(
                                          left: AppSpacing.s,
                                        ),
                                        child: Row(
                                          children: [
                                            if (charCount > 0)
                                              Flexible(
                                                child: Text(
                                                  '$charCount 字',
                                                  key: const ValueKey(
                                                    'chat-fullscreen-char-count',
                                                  ),
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: QiaoyueTypography.mono(
                                                    fontSize: 12,
                                                    height: 18,
                                                    color: qy.ink2,
                                                  ),
                                                ),
                                              ),
                                            if (widget.attachmentCount > 0) ...[
                                              if (charCount > 0)
                                                const SizedBox(
                                                  width: AppSpacing.s,
                                                ),
                                              Flexible(
                                                child: Container(
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                        horizontal: 8,
                                                        vertical: 3,
                                                      ),
                                                  decoration: BoxDecoration(
                                                    color: qy.tag,
                                                    borderRadius:
                                                        AppRadius.tagAll,
                                                  ),
                                                  child: Row(
                                                    mainAxisSize:
                                                        MainAxisSize.min,
                                                    children: [
                                                      ExcludeSemantics(
                                                        child: QiaoyueIcon(
                                                          QiaoyueIcons.attach,
                                                          size: 14,
                                                          color: qy.ink2,
                                                        ),
                                                      ),
                                                      const SizedBox(width: 4),
                                                      Flexible(
                                                        child: Text(
                                                          '${widget.attachmentCount} 个附件',
                                                          maxLines: 1,
                                                          overflow: TextOverflow
                                                              .ellipsis,
                                                          style: TextStyle(
                                                            fontSize: 12,
                                                            height: 16 / 12,
                                                            color: qy.ink2,
                                                          ),
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: AppSpacing.s),
                                  ChatSendButton(
                                    isGenerating: isGenerating,
                                    awaitingBackgroundTasks:
                                        awaitingBackgroundTasks &&
                                        !isEditingHistory,
                                    hasContent: canSend,
                                    generatingTapAction:
                                        generatingSendMode.tapAction,
                                    onPressed: showStop
                                        ? () => ref
                                              .read(
                                                chatControllerProvider.notifier,
                                              )
                                              .stop()
                                        : canActInQueueMode
                                        ? () {
                                            widget.onSubmitGenerating(
                                              generatingSendMode.tapAction,
                                            );
                                            widget.onCollapse();
                                          }
                                        : canSendIdle
                                        ? () {
                                            widget.onSubmitIdle();
                                            widget.onCollapse();
                                          }
                                        : null,
                                    onLongPress: canActInQueueMode
                                        ? () {
                                            widget.onSubmitGenerating(
                                              generatingSendMode
                                                  .longPressAction,
                                            );
                                            widget.onCollapse();
                                          }
                                        : null,
                                  ),
                                ],
                              );
                            },
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
