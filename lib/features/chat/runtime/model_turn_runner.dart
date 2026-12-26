import 'dart:async';
import 'dart:convert';

import '../../../core/error/failure.dart';
import '../../../core/error/provider_error.dart';
import '../../../core/native/phase_net_client.dart';
import '../../../core/utils/id.dart';
import '../../../core/utils/logger.dart';
import '../../../data/datasources/local/secure_key_storage.dart';
import '../../../data/models/agent_run.dart';
import '../../../data/models/attachment.dart';
import '../../../data/models/chat_chunk.dart';
import '../../../data/models/chat_message.dart';
import '../../../data/models/chat_request.dart';
import '../../../data/models/generation_speed.dart';
import '../../../data/models/message_part.dart';
import '../../../data/models/model_request_record.dart';
import '../../../data/models/provider_gateway.dart';
import '../../../data/models/provider_profile.dart';
import '../../../data/models/reasoning_effort.dart';
import '../../../data/models/token_usage.dart';
import '../../../data/models/tool_call_record.dart';
import '../../../data/models/tool_policy.dart';
import '../../../data/models/tool_source.dart';
import '../../../data/repositories/agent_run_repository.dart';
import '../../../data/repositories/conversation_repository.dart';
import '../../../data/repositories/model_request_repository.dart';
import '../../../data/repositories/provider_credential_resolver.dart';
import '../../../providers/ai_provider.dart';
import '../../../providers/openai_responses/cache_diagnostics.dart';
import '../../../providers/dio_failure_mapper.dart';
import '../../../providers/provider_factory.dart';
import '../../../providers/request_dispatch_observer.dart';
import '../../../providers/tool_result_images.dart';
import '../../execution/execution_controller.dart';
import '../../execution/execution_api.g.dart';
import '../../execution/task_activity.dart';
import '../../writing_block/writing_block_parser.dart';
import '../../tools/agent_loop.dart';
import '../../tools/tool.dart';
import '../../tools/tool_presentation.dart';
import '../chat_model_selection.dart';
import '../chat_operation.dart';
import '../context/chat_context_coordinator.dart';
import '../context/context_builder.dart';
import '../context/context_configuration.dart';
import '../context/context_budget_governance.dart';
import '../context/context_meter.dart';
import '../context/request_debug_snapshot.dart';
import '../context/run_dynamic_context_session.dart';
import '../model_retry.dart';
import '../streaming_tool_argument_scanner.dart';
import '../streaming_tool_call.dart';
import '../thinking_preview_model.dart';
import 'chat_run_update.dart';
import 'chat_tool_runtime.dart';
import 'generation_speed_tracker.dart';

class ModelTurnResult {
  const ModelTurnResult(this.turn, this.failure, this.tailId);
  final StreamedTurn turn;
  final RunFinishReason? failure;
  final String? tailId;
}

class ModelTurnRunnerFactory {
  const ModelTurnRunnerFactory({
    required this.conversations,
    required this.runs,
    required this.requests,
    required this.keys,
    required this.buildProvider,
    required this.retryPolicy,
    required this.contexts,
    this.credentials,
    this.onRequestDispatched,
    this.onRequestUsageRecorded,
  });
  final ConversationRepository conversations;
  final AgentRunRepository runs;
  final ModelRequestRepository requests;
  final SecureKeyStorage keys;
  final ProviderCredentialResolver? credentials;
  final AiProvider Function(ProviderProfile, String) buildProvider;
  final ModelRetryPolicy retryPolicy;
  final ChatContextCoordinator contexts;
  final DispatchedRequestMetadataView? Function({
    required String requestId,
    required String conversationId,
    required String modelId,
    required bool isTemporarySession,
    required DispatchedRequestEvent event,
    required ContextTokenBreakdown breakdown,
    Set<String> secretHeaderNames,
    Iterable<String> extraSecrets,
    Map<String, dynamic>? personalization,
    String? snapshotVersion,
    int? attemptNumber,
    bool isSteerRebuilt,
  })?
  onRequestDispatched;
  final void Function({
    required String conversationId,
    required String requestId,
    required TokenUsage usage,
  })?
  onRequestUsageRecorded;

  ModelTurnRunner create({
    required AgentRun run,
    required ChatModelSelection selection,
    required ChatToolRuntime tools,
    required RunCancellation cancellation,
    required ChatRunObserver observe,
    required ExecutionController execution,
    bool Function()? hasPendingSteering,
    RunDynamicContextSession? dynamicSession,
    void Function(String safeErrorText)? onRetryFailure,
  }) => ModelTurnRunner(
    run: run,
    selection: selection,
    tools: tools,
    cancellation: cancellation,
    observe: observe,
    execution: execution,
    hasPendingSteering: hasPendingSteering,
    dynamicSession: dynamicSession,
    onRetryFailure: onRetryFailure,
    conversations: conversations,
    runs: runs,
    requests: requests,
    keys: keys,
    credentials: credentials,
    buildProvider: buildProvider,
    retryPolicy: retryPolicy,
    contexts: contexts,
    onRequestDispatched: onRequestDispatched,
    onRequestUsageRecorded: onRequestUsageRecorded,
  );
}

/// 模型 IO 与流缓冲只属于当前驱动；每次失败尝试独立收口，不持有页面或 Ref。
class ModelTurnRunner {
  ModelTurnRunner({
    required this._run,
    required this._selection,
    required this._tools,
    required this._cancellation,
    required this._observe,
    required this._execution,
    this._hasPendingSteering,
    this._dynamicSession,
    this._onRetryFailure,
    required ConversationRepository conversations,
    required this._runs,
    required this._requests,
    required SecureKeyStorage keys,
    ProviderCredentialResolver? credentials,
    required this._buildProvider,
    required this._retryPolicy,
    required this._contexts,
    this._onRequestDispatched,
    this._onRequestUsageRecorded,
  }) : _repository = conversations,
       _credentials = credentials ?? ProviderCredentialResolver(keys) {
    unawaited(
      _cancellation.whenCancelled.then((_) => _turnCancellation?.cancel()),
    );
  }

  AgentRun _run;
  final ChatModelSelection _selection;

  /// 运行中途热刷新扩展工具或权限模式后同步最新运行配置。
  void updateRun(AgentRun next) {
    _run = next;
  }

  final ChatToolRuntime _tools;
  final RunCancellation _cancellation;
  final ChatRunObserver _observe;
  final ExecutionController _execution;
  final bool Function()? _hasPendingSteering;
  final RunDynamicContextSession? _dynamicSession;
  final void Function(String safeErrorText)? _onRetryFailure;
  final ConversationRepository _repository;
  final AgentRunRepository _runs;
  final ModelRequestRepository _requests;
  final ProviderCredentialResolver _credentials;
  final AiProvider Function(ProviderProfile, String) _buildProvider;
  final ModelRetryPolicy _retryPolicy;
  final ChatContextCoordinator _contexts;
  final DispatchedRequestMetadataView? Function({
    required String requestId,
    required String conversationId,
    required String modelId,
    required bool isTemporarySession,
    required DispatchedRequestEvent event,
    required ContextTokenBreakdown breakdown,
    Set<String> secretHeaderNames,
    Iterable<String> extraSecrets,
    Map<String, dynamic>? personalization,
    String? snapshotVersion,
    int? attemptNumber,
    bool isSteerRebuilt,
  })?
  _onRequestDispatched;
  final void Function({
    required String conversationId,
    required String requestId,
    required TokenUsage usage,
  })?
  _onRequestUsageRecorded;
  // 落库降频至 500ms（终态立即落盘），降低流式期 SQLite 加密序列化写入压力；
  // 界面发布对齐 Rust 16ms 帧合批，悬浮窗活动状态按 120ms 节流推送。
  static const _flushInterval = Duration(milliseconds: 500);
  static const _publishInterval = Duration(milliseconds: 16);
  static const _activityPushInterval = Duration(milliseconds: 120);
  static const _speedTickInterval = Duration(milliseconds: 250);
  static const _silentFastRetryDelay = Duration(milliseconds: 500);
  StreamSubscription<ChatChunk>? _subscription;
  Completer<void>? _doneCompleter;
  Timer? _flushTimer;
  Timer? _publishTimer;
  Timer? _speedTickTimer;
  GenerationSpeedTracker? _speedTracker;
  ModelRequestTiming? _turnTiming;
  bool _emittedLiveSpeedForAttempt = false;
  bool _settledAttemptSpeed = false;
  GenerationSpeedSnapshot? _lastSettledSpeed;
  int _runTimedRequests = 0;
  int _runTotalOutputTokens = 0;
  int _runTotalDurationMs = 0;
  DateTime? _lastActivityPushAt;
  TaskPanelPhase? _lastActivityPhase;
  String? _streamingMessageId;
  ProviderError? _streamError;
  bool _acceptingChunks = false;
  final List<_LivePart> _liveParts = [];
  List<MessagePart> _cachedDisplayParts = const [];
  int _displayPartsRevision = 0;
  int _publishedPartsRevision = -1;
  bool _stoppedManually = false;
  bool _steerInterrupted = false;
  RunCancellation? _turnCancellation;
  Completer<void>? _retryWakeCompleter;
  List<MessagePart> _turnParts = const [];
  TokenUsage? _turnUsage;
  String? _requestId;
  ContextMeasurement? _currentInputMeasurement;
  ProviderRuntimeCredentials? _currentCredentials;
  bool _currentIsTemporarySession = false;
  Map<String, dynamic> _currentContextSnapshot = const {};
  Map<String, dynamic>? _currentPersonalizationSnapshot;
  String? _currentSnapshotVersion;
  bool _currentIsSteerRebuilt = false;
  int _usageRevision = 0;
  String? _responseModelId;
  int? _turnThinkingDurationMs;
  String? _turnTailId;
  RunFinishReason? _turnFailure;
  String? _lastSafeErrorText;
  bool _responseComplete = false;
  final _cacheDiagnostics = CacheDiagnostics.enabled
      ? CacheDiagnostics()
      : null;
  Future<void> _pendingFlush = Future.value();
  Failure? _flushFailure;
  int _logicalTurn = 0;
  Map<String, Attachment> _attachments = const {};
  bool get isCancelled => _cancellation.isCancelled;
  bool get _isTurnStopped =>
      isCancelled || _stoppedManually || _steerInterrupted;
  RunCancellation get _activeCancellation => _turnCancellation ?? _cancellation;
  String? get tailId => _turnTailId;
  String? get lastSafeErrorText => _lastSafeErrorText;

