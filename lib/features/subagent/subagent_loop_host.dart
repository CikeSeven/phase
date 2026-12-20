import 'dart:async';
import 'dart:convert';

import '../../core/error/failure.dart';
import '../../core/error/provider_error.dart';
import '../../core/utils/id.dart';
import '../../data/models/agent_run.dart';
import '../../data/models/attachment.dart';
import '../../data/models/chat_chunk.dart';
import '../../data/models/chat_message.dart';
import '../../data/models/chat_request.dart';
import '../../data/models/message_part.dart';
import '../../data/models/model_request_record.dart';
import '../../data/models/provider_gateway.dart';
import '../../data/models/provider_profile.dart';
import '../../data/models/reasoning_effort.dart';
import '../../data/models/token_usage.dart';
import '../../data/models/tool_call_record.dart';
import '../../data/models/tool_policy.dart';
import '../../data/repositories/agent_run_repository.dart';
import '../../data/repositories/model_request_repository.dart';
import '../../data/repositories/provider_credential_resolver.dart';
import '../../providers/ai_provider.dart';
import '../../providers/dio_failure_mapper.dart';
import '../../providers/provider_factory.dart';
import '../chat/chat_model_selection.dart';
import '../tools/agent_loop.dart';
import '../tools/tool.dart';
import '../tools/tool_call_display.dart';
import '../tools/tool_executor.dart';
import '../tools/tool_presentation.dart';
import '../tools/tool_result_projection.dart';
import 'subagent_definition.dart';
import 'subagent_live_tracker.dart';

/// 子代理单步工具调用的持久化摘要，供回执 JSON 与巧月面板展示。
class SubAgentStepDigest {
  const SubAgentStepDigest({
    required this.callId,
    required this.toolName,
    required this.label,
    required this.detail,
    required this.status,
    this.error,
  });

  final String callId;
  final String toolName;
  final String label;
  final String detail;
  final ToolCallStatus status;
  final String? error;

  Map<String, dynamic> toJson() => {
    'callId': callId,
    'toolName': toolName,
    'label': label,
    'detail': detail,
    'status': status.name,
    if (error != null && error!.isNotEmpty) 'error': error,
  };
}

/// 复用核心 [AgentLoop] 的子代理循环宿主：
/// - 独立内存消息历史，不写入主会话 `messages` 表；
/// - 每次模型请求落库 `ModelRequestRecord(purpose: subagent)` 精确计费；
/// - 支持多 Key 故障切换、末轮软提示、工具禁用强制收口、极短总结补全与取消抢救。
class SubAgentLoopHost implements AgentLoopHost {
  SubAgentLoopHost({
    required this.parentToolCallId,
    required this.childRun,
    required this.profile,
    required this.selection,
    required this.systemPrompt,
    required this.initialUserPrompt,
    required this.registry,
    required this.executor,
    required this.enabledTools,
    required this.toolPolicies,
    required this.parentContext,
    required this.cancellation,
    required this.runs,
    required this.requests,
    required this.credentials,
    required this.buildProvider,
    required this.maxTurns,
    this.temperature,
    this.topP,
    this.maxOutputTokens,
    this.extraBody,
    this.nativeSearch,
    this.liveTracker,
    this.onProgress,
  }) : _history = [
         ResolvedMessage(
           role: ChatRole.user,
           parts: [ResolvedText(initialUserPrompt)],
         ),
       ];

  static const _minAdequateSummaryChars = 40;
  static const _maxDigestSteps = 40;

  final String parentToolCallId;
  final AgentRun childRun;
  final SubAgentProfile profile;
  final ChatModelSelection selection;
  final String systemPrompt;
  final String initialUserPrompt;
  final ToolRegistry registry;
  final ToolExecutor executor;
  final Set<String> enabledTools;
  final Map<String, ToolPolicy> toolPolicies;
  final ToolContext parentContext;
  final RunCancellation cancellation;
  final AgentRunRepository runs;
  final ModelRequestRepository requests;
  final ProviderCredentialResolver credentials;
  final AiProvider Function(ProviderProfile, String) buildProvider;
  final int maxTurns;
  final double? temperature;
  final double? topP;
  final int? maxOutputTokens;
  final Map<String, dynamic>? extraBody;
  final ResolvedNativeSearch? nativeSearch;
  final SubAgentLiveTracker? liveTracker;
  final ToolProgress? onProgress;

