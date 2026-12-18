import 'dart:async';
import 'dart:convert';

import '../../../core/error/failure.dart';
import '../../../core/utils/id.dart';
import '../../../core/utils/logger.dart';
import '../../../data/datasources/local/artifact_storage.dart';
import '../../../data/models/agent_run.dart';
import '../../../data/models/attachment.dart';
import '../../../data/models/chat_message.dart';
import '../../../data/models/conversation_mode.dart';
import '../../../data/models/message_part.dart';
import '../../../data/models/permission_mode.dart';
import '../../../data/models/tool_call_record.dart';
import '../../../data/models/tool_policy.dart';
import '../../../data/models/tool_source.dart';
import '../../../data/repositories/agent_run_repository.dart';
import '../../../data/repositories/conversation_repository.dart';
import '../../../data/repositories/model_request_repository.dart';
import '../../../data/repositories/queued_message_repository.dart';
import '../../../data/repositories/workspace_repository.dart';
import '../../execution/execution_controller.dart';
import '../../execution/execution_api.g.dart';
import '../../execution/message_notification_formatter.dart';
import '../../execution/task_activity.dart';
import '../../memory/memory_tools.dart';
import '../../tools/agent_loop.dart';
import '../../tools/ask_question_models.dart';
import '../../tools/tool.dart';
import '../../tools/tool_executor.dart';
import '../../tools/tool_permission_policy.dart';
import '../../tools/tool_presentation.dart';
import '../../tools/tool_result_projection.dart';
import '../../writing_block/writing_block_session.dart';
import '../chat_message_queue.dart';
import '../chat_model_selection.dart';
import '../chat_operation.dart';
import '../in_flight_interjection.dart';
import '../context/awareness/context_query_builder.dart';
import '../context/chat_context_coordinator.dart';
import '../context/context_configuration.dart';
import '../context/history_resolver.dart';
import '../context/run_dynamic_context_session.dart';
import 'chat_run_update.dart';
import 'chat_tool_runtime.dart';
import 'model_turn_runner.dart';

/// 一次驱动的唯一循环宿主；运行位置和终态只在这里推进。
class ChatRunDriver implements AgentLoopHost {
  ChatRunDriver({
    required this._run,
    required this._selection,
    required this._operation,
    required ConversationRepository conversations,
    required this._runs,
    required this._requests,
    required this._storage,
    required ChatToolRuntimeFactory tools,
    required ModelTurnRunnerFactory models,
    required this._contexts,
    required this._execution,
    required this._observe,
    required this._runStarted,
    required this._refreshRecovery,
    required this._sendFromPanel,
    this.darkTheme,
    this._hasPendingSteering,
    this._takePendingSteers,
    this._onSteersSettled,
    this._queuedMessages,
    this._onMemoryMutated,
  }) : _permissionMode = _run.configuration.mode,
       _repository = conversations,
       _toolFactory = tools,
       _modelFactory = models;

  AgentRun _run;
  PermissionMode _permissionMode;
  Future<void> _modeSync = Future.value();
  final ChatModelSelection _selection;
  final ChatOperation _operation;
  final ConversationRepository _repository;
  final AgentRunRepository _runs;
  final ModelRequestRepository _requests;
  final ArtifactStorage _storage;
  final ChatToolRuntimeFactory _toolFactory;
  final ModelTurnRunnerFactory _modelFactory;
  final ChatContextCoordinator _contexts;
  final ExecutionController _execution;
  final ChatRunObserver _observe;
  final void Function(String) _runStarted;
  final Future<void> Function() _refreshRecovery;
  final Future<void> Function(String, String, String, RunCancellation)
  _sendFromPanel;
  final bool? darkTheme;
  final bool Function()? _hasPendingSteering;
  final List<QueuedChatMessage> Function()? _takePendingSteers;
  final void Function(
    List<QueuedChatMessage> consumed,
    List<QueuedChatMessage> failed,
  )?
  _onSteersSettled;
  final QueuedMessageRepository? _queuedMessages;
  final void Function(MemoryMutationEvent event)? _onMemoryMutated;
  ChatToolRuntime? _tools;
  ModelTurnRunner? _models;
  String? _turnTailId;
  RunFinishReason? _turnFailure;
  String? _lastTurnErrorText;
  String? _conversationTitle;
  TaskPanelTerminalState _terminalState = TaskPanelTerminalState.completed;
  String? _failureTitle;
  String? _failureDetail;
  bool _closed = false;
  Map<String, Attachment> _attachments = const {};
  final RunDynamicContextSession _dynamicContextSession =
      RunDynamicContextSession();
  RunCancellation get _cancellation => _operation.beginCancellation();
  @override
  bool get isCancelled => _cancellation.isCancelled;

  Map<String, ToolPolicy> _policiesForMode(PermissionMode mode) {
    final current = _run.configuration.toolPolicies;
    final tools = _tools;
    if (tools == null) return current;
    final policies = <String, ToolPolicy>{
      for (final entry in current.entries)
        if (entry.value == ToolPolicy.deny) entry.key: ToolPolicy.deny,
    };
    for (final tool in tools.registry.tools) {
      if (current[tool.policyKey] != ToolPolicy.deny &&
          _run.configuration.enabledTools.contains(tool.name)) {
        policies[tool.policyKey] = policyForMode(mode, tool);
      }
    }
    for (final snapshot in _run.configuration.toolSnapshots) {
      if (snapshot.source.kind == ToolSourceKind.mcp &&
          current[snapshot.name] != ToolPolicy.deny &&
          _run.configuration.enabledTools.contains(snapshot.name)) {
        policies[snapshot.name] = mode == PermissionMode.basic
            ? ToolPolicy.ask
            : ToolPolicy.allow;
      }
    }
    return policies;
  }

