import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_background.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/app_top_bar.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/datasources/local/attachment_storage.dart';
import '../../../data/models/attachment.dart';
import '../../../data/models/chat_message.dart';
import '../../../data/models/conversation.dart';
import '../../../data/models/conversation_search_result.dart';
import '../../../data/models/message_part.dart';
import '../../../data/models/reasoning_effort.dart';
import '../../../data/models/tool_call_record.dart';
import '../../../data/models/writing_block.dart';
import '../../../data/repositories/conversation_repository.dart';
import '../../../data/repositories/generated_ui_repository.dart';
import '../../../data/repositories/memory_governance.dart';
import '../../../data/repositories/memory_repository.dart';
import '../../../data/repositories/tool_call_repository.dart';
import '../../../data/repositories/writing_block_repository.dart';
import '../browser/workbench/side_ask/side_ask_controller.dart';
import '../browser/workbench/workbench_controller.dart';
import '../browser/workbench/workbench_drawer_overlay.dart';
import '../browser/workbench/workbench_models.dart';
import '../browser/workbench/workbench_panel.dart';
import '../execution/execution_api.g.dart';
import '../execution/execution_controller.dart';
import '../execution/execution_setup_controller.dart';
import '../execution/virtual_display_preview_controller.dart';
import '../generative_ui/engine/ui_branch_topology.dart';
import '../generative_ui/models/ui_state_record.dart';
import '../generative_ui/state/branch_tool_calls_tracker.dart';
import '../generative_ui/state/ui_perception_controller.dart';
import '../generative_ui/state/ui_tool_action_runner.dart';
import '../generative_ui/widgets/generative_ui_chat_scope.dart';
import '../memory/memory_tools.dart';
import '../memory/memory_ui_helpers.dart';
import '../writing_block/writing_block_chat_scope.dart';
import '../writing_block/writing_block_session.dart';
import '../projects/project_navigation.dart';
import '../projects/project_providers.dart';
import '../tasks/command_task_controller.dart';
import 'chat_controller.dart';
import 'chat_drawer_push_back.dart';
import 'chat_editing_banner.dart';
import 'chat_empty_state.dart';
import 'chat_expand_composer_button.dart';
import 'chat_horizontal_drag_priority.dart';
import 'chat_input_bar.dart';
import 'ui_perception_send_helper.dart';
import 'chat_markdown_media_context.dart';
import 'chat_run_banner.dart';
import 'chat_selection_area.dart';
import 'chat_transcript.dart';
import 'conversation_drawer.dart';
import 'drawer_predictive_back_host.dart';
import 'model_picker_sheet.dart';
import 'model_selection.dart';
import 'sidebar_mode.dart';
import 'tool_confirmation_host.dart';
import '../../core/widgets/icons/icons.dart';

/// 聊天页顶栏、阅读区、输入栏与会话侧栏。
/// 会话切换使用巧月轻量垂直浮现；空状态退场对齐原型 `.empty.gone`（上移 -14dp + 240ms 淡出）。
Widget _conversationTransition(
  Widget child,
  Animation<double> progress,
) => AnimatedBuilder(
  animation: progress,
  child: RepaintBoundary(child: child),
  builder: (context, inner) {
    final raw = progress.value;
    final reversing = progress.status == AnimationStatus.reverse;
    if (reversing) {
      // 退场按倒放求值：easeIn 倒放即起手即淡的 easeOut 淡出。
      final opacity = Curves.easeIn.transform(
        ((raw - 0.35) / 0.65).clamp(0.0, 1.0),
      );
      final t = AppMotion.rowRiseCurve.transform(1 - raw);
      return Opacity(
        opacity: opacity,
        child: Transform.translate(offset: Offset(0, -14 * t), child: inner),
      );
    }
    final opacity = Curves.easeOut.transform((raw * 1.8).clamp(0.0, 1.0));
    final t = AppMotion.contentRiseCurve.transform(raw);
    return Opacity(
      opacity: opacity,
      child: Transform.translate(offset: Offset(0, 10 * (1 - t)), child: inner),
    );
  },
);

class ChatPage extends ConsumerStatefulWidget {
  const ChatPage({this.projectId, super.key});

  final String? projectId;