  final List<ResolvedMessage> _history;
  final List<ResolvedToolResult> _pendingToolResults = [];
  final List<SubAgentStepDigest> steps = [];
  final List<String> collectedArtifacts = [];

  int _turns = 0;
  int _requestCount = 0;
  int _toolCount = 0;
  int _failedToolCount = 0;
  int _promptTokens = 0;
  int _outputTokens = 0;
  int _cacheReadTokens = 0;
  int _cacheWriteTokens = 0;
  int _totalTokens = 0;
  bool _hasUsage = false;
  bool _softBudgetNoticed = false;
  String _lastAssistantText = '';
  String? _terminalError;
  String? _terminalReason;
  AgentFinishReason? _loopFinishReason;
  bool _lastTurnFailed = false;
  bool _lastTurnHadToolCalls = false;

  int get turns => _turns;
  int get requestCount => _requestCount;
  int get toolCount => _toolCount;
  int get failedToolCount => _failedToolCount;
  String get lastAssistantText => _lastAssistantText;
  String? get terminalError => _terminalError;
  String? get terminalReason => _terminalReason;
  AgentFinishReason? get loopFinishReason => _loopFinishReason;

  Map<String, dynamic>? get usageSummary => !_hasUsage && _requestCount == 0
      ? null
      : {
          'inputTokens': _promptTokens,
          'promptTokens': _promptTokens,
          'outputTokens': _outputTokens,
          if (_cacheReadTokens > 0) 'cacheReadTokens': _cacheReadTokens,
          if (_cacheWriteTokens > 0) 'cacheWriteTokens': _cacheWriteTokens,
          'totalTokens': _totalTokens,
          'requestCount': _requestCount,
        };

  @override
  bool get isCancelled => cancellation.isCancelled;

  @override
  Future<StreamedTurn> streamTurn() async {
    if (isCancelled) {
      return const StreamedTurn(
        messageId: '',
        parts: [],
        toolCalls: [],
        cancelled: true,
      );
    }
    _turns++;
    await runs.beginTurn(childRun.id);

    // 在最后一轮工具预算前注入客观提醒，引导子代理尽快收敛。
    if (!_softBudgetNoticed &&
        maxTurns >= 3 &&
        _turns == maxTurns &&
        _history.isNotEmpty) {
      _softBudgetNoticed = true;
      _history.add(
        const ResolvedMessage(
          role: ChatRole.user,
          parts: [ResolvedText('当前已到达最后一轮工具预算，请完成必要确认并准备输出完整结论。')],
        ),
      );
    }

    final definitions = selection.supportsTools
        ? registry.definitionsFor(
            enabledTools,
            childRun.configuration.toolPolicies,
            includeDenied: true,
          )
        : const <ToolDefinition>[];
    liveTracker?.updateStage(
      parentToolCallId,
      turn: _turns,
      stage: '第 $_turns 轮 · 思考中',
      immediate: true,
    );
    onProgress?.call(
      maxTurns > 0 ? '子任务第 $_turns/$maxTurns 轮' : '子任务第 $_turns 轮',
    );

    return _runModelTurn(
      logicalTurn: _turns,
      tools: definitions,
      allowToolCalls: true,
    );
  }