  /// 运行中途切换权限模式：立即更新执行器，再串行落库并复检待确认项。
  Future<void> setPermissionMode(PermissionMode mode) {
    if (_closed) return Future.value();
    _permissionMode = mode;
    // 同步更新执行器，确保紧随其后的派发在异步落库前也按新模式判定。
    _tools?.executor.updatePermissionModeSync(mode);
    final task = _modeSync.catchError((Object _) {}).then((_) async {
      if (_closed) return;
      final target = _permissionMode;
      final policies = _policiesForMode(target);
      _run = _run.copyWith(
        configuration: _run.configuration.copyWith(
          mode: target,
          toolPolicies: policies,
        ),
      );
      final updated = await _runs.updatePermissionMode(
        _run.id,
        target,
        toolPolicies: policies,
      );
      if (updated != null && !_closed && _permissionMode == target) {
        _run = updated;
      }
      if (!_closed && _permissionMode == target) {
        await _tools?.executor.setPermissionMode(target);
        await _tools?.subagentRunner?.onParentPermissionModeChanged(
          target,
          parentPolicies: policies,
        );
      }
    });
    _modeSync = task;
    return task;
  }

  /// 立即跳过当前模型轮自动重试的剩余退避等待。
  void retryNow() {
    if (_closed || isCancelled) return;
    _models?.retryNow();
  }

  /// 收到用户引导消息：软打断正在进行的模型流/重试退避，并解除待确认、提问或人工接管阻塞。
  void notifySteer() {
    if (_closed || isCancelled) return;
    _models?.interruptForSteer();
    _execution.interruptPendingUserInteraction(_run.id);
  }

  void stop() {
    if (_closed) return;
    _operation.cancel();
    _tools?.subagentRunner?.cancelActiveChild();
    _models?.stop();
  }

  void _checkPanelCancellation(RunCancellation? cancellation) {
    if (cancellation?.isCancelled == true) {
      throw const CancelledFailure('悬浮面板发送已取消');
    }
  }

