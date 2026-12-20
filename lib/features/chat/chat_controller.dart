import 'dart:async';

import 'package:flutter/material.dart' show ThemeMode;
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../core/error/failure.dart';
import '../../core/utils/id.dart';
import '../../core/utils/logger.dart';
import '../../data/datasources/local/model_catalog_cache.dart';
import '../../data/datasources/local/secure_key_storage.dart';
import '../../data/datasources/local/settings_storage.dart';
import '../../data/models/agent_run.dart';
import '../../data/models/assistant.dart';
import '../../data/models/attachment.dart';
import '../../data/models/behavior_template_config.dart';
import '../../data/models/chat_message.dart';
import '../../data/models/memory_entry.dart';
import '../../data/models/message_part.dart';
import '../../data/models/model_catalog.dart';
import '../../data/models/model_selection.dart' as model;
import '../../data/models/permission_mode.dart';
import '../../data/models/personalization.dart';
import '../../data/models/conversation.dart';
import '../../data/models/conversation_branch.dart';
import '../../data/models/conversation_mode.dart';
import '../../data/models/writing_block.dart';
import '../../data/models/command_task.dart';
import '../../data/models/reasoning_effort.dart';
import '../../data/models/storage_mount.dart';
import '../../data/repositories/provider_profile_repository.dart';
import '../../data/repositories/agent_run_repository.dart';
import '../../data/repositories/assistant_repository.dart';
import '../../data/repositories/composer_draft_repository.dart';
import '../../data/repositories/conversation_repository.dart';
import '../../data/repositories/model_request_repository.dart';
import '../../data/repositories/queued_message_repository.dart';
import '../../providers/provider_factory.dart';
import '../browser/browser_driver.dart';
import '../browser/workbench/side_ask/side_ask_controller.dart';
import '../browser/workbench/workbench_controller.dart';
import '../execution/execution_controller.dart';
import '../memory/dreaming/dreaming_scheduler.dart';
import '../settings/default_conversation_mode_controller.dart';
import '../settings/default_permission_mode_controller.dart';
import '../tools/run_recovery_controller.dart';
import '../tools/tool.dart';
import '../tasks/command_task_controller.dart';
import '../writing_block/writing_block_session.dart';
import 'active_conversation.dart';
import 'chat_jump_target.dart';
import 'chat_message_queue.dart';
import 'chat_operation.dart';
import 'chat_providers.dart';
import 'chat_retry_message.dart';
import 'chat_state.dart';
import 'composer_draft_controller.dart';
import 'context/awareness/context_orchestrator.dart';
import 'context/context_configuration.dart';
import 'context/request_debug_store.dart';
import 'conversation_providers.dart';
import 'conversation_status.dart';
import 'in_flight_interjection.dart';
import 'message_branch_tree.dart';
import 'model_selection.dart';
import 'runtime/chat_run_driver.dart';
import 'runtime/chat_run_factory.dart';
import 'runtime/chat_run_update.dart';

export 'active_conversation.dart';
export 'chat_jump_target.dart';
export 'chat_message_queue.dart';
export 'chat_state.dart';
export 'chat_projection.dart';
export 'chat_providers.dart';
export 'conversation_providers.dart';
export 'conversation_status.dart';
export 'message_branch_tree.dart';

part 'chat_controller.g.dart';

/// 页面操作入口和展示投影；循环、流缓冲及资源生命周期由本次驱动持有。
@Riverpod(
  keepAlive: true,
  dependencies: [
    ModelSelection,
    currentAssistant,
    ActiveConversation,
    DefaultConversationModeController,
    DefaultPermissionModeController,
    settingsStorage,
    secureKeyStorage,
    aiProviderFactory,
    modelCatalog,
    chatRunFactory,
    chatToolRuntimeFactory,
    chatContextCoordinator,
    modelTurnRunnerFactory,
    conversationTitleGenerator,
    dreamingScheduler,
  ],
)
class ChatController extends _$ChatController {
  final Set<ChatOperation> _operations = {};
  final Map<String, ChatOperation> _conversationOperations = {};
  final Map<ChatOperation, ChatRunDriver> _drivers = {};
  final Set<String> _titleGenerationConversations = {};
  final Set<RunCancellation> _titleCancellations = {};
  final Set<String> _deletingConversations = {};
  int _viewRevision = 0;
  bool _taskContinuationsInitialized = false;
  bool _persistedQueuesInitialized = false;
  final _completionTimers = <String, Timer>{};
  final _queueDrainTimers = <String, Timer>{};
  final _queuePersistChains = <String, Future<void>>{};
  final _inFlightQueuedIds = <String, Set<String>>{};
  final _messageQueues = ChatMessageQueueStore();
  final _blockedCompletions = <String>{};
  final _pausedCompletions = <String>{};
  final _preferredBranchLeaves = <String, String>{};
  final _tailAnswerToolCallIds = <String, Set<String>>{};
  final _tailRefreshInFlight = <String>{};
  bool _busyFor(String? conversationId) =>
      conversationId != null &&
      _conversationOperations.containsKey(conversationId);

  @override
  ChatState build() {
    ref.listen(commandTaskControllerProvider, _onCommandTasksChanged);
    ref.onDispose(() {
      for (final timer in _completionTimers.values) {
        timer.cancel();
      }
      for (final timer in _queueDrainTimers.values) {
        timer.cancel();
      }
      for (final cancellation in _titleCancellations) {
        cancellation.cancel();
      }
      for (final operation in _operations) {
        operation.cancel();
      }
      for (final driver in _drivers.values) {
        driver.stop();
      }
    });
    return const ChatState();
  }

  /// 切换会话级 Chat / Agent 对话模式；返回当前是否处于运行中（运行中不热改当前快照，从下次回复生效）。
  Future<bool> setConversationMode(ConversationMode mode) async {
    final active = ref.read(activeConversationProvider);
    final conversationId = active.conversationId;
    if (conversationId == null) {
      if ((state.activeConversationId == null && state.isGenerating) ||
          _operations.any((operation) => operation.conversationId == null)) {
        throw const OperationFailure('正在创建会话，请稍后再切换对话模式');
      }
      ref.read(activeConversationProvider.notifier).draftConversationMode(mode);
      return false;
    }
    if (_deletingConversations.contains(conversationId)) {
      throw const OperationFailure('会话正在删除，请稍候');
    }
    final runningNow = _busyFor(conversationId);
    final repository = await ref.read(conversationRepositoryProvider.future);
    await repository.setConversationMode(conversationId, mode);
    if (ref.mounted) {
      ref.invalidate(conversationThreadProvider(conversationId));
    }
    return runningNow;
  }

  Future<void> setPermissionMode(PermissionMode mode) async {
    final active = ref.read(activeConversationProvider);
    final conversationId = active.conversationId;
    if (conversationId == null) {
      if ((state.activeConversationId == null && state.isGenerating) ||
          _operations.any((operation) => operation.conversationId == null)) {
        throw const OperationFailure('正在创建会话，请稍后再切换权限模式');
      }
      ref.read(activeConversationProvider.notifier).draftPermissionMode(mode);
      return;
    }
    if (_deletingConversations.contains(conversationId)) {
      throw const OperationFailure('会话正在删除，请稍候');
    }
    if (state.forConversation(conversationId).savingPermissionMode) {
      throw const OperationFailure('权限模式正在保存，请稍候');
    }
    state = state.updateConversation(
      conversationId,
      (session) => session.copyWith(savingPermissionMode: true),
    );
    try {
      final repository = await ref.read(conversationRepositoryProvider.future);
      await repository.setPermissionMode(conversationId, mode);
      final operation = _conversationOperations[conversationId];
      final driver = operation == null ? null : _drivers[operation];
      if (driver != null) {
        await driver.setPermissionMode(mode);
      }
      // 只刷新被写入的会话；迟到完成不能回写另一个页面的草稿。
      if (ref.mounted) {
        ref.invalidate(conversationThreadProvider(conversationId));
      }
    } finally {
      if (ref.mounted) {
        state = state.updateConversation(
          conversationId,
          (session) => session.copyWith(savingPermissionMode: false),
        );
      }
    }
  }

  /// 设置当前会话的手动工作目录（cwd）；传 null 恢复默认会话/项目目录。
  Future<void> setWorkingDirectory(String? path) async {
    final active = ref.read(activeConversationProvider);
    final isBusy = active.conversationId == null
        ? (_operations.any((op) => op.conversationId == null) ||
              (state.activeConversationId == null && state.isGenerating))
        : _busyFor(active.conversationId);
    if (isBusy || state.savingPermissionMode) {
      throw const OperationFailure('请先结束当前操作再切换工作区');
    }
    final normalized = path == null || path.trim().isEmpty
        ? null
        : normalizeWorkingDirectoryPath(path);
    if (active.conversationId == null) {
      ref
          .read(activeConversationProvider.notifier)
          .draftWorkingDirectory(normalized);
      return;
    }
    final repository = await ref.read(conversationRepositoryProvider.future);
    await repository.setWorkingDirectory(active.conversationId!, normalized);
    if (ref.mounted) {
      ref
          .read(requestDebugStoreProvider.notifier)
          .onPermissionOrPrivacyRevoked(conversationId: active.conversationId!);
      ref.invalidate(conversationThreadProvider(active.conversationId!));
    }
  }

  void _checkPermissionSave() {
    if (state.savingPermissionMode) {
      throw const OperationFailure('会话设置正在保存，请稍后重试');
    }
  }

  void startNewConversation({String? projectId, bool isTemporary = false}) {
    final previousConversationId = ref
        .read(activeConversationProvider)
        .conversationId;
    _viewRevision++;
    ref
        .read(activeConversationProvider.notifier)
        .clear(projectId: projectId, isTemporary: isTemporary);
    state = state.selectConversation(null);
    if (previousConversationId != null && ref.mounted) {
      unawaited(
        ref
            .read(dreamingSchedulerProvider.future)
            .then(
              (scheduler) => scheduler.notifyConversationSwitched(
                fromConversationId: previousConversationId,
                toConversationId: null,
              ),
            )
            .catchError((Object _) {}),
      );
    }
  }

  /// 切换当前会话（含未落库草稿）的临时会话标记；开启后不读写个性化记忆与跨会话历史。
  Future<void> setTemporarySession({required bool isTemporary}) async {
    final active = ref.read(activeConversationProvider);
    if (active.conversationId == null) {
      ref.read(activeConversationProvider.notifier).draftTemporary(isTemporary);
      return;
    }
    final repository = await ref.read(conversationRepositoryProvider.future);
    await repository.setTemporary(
      active.conversationId!,
      isTemporary: isTemporary,
    );
    if (ref.mounted) {
      ref
          .read(requestDebugStoreProvider.notifier)
          .onPermissionOrPrivacyRevoked(conversationId: active.conversationId!);
      ref.invalidate(conversationThreadProvider(active.conversationId!));
    }
  }

  /// 更新当前会话（含未落库草稿）的临时个性化限制策略。
  Future<void> setSessionContextPolicy(SessionContextPolicy policy) async {
    final active = ref.read(activeConversationProvider);
    if (active.conversationId == null) {
      ref
          .read(activeConversationProvider.notifier)
          .draftSessionPolicy(policy.isDefault ? null : policy);
      return;
    }
    final repository = await ref.read(conversationRepositoryProvider.future);
    await repository.setSessionContextPolicy(active.conversationId!, policy);
    if (ref.mounted) {
      ref
          .read(requestDebugStoreProvider.notifier)
          .onPermissionOrPrivacyRevoked(conversationId: active.conversationId!);
      ref.invalidate(conversationThreadProvider(active.conversationId!));
    }
  }

  void clearCompleted(String conversationId) {
    state = state.clearCompleted(conversationId);
  }

  /// 切换到某个会话；消息由界面订阅仓储，附件索引进入时读取。
  Future<void> openConversation(
    String conversationId, {
    String? expectedProjectId,
    bool Function()? isCurrent,
  }) => _openConversation(
    conversationId,
    expectedProjectId: expectedProjectId,
    isCurrent: isCurrent,
  );

  /// 打开会话并定位到指定消息；若目标消息处于非活跃历史分支，自动先切至包含该消息的分支。
  Future<void> openConversationAndReveal(
    String conversationId, {
    String? messageId,
    String? query,
    String? expectedProjectId,
    bool Function()? isCurrent,
  }) async {
    if (messageId != null && !_busyFor(conversationId)) {
      final repository = await ref.read(conversationRepositoryProvider.future);
      final thread = await repository.getThread(conversationId);
      if (thread != null) {
        final onCurrentBranch = thread.branch.any((m) => m.id == messageId);
        final existsInTree =
            onCurrentBranch || thread.messages.any((m) => m.id == messageId);
        if (!onCurrentBranch && existsInTree) {
          final leafId = resolveLeafForMessage(
            allMessages: thread.messages,
            targetMessageId: messageId,
          );
          await repository.setCurrentMessage(
            conversationId,
            leafId,
            touchUpdatedAt: false,
          );
        }
      }
    }
    await _openConversation(
      conversationId,
      expectedProjectId: expectedProjectId,
      isCurrent: isCurrent,
    );
    if (messageId != null &&
        ref.mounted &&
        ref.read(activeConversationProvider).conversationId == conversationId) {
      ref
          .read(chatJumpTargetControllerProvider.notifier)
          .request(
            conversationId: conversationId,
            messageId: messageId,
            query: query,
          );
    }
  }

