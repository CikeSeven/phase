import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_interactive_surface.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/attachment.dart';
import '../../../data/models/generating_send_mode.dart';
import '../../../data/models/message_part.dart';
import '../../../data/models/personalization.dart';
import '../../../data/models/writing_block.dart';
import '../../../data/repositories/conversation_repository.dart';
import '../../../data/repositories/generated_ui_repository.dart';
import '../../../data/repositories/mcp_server_repository.dart';
import '../../../data/repositories/personalization_repository.dart';
import '../../../data/repositories/writing_block_repository.dart';
import '../generative_ui/engine/ui_branch_topology.dart';
import '../generative_ui/state/ui_perception_controller.dart';
import '../generative_ui/widgets/ui_perception_chip.dart';
import '../writing_block/writing_block_chat_scope.dart';
import '../writing_block/writing_block_perception.dart';
import '../writing_block/writing_block_session.dart';
import '../mcp/mcp_prompt_picker_sheet.dart';
import '../settings/generating_send_mode_controller.dart';
import '../settings/input_text_animation_controller.dart';
import '../tasks/command_task_controller.dart';
import 'attachment_chips.dart';
import 'attachment_picker.dart';
import 'background_tasks_chip.dart';
import 'chat_animated_text_field.dart';
import 'chat_controller.dart';
import 'chat_editing_banner.dart';
import 'chat_input_motion_engine.dart';
import 'chat_input_surface.dart';
import 'chat_queue_drawer.dart';
import 'chat_send_button.dart';
import 'context/context_usage_indicator.dart';
import 'extensions_picker_sheet.dart';
import 'model_selection.dart';
import 'permission_mode_menu.dart';
import 'workspace_picker_sheet.dart';
import '../../core/widgets/icons/icons.dart';

enum _ComposerAction { camera, gallery, file, workspace, extensions, prompts }

/// 文本与动作分层的输入栏；由页面 Scaffold 处理键盘位移。
class ChatInputBar extends ConsumerStatefulWidget {
  const ChatInputBar({
    this.editingTargetListenable,
    this.onCancelEditing,
    super.key,
  });

  /// 当前编辑重发目标监听源；非空时在输入栏上方伸出单行引用栏并回填旧消息。
  final ValueListenable<ChatEditingTarget?>? editingTargetListenable;
  final VoidCallback? onCancelEditing;

  @override
  ConsumerState<ChatInputBar> createState() => _ChatInputBarState();
}