  Future<void> run({
    bool resuming = false,
    RunCancellation? panelCancellation,
    void Function()? onPanelAccepted,
  }) async {
    final run = _run;
    _operation.bindRun(run.id);
    _operation.beginCancellation();
    WorkspaceLease? resumedWorkspace;
    try {
      _tools = await _toolFactory.create(
        run: run,
        selection: _selection,
        execution: _execution,
        cancellation: _cancellation,
        confirm: _confirmToolCall,
        waitForUser: _waitForUser,
        askQuestion: _askQuestion,
        requestMcpSecrets: _execution.requestSecretInput,
        onConfirmationRelaxed: _execution.approvePending,
        onMemoryMutated: (event) {
          _dynamicContextSession.recordMemoryMutation(event);
          _onMemoryMutated?.call(event);
        },
      );
      if (_permissionMode != _run.configuration.mode) {
        _tools!.executor.updatePermissionModeSync(_permissionMode);
      }
      _models = _modelFactory.create(
        run: run,
        selection: _selection,
        tools: _tools!,
        cancellation: _cancellation,
        observe: _observe,
        execution: _execution,
        hasPendingSteering: _hasPendingSteering,
        dynamicSession: _dynamicContextSession,
        onRetryFailure: (errorText) {
          _lastTurnErrorText = errorText;
          unawaited(_notifyBackgroundRetryFailure(errorText));
        },
      );
      _runStarted(run.id);
      _tools!.listenStops(stop);
      final binding = run.configuration.workspace;
      if (resuming && binding != null) {
        resumedWorkspace = await _tools!.workspaces!.acquire(
          binding.id,
          expected: binding,
        );
      }
      String? taskTitle;
      try {
        final initialThread = await _repository.getThread(run.conversationId);
        _conversationTitle = initialThread?.conversation.title;
        final branch = initialThread?.branch;
        var inputMessage = branch
            ?.where((m) => m.id == run.inputMessageId)
            .firstOrNull;
        // 从工具结果或后台任务续答锚点重试时，悬浮窗标题仍优先取最近的用户指令。
        if (branch != null &&
            (inputMessage == null || inputMessage.role != ChatRole.user)) {
          final lastUserIdx = branch.lastIndexWhere(
            (m) => m.role == ChatRole.user,
          );
          if (lastUserIdx >= 0) inputMessage = branch[lastUserIdx];
        }
        final text = inputMessage?.parts
            .whereType<TextPart>()
            .map((part) => part.text.trim())
            .where((line) => line.isNotEmpty)
            .join(' ');
        if (text != null && text.isNotEmpty) {
          taskTitle = panelSingleLine(text, limit: 120);
        }
      } on Object {
        // 标题提取仅用于悬浮窗展示，不影响主流程。
      }
      _execution.beginRun(
        run.id,
        stop: stop,
        conversationId: run.conversationId,
        isAgentMode:
            run.configuration.conversationMode == ConversationMode.agent,
        conversationTitle: _conversationTitle,
        scope: run.configuration.executionScope,
        darkTheme: darkTheme,
        taskTitle: taskTitle,
        startedAtMs: run.createdAt.millisecondsSinceEpoch,
        onPanelMessage: (text, cancellation) =>
            _sendFromPanel(run.id, run.conversationId, text, cancellation),
      );
      await _execution.ensureBackgroundHost(run.id);
      await _tools?.tasks?.releaseCompletionHosts(
        conversationId: run.conversationId,
      );
      _attachments = await _contexts.attachments(run.conversationId);
      _observe(ChatRunStarted(run.id, run.conversationId, _attachments));
      if (onPanelAccepted != null) {
        if (panelCancellation?.isCancelled == true) _execution.stopRun(run.id);
        _checkPanelCancellation(panelCancellation);
        unawaited(
          panelCancellation!.whenCancelled.then((_) {
            if (!_closed && !_operation.runFinished) _execution.stopRun(run.id);
          }),
        );
        await _execution.ensureDeviceHost(run.id);
        _checkPanelCancellation(panelCancellation);
        onPanelAccepted();
      }
      if (!isCancelled) {
        final latestThread = await _repository.getThread(run.conversationId);
        if (latestThread == null) throw const OperationFailure('会话已不存在');
        final persistedMode = latestThread.conversation.permissions.mode;
        if (persistedMode != _permissionMode) {
          await setPermissionMode(persistedMode);
        } else {
          await _modeSync.catchError((Object _) {});
        }
      }
      if (resuming && !await _restorePendingTools()) return;
      if (!isCancelled) {
        await _modeSync.catchError((Object _) {});
        final thread = await _repository.getThread(run.conversationId);
        if (thread == null) throw const OperationFailure('会话已不存在');
        final emitted = emittedRuntimeSections(thread.branch);
        final changed = RuntimeContextPart.changes(
          thread.branch
              .where((message) => message.role == ChatRole.system)
              .expand((message) => message.parts),
          contextRuntimeParts(
            _run.configuration,
            previouslyEmittedSections: emitted,
          ),
        );
        if (changed.isNotEmpty && !isCancelled) {
          final message = ChatMessage(
            id: generateId(),
            conversationId: run.conversationId,
            parentId: thread.currentMessageId,
            runId: run.id,
            role: ChatRole.system,
            parts: changed,
            createdAt: DateTime.now(),
          );
          await _repository.appendMessage(message);
          _turnTailId = message.id;
        }
      }
      await AgentLoop(
        this,
        maxTurns: run.maxTurns == 0 ? null : run.maxTurns - run.turnCount,
        continueAfterAnswer: () async =>
            (_hasPendingSteering?.call() ?? false) ||
            (_tools?.tasks?.pendingCompletions(run.conversationId).isNotEmpty ??
                false),
        hasPendingSteering: _hasPendingSteering,
        skipTool: _skipToolForSteer,
      ).run();
    } on StorageFailure {
      await _operation.cleanup(
        () => _requests.interruptPending(
          runId: run.id,
          errorCode: 'storageError',
        ),
        failureMessage: '存储故障后的请求终态未能保存',
      );
      await _operation.cleanup(
        () => _finishRun(RunStatus.failed, RunFinishReason.storageError),
        failureMessage: '运行终态未能保存，启动时需核对',
      );
      rethrow;
    } on Failure catch (failure) {
      if (!isCancelled) {
        _failureTitle ??= '任务已中断';
        _failureDetail ??= failure.userMessage;
      }
      await _finishUnexpectedRun();
      rethrow;
    } catch (error, stackTrace) {
      AppLogger.error('运行异常：${error.runtimeType}', null, stackTrace);
      if (!isCancelled) {
        _failureTitle ??= '任务已中断';
        _failureDetail ??= '执行过程中发生异常，已完成的步骤结果保留。回到相月可重试。';
      }
      await _finishUnexpectedRun();
      throw UnknownFailure('运行执行失败', cause: error);
    } finally {
      _closed = true;
      _operation.closeCancellation();
      await _operation.cleanup(
        () async => _models?.close(_operation),
        failureMessage: '模型运行资源未能完整关闭',
      );
      await _operation.cleanup(
        () async => _tools?.close(_operation),
        failureMessage: '工具运行资源未能完整关闭',
      );
      await _operation.cleanup(
        () => resumedWorkspace?.close(),
        failureMessage: '恢复运行的工作区租约未能释放',
      );
      try {
        await _notifyTerminalIfNeeded();
      } on Object {
        AppLogger.warning('后台消息通知推送失败');
      }
      await _operation.cleanup(
        () => _execution.endRun(
          run.id,
          terminalState: _terminalState,
          failureTitle: _failureTitle,
          failureDetail: _failureDetail,
        ),
        failureMessage: 'Android 任务服务未确认结束',
      );
      await _operation.cleanup(
        () => _requests.interruptPending(runId: run.id),
        failureMessage: '请求终态未能保存，启动时需核对',
      );
      await _operation.cleanup(_refreshRecovery, failureMessage: '中断任务索引未能刷新');
      _models = null;
      _tools = null;
      _attachments = const {};
    }
  }

  Future<void> _notifyBackgroundRetryFailure(String errorText) async {
    if (_closed || isCancelled) return;
    try {
      final thread = await _repository.getThread(_run.conversationId);
      if (_closed || isCancelled) return;
      final title = MessageNotificationFormatter.conversationTitle(
        thread?.conversation.title ?? _conversationTitle,
      );
      final body = MessageNotificationFormatter.failureBody(
        errorText,
        retrying: true,
      );
      await _execution.notifyMessageEvent(
        runId: _run.id,
        conversationId: _run.conversationId,
        title: title,
        body: body,
        kind: MessageNotificationKind.retrying,
      );
    } on Object {
      AppLogger.warning('后台重试失败通知推送异常');
    }
  }