  /// 最近一次上下文测算估算出的剩余可用上下文空间（字节，供工具目录大 Schema 降级判定）。
  int? get lastRemainingContextBudgetBytes {
    final m = _currentInputMeasurement;
    if (m == null) return null;
    final remainingTokens = m.inputBudget - m.estimatedInputTokens;
    if (remainingTokens <= 0) return 0;
    return remainingTokens * 3;
  }

  Future<ModelTurnResult> runTurn({
    required int logicalTurn,
    required List<ResolvedMessage> messages,
    required String? parentId,
    required Map<String, Attachment> attachments,
  }) async {
    _logicalTurn = logicalTurn;
    _attachments = attachments;
    _turnFailure = null;
    _turnTailId = null;
    _lastSafeErrorText = null;
    _steerInterrupted = false;
    final turnCancellation = RunCancellation();
    _turnCancellation = turnCancellation;
    if (isCancelled) {
      turnCancellation.cancel();
    } else if (_hasPendingSteering?.call() == true) {
      _steerInterrupted = true;
      turnCancellation.cancel();
    }
    try {
      final turn = await _requestWithRetry(
        _selection,
        messages,
        parentId: parentId,
      );
      return ModelTurnResult(turn, _turnFailure, _turnTailId);
    } finally {
      if (identical(_turnCancellation, turnCancellation)) {
        _turnCancellation = null;
      }
      _steerInterrupted = false;
      _observe(ChatRetryChanged(_run.id, _run.conversationId, null));
    }
  }

  /// 用户主动触发立即重试，跳过当前自动重试的剩余退避等待。
  void retryNow() {
    if (_isTurnStopped) return;
    final wake = _retryWakeCompleter;
    if (wake != null && !wake.isCompleted) wake.complete();
  }

  /// 收到用户引导消息时软打断当前模型流或重试退避，保留整轮运行继续。
  void interruptForSteer() {
    if (isCancelled || _steerInterrupted) return;
    _finishThinking();
    _steerInterrupted = true;
    _acceptingChunks = false;
    _turnCancellation?.cancel();
    _completeRequest();
  }

  void stop() {
    _finishThinking();
    _stoppedManually = true;
    _cancellation.cancel();
    _turnCancellation?.cancel();
    _acceptingChunks = false;
    _completeRequest();
  }

  void _completeRequest() {
    final done = _doneCompleter;
    if (done != null && !done.isCompleted) done.complete();
  }

  Future<ContextBuild> _buildContext(
    AiProvider provider,
    List<ResolvedMessage> messages,
    List<ToolDefinition> tools, {
    bool force = false,
  }) => _contexts.buildForRun(
    run: _run,
    selection: _selection,
    registry: _tools.registry,
    tools: tools,
    provider: provider,
    messages: messages,
    attachments: _attachments,
    cancellation: _activeCancellation,
    force: force,
    dynamicSession: _dynamicSession,
    onSummarizing: (value) =>
        _observe(ChatSummarizingChanged(_run.id, _run.conversationId, value)),
  );

  Future<void> close(ChatOperation operation) async {
    _cacheDiagnostics?.clear();
    _acceptingChunks = false;
    _flushTimer?.cancel();
    _publishTimer?.cancel();
    _stopSpeedTick();
    _speedTracker = null;
    _turnTiming = null;
    _emittedLiveSpeedForAttempt = false;
    _settledAttemptSpeed = false;
    _streamingMessageId = null;
    await operation.cleanup(
      () async => _subscription?.cancel(),
      failureMessage: '模型流未能完整关闭',
    );
    await operation.cleanup(() => _pendingFlush, failureMessage: '流式内容写入未能收口');
    _subscription = null;
    _doneCompleter = null;
    _pendingFlush = Future.value();
    _requestId = null;
    _currentPersonalizationSnapshot = null;
    _currentSnapshotVersion = null;
    _currentIsSteerRebuilt = false;
    _turnParts = const [];
    _attachments = const {};
    _liveParts.clear();
    _cachedDisplayParts = const [];
    _displayPartsRevision = 0;
    _publishedPartsRevision = -1;
  }