  /// 达到轮次上限但上一轮仍有工具调用时，禁用全部工具执行一次收口总结轮（避免浪费已完成工作）。
  Future<void> runForcedWrapUpIfNeeded() async {
    if (isCancelled || _lastTurnFailed) return;
    if (_loopFinishReason == AgentFinishReason.turnLimit &&
        _lastTurnHadToolCalls) {
      _history.add(
        const ResolvedMessage(
          role: ChatRole.user,
          parts: [
            ResolvedText(
              '工具调用预算已用尽，当前不再允许调用工具。'
              '请立即汇总已查明的关键结论、已执行的改动/路径、验证状态与未完成项。',
            ),
          ],
        ),
      );
      liveTracker?.updateStage(
        parentToolCallId,
        stage: '预算已满 · 汇总结论',
        immediate: true,
      );
      onProgress?.call('子任务汇总结论');
      _turns++;
      await runs.beginTurn(childRun.id);
      await _runModelTurn(
        logicalTurn: _turns,
        tools: const [],
        allowToolCalls: false,
      );
      return;
    }

    // 工具已执行但最终回复过短（如 "Done."）时，最多补问一次以保证交付充分。
    if (_loopFinishReason == AgentFinishReason.completed &&
        _toolCount > 0 &&
        _lastAssistantText.trim().length < _minAdequateSummaryChars) {
      _history.add(
        const ResolvedMessage(
          role: ChatRole.user,
          parts: [ResolvedText('请补充具体的发现细节、关键文件路径或结果摘要，以便父代理直接继续任务（不再调用工具）。')],
        ),
      );
      liveTracker?.updateStage(
        parentToolCallId,
        stage: '补全结论摘要',
        immediate: true,
      );
      _turns++;
      await runs.beginTurn(childRun.id);
      await _runModelTurn(
        logicalTurn: _turns,
        tools: const [],
        allowToolCalls: false,
      );
    }
  }

  @override
  Future<ExecutedTool> executeTool(ToolCall call, StreamedTurn turn) async {
    _toolCount++;
    final tool = registry.byName(call.toolName);
    final label = ToolPresentation.toolLabel(call.toolName);
    final fallbackDetail = tool?.describeAction(call.arguments) ?? '';

    if (call.argumentsError != null) {
      _failedToolCount++;
      final errorText = '工具参数解析失败：${call.argumentsError}';
      _recordStep(
        SubAgentStepDigest(
          callId: call.callId,
          toolName: call.toolName,
          label: label,
          detail: fallbackDetail,
          status: ToolCallStatus.failed,
          error: errorText,
        ),
      );
      _pendingToolResults.add(
        ResolvedToolResult(
          callId: call.callId,
          content: errorText,
          isError: true,
        ),
      );
      return ExecutedTool(
        callId: call.callId,
        content: errorText,
        isError: true,
      );
    }

    final stepKey = call.callId;
    final stepDetail =
        readToolDescription(call.arguments) ??
        (fallbackDetail.isNotEmpty ? fallbackDetail : label);
    liveTracker?.upsertStep(
      parentToolCallId,
      SubAgentLiveStep(
        callId: stepKey,
        toolName: call.toolName,
        label: label,
        detail: stepDetail,
        status: ToolCallStatus.executing,
      ),
    );
    onProgress?.call('子任务执行：$label');

    final attachments = await parentContext.storage.attachments(
      childRun.conversationId,
    );
    final result = await executor.execute(
      ToolExecutionRequest(
        runId: childRun.id,
        assistantMessageId: turn.messageId,
        toolName: call.toolName,
        arguments: call.arguments,
        channel: tool?.channel ?? ExecutionChannel.app,
        conversationId: childRun.conversationId,
        attachments: attachments,
        storage: parentContext.storage,
        workspaceDirectory: parentContext.workspaceDirectory,
        fileAccess: parentContext.fileAccess,
        enabledTools: enabledTools,
        toolPolicies: toolPolicies,
        providerCallId: call.callId,
        originalArgumentsJson: call.originalArgumentsJson,
        providerData: call.providerData,
      ),
      cancellation,
      onProgress: (message) {
        if (message.trim().isNotEmpty) {
          liveTracker?.updateStage(parentToolCallId, stage: message.trim());
        }
      },
    );

    final record = result.record;
    if (record.status == ToolCallStatus.failed ||
        record.status == ToolCallStatus.rejected ||
        record.status == ToolCallStatus.cancelled) {
      _failedToolCount++;
    }
    for (final artifactId in record.artifacts) {
      if (!collectedArtifacts.contains(artifactId)) {
        collectedArtifacts.add(artifactId);
      }
    }

    final displayDetail = ToolCallDisplay.detail(record);
    _recordStep(
      SubAgentStepDigest(
        callId: stepKey,
        toolName: record.toolName,
        label: ToolPresentation.recordLabel(record),
        detail: displayDetail != null && displayDetail.isNotEmpty
            ? displayDetail
            : stepDetail,
        status: record.status,
        error: record.status == ToolCallStatus.succeeded
            ? null
            : (record.errorCode ?? record.status.name),
      ),
    );

    final projectedText = toolResultText(record);
    final media = await _loadNewMediaArtifacts(record.artifacts);
    final isError = record.status != ToolCallStatus.succeeded;
    _pendingToolResults.add(
      ResolvedToolResult(
        callId: call.callId,
        content: projectedText,
        isError: isError,
        images: media.images,
        audios: media.audios,
        videos: media.videos,
        artifactIds: record.artifacts,
        recordId: record.id,
        status: record.status.name,
      ),
    );
    return ExecutedTool(
      callId: call.callId,
      content: projectedText,
      isError: isError,
      record: record,
    );
  }