  @override
  ConsumerState<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends ConsumerState<ChatPage> {
  /// 顶栏默认高度。
  static const _defaultToolbarHeight = 64.0;
  static const _drawerOpenTouchSlop = 36.0;
  static const _contentMaxWidth = 840.0;

  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final _selectionController = ChatSelectionController();
  final _composerExtent = ValueNotifier<double>(0);
  final _composerExpandController = ChatComposerExpandController();
  final _runBannerExtent = ValueNotifier<double>(0);
  final _editingTarget = ValueNotifier<ChatEditingTarget?>(null);
  final _drawerOpen = ValueNotifier<bool>(false);
  final _workbenchOpen = ValueNotifier<bool>(false);
  final _anyDrawerOpen = ValueNotifier<bool>(false);
  final _guardDrawerOpening = ValueNotifier<bool>(true);
  final _hasSelection = ValueNotifier<bool>(false);
  final _drawerPushBack = ChatDrawerPushBackController();
  late final WorkbenchDrawerController _workbenchDrawer =
      WorkbenchDrawerController(onChanged: _onWorkbenchChanged);
  StreamSubscription<void>? _virtualDisplayReturnSub;
  int _editRevision = 0;
  bool _drawerHasOpenedOnce = false;
  bool _drawerAnimateNextOpen = false;
  bool _selectionSyncScheduled = false;

  @override
  void initState() {
    super.initState();
    _selectionController.addListener(_onSelectionChanged);
    _virtualDisplayReturnSub = ref
        .read(virtualDisplayPreviewControllerProvider.notifier)
        .returnToWorkbenchStream()
        .listen((_) {
          if (!mounted) return;
          _openWorkbench(kind: WorkbenchTabKind.virtualDisplay);
        });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _clearVisibleConversationNotification();
  }

  void _clearVisibleConversationNotification() {
    if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
    if (!ref.read(executionControllerProvider).foreground) return;
    final conversationId = ref.read(activeConversationProvider).conversationId;
    if (conversationId == null || conversationId.isEmpty) return;
    ref
        .read(executionControllerProvider.notifier)
        .clearConversationNotification(conversationId);
  }

  void _syncSelectionState() {
    final hasSelection = _selectionController.hasSelection;
    if (_hasSelection.value != hasSelection) {
      _hasSelection.value = hasSelection;
      _syncAndroidBackHandling();
    }
  }

  /// 首页根路由增删 LocalHistoryEntry 或切换侧栏 / 选区时，显式同步 Android 返回接管态，
  /// 确保系统返回手势与预测性返回均能路由到 Flutter 而不是直接退出应用。
  void _syncAndroidBackHandling() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      final canHandlePop =
          Navigator.of(context).canPop() ||
          _drawerOpen.value ||
          _workbenchOpen.value ||
          _hasSelection.value;
      NavigationNotification(canHandlePop: canHandlePop).dispatch(context);
    });
  }

  void _onSelectionChanged() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase !=
        SchedulerPhase.persistentCallbacks) {
      _syncSelectionState();
      return;
    }
    // 切换会话或惰性列表回收选中消息时，不在树的构建/销毁阶段触发通知。
    if (_selectionSyncScheduled) return;
    _selectionSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _selectionSyncScheduled = false;
      if (mounted) _syncSelectionState();
    });
  }

  @override
  void dispose() {
    unawaited(_virtualDisplayReturnSub?.cancel());
    _virtualDisplayReturnSub = null;
    _selectionController.removeListener(_onSelectionChanged);
    _selectionController.dispose();
    _composerExtent.dispose();
    _composerExpandController.dispose();
    _runBannerExtent.dispose();
    _editingTarget.dispose();
    _drawerOpen.dispose();
    _workbenchOpen.dispose();
    _anyDrawerOpen.dispose();
    _guardDrawerOpening.dispose();
    _hasSelection.dispose();
    _workbenchDrawer.dispose();
    _drawerPushBack.dispose();
    super.dispose();
  }

  void _beginEditUserMessage(
    ChatMessage message,
    List<Attachment> attachments,
  ) {
    _selectionController.clearSelection();
    _editingTarget.value = ChatEditingTarget(
      message: message,
      attachments: attachments,
      revision: ++_editRevision,
    );
  }

  void _cancelEditUserMessage() {
    if (_editingTarget.value != null) {
      _editingTarget.value = null;
    }
  }

  void _openDrawer() {
    if (_workbenchOpen.value) _workbenchDrawer.close();
    _scaffoldKey.currentState?.openDrawer();
  }

  void _openWorkbench({String? tabId, WorkbenchTabKind? kind}) {
    if (_drawerOpen.value) _scaffoldKey.currentState?.closeDrawer();
    final ownerId =
        ref.read(activeConversationProvider).conversationId ??
        draftWorkbenchOwnerId;
    if (kind == WorkbenchTabKind.virtualDisplay) {
      unawaited(
        ref
            .read(workbenchControllerProvider.notifier)
            .focusOrOpenVirtualDisplayTab(ownerId),
      );
    } else if (tabId != null && tabId.isNotEmpty) {
      ref
          .read(workbenchControllerProvider.notifier)
          .focusAgentBrowserTab(ownerId, preferredTabId: tabId);
    }
    _workbenchDrawer.open();
  }

  Future<void> _floatVirtualDisplay() async {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final reply = await ref
        .read(virtualDisplayPreviewControllerProvider.notifier)
        .enterFloating(darkTheme: dark);
    if (!mounted || reply.ok) return;
    if (reply.errorCode == 'overlayPermissionRequired') {
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(reply.message ?? '需要悬浮窗权限才能开启悬浮虚拟屏窗口'),
            action: SnackBarAction(
              label: '去授权',
              onPressed: () => unawaited(
                ref
                    .read(executionSetupApiProvider)
                    .openPermissionSettings(PermissionScreen.overlay),
              ),
            ),
          ),
        );
      return;
    }
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        buildAppSnackBar(content: Text(reply.message ?? '当前没有可悬浮的活跃虚拟屏')),
      );
  }

  void _showMemoryMutationToast(MemoryMutationEvent event) {
    final label = switch (event.action) {
      MemoryMutationAction.create => '已记住新内容',
      MemoryMutationAction.replace ||
      MemoryMutationAction.update ||
      MemoryMutationAction.merge => '已更新记忆',
      MemoryMutationAction.delete => '已忘记对应记忆',
    };
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        buildAppSnackBar(
          content: Text(label),
          action: SnackBarAction(
            label: '撤销',
            onPressed: () => unawaited(_undoOrInspectMemoryMutation(event)),
          ),
        ),
      );
  }

  Future<void> _undoOrInspectMemoryMutation(MemoryMutationEvent event) async {
    try {
      final repo = await ref.read(memoryRepositoryProvider.future);
      final logs = await repo.listChangeLogs(
        memoryId: event.memoryId,
        limit: 1,
      );
      final operationId = logs.firstOrNull?.operationId;
      if (operationId != null && operationId.isNotEmpty) {
        final result = await repo.undoOperation(operationId);
        if (result.undone) {
          await syncMemoryMutationSideEffects(
            ref,
            invalidateEmbeddingCache: true,
            notifyPrivacyOrPermissionChanged: true,
          );
          if (!mounted) return;
          ScaffoldMessenger.maybeOf(context)
            ?..hideCurrentSnackBar()
            ..showSnackBar(
              buildAppSnackBar(
                content: const Text('已撤销本次记忆变更'),
                action: SnackBarAction(
                  label: '查看',
                  onPressed: () {
                    if (mounted) context.push('/settings/memories?tab=history');
                  },
                ),
              ),
            );
          return;
        }
      }
      if (mounted) context.push('/settings/memories?tab=history');
    } on Failure catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: Text(error.userMessage)));
    }
  }

  void _syncDrawerGuards() {
    final anyOpen = _drawerOpen.value || _workbenchOpen.value;
    if (_anyDrawerOpen.value != anyOpen) {
      _anyDrawerOpen.value = anyOpen;
    }
    final shouldGuard = !anyOpen;
    if (_guardDrawerOpening.value != shouldGuard) {
      _guardDrawerOpening.value = shouldGuard;
    }
  }

  bool _consumeDrawerIntro() {
    if (!_drawerAnimateNextOpen) return false;
    _drawerAnimateNextOpen = false;
    return true;
  }

  void _onDrawerChanged(bool isOpen) {
    // 侧栏收起时框架会把焦点按历史恢复到输入框（键盘误弹），开关时都主动释放。
    FocusManager.instance.primaryFocus?.unfocus();
    // 系统返回等非触摸关闭也要让推压卡片逐帧跟随侧栏复原。
    _drawerPushBack.wake();
    if (_drawerOpen.value != isOpen) {
      if (isOpen && !_drawerHasOpenedOnce) {
        _drawerHasOpenedOnce = true;
        _drawerAnimateNextOpen = true;
      } else if (!isOpen) {
        _drawerAnimateNextOpen = false;
      }
      // 仅更新局部 ValueNotifier，避免开关侧栏中途触发整个 ChatPage / 消息列表 / 侧栏重建。
      _drawerOpen.value = isOpen;
      _syncDrawerGuards();
      _syncAndroidBackHandling();
    }
  }

  void _onWorkbenchChanged(bool isOpen) {
    FocusManager.instance.primaryFocus?.unfocus();
    _drawerPushBack.wake();
    if (_workbenchOpen.value != isOpen) {
      _workbenchOpen.value = isOpen;
      _syncDrawerGuards();
      _syncAndroidBackHandling();
    }
  }

  void _onRunBannerHeightChanged(double height) {
    if (!mounted || _runBannerExtent.value == height) return;
    _runBannerExtent.value = height;
  }

  void _onComposerHeightChanged(double height) {
    if (!mounted || _composerExtent.value == height) return;
    _composerExtent.value = height;
  }

  Future<void> _openOrdinaryConversation(Conversation conversation) async {
    try {
      await ref
          .read(chatControllerProvider.notifier)
          .openConversation(
            conversation.id,
            isCurrent: () =>
                mounted && ModalRoute.of(context)?.isCurrent == true,
          );
      if (mounted &&
          ref.read(activeConversationProvider).conversationId ==
              conversation.id &&
          GoRouterState.of(context).uri.path != '/') {
        context.go('/');
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        buildAppSnackBar(
          content: Text(error is Failure ? error.userMessage : '打开会话失败，请重试'),
        ),
      );
    }
  }

  Future<void> _openSearchHit(ConversationSearchHit hit, String query) async {
    final conversation = hit.conversation;
    final targetProjectId = conversation.projectId;
    try {
      if (targetProjectId != null) {
        if (widget.projectId == targetProjectId) {
          await ref
              .read(chatControllerProvider.notifier)
              .openConversationAndReveal(
                conversation.id,
                messageId: hit.matchedMessageId,
                query: query,
                expectedProjectId: targetProjectId,
                isCurrent: () =>
                    mounted && ModalRoute.of(context)?.isCurrent == true,
              );
        } else {
          await openProjectConversation(
            context,
            ref,
            targetProjectId,
            conversationId: conversation.id,
            messageId: hit.matchedMessageId,
            query: query,
          );
        }
        return;
      }
      await ref
          .read(chatControllerProvider.notifier)
          .openConversationAndReveal(
            conversation.id,
            messageId: hit.matchedMessageId,
            query: query,
            isCurrent: () =>
                mounted && ModalRoute.of(context)?.isCurrent == true,
          );
      if (mounted &&
          ref.read(activeConversationProvider).conversationId ==
              conversation.id &&
          GoRouterState.of(context).uri.path != '/') {
        context.go('/');
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        buildAppSnackBar(
          content: Text(error is Failure ? error.userMessage : '打开会话失败，请重试'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    // 保持侧栏会话列表流在页面驻留期常热，打开侧栏首帧即命中缓存，避免每次拉出重查数据库。
    ref.listen(standaloneConversationsProvider, (_, _) {});
    ref.listen(chatMemoryFeedbackProvider, (previous, next) {
      if (next == null || previous?.seq == next.seq) return;
      if (next.conversationId !=
          ref.read(activeConversationProvider).conversationId) {
        return;
      }
      _showMemoryMutationToast(next.event);
    });
    ref.listen<bool>(executionControllerProvider.select((s) => s.foreground), (
      previous,
      foreground,
    ) {
      if (foreground && previous != true) {
        _clearVisibleConversationNotification();
      }
    });
    ref.listen<String?>(
      activeConversationProvider.select((s) => s.conversationId),
      (previous, next) {
        if (previous != next) {
          _drawerPushBack.invalidateSnapshots();
          if (next == null && _workbenchOpen.value) {
            _workbenchDrawer.close();
          }
          if (next != null) {
            _clearVisibleConversationNotification();
          }
        }
        final target = _editingTarget.value;
        if (target != null && target.message.conversationId != next) {
          _editingTarget.value = null;
        }
      },
    );
    final active = ref.watch(activeConversationProvider);
    final conversationId = active.conversationId;
    final projectId = active.projectId;
    final project = projectId == null
        ? null
        : ref.watch(projectProvider(projectId));
    final threadMeta = conversationId == null
        ? null
        : ref.watch(
            conversationThreadProvider(conversationId).select(
              (thread) => (
                workspaceId: thread.value?.conversation.workspaceId,
                title: thread.value?.conversation.title,
                isTemporary: thread.value?.conversation.isTemporary ?? false,
                personalizationPaused:
                    thread
                        .value
                        ?.conversation
                        .sessionContextPolicy
                        ?.personalizationDisabled ==
                    true,
              ),
            ),
          );
    final isTemporarySession = conversationId == null
        ? active.draftTemporary
        : (threadMeta?.isTemporary ?? false);
    final sessionPersonalizationPaused = conversationId == null
        ? active.draftSessionPolicy?.personalizationDisabled == true
        : (threadMeta?.personalizationPaused ?? false);
    final workspaceId = conversationId == null
        ? project?.value?.workspaceId
        : threadMeta?.workspaceId;
    final conversationTitle = threadMeta?.title;
    final workbenchOwnerId = conversationId ?? draftWorkbenchOwnerId;
    final customWorkingDir = ref
        .watch(conversationWorkingDirectoryProvider)
        .value;
    final selection = ref.watch(modelSelectionProvider);
    final theme = Theme.of(context);
    final qy = context.qy;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final drawerWidth = math.min(screenWidth * 0.88, 344.0);
    final contentGestureSettings = MediaQuery.gestureSettingsOf(context);
    final scaler = MediaQuery.textScalerOf(context);
    final titleStyle = QiaoyueTypography.serif(
      fontSize: 18,
      height: 24,
      fontWeight: FontWeight.w600,
      color: qy.ink,
    );
    final modelStyle = TextStyle(
      fontSize: 12,
      height: 16 / 12,
      fontWeight: FontWeight.w400,
      color: qy.ink2,
    );
    final contentHeight =
        scaler.scale(18) * (24 / 18) + scaler.scale(12) * (16 / 12) + 8;
    final toolbarHeight = math.max(_defaultToolbarHeight, contentHeight);
    final modelLabel = selection.hasError
        ? '模型加载失败'
        : selection.value?.model ?? (selection.isLoading ? '正在读取模型…' : '未配置模型');
    final current = selection.value;
    final assistantName =
        ref.watch(
          currentAssistantProvider(active)
              .select((assistant) => assistant?.name),
        ) ??
        '相月';

    final page = ListenableBuilder(
      listenable: Listenable.merge([
        _drawerOpen,
        _workbenchOpen,
        _hasSelection,
      ]),
      child: AppBackground(
        child: WorkbenchHostScope(
          onOpenWorkbench: ({tabId}) => _openWorkbench(tabId: tabId),
          onOpenVirtualDisplay: () =>
              _openWorkbench(kind: WorkbenchTabKind.virtualDisplay),
          onFloatVirtualDisplay: () => unawaited(_floatVirtualDisplay()),
          child: ChatDrawerPushBackScope(
            controller: _drawerPushBack,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Scaffold(
                  key: _scaffoldKey,
                  backgroundColor: Colors.transparent,
                  extendBodyBehindAppBar: true,
                  drawerEnableOpenDragGesture: true,
                  drawerEdgeDragWidth: screenWidth,
                  onDrawerChanged: _onDrawerChanged,
                  appBar: PreferredSize(
                    preferredSize: Size.fromHeight(toolbarHeight),
                    child: ChatDrawerPushBackSurface.topBar(
                      controller: _drawerPushBack,
                      child: _ChatContentGestureSettings(
                        settings: contentGestureSettings,
                        child: AppTopBar(
                          toolbarHeight: toolbarHeight,
                          titleSpacing: 4,
                          showDivider: false,
                          automaticallyImplyLeading: false,
                          leading: IconButton(
                            tooltip: widget.projectId == null ? '打开侧栏' : '返回项目',
                            onPressed: widget.projectId == null
                                ? _openDrawer
                                : () => context.pop(),
                            icon: widget.projectId == null
                                ? QiaoyueDrawerMenuIcon(color: qy.ink)
                                : QiaoyueIcon(
                                    QiaoyueIcons.back,
                                    size: 22,
                                    color: qy.ink,
                                  ),
                          ),
                          title: Tooltip(
                            message: '选择助手和模型',
                            child: Material(
                              type: MaterialType.transparency,
                              child: InkWell(
                                key: const ValueKey('chat-model-picker'),
                                borderRadius: AppRadius.innerAll,
                                onTap: () => showModelPickerSheet(context),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                    vertical: 4,
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Flexible(
                                            child: Text(
                                              widget.projectId == null
                                                  ? assistantName
                                                  : project?.value?.name ??
                                                        '项目会话',
                                              key: const ValueKey(
                                                'chat-assistant-name',
                                              ),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: titleStyle,
                                            ),
                                          ),
                                          if (isTemporarySession ||
                                              sessionPersonalizationPaused) ...[
                                            const SizedBox(width: 6),
                                            QiaoyueStatusPill(
                                              key: const ValueKey(
                                                'chat-session-privacy-pill',
                                              ),
                                              label: isTemporarySession
                                                  ? '临时'
                                                  : '无记忆',
                                              tone: QiaoyuePillTone.neutral,
                                              showDot: false,
                                            ),
                                          ],
                                        ],
                                      ),
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Flexible(
                                            child: Text(
                                              modelLabel,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: modelStyle.copyWith(
                                                color: selection.hasError
                                                    ? qy.err
                                                    : qy.ink2,
                                              ),
                                            ),
                                          ),
                                          if (current?.supportsReasoning ==
                                                  true &&
                                              current!.effort !=
                                                  ReasoningEffort.off) ...[
                                            Text(' · ', style: modelStyle),
                                            Text(
                                              current.effort.label,
                                              key: const ValueKey(
                                                'chat-reasoning-effort',
                                              ),
                                              maxLines: 1,
                                              style: modelStyle,
                                            ),
                                          ],
                                          const SizedBox(width: 3),
                                          QiaoyueIcon(
                                            QiaoyueIcons.chevronDown,
                                            size: 14,
                                            color: qy.ink2,
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                          actions: [
                            if (widget.projectId != null)
                              IconButton(
                                tooltip: '打开侧栏',
                                onPressed: _openDrawer,
                                icon: QiaoyueDrawerMenuIcon(
                                  size: 20,
                                  color: qy.ink,
                                ),
                              ),
                            if (conversationId != null) ...[
                              _WorkbenchTopBarButton(
                                ownerId: workbenchOwnerId,
                                onPressed: _openWorkbench,
                              ),
                              IconButton(
                                tooltip: '新会话',
                                onPressed: () => ref
                                    .read(chatControllerProvider.notifier)
                                    .startNewConversation(projectId: projectId),
                                icon: QiaoyueIcon(
                                  QiaoyueIcons.newChat,
                                  size: 20,
                                  color: qy.ink,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                  drawer: _ChatContentGestureSettings(
                    settings: contentGestureSettings,
                    child: DrawerPredictiveBackHost(
                      isOpenListenable: _drawerOpen,
                      pushBackController: _drawerPushBack,
                      onCommitClose: () =>
                          _scaffoldKey.currentState?.closeDrawer(),
                      child: ChatDrawerPushBackProbe(
                        controller: _drawerPushBack,
                        child: ConversationDrawer(
                          openListenable: _drawerOpen,
                          consumeAnimateIntro: _consumeDrawerIntro,
                          width: drawerWidth,
                          onNewConversation: widget.projectId == null
                              ? null
                              : () => context.go('/'),
                          onOpenConversation: _openOrdinaryConversation,
                          onOpenSearchHit: _openSearchHit,
                          onDuplicatedConversation: widget.projectId == null
                              ? null
                              : (_) => context.go('/'),
                          onOpenProject: (id) async {
                            ref
                                .read(sidebarModeControllerProvider.notifier)
                                .select(SidebarMode.projects);
                            if (widget.projectId == null) {
                              await openProjectPage(context, ref, id);
                            } else {
                              final router = GoRouter.of(context);
                              router.pop();
                              if (id != widget.projectId) {
                                router.push<void>('/projects/$id');
                              }
                            }
                          },
                        ),
                      ),
                    ),
                  ),
                  body: ChatDrawerPushBackSurface.body(
                    controller: _drawerPushBack,
                    child: _ChatContentGestureSettings(
                      settings: contentGestureSettings,
                      child: ChatHorizontalDragRegion(
                        child: SafeArea(
                          top: false,
                          bottom: false,
                          child: LayoutBuilder(
                            builder: (context, constraints) {
                              // Scaffold 把包含系统安全区的实际顶栏高度注入 body 的 top padding。
                              final bodyPadding = MediaQuery.paddingOf(context);
                              final appBarExtent = bodyPadding.top;
                              final minComposerHeight =
                                  scaler.scale(16) * 1.5 +
                                  96 +
                                  bodyPadding.bottom;
                              final composerWidget = _ReportSize(
                                onChanged: _onComposerHeightChanged,
                                child: ChatInputBar(
                                  editingTargetListenable: _editingTarget,
                                  onCancelEditing: _cancelEditUserMessage,
                                  expandController: _composerExpandController,
                                ),
                              );
                              final composerVisible =
                                  project == null ||
                                  (!project.isLoading &&
                                      !project.hasError &&
                                      project.value != null);
                              final contentHorizontalInset = math.max(
                                0.0,
                                (constraints.maxWidth - _contentMaxWidth) / 2,
                              );
                              return MediaQuery.removePadding(
                                context: context,
                                removeTop: true,
                                // 留白在滚动内容内，而非视口外；消息能经过顶栏和输入栏的磨砂底。
                                child: Stack(
                                  children: [
                                    Positioned.fill(
                                      child: AnimatedSwitcher(
                                        duration: AppMotion.reduce(context)
                                            ? Duration.zero
                                            : AppMotion.contentRise,
                                        reverseDuration:
                                            AppMotion.reduce(context)
                                            ? Duration.zero
                                            : AppMotion.emptyExit,
                                        switchInCurve: Curves.linear,
                                        switchOutCurve: Curves.linear,
                                        transitionBuilder:
                                            _conversationTransition,
                                        layoutBuilder: (current, previous) =>
                                            Stack(
                                              fit: StackFit.expand,
                                              children: [
                                                for (final child in previous)
                                                  IgnorePointer(child: child),
                                                ?current,
                                              ],
                                            ),
                                        child:
                                            project != null &&
                                                (project.isLoading ||
                                                    project.hasError ||
                                                    project.value == null)
                                            ? _DynamicEdgePadding(
                                                baseTop: appBarExtent,
                                                extraTop: _runBannerExtent,
                                                bottom: _composerExtent,
                                                child: project.isLoading
                                                    ? const Center(
                                                        child:
                                                            AppLoadingIndicator(),
                                                      )
                                                    : AppEmptyState(
                                                        icon:
                                                            QiaoyueIcons.folder,
                                                        title: '无法读取项目',
                                                        message:
                                                            project.error
                                                                is Failure
                                                            ? (project.error
                                                                      as Failure)
                                                                  .userMessage
                                                            : '项目已不存在或暂时无法读取',
                                                        action: TextButton(
                                                          onPressed: () =>
                                                              ref.invalidate(
                                                                projectProvider(
                                                                  projectId!,
                                                                ),
                                                              ),
                                                          child: const Text(
                                                            '重试',
                                                          ),
                                                        ),
                                                      ),
                                              )
                                            : conversationId == null
                                            ? _DynamicEmptyState(
                                                projectName:
                                                    project?.value?.name,
                                                baseTop: appBarExtent,
                                                extraTop: _runBannerExtent,
                                                bottom: _composerExtent,
                                              )
                                            : _ConversationMessages(
                                                // 稳定槽位键：空态 ↔ 会话仍保留巧月淡入/退场，
                                                // 会话 A ↔ B 直接原地替换内部 ChatTranscript，
                                                // 避免 AnimatedSwitcher 同时挂载两套整页消息树并叠画 Opacity 离屏层。
                                                key: const ValueKey(
                                                  'conversation-messages',
                                                ),
                                                conversationId: conversationId,
                                                projectName:
                                                    project?.value?.name,
                                                baseTopPadding: appBarExtent,
                                                runBannerExtent:
                                                    _runBannerExtent,
                                                composerExtent: _composerExtent,
                                                editingTargetListenable:
                                                    _editingTarget,
                                                onEditUserMessage:
                                                    _beginEditUserMessage,
                                                onCancelEditing:
                                                    _cancelEditUserMessage,
                                              ),
                                      ),
                                    ),
                                    Positioned(
                                      left: 0,
                                      right: 0,
                                      top: appBarExtent,
                                      child: RepaintBoundary(
                                        child: Material(
                                          color: qy.bg,
                                          child: _ReportSize(
                                            onChanged:
                                                _onRunBannerHeightChanged,
                                            child: const ChatRunBanner(),
                                          ),
                                        ),
                                      ),
                                    ),
                                    PositionedDirectional(
                                      start:
                                          contentHorizontalInset + AppSpacing.l,
                                      bottom: 0,
                                      child: ValueListenableBuilder<double>(
                                        valueListenable: _composerExtent,
                                        child: ValueListenableBuilder<bool>(
                                          valueListenable:
                                              _composerExpandController
                                                  .canExpandListenable,
                                          builder: (_, canExpand, _) =>
                                              ChatExpandComposerButton(
                                                visible:
                                                    composerVisible &&
                                                    canExpand,
                                                onPressed:
                                                    _composerExpandController
                                                        .requestExpand,
                                              ),
                                        ),
                                        builder: (_, bottom, child) => Padding(
                                          padding: EdgeInsets.only(
                                            bottom: AppSpacing.m + bottom,
                                          ),
                                          child: child,
                                        ),
                                      ),
                                    ),
                                    Positioned(
                                      left: 0,
                                      right: 0,
                                      bottom: 0,
                                      child: Visibility(
                                        visible: composerVisible,
                                        maintainState: true,
                                        child: Center(
                                          child: ValueListenableBuilder<double>(
                                            valueListenable: _runBannerExtent,
                                            child: composerWidget,
                                            builder: (_, bannerExtent, child) {
                                              final availableHeight = math.max(
                                                0.0,
                                                constraints.maxHeight -
                                                    (appBarExtent +
                                                        bannerExtent),
                                              );
                                              final composerHeight = math.min(
                                                availableHeight,
                                                math.max(
                                                  minComposerHeight,
                                                  availableHeight * 0.85,
                                                ),
                                              );
                                              return ConstrainedBox(
                                                constraints: BoxConstraints(
                                                  maxWidth: _contentMaxWidth,
                                                  maxHeight: composerHeight,
                                                ),
                                                child: child,
                                              );
                                            },
                                          ),
                                        ),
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
                  ),
                ),
                WorkbenchDrawerOverlay(
                  controller: _workbenchDrawer,
                  pushBackController: _drawerPushBack,
                  child: _ChatContentGestureSettings(
                    settings: contentGestureSettings,
                    child: WorkbenchPanel(
                      ownerId: workbenchOwnerId,
                      conversationTitle: conversationTitle,
                      workspaceId: workspaceId,
                      workingDirectory: customWorkingDir,
                      drawerOpenListenable: _workbenchDrawer.isOpenListenable,
                      settledListenable: _workbenchDrawer.isSettledListenable,
                      onNestedBackChanged:
                          _workbenchDrawer.setNestedBackBlocked,
                      onCollapse: _workbenchDrawer.close,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      builder: (context, child) {
        final drawerOpen = _drawerOpen.value;
        final workbenchOpen = _workbenchOpen.value;
        final hasSelection = _hasSelection.value;
        return PopScope<void>(
          canPop: !drawerOpen && !workbenchOpen && !hasSelection,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop || (!drawerOpen && !workbenchOpen && !hasSelection)) {
              return;
            }
            if (ModalRoute.of(context)?.willHandlePopInternally ?? false) {
              Navigator.of(context).pop();
            } else if (workbenchOpen) {
              _workbenchDrawer.close();
            } else if (drawerOpen) {
              _scaffoldKey.currentState?.closeDrawer();
            } else {
              _selectionController.clearSelection();
            }
          },
          child: child!,
        );
      },
    );
    // 只提高侧栏打开手势的门槛；正文、输入和侧栏内容恢复系统阈值，
    // 让纵向滚动先获得手势，侧栏一旦开始拖动仍由框架连续跟手。
    return ToolConfirmationInlineScope(
      child: _DrawerGestureMediaQuery(
        drawerOpenListenable: _anyDrawerOpen,
        contentGestureSettings: contentGestureSettings,
        drawerOpenTouchSlop: _drawerOpenTouchSlop,
        child: ChatHorizontalDragPriority(
          guardDrawerOpening: true,
          guardDrawerOpeningListenable: _guardDrawerOpening,
          child: _ChatSnackBarTheme(
            baseTheme: theme.snackBarTheme,
            contentMaxWidth: _contentMaxWidth,
            composerExtent: _composerExtent,
            child: ChatSelectionScope(
              controller: _selectionController,
              child: page,
            ),
          ),
        ),
      ),
    );
  }
}

/// 隔离侧栏手势阈值覆盖，避免外层 MediaQuery 变化反向重建整个 ChatPage。
class _DrawerGestureMediaQuery extends StatelessWidget {
  const _DrawerGestureMediaQuery({
    required this.drawerOpenListenable,
    required this.contentGestureSettings,
    required this.drawerOpenTouchSlop,
    required this.child,
  });

  final ValueListenable<bool> drawerOpenListenable;
  final DeviceGestureSettings contentGestureSettings;
  final double drawerOpenTouchSlop;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final closedSettings = DeviceGestureSettings(
      touchSlop: math.max(
        drawerOpenTouchSlop,
        (contentGestureSettings.touchSlop ?? kTouchSlop) * 2,
      ),
    );
    return ValueListenableBuilder<bool>(
      valueListenable: drawerOpenListenable,
      child: child,
      builder: (_, drawerOpen, child) => MediaQuery(
        data: media.copyWith(
          gestureSettings: drawerOpen ? contentGestureSettings : closedSettings,
        ),
        child: child!,
      ),
    );
  }
}

/// 隔离 SnackBarTheme 的键盘/输入栏高度订阅，变更不触发页面与消息列表重建。
class _ChatSnackBarTheme extends StatelessWidget {
  const _ChatSnackBarTheme({
    required this.baseTheme,
    required this.contentMaxWidth,
    required this.composerExtent,
    required this.child,
  });

  final SnackBarThemeData baseTheme;
  final double contentMaxWidth;
  final ValueListenable<double> composerExtent;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final viewInsetsBottom = MediaQuery.viewInsetsOf(context).bottom;
    final viewPaddingBottom = MediaQuery.viewPaddingOf(context).bottom;
    final horizontalInset =
        AppSpacing.l + math.max(0.0, (width - contentMaxWidth) / 2);
    final safeBottom = viewInsetsBottom > 0 ? 0.0 : viewPaddingBottom;
    return ValueListenableBuilder<double>(
      valueListenable: composerExtent,
      child: child,
      builder: (_, extent, child) => SnackBarTheme(
        data: baseTheme.copyWith(
          insetPadding: EdgeInsets.fromLTRB(
            horizontalInset,
            AppSpacing.s,
            horizontalInset,
            // Scaffold 已避让键盘和底部安全区，只补输入栏的实测高度。
            math.max(AppSpacing.s, extent - safeBottom),
          ),
        ),
        child: child!,
      ),
    );
  }
}

/// 只还原手势参数，保留 Scaffold 为顶栏、正文和侧栏调整后的安全区。
class _ChatContentGestureSettings extends StatelessWidget {
  const _ChatContentGestureSettings({
    required this.settings,
    required this.child,
  });

  final DeviceGestureSettings settings;
  final Widget child;

  @override
  Widget build(BuildContext context) => MediaQuery(
    data: MediaQuery.of(context).copyWith(gestureSettings: settings),
    child: child,
  );
}

class _DynamicEdgePadding extends StatelessWidget {
  const _DynamicEdgePadding({
    required this.baseTop,
    required this.extraTop,
    required this.bottom,
    required this.child,
  });

  final double baseTop;
  final ValueListenable<double> extraTop;
  final ValueListenable<double> bottom;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([extraTop, bottom]),
      child: child,
      builder: (_, child) => Padding(
        padding: EdgeInsets.only(
          top: baseTop + extraTop.value,
          bottom: bottom.value,
        ),
        child: child,
      ),
    );
  }
}

class _DynamicEmptyState extends StatelessWidget {
  const _DynamicEmptyState({
    required this.baseTop,
    required this.extraTop,
    required this.bottom,
    this.projectName,
  });

  final String? projectName;
  final double baseTop;
  final ValueListenable<double> extraTop;
  final ValueListenable<double> bottom;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([extraTop, bottom]),
      builder: (_, _) => ChatEmptyState(
        projectName: projectName,
        topPadding: baseTop + extraTop.value,
        bottomPadding: bottom.value,
      ),
    );
  }
}

class _ConversationMessages extends ConsumerStatefulWidget {
  const _ConversationMessages({
    required this.conversationId,
    required this.baseTopPadding,
    required this.runBannerExtent,
    required this.composerExtent,
    required this.editingTargetListenable,
    required this.onEditUserMessage,
    required this.onCancelEditing,
    this.projectName,
    super.key,
  });

  final String conversationId;
  final double baseTopPadding;
  final ValueListenable<double> runBannerExtent;
  final ValueListenable<double> composerExtent;
  final ValueListenable<ChatEditingTarget?> editingTargetListenable;
  final void Function(ChatMessage message, List<Attachment> attachments)
  onEditUserMessage;
  final VoidCallback onCancelEditing;
  final String? projectName;

  @override
  ConsumerState<_ConversationMessages> createState() =>
      _ConversationMessagesState();
}

class _ConversationMessagesState extends ConsumerState<_ConversationMessages> {
  final _projection = ChatProjectionCache();
  ConversationThread? _branchSourceThread;
  List<ChatMessage>? _branchSourceMessages;
  bool _branchSourceGenerating = false;
  ConversationBranchProjection _branchProjection =
      ConversationBranchProjection.empty;
  bool _forking = false;
  late final BranchToolCallsTracker _toolCallsTracker;
  List<ChatMessage>? _uiTopologyMessages;
  Map<String, GeneratedUiStateRecord>? _uiTopologyStateRecords;
  Map<String, ToolCallRecord>? _uiTopologyToolCalls;
  bool _uiTopologyToolDataLoading = false;
  UiBranchTopology _uiTopology = UiBranchTopology.empty;

  @override
  void initState() {
    super.initState();
    _toolCallsTracker = BranchToolCallsTracker(
      watchByIds: (ids) async {
        final repo = await ref.read(toolCallRepositoryProvider.future);
        return repo.watchByIds(ids);
      },
      onChanged: () {
        if (mounted) setState(() {});
      },
    );
    _settleStaleUiActions(widget.conversationId);
  }

  @override
  void didUpdateWidget(covariant _ConversationMessages oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.conversationId != widget.conversationId) {
      _branchSourceThread = null;
      _branchSourceMessages = null;
      _branchSourceGenerating = false;
      _branchProjection = ConversationBranchProjection.empty;
      _forking = false;
      _toolCallsTracker.reset();
      _uiTopologyMessages = null;
      _uiTopologyStateRecords = null;
      _uiTopologyToolCalls = null;
      _uiTopologyToolDataLoading = false;
      _uiTopology = UiBranchTopology.empty;
      _settleStaleUiActions(widget.conversationId);
    }
  }

  @override
  void dispose() {
    _toolCallsTracker.dispose();
    super.dispose();
  }

  void _settleStaleUiActions(String conversationId) {
    unawaited(() async {
      try {
        final repo = await ref.read(generatedUiRepositoryProvider.future);
        await repo.settleInFlightActions(conversationId);
      } on Object {
        // 清理失败不影响会话渲染
      }
    }());
  }

  UiBranchTopology _resolveUiTopology({
    required List<ChatMessage> messages,
    required Map<String, GeneratedUiStateRecord> stateRecords,
    required Map<String, ToolCallRecord> branchToolCalls,
    required bool isToolDataLoading,
  }) {
    if (identical(_uiTopologyMessages, messages) &&
        identical(_uiTopologyStateRecords, stateRecords) &&
        identical(_uiTopologyToolCalls, branchToolCalls) &&
        _uiTopologyToolDataLoading == isToolDataLoading) {
      return _uiTopology;
    }
    _uiTopologyMessages = messages;
    _uiTopologyStateRecords = stateRecords;
    _uiTopologyToolCalls = branchToolCalls;
    _uiTopologyToolDataLoading = isToolDataLoading;
    _uiTopology = UiBranchTopology.build(
      branchMessages: messages,
      stateRecords: stateRecords,
      branchToolCalls: branchToolCalls,
      isToolDataLoading: isToolDataLoading,
    );
    return _uiTopology;
  }

  ConversationBranchProjection _resolveBranchProjection({
    required ConversationThread? thread,
    required List<ChatMessage> messages,
    required bool isGeneratingThisConversation,
  }) {
    if (thread == null || messages.isEmpty) {
      _branchSourceThread = thread;
      _branchSourceMessages = messages;
      _branchSourceGenerating = isGeneratingThisConversation;
      _branchProjection = ConversationBranchProjection.empty;
      return _branchProjection;
    }
    if (identical(_branchSourceThread, thread) &&
        identical(_branchSourceMessages, messages) &&
        _branchSourceGenerating == isGeneratingThisConversation) {
      return _branchProjection;
    }
    _branchSourceThread = thread;
    _branchSourceMessages = messages;
    _branchSourceGenerating = isGeneratingThisConversation;
    _branchProjection = computeBranchProjection(
      thread: thread,
      visibleMessages: messages,
      isGeneratingThisConversation: isGeneratingThisConversation,
    );
    return _branchProjection;
  }

  /// 重新生成指定消息（或当前分支最后一整轮）的回答；失败按统一文案提示，旧记录留在历史分支。
  Future<void> _handleRegenerate({String? targetMessageId}) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(chatControllerProvider.notifier)
          .regenerate(targetMessageId: targetMessageId);
    } on Failure catch (error) {
      if (!messenger.mounted) return;
      messenger.showSnackBar(
        buildAppSnackBar(content: Text(error.userMessage)),
      );
    }
  }

  /// 重试分支末尾的失败模型请求；首轮失败回到用户输入，工具循环中途失败保留已完成步骤。
  Future<void> _handleRetryFailure() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(chatControllerProvider.notifier).retryFailedTurn();
    } on Failure catch (error) {
      if (!messenger.mounted) return;
      messenger.showSnackBar(
        buildAppSnackBar(content: Text(error.userMessage)),
      );
    }
  }

  void _handleRetryNow() {
    ref.read(chatControllerProvider.notifier).retryNow(widget.conversationId);
  }

  void _handleEditUserMessage(
    ChatMessage message,
    List<Attachment> attachments,
  ) {
    widget.onEditUserMessage(message, attachments);
  }

  Future<void> _handleSwitchBranch(
    MessageBranchInfo info,
    String targetRootId,
  ) async {
    widget.onCancelEditing();
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(chatControllerProvider.notifier)
          .switchBranch(
            conversationId: widget.conversationId,
            currentBranchRootId: info.currentBranchRootId,
            targetBranchRootId: targetRootId,
          );
    } on Failure catch (error) {
      if (!messenger.mounted) return;
      messenger.showSnackBar(
        buildAppSnackBar(content: Text(error.userMessage)),
      );
    }
  }

  Future<void> _handleForkMessage(String tailMessageId) async {
    if (_forking) return;
    _forking = true;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(chatControllerProvider.notifier)
          .forkFromMessage(
            conversationId: widget.conversationId,
            targetMessageId: tailMessageId,
            open: false,
          );
      if (!messenger.mounted) return;
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: const Text('已分叉到新会话')));
    } on Failure catch (error) {
      if (!messenger.mounted) return;
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: Text(error.userMessage)));
    } finally {
      _forking = false;
    }
  }

  void _handleJumpTargetConsumed(int nonce) {
    ref.read(chatJumpTargetControllerProvider.notifier).consume(nonce);
  }

  Future<void> _handleUiEventSend(UiEventPart event) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(chatControllerProvider.notifier)
          .send('', uiEvents: [event]);
    } on Failure catch (error) {
      if (!messenger.mounted) return;
      messenger.showSnackBar(
        buildAppSnackBar(content: Text(error.userMessage)),
      );
    }
  }

  Future<void> _handleUiFollowupSend(String prompt) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final uiEvents = freezeUiPerceptionEventsForSend(
        ref,
        widget.conversationId,
      );
      await ref
          .read(chatControllerProvider.notifier)
          .send(prompt, uiEvents: uiEvents);
    } on Failure catch (error) {
      if (!messenger.mounted) return;
      messenger.showSnackBar(
        buildAppSnackBar(content: Text(error.userMessage)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final thread = ref.watch(conversationThreadProvider(widget.conversationId));
    final jumpTarget = ref.watch(
      chatJumpTargetControllerProvider.select(
        (target) =>
            target?.conversationId == widget.conversationId ? target : null,
      ),
    );
    final storage = ref.watch(
      attachmentStorageProvider.select((value) => value.value),
    );
    final baseAllowedRoots = <String>[
      if (storage != null) storage.root.path,
      if (storage?.sharedAttachmentsRoot case final shared?) shared.parent.path,
    ];
    final state = ref.watch(
      chatControllerProvider.select(
        (state) => (
          state.streamingParts,
          state.attachments,
          state.isGenerating,
          state.runningConversationId,
          state.savingPermissionMode,
          state.streamingMessageId,
          state.retry,
          state.pausedCompletionConversationIds.contains(widget.conversationId),
          state.runningRunId,
        ),
      ),
    );
    final threadValue = thread.value;
    final mediaContextAsync = ref.watch(
      conversationMediaContextProvider(
        workspaceId: threadValue?.conversation.workspaceId,
        rawWorkingDirectory: threadValue?.conversation.workingDirectory,
      ),
    );
    final mediaContext =
        mediaContextAsync.value ??
        resolveConversationMediaPaths(
          rawWorkingDirectory: threadValue?.conversation.workingDirectory,
          baseAllowedRoots: baseAllowedRoots,
        );
    final resolvedMessages = threadValue == null
        ? const <ChatMessage>[]
        : _projection.resolve(
            threadValue,
            ChatState(
              streamingParts: state.$1,
              attachments: state.$2,
              isGenerating: state.$3,
              runningConversationId: state.$4,
              savingPermissionMode: state.$5,
              streamingMessageId: state.$6,
              retry: state.$7,
            ),
          );
    final tailMessage = resolvedMessages.isEmpty ? null : resolvedMessages.last;
    final awaitingBackgroundTasks = ref.watch(
      commandTaskControllerProvider.select(
        (taskState) =>
            tailMessage != null &&
            hasAwaitingBackgroundTasks(
              message: tailMessage,
              tasks: taskState.tasks,
              completionsPaused: state.$8,
              hasCompletionError: taskState.completionErrors.containsKey(
                widget.conversationId,
              ),
            ),
      ),
    );
    return thread.when(
      data: (value) {
        final messages = resolvedMessages;
        if (messages.isEmpty) {
          return _DynamicEmptyState(
            projectName: widget.projectName,
            baseTop: widget.baseTopPadding,
            extraTop: widget.runBannerExtent,
            bottom: widget.composerExtent,
          );
        }
        final isRunningThisConv = state.$3 && state.$4 == widget.conversationId;
        final isBusyThisConv = state.$5 || isRunningThisConv;
        final branchProjection = _resolveBranchProjection(
          thread: value,
          messages: messages,
          isGeneratingThisConversation: isRunningThisConv,
        );
        final activeBranchId = value?.activeBranchId ?? '';
        final uiStateRecords =
            ref
                .watch(
                  conversationUiStatesProvider(
                    widget.conversationId,
                    branchScopeKey: activeBranchId,
                  ),
                )
                .value ??
            const <String, GeneratedUiStateRecord>{};
        final writingBlockStates =
            ref
                .watch(
                  conversationWritingBlockStatesProvider(
                    widget.conversationId,
                    branchId: activeBranchId,
                  ),
                )
                .value ??
            const <String, WritingBlockStateRecord>{};
        final writingSession = ref.read(
          writingBlockSessionControllerProvider.notifier,
        );
        _toolCallsTracker.sync(
          conversationId: widget.conversationId,
          branch: messages,
        );
        final branchToolCalls = _toolCallsTracker.records;
        final isToolDataLoading = _toolCallsTracker.isLoading;
        final uiTopology = _resolveUiTopology(
          messages: messages,
          stateRecords: uiStateRecords,
          branchToolCalls: branchToolCalls,
          isToolDataLoading: isToolDataLoading,
        );
        return WritingBlockChatScope(
          conversationId: widget.conversationId,
          branchId: activeBranchId,
          stateRecords: writingBlockStates,
          peekPendingDraft: ({required messageId, required blockId}) =>
              writingSession.peekPendingDraft(
                conversationId: widget.conversationId,
                branchId: activeBranchId,
                messageId: messageId,
                blockId: blockId,
              ),
          onDraftChanged:
              ({
                required messageId,
                required part,
                required draftText,
                required baseVersionId,
              }) => writingSession.scheduleLocalDraftSave(
                conversationId: widget.conversationId,
                branchId: activeBranchId,
                messageId: messageId,
                blockId: part.blockId,
                draftId: part.draftId,
                originalContent: part.content,
                localDraftText: draftText,
                baseVersionId: baseVersionId,
              ),
          onSwitchVersion:
              ({required messageId, required blockId, required versionId}) {
                unawaited(() async {
                  await writingSession.flushPendingDrafts(
                    conversationId: widget.conversationId,
                  );
                  final repo = await ref.read(
                    writingBlockRepositoryProvider.future,
                  );
                  await repo.switchActiveVersion(
                    conversationId: widget.conversationId,
                    branchId: activeBranchId,
                    messageId: messageId,
                    blockId: blockId,
                    versionId: versionId,
                  );
                }());
              },
          onResolveConflict:
              ({
                required messageId,
                required blockId,
                required adoptNewVersion,
              }) {
                unawaited(() async {
                  await writingSession.flushPendingDrafts(
                    conversationId: widget.conversationId,
                  );
                  final repo = await ref.read(
                    writingBlockRepositoryProvider.future,
                  );
                  await repo.resolveConflict(
                    conversationId: widget.conversationId,
                    branchId: activeBranchId,
                    messageId: messageId,
                    blockId: blockId,
                    adoptNewVersion: adoptNewVersion,
                  );
                }());
              },
          onPolish: (target) {
            writingSession.bindTarget(
              target,
              requestFocus: true,
              viaPolishButton: true,
            );
          },
          onRegenerateMessage: state.$5 || state.$3
              ? null
              : (messageId) =>
                    unawaited(_handleRegenerate(targetMessageId: messageId)),
          child: GenerativeUiChatScope(
            conversationId: widget.conversationId,
            branchScopeKey: activeBranchId,
            topology: uiTopology,
            stateRecords: uiStateRecords,
            branchToolCalls: branchToolCalls,
            isToolDataLoading: isToolDataLoading,
            attachments: state.$2,
            onRegenerateMessage: state.$5 || state.$3
                ? null
                : (messageId) =>
                      unawaited(_handleRegenerate(targetMessageId: messageId)),
            onPersistState: (record) async {
              final repo = await ref.read(generatedUiRepositoryProvider.future);
              await repo.upsert(record);
            },
            onLiveStateChanged: (record) {
              ref
                  .read(
                    uiPerceptionControllerProvider(widget.conversationId)
                        .notifier,
                  )
                  .recordLiveState(record);
            },
            onSubmitEvent: (event) => _handleUiEventSend(event),
            onFollowup: (prompt) => _handleUiFollowupSend(prompt),
            onReferenceUi: (uiId) {
              final notifier = ref.read(
                uiPerceptionControllerProvider(widget.conversationId).notifier,
              );
              notifier.setUiIncluded(uiId, true);
              ScaffoldMessenger.of(context)
                ..hideCurrentSnackBar()
                ..showSnackBar(
                  buildAppSnackBar(
                    content: const Text('已加入下次发送'),
                    action: SnackBarAction(
                      label: '撤销',
                      onPressed: () => notifier.setUiIncluded(uiId, false),
                    ),
                  ),
                );
            },
            onExecuteToolAction:
                (request, {required onProgress, required registerCancel}) =>
                    executeGenerativeUiToolAction(
                      context: context,
                      ref: ref,
                      request: request,
                      onProgress: onProgress,
                      registerCancel: registerCancel,
                    ),
            onSendToolFeedback: (event) => _handleUiEventSend(event),
            onJumpToBlock: (targetBlockId) {
              final entry = uiTopology.entryForBlock(targetBlockId);
              if (entry != null) {
                ref
                    .read(chatJumpTargetControllerProvider.notifier)
                    .request(
                      conversationId: widget.conversationId,
                      messageId: entry.messageId,
                    );
              }
            },
            child: ValueListenableBuilder<ChatEditingTarget?>(
              valueListenable: widget.editingTargetListenable,
              builder: (_, editingTarget, _) => ChatTranscript(
                key: ValueKey(widget.conversationId),
                conversationId: widget.conversationId,
                messages: messages,
                attachments: state.$2,
                workingDirectory: mediaContext.workingDirectory,
                allowedLocalRoots: mediaContext.allowedLocalRoots,
                guestPathMappings: mediaContext.guestPathMappings,
                isGenerating: isRunningThisConv,
                runningRunId: isRunningThisConv ? (state.$9 ?? '') : null,
                awaitingBackgroundTasks: awaitingBackgroundTasks,
                onRegenerate: state.$5 || state.$3 ? null : _handleRegenerate,
                onRetryFailure: state.$5 || state.$3
                    ? null
                    : _handleRetryFailure,
                onRetryNow: isRunningThisConv ? _handleRetryNow : null,
                editingMessageId:
                    editingTarget?.message.conversationId ==
                        widget.conversationId
                    ? editingTarget?.message.id
                    : null,
                onEditUserMessage: state.$5 || state.$3
                    ? null
                    : _handleEditUserMessage,
                branchProjection: branchProjection,
                onSwitchBranch: isBusyThisConv ? null : _handleSwitchBranch,
                onForkMessage: isBusyThisConv ? null : _handleForkMessage,
                jumpTarget: jumpTarget,
                onJumpTargetConsumed: _handleJumpTargetConsumed,
                topPadding: widget.baseTopPadding,
                extraTopPaddingListenable: widget.runBannerExtent,
                bottomPaddingListenable: widget.composerExtent,
              ),
            ),
          ),
        );
      },
      loading: () => ValueListenableBuilder<double>(
        valueListenable: widget.runBannerExtent,
        child: const Center(
          child: AppDelayedLoadingIndicator(
            loading: true,
            semanticsLabel: '正在读取会话',
          ),
        ),
        builder: (_, extraTop, child) => Padding(
          padding: EdgeInsets.only(top: widget.baseTopPadding + extraTop),
          child: child,
        ),
      ),
      error: (error, _) => ValueListenableBuilder<double>(
        valueListenable: widget.runBannerExtent,
        builder: (_, extraTop, _) => Padding(
          padding: EdgeInsets.only(top: widget.baseTopPadding + extraTop),
          child: AppEmptyState(
            icon: QiaoyueIcons.error,
            title: '暂时无法读取消息',
            message: error is Failure ? error.userMessage : '加载消息失败，请重试',
            action: FilledButton.tonal(
              onPressed: () => ref.invalidate(
                conversationThreadProvider(widget.conversationId),
              ),
              child: const Text('重试'),
            ),
          ),
        ),
      ),
    );
  }
}

/// 把运行提示和输入栏的实测高度回传，供滚动内容预留避让空间。
class _ReportSize extends SingleChildRenderObjectWidget {
  const _ReportSize({required this.onChanged, required super.child});

  final ValueChanged<double> onChanged;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderReportSize(onChanged);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderReportSize renderObject,
  ) {
    renderObject.onChanged = onChanged;
  }
}

class _RenderReportSize extends RenderProxyBox {
  _RenderReportSize(this._onChanged);

  ValueChanged<double> _onChanged;
  double? _reported;
  double? _pending;
  bool _postFrameScheduled = false;

  set onChanged(ValueChanged<double> value) {
    _onChanged = value;
  }

  void _scheduleFlush() {
    if (_postFrameScheduled) return;
    _postFrameScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _postFrameScheduled = false;
      if (!attached) return;
      final height = _pending;
      if (height == null || height == _reported) return;
      _reported = height;
      _onChanged(height);
    });
  }

  @override
  void performLayout() {
    super.performLayout();
    final height = size.height;
    _pending = height;
    if (_reported == height) return;
    // 布局阶段不能触发状态变更，推迟到帧末回调。
    _scheduleFlush();
  }
}

/// 聊天顶栏右侧工作台入口按钮（独立订阅状态，避免工作台进度触发整页重建）。
class _WorkbenchTopBarButton extends ConsumerWidget {
  const _WorkbenchTopBarButton({
    required this.ownerId,
    required this.onPressed,
  });

  final String ownerId;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final qy = context.qy;
    final status = ref.watch(
      workbenchControllerProvider.select((map) {
        final s = map[ownerId];
        return (
          acting: s?.agentActing ?? false,
          awaiting: s?.isAwaitingUser ?? false,
        );
      }),
    );
    final workbenchTabs = ref.watch(
      workbenchControllerProvider.select((map) => map[ownerId]?.tabs),
    );
    final externalAwaiting = ref.watch(
      executionControllerProvider.select((e) {
        final action = e.userAction;
        if (action == null) return false;
        return action.conversationId == null ||
            action.conversationId == ownerId;
      }),
    );
    final sideAskStreaming = ref.watch(
      sideAskControllerProvider.select(
        (m) =>
            workbenchTabs != null &&
            workbenchTabs.any(
              (t) =>
                  t.kind == WorkbenchTabKind.sideAsk &&
                  t.sideAskThreadId != null &&
                  m.containsKey(t.sideAskThreadId),
            ),
      ),
    );
    final virtualDisplayActing = ref.watch(
      virtualDisplayPreviewControllerProvider.select(
        (s) => s.active && s.agentControlled,
      ),
    );
    final awaiting = status.awaiting || externalAwaiting;
    final active = status.acting || sideAskStreaming || virtualDisplayActing;
    final showBadge = active || awaiting;
    final label = awaiting
        ? '工作台，等你操作'
        : (status.acting
              ? '工作台，相月操作中'
              : (virtualDisplayActing
                    ? '工作台，相月正在操作虚拟屏'
                    : (sideAskStreaming ? '工作台，侧问生成中' : '工作台')));

    return Semantics(
      button: true,
      label: label,
      child: Tooltip(
        message: label,
        child: InkWell(
          key: const ValueKey('chat-workbench-button'),
          borderRadius: BorderRadius.circular(10),
          onTap: onPressed,
          child: SizedBox(
            width: 44,
            height: 48,
            child: Stack(
              alignment: Alignment.center,
              children: [
                QiaoyueIcon(QiaoyueIcons.workbench, size: 20, color: qy.ink),
                if (showBadge)
                  Positioned(
                    right: 6,
                    top: 9,
                    child: Container(
                      key: const ValueKey('chat-workbench-badge'),
                      width: 12,
                      height: 12,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: qy.accent,
                        border: Border.all(color: qy.bg, width: 2),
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