  /// 每次模型尝试沿当前分支保存，失败说明与后续重试按发生顺序保留。
  Future<StreamedTurn> _streamAttempt(
    AiProvider provider,
    ChatRequest request, {
    required String? parentId,
    required ContextMeasurement? inputMeasurement,
    required ProviderRuntimeCredentials credentials,
    Map<String, dynamic>? personalizationSnapshot,
    bool isSteerRebuilt = false,
    bool allowSilentFastRetry = false,
    void Function()? onSilentFastRetry,
  }) async {
    final run = _run;
    final repository = _repository;
    final selection = _selection;
    final assistantMessage = ChatMessage(
      id: generateId(),
      conversationId: run.conversationId,
      parentId: parentId,
      runId: run.id,
      role: ChatRole.assistant,
      status: MessageStatus.streaming,
      parts: const [],
      modelLabel: selection.model,
      createdAt: DateTime.now(),
    );
    _requestId = generateId();
    _usageRevision = 0;
    _responseModelId = null;
    final toolReadbacks = extractRecallToolReadbacks(request.messages);
    final enrichedPersonalization =
        (personalizationSnapshot == null && toolReadbacks.isEmpty)
        ? null
        : <String, dynamic>{
            ...?personalizationSnapshot,
            if (toolReadbacks.isNotEmpty) 'toolReadbacks': toolReadbacks,
          };
    final isTemporarySession =
        enrichedPersonalization?['isTemporarySession'] == true;
    final initialContextSnapshot = isTemporarySession
        ? const <String, dynamic>{}
        : <String, dynamic>{
            ...?inputMeasurement?.toSnapshot(),
            'personalization': ?enrichedPersonalization,
          };
    _currentInputMeasurement = inputMeasurement;
    _currentCredentials = credentials;
    _currentIsTemporarySession = isTemporarySession;
    _currentContextSnapshot = initialContextSnapshot;
    _currentPersonalizationSnapshot = enrichedPersonalization;
    _currentSnapshotVersion =
        enrichedPersonalization?['snapshotVersion'] as String?;
    _currentIsSteerRebuilt = isSteerRebuilt;
    await _requests.prepare(
      ModelRequestRecord(
        id: _requestId!,
        conversationId: run.conversationId,
        runId: run.id,
        logicalTurn: _logicalTurn,
        attemptIndex: _attemptIndex,
        profileId: run.configuration.connection.profileId,
        protocol: run.configuration.connection.protocol,
        requestedModelId: selection.model,
        assistantMessageId: assistantMessage.id,
        contextSnapshot: initialContextSnapshot,
        createdAt: DateTime.now(),
      ),
    );
    await repository.appendMessage(assistantMessage);

    _liveParts.clear();
    _cachedDisplayParts = const [];
    _displayPartsRevision = 0;
    _publishedPartsRevision = -1;
    _execution.updateActivity(
      run.id,
      _execution.activityFor(run.id).waitForResponse(),
    );
    _streamingMessageId = assistantMessage.id;
    _streamError = null;
    _stoppedManually = isCancelled;
    _responseComplete = false;
    _flushFailure = null;
    _turnThinkingDurationMs = null;
    _turnParts = const [];
    _turnUsage = null;
    _turnTiming = null;
    _emittedLiveSpeedForAttempt = false;
    _settledAttemptSpeed = false;
    _turnFailure = null;
    _turnTailId = assistantMessage.id;
    _observe(
      ChatStreamingStarted(_run.id, _run.conversationId, assistantMessage.id),
    );

    try {
      try {
        if (!_isTurnStopped) {
          request =
              _cacheDiagnostics?.prepare(
                selection.profile,
                request,
                credentials.apiKeyId,
              ) ??
              request;
          await _consume(provider, request);
          // 仅在尚未进入外层指数退避前，首次遇到可重试的 0 字节建连/首包前失败（网络切换/陈旧连接重置/瞬时丢包）时
          // 静默 500ms 快速重连一次，复用当前助手消息不刷屏报错、不消耗常规重试配额；已进入退避的轮次不再重复快重。
          if (allowSilentFastRetry &&
              !_isTurnStopped &&
              _liveParts.isEmpty &&
              _streamError != null &&
              _streamError!.retryable &&
              _streamError!.cause is ZeroByteConnectCause &&
              (_streamError!.category == ProviderErrorCategory.network ||
                  _streamError!.category == ProviderErrorCategory.timeout)) {
            onSilentFastRetry?.call();
            _streamError = null;
            _responseComplete = false;
            _execution.updateActivity(
              run.id,
              _execution
                  .activityFor(run.id)
                  .copyWith(
                    phase: TaskPanelPhase.waitingModel,
                    status: '重新连接中…',
                  ),
            );
            await waitForModelRetry(
              _silentFastRetryDelay,
              _activeCancellation,
              wakeSignal: _execution.resumeWakeStream(),
            );
            if (!_isTurnStopped) {
              await _consume(provider, request, countAttempt: false);
            }
          }
        }
      } finally {
        _finishThinking();
        _flushTimer?.cancel();
        _flushTimer = null;
        await _pendingFlush;
        _publishImmediately();
      }
      if (_flushFailure case final error?) {
        await _requests.interruptPending(
          runId: run.id,
          errorCode: 'storageError',
        );
        throw error;
      }

      final parts = _persistablePartsFromLive(_liveParts);
      final toolCalls = _toolCallsFromLive();
      final failure =
          _streamError ??
          (!_responseComplete &&
                  !_isTurnStopped &&
                  (parts.isNotEmpty || toolCalls.isNotEmpty)
              ? const ProviderError(
                  ProviderErrorCategory.incompleteResponse,
                  'incomplete response',
                )
              : null);
      _streamError = failure;
      _turnThinkingDurationMs = _currentThinkingDurationMs;

      if (_stoppedManually || isCancelled) {
        // 停止保留已收内容与未完成工具提示；未执行的调用不落入 tool_calls 表也不调度。
        final cancelledParts = _expandUiParts(
          _incompletePartsFromLive(
            _liveParts,
            IncompleteToolCallReason.cancelled,
          ),
          messageId: assistantMessage.id,
          isStreaming: false,
          incompleteStatus: GeneratedUiStatus.cancelled,
        );
        _turnParts = cancelledParts;
        await _settleAttempt(ModelRequestStatus.cancelled, () async {
          await repository.updateMessage(
            messageId: assistantMessage.id,
            parts: cancelledParts,
            status: MessageStatus.cancelled,
            thinkingDurationMs: _turnThinkingDurationMs,
          );
        });
        return StreamedTurn(
          messageId: assistantMessage.id,
          parts: _turnParts,
          toolCalls: const [],
          cancelled: true,
        );
      }

      if (_steerInterrupted) {
        // 软打断引导：已有可见输出保留为 cancelled；尚未吐出任何内容则移除空占位并回退分支指针。
        final cancelledParts = _expandUiParts(
          _incompletePartsFromLive(
            _liveParts,
            IncompleteToolCallReason.cancelled,
          ),
          messageId: assistantMessage.id,
          isStreaming: false,
          incompleteStatus: GeneratedUiStatus.cancelled,
        );
        final hasVisible = cancelledParts.any(
          (part) => switch (part) {
            TextPart(:final text) => text.isNotEmpty,
            ReasoningPart(:final publicText) => publicText.isNotEmpty,
            ImagePart() ||
            DocumentPart() ||
            ToolCallPart() ||
            ToolResultPart() ||
            IncompleteToolCallPart() ||
            GeneratedUiPart() ||
            WritingBlockPart() ||
            UiEventPart() => true,
            ProviderPart() => part.isNativeWebSearch,
            RuntimeContextPart() => false,
          },
        );
        _turnFailure = null;
        if (hasVisible) {
          _turnParts = cancelledParts;
          await _settleAttempt(ModelRequestStatus.cancelled, () async {
            await repository.updateMessage(
              messageId: assistantMessage.id,
              parts: cancelledParts,
              status: MessageStatus.cancelled,
              thinkingDurationMs: _turnThinkingDurationMs,
            );
          });
          return StreamedTurn(
            messageId: assistantMessage.id,
            parts: _turnParts,
            toolCalls: const [],
            steered: true,
          );
        }
        _turnParts = const [];
        await _settleAttempt(ModelRequestStatus.cancelled, () async {
          await repository.discardEmptyStreamingMessage(
            messageId: assistantMessage.id,
            conversationId: run.conversationId,
            previousMessageId: parentId,
            runId: run.id,
          );
        }, tailId: parentId);
        _turnTailId = parentId;
        return StreamedTurn(
          messageId: parentId ?? '',
          parts: const [],
          toolCalls: const [],
          steered: true,
        );
      }

      if (failure != null) {
        // 流内错误与连接错误都保留已收内容与未完成工具提示，按失败收口。
        final interruptedParts = _expandUiParts(
          _incompletePartsFromLive(
            _liveParts,
            IncompleteToolCallReason.interrupted,
          ),
          messageId: assistantMessage.id,
          isStreaming: false,
          incompleteStatus: GeneratedUiStatus.incomplete,
        );
        _turnFailure = switch (failure.category) {
          ProviderErrorCategory.contextLimit => RunFinishReason.contextLimit,
          ProviderErrorCategory.emptyResponse => RunFinishReason.emptyResponse,
          _ => RunFinishReason.modelError,
        };
        return await _failAttempt(
          assistantMessage: assistantMessage,
          parts: interruptedParts,
          errorText: failure.displayMessage(
            apiKey: credentials.apiKey,
            extraSecrets: credentials.redactionSecrets,
          ),
        );
      }

      if (parts.isEmpty && toolCalls.isEmpty) {
        // 没有正文或工具调用的响应按可重试的空响应收口。
        const error = ProviderError(
          ProviderErrorCategory.emptyResponse,
          '服务商返回了空响应，请检查模型名称与推理等级设置',
        );
        _streamError = error;
        _turnFailure = RunFinishReason.emptyResponse;
        return await _failAttempt(
          assistantMessage: assistantMessage,
          parts: const [],
          errorText: error.message,
        );
      }

      final records = [
        for (final call in toolCalls)
          ToolCallRecord(
            id: call.recordId!,
            runId: run.id,
            assistantMessageId: assistantMessage.id,
            providerCallId: call.callId,
            toolName: call.toolName,
            source: _tools.registry.byName(call.toolName)?.source,
            arguments: call.arguments,
            originalArgumentsJson: call.originalArgumentsJson,
            providerData: call.providerData,
            target: _tools.registry
                .byName(call.toolName)
                ?.describeAction(call.arguments),
            channel: _tools.channelFor(call.toolName, call.arguments),
            defaultPolicy:
                _tools.registry.byName(call.toolName)?.defaultPolicy ??
                ToolPolicy.deny,
            status: call.argumentsError == null
                ? ToolCallStatus.prepared
                : ToolCallStatus.failed,
            result: call.argumentsError,
            errorCode: call.argumentsError == null ? null : 'invalidArguments',
            createdAt: DateTime.now(),
            finishedAt: call.argumentsError == null ? null : DateTime.now(),
          ),
      ];
      var callIndex = 0;
      final expandedTurnParts = _expandUiParts(
        [
          for (final part in _liveParts)
            if (part.kind == PartKind.toolCall)
              ToolCallPart(
                toolCallId: records[callIndex++].id,
                providerData: part.providerData,
              )
            else if (part.isVisibleProvider)
              part.toFinalProviderPart()
            else if (part.kind != PartKind.provider &&
                (part.buffer.isNotEmpty || part.providerData != null))
              part.toPart(),
        ],
        messageId: assistantMessage.id,
        isStreaming: false,
        incompleteStatus: GeneratedUiStatus.incomplete,
      );
      // 工具子轮内的自然语言段自动标为中间进度（TextPartKind.progress），与最终收口回答清晰分层。
      _turnParts = toolCalls.isEmpty
          ? expandedTurnParts
          : [
              for (final part in expandedTurnParts)
                if (part is TextPart)
                  TextPart(
                    text: part.text,
                    partId: part.partId,
                    providerData: part.providerData,
                    kind: TextPartKind.progress,
                  )
                else
                  part,
            ];
      await _settleAttempt(ModelRequestStatus.completed, () async {
        await repository.completeToolTurn(
          messageId: assistantMessage.id,
          runId: run.id,
          parts: _turnParts,
          calls: records,
          thinkingDurationMs: _turnThinkingDurationMs,
        );
      });
      return StreamedTurn(
        messageId: assistantMessage.id,
        parts: _turnParts,
        toolCalls: toolCalls,
      );
    } finally {
      _stopSpeedTick();
      if (_emittedLiveSpeedForAttempt && !_settledAttemptSpeed) {
        _observe(
          ChatGenerationSpeedChanged(
            _run.id,
            _run.conversationId,
            _lastSettledSpeed,
          ),
        );
      }
      // 在落库事务提交后再撤掉流式投影，避免流式工具卡片与正式卡片切换时出现空窗闪烁。
      _observe(ChatStreamingFinished(_run.id, _run.conversationId));
      _streamingMessageId = null;
    }
  }