  @override
  Future<void> finishTurn(StreamedTurn turn) async {
    if (_pendingToolResults.isEmpty) return;
    _history.add(
      ResolvedMessage(
        role: ChatRole.tool,
        parts: List<ResolvedPart>.of(_pendingToolResults),
      ),
    );
    _pendingToolResults.clear();
  }

  @override
  Future<void> finish(AgentFinishReason reason) async {
    _loopFinishReason = reason;
    if (reason == AgentFinishReason.cancelled) {
      _terminalReason = 'cancelled';
    } else if (reason == AgentFinishReason.turnLimit) {
      _terminalReason = 'turnLimit';
    }
  }

  Future<
    ({
      List<Attachment> images,
      List<Attachment> audios,
      List<Attachment> videos,
    })
  >
  _loadNewMediaArtifacts(List<String> artifactIds) async {
    if (artifactIds.isEmpty ||
        (!selection.supportsImages &&
            !selection.supportsAudio &&
            !selection.supportsVideo)) {
      return (
        images: const <Attachment>[],
        audios: const <Attachment>[],
        videos: const <Attachment>[],
      );
    }
    final all = await parentContext.storage.attachments(
      childRun.conversationId,
    );
    final wanted = artifactIds.toSet();
    final images = <Attachment>[];
    final audios = <Attachment>[];
    final videos = <Attachment>[];
    final protocol = selection.profile.protocol;
    final effectiveAudio =
        selection.supportsAudio && protocol.supportsNativeAudio;
    final effectiveVideo =
        selection.supportsVideo && protocol.supportsNativeVideo;
    for (final item in all) {
      if (!wanted.contains(item.id)) continue;
      if (selection.supportsImages && item.isImage) {
        images.add(item);
      } else if (effectiveAudio && item.isAudio) {
        audios.add(item);
      } else if (effectiveVideo && item.isVideo) {
        videos.add(item);
      }
    }
    return (images: images, audios: audios, videos: videos);
  }

  void _recordStep(SubAgentStepDigest step) {
    if (steps.length < _maxDigestSteps) {
      steps.add(step);
    }
    liveTracker?.upsertStep(
      parentToolCallId,
      SubAgentLiveStep(
        callId: step.callId,
        toolName: step.toolName,
        label: step.label,
        detail: step.detail,
        status: step.status,
        error: step.error,
      ),
    );
  }