class _ChatInputBarState extends ConsumerState<ChatInputBar>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const _textPadding = EdgeInsets.fromLTRB(
    AppSpacing.xs,
    AppSpacing.m,
    AppSpacing.xs,
    AppSpacing.xs,
  );
  static const _panelExpandDuration = AppMotion.expansionOpen;
  static const _panelCollapseDuration = AppMotion.expansionClose;

  final _controller = ChatAnimatedInputController();
  final _focusNode = FocusNode();
  final _focused = ValueNotifier<bool>(false);
  final _contextUsageKey = GlobalKey();
  late final AnimationController _panelController;
  late final CurvedAnimation _panelAnimation;
  double _lastKeyboardInset = 0;
  bool _panelOpen = false;
  bool _canSend = false;
  // 处于「点击发送 → 用户消息落库（onAccepted）」受理期的提交计数。
  // 用计数与单次幂等释放隔离各次发送，避免多会话并发时旧运行结束的 finally
  // 误清正在受理中的新提交状态。
  int _acceptingCount = 0;
  bool get _accepting => _acceptingCount > 0;
  List<Attachment> _attachments = const [];
  int? _appliedEditRevision;
  bool _clearingEditLocally = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller.addListener(_onDraftChanged);
    _focusNode.addListener(_onFocusChanged);
    _panelController = AnimationController(
      vsync: this,
      duration: _panelExpandDuration,
      reverseDuration: _panelCollapseDuration,
    );
    _panelAnimation = CurvedAnimation(
      parent: _panelController,
      curve: AppMotion.criticalCurve,
      reverseCurve: AppMotion.criticalReverseCurve,
    );
    widget.editingTargetListenable?.addListener(_onEditingTargetChanged);
    final initialTarget = widget.editingTargetListenable?.value;
    if (initialTarget != null) {
      _applyEditingTarget(initialTarget, requestFocus: false);
    }
  }

  @override
  void didUpdateWidget(covariant ChatInputBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.editingTargetListenable != widget.editingTargetListenable) {
      oldWidget.editingTargetListenable?.removeListener(
        _onEditingTargetChanged,
      );
      widget.editingTargetListenable?.addListener(_onEditingTargetChanged);
      _onEditingTargetChanged();
    }
  }

  void _onEditingTargetChanged() {
    if (!mounted) return;
    final target = widget.editingTargetListenable?.value;
    if (target == null) {
      final hadApplied = _appliedEditRevision != null;
      _appliedEditRevision = null;
      if (hadApplied && !_clearingEditLocally) {
        _controller.clearInstant();
        setState(() {
          _attachments = const [];
          _canSend = false;
        });
      }
      return;
    }
    if (target.revision == _appliedEditRevision) return;
    _applyEditingTarget(target, requestFocus: true);
  }

  void _applyEditingTarget(
    ChatEditingTarget target, {
    required bool requestFocus,
  }) {
    _appliedEditRevision = target.revision;
    if (_panelOpen) _setPanelOpen(false);
    final text = target.message.text;
    _controller.setValueInstant(
      TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      ),
    );
    final nextAttachments = List<Attachment>.of(target.attachments);
    final nextCanSend =
        hasNonWhitespaceText(text) || nextAttachments.isNotEmpty;
    if (mounted) {
      setState(() {
        _attachments = nextAttachments;
        _canSend = nextCanSend;
      });
    } else {
      _attachments = nextAttachments;
      _canSend = nextCanSend;
    }
    if (requestFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focusNode.requestFocus();
      });
    }
  }

  void _cancelEditing() {
    _clearingEditLocally = true;
    _appliedEditRevision = null;
    _controller.clearInstant();
    setState(() {
      _attachments = const [];
      _canSend = false;
    });
    widget.onCancelEditing?.call();
    _clearingEditLocally = false;
  }

  void _onFocusChanged() {
    final hasFocus = _focusNode.hasFocus;
    if (_focused.value != hasFocus) {
      _focused.value = hasFocus;
    }
    if (hasFocus && _panelOpen) {
      _setPanelOpen(false);
    }
  }

  void _setPanelOpen(bool open) {
    if (_panelOpen == open) return;
    setState(() => _panelOpen = open);
    final reduced = AppMotion.reduce(context);
    if (reduced) {
      _panelController.value = open ? 1 : 0;
    } else if (open) {
      _panelController.forward();
    } else {
      _panelController.reverse();
    }
  }

  void _toggleActionPanel() {
    if (_panelOpen) {
      _setPanelOpen(false);
    } else {
      FocusScope.of(context).unfocus();
      _setPanelOpen(true);
    }
  }

  void _prepareBackgroundTasksSheet() {
    FocusScope.of(context).unfocus();
    if (_panelOpen) _setPanelOpen(false);
  }

  void _onDraftChanged() {
    final canSend =
        hasNonWhitespaceText(_controller.text) || _attachments.isNotEmpty;
    if (canSend != _canSend) {
      setState(() => _canSend = canSend);
    }
    final activeId = ref.read(activeConversationProvider).conversationId;
    if (activeId != null) {
      ref
          .read(uiPerceptionControllerProvider(activeId).notifier)
          .setDraftText(_controller.text);
    }
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    if (!mounted) return;
    final view = View.maybeOf(context);
    if (view == null) return;
    final inset = view.viewInsets.bottom;
    // 用户主动收起软键盘时同步释放输入框焦点，防止后续打开/关闭大图等二级路由时
    // Flutter FocusScope 还原旧焦点把键盘重新拉起。
    if (_lastKeyboardInset > 0 && inset == 0 && _focusNode.hasFocus) {
      _focusNode.unfocus();
    }
    _lastKeyboardInset = inset;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.editingTargetListenable?.removeListener(_onEditingTargetChanged);
    _focusNode.removeListener(_onFocusChanged);
    _focusNode.dispose();
    _focused.dispose();
    _controller.dispose();
    _panelAnimation.dispose();
    _panelController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final active = ref.watch(activeConversationProvider);
    final conversationId = active.conversationId;
    if (conversationId != null) {
      ref.listen<int>(
        writingBlockSessionControllerProvider.select(
          (map) => map[conversationId]?.focusRequestRevision ?? 0,
        ),
        (prev, next) {
          if (next > (prev ?? 0) && mounted) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _focusNode.requestFocus();
            });
          }
        },
      );
    }
    final assistant = ref.watch(currentAssistantProvider(active));
    final extensionCount =
        (assistant?.skillIds.length ?? 0) +
        (assistant?.mcpServerIds.length ?? 0);
    final allowedServerIds = assistant?.mcpServerIds ?? const <String>{};
    final mcpServers = ref.watch(mcpServersProvider).value ?? const [];
    var mcpPromptCount = 0;
    for (final entry in mcpServers) {
      if (entry.profile.enabled &&
          !entry.profile.deleting &&
          (allowedServerIds.isEmpty ||
              allowedServerIds.contains(entry.profile.id))) {
        mcpPromptCount += entry.prompts.length;
      }
    }
    final customWorkingDir = ref
        .watch(conversationWorkingDirectoryProvider)
        .value;
    final activityPhase = ref.watch(
      chatControllerProvider.select(
        (state) => state.conversationPhase(conversationId),
      ),
    );
    final isGenerating = activityPhase.isGenerating;
    final awaitingBackgroundTasks = activityPhase.isAwaitingBackgroundTasks;
    final editingTarget = widget.editingTargetListenable?.value;
    final isEditingHistory =
        editingTarget != null &&
        editingTarget.message.conversationId == conversationId;
    final inQueueComposerMode =
        (isGenerating || awaitingBackgroundTasks) && !isEditingHistory;
    final messageQueue = ref.watch(
      chatControllerProvider.select((state) {
        if (conversationId == null) {
          return const ConversationMessageQueueState();
        }
        return state.forConversation(conversationId).messageQueue;
      }),
    );
    final generatingSendMode = ref.watch(generatingSendModeControllerProvider);
    final savingMode = ref.watch(
      chatControllerProvider.select((s) => s.savingPermissionMode),
    );
    final permissions = ref.watch(conversationPermissionsProvider);
    final modeReady =
        !permissions.isLoading && !permissions.hasError && !savingMode;
    final selection = ref.watch(modelSelectionProvider);
    final qy = context.qy;
    final needsConfiguration =
        selection.hasError || (!selection.isLoading && selection.value == null);
    final reducedMotion = AppMotion.reduce(context);
    final inputTextAnimationEnabled = ref.watch(
      inputTextAnimationControllerProvider,
    );
    final field = ChatAnimatedTextField(
      fieldKey: const ValueKey('chat-message-input'),
      controller: _controller,
      focusNode: _focusNode,
      minLines: 1,
      maxLines: 5,
      textInputAction: TextInputAction.newline,
      animateText: inputTextAnimationEnabled,
      style: TextStyle(fontSize: 16, height: 24 / 16, color: qy.ink),
      hintText: isGenerating
          ? generatingSendMode.generatingHintText
          : (awaitingBackgroundTasks && !isEditingHistory)
          ? generatingSendMode.awaitingBackgroundTasksHintText
          : '输入消息…',
      hintStyle: TextStyle(fontSize: 16, height: 24 / 16, color: qy.ink2),
      contentPadding: _textPadding,
    );
    final moreButton = IconButton(
      key: const ValueKey('chat-attach'),
      tooltip: _panelOpen ? '收起面板' : '附件',
      style: IconButton.styleFrom(
        minimumSize: const Size.square(44),
        foregroundColor: _panelOpen ? qy.ink : qy.ink2,
        backgroundColor: _panelOpen ? qy.user : Colors.transparent,
      ),
      onPressed: _accepting ? null : _toggleActionPanel,
      icon: AnimatedRotation(
        turns: _panelOpen ? 0.125 : 0,
        duration: reducedMotion ? Duration.zero : AppMotion.chevronBounce,
        curve: AppMotion.chevronCurve,
        child: const QiaoyueIcon(QiaoyueIcons.add, size: 21),
      ),
    );
    final hasActiveTasks = ref.watch(
      commandTaskControllerProvider.select(
        (state) =>
            countActiveConversationTasks(state.tasks, conversationId) > 0,
      ),
    );
    final tasksChip = BackgroundTasksChip(
      conversationId: conversationId,
      onBeforeOpen: _prepareBackgroundTasksSheet,
    );
    final mode = needsConfiguration
        ? Row(
            children: [
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton.icon(
                    onPressed: () => context.push('/settings/providers'),
                    style: TextButton.styleFrom(
                      foregroundColor: selection.hasError ? qy.err : qy.accent,
                    ),
                    icon: QiaoyueIcon(
                      selection.hasError
                          ? QiaoyueIcons.error
                          : QiaoyueIcons.modelParams,
                      size: 16,
                    ),
                    label: Text(
                      selection.hasError ? '检查配置' : '配置模型',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
              tasksChip,
            ],
          )
        : Align(
            alignment: AlignmentDirectional.centerEnd,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                tasksChip,
                Flexible(child: PermissionModeMenu(submitting: _accepting)),
              ],
            ),
          );
    final usage = ContextUsageIndicator(
      key: _contextUsageKey,
      conversationId: conversationId,
      submitting: _accepting,
    );
    final showStop = isGenerating && !_canSend;
    final canActInQueueMode =
        inQueueComposerMode &&
        _canSend &&
        !_accepting &&
        conversationId != null &&
        modeReady;
    final canSendIdle =
        !inQueueComposerMode && _canSend && !_accepting && modeReady;
    final send = ChatSendButton(
      isGenerating: isGenerating,
      awaitingBackgroundTasks: awaitingBackgroundTasks && !isEditingHistory,
      hasContent: _canSend,
      generatingTapAction: generatingSendMode.tapAction,
      onPressed: showStop
          ? () => ref.read(chatControllerProvider.notifier).stop()
          : canActInQueueMode
          ? () =>
                unawaited(_submitWhileGenerating(generatingSendMode.tapAction))
          : canSendIdle
          ? _send
          : null,
      onLongPress: canActInQueueMode
          ? () => unawaited(
              _submitWhileGenerating(generatingSendMode.longPressAction),
            )
          : null,
    );

    final composerBody = LayoutBuilder(
      builder: (context, constraints) {
        final scaler = MediaQuery.textScalerOf(context);
        final chipReserve = hasActiveTasks
            ? math.max(44.0, 39 + scaler.scale(13) * 1.4)
            : 0.0;
        // 大字窄屏将模式和圆环移到单独一行，不挤压发送与更多触区。
        final stacked =
            constraints.maxWidth <
            scaler.scale(14) * 5 +
                chipReserve +
                math.max(48, scaler.scale(ContextUsageIndicator.diameter) + 8) +
                128 +
                AppSpacing.s;
        final actions = stacked
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(children: [moreButton, const Spacer(), send]),
                  Row(
                    children: [
                      Expanded(child: mode),
                      usage,
                    ],
                  ),
                ],
              )
            : Row(
                children: [
                  moreButton,
                  // 模式与圆环之间不再加间隔：模式按钮收窄的尾内边距 + 圆环触区留白
                  // 恰与圆环到发送按钮的可见间距（14 + s）相等。
                  Expanded(child: mode),
                  usage,
                  const SizedBox(width: AppSpacing.s),
                  send,
                ],
              );
        final usageHeight = math.max(
          AppControlStyle.touchTarget,
          scaler.scale(ContextUsageIndicator.diameter) + 8,
        );
        final modeHeight = needsConfiguration
            ? math.max(
                AppControlStyle.touchTarget,
                scaler.scale(14) * 1.25 + AppSpacing.xl,
              )
            : math.max(
                AppControlStyle.touchTarget,
                scaler.scale(13) * (18 / 13) + 16,
              );
        final actionsHeight = stacked
            ? AppControlStyle.touchTarget + math.max(modeHeight, usageHeight)
            : math.max(
                AppControlStyle.touchTarget,
                math.max(modeHeight, usageHeight),
              );
        final minimumHeight =
            math.max(
              AppControlStyle.touchTarget,
              scaler.scale(16) * 1.5 + _textPadding.vertical,
            ) +
            actionsHeight;
        return SingleChildScrollView(
          // 极短可用高度时优先保留底部操作，输入内容仍可向上滚动。
          reverse: true,
          primary: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: constraints.maxHeight.clamp(
                minimumHeight,
                double.infinity,
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (customWorkingDir != null)
                  _ActiveWorkspaceBar(
                    path: customWorkingDir,
                    disabled: _accepting || isGenerating,
                    onTap: _openWorkspacePicker,
                    onReset: _resetWorkspace,
                  ),
                if (conversationId != null && !isEditingHistory)
                  _buildPerceptionChip(conversationId),
                if (conversationId != null && !isEditingHistory)
                  _buildWritingBlockChip(conversationId),
                if (_attachments.isNotEmpty)
                  AttachmentChips(
                    attachments: _attachments,
                    onRemove: (attachment) => setState(() {
                      _attachments = [
                        for (final entry in _attachments)
                          if (entry.id != attachment.id) entry,
                      ];
                      _onDraftChanged();
                    }),
                  ),
                Flexible(child: field),
                actions,
                _ComposerActionPanel(
                  animation: _panelAnimation,
                  open: _panelOpen,
                  hasCustomWorkspace: customWorkingDir != null,
                  workspaceLabel: customWorkingDir == null
                      ? null
                      : _shortWorkspaceLabel(customWorkingDir),
                  extensionCount: extensionCount,
                  promptCount: mcpPromptCount,
                  onSelect: _handlePanelAction,
                ),
              ],
            ),
          ),
        );
      },
    );

    final editingListenable = widget.editingTargetListenable;
    final inputSurface = RepaintBoundary(
      child: ValueListenableBuilder<bool>(
        valueListenable: _focused,
        child: composerBody,
        builder: (context, isFocused, child) =>
            ChatInputSurface(focused: isFocused, child: child!),
      ),
    );

    Widget buildQueueDrawer({bool hidden = false}) => ChatQueueDrawer(
      queue: messageQueue,
      isGenerating: isGenerating,
      awaitingBackgroundTasks: awaitingBackgroundTasks,
      hidden: hidden,
      disabled: _accepting,
      onSteer: (item) => unawaited(_steerQueuedMessage(item)),
      onRecall: _recallQueuedMessage,
      onDelete: _deleteQueuedMessage,
      onResume: () {
        if (conversationId != null) {
          ref
              .read(chatControllerProvider.notifier)
              .resumeMessageQueue(conversationId);
        }
      },
    );

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.m,
          AppSpacing.s,
          AppSpacing.m,
          AppSpacing.m,
        ),
        // 让输入表面接收外层最大高度约束，短视口或大字号键盘下由内部滚动承接不溢出。
        child: editingListenable == null
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  buildQueueDrawer(),
                  Flexible(child: inputSurface),
                ],
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ValueListenableBuilder<ChatEditingTarget?>(
                    valueListenable: editingListenable,
                    builder: (context, target, _) => Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        buildQueueDrawer(hidden: target != null),
                        ChatEditingBanner(
                          target: target,
                          disabled: _accepting,
                          onCancel: _cancelEditing,
                        ),
                      ],
                    ),
                  ),
                  Flexible(child: inputSurface),
                ],
              ),
      ),
    );
  }

  Future<void> _submitWhileGenerating(GeneratingSendAction action) async {
    if (_panelOpen) _setPanelOpen(false);
    final text = _controller.text;
    final attachments = List<Attachment>.unmodifiable(_attachments);
    final activeId = ref.read(activeConversationProvider).conversationId;
    if (_accepting ||
        activeId == null ||
        (!hasNonWhitespaceText(text) && attachments.isEmpty)) {
      return;
    }
    final initialBranchId =
        ref.read(conversationThreadProvider(activeId)).value?.activeBranchId ??
        '';
    setState(() => _acceptingCount++);
    try {
      final freezeResult = await _freezeWritingBlockForSubmit(
        activeId,
        text,
        registerPendingPolish: false,
      );
      if (!mounted) return;
      // 异步刷盘与冻结草稿期间若用户已切走会话或分支，中止本次入队/插话避免跨会话/跨分支误投。
      if (ref.read(activeConversationProvider).conversationId != activeId) {
        return;
      }
      if (freezeResult case WritingBlockFreezeInvalid(:final reason)) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(buildAppSnackBar(content: Text(reason)));
        return;
      }
      final frozenDraft = freezeResult is WritingBlockFreezeSuccess
          ? freezeResult.snapshot
          : null;
      final activeBranchId =
          ref
              .read(conversationThreadProvider(activeId))
              .value
              ?.activeBranchId ??
          initialBranchId;
      if (frozenDraft != null &&
          activeBranchId != frozenDraft.target.branchId) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            buildAppSnackBar(content: const Text('当前分支已切换，请重新确认后再发送')),
          );
        return;
      }
      void clearSubmittedInput() {
        if (!mounted) return;
        // 仅清理本次实际提交且未被用户在异步冻结/持久化期间修改的内容与附件，避免覆盖新输入。
        if (_controller.text == text) _controller.clearInstant();
        final sentIds = attachments.map((attachment) => attachment.id).toSet();
        setState(() {
          _attachments = [
            for (final attachment in _attachments)
              if (!sentIds.contains(attachment.id)) attachment,
          ];
          _canSend =
              hasNonWhitespaceText(_controller.text) || _attachments.isNotEmpty;
        });
      }

      try {
        final notifier = ref.read(chatControllerProvider.notifier);
        switch (action) {
          case GeneratingSendAction.queue:
            // 先提交持久化写入确认成功再清空输入框，存储失败时保留用户输入并提示重试。
            await notifier.enqueueMessage(
              conversationId: activeId,
              branchId: activeBranchId,
              text: text,
              attachments: attachments,
              frozenDraftSnapshot: frozenDraft,
            );
            clearSubmittedInput();
          case GeneratingSendAction.steer:
            clearSubmittedInput();
            await notifier.steerMessage(
              conversationId: activeId,
              branchId: activeBranchId,
              text: text,
              attachments: attachments,
              frozenDraftSnapshot: frozenDraft,
            );
        }
      } catch (error) {
        if (!mounted) return;
        if (_controller.text.isEmpty && _attachments.isEmpty) {
          _controller.setValueInstant(
            TextEditingValue(
              text: text,
              selection: TextSelection.collapsed(offset: text.length),
            ),
          );
          setState(() {
            _attachments = List<Attachment>.of(attachments);
            _canSend = hasNonWhitespaceText(text) || attachments.isNotEmpty;
          });
        }
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            buildAppSnackBar(
              content: Text(error is Failure ? error.userMessage : '发送失败，稍后重试'),
            ),
          );
      }
    } finally {
      if (_acceptingCount > 0) _acceptingCount--;
      if (mounted) setState(() {});
    }
  }

  void _recallQueuedMessage(QueuedChatMessage item) {
    final removed = ref
        .read(chatControllerProvider.notifier)
        .removeQueuedMessage(item.conversationId, item.id);
    if (removed == null || !mounted) return;
    if (widget.editingTargetListenable?.value != null) {
      _cancelEditing();
    }
    if (_panelOpen) _setPanelOpen(false);
    final text = removed.message.text;
    _controller.setValueInstant(
      TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      ),
    );
    setState(() {
      _attachments = List<Attachment>.of(removed.message.attachments);
      _canSend = hasNonWhitespaceText(text) || _attachments.isNotEmpty;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  void _deleteQueuedMessage(QueuedChatMessage item) {
    final removed = ref
        .read(chatControllerProvider.notifier)
        .removeQueuedMessage(item.conversationId, item.id);
    if (removed == null || !mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        buildAppSnackBar(
          content: const Text('已取消排队消息'),
          action: SnackBarAction(
            label: '撤销',
            onPressed: () {
              ref
                  .read(chatControllerProvider.notifier)
                  .restoreQueuedMessage(removed.message, index: removed.index);
            },
          ),
        ),
      );
  }

  Future<void> _steerQueuedMessage(QueuedChatMessage item) async {
    try {
      await ref
          .read(chatControllerProvider.notifier)
          .steerQueuedMessage(item.conversationId, item.id);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '发送失败，稍后重试'),
          ),
        );
    }
  }

  Future<void> _send() async {
    if (_panelOpen) _setPanelOpen(false);
    final text = _controller.text;
    final attachments = List<Attachment>.unmodifiable(_attachments);
    final editingTarget = widget.editingTargetListenable?.value;
    final activeId = ref.read(activeConversationProvider).conversationId;
    final isCurrentGenerating = ref
        .read(chatControllerProvider)
        .conversationPhase(activeId)
        .isGenerating;
    if (_accepting ||
        (!hasNonWhitespaceText(text) && _attachments.isEmpty) ||
        isCurrentGenerating) {
      return;
    }
    var acceptReleased = false;
    void releaseAccepting({bool notify = true}) {
      if (acceptReleased) return;
      acceptReleased = true;
      if (_acceptingCount > 0) _acceptingCount--;
      if (notify && mounted) setState(() {});
    }

    setState(() => _acceptingCount++);
    try {
      final selection = await ref.read(modelSelectionProvider.future);
      if (!mounted) return;
      if (selection == null) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            buildAppSnackBar(
              content: const Text('尚未配置服务商与模型'),
              action: SnackBarAction(
                label: '去配置',
                onPressed: () => context.push('/settings/providers'),
              ),
            ),
          );
        return;
      }
      if (ref.read(activeConversationProvider).conversationId != activeId) {
        return;
      }
      final isStillGenerating = ref
          .read(chatControllerProvider)
          .conversationPhase(activeId)
          .isGenerating;
      if (isStillGenerating) return;
      void handleAccepted({required bool clearEdit}) {
        // 消息落库受理后即释放受理锁，允许用户切到新会话或空闲会话并发发送，
        // 同时保证本轮结束进入 finally 时不会误清后续提交的受理状态。
        releaseAccepting(notify: false);
        if (!mounted) return;
        if (_controller.text == text) _controller.clearInstant();
        final sentIds = attachments.map((attachment) => attachment.id).toSet();
        if (clearEdit) {
          _clearingEditLocally = true;
          _appliedEditRevision = null;
          widget.onCancelEditing?.call();
          _clearingEditLocally = false;
        }
        setState(() {
          _attachments = [
            for (final attachment in _attachments)
              if (!sentIds.contains(attachment.id)) attachment,
          ];
          _canSend =
              hasNonWhitespaceText(_controller.text) || _attachments.isNotEmpty;
        });
      }

      if (editingTarget != null &&
          editingTarget.message.conversationId == activeId) {
        await ref
            .read(chatControllerProvider.notifier)
            .editAndResend(
              targetMessageId: editingTarget.message.id,
              text: text,
              attachments: attachments,
              onAccepted: () => handleAccepted(clearEdit: true),
            );
      } else {
        if (editingTarget != null) _cancelEditing();
        final expectedBranchId = activeId == null
            ? null
            : ref
                  .read(conversationThreadProvider(activeId))
                  .value
                  ?.activeBranchId;
        final uiEvents = <UiEventPart>[
          if (activeId != null) ..._freezePerceptionForSend(activeId),
        ];
        FrozenWritingDraftSnapshot? frozenDraft;
        if (activeId != null) {
          final freezeResult = await _freezeWritingBlockForSubmit(
            activeId,
            text,
            registerPendingPolish: false,
          );
          if (!mounted) return;
          // 冻结草稿期间若已切换会话、分支或该会话开始生成，立即中止避免跨会话/跨分支误投。
          if (ref.read(activeConversationProvider).conversationId != activeId) {
            return;
          }
          if (ref
              .read(chatControllerProvider)
              .conversationPhase(activeId)
              .isGenerating) {
            return;
          }
          if (freezeResult case WritingBlockFreezeInvalid(:final reason)) {
            ScaffoldMessenger.of(context)
              ..hideCurrentSnackBar()
              ..showSnackBar(buildAppSnackBar(content: Text(reason)));
            return;
          }
          if (freezeResult case WritingBlockFreezeSuccess(:final snapshot)) {
            frozenDraft = snapshot;
            final currentBranchId = ref
                .read(conversationThreadProvider(activeId))
                .value
                ?.activeBranchId;
            if (currentBranchId != null &&
                currentBranchId != snapshot.target.branchId) {
              ScaffoldMessenger.of(context)
                ..hideCurrentSnackBar()
                ..showSnackBar(
                  buildAppSnackBar(content: const Text('当前分支已切换，请重新确认后再发送')),
                );
              return;
            }
            uiEvents.add(
              WritingBlockSessionController.buildSnapshotEventPart(snapshot),
            );
          }
        }
        await ref
            .read(chatControllerProvider.notifier)
            .send(
              text,
              attachments: attachments,
              uiEvents: uiEvents,
              expectedConversationId: activeId,
              expectedBranchId:
                  frozenDraft?.target.branchId ?? expectedBranchId,
              onAccepted: () => handleAccepted(clearEdit: false),
            );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            buildAppSnackBar(
              content: Text(error is Failure ? error.userMessage : '发送失败，稍后重试'),
            ),
          );
      }
    } finally {
      releaseAccepting();
    }
  }

  Future<void> _handlePanelAction(_ComposerAction action) async {
    _setPanelOpen(false);
    if (action == _ComposerAction.workspace) {
      await _openWorkspacePicker();
      return;
    }
    if (action == _ComposerAction.extensions) {
      FocusScope.of(context).unfocus();
      await showExtensionsPickerSheet(context);
      return;
    }
    if (action == _ComposerAction.prompts) {
      FocusScope.of(context).unfocus();
      final active = ref.read(activeConversationProvider);
      final assistant = ref.read(currentAssistantProvider(active));
      final rendered = await showMcpPromptPickerSheet(
        context,
        allowedServerIds: assistant?.mcpServerIds,
      );
      if (rendered == null || rendered.isEmpty || !mounted) return;
      final current = _controller.text;
      final nextText = current.trim().isEmpty
          ? rendered
          : '$current\n\n$rendered';
      _controller.setValueInstant(
        TextEditingValue(
          text: nextText,
          selection: TextSelection.collapsed(offset: nextText.length),
        ),
      );
      _onDraftChanged();
      _focusNode.requestFocus();
      return;
    }
    if (action == _ComposerAction.camera && !_modelSupportsImages()) {
      ScaffoldMessenger.of(context)
          .showSnackBar(buildAppSnackBar(content: const Text('当前模型未标记支持图片输入')));
      return;
    }
    try {
      final picker = await ref.read(attachmentPickerProvider.future);
      if (!mounted) return;
      final picked = switch (action) {
        _ComposerAction.camera => [?await picker.pickCameraImage()],
        _ComposerAction.gallery => await picker.pickImages(),
        _ComposerAction.file => await picker.pickFiles(),
        _ComposerAction.workspace ||
        _ComposerAction.extensions ||
        _ComposerAction.prompts => const <Attachment>[],
      };
      if (picked.isEmpty || !mounted) return;
      final supportsImages = _modelSupportsImages();
      final accepted = action == _ComposerAction.gallery && !supportsImages
          ? picked.where((item) => !item.isImage).toList()
          : picked;
      if (action == _ComposerAction.gallery &&
          !supportsImages &&
          accepted.length < picked.length) {
        ScaffoldMessenger.of(context).showSnackBar(
          buildAppSnackBar(
            content: Text(
              accepted.isEmpty ? '当前模型未标记支持图片输入' : '当前模型未标记支持图片输入，已仅保留视频路径',
            ),
          ),
        );
      }
      if (accepted.isEmpty) return;
      setState(() {
        _attachments = [..._attachments, ...accepted];
        _onDraftChanged();
      });
    } on Failure catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(buildAppSnackBar(content: Text(error.userMessage)));
      }
    }
  }

  Future<void> _openWorkspacePicker() async {
    FocusScope.of(context).unfocus();
    await showWorkspacePickerSheet(context);
  }

  Future<void> _resetWorkspace() async {
    try {
      await ref.read(chatControllerProvider.notifier).setWorkingDirectory(null);
    } on Failure catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(buildAppSnackBar(content: Text(error.userMessage)));
      }
    }
  }

  bool _modelSupportsImages() {
    return ref.read(modelSelectionProvider).value?.supportsImages ?? true;
  }

  bool _isUiPerceptionEnabled(
    ConversationThread thread, {
    required bool watch,
  }) {
    final global = watch
        ? ref.watch(personalizationSettingsProvider).value
        : ref.read(personalizationSettingsProvider).value;
    final active = watch
        ? ref.watch(activeConversationProvider)
        : ref.read(activeConversationProvider);
    final assistant = watch
        ? ref.watch(currentAssistantProvider(active))
        : ref.read(currentAssistantProvider(active));
    return resolveEffectiveContextPolicy(
      global: global ?? const GlobalPersonalizationSettings(),
      assistantPolicy: assistant?.contextPolicy,
      legacyAssistantMemoryScope: assistant?.memoryScope,
      isTemporarySession: thread.conversation.isTemporary,
      sessionPolicy: thread.conversation.sessionContextPolicy,
      hasProject: thread.conversation.projectId != null,
    ).uiPerceptionEnabled;
  }

  Widget _buildPerceptionChip(String conversationId) {
    final thread = ref.watch(conversationThreadProvider(conversationId)).value;
    if (thread == null) return const SizedBox.shrink();
    final hasAnyUi = thread.branch.any(
      (m) => m.parts.any((p) => p is GeneratedUiPart),
    );
    if (!hasAnyUi) return const SizedBox.shrink();
    if (!_isUiPerceptionEnabled(thread, watch: true)) {
      return const SizedBox.shrink();
    }

    final uiStates =
        ref
            .watch(
              conversationUiStatesProvider(
                conversationId,
                branchScopeKey: thread.activeBranchId,
              ),
            )
            .value ??
        const {};
    // 监听草稿手动覆盖态触发芯片与相关性重算
    ref.watch(uiPerceptionControllerProvider(conversationId));
    final topology = UiBranchTopology.build(
      branchMessages: thread.branch,
      stateRecords: uiStates,
    );
    if (topology.perceptionCandidates.isEmpty) return const SizedBox.shrink();

    final notifier = ref.read(
      uiPerceptionControllerProvider(conversationId).notifier,
    );
    final evaluated = notifier.evaluate(topology.perceptionCandidates);
    if (evaluated.isEmpty) return const SizedBox.shrink();

    return UiPerceptionChip(
      blocks: evaluated,
      onToggleUi: notifier.setUiIncluded,
      onToggleField: notifier.toggleFieldExcluded,
      onDropAll: notifier.dropAll,
      onUndoDropAll: notifier.undoDropAll,
    );
  }

  Widget _buildWritingBlockChip(String conversationId) {
    final thread = ref.watch(conversationThreadProvider(conversationId)).value;
    if (thread == null) return const SizedBox.shrink();
    final hasAnyDraft = thread.branch.any(
      (m) => m.parts.any((p) => p is WritingBlockPart),
    );
    if (!hasAnyDraft) return const SizedBox.shrink();

    final states =
        ref
            .watch(
              conversationWritingBlockStatesProvider(
                conversationId,
                branchId: thread.activeBranchId,
              ),
            )
            .value ??
        const <String, WritingBlockStateRecord>{};
    final composerState = ref.watch(
      writingBlockSessionControllerProvider.select(
        (map) => map[conversationId] ?? const WritingBlockComposerState(),
      ),
    );
    final candidates = WritingBlockPerceptionEngine.collectCandidates(
      conversationId: conversationId,
      branchId: thread.activeBranchId,
      branchMessages: thread.branch,
      states: states,
    );
    final evaluated = WritingBlockPerceptionEngine.evaluate(
      candidates: candidates,
      composerText: _controller.text,
      manualTarget: composerState.boundTarget,
      dismissedKeys: composerState.dismissedKeys,
    );
    if (!evaluated.isVisible) return const SizedBox.shrink();

    final notifier = ref.read(writingBlockSessionControllerProvider.notifier);
    return WritingBlockPerceptionChip(
      result: evaluated,
      showPolishPresets:
          composerState.boundViaPolishButton && _controller.text.trim().isEmpty,
      onSelectCandidate: (candidate) => notifier.bindTarget(
        candidate.toTargetRef(),
        requestFocus: true,
        viaPolishButton: false,
      ),
      onDismiss: () => notifier.dismissTarget(
        conversationId,
        candidateKey: evaluated.selected?.compositeKey,
      ),
      onApplyPreset: (preset) {
        final nextText = '请将这份草稿改得$preset一些';
        _controller.setValueInstant(
          TextEditingValue(
            text: nextText,
            selection: TextSelection.collapsed(offset: nextText.length),
          ),
        );
        setState(() => _canSend = true);
        _focusNode.requestFocus();
      },
    );
  }

  Future<WritingBlockFreezeResult> _freezeWritingBlockForSubmit(
    String conversationId,
    String composerText, {
    bool registerPendingPolish = true,
  }) async {
    final thread = ref.read(conversationThreadProvider(conversationId)).value;
    if (thread == null) return const WritingBlockFreezeNone();
    return ref
        .read(writingBlockSessionControllerProvider.notifier)
        .freezeTargetForSubmission(
          conversationId: conversationId,
          activeBranchId: thread.activeBranchId,
          branchMessages: thread.branch,
          composerText: composerText,
          registerPendingPolish: registerPendingPolish,
        );
  }

  List<UiEventPart> _freezePerceptionForSend(String conversationId) {
    final thread = ref.read(conversationThreadProvider(conversationId)).value;
    if (thread == null) return const [];
    final hasAnyUi = thread.branch.any(
      (m) => m.parts.any((p) => p is GeneratedUiPart),
    );
    if (!hasAnyUi) return const [];
    if (!_isUiPerceptionEnabled(thread, watch: false)) return const [];
    final uiStates =
        ref
            .read(
              conversationUiStatesProvider(
                conversationId,
                branchScopeKey: thread.activeBranchId,
              ),
            )
            .value ??
        const {};
    final topology = UiBranchTopology.build(
      branchMessages: thread.branch,
      stateRecords: uiStates,
    );
    if (topology.perceptionCandidates.isEmpty) return const [];
    final frozen = ref
        .read(uiPerceptionControllerProvider(conversationId).notifier)
        .freezeAndReset(topology.perceptionCandidates);
    if (frozen.isEmpty) return const [];
    final label = frozen.uiCount == 1
        ? '${frozen.blocks.first.title} · ${frozen.fieldCount} 项'
        : '${frozen.uiCount} 个界面 · ${frozen.fieldCount} 项';
    return [
      UiEventPart(
        kind: UiEventKind.stateSnapshot,
        uiId: frozen.blocks.first.uiId,
        title: label,
        fields: [
          for (final b in frozen.blocks)
            for (final f in b.fields)
              if (!f.excluded)
                UiEventField(
                  label: frozen.uiCount > 1
                      ? '${b.title} · ${f.label}'
                      : f.label,
                  value: f.currentText,
                  initialValue: f.initialText,
                  uiTitle: b.title,
                  uiId: b.uiId,
                  revision: b.revision,
                  derived: f.derived,
                ),
        ],
        observationText: frozen.observationText,
        frozenAt: frozen.frozenAt,
        uiCount: frozen.uiCount,
        fieldCount: frozen.fieldCount,
      ),
    ];
  }

  static String _shortWorkspaceLabel(String path) {
    final trimmed = path.endsWith('/') && path.length > 1
        ? path.substring(0, path.length - 1)
        : path;
    final parts = trimmed.split('/').where((s) => s.isNotEmpty).toList();
    if (parts.isEmpty) return '/';
    return parts.last;
  }
}