  /// 回答与失败提示在请求终态事务中一起保存；系统提示继续进入后续上下文。
  Future<StreamedTurn> _failAttempt({
    required ChatMessage assistantMessage,
    required List<MessagePart> parts,
    required String errorText,
  }) async {
    final notice = ChatMessage(
      id: generateId(),
      conversationId: _run.conversationId,
      parentId: assistantMessage.id,
      runId: _run.id,
      role: ChatRole.system,
      status: MessageStatus.failed,
      parts: [TextPart(text: errorText)],
      createdAt: DateTime.now(),
    );
    _turnParts = parts;
    await _settleAttempt(ModelRequestStatus.failed, () async {
      await _repository.updateMessage(
        messageId: assistantMessage.id,
        parts: parts,
        status: MessageStatus.failed,
        thinkingDurationMs: _turnThinkingDurationMs,
      );
      await _repository.appendMessage(notice);
    }, tailId: notice.id);
    return StreamedTurn(
      messageId: assistantMessage.id,
      parts: parts,
      toolCalls: const [],
      failed: true,
    );
  }

  int _attemptIndex = 1;
  Future<void> _settleAttempt(
    ModelRequestStatus status,
    Future<void> Function() persist, {
    String? tailId,
  }) async {
    await _requests.settle(
      _requestId!,
      status: status,
      usage: _turnUsage,
      revision: _usageRevision,
      usageComplete: _responseComplete && _turnUsage != null,
      timing: _turnTiming,
      responseModelId: _responseModelId,
      errorCode:
          _streamError?.category.name ??
          (status == ModelRequestStatus.failed ? _turnFailure?.name : null),
      persistResult: persist,
    );
    _publishSettledSpeed();
    if (_turnUsage != null && _requestId != null) {
      _onRequestUsageRecorded?.call(
        conversationId: _run.conversationId,
        requestId: _requestId!,
        usage: _turnUsage!,
      );
    }
    _turnTailId = tailId ?? _turnTailId;
    await _contexts.refreshForRun(
      run: _run,
      selection: _selection,
      registry: _tools.registry,
      tools: _tools.definitions,
      attachments: _attachments,
      cancellation: _cancellation,
      observe: _observe,
      dynamicSession: _dynamicSession,
    );
  }

  /// 重试当前模型轮：请求上下文固定，先保存失败尝试再退避，不重放工具。
  /// 多 API Key 场景下若遇到鉴权/限流/配额错误且存在未尝试的备用密钥，立即切换下一把密钥重试。
  Future<StreamedTurn> _requestWithRetry(
    ChatModelSelection selection,
    List<ResolvedMessage> messages, {
    required String? parentId,
  }) async {
    final failedKeyIds = <String>{};
    var credentials = await _credentials.resolve(selection.profile);
    var provider = buildAiProviderWithCredentials(
      _buildProvider,
      selection.profile,
      credentials,
    );
    try {
      // 模型参数来自该模型的配置；未设置时不下发，由服务端默认决定。
      final modelConfig = selection.profile.models
          .where((model) => model.id == selection.model)
          .firstOrNull;
      final systemPrompt = contextSystemPrompt(_run.configuration);
      final tools = _tools.definitions;
      // 在 `_buildContext` 冻结快照清空标记前捕获是否由 Steer 话题切换触发重检。
      final isSteerRebuilt =
          _dynamicSession?.requiresRebuild == true &&
          _dynamicSession?.rebuildReason == 'topic_shift';
      ContextBuild context;
      try {
        context = await _buildContext(provider, messages, tools);
      } on OperationFailure catch (failure) {
        if (isCancelled) {
          return StreamedTurn(
            messageId: parentId ?? '',
            parts: const [],
            toolCalls: const [],
            cancelled: true,
          );
        }
        if (_steerInterrupted) {
          _turnTailId = parentId;
          return StreamedTurn(
            messageId: parentId ?? '',
            parts: const [],
            toolCalls: const [],
            steered: true,
          );
        }
        final message = ChatMessage(
          id: generateId(),
          conversationId: _run.conversationId,
          parentId: parentId,
          runId: _run.id,
          role: ChatRole.system,
          status: MessageStatus.failed,
          parts: [TextPart(text: '模型请求失败：${failure.userMessage}')],
          createdAt: DateTime.now(),
        );
        await _repository.appendMessage(message);
        _turnTailId = message.id;
        _turnFailure = RunFinishReason.contextLimit;
        _lastSafeErrorText = failure.userMessage;
        return StreamedTurn(
          messageId: message.id,
          parts: message.parts,
          toolCalls: const [],
          failed: true,
        );
      }
      if (isCancelled) {
        return StreamedTurn(
          messageId: parentId ?? '',
          parts: const [],
          toolCalls: const [],
          cancelled: true,
        );
      }
      if (_steerInterrupted) {
        _turnTailId = parentId;
        return StreamedTurn(
          messageId: parentId ?? '',
          parts: const [],
          toolCalls: const [],
          steered: true,
        );
      }
      final fallbackNativeSearch = resolveNativeSearch(
        protocol: selection.profile.protocol,
        presetId: selection.profile.presetId,
        baseUrl: selection.profile.baseUrl,
        config: selection.profile.gatewayConfig.nativeSearch,
      );
      final effectiveFallbackNativeSearch =
          fallbackNativeSearch == null ||
              fallbackNativeSearch.usesProviderDirectApi ||
              (fallbackNativeSearch.usesClientPassthroughTool &&
                  !selection.supportsTools)
          ? null
          : fallbackNativeSearch;
      var request = _withDispatchObserver(
        context.preparedRequest ??
            ChatRequest(
              cacheScope: 'chat:${_run.conversationId}',
              modelId: selection.model,
              systemPrompt: systemPrompt,
              messages: context.messages,
              tools: tools,
              nativeSearch: effectiveFallbackNativeSearch,
              // 模型不支持推理时不下发任何推理字段。
              reasoningEffort: selection.supportsReasoning
                  ? selection.effort
                  : ReasoningEffort.off,
              temperature: modelConfig?.temperature,
              topP: modelConfig?.topP,
              maxOutputTokens: modelConfig?.maxOutputTokens,
              extraBody: modelConfig?.extraBody,
            ),
      );

      final policy = _retryPolicy;
      var activeMessages = messages;
      var degradedVisualImages = false;
      var recoveredContext = false;
      var usedSilentFastRetry = false;
      var retries = 0;
      var attemptParentId = parentId;
      for (var attempt = 0; ; attempt++) {
        _attemptIndex = attempt + 1;
        {
          // 重试仍显示并保存原请求输入，不把失败后的显示预览作为请求基准。
          _observe(ChatContextMeasured(_run.id, _run.conversationId, context));
        }
        final turn = await _streamAttempt(
          provider,
          request,
          parentId: attemptParentId,
          inputMeasurement: context.measurement,
          credentials: credentials,
          personalizationSnapshot: context.personalizationDiagnostics
              ?.toSafeMetadataJson(),
          isSteerRebuilt: isSteerRebuilt,
          allowSilentFastRetry: retries == 0 && !usedSilentFastRetry,
          onSilentFastRetry: () => usedSilentFastRetry = true,
        );
        if (isCancelled || turn.cancelled || turn.steered) return turn;
        final error = _streamError;
        if (error == null) return turn;
        attemptParentId = _turnTailId ?? turn.messageId;
        final safeErrorText = error.displayMessage(
          apiKey: credentials.apiKey,
          extraSecrets: credentials.redactionSecrets,
        );
        _lastSafeErrorText = safeErrorText;
        // 上游报 413 / 容量超限时，若当前保留了多轮视觉截图，先无损降级为仅留最新 1 轮重试；
        // 避免先触发耗时的摘要压缩，或在最近工具组不可摘要时直接失败。
        if (error.category == ProviderErrorCategory.contextLimit &&
            !degradedVisualImages &&
            (hasReducibleVisualToolImages(request.messages) ||
                hasReducibleToolMedia(request.messages))) {
          degradedVisualImages = true;
          activeMessages = projectToolResultMedia(
            projectVisualToolImages(
              activeMessages,
              policy: VisualImageRetentionPolicy.minimal,
            ),
            maxRetainedBytes: 0,
            targetRetainedBytes: 0,
          );
          try {
            context = await _buildContext(provider, activeMessages, tools);
          } on OperationFailure {
            return turn;
          }
          if (isCancelled) return turn;
          if (_steerInterrupted) {
            _turnFailure = null;
            return StreamedTurn(
              messageId: attemptParentId,
              parts: const [],
              toolCalls: const [],
              steered: true,
            );
          }
          request = _withDispatchObserver(context.preparedRequest!);
          _observe(
            ChatRetryChanged(
              _run.id,
              _run.conversationId,
              ModelRetryState(
                attempt: retries + 1,
                maxRetries: policy.maxRetries,
                delay: Duration.zero,
                phase: ModelRetryPhase.requesting,
                message: safeErrorText,
              ),
            ),
          );
          continue;
        }
        if (error.category == ProviderErrorCategory.contextLimit &&
            !recoveredContext) {
          recoveredContext = true;
          final previousGeneration = context.measurement?.generation;
          try {
            context = await _buildContext(
              provider,
              activeMessages,
              tools,
              force: true,
            );
          } on OperationFailure {
            return turn;
          }
          if (isCancelled ||
              _steerInterrupted ||
              context.measurement?.generation == previousGeneration) {
            if (_steerInterrupted && !isCancelled) {
              _turnFailure = null;
              return StreamedTurn(
                messageId: attemptParentId,
                parts: const [],
                toolCalls: const [],
                steered: true,
              );
            }
            return turn;
          }
          request = _withDispatchObserver(context.preparedRequest!);
          _observe(
            ChatRetryChanged(
              _run.id,
              _run.conversationId,
              ModelRetryState(
                attempt: retries + 1,
                maxRetries: policy.maxRetries,
                delay: Duration.zero,
                phase: ModelRetryPhase.requesting,
                message: safeErrorText,
              ),
            ),
          );
          continue;
        }

        // 多 API Key 场景下鉴权/限流/配额失败时立即切到下一把未尝试的备用 Key。
        final isKeyFailoverError =
            error.category == ProviderErrorCategory.auth ||
            error.category == ProviderErrorCategory.rateLimit ||
            error.category == ProviderErrorCategory.quota;
        if (isKeyFailoverError && credentials.apiKeyId != null) {
          failedKeyIds.add(credentials.apiKeyId!);
          if (_credentials.hasFallbackKey(selection.profile, failedKeyIds)) {
            final nextCredentials = await _credentials.resolve(
              selection.profile,
              excludeApiKeyIds: failedKeyIds,
            );
            if (nextCredentials.apiKeyId != null &&
                nextCredentials.apiKey.isNotEmpty) {
              credentials = nextCredentials;
              closeAiProvider(provider);
              provider = buildAiProviderWithCredentials(
                _buildProvider,
                selection.profile,
                credentials,
              );
              _observe(
                ChatRetryChanged(
                  _run.id,
                  _run.conversationId,
                  ModelRetryState(
                    attempt: failedKeyIds.length,
                    maxRetries:
                        selection.profile.gatewayConfig.enabledApiKeys.length,
                    delay: Duration.zero,
                    phase: ModelRetryPhase.requesting,
                    message: safeErrorText,
                  ),
                ),
              );
              _execution.updateActivity(
                _run.id,
                _execution
                    .activityFor(_run.id)
                    .copyWith(
                      phase: TaskPanelPhase.waitingModel,
                      status: '正在切换备用密钥重试',
                    ),
              );
              continue;
            }
          }
        }

        final retry = retries + 1;
        final delay = policy.delayFor(error, retry);
        if (delay == null) return turn;
        retries = retry;
        _onRetryFailure?.call(safeErrorText);
        {
          _observe(
            ChatRetryChanged(
              _run.id,
              _run.conversationId,
              ModelRetryState(
                attempt: retry,
                maxRetries: policy.maxRetries,
                delay: delay,
                retryAt: DateTime.now().add(delay),
                message: safeErrorText,
              ),
            ),
          );
          _execution.updateActivity(
            _run.id,
            _execution
                .activityFor(_run.id)
                .copyWith(
                  phase: TaskPanelPhase.waitingModel,
                  status: '等待自动重试 $retry/${policy.maxRetries}',
                ),
          );
        }
        // 传输类超时/断连在回到前台或网络恢复时立即唤醒重试；限流等服务端退避仍遵守间隔。
        final wakeSignal =
            error.category == ProviderErrorCategory.network ||
                error.category == ProviderErrorCategory.timeout ||
                error.category == ProviderErrorCategory.incompleteResponse
            ? _execution.resumeWakeStream()
            : null;
        final retryWake = Completer<void>();
        _retryWakeCompleter = retryWake;
        try {
          await waitForModelRetry(
            delay,
            _activeCancellation,
            wakeSignal: wakeSignal,
            immediateWake: retryWake.future,
          );
        } finally {
          if (identical(_retryWakeCompleter, retryWake)) {
            _retryWakeCompleter = null;
          }
        }
        if (isCancelled) return turn;
        if (_steerInterrupted) {
          _turnFailure = null;
          return StreamedTurn(
            messageId: attemptParentId,
            parts: const [],
            toolCalls: const [],
            steered: true,
          );
        }
        _observe(
          ChatRetryChanged(
            _run.id,
            _run.conversationId,
            ModelRetryState(
              attempt: retry,
              maxRetries: policy.maxRetries,
              delay: delay,
              phase: ModelRetryPhase.requesting,
              message: safeErrorText,
            ),
          ),
        );
        _execution.updateActivity(
          _run.id,
          _execution
              .activityFor(_run.id)
              .copyWith(
                phase: TaskPanelPhase.waitingModel,
                status: '正在重试 $retry/${policy.maxRetries}',
              ),
        );
      }
    } finally {
      closeAiProvider(provider);
    }
  }