  Future<void> restoreConversation(ActiveConversationState previous) async {
    final id = previous.conversationId;
    if (id != null) {
      await _openConversation(id, restored: previous);
      return;
    }
    _viewRevision++;
    ref.read(activeConversationProvider.notifier).restore(previous);
    state = state.selectConversation(null);
    ref.invalidate(modelSelectionProvider);
  }

  Future<void> _openConversation(
    String conversationId, {
    String? expectedProjectId,
    ActiveConversationState? restored,
    bool Function()? isCurrent,
  }) async {
    state = state.clearCompleted(conversationId);
    final revision = ++_viewRevision;
    // 保持同一个历史订阅到切换完成，阅读区首帧可直接复用已解析的分支；
    // 并行拉取附件索引以缩短冷切换首帧延迟。
    final history = ref.listen(
      conversationThreadProvider(conversationId).future,
      (_, _) {},
    );
    final attachmentsFuture = _attachmentIndex(conversationId, const []);
    try {
      final thread = await history.read();
      if (!ref.mounted ||
          revision != _viewRevision ||
          isCurrent?.call() == false) {
        return;
      }
      if (thread == null) {
        if (restored != null) {
          startNewConversation(projectId: restored.projectId);
          return;
        }
        throw const OperationFailure('会话已不存在');
      }
      if (expectedProjectId != null &&
          thread.conversation.projectId != expectedProjectId) {
        throw const OperationFailure('此会话不属于当前项目');
      }
      final attachments = await attachmentsFuture;
      if (!ref.mounted ||
          revision != _viewRevision ||
          isCurrent?.call() == false) {
        return;
      }
      final previousConversationId = ref
          .read(activeConversationProvider)
          .conversationId;
      final active = ref.read(activeConversationProvider.notifier);
      if (restored != null) {
        active.restore(restored);
      } else {
        active.open(conversationId, projectId: thread.conversation.projectId);
      }
      if (previousConversationId != conversationId && ref.mounted) {
        unawaited(
          ref
              .read(dreamingSchedulerProvider.future)
              .then(
                (scheduler) => scheduler.notifyConversationSwitched(
                  fromConversationId: previousConversationId,
                  toConversationId: conversationId,
                ),
              )
              .catchError((Object _) {}),
        );
      }
      _setTailAnswerToolCallIds(
        conversationId,
        resolveAwaitingTailToolCallIds(thread.branch),
      );
      final awaitingIds = _computeAwaitingBackgroundTaskConversationIds();
      state = state
          .clearCompleted(conversationId)
          .selectConversation(conversationId)
          .copyWith(
            attachments: attachments,
            awaitingBackgroundTaskConversationIds: awaitingIds,
          );
      // ModelSelection 已通过 ref.watch(activeConversationProvider) 响应会话切换，
      // 无需额外 invalidate 触发二次加载态闪烁与整页重绘。
    } finally {
      history.close();
    }
  }

  /// 为当前会话切换助手；还没有会话时记为草稿，建会话时使用该助手。
  ///
  /// 草稿同时用于「会话内刚切换、尚未落库」的瞬间，保证下一次发送立即生效。
  Future<void> selectAssistant(String assistantId) async {
    final active = ref.read(activeConversationProvider);
    ref.read(activeConversationProvider.notifier).draftAssistant(assistantId);
    final conversationId = active.conversationId;
    if (conversationId == null) {
      ref.invalidate(modelSelectionProvider);
      return;
    }
    final repository = await ref.read(conversationRepositoryProvider.future);
    await repository.setAssistant(conversationId, assistantId);
    ref.invalidate(modelSelectionProvider);
  }

  /// 新建助手（名称必填，默认落库空覆盖 [AssistantContextPolicy] 以继承全局策略）。
  Future<Assistant> createAssistant({
    required String name,
    String? avatar,
    String bio = '',
    String identity = '',
    String persona = '',
    String? styleOverride,
    String systemPrompt = '',
    model.ModelSelection? defaultModelSelection,
    Set<String> mcpServerIds = const {},
    Set<String> skillIds = const {},
    MemoryScope? memoryScope,
    AssistantContextPolicy? contextPolicy = const AssistantContextPolicy(),
    bool generativeUiEnabled = true,
    AssistantBehaviorTemplateConfig? behaviorTemplateConfig,
    bool writingBlockEnabled = true,
    bool conversationPrivacyEnabled = false,
  }) {
    return _guardAssistant('创建助手失败', () async {
      final repository = await ref.read(assistantRepositoryProvider.future);
      final normalizedStyle = styleOverride?.trim();
      final resolvedMemoryScope =
          memoryScope ??
          contextPolicy?.memoryReadScope?.toLegacy() ??
          MemoryScope.disabled;
      final assistant = Assistant(
        id: generateId(),
        name: name.trim(),
        avatar: avatar?.trim().isEmpty == true ? null : avatar?.trim(),
        bio: bio.trim(),
        identity: identity.trim(),
        persona: persona.trim(),
        styleOverride: normalizedStyle == null || normalizedStyle.isEmpty
            ? null
            : normalizedStyle,
        systemPrompt: systemPrompt.trim(),
        defaultModelSelection: _stripAssistantReasoningEffort(
          defaultModelSelection,
        ),
        mcpServerIds: mcpServerIds,
        skillIds: skillIds,
        memoryScope: resolvedMemoryScope,
        contextPolicy: contextPolicy,
        generativeUiEnabled: generativeUiEnabled,
        behaviorTemplateConfig:
            behaviorTemplateConfig?.hasAnyCustomization == true
            ? behaviorTemplateConfig
            : null,
        writingBlockEnabled: writingBlockEnabled,
        conversationPrivacyEnabled: conversationPrivacyEnabled,
        createdAt: DateTime.now(),
      );
      await repository.save(assistant);
      // 新建的助手按列表顺序可能成为当前助手：刷新派生选择。
      ref.invalidate(modelSelectionProvider);
      return assistant;
    });
  }

  /// 更新助手；未传的字段保持不变（含清空默认模型、风格覆盖或策略覆盖）。
  Future<Assistant> updateAssistant({
    required String id,
    required String name,
    required String systemPrompt,
    String? avatar,
    bool clearAvatar = false,
    String? bio,
    String? identity,
    String? persona,
    String? styleOverride,
    bool clearStyleOverride = false,
    model.ModelSelection? defaultModelSelection,
    bool clearDefaultModel = false,
    Set<String>? mcpServerIds,
    Set<String>? skillIds,
    MemoryScope? memoryScope,
    AssistantContextPolicy? contextPolicy,
    bool clearContextPolicy = false,
    bool? generativeUiEnabled,
    AssistantBehaviorTemplateConfig? behaviorTemplateConfig,
    bool clearBehaviorTemplateConfig = false,
    bool? writingBlockEnabled,
    bool? conversationPrivacyEnabled,
  }) {
    return _guardAssistant('保存助手失败', () async {
      final repository = await ref.read(assistantRepositoryProvider.future);
      final existing = await repository.getById(id);
      if (existing == null) {
        throw const UnknownFailure('助手已不存在');
      }
      final normalizedStyle = styleOverride?.trim();
      final normalizedTemplates =
          behaviorTemplateConfig?.hasAnyCustomization == true
          ? behaviorTemplateConfig
          : null;
      final updated = existing.copyWith(
        name: name.trim(),
        avatar: avatar?.trim().isEmpty == true ? null : avatar?.trim(),
        clearAvatar: clearAvatar,
        bio: bio?.trim(),
        identity: identity?.trim(),
        persona: persona?.trim(),
        styleOverride: normalizedStyle == null || normalizedStyle.isEmpty
            ? null
            : normalizedStyle,
        clearStyleOverride:
            clearStyleOverride ||
            (styleOverride != null && styleOverride.trim().isEmpty),
        systemPrompt: systemPrompt.trim(),
        defaultModelSelection: _stripAssistantReasoningEffort(
          defaultModelSelection,
        ),
        clearDefaultModel: clearDefaultModel,
        mcpServerIds: mcpServerIds,
        skillIds: skillIds,
        memoryScope: memoryScope,
        contextPolicy: contextPolicy,
        clearContextPolicy: clearContextPolicy,
        generativeUiEnabled: generativeUiEnabled,
        behaviorTemplateConfig: normalizedTemplates,
        clearBehaviorTemplateConfig:
            clearBehaviorTemplateConfig ||
            (behaviorTemplateConfig != null &&
                !behaviorTemplateConfig.hasAnyCustomization),
        writingBlockEnabled: writingBlockEnabled,
        conversationPrivacyEnabled: conversationPrivacyEnabled,
      );
      await repository.save(updated);
      ref.invalidate(modelSelectionProvider);
      return updated;
    });
  }

  /// 删除助手；已有会话保留，仅解除与助手的绑定。
  Future<void> deleteAssistant(String id) {
    return _guardAssistant('删除助手失败', () async {
      final repository = await ref.read(assistantRepositoryProvider.future);
      await repository.delete(id);
      ref.invalidate(modelSelectionProvider);
    });
  }

  /// 助手写操作的统一错误收口。
  Future<T> _guardAssistant<T>(
    String message,
    Future<T> Function() action,
  ) async {
    try {
      return await action();
    } on Failure {
      rethrow;
    } on Exception catch (e, st) {
      AppLogger.error('$message (${e.runtimeType})', null, st);
      throw UnknownFailure(message, cause: e);
    }
  }

  /// 发送一条消息并流式接收回复。
  ///
  /// 前置失败（未选择模型、落库失败）抛出 [Failure] 由 UI 提示；
  /// 请求失败保留已收内容，系统消息展示最终错误；重试等待仍属于本次运行。
  /// [onAccepted] 在用户消息成功入库后触发，不等待模型回复结束。
  Future<void> send(
    String text, {
    List<Attachment> attachments = const [],
    List<UiEventPart> uiEvents = const [],
    void Function()? onAccepted,
  }) async {
    _checkPermissionSave();
    final activeId = ref.read(activeConversationProvider).conversationId;
    final isBusy = activeId == null
        ? (_operations.any((op) => op.conversationId == null) ||
              (state.activeConversationId == null && state.isGenerating))
        : _busyFor(activeId);
    if (isBusy) return;
    final operation = _beginOperation(activeId);
    try {
      await initializeTaskContinuations();
      if (activeId != null) _resumeTaskReplies(activeId);
      await ref.read(runRecoveryControllerProvider.notifier).initialize();
      await _send(
        text,
        operation: operation,
        attachments: attachments,
        uiEvents: uiEvents,
        onAccepted: onAccepted,
      );
    } finally {
      _releaseOperation(operation);
    }
  }

  ChatOperation _beginOperation(String? conversationId) {
    if (_deletingConversations.contains(conversationId)) {
      throw const OperationFailure('会话正在删除，请稍候');
    }
    if (_busyFor(conversationId)) {
      throw const OperationFailure('此会话已有任务正在运行');
    }
    final operation = ChatOperation();
    _operations.add(operation);
    if (conversationId != null) _reserveOperation(operation, conversationId);
    return operation;
  }

  void _reserveOperation(ChatOperation operation, String conversationId) {
    if (_deletingConversations.contains(conversationId)) {
      throw const OperationFailure('会话正在删除，请稍候');
    }
    final current = _conversationOperations[conversationId];
    if (current != null && !identical(current, operation)) {
      throw const OperationFailure('此会话已有任务正在运行');
    }
    operation.bindConversation(conversationId);
    _conversationOperations[conversationId] = operation;
  }

  void _claimOperation(ChatOperation operation, String conversationId) {
    _reserveOperation(operation, conversationId);
    state = state
        .clearCompleted(conversationId)
        .updateConversation(
          conversationId,
          (session) => session.copyWith(
            isGenerating: true,
            runningConversationId: conversationId,
            runningRunId: '',
            clearStreaming: true,
            clearContext: true,
          ),
        );
  }