  Future<void> _notifyTerminalIfNeeded() async {
    if (_terminalState == TaskPanelTerminalState.stopped) return;
    ConversationThread? thread;
    try {
      thread = await _repository.getThread(_run.conversationId);
    } on Object {
      // 存储异常时回退运行期缓存标题。
    }
    final title = MessageNotificationFormatter.conversationTitle(
      thread?.conversation.title ?? _conversationTitle,
    );
    if (_terminalState == TaskPanelTerminalState.completed) {
      final lastAssistant = thread?.branch
          .where((m) => m.runId == _run.id && m.role == ChatRole.assistant)
          .lastOrNull;
      final rawReply = lastAssistant?.parts
          .whereType<TextPart>()
          .map((part) => part.text)
          .where((text) => text.trim().isNotEmpty)
          .join('\n');
      final body = MessageNotificationFormatter.twoLinePreview(
        rawReply ?? '',
        fallback: MessageNotificationFormatter.completedFallback,
      );
      await _execution.completeLiveIslandRun(
        _run.id,
        title: title,
        summaryBody: rawReply ?? '',
      );
      await _execution.notifyMessageEvent(
        runId: _run.id,
        conversationId: _run.conversationId,
        title: title,
        body: body,
        kind: MessageNotificationKind.completed,
      );
      return;
    }
    final reason = _lastTurnErrorText ?? _failureDetail ?? _failureTitle;
    final body = MessageNotificationFormatter.failureBody(
      reason,
      retrying: false,
    );
    await _execution.notifyMessageEvent(
      runId: _run.id,
      conversationId: _run.conversationId,
      title: title,
      body: body,
      kind: MessageNotificationKind.failed,
    );
  }

  Future<void> _finishUnexpectedRun() async {
    try {
      await _finishRun(
        isCancelled ? RunStatus.stopped : RunStatus.failed,
        isCancelled
            ? RunFinishReason.cancelled
            : RunFinishReason.executionError,
      );
    } on Object {
      AppLogger.error('运行终态未能保存，启动时需核对');
    }
  }

  @override
  Future<StreamedTurn> streamTurn() async {
    var thread = await _repository.getThread(_run.conversationId);
    if (thread == null) throw const UnknownFailure('会话不存在或已删除');
    final initialNotice =
        _run.turnCount == 0 &&
        thread.branch.any(
          (message) =>
              message.id == _run.inputMessageId &&
              message.parts.whereType<RuntimeContextPart>().any(
                (part) => part.section == 'task_completion',
              ),
        );
    if (!initialNotice &&
        await _tools?.tasks?.deliverCompletions(
              _run.conversationId,
              _run.id,
              _repository,
            ) ==
            true) {
      thread = await _repository.getThread(_run.conversationId);
      if (thread == null) throw const OperationFailure('会话已不存在');
    }
    await _tools?.tasks?.releaseCompletionHosts(
      conversationId: _run.conversationId,
    );
    if (await _deliverPendingSteers(
      thread.currentMessageId,
      previousBranch: thread.branch,
    )) {
      thread = await _repository.getThread(_run.conversationId);
      if (thread == null) throw const OperationFailure('会话已不存在');
    }
    final emittedBeforeTasks = emittedRuntimeSections(thread.branch);
    final tasks = await _tools!.taskContext(
      includeEmpty: emittedBeforeTasks.contains('tasks'),
    );
    if (tasks != null) {
      final changed = RuntimeContextPart.changes(
        thread.branch
            .where((message) => message.role == ChatRole.system)
            .expand((message) => message.parts),
        [
          RuntimeContextPart(
            section: 'tasks',
            text:
                '<phase_runtime_context section="tasks">\n$tasks\n</phase_runtime_context>',
          ),
        ],
      );
      if (changed.isNotEmpty) {
        _cancellation.throwIfCancelled();
        final message = ChatMessage(
          id: generateId(),
          conversationId: _run.conversationId,
          parentId: thread.currentMessageId,
          runId: _run.id,
          role: ChatRole.system,
          parts: changed,
          createdAt: DateTime.now(),
        );
        await _repository.appendMessage(message);
        _turnTailId = message.id;
        thread = await _repository.getThread(_run.conversationId);
        if (thread == null) throw const OperationFailure('会话已不存在');
      }
    }
    await _modeSync.catchError((Object _) {});
    final refreshedRun = await _tools?.refreshExtensionsIfNeeded(
      _run,
      _permissionMode,
      cancellation: _cancellation,
    );
    if (refreshedRun != null) {
      _run = await _runs.updateConfiguration(
        _run.id,
        refreshedRun.configuration,
      );
      _models?.updateRun(_run);
      _tools?.subagentRunner?.syncParentRun(_run);
    }
    final emittedNow = emittedRuntimeSections(thread.branch);
    final hasTools =
        _run.configuration.supportsTools &&
        _run.configuration.exposedTools.isNotEmpty;
    final runtimeChanges = RuntimeContextPart.changes(
      thread.branch
          .where((message) => message.role == ChatRole.system)
          .expand((message) => message.parts),
      [
        if (hasTools) permissionRuntimeContextPart(_permissionMode),
        if (refreshedRun != null)
          ...contextRuntimeParts(
            _run.configuration,
            previouslyEmittedSections: emittedNow,
          ).where(
            (part) =>
                part.section == 'skills' ||
                part.section == 'tools' ||
                part.section == 'environment',
          ),
      ],
    );
    if (runtimeChanges.isNotEmpty) {
      _cancellation.throwIfCancelled();
      final message = ChatMessage(
        id: generateId(),
        conversationId: _run.conversationId,
        parentId: thread.currentMessageId,
        runId: _run.id,
        role: ChatRole.system,
        parts: runtimeChanges,
        createdAt: DateTime.now(),
      );
      await _repository.appendMessage(message);
      _turnTailId = message.id;
      thread = await _repository.getThread(_run.conversationId);
      if (thread == null) throw const OperationFailure('会话已不存在');
    }
    _run = await _runs.beginTurn(_run.id);
    _tools?.subagentRunner?.syncParentRun(_run);
    final messages = await _contexts.resolve(
      messages: thread.branch,
      attachments: _attachments,
      selection: _selection,
      registry: _tools!.registry,
    );
    try {
      final result = await _models!.runTurn(
        logicalTurn: _run.turnCount,
        messages: messages,
        parentId: thread.currentMessageId,
        attachments: _attachments,
      );
      _turnFailure = result.failure;
      _lastTurnErrorText = _models!.lastSafeErrorText;
      return result.turn;
    } finally {
      // 请求或写入异常也保留已创建的响应位置；空占位撤回时回退到前驱节点。
      _turnTailId = _models!.tailId ?? _turnTailId;
    }
  }