class _ActiveWorkspaceBar extends StatelessWidget {
  const _ActiveWorkspaceBar({
    required this.path,
    required this.disabled,
    required this.onTap,
    required this.onReset,
  });

  final String path;
  final bool disabled;
  final VoidCallback onTap;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s),
      child: Material(
        color: qy.code,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.innerAll,
          side: BorderSide(color: qy.line),
        ),
        clipBehavior: Clip.antiAlias,
        child: Row(
          children: [
            Expanded(
              child: InkWell(
                key: const ValueKey('chat-active-workspace'),
                onTap: disabled ? null : onTap,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 7, 6, 7),
                  child: Row(
                    children: [
                      QiaoyueIcon(
                        QiaoyueIcons.workspace,
                        size: 14,
                        color: qy.accent,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '工作区',
                        style: TextStyle(
                          fontSize: 12,
                          height: 16 / 12,
                          fontWeight: FontWeight.w600,
                          color: qy.ink2,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          path,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: QiaoyueTypography.mono(
                            fontSize: 12,
                            height: 16,
                            color: qy.ink,
                            tabular: false,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            IconButton(
              key: const ValueKey('chat-reset-workspace'),
              tooltip: '恢复默认工作区',
              visualDensity: VisualDensity.compact,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              color: qy.ink2,
              onPressed: disabled ? null : onReset,
              icon: const QiaoyueIcon(QiaoyueIcons.close, size: 14),
            ),
          ],
        ),
      ),
    );
  }
}

class _ComposerActionPanel extends StatelessWidget {
  const _ComposerActionPanel({
    required this.animation,
    required this.open,
    required this.hasCustomWorkspace,
    required this.workspaceLabel,
    required this.extensionCount,
    required this.promptCount,
    required this.onSelect,
  });

  final Animation<double> animation;
  final bool open;
  final bool hasCustomWorkspace;
  final String? workspaceLabel;
  final int extensionCount;
  final int promptCount;
  final ValueChanged<_ComposerAction> onSelect;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: animation,
      builder: (context, child) {
        if (!open && animation.isDismissed) return const SizedBox.shrink();
        return ExcludeFocus(
          excluding: !open,
          child: IgnorePointer(
            ignoring: !open,
            child: ClipRect(
              child: SizeTransition(
                sizeFactor: animation,
                alignment: Alignment.topCenter,
                child: FadeTransition(opacity: animation, child: child),
              ),
            ),
          ),
        );
      },
      child: _ComposerActionPanelContent(
        hasCustomWorkspace: hasCustomWorkspace,
        workspaceLabel: workspaceLabel,
        extensionCount: extensionCount,
        promptCount: promptCount,
        onSelect: onSelect,
      ),
    );
  }
}