  void _releaseOperation(ChatOperation operation) {
    final wasCancelled = operation.wasCancelled;
    final completed = operation.operationCompleted;
    final conversationId = operation.conversationId;
    try {
      _operations.remove(operation);
      _drivers.remove(operation);
      if (conversationId != null &&
          identical(_conversationOperations[conversationId], operation)) {
        _conversationOperations.remove(conversationId);
        if (ref.mounted) {
          ref
              .read(workbenchControllerProvider.notifier)
              .endAgentSession(conversationId);
          if (wasCancelled) {
            _pausedCompletions.add(conversationId);
          }
          final pausedCombined = Set<String>.unmodifiable({
            ..._pausedCompletions,
            ..._blockedCompletions,
          });
          final awaitingIds = _computeAwaitingBackgroundTaskConversationIds();
          final isAwaiting = awaitingIds.contains(conversationId);
          final hasPendingTask = _hasPendingTaskContinuation(conversationId);
          final interrupted = wasCancelled || !completed;
          final willAutoDrain =
              !interrupted &&
              (_messageQueues.hasPendingSteers(conversationId) ||
                  (!isAwaiting &&
                      !hasPendingTask &&
                      _messageQueues.hasAutoDequeueableMessage(
                        conversationId,
                      )));
          state = state.updateConversation(
            conversationId,
            (session) => session.copyWith(
              isGenerating: false,
              clearStreaming: true,
              clearRun: true,
              pausedCompletionConversationIds: pausedCombined,
              awaitingBackgroundTaskConversationIds: awaitingIds,
            ),
          );
          if (ref.read(activeConversationProvider).conversationId !=
                  conversationId &&
              _messageQueues.stateFor(conversationId).isEmpty) {
            state = state.removeConversation(conversationId);
          }
          if (!wasCancelled &&
              operation.runCompleted &&
              !isAwaiting &&
              !hasPendingTask &&
              !willAutoDrain &&
              ref.read(activeConversationProvider).conversationId !=
                  conversationId) {
            state = state.markConversationCompleted(conversationId);
          }
        }
      }
    } finally {
      operation.settle();
      if (ref.mounted && conversationId != null) {
        final interrupted = wasCancelled || !completed;
        if (wasCancelled) {
          _pausedCompletions.add(conversationId);
          _syncPausedCompletionsState();
          _syncAwaitingBackgroundTasks();
        }
        if (interrupted) {
          if (_messageQueues.stateFor(conversationId).isNotEmpty) {
            _messageQueues.pauseAfterInterruption(conversationId);
            _syncMessageQueue(conversationId);
          }
          _scheduleTaskReply(conversationId);
        } else if (_messageQueues.hasPendingSteers(conversationId)) {
          _scheduleQueueDrain(conversationId);
        } else if (_isAwaitingOrHasPendingTask(conversationId)) {
          // 存在归属本轮的待续答后台任务或待领取通知：等待续答彻底完成后再出队。
          _scheduleTaskReply(conversationId);
        } else if (_messageQueues.hasAutoDequeueableMessage(conversationId)) {
          _scheduleQueueDrain(conversationId);
        } else {
          _scheduleTaskReply(conversationId);
        }
      }
    }
  }

  void _checkPanelCancellation(RunCancellation? cancellation) {
    if (!ref.mounted || cancellation?.isCancelled == true) {
      throw const CancelledFailure('悬浮面板发送已取消');
    }
  }

  /// 面板消息绑定来源会话；旧运行完全收尾后才创建新的独立运行。
  Future<void> _sendFromPanel(
    String sourceRunId,
    String conversationId,
    String text,
    RunCancellation cancellation,
  ) async {
    _checkPanelCancellation(cancellation);
    final sourceOperation = _operations
        .where((operation) => operation.runId == sourceRunId)
        .firstOrNull;
    if (sourceOperation != null) {
      ref.read(executionControllerProvider.notifier).stopRun(sourceRunId);
      _drivers[sourceOperation]?.stop();
      sourceOperation.cancel();
      await Future.any([
        sourceOperation.whenSettled,
        cancellation.whenCancelled,
      ]);
    }
    _checkPanelCancellation(cancellation);
    if (_busyFor(conversationId) || state.savingPermissionMode) {
      throw const OperationFailure('当前操作尚未结束，请稍后重试');
    }
    final operation = _beginOperation(conversationId);
    final accepted = Completer<void>();
    unawaited(
      _sendPanelMessage(
        operation,
        conversationId,
        text,
        cancellation,
        accepted,
      ),
    );
    await accepted.future;
  }

  Future<void> _sendPanelMessage(
    ChatOperation operation,
    String conversationId,
    String text,
    RunCancellation cancellation,
    Completer<void> accepted,
  ) async {
    try {
      await ref.read(runRecoveryControllerProvider.notifier).initialize();
      _checkPanelCancellation(cancellation);
      await openConversation(conversationId);
      _checkPanelCancellation(cancellation);
      if (ref.read(activeConversationProvider).conversationId !=
          conversationId) {
        throw const OperationFailure('原会话已不可用，请返回相月处理');
      }
      await _send(
        text,
        operation: operation,
        panelCancellation: cancellation,
        onPanelAccepted: () {
          if (!accepted.isCompleted) accepted.complete();
        },
      );
      if (!accepted.isCompleted) {
        throw const OperationFailure('消息未发送，请稍后重试');
      }
    } catch (error, stackTrace) {
      final failure = error is Failure
          ? error
          : const OperationFailure('发送失败，请稍后重试');
      if (!accepted.isCompleted) {
        accepted.completeError(failure, stackTrace);
      } else if (ref.mounted) {
        ref
            .read(executionControllerProvider.notifier)
            .reportPanelFailure(failure);
      }
      if (error is! Failure) AppLogger.warning('悬浮面板运行异常');
    } finally {
      _releaseOperation(operation);
    }
  }

  Future<void> _send(
    String text, {
    required ChatOperation operation,
    List<Attachment> attachments = const [],
    List<UiEventPart> uiEvents = const [],
    void Function()? onAccepted,
    RunCancellation? panelCancellation,
    void Function()? onPanelAccepted,
  }) async {
    final trimmed = text.trim();
    final activeId = ref.read(activeConversationProvider).conversationId;
    final owner = activeId == null ? null : _conversationOperations[activeId];
    if ((trimmed.isEmpty && attachments.isEmpty && uiEvents.isEmpty) ||
        (owner != null && !identical(owner, operation))) {
      return;
    }

    // 强刷：刚切换的助手/会话要立刻作用到本次请求，不依赖竞态的重建时机。
    final revision = _viewRevision;
    final selection = await ref.refresh(modelSelectionProvider.future);
    if (selection == null) {
      throw const UnknownFailure('尚未选择服务商与模型');
    }

    final repository = await ref.read(conversationRepositoryProvider.future);

    // 助手列表可能还在首次加载：先把列表与会话线程等就绪，
    // 否则本次请求会丢掉系统提示词与助手默认模型。
    final assistant = await awaitAssistantContext(ref);
    if (revision != _viewRevision) throw const OperationFailure('会话已切换，请重新发送');
    final active = ref.read(activeConversationProvider);
    var conversationId = active.conversationId;
    _checkRecoveredConversation(conversationId);
    final existing = conversationId == null
        ? null
        : await repository.getThread(conversationId);
    if (conversationId != null && existing == null) {
      throw const OperationFailure('会话已不存在');
    }
    final defaultMode = ref.read(defaultPermissionModeControllerProvider);
    final permissions =
        existing?.conversation.permissions ??
        active.draftPermissions ??
        PermissionSelection(mode: defaultMode);
    final defaultConversationMode = ref.read(
      defaultConversationModeControllerProvider,
    );
    final conversationMode =
        existing?.conversation.conversationMode ??
        active.draftConversationMode ??
        (active.projectId != null
            ? ConversationMode.agent
            : defaultConversationMode);
    if (revision != _viewRevision) throw const OperationFailure('会话已切换，请重新发送');
    if (conversationId == null) {
      // 未绑定带默认模型的助手时，在建会话瞬间固化本次实际选用的模型，
      // 防止会话 selection_json 留空而在后续其他会话切模型时被串改。
      final modelSelectionOverride =
          active.draftModelSelection ??
          (assistant?.defaultModelSelection == null
              ? model.ModelSelection(
                  profileId: selection.profile.id,
                  modelId: selection.model,
                  reasoningEffort: selection.effort,
                )
              : null);
      final draftWorkingDirectory = active.draftWorkingDirectory;
      final conversation = active.projectId == null
          ? await repository.createConversation(
              permissions: permissions,
              conversationMode: conversationMode,
              assistantId: assistant?.id,
              modelSelectionOverride: modelSelectionOverride,
              isTemporary: active.draftTemporary,
              sessionContextPolicy:
                  active.draftSessionPolicy ?? const SessionContextPolicy(),
            )
          : await repository.createProjectConversation(
              active.projectId!,
              permissions: permissions,
              conversationMode: conversationMode,
              assistantId: assistant?.id,
              modelSelectionOverride: modelSelectionOverride,
              isTemporary: active.draftTemporary,
              sessionContextPolicy:
                  active.draftSessionPolicy ?? const SessionContextPolicy(),
            );
      if (draftWorkingDirectory != null) {
        await repository.setWorkingDirectory(
          conversation.id,
          draftWorkingDirectory,
        );
      }
      conversationId = conversation.id;
      _reserveOperation(operation, conversationId);
      if (revision == _viewRevision) {
        ref.read(activeConversationProvider.notifier).adopt(conversationId);
        state = state.selectConversation(conversationId);
      }
    } else if (existing!.conversation.modelSelectionOverride == null &&
        assistant?.defaultModelSelection == null) {
      await repository.setModelSelection(
        conversationId,
        model.ModelSelection(
          profileId: selection.profile.id,
          modelId: selection.model,
          reasoningEffort: selection.effort,
        ),
      );
      if (ref.mounted) {
        ref.invalidate(conversationThreadProvider(conversationId));
      }
    }
    final thread = await repository.getThread(conversationId);
    if (thread == null) {
      throw const UnknownFailure('会话不存在或已删除');
    }
    final claimed = [
      for (final attachment in attachments)
        attachment.withConversation(conversationId),
    ];
    for (final attachment in claimed) {
      await repository.saveAttachment(attachment);
      // 文档抽取在选择时已完成：结果（文本路径或失败原因）随附件落库。
      if (attachment.isDocument) {
        await repository.updateAttachmentExtraction(
          attachment.id,
          extractedTextPath: attachment.extractedTextPath,
          error: attachment.extractionError,
        );
      }
    }
    // 附件索引带上刚落库的这批，发送后即可在气泡里看到缩略图，
    // 同时用于把历史消息里的附件引用解析成请求内容。
    final attachmentIndex = await _attachmentIndex(conversationId, claimed);
    state = state.updateConversation(
      conversationId,
      (session) => session.copyWith(attachments: attachmentIndex),
    );

    final parentId = thread.currentMessageId;
    if (panelCancellation != null) _checkPanelCancellation(panelCancellation);
    final userMessage = ChatMessage(
      id: generateId(),
      conversationId: conversationId,
      parentId: parentId,
      role: ChatRole.user,
      status: MessageStatus.completed,
      parts: [
        for (final attachment in claimed)
          if (attachment.isImage)
            ImagePart(attachmentId: attachment.id)
          else
            DocumentPart(attachmentId: attachment.id),
        if (trimmed.isNotEmpty) TextPart(text: trimmed),
        ...uiEvents,
      ],
      createdAt: DateTime.now(),
    );
    await repository.appendMessage(userMessage, updateTitle: parentId == null);

    _claimOperation(operation, conversationId);
    onAccepted?.call();
    await _startRun(
      operation: operation,
      repository: repository,
      conversationId: conversationId,
      inputMessageId: userMessage.id,
      selection: selection,
      assistant: assistant,
      mode: permissions.mode,
      conversationMode: conversationMode,
      panelCancellation: panelCancellation,
      onPanelAccepted: onPanelAccepted,
    );
  }

  /// 从指定消息（[targetMessageId]）对应的原始用户消息，或当前分支最近一条用户消息重新生成整轮回答。
  ///
  /// 原运行的所有回答、思考、调用与结果退出当前分支，保留在历史消息树；
  /// 新运行不继承这些内容，也不重放旧调用，工具仍由模型重新提出并授权。
  Future<void> regenerate({String? targetMessageId}) async {
    _checkPermissionSave();
    final conversationId = ref.read(activeConversationProvider).conversationId;
    if (conversationId == null || _busyFor(conversationId)) return;
    final operation = _beginOperation(conversationId);
    try {
      await ref.read(runRecoveryControllerProvider.notifier).initialize();
      await _regenerate(operation, targetMessageId: targetMessageId);
    } finally {
      _releaseOperation(operation);
    }
  }

  /// 重试当前分支末尾的失败模型请求。
  ///
  /// 首轮失败时回退到原始用户输入重新回答；多轮工具循环或后台任务续答中途失败时，
  /// 回退到失败尝试之前的最后一条工具结果 / 续答通知，保留已完成步骤直接续跑。
  Future<void> retryFailedTurn() async {
    _checkPermissionSave();
    final conversationId = ref.read(activeConversationProvider).conversationId;
    if (conversationId == null || _busyFor(conversationId)) return;
    final operation = _beginOperation(conversationId);
    try {
      await initializeTaskContinuations();
      _resumeTaskReplies(conversationId);
      await ref.read(runRecoveryControllerProvider.notifier).initialize();
      await _retryFailedTurn(operation);
    } finally {
      _releaseOperation(operation);
    }
  }