  /// 将等待中的用户引导消息落库到当前分支末尾，使其立刻进入下一轮模型上下文。
  Future<bool> _deliverPendingSteers(
    String? currentTailId, {
    List<ChatMessage> previousBranch = const [],
  }) async {
    if (isCancelled) return false;
    final steers = _takePendingSteers?.call() ?? const [];
    if (steers.isEmpty) return false;
    var parentId = currentTailId;
    var attachmentsChanged = false;
    var delivered = false;
    final consumedSteers = <QueuedChatMessage>[];
    final failedSteers = <QueuedChatMessage>[];
    try {
      for (final steer in steers) {
        final trimmed = steer.text.trim();
        if (trimmed.isEmpty && steer.attachments.isEmpty) {
          consumedSteers.add(steer);
          continue;
        }
        try {
          final claimed = [
            for (final attachment in steer.attachments)
              attachment.withConversation(_run.conversationId),
          ];
          for (final attachment in claimed) {
            await _repository.saveAttachment(attachment);
            if (attachment.isDocument) {
              await _repository.updateAttachmentExtraction(
                attachment.id,
                extractedTextPath: attachment.extractedTextPath,
                error: attachment.extractionError,
              );
            }
            attachmentsChanged = true;
          }
          final parts = <MessagePart>[
            for (final attachment in claimed)
              if (attachment.isImage)
                ImagePart(attachmentId: attachment.id)
              else
                DocumentPart(attachmentId: attachment.id),
            if (trimmed.isNotEmpty) TextPart(text: trimmed),
            if (steer.frozenDraftSnapshot != null)
              WritingBlockSessionController.buildSnapshotEventPart(
                steer.frozenDraftSnapshot!,
              ),
          ];
          if (_queuedMessages != null) {
            final consumed = await _queuedMessages.consumeAndPersistMessageTx(
              queued: steer,
              parentId: parentId,
              parts: parts,
              runId: _run.id,
            );
            parentId = consumed.message.id;
            _turnTailId = consumed.message.id;
            consumedSteers.add(steer);
            if (consumed.inserted) {
              delivered = true;
            }
          } else {
            final userMessage = ChatMessage(
              id: steer.id,
              conversationId: _run.conversationId,
              parentId: parentId,
              role: ChatRole.user,
              status: MessageStatus.completed,
              parts: parts,
              createdAt: DateTime.now(),
            );
            await _repository.appendMessage(userMessage);
            await _runs.updateCurrentMessage(_run.id, userMessage.id);
            parentId = userMessage.id;
            _turnTailId = userMessage.id;
            consumedSteers.add(steer);
            delivered = true;
          }
        } on Object {
          // 消费失败（例如分支不匹配或存储异常）时不丢弃未投递条目，交由上层恢复并暂停队列。
          failedSteers.add(steer);
          AppLogger.warning('运行中引导消息消费失败，已退回队列保留');
        }
      }
    } finally {
      _onSteersSettled?.call(consumedSteers, failedSteers);
    }
    if (delivered) {
      // 插话识别到目标/话题切换、自指身份问句或跨会话回忆时，主动失效冻结快照以便下轮重锚定重检。
      final steerText = consumedSteers
          .map((s) => s.text.trim())
          .where((t) => t.isNotEmpty)
          .join('\n');
      if (steerText.isNotEmpty &&
          !_pureSteerContinuePattern.hasMatch(steerText)) {
        final queryPlan = buildContextQueryPlan(
          currentInput: steerText,
          recentMessages: previousBranch,
        );
        if (queryPlan.hasTopicShift ||
            queryPlan.isSelfInfoQuery ||
            queryPlan.explicitRecallCue) {
          _dynamicContextSession.invalidateForTopicShift();
        }
      }

      // 附带一次性轻量插话上下文标记，协助模型在执行边界自然承接补充/修改/临时插话/换目标。
      final hintMsg = ChatMessage(
        id: generateId(),
        conversationId: _run.conversationId,
        parentId: parentId,
        runId: _run.id,
        role: ChatRole.system,
        status: MessageStatus.completed,
        parts: [
          RuntimeContextPart(
            section: 'interjection',
            text: InFlightInterjectionRouter.buildRuntimeHint(steers),
          ),
        ],
        createdAt: DateTime.now(),
      );
      await _repository.appendMessage(hintMsg);
      _turnTailId = hintMsg.id;
    }
    if (attachmentsChanged) {
      _attachments = await _contexts.attachments(_run.conversationId);
      _observe(
        ChatAttachmentsChanged(_run.id, _run.conversationId, _attachments),
      );
    }
    return delivered;
  }