class _ComposerActionPanelContent extends StatelessWidget {
  const _ComposerActionPanelContent({
    required this.hasCustomWorkspace,
    required this.workspaceLabel,
    required this.extensionCount,
    required this.promptCount,
    required this.onSelect,
  });

  final bool hasCustomWorkspace;
  final String? workspaceLabel;
  final int extensionCount;
  final int promptCount;
  final ValueChanged<_ComposerAction> onSelect;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final items = [
      (
        action: _ComposerAction.camera,
        key: const ValueKey('attach-camera'),
        label: '拍照',
        icon: QiaoyueIcons.camera,
        active: false,
      ),
      (
        action: _ComposerAction.gallery,
        key: const ValueKey('attach-gallery'),
        label: '相册',
        icon: QiaoyueIcons.gallery,
        active: false,
      ),
      (
        action: _ComposerAction.file,
        key: const ValueKey('attach-file'),
        label: '文件',
        icon: QiaoyueIcons.file,
        active: false,
      ),
      (
        action: _ComposerAction.workspace,
        key: const ValueKey('attach-workspace'),
        label: workspaceLabel == null ? '工作区' : '工作区',
        icon: QiaoyueIcons.workspace,
        active: hasCustomWorkspace,
      ),
      (
        action: _ComposerAction.extensions,
        key: const ValueKey('attach-extensions'),
        label: extensionCount > 0 ? '扩展 ($extensionCount)' : '扩展',
        icon: QiaoyueIcons.extensions,
        active: extensionCount > 0,
      ),
      if (promptCount > 0)
        (
          action: _ComposerAction.prompts,
          key: const ValueKey('attach-mcp-prompts'),
          label: '提示词 ($promptCount)',
          icon: QiaoyueIcons.prompt,
          active: false,
        ),
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Padding(
          padding: EdgeInsets.symmetric(vertical: AppSpacing.xs),
          child: QiaoyueDashedDivider(),
        ),
        Padding(
          padding: const EdgeInsets.only(
            top: AppSpacing.xs,
            bottom: AppSpacing.xs,
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final textScale = MediaQuery.textScalerOf(context).scale(13);
              final twoRows =
                  constraints.maxWidth < items.length * (64 + textScale);
              Widget tile(
                ({
                  _ComposerAction action,
                  ValueKey<String> key,
                  String label,
                  QiaoyueIconData icon,
                  bool active,
                })
                item,
              ) {
                return AppInteractiveSurface(
                  key: item.key,
                  color: item.active ? qy.sel : qy.user,
                  borderColor: item.active ? qy.accent : qy.line,
                  radius: AppRadius.control,
                  onTap: () => onSelect(item.action),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.s,
                      vertical: AppSpacing.m,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Stack(
                          clipBehavior: Clip.none,
                          children: [
                            ExcludeSemantics(
                              child: QiaoyueIcon(
                                item.icon,
                                size: 20,
                                color: item.active ? qy.accent : qy.ink,
                              ),
                            ),
                            if (item.active)
                              Positioned(
                                right: -4,
                                top: -2,
                                child: Container(
                                  width: 6,
                                  height: 6,
                                  decoration: BoxDecoration(
                                    color: qy.accent,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          item.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            height: 18 / 13,
                            fontWeight: FontWeight.w500,
                            color: item.active ? qy.accent : qy.ink,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }

              if (twoRows) {
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  spacing: AppSpacing.s,
                  children: [
                    Row(
                      spacing: AppSpacing.s,
                      children: [
                        Expanded(child: tile(items[0])),
                        Expanded(child: tile(items[1])),
                        Expanded(child: tile(items[2])),
                      ],
                    ),
                    Row(
                      spacing: AppSpacing.s,
                      children: [
                        for (var i = 3; i < items.length; i++)
                          Expanded(child: tile(items[i])),
                      ],
                    ),
                  ],
                );
              }
              return Row(
                spacing: AppSpacing.s,
                children: [
                  for (final item in items) Expanded(child: tile(item)),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}