  /// 立即跳过当前会话自动重试的剩余退避倒计时，马上发起下一次模型请求。
  void retryNow(String conversationId) {
    final operation = _conversationOperations[conversationId];
    if (operation == null) return;
    _drivers[operation]?.retryNow();
  }

  /// 编辑指定历史用户消息并从其父节点分叉重发。
  ///
  /// 仅在用户确认发送后才写入新用户消息并切换当前分支指针，原消息及其后的回答与工具轮
  /// 退出当前分支并保留在历史消息树；[onAccepted] 在新消息落库后立即触发。
  Future<void> editAndResend({
    required String targetMessageId,
    required String text,
    List<Attachment> attachments = const [],
    void Function()? onAccepted,
  }) async {
    _checkPermissionSave();
    final activeId = ref.read(activeConversationProvider).conversationId;
    if (activeId == null || _busyFor(activeId)) return;
    final operation = _beginOperation(activeId);
    try {
      await initializeTaskContinuations();
      _resumeTaskReplies(activeId);
      await ref.read(runRecoveryControllerProvider.notifier).initialize();
      await _editAndResend(
        targetMessageId: targetMessageId,
        text: text,
        operation: operation,
        attachments: attachments,
        onAccepted: onAccepted,
      );
    } finally {
      _releaseOperation(operation);
    }
  }

  Future<void> _editAndResend({
    required String targetMessageId,
    required String text,
    required ChatOperation operation,
    List<Attachment> attachments = const [],
    void Function()? onAccepted,
  }) async {
    final trimmed = text.trim();
    final conversationId = operation.conversationId;
    if (conversationId == null || (trimmed.isEmpty && attachments.isEmpty)) {
      return;
    }
    _checkRecoveredConversation(conversationId);

    final revision = _viewRevision;
    final selection = await ref.refresh(modelSelectionProvider.future);
    if (selection == null) {
      throw const UnknownFailure('尚未选择服务商与模型');
    }

    final repository = await ref.read(conversationRepositoryProvider.future);
    final assistant = await awaitAssistantContext(ref);
    if (revision != _viewRevision) {
      throw const OperationFailure('会话已切换，请重新发送');
    }

    final thread = await repository.getThread(conversationId);
    if (thread == null) {
      throw const OperationFailure('会话已不存在');
    }
    final targetMessage = thread.branch
        .where(
          (message) =>
              message.id == targetMessageId && message.role == ChatRole.user,
        )
        .firstOrNull;
    if (targetMessage == null) {
      throw const OperationFailure('要编辑的消息不在当前分支中');
    }

    final existingAttachments = {
      for (final item in await repository.availableAttachmentsFor(
        conversationId,
      ))
        item.id: item,
    };
    final newlyClaimed = <Attachment>[];
    final resolvedAttachments = <Attachment>[];
    for (final attachment in attachments) {
      final stored = existingAttachments[attachment.id];
      if (stored != null) {
        resolvedAttachments.add(stored);
        continue;
      }
      final claimed = attachment.withConversation(conversationId);
      await repository.saveAttachment(claimed);
      if (claimed.isDocument) {
        await repository.updateAttachmentExtraction(
          claimed.id,
          extractedTextPath: claimed.extractedTextPath,
          error: claimed.extractionError,
        );
      }
      newlyClaimed.add(claimed);
      resolvedAttachments.add(claimed);
    }

    final attachmentIndex = {
      ...existingAttachments,
      for (final attachment in newlyClaimed) attachment.id: attachment,
    };
    state = state.updateConversation(
      conversationId,
      (session) => session.copyWith(attachments: attachmentIndex),
    );

    final parentId = targetMessage.parentId;
    final userMessage = ChatMessage(
      id: generateId(),
      conversationId: conversationId,
      parentId: parentId,
      role: ChatRole.user,
      status: MessageStatus.completed,
      parts: [
        for (final attachment in resolvedAttachments)
          if (attachment.isImage)
            ImagePart(attachmentId: attachment.id)
          else
            DocumentPart(attachmentId: attachment.id),
        if (trimmed.isNotEmpty) TextPart(text: trimmed),
      ],
      createdAt: DateTime.now(),
    );
    final shouldUpdateTitle =
        parentId == null &&
        thread.conversation.title ==
            ConversationRepository.defaultTitleForMessage(targetMessage);
    await repository.appendMessage(userMessage, updateTitle: shouldUpdateTitle);

    _claimOperation(operation, conversationId);
    onAccepted?.call();
    await _startRun(
      operation: operation,
      repository: repository,
      conversationId: conversationId,
      inputMessageId: userMessage.id,
      selection: selection,
      assistant: assistant,
      mode: thread.conversation.permissions.mode,
    );
  }

  Future<void> _regenerate(
    ChatOperation operation, {
    String? targetMessageId,
  }) async {
    final revision = _viewRevision;
    final conversationId = operation.conversationId;
    if (conversationId == null) return;
    _checkRecoveredConversation(conversationId);

    final repository = await ref.read(conversationRepositoryProvider.future);
    final thread = await repository.getThread(conversationId);
    if (thread == null || thread.branch.isEmpty) return;
    final permissions = thread.conversation.permissions;

    // 指定消息时按该消息定位对应原始用户输入；否则取当前分支最近一条用户消息。
    var searchEnd = thread.branch.length - 1;
    if (targetMessageId != null) {
      final targetIndex = thread.branch.indexWhere(
        (message) => message.id == targetMessageId,
      );
      if (targetIndex < 0) {
        throw const OperationFailure('目标消息不在当前分支中，无法重新生成');
      }
      searchEnd = targetIndex;
    }
    final index = thread.branch.lastIndexWhere(
      (message) => message.role == ChatRole.user,
      searchEnd,
    );
    if (index < 0) return;
    final userMessage = thread.branch[index];

    final selection = await ref.refresh(modelSelectionProvider.future);
    if (selection == null) {
      throw const UnknownFailure('尚未选择服务商与模型');
    }
    final assistant = await awaitAssistantContext(ref);

    if (revision != _viewRevision) throw const OperationFailure('会话已切换，请重新生成');

    // 回到整轮的原始输入，不把其中任一工具轮留在新运行上下文中。
    _claimOperation(operation, conversationId);
    await repository.setCurrentMessage(conversationId, userMessage.id);

    await _startRun(
      operation: operation,
      repository: repository,
      conversationId: conversationId,
      inputMessageId: userMessage.id,
      selection: selection,
      assistant: assistant,
      mode: permissions.mode,
    );
  }

  Future<void> _retryFailedTurn(ChatOperation operation) async {
    final revision = _viewRevision;
    final conversationId = operation.conversationId;
    if (conversationId == null) return;
    _checkRecoveredConversation(conversationId);

    final repository = await ref.read(conversationRepositoryProvider.future);
    final thread = await repository.getThread(conversationId);
    if (thread == null || thread.branch.isEmpty) return;
    final permissions = thread.conversation.permissions;

    final anchor = resolveRetryAnchorMessage(thread.branch);
    if (anchor == null) return;

    final selection = await ref.refresh(modelSelectionProvider.future);
    if (selection == null) {
      throw const UnknownFailure('尚未选择服务商与模型');
    }
    final assistant = await awaitAssistantContext(ref);

    if (revision != _viewRevision) throw const OperationFailure('会话已切换，请重试');

    _claimOperation(operation, conversationId);
    await repository.setCurrentMessage(conversationId, anchor.id);

    await _startRun(
      operation: operation,
      repository: repository,
      conversationId: conversationId,
      inputMessageId: anchor.id,
      selection: selection,
      assistant: assistant,
      mode: permissions.mode,
    );
  }

  /// 复制指定会话：副本带同样的助手、模型覆盖与全部消息/分支结构，
  /// 并切换到副本；原会话不受影响。
  Future<String> duplicateFrom(
    String conversationId, {
    bool open = true,
  }) async {
    final repository = await ref.read(conversationRepositoryProvider.future);
    final copy = await repository.duplicateConversation(conversationId);
    if (open) await openConversation(copy.id);
    return copy.id;
  }

  /// 在分叉点切换到指定同级分支 [targetBranchRootId]，记住当前分支叶子以便切回恢复。
  Future<void> switchBranch({
    required String conversationId,
    required String currentBranchRootId,
    required String targetBranchRootId,
  }) async {
    if (currentBranchRootId == targetBranchRootId) return;
    if (_busyFor(conversationId)) {
      throw const OperationFailure('会话正在运行中，请先停止后再切换分支');
    }
    final repository = await ref.read(conversationRepositoryProvider.future);
    final thread = await repository.getThread(conversationId);
    if (thread == null) return;
    if (thread.currentMessageId case final currentLeaf?) {
      final key = '$conversationId::$currentBranchRootId';
      _preferredBranchLeaves.remove(key);
      if (_preferredBranchLeaves.length >= 256) {
        _preferredBranchLeaves.remove(_preferredBranchLeaves.keys.first);
      }
      _preferredBranchLeaves[key] = currentLeaf;
    }
    final targetLeaf = resolvePreferredLeaf(
      allMessages: thread.messages,
      branchRootId: targetBranchRootId,
      preferredLeafId:
          _preferredBranchLeaves['$conversationId::$targetBranchRootId'],
    );
    await repository.setCurrentMessage(
      conversationId,
      targetLeaf,
      touchUpdatedAt: false,
    );
    await _refreshTailAnswerToolCallIdsIfNeeded(conversationId, repository);
    _syncAwaitingBackgroundTasks();
  }

  /// 从指定 AI 消息（[targetMessageId]，即该视觉轮次的尾消息 ID）分叉出新会话；
  /// 默认停留在当前会话，不自动切换。
  Future<String> forkFromMessage({
    required String conversationId,
    required String targetMessageId,
    bool open = false,
  }) async {
    if (_busyFor(conversationId)) {
      throw const OperationFailure('请先停止此会话的任务，再分叉会话');
    }
    final repository = await ref.read(conversationRepositoryProvider.future);
    final forked = await repository.forkConversation(
      conversationId,
      untilMessageId: targetMessageId,
    );
    if (ref.mounted) {
      ref.invalidate(conversationSearchProvider);
    }
    if (open) {
      await openConversation(forked.id, expectedProjectId: forked.projectId);
    }
    return forked.id;
  }

  /// 空闲规划只读取目录与历史，不创建会话或运行。
  Future<PreparedContext?> prepareContext(
    String conversationId, {
    ConversationThread? prefetchedThread,
  }) async {
    if (ref.read(activeConversationProvider).conversationId != conversationId) {
      return null;
    }
    final thread =
        prefetchedThread ??
        await (await ref.read(conversationRepositoryProvider.future))
            .getThread(conversationId);
    final selection = await ref.read(modelSelectionProvider.future);
    if (thread?.currentMessageId == null || selection == null) return null;
    final assistant = await awaitAssistantContext(ref);
    final factory = await ref.read(chatRunFactoryProvider.future);
    final preview = await factory.preview(
      thread: thread!,
      selection: selection,
      assistant: assistant,
    );
    if (!ref.mounted ||
        ref.read(activeConversationProvider).conversationId != conversationId) {
      return null;
    }
    final contexts = await ref.read(chatContextCoordinatorProvider.future);
    return contexts.prepare(
      thread: thread,
      selection: selection,
      assistantId: assistant?.id,
      preview: preview,
    );
  }

  Future<String> compactContext(String conversationId) async {
    _checkPermissionSave();
    if (_busyFor(conversationId)) {
      throw const OperationFailure('此会话已有任务正在运行');
    }
    final operation = _beginOperation(conversationId);
    final cancellation = operation.beginCancellation();
    final revision = _viewRevision;
    _claimOperation(operation, conversationId);
    state = state.updateConversation(
      conversationId,
      (session) => session.copyWith(summarizing: true, clearContext: true),
    );
    try {
      await ref.read(runRecoveryControllerProvider.notifier).initialize();
      _checkRecoveredConversation(conversationId);
      final prepared = await prepareContext(conversationId);
      if (prepared == null) throw const OperationFailure('请选择模型并打开已有会话');
      if (cancellation.isCancelled) return '已停止整理';
      if (revision != _viewRevision) {
        throw const OperationFailure('会话已切换，请重新整理');
      }
      final result = await (await ref.read(
        chatContextCoordinatorProvider.future,
      )).compact(prepared, cancellation);
      if (ref.mounted && revision == _viewRevision) {
        state = state.updateConversation(
          conversationId,
          (session) => session.copyWith(
            contextBuild: result,
            contextConversationId: conversationId,
          ),
        );
      }
      if (!cancellation.isCancelled) {
        operation.markOperationCompleted();
        if (ref.mounted) {
          unawaited(
            ref
                .read(dreamingSchedulerProvider.future)
                .then(
                  (scheduler) =>
                      scheduler.notifyCompactionCompleted(conversationId),
                )
                .catchError((Object _) {}),
          );
        }
      }
      return cancellation.isCancelled
          ? '已停止整理'
          : result.compactionNotice ?? '上下文整理完成';
    } finally {
      cancellation.cancel();
      _releaseOperation(operation);
    }
  }