  /// 订阅一次请求的事件流，直到结束、出错或被停止。
  /// 在请求构建时单次绑定发包观测器，保证同一轮重试复用同一个 [ChatRequest] 实例。
  ChatRequest _withDispatchObserver(ChatRequest request) {
    final onDispatched = _onRequestDispatched;
    if (onDispatched == null) return request;
    return request.copyWith(
      onDispatch: (event) {
        final reqId = _requestId;
        if (reqId == null) return;
        final breakdown =
            _currentInputMeasurement?.breakdown ??
            ContextBudgetGovernance.analyze(
              request: request,
              outputReserveTokens:
                  _currentInputMeasurement?.outputReserveTokens ?? 4096,
              marginTokens: _currentInputMeasurement?.marginTokens ?? 1024,
            );
        final creds = _currentCredentials;
        final meta = onDispatched(
          requestId: reqId,
          conversationId: _run.conversationId,
          modelId: _selection.model,
          isTemporarySession: _currentIsTemporarySession,
          event: event,
          breakdown: breakdown,
          secretHeaderNames: creds?.customHeaders.keys.toSet() ?? const {},
          extraSecrets: creds?.redactionSecrets ?? const [],
          personalization: _currentPersonalizationSnapshot,
          snapshotVersion: _currentSnapshotVersion,
          attemptNumber: _attemptIndex,
          isSteerRebuilt: _currentIsSteerRebuilt,
        );
        if (meta != null && !_currentIsTemporarySession) {
          unawaited(
            _requests
                .updateContextSnapshot(reqId, {
                  ..._currentContextSnapshot,
                  'dispatchedDebug': meta.toPersistedJson(),
                })
                .catchError((Object _) {}),
          );
        }
      },
    );
  }

  Future<void> _consume(
    AiProvider provider,
    ChatRequest request, {
    bool countAttempt = true,
  }) async {
    if (_isTurnStopped) return;
    if (countAttempt) {
      await _requests.start(
        _requestId!,
        onStart: () async {
          await _runs.countModelAttempt(_run.id);
        },
      );
      if (_isTurnStopped) {
        await _requests.cancelBeforeStart(_requestId!, undoAttempt: true);
        return;
      }
    }
    final done = Completer<void>();
    StreamSubscription<ChatChunk>? subscription;
    _doneCompleter = done;
    _acceptingChunks = true;
    _stopSpeedTick();
    _turnTiming = null;
    _speedTracker = GenerationSpeedTracker(
      protocol: provider.protocol,
      requestId: _requestId,
      runId: _run.id,
      initialModelId: _selection.model,
    )..start();
    try {
      subscription = provider
          .streamChat(request)
          .listen(
            (chunk) {
              if (identical(_doneCompleter, done)) _onChunk(chunk);
            },
            onError: (Object error, StackTrace stackTrace) {
              if (!_acceptingChunks || !identical(_doneCompleter, done)) return;
              _acceptingChunks = false;
              _finishThinking();
              if (error is StorageFailure) {
                if (!done.isCompleted) done.completeError(error, stackTrace);
              } else {
                _streamError = mapProviderException(error);
                if (!done.isCompleted) done.complete();
              }
            },
            onDone: () {
              _finishThinking();
              if (!done.isCompleted) done.complete();
            },
            cancelOnError: true,
          );
      _subscription = subscription;
      await done.future;
    } on StorageFailure {
      rethrow;
    } catch (error) {
      _streamError = mapProviderException(error);
    } finally {
      _acceptingChunks = false;
      _stopSpeedTick();
      _turnTiming = _speedTracker?.finish(
        finalUsage: _turnUsage,
        responseComplete: _responseComplete,
      );
      _finishThinking();
      try {
        await subscription?.cancel();
      } catch (error) {
        if (!_isTurnStopped && !_responseComplete) {
          _streamError ??= mapProviderException(error);
        }
        AppLogger.warning('模型流清理失败');
      }
      if (identical(_subscription, subscription)) _subscription = null;
      if (identical(_doneCompleter, done)) _doneCompleter = null;
    }
  }