  Future<StreamedTurn> _runModelTurn({
    required int logicalTurn,
    required List<ToolDefinition> tools,
    required bool allowToolCalls,
  }) async {
    final turnMessageId = 'subagent/${childRun.id}/turn/$logicalTurn';
    final failedKeyIds = <String>{};
    var attempt = 0;

    while (true) {
      if (isCancelled) {
        return StreamedTurn(
          messageId: turnMessageId,
          parts: const [],
          toolCalls: const [],
          cancelled: true,
        );
      }
      attempt++;
      final resolvedCreds = await credentials.resolve(
        selection.profile,
        excludeApiKeyIds: failedKeyIds,
      );
      if (isCancelled) {
        return StreamedTurn(
          messageId: turnMessageId,
          parts: const [],
          toolCalls: const [],
          cancelled: true,
        );
      }
      final provider = buildAiProviderWithCredentials(
        buildProvider,
        selection.profile,
        resolvedCreds,
      );
      try {
        final requestId = generateId();
        await requests.prepare(
          ModelRequestRecord(
            id: requestId,
            conversationId: childRun.conversationId,
            runId: childRun.id,
            logicalTurn: logicalTurn,
            attemptIndex: attempt,
            purpose: ModelRequestPurpose.subagent,
            profileId: selection.profile.id,
            protocol: selection.profile.protocol.name,
            requestedModelId: selection.model,
            assistantMessageId: null,
            contextSnapshot: {'profile': profile.id},
            createdAt: DateTime.now(),
          ),
        );
        await requests.start(
          requestId,
          onStart: () => runs.countModelAttempt(childRun.id),
        );
        if (isCancelled) {
          await requests.cancelBeforeStart(requestId, undoAttempt: true);
          return StreamedTurn(
            messageId: turnMessageId,
            parts: const [],
            toolCalls: const [],
            cancelled: true,
          );
        }
        _requestCount++;

        final request = ChatRequest(
          cacheScope: 'sub:${childRun.id}',
          modelId: selection.model,
          systemPrompt: systemPrompt,
          messages: List<ResolvedMessage>.unmodifiable(_history),
          tools: tools,
          nativeSearch: allowToolCalls ? nativeSearch : null,
          reasoningEffort: selection.supportsReasoning
              ? selection.effort
              : ReasoningEffort.off,
          temperature: temperature,
          topP: topP,
          maxOutputTokens: maxOutputTokens,
          extraBody: extraBody,
        );

        final outcome = await _consumeModelStream(
          provider: provider,
          request: request,
          resolvedCreds: resolvedCreds,
          allowToolCalls: allowToolCalls,
        );

        final usage = outcome.usage;
        if (usage != null) _accumulateUsage(usage);

        if (isCancelled) {
          await requests.settle(
            requestId,
            status: ModelRequestStatus.cancelled,
            usage: usage,
            revision: outcome.usageRevision,
            responseModelId: outcome.responseModel,
          );
          return StreamedTurn(
            messageId: turnMessageId,
            parts: const [],
            toolCalls: const [],
            cancelled: true,
          );
        }

        if (outcome.error case final error?) {
          final safeError = error.displayMessage(
            apiKey: resolvedCreds.apiKey,
            extraSecrets: resolvedCreds.redactionSecrets,
          );
          await requests.settle(
            requestId,
            status: ModelRequestStatus.failed,
            usage: usage,
            revision: outcome.usageRevision,
            responseModelId: outcome.responseModel,
            errorCode: error.category.name,
          );

          final canFailover =
              (error.category == ProviderErrorCategory.auth ||
                  error.category == ProviderErrorCategory.rateLimit ||
                  error.category == ProviderErrorCategory.quota) &&
              resolvedCreds.apiKeyId != null;
          if (canFailover) {
            failedKeyIds.add(resolvedCreds.apiKeyId!);
            if (credentials.hasFallbackKey(selection.profile, failedKeyIds)) {
              liveTracker?.updateStage(
                parentToolCallId,
                stage: '切换备用密钥重试',
                immediate: true,
              );
              continue;
            }
          }

          _lastTurnFailed = true;
          _lastTurnHadToolCalls = false;
          _terminalError = safeError;
          _terminalReason = error.category.name;
          return StreamedTurn(
            messageId: turnMessageId,
            parts: const [],
            toolCalls: const [],
            failed: true,
          );
        }

        await requests.settle(
          requestId,
          status: ModelRequestStatus.completed,
          usage: usage,
          revision: outcome.usageRevision,
          usageComplete: outcome.complete,
          responseModelId: outcome.responseModel,
        );

        if (outcome.assistantText.trim().isNotEmpty) {
          _lastAssistantText = outcome.assistantText.trim();
        }
        _lastTurnFailed = false;
        _lastTurnHadToolCalls = outcome.toolCalls.isNotEmpty;

        if (outcome.resolvedParts.isNotEmpty) {
          _history.add(
            ResolvedMessage(
              role: ChatRole.assistant,
              parts: outcome.resolvedParts,
              sameModel: true,
            ),
          );
        }

        return StreamedTurn(
          messageId: turnMessageId,
          parts: outcome.messageParts,
          toolCalls: outcome.toolCalls,
        );
      } finally {
        closeAiProvider(provider);
      }
    }
  }