  /// 配置固定后创建一次独立驱动；租约释放完成后才解除操作互斥。
  Future<void> _startRun({
    required ChatOperation operation,
    required ConversationRepository repository,
    required String conversationId,
    required String inputMessageId,
    required ChatModelSelection selection,
    required Assistant? assistant,
    required PermissionMode mode,
    ConversationMode? conversationMode,
    RunCancellation? panelCancellation,
    void Function()? onPanelAccepted,
    Future<bool> Function(AgentRun run)? beforeDrive,
  }) async {
    final runs = await ref.read(agentRunRepositoryProvider.future);
    final factory = await ref.read(chatRunFactoryProvider.future);
    final prepared = await factory.create(
      conversationId: conversationId,
      inputMessageId: inputMessageId,
      selection: selection,
      assistant: assistant,
      mode: mode,
      conversationMode: conversationMode,
      operation: operation,
      checkCurrent: () {
        if (!ref.mounted || operation.isCancelled) {
          throw const CancelledFailure('创建运行前已停止');
        }
        if (panelCancellation != null) {
          _checkPanelCancellation(panelCancellation);
        }
      },
    );
    final run = prepared.run;
    try {
      try {
        if (beforeDrive != null && !await beforeDrive(run)) {
          await runs.finish(
            run.id,
            status: RunStatus.completed,
            finishReason: RunFinishReason.completed,
          );
          operation.markRunFinished(RunStatus.completed);
          return;
        }
        await _driveRun(
          operation: operation,
          run: run,
          repository: repository,
          selection: selection,
          panelCancellation: panelCancellation,
          onPanelAccepted: onPanelAccepted,
        );
      } catch (error, stackTrace) {
        // 驱动装配失败也提交终态；清理不能覆盖原始异常。
        await operation.cleanup(() async {
          final stored = await runs.getById(run.id);
          if (stored?.status == RunStatus.running && stored?.turnCount == 0) {
            final cancelled =
                error is CancelledFailure ||
                panelCancellation?.isCancelled == true;
            await runs.finish(
              run.id,
              status: cancelled ? RunStatus.stopped : RunStatus.failed,
              finishReason: cancelled
                  ? RunFinishReason.cancelled
                  : error is StorageFailure
                  ? RunFinishReason.storageError
                  : RunFinishReason.executionError,
            );
          }
        }, failureMessage: '运行初始化终态未能保存，启动时需核对');
        if (error is Failure) rethrow;
        AppLogger.error('运行初始化异常：${error.runtimeType}', null, stackTrace);
        throw UnknownFailure('运行初始化失败', cause: error);
      }
    } finally {
      await prepared.close(operation);
      await _refreshTailAnswerToolCallIdsIfNeeded(conversationId, repository);
      if (ref.mounted) {
        unawaited(
          ref
              .read(dreamingSchedulerProvider.future)
              .then(
                (scheduler) => scheduler.notifyTurnCompleted(conversationId),
              )
              .catchError((Object _) {}),
        );
      }
    }
    operation.throwIfCleanupFailed();
  }

  Future<void> _driveRun({
    required ChatOperation operation,
    required AgentRun run,
    required ConversationRepository repository,
    required ChatModelSelection selection,
    bool resuming = false,
    RunCancellation? panelCancellation,
    void Function()? onPanelAccepted,
  }) async {
    final runs = await ref.read(agentRunRepositoryProvider.future);
    final requests = await ref.read(modelRequestRepositoryProvider.future);
    final storage = await ref.read(artifactStorageProvider.future);
    final tools = await ref.read(chatToolRuntimeFactoryProvider.future);
    final models = await ref.read(modelTurnRunnerFactoryProvider.future);
    final contexts = await ref.read(chatContextCoordinatorProvider.future);
    final execution = ref.read(executionControllerProvider.notifier);
    final recovery = ref.read(runRecoveryControllerProvider.notifier);
    final queuedMessages = await ref.read(
      queuedMessageRepositoryProvider.future,
    );
    if (!ref.mounted) throw const CancelledFailure('启动运行前已退出');
    final driver = ChatRunDriver(
      run: run,
      selection: selection,
      operation: operation,
      conversations: repository,
      runs: runs,
      requests: requests,
      storage: storage,
      tools: tools,
      models: models,
      contexts: contexts,
      execution: execution,
      observe: (update) => _onRunUpdate(operation, update),
      runStarted: recovery.runStarted,
      refreshRecovery: () async {
        if (ref.mounted) await recovery.runFinished(run.id);
      },
      sendFromPanel: _sendFromPanel,
      darkTheme: switch (ref.read(settingsStorageProvider).readThemeMode()) {
        ThemeMode.light => false,
        ThemeMode.dark => true,
        ThemeMode.system => null,
      },
      onMemoryMutated: (event) {
        if (ref.mounted) {
          ref
              .read(chatMemoryFeedbackProvider.notifier)
              .notify(run.conversationId, event);
        }
      },
      hasPendingSteering: () =>
          ref.mounted && _messageQueues.hasPendingSteers(run.conversationId),
      takePendingSteers: () {
        if (!ref.mounted) return const [];
        final drained = _messageQueues.drainPendingSteers(run.conversationId);
        if (drained.isNotEmpty) {
          // 将在途插话登记进保护集合，防止并发队列同步提前删库；保留至消费事务提交或失败回退。
          (_inFlightQueuedIds[run.conversationId] ??= <String>{}).addAll(
            drained.map((e) => e.id),
          );
          _syncMessageQueue(run.conversationId, persist: false);
        }
        return drained;
      },
      onSteersSettled: (consumed, failed) {
        final inFlight = _inFlightQueuedIds[run.conversationId];
        if (inFlight != null) {
          for (final item in consumed) {
            inFlight.remove(item.id);
          }
          for (final item in failed) {
            inFlight.remove(item.id);
          }
          if (inFlight.isEmpty) _inFlightQueuedIds.remove(run.conversationId);
        }
        if (failed.isNotEmpty && ref.mounted) {
          for (final item in failed.reversed) {
            _messageQueues.restore(
              item.copyWith(kind: QueuedMessageKind.queue),
              index: 0,
            );
          }
          _messageQueues.pauseAfterInterruption(run.conversationId);
          _syncMessageQueue(run.conversationId);
        }
      },
      queuedMessages: queuedMessages,
    );
    _drivers[operation] = driver;
    try {
      await driver.run(
        resuming: resuming,
        panelCancellation: panelCancellation,
        onPanelAccepted: onPanelAccepted,
      );
      await _reconcilePendingWritingDraft(repository, run);
      _scheduleConversationTitle(run: run, selection: selection, runs: runs);
    } finally {
      if (identical(_drivers[operation], driver)) _drivers.remove(operation);
    }
  }

  /// 按当前实际完成的 [run] 从已落库用户消息恢复冻结快照并逐条对账，
  /// 避免尚未发出的排队润色与当前运行串台，同时支持多条排队与应用重启恢复。
  Future<void> _reconcilePendingWritingDraft(
    ConversationRepository repository,
    AgentRun run,
  ) async {
    if (!ref.mounted) return;
    final thread = await repository.getThread(run.conversationId);
    if (thread == null || thread.branch.isEmpty) return;
    final session = ref.read(writingBlockSessionControllerProvider.notifier);
    final reconciledUserIds = <String>{};
    for (var i = thread.branch.length - 1; i >= 0; i--) {
      final msg = thread.branch[i];
      if (msg.role != ChatRole.assistant ||
          msg.runId != run.id ||
          msg.status != MessageStatus.completed) {
        continue;
      }
      final readyDrafts = [
        for (final part in msg.parts)
          if (part is WritingBlockPart &&
              part.status == WritingBlockStatus.ready &&
              part.content.trim().isNotEmpty)
            part,
      ];
      if (readyDrafts.isEmpty) continue;
      // 查找直接触发这条助手回复的用户消息（含 Steer 插入的新用户消息或本轮初始输入）。
      ChatMessage? triggerUser;
      for (var j = i - 1; j >= 0; j--) {
        if (thread.branch[j].role == ChatRole.user) {
          triggerUser = thread.branch[j];
          break;
        }
      }
      if (triggerUser == null || !reconciledUserIds.add(triggerUser.id)) {
        continue;
      }
      final snapshot = WritingBlockSessionController.extractSnapshotFromMessage(
        triggerUser,
      );
      if (snapshot == null) continue;
      for (final part in readyDrafts) {
        await session.reconcileIncomingDraft(
          conversationId: run.conversationId,
          incomingPart: part,
          snapshotOverride: snapshot,
          targetBranchIdOverride: msg.branchId,
        );
      }
    }
  }

  void _scheduleConversationTitle({
    required AgentRun run,
    required ChatModelSelection selection,
    required AgentRunRepository runs,
  }) {
    if (!ref.mounted) return;
    if (!_titleGenerationConversations.add(run.conversationId)) return;
    final cancellation = RunCancellation();
    _titleCancellations.add(cancellation);
    unawaited(() async {
      try {
        final generator = await ref.read(
          conversationTitleGeneratorProvider.future,
        );
        if (generator == null || !ref.mounted || cancellation.isCancelled) {
          return;
        }
        final completedRun = await runs.getById(run.id);
        if (completedRun?.status != RunStatus.completed ||
            !ref.mounted ||
            cancellation.isCancelled) {
          return;
        }
        await generator.generate(
          run: completedRun!,
          selection: selection,
          cancellation: cancellation,
        );
      } on Object {
        AppLogger.warning('自动生成会话标题失败');
      } finally {
        _titleCancellations.remove(cancellation);
        _titleGenerationConversations.remove(run.conversationId);
      }
    }());
  }

  /// 展示更新不提交业务数据；旧驱动与其他会话不能回写当前页面附件。
  void _onRunUpdate(ChatOperation operation, ChatRunUpdate update) {
    if (!ref.mounted ||
        !_operations.contains(operation) ||
        operation.runId != update.runId) {
      return;
    }
    state = state.updateConversation(update.conversationId, (session) {
      return switch (update) {
        ChatRunStarted(:final attachments) => session.copyWith(
          isGenerating: true,
          runningConversationId: update.conversationId,
          runningRunId: update.runId,
          clearContext: true,
          clearStreaming: true,
          clearStreamingToolCalls: true,
          attachments: attachments,
        ),
        ChatStreamingStarted(:final messageId) => session.copyWith(
          isGenerating: true,
          runningConversationId: update.conversationId,
          runningRunId: update.runId,
          streamingParts: const [],
          streamingToolCalls: const {},
          streamingMessageId: messageId,
        ),
        ChatStreamingChanged(:final parts, :final streamingToolCalls) =>
          session.copyWith(
            streamingParts: parts,
            streamingToolCalls: streamingToolCalls,
          ),
        ChatStreamingFinished() => session.copyWith(
          isGenerating: true,
          runningConversationId: update.conversationId,
          clearStreaming: true,
        ),
        ChatRetryChanged(:final retry) => session.copyWith(
          isGenerating: true,
          runningConversationId: update.conversationId,
          retry: retry,
          clearRetry: retry == null,
        ),
        ChatContextMeasured(:final context) => session.copyWith(
          contextBuild: context,
          contextConversationId: update.conversationId,
        ),
        ChatSummarizingChanged(:final value) => session.copyWith(
          summarizing: value,
        ),
        ChatAttachmentsChanged(:final attachments) => session.copyWith(
          attachments: attachments,
        ),
        ChatGenerationSpeedChanged(:final speed) => session.copyWith(
          generationSpeed: speed,
          clearGenerationSpeed: speed == null,
        ),
      };
    });
  }

  /// 用户继续已保存的位置；连接、能力与工具范围来自原运行快照。
  Future<void> resumeRun(String runId) async {
    if (_operations.any((operation) => operation.runId == runId)) return;
    ChatOperation? operation;
    try {
      final recovery = ref.read(runRecoveryControllerProvider.notifier);
      await recovery.refresh();
      final entry = (ref.read(runRecoveryControllerProvider).value ?? [])
          .where((entry) => entry.run.id == runId)
          .firstOrNull;
      if (entry == null) throw const OperationFailure('此任务已结束');
      final run = entry.run;
      if (_busyFor(run.conversationId)) {
        throw const OperationFailure('此会话已有任务正在运行');
      }
      operation = _beginOperation(run.conversationId);
      final selection = selectionForRun(run);
      await openConversation(run.conversationId);
      _claimOperation(operation, run.conversationId);
      final repository = await ref.read(conversationRepositoryProvider.future);
      try {
        await _driveRun(
          operation: operation,
          run: run,
          repository: repository,
          selection: selection,
          resuming: true,
        );
      } finally {
        await _refreshTailAnswerToolCallIdsIfNeeded(
          run.conversationId,
          repository,
        );
      }
      _scheduleConversationTitle(
        run: run,
        selection: selection,
        runs: await ref.read(agentRunRepositoryProvider.future),
      );
      operation.throwIfCleanupFailed();
    } finally {
      if (operation != null) _releaseOperation(operation);
    }
  }