  /// 收到引导消息后跳过同批次剩余未执行工具，写入取消记录与闭合结果消息。
  Future<void> _skipToolForSteer(ToolCall call, StreamedTurn turn) async {
    final recordId = call.recordId;
    if (recordId == null) return;
    final cancelled = await _tools!.executor.toolCalls.markCancelled(
      recordId,
      result: '因用户发送了新的引导消息，本次调用已跳过。',
    );
    final label = ToolPresentation.recordLabel(cancelled);
    final previousActivity = _execution.activityFor(_run.id);
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    _execution.updateActivity(
      _run.id,
      previousActivity.upsertStep(
        TaskStep(
          id: 'tool/${cancelled.id}',
          kind: TaskPanelStepKind.tool,
          label: ToolPresentation.toolLabel(cancelled.toolName),
          toolName: cancelled.toolName,
          detail: cancelled.target ?? label,
          status: TaskPanelStepStatus.cancelled,
          startedAtMs: nowMs,
          durationMs: 0,
        ),
        countAsStep: true,
      ),
    );
    final content = toolResultText(cancelled);
    final message = ChatMessage(
      id: generateId(),
      conversationId: _run.conversationId,
      parentId: _turnTailId ?? turn.messageId,
      runId: _run.id,
      role: ChatRole.tool,
      status: MessageStatus.completed,
      parts: [
        ToolResultPart(toolCallId: cancelled.id),
        TextPart(text: content),
      ],
      createdAt: DateTime.now(),
    );
    await _repository.saveToolResult(
      toolCallId: cancelled.id,
      message: message,
    );
    _turnTailId = message.id;
    await _refreshRunningContext();
  }

  Future<Map<String, ToolCallRecord>> _recordsFor(List<ChatMessage> messages) =>
      historyRecords(_repository, messages);

  Future<void> _refreshRunningContext() => _contexts.refreshForRun(
    run: _run,
    selection: _selection,
    registry: _tools!.registry,
    tools: _tools!.definitions,
    attachments: _attachments,
    cancellation: _cancellation,
    observe: _observe,
    dynamicSession: _dynamicContextSession,
  );
  Future<bool> _restorePendingTools() async {
    final run = _run;
    final thread = await _repository.getThread(run.conversationId);
    if (thread == null) throw const OperationFailure('会话已不存在');
    _run = await _runs.resume(run.id);
    _tools?.subagentRunner?.syncParentRun(_run);
    _turnTailId = thread.currentMessageId;
    final records = await _recordsFor(thread.branch);
    for (final message in thread.branch.where(
      (m) => m.runId == run.id && m.role == ChatRole.assistant,
    )) {
      final turn = StreamedTurn(
        messageId: message.id,
        parts: message.parts,
        toolCalls: const [],
      );
      for (final part in message.parts.whereType<ToolCallPart>()) {
        final record = records[part.toolCallId];
        if (record == null) throw const OperationFailure('中断任务的工具记录不完整');
        if (record.resultMessageId != null) continue;
        final providerCallId = record.providerCallId;
        if (providerCallId == null) {
          throw const OperationFailure('中断调用缺少协议标识，无法继续');
        }
        if (isCancelled) {
          await finish(AgentFinishReason.cancelled);
          return false;
        }
        await executeTool(
          ToolCall(
            callId: providerCallId,
            toolName: record.toolName,
            arguments: record.arguments,
            providerData: record.providerData,
            recordId: record.id,
          ),
          turn,
        );
      }
    }
    return true;
  }