  Future<_SubAgentStreamOutcome> _consumeModelStream({
    required AiProvider provider,
    required ChatRequest request,
    required ProviderRuntimeCredentials resolvedCreds,
    required bool allowToolCalls,
  }) async {
    final textBuffer = StringBuffer();
    final partsOrder = <String>[];
    final buffers = <String, _SubAgentPartBuffer>{};
    TokenUsage? usage;
    var usageRevision = 0;
    String? responseModel;
    var complete = false;
    var truncated = false;
    ProviderError? streamError;

    StreamSubscription<ChatChunk>? sub;
    final done = Completer<void>();
    void finishStream() {
      if (!done.isCompleted) done.complete();
    }

    final cancelSub = cancellation.whenCancelled.then((_) async {
      if (done.isCompleted) return;
      try {
        await sub?.cancel();
      } on Object {
        // 取消订阅时的底层流异常不向上冒泡。
      }
      finishStream();
    });

    try {
      sub = provider
          .streamChat(request)
          .listen(
            (chunk) {
              if (isCancelled) return;
              switch (chunk) {
                case PartStart(
                  :final partId,
                  :final kind,
                  :final initialContent,
                ):
                  if (!buffers.containsKey(partId)) {
                    partsOrder.add(partId);
                    buffers[partId] = _SubAgentPartBuffer(kind);
                  }
                  if (initialContent != null && initialContent.isNotEmpty) {
                    buffers[partId]!.text.write(initialContent);
                    if (kind == PartKind.text) {
                      textBuffer.write(initialContent);
                    }
                  }
                case TextDelta(:final partId, :final text):
                  final buf = buffers.putIfAbsent(partId, () {
                    partsOrder.add(partId);
                    return _SubAgentPartBuffer(PartKind.text);
                  });
                  buf.text.write(text);
                  textBuffer.write(text);
                  liveTracker?.updateStage(
                    parentToolCallId,
                    liveTextTail: textBuffer.toString(),
                  );
                case ReasoningDelta(:final partId, :final text):
                  final buf = buffers.putIfAbsent(partId, () {
                    partsOrder.add(partId);
                    return _SubAgentPartBuffer(PartKind.reasoning);
                  });
                  buf.text.write(text);
                case ToolCallDelta(
                  :final partId,
                  :final callId,
                  :final toolName,
                  :final argumentsFragment,
                  :final providerData,
                ):
                  final buf = buffers.putIfAbsent(partId, () {
                    partsOrder.add(partId);
                    return _SubAgentPartBuffer(PartKind.toolCall);
                  });
                  if (callId != null && callId.isNotEmpty) buf.callId = callId;
                  if (toolName != null && toolName.isNotEmpty) {
                    buf.toolName = toolName;
                  }
                  if (argumentsFragment != null) {
                    buf.text.write(argumentsFragment);
                  }
                  if (providerData != null) buf.providerData = providerData;
                case ProviderDelta(:final data):
                  if (data['kind'] == 'native_web_search' &&
                      data['status'] == 'searching') {
                    liveTracker?.updateStage(
                      parentToolCallId,
                      stage: '第 $_turns 轮 · 原生搜索中',
                    );
                  }
                case PartEnd(:final partId, :final part):
                  final buf = buffers.putIfAbsent(partId, () {
                    partsOrder.add(partId);
                    return _SubAgentPartBuffer(switch (part) {
                      ReasoningPart() => PartKind.reasoning,
                      ToolCallPart() => PartKind.toolCall,
                      ProviderPart() => PartKind.provider,
                      _ => PartKind.text,
                    });
                  });
                  buf.finalPart = part;
                  if (part is ToolCallPart) {
                    buf.providerData = part.providerData ?? buf.providerData;
                  }
                case UsageChunk(usage: final chunkUsage):
                  usage = chunkUsage;
                  usageRevision++;
                case ResponseModel(:final modelId):
                  responseModel = modelId;
                case ResponseEnd(
                  complete: final isComplete,
                  truncated: final isTruncated,
                ):
                  complete = isComplete;
                  truncated = isTruncated;
                case ResponseError(:final error):
                  streamError = error;
              }
            },
            onError: (Object err) {
              streamError ??= _toProviderError(err, resolvedCreds);
              finishStream();
            },
            onDone: finishStream,
            cancelOnError: true,
          );
      await done.future;
    } on Object catch (err) {
      streamError ??= _toProviderError(err, resolvedCreds);
    } finally {
      await sub?.cancel();
      unawaited(cancelSub);
    }

    if (streamError == null && !isCancelled && !complete) {
      streamError = truncated
          ? const ProviderError(
              ProviderErrorCategory.incompleteResponse,
              '已达到最大输出长度上限，回复已截断',
              retryable: false,
            )
          : const ProviderError(
              ProviderErrorCategory.incompleteResponse,
              '模型流式响应在结束标记前中断，输出可能不完整',
            );
    }

    if (streamError != null) {
      return _SubAgentStreamOutcome(
        error: streamError,
        usage: usage,
        usageRevision: usageRevision,
        responseModel: responseModel,
      );
    }

    final resolvedParts = <ResolvedPart>[];
    final messageParts = <MessagePart>[];
    final toolCalls = <ToolCall>[];
    final finalTextBuffer = StringBuffer();

    for (final partId in partsOrder) {
      final buf = buffers[partId]!;
      final finished = buf.finalPart;
      if (finished is TextPart) {
        finalTextBuffer.write(finished.text);
        if (finished.text.isNotEmpty) {
          resolvedParts.add(
            ResolvedText(finished.text, providerData: finished.providerData),
          );
          messageParts.add(finished);
        }
        continue;
      }
      if (finished is ReasoningPart) {
        resolvedParts.add(
          ResolvedReasoning(
            finished.publicText,
            providerData: finished.providerData,
          ),
        );
        messageParts.add(finished);
        continue;
      }
      if (finished is ProviderPart) {
        messageParts.add(finished);
        continue;
      }

      switch (buf.kind) {
        case PartKind.text:
          final text = buf.text.toString();
          finalTextBuffer.write(text);
          if (text.isNotEmpty) {
            resolvedParts.add(ResolvedText(text));
            messageParts.add(TextPart(text: text));
          }
        case PartKind.reasoning:
          final text = buf.text.toString();
          if (text.isNotEmpty) {
            resolvedParts.add(ResolvedReasoning(text));
            messageParts.add(ReasoningPart(publicText: text));
          }
        case PartKind.toolCall:
          if (!allowToolCalls) break;
          final toolName = buf.toolName;
          if (toolName == null || toolName.isEmpty) break;
          final callId = (buf.callId != null && buf.callId!.isNotEmpty)
              ? buf.callId!
              : 'sub_${generateId()}';
          final raw = buf.text.toString();
          final parsed = _parseToolArguments(raw);
          final original =
              buf.providerData?['itemOrder'] is int &&
                  parsed.error == null &&
                  raw.length <= 65536
              ? raw
              : null;
          resolvedParts.add(
            ResolvedToolCall(
              callId: callId,
              toolName: toolName,
              arguments: parsed.arguments,
              originalArgumentsJson: original,
              providerData: buf.providerData,
            ),
          );
          if (finished is ToolCallPart) {
            messageParts.add(finished);
          }
          toolCalls.add(
            ToolCall(
              callId: callId,
              toolName: toolName,
              arguments: parsed.arguments,
              originalArgumentsJson: original,
              argumentsError: parsed.error,
              providerData: buf.providerData,
            ),
          );
        case PartKind.provider:
          break;
      }
    }

    final finalText = finalTextBuffer.isNotEmpty
        ? finalTextBuffer.toString()
        : textBuffer.toString();

    if (!complete && toolCalls.isEmpty && finalText.trim().isEmpty) {
      return _SubAgentStreamOutcome(
        error: const ProviderError(
          ProviderErrorCategory.emptyResponse,
          '子代理模型返回了空响应。',
        ),
        usage: usage,
        usageRevision: usageRevision,
        responseModel: responseModel,
      );
    }

    return _SubAgentStreamOutcome(
      assistantText: finalText,
      resolvedParts: resolvedParts,
      messageParts: messageParts,
      toolCalls: complete ? toolCalls : const [],
      usage: usage,
      usageRevision: usageRevision,
      responseModel: responseModel,
      complete: complete,
    );
  }