  /// 应用启动时恢复持久化的待发送队列：全部遗留条目强制 `paused = true`，绝不静默发包。
  Future<void> initializePersistedQueues() async {
    if (_persistedQueuesInitialized) return;
    _persistedQueuesInitialized = true;
    try {
      final repo = await ref.read(queuedMessageRepositoryProvider.future);
      final restored = await repo.loadAllForRestartRecovery();
      if (!ref.mounted || restored.isEmpty) return;
      _messageQueues.restorePersistedQueues(restored);
      for (final conversationId in restored.keys) {
        _syncMessageQueue(conversationId, persist: false);
      }
    } on Object {
      AppLogger.warning('恢复持久化待发送队列失败');
    }
  }

  /// 将消息加入指定会话的待发送队列；若此时会话刚好空闲且未暂停，立即出队发送。
  QueuedChatMessage? enqueueMessage({
    required String conversationId,
    String branchId = kRootBranchId,
    required String text,
    List<Attachment> attachments = const [],
    FrozenWritingDraftSnapshot? frozenDraftSnapshot,
  }) {
    if (text.trim().isEmpty && attachments.isEmpty) return null;
    if (_deletingConversations.contains(conversationId)) {
      throw const OperationFailure('会话正在删除，请稍候');
    }
    final item = QueuedChatMessage(
      id: generateId(),
      conversationId: conversationId,
      branchId: branchId,
      text: text,
      attachments: attachments,
      createdAt: DateTime.now(),
      frozenDraftSnapshot: frozenDraftSnapshot,
    );
    _messageQueues.enqueue(item);
    _syncMessageQueue(conversationId);
    if (_canAutoDrainQueue(conversationId)) {
      _scheduleQueueDrain(conversationId);
    }
    return item;
  }

  /// 生成中立即引导发送：
  /// - 极短纯暂停/取消指令由本地确定性路由直接暂停或取消（D15，零额外模型分类请求）；
  /// - 带业务上下文的消息软打断流/跳过后续工具并注入运行上下文；若此时刚好空闲则直接发送。
  Future<void> steerMessage({
    required String conversationId,
    String branchId = kRootBranchId,
    required String text,
    List<Attachment> attachments = const [],
    FrozenWritingDraftSnapshot? frozenDraftSnapshot,
  }) async {
    if (text.trim().isEmpty && attachments.isEmpty) return;
    if (_deletingConversations.contains(conversationId)) {
      throw const OperationFailure('会话正在删除，请稍候');
    }
    if (_busyFor(conversationId)) {
      final intent = InFlightInterjectionRouter.classify(
        text,
        hasAttachments: attachments.isNotEmpty,
      );
      switch (intent) {
        case InterjectionIntent.pause:
          stopConversation(conversationId);
          return;
        case InterjectionIntent.cancel:
          await _cancelActiveTaskWithNotice(conversationId);
          return;
        case InterjectionIntent.queue:
          enqueueMessage(
            conversationId: conversationId,
            branchId: branchId,
            text: text,
            attachments: attachments,
            frozenDraftSnapshot: frozenDraftSnapshot,
          );
          return;
        case InterjectionIntent.steer:
          final item = QueuedChatMessage(
            id: generateId(),
            conversationId: conversationId,
            branchId: branchId,
            text: text,
            attachments: attachments,
            createdAt: DateTime.now(),
            kind: QueuedMessageKind.steering,
            frozenDraftSnapshot: frozenDraftSnapshot,
          );
          _messageQueues.enqueueSteer(item);
          _syncMessageQueue(conversationId);
          _notifyDriverSteer(conversationId);
          return;
      }
    }
    _messageQueues.resume(conversationId);
    _syncMessageQueue(conversationId);
    await _sendForConversation(
      conversationId: conversationId,
      text: text,
      attachments: attachments,
      uiEvents: frozenDraftSnapshot == null
          ? const []
          : [
              WritingBlockSessionController.buildSnapshotEventPart(
                frozenDraftSnapshot,
              ),
            ],
    );
  }

  Future<void> _cancelActiveTaskWithNotice(String conversationId) async {
    final operation = _conversationOperations[conversationId];
    stopConversation(conversationId);
    await operation?.whenSettled;
    if (!ref.mounted || _deletingConversations.contains(conversationId)) return;
    try {
      final repository = await ref.read(conversationRepositoryProvider.future);
      final thread = await repository.getThread(conversationId);
      if (thread == null || !ref.mounted) return;
      await repository.appendMessage(
        ChatMessage(
          id: generateId(),
          conversationId: conversationId,
          parentId: thread.currentMessageId,
          role: ChatRole.system,
          status: MessageStatus.completed,
          parts: [
            RuntimeContextPart(
              section: 'task_cancellation',
              text: InFlightInterjectionRouter.buildCancellationNotice(),
            ),
          ],
          createdAt: DateTime.now(),
        ),
      );
    } on Object {
      AppLogger.warning('写入显式取消任务标记失败');
    }
  }

  /// 将排队中的指定消息直接引导发送出去（运行中插队引导；空闲/暂停态立即发送）。
  Future<void> steerQueuedMessage(
    String conversationId,
    String messageId,
  ) async {
    if (_deletingConversations.contains(conversationId)) {
      throw const OperationFailure('会话正在删除，请稍候');
    }
    final queueState = _messageQueues.stateFor(conversationId);
    final candidate = [
      ...queueState.queuedMessages,
      ...queueState.pendingSteers,
    ].where((e) => e.id == messageId).firstOrNull;
    if (candidate == null) return;
    // 提升为引导发送或直接消费前先核对当前持久分支，禁止将其他分支的暂停条目打断并误投到当前分支。
    final repository = await ref.read(conversationRepositoryProvider.future);
    final thread = await repository.getThread(conversationId);
    if (thread != null && thread.activeBranchId != candidate.branchId) {
      throw const OperationFailure('该排队消息属于其他分支，请先切回对应分支后再引导发送');
    }
    if (_busyFor(conversationId)) {
      final promoted = _messageQueues.promoteQueuedToSteer(
        conversationId,
        messageId,
      );
      if (promoted == null) return;
      _syncMessageQueue(conversationId);
      _notifyDriverSteer(conversationId);
      return;
    }
    final removed = _messageQueues.remove(conversationId, messageId);
    if (removed == null) return;
    (_inFlightQueuedIds[conversationId] ??= <String>{}).add(removed.message.id);
    _messageQueues.resume(conversationId);
    _syncMessageQueue(conversationId, persist: false);
    var accepted = false;
    var alreadyConsumed = false;
    try {
      await _sendForConversation(
        conversationId: conversationId,
        text: removed.message.text,
        attachments: removed.message.attachments,
        uiEvents: removed.message.frozenDraftSnapshot == null
            ? const []
            : [
                WritingBlockSessionController.buildSnapshotEventPart(
                  removed.message.frozenDraftSnapshot!,
                ),
              ],
        queuedForAtomicConsume: removed.message,
        onAccepted: () => accepted = true,
        onAlreadyConsumed: () {
          accepted = true;
          alreadyConsumed = true;
        },
      );
      if (alreadyConsumed && ref.mounted) {
        _syncMessageQueue(conversationId);
        if (_canAutoDrainQueue(conversationId)) {
          _scheduleQueueDrain(conversationId);
        }
      } else if (!accepted && ref.mounted) {
        _messageQueues.restore(removed.message, index: removed.index);
        if (_busyFor(conversationId)) {
          final promoted = _messageQueues.promoteQueuedToSteer(
            conversationId,
            removed.message.id,
          );
          _syncMessageQueue(conversationId);
          if (promoted != null || removed.message.isSteering) {
            _notifyDriverSteer(conversationId);
          }
        } else {
          _syncMessageQueue(conversationId);
        }
      }
    } catch (_) {
      if (!accepted && ref.mounted) {
        _messageQueues.restore(removed.message, index: removed.index);
        _syncMessageQueue(conversationId);
      }
      rethrow;
    } finally {
      final inFlight = _inFlightQueuedIds[conversationId];
      inFlight?.remove(removed.message.id);
      if (inFlight != null && inFlight.isEmpty) {
        _inFlightQueuedIds.remove(conversationId);
      }
    }
  }

  /// 删除或撤回指定排队/待引导消息，返回被移除条目与原位置供撤回编辑或撤销删除使用。
  ({QueuedChatMessage message, int index})? removeQueuedMessage(
    String conversationId,
    String messageId,
  ) {
    final removed = _messageQueues.remove(conversationId, messageId);
    if (removed != null) {
      _syncMessageQueue(conversationId);
    }
    return removed;
  }

  /// 按原位恢复刚移除的排队消息（如取消删除的撤销操作）。
  void restoreQueuedMessage(QueuedChatMessage message, {int? index}) {
    _messageQueues.restore(message, index: index);
    _syncMessageQueue(message.conversationId);
    if (message.isSteering && _busyFor(message.conversationId)) {
      _notifyDriverSteer(message.conversationId);
    } else if (_canAutoDrainQueue(message.conversationId)) {
      _scheduleQueueDrain(message.conversationId);
    }
  }

  /// 解除暂停状态并继续逐条发送待发队列中的消息（出队与落库仍严格校验消息所属持久分支）。
  void resumeMessageQueue(String conversationId) {
    _messageQueues.resume(conversationId);
    _syncMessageQueue(conversationId);
    if (_canAutoDrainQueue(conversationId)) {
      _scheduleQueueDrain(conversationId);
    }
  }

  void _syncMessageQueue(String conversationId, {bool persist = true}) {
    if (!ref.mounted) return;
    final queue = _messageQueues.stateFor(conversationId);
    state = state.updateConversation(
      conversationId,
      (session) => session.copyWith(messageQueue: queue),
    );
    if (ref.read(activeConversationProvider).conversationId != conversationId &&
        !_busyFor(conversationId) &&
        queue.isEmpty) {
      state = state.removeConversation(conversationId);
    }
    if (persist) {
      _persistMessageQueue(conversationId, queue);
    }
  }

  void _persistMessageQueue(
    String conversationId,
    ConversationMessageQueueState snapshot,
  ) {
    final previous =
        _queuePersistChains[conversationId] ?? Future<void>.value();
    final next = previous
        .catchError((Object _) {})
        .then((_) async {
          if (!ref.mounted || _deletingConversations.contains(conversationId)) {
            return;
          }
          final repo = await ref.read(queuedMessageRepositoryProvider.future);
          if (!ref.mounted || _deletingConversations.contains(conversationId)) {
            return;
          }
          final preserveIds = Set<String>.of(
            _inFlightQueuedIds[conversationId] ?? const {},
          );
          if (snapshot.isEmpty) {
            await repo.deleteConversation(
              conversationId,
              preserveIds: preserveIds,
            );
          } else {
            await repo.syncConversation(
              conversationId,
              snapshot,
              preserveIds: preserveIds,
            );
          }
        })
        .catchError((Object _) {
          AppLogger.warning('持久化待发送队列失败');
        });
    _queuePersistChains[conversationId] = next;
    unawaited(next);
  }

  void _notifyDriverSteer(String conversationId) {
    final operation = _conversationOperations[conversationId];
    if (operation == null) return;
    _drivers[operation]?.notifySteer();
  }

  void _scheduleQueueDrain(String conversationId) {
    if (!ref.mounted ||
        _busyFor(conversationId) ||
        _deletingConversations.contains(conversationId)) {
      return;
    }
    _queueDrainTimers.putIfAbsent(
      conversationId,
      () => Timer(Duration.zero, () {
        _queueDrainTimers.remove(conversationId);
        unawaited(_drainQueuedMessage(conversationId));
      }),
    );
  }