  /// 执行一次工具调用：记录 → 结果消息 → 结果进入下一轮上下文。
  @override
  Future<ExecutedTool> executeTool(ToolCall call, StreamedTurn turn) async {
    final run = _run;
    final cancellation = _cancellation;
    final repository = _repository;

    if (call.recordId == null) throw const OperationFailure('调用尚未持久化，不能执行');
    final channel = _tools!.channelFor(call.toolName, call.arguments);
    final executed = await _tools!.executor.execute(
      ToolExecutionRequest(
        runId: run.id,
        assistantMessageId: turn.messageId,
        toolName: call.toolName,
        arguments: call.arguments,
        channel: channel,
        conversationId: run.conversationId,
        attachments: await _storage.attachments(run.conversationId),
        workspaceDirectory: run.configuration.workspace?.rootPath ?? '',
        fileAccess: run.configuration.workspace == null
            ? null
            : _tools!.workspaces!.files(run.configuration.workspace!),
        storage: _storage,
        enabledTools: run.configuration.enabledTools,
        toolPolicies: _policiesForMode(_permissionMode),
        providerCallId: call.callId,
        providerData: call.providerData,
        recordId: call.recordId,
        remainingContextBudgetBytes: _models?.lastRemainingContextBudgetBytes,
        isRemoteSshWorkspace: run.configuration.workspace?.sshProfileId != null,
      ),
      cancellation,
      onProgress: (message) {
        if (cancellation.isCancelled) return;
        _execution.updateActivity(
          run.id,
          _execution
              .activityFor(run.id)
              .upsert(
                TaskMessage(
                  id: 'tool/${call.recordId}',
                  kind: TaskPanelMessageKind.tool,
                  label: call.toolName == 'task_output'
                      ? ((call.arguments['waitMs'] as num? ?? 0) > 0
                            ? '正在等待后台任务'
                            : '后台任务完成')
                      : (call.toolName == 'shell' &&
                                (call.arguments['yieldMs'] as num? ?? 0) > 0
                            ? '正在等待后台任务'
                            : '正在${ToolPresentation.toolLabel(call.toolName)}'),
                  text:
                      '${toolActivity(_tools!.registry.byName(call.toolName)!, call.arguments)}\n${panelExcerpt(message, limit: 160)}',
                ),
              ),
        );
      },
    );
    final record = executed.record;
    final label = ToolPresentation.recordLabel(record);
    final status = switch (record.status) {
      ToolCallStatus.succeeded =>
        record.toolName == 'task_output'
            ? label
            : '执行了${(record.toolName == 'shell') ? '命令' : label}',
      ToolCallStatus.rejected => '已拒绝$label',
      ToolCallStatus.cancelled => '已取消$label',
      _ => '$label失败',
    };
    final previousActivity = _execution.activityFor(run.id);
    final existingStep = previousActivity.steps
        .where((step) => step.id == 'tool/${record.id}')
        .firstOrNull;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final stepStartedMs =
        existingStep?.startedAtMs ?? record.createdAt.millisecondsSinceEpoch;
    final durationMs = (nowMs - stepStartedMs).clamp(0, 3600000);
    final stepStatus = switch (record.status) {
      ToolCallStatus.succeeded => TaskPanelStepStatus.succeeded,
      ToolCallStatus.rejected => TaskPanelStepStatus.rejected,
      ToolCallStatus.cancelled => TaskPanelStepStatus.cancelled,
      _ => TaskPanelStepStatus.failed,
    };
    String? detectedPackage = record.arguments['packageName'] as String?;
    String? stepDetail = existingStep?.detail;
    String? screenshotResolution;
    String? failReason;
    if (record.result case final rawResult? when rawResult.startsWith('{')) {
      try {
        final decoded = jsonDecode(rawResult);
        if (decoded is Map) {
          detectedPackage ??=
              (decoded['foregroundPackageName'] as String?) ??
              (decoded['packageName'] as String?);
          final shot = decoded['screenshot'];
          if (shot is Map) {
            final w = shot['imageWidth'];
            final h = shot['imageHeight'];
            if (w is num && h is num) {
              screenshotResolution = '${w.round()}×${h.round()}';
            }
          }
          final reason = decoded['reason'];
          if (reason is String && reason.trim().isNotEmpty) {
            failReason = panelSingleLine(reason, limit: 48);
          }
        }
      } on Object {
        // 非结构化结果回退既有摘要。
      }
    }
    if (record.toolName == 'capture_screen' &&
        record.status == ToolCallStatus.succeeded) {
      stepDetail = screenshotResolution == null
          ? '整屏'
          : '整屏 · $screenshotResolution';
    } else if (record.status == ToolCallStatus.failed && failReason != null) {
      stepDetail = failReason;
    } else if (stepDetail == null || stepDetail.isEmpty) {
      final registeredTool = _tools?.registry.byName(record.toolName);
      stepDetail = registeredTool != null
          ? toolStepDetail(registeredTool, record.arguments)
          : (record.target ?? label);
    }
    final isCaptureSuccess =
        record.status == ToolCallStatus.succeeded &&
        (record.toolName == 'capture_screen' ||
            (record.toolName == 'perform_gestures' &&
                record.artifacts.isNotEmpty));
    _execution.updateActivity(
      run.id,
      previousActivity
          .copyWith(
            phase: TaskPanelPhase.waitingModel,
            status: status,
            lastToolStatus: status,
            targetPackageName: detectedPackage,
            observingCapture: isCaptureSuccess,
          )
          .upsert(
            TaskMessage(
              id: 'tool/${record.id}',
              kind: TaskPanelMessageKind.tool,
              label: status,
              text:
                  previousActivity.messages
                      .where((entry) => entry.id == 'tool/${record.id}')
                      .firstOrNull
                      ?.text ??
                  (record.target ?? label),
            ),
          )
          .upsertStep(
            TaskStep(
              id: 'tool/${record.id}',
              kind: TaskPanelStepKind.tool,
              label: ToolPresentation.toolLabel(record.toolName),
              toolName: record.toolName,
              detail: stepDetail,
              status: stepStatus,
              startedAtMs: stepStartedMs,
              durationMs: durationMs,
              hasScreenshot:
                  isCaptureSuccess ||
                  (record.toolName == 'perform_gestures' &&
                      record.status == ToolCallStatus.succeeded &&
                      record.artifacts.isNotEmpty),
            ),
            countAsStep: true,
          ),
    );
    if (record.status == ToolCallStatus.succeeded ||
        record.artifacts.isNotEmpty) {
      await _registerArtifacts(
        run.conversationId,
        toolReported: record.artifacts.isNotEmpty,
      );
    }

    final content = toolResultText(record);
    // 结果消息接在本轮末尾之后：多个结果按执行顺序串成同一条分支。
    final message = ChatMessage(
      id: generateId(),
      conversationId: run.conversationId,
      parentId: _turnTailId ?? turn.messageId,
      runId: run.id,
      role: ChatRole.tool,
      status: MessageStatus.completed,
      parts: [
        ToolResultPart(toolCallId: record.id),
        TextPart(text: content),
      ],
      createdAt: DateTime.now(),
    );
    // 结果记录与结果消息在同一事务提交（design 第五部分 §3.3）。
    final saved = await repository.saveToolResult(
      toolCallId: record.id,
      message: message,
    );
    _turnTailId = message.id;
    await _refreshRunningContext();
    return ExecutedTool(
      callId: call.callId,
      content: content,
      isError: saved.status != ToolCallStatus.succeeded,
      record: saved,
      messageId: message.id,
    );
  }

  /// 本轮工具结果已回填：记录分支位置并清空待处理调用。
  @override
  Future<void> finishTurn(StreamedTurn turn) async {
    final run = _run;
    final currentId =
        _turnTailId ??
        (turn.messageId.isNotEmpty
            ? turn.messageId
            : run.currentMessageId ?? run.inputMessageId);
    _run = await _runs.finishTurn(run.id, currentMessageId: currentId);
    _tools?.subagentRunner?.syncParentRun(_run);
  }