  /// 本轮的工具调用：完整响应结束后才解析参数片段。
  List<ToolCall> _toolCallsFromLive() {
    final calls = <ToolCall>[];
    for (final part in _liveParts) {
      if (part.kind != PartKind.toolCall) continue;
      final parsed = _parseToolArguments(part.buffer.toString());
      calls.add(
        ToolCall(
          callId: part.callId ?? part.partId,
          toolName: part.toolName ?? '',
          arguments: parsed.arguments,
          originalArgumentsJson:
              part.providerData?['itemOrder'] is int &&
                  parsed.error == null &&
                  part.buffer.length <= 65536
              ? part.buffer.toString()
              : null,
          argumentsError: parsed.error,
          providerData: part.providerData,
          recordId: part.recordId ?? generateId(),
        ),
      );
    }
    return calls;
  }

  /// 解析工具参数：不完整或不是 JSON 对象的片段如实报错，
  /// 不从正文里提取命令「就近执行」。
  ({Map<String, dynamic> arguments, String? error}) _parseToolArguments(
    String fragment,
  ) {
    final text = fragment.trim();
    // 无参数的工具不会给出参数片段。
    if (text.isEmpty) return (arguments: const {}, error: null);
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      return (arguments: const {}, error: '工具参数不是完整的 JSON，本次调用未执行；请重新给出完整参数');
    }
    if (decoded is Map<String, dynamic>) {
      return (arguments: decoded, error: null);
    }
    return (arguments: const {}, error: '工具参数必须是 JSON 对象，本次调用未执行');
  }

  void _onChunk(ChatChunk chunk) {
    if (!_acceptingChunks || isCancelled) return;
    final speedTracker = _speedTracker;
    if (speedTracker != null) {
      speedTracker.onChunk(chunk);
      if (speedTracker.hasFirstOutput && _speedTickTimer == null) {
        _speedTickTimer = Timer.periodic(
          _speedTickInterval,
          (_) => _emitLiveSpeed(),
        );
      }
    }
    switch (chunk) {
      case PartStart():
        if (chunk.kind == PartKind.toolCall) {
          _finishThinking();
          _livePart(chunk.partId, PartKind.toolCall);
        } else if (chunk.kind == PartKind.provider) {
          _livePart(chunk.partId, PartKind.provider);
        } else {
          final part = _livePart(chunk.partId, chunk.kind);
          if (chunk.initialContent?.isNotEmpty == true) {
            part.buffer.write(chunk.initialContent);
            _markProgress(part);
            _displayPartsRevision++;
          }
        }
      case TextDelta():
        _livePart(chunk.partId, PartKind.text).buffer.write(chunk.text);
        if (chunk.text.isNotEmpty) {
          _finishThinking();
          _displayPartsRevision++;
        }
      case ReasoningDelta():
        final part = _livePart(chunk.partId, PartKind.reasoning);
        part.buffer.write(chunk.text);
        if (chunk.text.isNotEmpty) {
          _markProgress(part);
          _displayPartsRevision++;
        }
      case ToolCallDelta():
        _finishThinking();
        final part = _livePart(chunk.partId, PartKind.toolCall);
        part.callId = chunk.callId ?? part.callId;
        if (chunk.toolName case final String name when name.isNotEmpty) {
          if (part.toolName != name) {
            part.toolName = name;
            final source = _tools.registry.byName(name)?.source;
            part.isMcp = source?.kind == ToolSourceKind.mcp;
            part.displayLabel = part.isMcp ? source!.originalName : null;
            _displayPartsRevision++;
          }
        }
        if (chunk.providerData != null) {
          part.providerData = {...?part.providerData, ...chunk.providerData!};
        }
        // 参数片段累积并仅做轻量展示扫描；完整响应结束后才做最终 JSON 解析。
        if (chunk.argumentsFragment case final String fragment
            when fragment.isNotEmpty) {
          part.buffer.write(fragment);
          part.scanner?.addFragment(fragment);
        }
      case ProviderDelta(:final partId, :final protocol, :final data):
        if (data['kind'] == 'native_web_search') _finishThinking();
        final part = _livePart(partId, PartKind.provider);
        part.protocol = protocol;
        part.providerData = Map<String, dynamic>.of(data);
        _displayPartsRevision++;
      case PartEnd():
        final part = _liveParts.where((entry) => entry.partId == chunk.partId);
        if (part.isEmpty) break;
        // 完整块以协议收口结果为准。
        switch (chunk.part) {
          case TextPart(:final text, :final providerData):
            part.first.providerData = providerData;
            part.first.buffer
              ..clear()
              ..write(text);
            if (text.isNotEmpty) _finishThinking();
            _displayPartsRevision++;
          case ReasoningPart(:final publicText, :final providerData):
            part.first.buffer
              ..clear()
              ..write(publicText);
            part.first.providerData = providerData ?? part.first.providerData;
            if (publicText.isNotEmpty) _markProgress(part.first);
            part.first.finishThinking();
            _displayPartsRevision++;
          case ToolCallPart(:final toolCallId, :final providerData):
            // 协议收口的调用 id 是回填配对的依据。
            part.first.callId = toolCallId;
            part.first.providerData = providerData ?? part.first.providerData;
            part.first.toolEnded = true;
          case ProviderPart(:final protocol, :final data):
            part.first.protocol = protocol;
            part.first.providerData = Map<String, dynamic>.of(data);
            _displayPartsRevision++;
          default:
            break;
        }
      case UsageChunk(:final usage):
        _turnUsage = usage;
        _usageRevision++;
      case ResponseModel(:final modelId):
        _responseModelId = modelId;
        _usageRevision++;
      case ResponseEnd(:final complete, :final truncated):
        if (!_isTurnStopped) {
          _cacheDiagnostics?.finish(chunk, usage: _turnUsage);
        }
        _finishThinking();
        _responseComplete = complete;
        if (!complete) {
          _streamError = truncated
              ? const ProviderError(
                  ProviderErrorCategory.incompleteResponse,
                  '已达到最大输出长度上限，回复已截断',
                  retryable: false,
                )
              : const ProviderError(
                  ProviderErrorCategory.incompleteResponse,
                  'response ended before completion',
                );
        }
        _acceptingChunks = false;
        _completeRequest();
      case ResponseError(:final error):
        _finishThinking();
        // 流内错误即本次响应结束：保留已收内容，按失败收口。
        _streamError = error;
        _acceptingChunks = false;
        _completeRequest();
    }
    _scheduleFlush();
  }

  _LivePart _livePart(String partId, PartKind kind) {
    for (final part in _liveParts) {
      if (part.partId == partId) return part;
    }
    final part = switch (kind) {
      PartKind.toolCall => _LivePart.toolCall(partId),
      PartKind.provider => _LivePart.provider(partId),
      _ => _LivePart(partId, kind),
    };
    _liveParts.add(part);
    return part;
  }

  void _markProgress(_LivePart part) {
    switch (part.kind) {
      case PartKind.reasoning:
        if (part.thinkingStartedAt != null) return;
        _finishThinking();
        part.thinkingStartedAt = DateTime.now();
      case PartKind.text:
        _finishThinking();
      default:
        break;
    }
  }

  void _finishThinking() {
    for (final part in _liveParts) {
      if (part.thinkingStartedAt != null && part.thinkingDurationMs == null) {
        part.finishThinking();
        _displayPartsRevision++;
      }
    }
  }

  int? get _currentThinkingDurationMs {
    int? total;
    for (final part in _liveParts) {
      final duration = part.currentThinkingDurationMs;
      if (duration != null) total = (total ?? 0) + duration;
    }
    return total;
  }

  void _stopSpeedTick() {
    _speedTickTimer?.cancel();
    _speedTickTimer = null;
  }

  void _emitLiveSpeed() {
    if (!_acceptingChunks || isCancelled) return;
    final tracker = _speedTracker;
    if (tracker == null) return;
    var snapshot = tracker.liveSnapshot();
    if (snapshot == null) return;
    if (_runTimedRequests > 0 && snapshot.effectiveDurationMs != null) {
      final totalOutput = _runTotalOutputTokens + snapshot.outputTokens;
      final totalDuration = _runTotalDurationMs + snapshot.effectiveDurationMs!;
      if (totalOutput > 0 && totalDuration > 0) {
        snapshot = snapshot.copyWith(
          runRequestCount: _runTimedRequests + 1,
          runAverageTokensPerSecond: (totalOutput * 1000.0) / totalDuration,
          runTotalOutputTokens: totalOutput,
          runTotalDurationMs: totalDuration,
        );
      }
    }
    _emittedLiveSpeedForAttempt = true;
    _observe(
      ChatGenerationSpeedChanged(_run.id, _run.conversationId, snapshot),
    );
  }

  void _publishSettledSpeed() {
    _settledAttemptSpeed = true;
    final timing = _turnTiming;
    if (timing != null && timing.tokensPerSecond != null) {
      _runTimedRequests++;
      _runTotalOutputTokens += timing.outputTokens;
      _runTotalDurationMs += timing.effectiveDurationMs;
      var snapshot = _speedTracker?.settledSnapshotFrom(timing);
      if (snapshot != null &&
          _runTimedRequests > 1 &&
          _runTotalOutputTokens > 0 &&
          _runTotalDurationMs > 0) {
        snapshot = snapshot.copyWith(
          runRequestCount: _runTimedRequests,
          runAverageTokensPerSecond:
              (_runTotalOutputTokens * 1000.0) / _runTotalDurationMs,
          runTotalOutputTokens: _runTotalOutputTokens,
          runTotalDurationMs: _runTotalDurationMs,
        );
      }
      if (snapshot != null) {
        _lastSettledSpeed = snapshot;
        _observe(
          ChatGenerationSpeedChanged(_run.id, _run.conversationId, snapshot),
        );
        return;
      }
    }
    if (_emittedLiveSpeedForAttempt) {
      _observe(
        ChatGenerationSpeedChanged(
          _run.id,
          _run.conversationId,
          _lastSettledSpeed,
        ),
      );
    }
  }

  void _scheduleFlush() {
    _publishTimer ??= Timer(_publishInterval, _publishNow);
    _flushTimer ??= Timer(_flushInterval, _flushNow);
  }

  /// 把累积的流式内容合批发布到界面；定时器停在这里，下一次增量再起。
  void _publishNow({bool forceActivity = false}) {
    _publishTimer = null;
    if (_liveParts.isEmpty) return;
    final streamingTools = _streamingToolCallsFromLive(_liveParts);
    if (_publishedPartsRevision != _displayPartsRevision) {
      final rawDisplay = _displayPartsFromLive(_liveParts);
      _cachedDisplayParts = _expandUiParts(
        rawDisplay,
        messageId: _streamingMessageId ?? _run.id,
        isStreaming: true,
      );
      _publishedPartsRevision = _displayPartsRevision;
    }
    _observe(
      ChatStreamingChanged(
        _run.id,
        _run.conversationId,
        _cachedDisplayParts,
        streamingToolCalls: streamingTools,
      ),
    );
    final runId = _run.id;
    if (isCancelled) return;
    final turnText = _cachedDisplayParts
        .whereType<TextPart>()
        .map((part) => part.text)
        .where((text) => text.isNotEmpty)
        .join('\n');
    if (turnText.isNotEmpty) {
      _execution.updateNotificationPreview(runId, turnText);
    }
    final visible = _liveParts.where(
      (part) => part.kind == PartKind.toolCall
          ? (part.toolName?.isNotEmpty == true)
          : part.kind == PartKind.provider
          ? part.isVisibleProvider
          : part.buffer.isNotEmpty,
    );
    final last = visible.lastOrNull;
    final phase = switch (last?.kind) {
      PartKind.reasoning => TaskPanelPhase.thinking,
      PartKind.text => TaskPanelPhase.responding,
      PartKind.toolCall => TaskPanelPhase.preparingTool,
      PartKind.provider =>
        last?.providerData?['status'] == 'searching'
            ? TaskPanelPhase.executingTool
            : TaskPanelPhase.waitingModel,
      _ => TaskPanelPhase.waitingModel,
    };
    final now = DateTime.now();
    final phaseChanged = _lastActivityPhase != phase;
    if (!forceActivity &&
        !phaseChanged &&
        _lastActivityPushAt != null &&
        now.difference(_lastActivityPushAt!) < _activityPushInterval) {
      return;
    }
    _lastActivityPushAt = now;
    _lastActivityPhase = phase;
    final activity = _execution.activityFor(runId);
    final messageId = _streamingMessageId;
    if (messageId == null) return;
    final parts = [
      for (final part in _liveParts)
        if ((part.kind == PartKind.reasoning || part.kind == PartKind.text) &&
            part.buffer.isNotEmpty)
          TaskMessage(
            id: '$messageId/${part.partId}',
            kind: part.kind == PartKind.reasoning
                ? TaskPanelMessageKind.reasoning
                : TaskPanelMessageKind.text,
            label: part.kind == PartKind.reasoning ? '思考' : '相月',
            text: part.buffer.toString(),
          ),
    ];
    final activeStreamingTool = last?.kind == PartKind.toolCall
        ? streamingTools[last!.recordId]
        : null;
    var nextActivity = activity.replaceResponse(messageId, parts);
    for (final part in _liveParts) {
      if (part.buffer.isEmpty) continue;
      if (part.kind == PartKind.text) {
        // 正文与思考、工具按首次出现顺序同列，悬浮窗据此区分过程旁白与最终回答。
        nextActivity = nextActivity.upsertStep(
          TaskStep(
            id: 'text/$messageId/${part.partId}',
            kind: TaskPanelStepKind.text,
            label: '相月',
            detail: part.buffer.toString(),
            status: phase == TaskPanelPhase.responding && identical(part, last)
                ? TaskPanelStepStatus.running
                : TaskPanelStepStatus.succeeded,
          ),
        );
        continue;
      }
      if (part.kind != PartKind.reasoning) continue;
      final isThinkingNow =
          phase == TaskPanelPhase.thinking && part.thinkingDurationMs == null;
      final startedAt =
          part.thinkingStartedAt?.millisecondsSinceEpoch ??
          DateTime.now().millisecondsSinceEpoch;
      final reasoningText = part.buffer.toString();
      if (isThinkingNow) {
        final heading = parseActiveThinkingSlice(reasoningText).heading;
        _execution.updateThinkingHeading(runId, heading);
      }
      nextActivity = nextActivity.upsertStep(
        TaskStep(
          id: 'think/$messageId/${part.partId}',
          kind: TaskPanelStepKind.thinking,
          label: isThinkingNow
              ? (activity.observingCapture ? '正在看图…' : '思考中…')
              : '已思考',
          detail: isThinkingNow
              ? ''
              : panelSingleLine(reasoningText, limit: 48),
          status: isThinkingNow
              ? TaskPanelStepStatus.running
              : TaskPanelStepStatus.succeeded,
          startedAtMs: startedAt,
          durationMs: isThinkingNow ? null : part.currentThinkingDurationMs,
        ),
      );
    }
    _execution.updateActivity(
      runId,
      nextActivity.copyWith(
        phase: phase,
        status: switch (phase) {
          TaskPanelPhase.thinking =>
            activity.observingCapture ? '正在看图' : '正在思考',
          TaskPanelPhase.responding => '正在回复',
          TaskPanelPhase.preparingTool => _preparingToolStatus(
            activeStreamingTool,
          ),
          TaskPanelPhase.executingTool => '正在原生搜索',
          _ => activity.waitingStatus,
        },
        observingCapture: phase == TaskPanelPhase.preparingTool
            ? false
            : activity.observingCapture,
      ),
    );
  }

  static String _preparingToolStatus(StreamingToolCall? call) {
    if (call == null) return '正在准备工具调用';
    final base = call.description != null
        ? '准备${call.description}'
        : StreamingToolCall.isCommandTool(call.toolName)
        ? '准备执行命令'
        : '准备${call.displayLabel ?? ToolPresentation.toolLabel(call.toolName)}';
    final metric = call.progressMetric;
    return metric == null ? base : '$base · $metric';
  }

  /// 收口前把最后一批增量立即发布，界面不会停在半句话上。
  void _publishImmediately() {
    _publishTimer?.cancel();
    _publishTimer = null;
    _publishNow(forceActivity: true);
  }

  void _flushNow() {
    _flushTimer = null;
    final messageId = _streamingMessageId;
    if (messageId == null) return;
    final parts = _expandUiParts(
      _persistablePartsFromLive(_liveParts),
      messageId: messageId,
      isStreaming: true,
    );
    final thinkingDuration = _currentThinkingDurationMs;
    final requestId = _requestId;
    final usage = _turnUsage;
    final revision = _usageRevision;
    final responseModel = _responseModelId;
    _pendingFlush = _pendingFlush.then((_) async {
      if (_flushFailure != null) return;
      try {
        if (requestId != null) {
          await _requests.sample(
            requestId,
            usage,
            revision,
            responseModelId: responseModel,
          );
        }
        await _repository.updateMessage(
          messageId: messageId,
          parts: parts,
          status: MessageStatus.streaming,
          thinkingDurationMs: thinkingDuration,
        );
      } on Failure catch (error) {
        _flushFailure = error;
        _acceptingChunks = false;
        _completeRequest();
      }
    });
  }

  List<MessagePart> _expandUiParts(
    List<MessagePart> parts, {
    required String messageId,
    required bool isStreaming,
    GeneratedUiStatus? incompleteStatus,
  }) {
    final hasCandidate = parts.any(
      (p) => p is TextPart && p.text.contains('<'),
    );
    if (!hasCandidate) return parts;
    final draftIncompleteStatus = switch (incompleteStatus) {
      GeneratedUiStatus.cancelled => WritingBlockStatus.cancelled,
      GeneratedUiStatus.incomplete => WritingBlockStatus.incomplete,
      _ => null,
    };
    final expanded = <MessagePart>[];
    for (var i = 0; i < parts.length; i++) {
      final part = parts[i];
      if (part is! TextPart || !part.text.contains('<')) {
        expanded.add(part);
        continue;
      }
      final split = WritingBlockParser.splitAssistantParts(
        part.text,
        basePartId: '${messageId}_${part.partId ?? i}',
        generativeUiEnabled: _run.configuration.generativeUiEnabled,
        writingBlockEnabled: _run.configuration.writingBlockEnabled,
        isStreaming: isStreaming,
        uiIncompleteStatus: incompleteStatus,
        draftIncompleteStatus: draftIncompleteStatus,
      );
      if (split.length == 1 && split.first is TextPart) {
        final only = split.first as TextPart;
        expanded.add(
          TextPart(
            text: only.text,
            partId: part.partId,
            providerData: part.providerData,
          ),
        );
      } else {
        expanded.addAll(split);
      }
    }
    return expanded;
  }
}

