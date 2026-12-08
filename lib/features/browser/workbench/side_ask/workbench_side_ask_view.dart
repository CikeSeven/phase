import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/error/failure.dart';
import '../../../../core/theme/app_control_style.dart';
import '../../../../core/theme/qiaoyue_colors.dart';
import '../../../../core/widgets/app_dialog.dart';
import '../../../../core/widgets/app_icon_badge.dart';
import '../../../../data/models/side_ask.dart';
import '../../../../data/repositories/side_ask_repository.dart';
import '../../../chat/model_selection.dart';
import '../workbench_controller.dart';
import '../workbench_models.dart';
import '../workbench_placeholder_tabs.dart';
import 'side_ask_controller.dart';
import 'side_ask_history_list.dart';
import 'side_ask_message_list.dart';

/// 右侧工作台「侧问」标签页：
/// - 刚新建且尚未发送消息（`tab.sideAskThreadId == null`）时展示当前会话的侧问列表；
/// - 发起提问或点选历史项后进入独立流式追问，可随时返回列表、新建侧问或切换附带主对话上下文；
/// - 完全独立于主对话流与主线 `messages` 表。
class WorkbenchSideAskView extends ConsumerStatefulWidget {
  const WorkbenchSideAskView({
    required this.ownerId,
    required this.tab,
    required this.onCollapse,
    required this.onBindThread,
    this.conversationTitle,
    this.onNestedBackChanged,
    super.key,
  });

  final String ownerId;
  final WorkbenchTab tab;
  final String? conversationTitle;
  final VoidCallback onCollapse;

  /// 将当前侧问标签绑定到某个已持久化侧问线程（或传 null 回到新建/列表态）。
  final void Function(String? threadId, {String? title}) onBindThread;

  /// 进入具体侧问线程后上报局部返回层，使系统返回先回到侧问列表再收起工作台。
  final ValueChanged<bool>? onNestedBackChanged;

  @override
  ConsumerState<WorkbenchSideAskView> createState() =>
      _WorkbenchSideAskViewState();
}

class _WorkbenchSideAskViewState extends ConsumerState<WorkbenchSideAskView> {
  final TextEditingController _inputController = TextEditingController();
  final FocusNode _inputFocus = FocusNode();
  bool _includeMainContext = true;
  bool _submitting = false;
  String? _inlineError;
  LocalHistoryEntry? _backEntry;
  ModalRoute<dynamic>? _hostRoute;
  bool _removingBackEntry = false;

  @override
  void initState() {
    super.initState();
    _inputController.addListener(_onInputChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _hostRoute = ModalRoute.of(context);
    _syncBackHistory(widget.tab.sideAskThreadId != null);
  }

  @override
  void didUpdateWidget(covariant WorkbenchSideAskView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tab.sideAskThreadId != widget.tab.sideAskThreadId) {
      _inlineError = null;
      _syncBackHistory(widget.tab.sideAskThreadId != null);
      if (widget.tab.sideAskThreadId == null) {
        _includeMainContext = true;
      }
    }
  }