  void _accumulateUsage(TokenUsage usage) {
    final prompt = usage.value(UsageField.promptTokens);
    final output = usage.value(UsageField.outputTokens);
    final cacheRead = usage.value(UsageField.cacheReadTokens);
    final cacheWrite = usage.value(UsageField.cacheWriteTokens);
    final total = usage.value(UsageField.totalTokens);
    if (prompt == null && output == null && total == null) return;
    _hasUsage = true;
    _promptTokens += prompt ?? 0;
    _outputTokens += output ?? 0;
    _cacheReadTokens += cacheRead ?? 0;
    _cacheWriteTokens += cacheWrite ?? 0;
    _totalTokens += total ?? ((prompt ?? 0) + (output ?? 0));
  }

  static ({Map<String, dynamic> arguments, String? error}) _parseToolArguments(
    String raw,
  ) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return (arguments: const {}, error: null);
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map<String, dynamic>) {
        return (arguments: decoded, error: null);
      }
      return (arguments: const {}, error: '参数不是 JSON 对象');
    } on FormatException catch (e) {
      return (arguments: const {}, error: e.message);
    }
  }

  static ProviderError _toProviderError(
    Object err,
    ProviderRuntimeCredentials creds,
  ) {
    if (err is ProviderError) return err;
    if (err is Failure) {
      return ProviderError(
        ProviderErrorCategory.providerError,
        err.userMessage,
      );
    }
    return mapProviderException(err);
  }
}

class _SubAgentPartBuffer {
  _SubAgentPartBuffer(this.kind);

  final PartKind kind;
  final StringBuffer text = StringBuffer();
  String? callId;
  String? toolName;
  Map<String, dynamic>? providerData;
  MessagePart? finalPart;
}

class _SubAgentStreamOutcome {
  const _SubAgentStreamOutcome({
    this.assistantText = '',
    this.resolvedParts = const [],
    this.messageParts = const [],
    this.toolCalls = const [],
    this.usage,
    this.usageRevision = 0,
    this.responseModel,
    this.complete = false,
    this.error,
  });

  final String assistantText;
  final List<ResolvedPart> resolvedParts;
  final List<MessagePart> messageParts;
  final List<ToolCall> toolCalls;
  final TokenUsage? usage;
  final int usageRevision;
  final String? responseModel;
  final bool complete;
  final ProviderError? error;
}