/// 流式期间的块缓冲；落库时转换成正式 Part。
class _LivePart {
  _LivePart(this.partId, this.kind)
    : recordId = null,
      toolStartedAt = null,
      scanner = null;

  _LivePart.toolCall(this.partId)
    : kind = PartKind.toolCall,
      recordId = generateId(),
      toolStartedAt = DateTime.now(),
      scanner = StreamingToolArgumentScanner(),
      callId = null,
      toolName = null;

  _LivePart.provider(this.partId)
    : kind = PartKind.provider,
      recordId = null,
      toolStartedAt = null,
      scanner = null;

  final String partId;
  final PartKind kind;
  final String? recordId;
  final DateTime? toolStartedAt;
  final StreamingToolArgumentScanner? scanner;
  final StringBuffer buffer = StringBuffer();
  String? callId;
  String? toolName;
  String? displayLabel;
  String? protocol;
  bool isMcp = false;
  bool toolEnded = false;
  DateTime? thinkingStartedAt;
  int? thinkingDurationMs;

  bool get isVisibleProvider =>
      kind == PartKind.provider && providerData?['kind'] == 'native_web_search';

  int? get currentThinkingDurationMs {
    final started = thinkingStartedAt;
    if (started == null) return null;
    final elapsed = DateTime.now().difference(started).inMilliseconds;
    return thinkingDurationMs ?? (elapsed < 0 ? 0 : elapsed);
  }