  /// 运行终态：按原因写状态与结束原因（design 第二部分 §4）。
  @override
  Future<void> finish(AgentFinishReason reason) async {
    final run = _run;
    if (_operation.runFinished) return;
    if (reason == AgentFinishReason.turnLimit) {
      // 工具结果不展示为正文；仅保存运行失败会看起来像模型正常完成。
      final message = ChatMessage(
        id: generateId(),
        conversationId: run.conversationId,
        parentId: _turnTailId ?? run.currentMessageId ?? run.inputMessageId,
        runId: run.id,
        role: ChatRole.system,
        status: MessageStatus.failed,
        parts: [
          TextPart(
            text:
                '应用已达到本次运行的 ${run.maxTurns} 轮上限，任务已停止。'
                '已执行的工具结果已保留，可发送“继续”接着处理。',
          ),
        ],
        createdAt: DateTime.now(),
      );
      await _repository.appendMessage(message);
      _turnTailId = message.id;
    }
    final (RunStatus, RunFinishReason?) result = switch (reason) {
      // 本轮以错误或空回复收场时，运行按具体原因失败。
      AgentFinishReason.completed =>
        _turnFailure == null
            ? (RunStatus.completed, RunFinishReason.completed)
            : (RunStatus.failed, _turnFailure),
      AgentFinishReason.cancelled => (
        RunStatus.stopped,
        RunFinishReason.cancelled,
      ),
      AgentFinishReason.turnLimit => (
        RunStatus.failed,
        RunFinishReason.turnLimit,
      ),
    };
    return _finishRun(result.$1, result.$2);
  }

  /// 运行终态只写一次：循环收口与异常收尾共用。
  Future<void> _finishRun(
    RunStatus status,
    RunFinishReason? finishReason,
  ) async {
    final run = _run;
    if (_operation.runFinished) return;
    _terminalState = switch (status) {
      RunStatus.completed => TaskPanelTerminalState.completed,
      RunStatus.stopped => TaskPanelTerminalState.stopped,
      _ => TaskPanelTerminalState.failed,
    };
    if (status == RunStatus.failed && _failureDetail == null) {
      _failureTitle ??= switch (finishReason) {
        RunFinishReason.turnLimit => '已达到轮次上限',
        RunFinishReason.storageError => '本地存储写入失败',
        _ => '任务未能完成',
      };
      _failureDetail = switch (finishReason) {
        RunFinishReason.turnLimit =>
          '应用已达到本次运行的 ${run.maxTurns} 轮上限，剩余步骤未执行。回到相月可继续。',
        RunFinishReason.storageError => '本地数据写入异常，任务已中断。回到相月可查看已保留内容。',
        _ => '操作未能顺利完成，已完成的步骤结果保留。回到相月可重试。',
      };
    }
    _run = await _runs.finish(
      run.id,
      status: status,
      finishReason: finishReason,
      currentMessageId: _turnTailId,
    );
    _operation.markRunFinished(status);
  }

  /// 请求用户确认：等待期间运行记 awaitingConfirmation 与待确认调用。
  ///
  /// 应用级控制器持有待确认请求；页面销毁/移交不改变决定或原期限。
  /// 到期按拒绝，停止由执行器按取消收口。
  Future<ToolDecision> _confirmToolCall(ToolConfirmationRequest request) async {
    final run = _run;
    _run = await _runs.awaitConfirmation(run.id, request.record.id);
    final cancellation = _cancellation;
    return _execution.confirm(request, cancellation);
  }

  Future<void> _waitForUser(
    ToolContext context,
    String prompt,
    RunCancellation cancellation,
  ) async {
    _run = await _runs.awaitUser(context.runId, context.toolCallId);
    try {
      await _execution.waitForUser(
        UserActionRequest(
          runId: context.runId,
          toolCallId: context.toolCallId,
          prompt: prompt,
          conversationId: context.conversationId,
        ),
        cancellation,
      );
      cancellation.throwIfCancelled();
    } finally {
      if (!cancellation.isCancelled && !_closed) {
        _run = await _runs.resume(context.runId);
      }
    }
  }

  Future<AskQuestionResponse> _askQuestion(
    ToolContext context,
    List<AskQuestionItem> questions,
    RunCancellation cancellation,
  ) async {
    _run = await _runs.awaitUser(context.runId, context.toolCallId);
    final response = await _execution.askQuestion(
      AskQuestionRequest(
        runId: context.runId,
        toolCallId: context.toolCallId,
        questions: questions,
        conversationId: context.conversationId,
      ),
      cancellation,
    );
    cancellation.throwIfCancelled();
    _run = await _runs.resume(context.runId);
    return response;
  }

  /// 产物登记与附件索引刷新：写文件产生的产物要出现在会话附件里。
  ///
  /// [toolReported] 表示工具自己已登记并引用了产物（不会出现在待登记扫描里），
  /// 索引同样要刷新，否则卡片与气泡查不到这份文件。
  Future<void> _registerArtifacts(
    String conversationId, {
    bool toolReported = false,
  }) async {
    final storage = _storage;
    try {
      final registered = await storage.registerPendingArtifacts(conversationId);
      if (registered.isEmpty && !toolReported) return;
      _attachments = await _contexts.attachments(conversationId);
      _observe(ChatAttachmentsChanged(_run.id, conversationId, _attachments));
    } on Failure {
      rethrow;
    } on Exception {
      throw const OperationFailure('产物登记失败，请处理后再继续任务');
    }
  }
}

final _pureSteerContinuePattern = RegExp(
  r'^(?:继续|继续吧|接着|接着说|好的|好|收到|行|可以|ok|okay|continue|go on)[！!。.,，\s]*$',
  caseSensitive: false,
);