  @override
  void dispose() {
    _clearBackHistory(notifyChanged: true);
    _inputController.removeListener(_onInputChanged);
    _inputController.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  void _onInputChanged() {
    if (mounted) setState(() {});
  }

  void _syncBackHistory(bool inThread) {
    if (inThread) {
      if (_backEntry == null && _hostRoute != null) {
        final entry = LocalHistoryEntry(onRemove: _handleSystemBackToList);
        _backEntry = entry;
        _hostRoute!.addLocalHistoryEntry(entry);
        widget.onNestedBackChanged?.call(true);
      }
    } else {
      _clearBackHistory(notifyChanged: true);
    }
  }

  void _clearBackHistory({required bool notifyChanged}) {
    final entry = _backEntry;
    _backEntry = null;
    if (entry != null) {
      _removingBackEntry = true;
      try {
        entry.remove();
      } finally {
        _removingBackEntry = false;
      }
    }
    if (notifyChanged) {
      widget.onNestedBackChanged?.call(false);
    }
  }

  void _handleSystemBackToList() {
    if (_removingBackEntry) return;
    _backEntry = null;
    widget.onNestedBackChanged?.call(false);
    if (mounted && widget.tab.sideAskThreadId != null) {
      widget.onBindThread(null);
    }
  }

  void _returnToHistoryList() {
    _clearBackHistory(notifyChanged: true);
    widget.onBindThread(null);
  }

  void _selectThread(SideAskThread thread) {
    setState(() {
      _includeMainContext = thread.includeMainContext;
      _inlineError = null;
    });
    widget.onBindThread(thread.id, title: thread.title);
  }

  Future<void> _confirmDeleteThread(SideAskThread thread) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AppDialog(
        icon: LucideIcons.trash2,
        tone: AppTone.error,
        title: '删除这条侧问？',
        description: '将删除「${thread.title}」中的全部追问与回复，不会影响主对话内容。',
        content: const SizedBox.shrink(),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('sideask-confirm-delete'),
            style: AppControlStyle.dangerPrimary(dialogContext, compact: true),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await ref
          .read(sideAskControllerProvider.notifier)
          .deleteThread(thread.id);
      if (mounted && widget.tab.sideAskThreadId == thread.id) {
        _returnToHistoryList();
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _inlineError = error is Failure ? error.userMessage : '删除侧问失败，请重试';
      });
    }
  }

  Future<void> _toggleIncludeMainContext(SideAskThread? activeThread) async {
    final next = !_includeMainContext;
    setState(() => _includeMainContext = next);
    if (activeThread != null) {
      try {
        await ref
            .read(sideAskControllerProvider.notifier)
            .setIncludeMainContext(activeThread.id, next);
      } catch (error) {
        if (!mounted) return;
        setState(() {
          _includeMainContext = !next;
          _inlineError = error is Failure ? error.userMessage : '更新设置失败';
        });
      }
    }
  }

  Future<void> _submit() async {
    final text = _inputController.text.trim();
    if (text.isEmpty || _submitting) return;
    if (widget.ownerId == draftWorkbenchOwnerId) {
      setState(() => _inlineError = '请先在主对话发送首条消息以初始化会话');
      return;
    }

    setState(() {
      _submitting = true;
      _inlineError = null;
    });
    try {
      final selection = await ref.read(modelSelectionProvider.future);
      if (!mounted) return;
      if (selection == null) {
        setState(() => _inlineError = '请先在主界面顶栏配置并选择一个模型');
        return;
      }
      final thread = await ref
          .read(sideAskControllerProvider.notifier)
          .sendMessage(
            conversationId: widget.ownerId,
            text: text,
            selection: selection,
            threadId: widget.tab.sideAskThreadId,
            includeMainContext: _includeMainContext,
          );
      if (!mounted) return;
      _inputController.clear();
      if (widget.tab.sideAskThreadId != thread.id) {
        widget.onBindThread(thread.id, title: thread.title);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _inlineError = error is Failure ? error.userMessage : '发起侧问失败，请重试';
      });
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  Future<void> _retryActiveThread(String threadId) async {
    if (_submitting) return;
    setState(() {
      _submitting = true;
      _inlineError = null;
    });
    try {
      final selection = await ref.read(modelSelectionProvider.future);
      if (!mounted) return;
      if (selection == null) {
        setState(() => _inlineError = '请先在主界面顶栏配置并选择一个模型');
        return;
      }
      await ref
          .read(sideAskControllerProvider.notifier)
          .retryLast(threadId: threadId, selection: selection);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _inlineError = error is Failure ? error.userMessage : '重试失败，请稍后再试';
      });
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _stopActiveThread(String threadId) async {
    await ref.read(sideAskControllerProvider.notifier).stop(threadId);
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final threadId = widget.tab.sideAskThreadId;
    final cleanConvTitle = widget.conversationTitle?.trim() ?? '';
    final subtitle = cleanConvTitle.isEmpty
        ? '基于当前对话'
        : '基于当前对话 · $cleanConvTitle';

    final threadsAsync = widget.ownerId == draftWorkbenchOwnerId
        ? const AsyncData<List<SideAskThread>>([])
        : ref.watch(sideAskThreadsProvider(widget.ownerId));
    final activeThread = threadId == null
        ? null
        : threadsAsync.value?.where((t) => t.id == threadId).firstOrNull;
    final isStreaming =
        threadId != null &&
        ref.watch(
          sideAskControllerProvider.select((map) => map.containsKey(threadId)),
        );
    final effectiveIncludeContext =
        activeThread?.includeMainContext ?? _includeMainContext;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildTopBar(
          qy: qy,
          threadId: threadId,
          activeThread: activeThread,
          subtitle: subtitle,
        ),
        Expanded(
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: qy.line)),
            ),
            child: threadId == null
                ? SideAskHistoryList(
                    conversationId: widget.ownerId,
                    onSelectThread: _selectThread,
                    onDeleteThread: (t) => unawaited(_confirmDeleteThread(t)),
                  )
                : SideAskMessageList(
                    threadId: threadId,
                    onRetry: () => unawaited(_retryActiveThread(threadId)),
                  ),
          ),
        ),
        _buildComposer(
          qy: qy,
          threadId: threadId,
          activeThread: activeThread,
          includeMainContext: effectiveIncludeContext,
          isStreaming: isStreaming,
        ),
      ],
    );
  }

  Widget _buildTopBar({
    required QiaoyueColors qy,
    required String? threadId,
    required SideAskThread? activeThread,
    required String subtitle,
  }) {
    final headerTitle = threadId == null
        ? '侧问'
        : (activeThread?.title ?? widget.tab.displayTitle);

    return SizedBox(
      height: 56,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Row(
          children: [
            WorkbenchCollapseIconButton(onPressed: widget.onCollapse),
            if (threadId != null)
              IconButton(
                key: const ValueKey('workbench-sideask-back-list'),
                tooltip: '侧问列表',
                onPressed: _returnToHistoryList,
                icon: Icon(LucideIcons.arrowLeft, size: 19, color: qy.ink),
              ),
            const SizedBox(width: 4),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    headerTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: QiaoyueTypography.serif(
                      fontSize: 18,
                      height: 24,
                      fontWeight: FontWeight.w600,
                      color: qy.ink,
                    ),
                  ),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      height: 16 / 12,
                      color: qy.ink2,
                    ),
                  ),
                ],
              ),
            ),
            if (threadId != null)
              IconButton(
                key: const ValueKey('workbench-sideask-new'),
                tooltip: '新建侧问',
                onPressed: _returnToHistoryList,
                icon: Icon(LucideIcons.squarePen, size: 19, color: qy.ink),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildComposer({
    required QiaoyueColors qy,
    required String? threadId,
    required SideAskThread? activeThread,
    required bool includeMainContext,
    required bool isStreaming,
  }) {
    final hasText = _inputController.text.trim().isNotEmpty;
    final canSubmit = !isStreaming && !_submitting && hasText;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_inlineError != null)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: qy.errBg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: qy.errBorder),
              ),
              child: Row(
                children: [
                  Icon(LucideIcons.circleAlert, size: 15, color: qy.err),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _inlineError!,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 18 / 12.5,
                        color: qy.err,
                      ),
                    ),
                  ),
                  InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => setState(() => _inlineError = null),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(LucideIcons.x, size: 14, color: qy.err),
                    ),
                  ),
                ],
              ),
            ),
          Container(
            key: const ValueKey('workbench-sideask-composer'),
            padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
            decoration: BoxDecoration(
              color: qy.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: qy.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  key: const ValueKey('workbench-sideask-input'),
                  controller: _inputController,
                  focusNode: _inputFocus,
                  minLines: 1,
                  maxLines: 4,
                  textInputAction: TextInputAction.newline,
                  style: TextStyle(
                    fontSize: 15,
                    height: 22 / 15,
                    color: qy.ink,
                  ),
                  decoration: InputDecoration(
                    isDense: true,
                    filled: false,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    contentPadding: const EdgeInsets.symmetric(vertical: 4),
                    hintText: threadId == null ? '输入新侧问，或点上方列表继续…' : '继续追问…',
                    hintStyle: TextStyle(
                      fontSize: 15,
                      height: 22 / 15,
                      color: qy.ink2,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Semantics(
                      button: true,
                      toggled: includeMainContext,
                      label: includeMainContext
                          ? '附带主对话上下文，已开启'
                          : '独立提问，未附带主对话',
                      child: InkWell(
                        key: const ValueKey('workbench-sideask-context-toggle'),
                        borderRadius: BorderRadius.circular(8),
                        onTap: () =>
                            unawaited(_toggleIncludeMainContext(activeThread)),
                        child: Container(
                          height: 32,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          decoration: BoxDecoration(
                            color: includeMainContext
                                ? qy.track
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: includeMainContext ? qy.outline : qy.line,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                includeMainContext
                                    ? LucideIcons.link2
                                    : LucideIcons.unlink,
                                size: 14,
                                color: includeMainContext ? qy.ink : qy.ink2,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                includeMainContext ? '附带主对话' : '独立提问',
                                style: TextStyle(
                                  fontSize: 12,
                                  height: 16 / 12,
                                  fontWeight: includeMainContext
                                      ? FontWeight.w500
                                      : FontWeight.w400,
                                  color: includeMainContext ? qy.ink : qy.ink2,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const Spacer(),
                    Semantics(
                      button: true,
                      enabled: isStreaming || canSubmit,
                      label: isStreaming ? '停止生成' : '发送侧问',
                      child: Tooltip(
                        message: isStreaming ? '停止生成' : '发送',
                        child: InkWell(
                          key: const ValueKey('workbench-sideask-send'),
                          borderRadius: BorderRadius.circular(12),
                          onTap: isStreaming && threadId != null
                              ? () => unawaited(_stopActiveThread(threadId))
                              : (canSubmit ? () => unawaited(_submit()) : null),
                          child: Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: (isStreaming || canSubmit)
                                  ? qy.inkBtn
                                  : qy.disBg,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            alignment: Alignment.center,
                            child: Icon(
                              isStreaming
                                  ? LucideIcons.square
                                  : LucideIcons.arrowUp,
                              size: isStreaming ? 16 : 19,
                              color: (isStreaming || canSubmit)
                                  ? qy.onInkBtn
                                  : qy.disFg,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