  void finishThinking() {
    thinkingDurationMs ??= currentThinkingDurationMs;
  }

  /// 协议块收口时带回来的状态：思考签名、加密推理、工具签名等。
  /// 它必须落在消息里，否则下一轮无法原样回传（design 第五部分 §4.3）。
  Map<String, dynamic>? providerData;

  StreamingToolCall? toStreamingToolCall({required bool isActive}) {
    final name = toolName;
    final id = recordId;
    if (kind != PartKind.toolCall ||
        name == null ||
        name.isEmpty ||
        id == null) {
      return null;
    }
    final preview =
        scanner?.snapshot(toolName: name, isMcp: isMcp) ??
        const StreamingToolArgumentPreview();
    return StreamingToolCall(
      id: id,
      partId: partId,
      toolName: name,
      startedAt: toolStartedAt ?? DateTime.now(),
      displayLabel: displayLabel,
      isMcp: isMcp,
      description: preview.description,
      target: preview.target,
      lineCount: preview.lineCount,
      charCount: preview.charCount,
      rawBytes: preview.rawBytes,
      previewText: preview.previewText,
      isActive: isActive,
    );
  }

  MessagePart toPart() {
    final text = buffer.toString();
    return switch (kind) {
      PartKind.text => TextPart(
        text: text,
        partId: partId,
        providerData: providerData,
      ),
      PartKind.reasoning => ReasoningPart(
        publicText: text,
        partId: partId,
        providerData: providerData,
        startedAt: thinkingStartedAt,
        durationMs: thinkingDurationMs,
      ),
      // 工具调用以 ToolCallPart（引用记录 id）补进消息。
      PartKind.toolCall => TextPart(text: '', partId: partId),
      PartKind.provider => ProviderPart(
        partId: partId,
        protocol: protocol ?? '',
        modelId: '',
        data: providerData == null
            ? const {}
            : Map<String, dynamic>.of(providerData!),
      ),
    };
  }

  /// 终态收口时把仍停留在 `searching` 的原生搜索块归一化为 `completed`（中断/取消时为 `failed`）。
  ProviderPart toFinalProviderPart({
    IncompleteToolCallReason? incompleteReason,
  }) {
    final data = providerData == null
        ? <String, dynamic>{}
        : Map<String, dynamic>.of(providerData!);
    if (data['status'] == 'searching') {
      if (incompleteReason != null) {
        data['status'] = 'failed';
        data['error'] ??= incompleteReason == IncompleteToolCallReason.cancelled
            ? '搜索已取消'
            : '搜索在完成前中断';
      } else {
        data['status'] = 'completed';
      }
    }
    return ProviderPart(
      partId: partId,
      protocol: protocol ?? '',
      modelId: '',
      data: data,
    );
  }
}

/// 流式节流落库用的内容块：过滤尚未收口的工具块，避免数据库写入无记录引用。
List<MessagePart> _persistablePartsFromLive(List<_LivePart> liveParts) {
  return [
    for (final part in liveParts)
      if (part.isVisibleProvider)
        part.toPart()
      else if (part.kind != PartKind.toolCall &&
          part.kind != PartKind.provider &&
          (part.buffer.isNotEmpty || part.providerData != null))
        part.toPart(),
  ];
}

/// 流式界面投影用的内容块：已收到工具名的工具调用以预分配 ID 保留在原位。
List<MessagePart> _displayPartsFromLive(List<_LivePart> liveParts) {
  return [
    for (final part in liveParts)
      if (part.kind == PartKind.toolCall &&
          part.toolName?.isNotEmpty == true &&
          part.recordId != null)
        ToolCallPart(
          toolCallId: part.recordId!,
          providerData: part.providerData,
        )
      else if (part.isVisibleProvider)
        part.toPart()
      else if (part.kind != PartKind.toolCall &&
          part.kind != PartKind.provider &&
          (part.buffer.isNotEmpty || part.providerData != null))
        part.toPart(),
  ];
}

/// 生成当前所有已收到工具名的流式工具快照；仅最后一个未结束的块保持活跃态。
Map<String, StreamingToolCall> _streamingToolCallsFromLive(
  List<_LivePart> liveParts,
) {
  var lastVisibleIndex = -1;
  for (var i = 0; i < liveParts.length; i++) {
    final part = liveParts[i];
    final hasContent = switch (part.kind) {
      PartKind.toolCall => part.toolName?.isNotEmpty == true,
      PartKind.text || PartKind.reasoning => part.buffer.isNotEmpty,
      PartKind.provider => part.isVisibleProvider,
    };
    if (hasContent) lastVisibleIndex = i;
  }
  final calls = <String, StreamingToolCall>{};
  for (var i = 0; i < liveParts.length; i++) {
    final part = liveParts[i];
    if (part.kind != PartKind.toolCall) continue;
    final snapshot = part.toStreamingToolCall(
      isActive: !part.toolEnded && i == lastVisibleIndex,
    );
    if (snapshot != null) {
      calls[snapshot.id] = snapshot;
    }
  }
  return calls;
}

/// 取消或中断收口用的内容块：保留正文/思考，并把已出现的未完成工具固化为轻量痕迹。
List<MessagePart> _incompletePartsFromLive(
  List<_LivePart> liveParts,
  IncompleteToolCallReason reason,
) {
  final result = <MessagePart>[];
  for (final part in liveParts) {
    if (part.kind == PartKind.toolCall) {
      final snapshot = part.toStreamingToolCall(isActive: false);
      if (snapshot != null) {
        result.add(snapshot.toIncompletePart(reason));
      }
    } else if (part.isVisibleProvider) {
      result.add(part.toFinalProviderPart(incompleteReason: reason));
    } else if (part.kind != PartKind.provider &&
        (part.buffer.isNotEmpty || part.providerData != null)) {
      result.add(part.toPart());
    }
  }
  return result;
}