  Future<void> _drainQueuedMessage(String conversationId) async {
    if (!ref.mounted ||
        _busyFor(conversationId) ||
        _deletingConversations.contains(conversationId) ||
        state.savingPermissionMode) {
      return;
    }
    final queueState = _messageQueues.stateFor(conversationId);
    final QueuedChatMessage? candidate;
    final bool fromSteers;
    if (queueState.pendingSteers.isNotEmpty) {
      candidate = queueState.pendingSteers.first;
      fromSteers = true;
    } else if (_isAwaitingOrHasPendingTask(conversationId)) {
      _scheduleTaskReply(conversationId);
      return;
    } else if (!queueState.paused && queueState.queuedMessages.isNotEmpty) {
      candidate = queueState.queuedMessages.first;
      fromSteers = false;
    } else {
      _scheduleTaskReply(conversationId);
      return;
    }
    // 出队前先校验目标持久分支，避免在异步读取分支期间移除队首并造成并发丢失。
    try {
      final repository = await ref.read(conversationRepositoryProvider.future);
      final thread = await repository.getThread(conversationId);
      if (!ref.mounted ||
          _busyFor(conversationId) ||
          _deletingConversations.contains(conversationId) ||
          state.savingPermissionMode) {
        return;
      }
      if (thread != null && thread.activeBranchId != candidate.branchId) {
        _messageQueues.pauseAfterInterruption(conversationId);
        _syncMessageQueue(conversationId);
        return;
      }
    } on Object {
      // 读取分支异常时交由后续发送流程兜底处理。
      if (!ref.mounted ||
          _busyFor(conversationId) ||
          _deletingConversations.contains(conversationId) ||
          state.savingPermissionMode) {
        return;
      }
    }
    final next = fromSteers
        ? _messageQueues.remove(conversationId, candidate.id)?.message
        : _messageQueues.takeNextQueued(conversationId);
    if (next == null) {
      _scheduleTaskReply(conversationId);
      return;
    }
    (_inFlightQueuedIds[conversationId] ??= <String>{}).add(next.id);
    _syncMessageQueue(conversationId, persist: false);
    var accepted = false;
    var alreadyConsumed = false;
    try {
      await _sendForConversation(
        conversationId: conversationId,
        text: next.text,
        attachments: next.attachments,
        uiEvents: next.frozenDraftSnapshot == null
            ? const []
            : [
                WritingBlockSessionController.buildSnapshotEventPart(
                  next.frozenDraftSnapshot!,
                ),
              ],
        queuedForAtomicConsume: next,
        onAccepted: () => accepted = true,
        onAlreadyConsumed: () {
          accepted = true;
          alreadyConsumed = true;
        },
      );
      if (alreadyConsumed && ref.mounted) {
        _syncMessageQueue(conversationId);
        if (_canAutoDrainQueue(conversationId)) {
          _scheduleQueueDrain(conversationId);
        }
      } else if (!accepted && ref.mounted) {
        _messageQueues.restore(next, index: 0);
        if (_busyFor(conversationId)) {
          if (next.isSteering) {
            _notifyDriverSteer(conversationId);
          }
        } else {
          _messageQueues.pauseAfterInterruption(conversationId);
        }
        _syncMessageQueue(conversationId);
      }
    } on Object {
      if (!accepted && ref.mounted) {
        _messageQueues.restore(next, index: 0);
        _messageQueues.pauseAfterInterruption(conversationId);
        _syncMessageQueue(conversationId);
      }
      AppLogger.warning('待发送队列出队发送失败，已暂停自动出队');
    } finally {
      final inFlight = _inFlightQueuedIds[conversationId];
      inFlight?.remove(next.id);
      if (inFlight != null && inFlight.isEmpty) {
        _inFlightQueuedIds.remove(conversationId);
      }
    }
  }

  /// 按指定会话 ID 发送消息（供队列自动出队、暂停队列手动发送与空闲引导共用，不依赖当前聚焦会话）。
  Future<void> _sendForConversation({
    required String conversationId,
    required String text,
    List<Attachment> attachments = const [],
    List<UiEventPart> uiEvents = const [],
    QueuedChatMessage? queuedForAtomicConsume,
    void Function()? onAccepted,
    void Function()? onAlreadyConsumed,
  }) async {
    _checkPermissionSave();
    final trimmed = text.trim();
    if ((trimmed.isEmpty && attachments.isEmpty) || _busyFor(conversationId)) {
      return;
    }
    final operation = _beginOperation(conversationId);
    try {
      await initializeTaskContinuations();
      _resumeTaskReplies(conversationId);
      await ref.read(runRecoveryControllerProvider.notifier).initialize();
      _checkRecoveredConversation(conversationId);
      final repository = await ref.read(conversationRepositoryProvider.future);
      final thread = await repository.getThread(conversationId);
      if (thread == null) {
        throw const OperationFailure('会话已不存在');
      }
      final assistants = await ref.read(assistantsProvider.future);
      final assistant = resolveAssistant(
        assistants,
        boundAssistantId: thread.conversation.assistantId,
      );
      final ChatModelSelection? selection;
      if (ref.read(activeConversationProvider).conversationId ==
          conversationId) {
        selection = await ref.refresh(modelSelectionProvider.future);
      } else {
        selection = await _selectionForConversation(
          thread.conversation,
          assistant,
        );
      }
      if (selection == null) {
        throw const UnknownFailure('尚未选择服务商与模型');
      }
      if (thread.conversation.modelSelectionOverride == null &&
          assistant?.defaultModelSelection == null) {
        await repository.setModelSelection(
          conversationId,
          model.ModelSelection(
            profileId: selection.profile.id,
            modelId: selection.model,
            reasoningEffort: selection.effort,
          ),
        );
        if (ref.mounted) {
          ref.invalidate(conversationThreadProvider(conversationId));
        }
      }
      final claimed = [
        for (final attachment in attachments)
          attachment.withConversation(conversationId),
      ];
      for (final attachment in claimed) {
        await repository.saveAttachment(attachment);
        if (attachment.isDocument) {
          await repository.updateAttachmentExtraction(
            attachment.id,
            extractedTextPath: attachment.extractedTextPath,
            error: attachment.extractionError,
          );
        }
      }
      final attachmentIndex = await _attachmentIndex(conversationId, claimed);
      state = state.updateConversation(
        conversationId,
        (session) => session.copyWith(attachments: attachmentIndex),
      );
      final parentId = thread.currentMessageId;
      final parts = <MessagePart>[
        for (final attachment in claimed)
          if (attachment.isImage)
            ImagePart(attachmentId: attachment.id)
          else
            DocumentPart(attachmentId: attachment.id),
        if (trimmed.isNotEmpty) TextPart(text: trimmed),
        ...uiEvents,
      ];
      final ChatMessage userMessage;
      if (queuedForAtomicConsume != null) {
        final queuedRepo = await ref.read(
          queuedMessageRepositoryProvider.future,
        );
        final consumed = await queuedRepo.consumeAndPersistMessageTx(
          queued: queuedForAtomicConsume,
          parentId: parentId,
          parts: parts,
        );
        if (!consumed.inserted) {
          operation.markOperationCompleted();
          onAlreadyConsumed?.call();
          return;
        }
        userMessage = consumed.message;
      } else {
        userMessage = ChatMessage(
          id: generateId(),
          conversationId: conversationId,
          parentId: parentId,
          role: ChatRole.user,
          status: MessageStatus.completed,
          parts: parts,
          createdAt: DateTime.now(),
        );
        await repository.appendMessage(
          userMessage,
          updateTitle: parentId == null,
        );
      }
      _claimOperation(operation, conversationId);
      onAccepted?.call();
      await _startRun(
        operation: operation,
        repository: repository,
        conversationId: conversationId,
        inputMessageId: userMessage.id,
        selection: selection,
        assistant: assistant,
        mode: thread.conversation.permissions.mode,
        conversationMode: thread.conversation.conversationMode,
      );
    } finally {
      _releaseOperation(operation);
    }
  }

  Future<ChatModelSelection?> _selectionForConversation(
    Conversation conversation,
    Assistant? assistant,
  ) async {
    final profiles = await (await ref.read(
      providerProfileRepositoryProvider.future,
    )).listProfiles();
    final catalog = await ref
        .read(modelCatalogProvider.future)
        .catchError((Object _) => ModelCatalog.empty);
    final settings = ref.read(settingsStorageProvider);
    for (final selected in [
      conversation.modelSelectionOverride,
      assistant?.defaultModelSelection,
    ]) {
      if (selected == null) continue;
      final profile = profiles
          .where((entry) => entry.id == selected.profileId)
          .firstOrNull;
      if (profile == null) continue;
      return describeChatModelSelection(
        profile: profile,
        model: selected.modelId,
        effort: settings.readModelReasoningEffort(
          profileId: profile.id,
          model: selected.modelId,
        ),
        catalog: catalog,
      );
    }
    if (profiles.isEmpty) return null;
    final profile =
        profiles
            .where((entry) => entry.id == settings.readLastProfileId())
            .firstOrNull ??
        profiles.first;
    final modelId = profile.id == settings.readLastProfileId()
        ? settings.readLastModel() ??
              profile.defaultModel ??
              profile.enabledModels.firstOrNull?.id
        : profile.defaultModel ?? profile.enabledModels.firstOrNull?.id;
    if (modelId == null) return null;
    return describeChatModelSelection(
      profile: profile,
      model: modelId,
      effort: settings.readModelReasoningEffort(
        profileId: profile.id,
        model: modelId,
      ),
      catalog: catalog,
    );
  }

  void stop() {
    final conversationId = ref.read(activeConversationProvider).conversationId;
    if (conversationId != null) stopConversation(conversationId);
  }

  void stopConversation(String conversationId) {
    _pausedCompletions.add(conversationId);
    _syncPausedCompletionsState();
    _syncAwaitingBackgroundTasks();
    _completionTimers.remove(conversationId)?.cancel();
    _queueDrainTimers.remove(conversationId)?.cancel();
    if (_messageQueues.stateFor(conversationId).isNotEmpty) {
      _messageQueues.pauseAfterInterruption(conversationId);
      _syncMessageQueue(conversationId);
    }
    if (ref.mounted) {
      ref
          .read(workbenchControllerProvider.notifier)
          .endAgentSession(conversationId);
    }
    final operation = _conversationOperations[conversationId];
    if (operation == null) return;
    operation.cancel();
    _drivers[operation]?.stop();
    final runId = operation.runId;
    if (runId != null) {
      ref.read(executionControllerProvider.notifier).stopRun(runId);
    }
  }

  Future<void> deleteConversation(String conversationId) async {
    if (!_deletingConversations.add(conversationId)) {
      throw const OperationFailure('会话正在删除，请稍候');
    }
    try {
      final repository = await ref.read(conversationRepositoryProvider.future);
      final thread = await repository.getThread(conversationId);
      if (thread == null) return;
      final operation = _conversationOperations[conversationId];
      stopConversation(conversationId);
      await operation?.whenSettled;
      operation?.throwIfCleanupFailed();
      if (!ref.mounted) throw const OperationFailure('删除会话已取消');
      final tasks = ref.read(commandTaskControllerProvider.notifier);
      await tasks.stopAll(conversationId: conversationId);
      await tasks.releaseCompletionHosts(
        conversationId: conversationId,
        pending: true,
      );
      if (ref.mounted) {
        await ref
            .read(sideAskControllerProvider.notifier)
            .stopConversation(conversationId);
      }
      await repository.deleteConversation(conversationId);
      await (await ref.read(queuedMessageRepositoryProvider.future))
          .deleteConversation(conversationId);
      _queueDrainTimers.remove(conversationId)?.cancel();
      _queuePersistChains.remove(conversationId);
      _inFlightQueuedIds.remove(conversationId);
      _messageQueues.clearConversation(conversationId);
      _tailAnswerToolCallIds.remove(conversationId);
      _tailRefreshInFlight.remove(conversationId);
      _pausedCompletions.remove(conversationId);
      _blockedCompletions.remove(conversationId);
      final branchPrefix = '$conversationId::';
      _preferredBranchLeaves.removeWhere(
        (key, _) => key.startsWith(branchPrefix),
      );
      unawaited(ref.read(browserDriverProvider).releaseOwner(conversationId));
      if (ref.mounted) {
        unawaited(
          ref
              .read(composerDraftControllerProvider.notifier)
              .clearDraft(
                composerDraftScopeKeyFor(conversationId: conversationId),
              ),
        );
        ref
            .read(requestDebugStoreProvider.notifier)
            .onDataDeleted(conversationId);
        ref
            .read(contextDiagnosticsStoreProvider.notifier)
            .clear(conversationId);
        ref
            .read(workbenchControllerProvider.notifier)
            .releaseOwner(conversationId);
      }
      if (!ref.mounted) return;
      _syncPausedCompletionsState();
      _syncAwaitingBackgroundTasks();
      state = state.clearCompleted(conversationId);
      if (ref.read(activeConversationProvider).conversationId ==
          conversationId) {
        startNewConversation(projectId: thread.conversation.projectId);
      } else {
        state = state.removeConversation(conversationId);
      }
    } finally {
      _deletingConversations.remove(conversationId);
    }
  }

  Future<void> initializeTaskContinuations() async {
    _taskContinuationsInitialized = true;
    await ref.read(commandTaskControllerProvider.notifier).initialize();
    if (!ref.mounted) return;
    final taskState = ref.read(commandTaskControllerProvider);
    final candidateConversationIds = <String>{
      for (final task in taskState.tasks)
        if (task.toolCallId != null && isTaskAwaitingContinuation(task))
          task.conversationId,
    };
    if (candidateConversationIds.isNotEmpty) {
      final repository = await ref.read(conversationRepositoryProvider.future);
      for (final conversationId in candidateConversationIds) {
        if (!ref.mounted) return;
        await _refreshTailAnswerToolCallIdsIfNeeded(conversationId, repository);
      }
      _syncAwaitingBackgroundTasks();
    }
    for (final task in taskState.pendingCompletions) {
      _scheduleTaskReply(task.conversationId);
    }
  }

  void _onCommandTasksChanged(
    CommandTaskState? previous,
    CommandTaskState next,
  ) {
    if (!ref.mounted) return;
    if (_taskContinuationsInitialized) {
      if (previous?.completionRetryRevision != next.completionRetryRevision) {
        _blockedCompletions.clear();
        _pausedCompletions.clear();
        _syncPausedCompletionsState();
      }
      for (final task in next.pendingCompletions) {
        _scheduleTaskReply(task.conversationId);
      }
    }
    for (final task in next.tasks) {
      if (task.toolCallId != null &&
          isTaskAwaitingContinuation(task) &&
          !_tailAnswerToolCallIds.containsKey(task.conversationId) &&
          !_busyFor(task.conversationId)) {
        unawaited(_refreshTailAnswerFromRepository(task.conversationId));
      }
    }
    final exited = _syncAwaitingBackgroundTasks(taskState: next);
    for (final conversationId in exited) {
      if (_canAutoDrainQueue(conversationId)) {
        _scheduleQueueDrain(conversationId);
      }
    }
  }

  void _setTailAnswerToolCallIds(String conversationId, Set<String> toolIds) {
    if (toolIds.isEmpty) {
      _tailAnswerToolCallIds.remove(conversationId);
    } else {
      _tailAnswerToolCallIds[conversationId] = toolIds;
    }
  }

  Future<void> _refreshTailAnswerToolCallIdsIfNeeded(
    String conversationId,
    ConversationRepository repository,
  ) async {
    if (!ref.mounted) return;
    final taskState = ref.read(commandTaskControllerProvider);
    final hasCandidateTask = taskState.tasks.any(
      (task) =>
          task.conversationId == conversationId &&
          task.toolCallId != null &&
          isTaskAwaitingContinuation(task),
    );
    if (!hasCandidateTask &&
        !_tailAnswerToolCallIds.containsKey(conversationId)) {
      return;
    }
    try {
      final thread = await repository.getThread(conversationId);
      if (!ref.mounted) return;
      _setTailAnswerToolCallIds(
        conversationId,
        resolveAwaitingTailToolCallIds(thread?.branch ?? const []),
      );
    } on Object {
      // 尾部回答快照读取失败时不阻断运行收尾，保留现有状态等待下次刷新。
    }
  }

  Future<void> _refreshTailAnswerFromRepository(String conversationId) async {
    if (!_tailRefreshInFlight.add(conversationId)) return;
    try {
      final repository = await ref.read(conversationRepositoryProvider.future);
      await _refreshTailAnswerToolCallIdsIfNeeded(conversationId, repository);
      if (!ref.mounted) return;
      final exited = _syncAwaitingBackgroundTasks();
      for (final id in exited) {
        if (_canAutoDrainQueue(id)) {
          _scheduleQueueDrain(id);
        }
      }
    } on Object {
      // 后台刷新失败不向外抛错。
    } finally {
      _tailRefreshInFlight.remove(conversationId);
    }
  }

  Set<String> _computeAwaitingBackgroundTaskConversationIds({
    CommandTaskState? taskState,
  }) {
    final CommandTaskState tasksState =
        taskState ?? ref.read(commandTaskControllerProvider);
    if (tasksState.tasks.isEmpty || _tailAnswerToolCallIds.isEmpty) {
      return const {};
    }
    final awaiting = <String>{};
    for (final entry in _tailAnswerToolCallIds.entries) {
      final conversationId = entry.key;
      final paused =
          _pausedCompletions.contains(conversationId) ||
          _blockedCompletions.contains(conversationId);
      final hasError = tasksState.completionErrors.containsKey(conversationId);
      if (hasAwaitingBackgroundTasksForToolCallIds(
        conversationId: conversationId,
        toolCallIds: entry.value,
        tasks: tasksState.tasks,
        completionsPaused: paused,
        hasCompletionError: hasError,
      )) {
        awaiting.add(conversationId);
      }
    }
    return awaiting.isEmpty ? const {} : Set.unmodifiable(awaiting);
  }

  Set<String> _syncAwaitingBackgroundTasks({CommandTaskState? taskState}) {
    if (!ref.mounted) return const {};
    final previous = state.awaitingBackgroundTaskConversationIds;
    final next = _computeAwaitingBackgroundTaskConversationIds(
      taskState: taskState,
    );
    if (previous.length == next.length && previous.containsAll(next)) {
      return const {};
    }
    state = state.copyWith(awaitingBackgroundTaskConversationIds: next);
    return previous.difference(next);
  }

  bool _hasPendingTaskContinuation(
    String conversationId, {
    CommandTaskState? taskState,
  }) {
    final CommandTaskState tasksState =
        taskState ?? ref.read(commandTaskControllerProvider);
    final paused =
        _pausedCompletions.contains(conversationId) ||
        _blockedCompletions.contains(conversationId);
    final hasError = tasksState.completionErrors.containsKey(conversationId);
    return hasPendingTaskContinuation(
      conversationId: conversationId,
      tasks: tasksState.tasks,
      completionsPaused: paused,
      hasCompletionError: hasError,
    );
  }

  bool _isAwaitingOrHasPendingTask(
    String conversationId, {
    CommandTaskState? taskState,
  }) {
    final CommandTaskState tasksState =
        taskState ?? ref.read(commandTaskControllerProvider);
    if (_hasPendingTaskContinuation(conversationId, taskState: tasksState)) {
      return true;
    }
    final toolIds = _tailAnswerToolCallIds[conversationId];
    if (toolIds == null || toolIds.isEmpty) return false;
    final paused =
        _pausedCompletions.contains(conversationId) ||
        _blockedCompletions.contains(conversationId);
    final hasError = tasksState.completionErrors.containsKey(conversationId);
    return hasAwaitingBackgroundTasksForToolCallIds(
      conversationId: conversationId,
      toolCallIds: toolIds,
      tasks: tasksState.tasks,
      completionsPaused: paused,
      hasCompletionError: hasError,
    );
  }

  bool _canAutoDrainQueue(String conversationId) {
    if (!ref.mounted ||
        _busyFor(conversationId) ||
        _deletingConversations.contains(conversationId) ||
        state.savingPermissionMode) {
      return false;
    }
    if (_messageQueues.hasPendingSteers(conversationId)) return true;
    if (_isAwaitingOrHasPendingTask(conversationId)) return false;
    return _messageQueues.hasAutoDequeueableMessage(conversationId);
  }

  void _syncPausedCompletionsState() {
    if (!ref.mounted) return;
    final combined = <String>{..._pausedCompletions, ..._blockedCompletions};
    final current = state.pausedCompletionConversationIds;
    if (combined.length == current.length && combined.containsAll(current)) {
      return;
    }
    state = state.copyWith(
      pausedCompletionConversationIds: Set.unmodifiable(combined),
    );
  }

  void _resumeTaskReplies(String conversationId) {
    _blockedCompletions.remove(conversationId);
    _pausedCompletions.remove(conversationId);
    _syncPausedCompletionsState();
    _syncAwaitingBackgroundTasks();
    ref
        .read(commandTaskControllerProvider.notifier)
        .reportCompletionError(conversationId, null);
  }

  void _scheduleTaskReply(String conversationId) {
    if (!_taskContinuationsInitialized ||
        !ref.mounted ||
        _busyFor(conversationId)) {
      return;
    }
    if (_blockedCompletions.contains(conversationId) ||
        _pausedCompletions.contains(conversationId)) {
      unawaited(
        ref
            .read(commandTaskControllerProvider.notifier)
            .releaseCompletionHosts(
              conversationId: conversationId,
              pending: true,
            )
            .catchError((Object _) {
              AppLogger.warning('暂停续答的宿主释放未收到回执');
            }),
      );
      return;
    }
    _completionTimers.putIfAbsent(
      conversationId,
      () => Timer(Duration.zero, () {
        _completionTimers.remove(conversationId);
        unawaited(_replyToTasks(conversationId));
      }),
    );
  }

  Future<void> _replyToTasks(String conversationId) async {
    if (!ref.mounted ||
        _busyFor(conversationId) ||
        _blockedCompletions.contains(conversationId) ||
        _pausedCompletions.contains(conversationId)) {
      return;
    }
    final tasks = ref.read(commandTaskControllerProvider.notifier);
    final pending = tasks.pendingCompletions(conversationId);
    if (pending.isEmpty) return;
    final operation = _beginOperation(conversationId);
    try {
      await ref.read(runRecoveryControllerProvider.notifier).initialize();
      _checkRecoveredConversation(conversationId);
      final repository = await ref.read(conversationRepositoryProvider.future);
      final thread = await repository.getThread(conversationId);
      if (thread == null) {
        await tasks.refresh();
        return;
      }
      final assistants = await ref.read(assistantsProvider.future);
      final assistant = resolveAssistant(
        assistants,
        boundAssistantId: thread.conversation.assistantId,
      );
      final selection = await _taskReplySelection(
        thread.conversation,
        assistant,
        pending.first,
      );
      if (!ref.mounted || operation.isCancelled) return;
      _claimOperation(operation, conversationId);
      final noticeId = generateId();
      await _startRun(
        operation: operation,
        repository: repository,
        conversationId: conversationId,
        inputMessageId: noticeId,
        selection: selection,
        assistant: assistant,
        mode: thread.conversation.permissions.mode,
        beforeDrive: (run) => tasks.deliverCompletions(
          conversationId,
          run.id,
          repository,
          messageId: noticeId,
        ),
      );
    } catch (error) {
      if (ref.mounted) {
        _blockedCompletions.add(conversationId);
        _syncPausedCompletionsState();
        tasks.reportCompletionError(
          conversationId,
          error is Failure ? error : const OperationFailure('后台任务续答失败，请重试'),
        );
      }
    } finally {
      if (ref.mounted) {
        await operation.cleanup(
          () => tasks.releaseCompletionHosts(
            conversationId: conversationId,
            pending:
                _blockedCompletions.contains(conversationId) ||
                _pausedCompletions.contains(conversationId) ||
                operation.wasCancelled,
          ),
          failureMessage: '任务续答宿主释放未收到回执',
        );
      }
      _releaseOperation(operation);
    }
  }

  Future<ChatModelSelection> _taskReplySelection(
    Conversation conversation,
    Assistant? assistant,
    CommandTask task,
  ) async {
    final profiles = await (await ref.read(
      providerProfileRepositoryProvider.future,
    )).listProfiles();
    final settings = ref.read(settingsStorageProvider);
    final origin = task.runId == null
        ? null
        : await (await ref.read(agentRunRepositoryProvider.future))
              .getById(task.runId!);
    final catalog = await ref
        .read(modelCatalogProvider.future)
        .catchError((Object _) => ModelCatalog.empty);
    for (final selected in [
      conversation.modelSelectionOverride,
      assistant?.defaultModelSelection,
      origin?.configuration.modelSelection,
    ]) {
      if (selected == null) continue;
      final profile = profiles
          .where((entry) => entry.id == selected.profileId)
          .firstOrNull;
      if (profile == null) continue;
      return describeChatModelSelection(
        profile: profile,
        model: selected.modelId,
        effort: settings.readModelReasoningEffort(
          profileId: profile.id,
          model: selected.modelId,
        ),
        catalog: catalog,
      );
    }
    if (task.runId == null && profiles.isNotEmpty) {
      final profile =
          profiles
              .where((entry) => entry.id == settings.readLastProfileId())
              .firstOrNull ??
          profiles.first;
      final modelId = profile.id == settings.readLastProfileId()
          ? settings.readLastModel() ??
                profile.defaultModel ??
                profile.enabledModels.firstOrNull?.id
          : profile.defaultModel ?? profile.enabledModels.firstOrNull?.id;
      if (modelId != null) {
        return describeChatModelSelection(
          profile: profile,
          model: modelId,
          effort: settings.readModelReasoningEffort(
            profileId: profile.id,
            model: modelId,
          ),
          catalog: catalog,
        );
      }
    }
    throw const OperationFailure('任务所属会话没有可用模型，请配置后重试续答');
  }

  /// 助手默认模型仅绑定服务商与模型本身，不持久化推理等级。
  model.ModelSelection? _stripAssistantReasoningEffort(
    model.ModelSelection? selection,
  ) {
    if (selection == null) return null;
    return selection.copyWith(reasoningEffort: ReasoningEffort.off);
  }

  void _checkRecoveredConversation(String? id) {
    final recovery = ref.read(runRecoveryControllerProvider);
    if (recovery.hasError) throw const OperationFailure('请先重试读取中断任务');
    if (id != null &&
        (recovery.value ?? []).any((entry) => entry.run.conversationId == id)) {
      throw const OperationFailure('请先继续或停止此会话的中断任务');
    }
  }

  Future<Map<String, Attachment>> _attachmentIndex(
    String conversationId,
    List<Attachment> justAdded,
  ) async {
    final repository = await ref.read(conversationRepositoryProvider.future);
    final stored = await repository.availableAttachmentsFor(conversationId);
    return {
      for (final attachment in stored) attachment.id: attachment,
      for (final attachment in justAdded) attachment.id: attachment,
    };
  }
}
