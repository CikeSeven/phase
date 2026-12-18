import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../../core/error/failure.dart';
import '../../../core/error/provider_error.dart';
import '../../../core/utils/id.dart';
import '../../../core/utils/logger.dart';
import '../../../data/datasources/local/secure_key_storage.dart';
import '../../../data/models/assistant.dart';
import '../../../data/models/chat_chunk.dart';
import '../../../data/models/chat_message.dart';
import '../../../data/models/chat_request.dart';
import '../../../data/models/memory_consolidation.dart';
import '../../../data/models/memory_entry.dart';
import '../../../data/models/message_part.dart';
import '../../../data/models/model_request_record.dart';
import '../../../data/models/personalization.dart';
import '../../../data/models/provider_gateway.dart';
import '../../../data/models/provider_profile.dart';
import '../../../data/models/reasoning_effort.dart';
import '../../../data/models/token_usage.dart';
import '../../../data/models/tool_policy.dart';
import '../../../data/repositories/agent_run_repository.dart';
import '../../../data/repositories/assistant_repository.dart';
import '../../../data/repositories/conversation_repository.dart';
import '../../../data/repositories/memory_consolidation_repository.dart';
import '../../../data/repositories/memory_governance.dart';
import '../../../data/repositories/memory_repository.dart';
import '../../../data/repositories/model_request_repository.dart';
import '../../../data/repositories/personalization_repository.dart';
import '../../../data/repositories/provider_credential_resolver.dart';
import '../../../data/repositories/provider_profile_repository.dart';
import '../../../providers/ai_provider.dart';
import '../../../providers/provider_factory.dart';
import '../../tools/memory_history_redaction.dart';

/// 异步增量记忆整理执行结果摘要。
class ConsolidationRunSummary {
  const ConsolidationRunSummary({
    required this.processedJobs,
    required this.committedOps,
    required this.awaitingApprovalOps,
    required this.skippedOrFailedJobs,
    this.message,
  });

  final int processedJobs;
  final int committedOps;
  final int awaitingApprovalOps;
  final int skippedOrFailedJobs;
  final String? message;
}

/// 异步增量记忆整理器（Dreaming）：检查点增量筛选、跨服务商授权校验、费用上限保护、
/// 候选操作解析、宿主安全校验与事务提交 / 待审批队列管理。
///
/// 职责边界：
/// - 输入：待整理会话 ID、排队任务或用户的审批决策；
/// - 输出：持久化整理任务结果、已提交记忆变更或待审批候选清单；
/// - 副作用：调用整理模型记录独立 [ModelRequestRecord]，并通过 [MemoryRepository] 与
///   [MemoryConsolidationRepository] 事务更新长期记忆、摘要与检查点。
class MemoryConsolidator {
  const MemoryConsolidator({
    required this.conversations,
    required this.assistants,
    required this.memories,
    required this.personalization,
    required this.consolidation,
    required this.requests,
    required this.profiles,
    required this.keys,
    required this.buildProvider,
    this.runs,
    this.credentials,
  });

  final ConversationRepository conversations;
  final AssistantRepository assistants;
  final MemoryRepository memories;
  final PersonalizationRepository personalization;
  final MemoryConsolidationRepository consolidation;
  final ModelRequestRepository requests;
  final AgentRunRepository? runs;
  final ProviderProfileRepository profiles;
  final SecureKeyStorage keys;
  final ProviderCredentialResolver? credentials;
  final AiProvider Function(ProviderProfile, String) buildProvider;

  AgentRunRepository get _runRepo =>
      runs ?? AgentRunRepository(consolidation.db);

  static const int maxInitialScanMessages = 40;
  static const int maxBatchMessages = 40;

  static const _systemPrompt =
      '你是长期记忆整理器。根据新增对话片段与已有长期记忆，提取稳定、可复用的用户事实、偏好或项目知识，'
      '去重、合并冲突并淘汰失效条目。仅返回严格 JSON 对象，结构为：'
      '{"operations":[{"kind":"create|update|replace|merge|disable|rebuildSummary",'
      '"scopeType":"global|assistant|project","targetId":"可选","targetIds":["可选"],'
      '"expectedRevision":1,"content":"简洁客观的记忆正文","category":"fact|preference|project|experience|assistantKnowledge|other",'
      '"sourceMessageIds":["消息ID"],"reason":"变更原因","confidence":0.85}]}。'
      '只提取用户明确陈述或反复体现的稳定信息，不把助手自身的猜测、临时寒暄或一次性问答写入记忆。'
      '如果没有值得保存或更新的条目，返回 {"operations":[]}。';

  /// 检查指定会话是否有足够的新增有效消息并按幂等键入队；不扫描临时会话或未授权会话。
  Future<MemoryConsolidationJob?> enqueueConversationIfEligible(
    String conversationId, {
    bool ignoreThreshold = false,
  }) async {
    final global = await personalization.load();
    if (!global.personalizationEnabled ||
        !global.memoryEnabled ||
        !global.dreaming.enabled) {
      return null;
    }
    final thread = await conversations.getThread(conversationId);
    if (thread == null) return null;
    final conv = thread.conversation;
    if (conv.isTemporary) return null;

    final assistant = conv.assistantId == null
        ? null
        : await assistants.getById(conv.assistantId!);
    if (conv.assistantId != null && assistant == null) return null;
    final policy = resolveEffectiveContextPolicy(
      global: global,
      assistantPolicy: assistant?.contextPolicy,
      legacyAssistantMemoryScope: assistant?.memoryScope,
      isTemporarySession: conv.isTemporary,
      sessionPolicy: conv.sessionContextPolicy,
      hasProject: conv.projectId != null,
    );
    if (!policy.autoConsolidationEnabled || !policy.canWriteMemory) {
      return null;
    }

    final checkpoint = await consolidation.getCheckpoint(conversationId);
    final incremental = _selectIncrementalMessages(
      thread.branch,
      checkpoint: checkpoint,
    );
    if (incremental.isEmpty) return null;
    if (!ignoreThreshold &&
        incremental.length < global.dreaming.messageThreshold) {
      return null;
    }

    // 从检查点之后按时间正序分批处理，避免积压超过批次上限时永久跳过较早的增量消息。
    final batch = incremental.length <= maxBatchMessages
        ? incremental
        : incremental.sublist(0, maxBatchMessages);
    final messageIds = [for (final m in batch) m.id];
    final versionHash = _messagesVersionHash(batch);
    final idempotencyKey = sha256
        .convert(
          utf8.encode(
            '$conversationId|$versionHash|${policy.authorizationFingerprint}',
          ),
        )
        .toString()
        .substring(0, 24);

    final job = MemoryConsolidationJob(
      id: generateId(),
      idempotencyKey: idempotencyKey,
      conversationId: conversationId,
      assistantId: conv.assistantId,
      projectId: conv.projectId,
      scopeSnapshot: policy.toJson(),
      messageIds: messageIds,
      sourceVersionHash: versionHash,
      status: ConsolidationJobStatus.queued,
      createdAt: DateTime.now(),
    );
    final result = await consolidation.enqueueIfAbsent(job);
    return result.job;
  }

  /// 执行队列中等待处理的整理任务（最多处理 [maxJobs] 条）。
  Future<ConsolidationRunSummary> drainQueue({int maxJobs = 3}) async {
    final queued = await consolidation.listQueuedJobs(limit: maxJobs);
    if (queued.isEmpty) {
      return const ConsolidationRunSummary(
        processedJobs: 0,
        committedOps: 0,
        awaitingApprovalOps: 0,
        skippedOrFailedJobs: 0,
        message: '当前没有待整理的增量消息',
      );
    }

    var processed = 0;
    var committed = 0;
    var awaiting = 0;
    var failed = 0;

    for (final job in queued) {
      final outcome = await runJob(job.id);
      if (outcome == null) continue;
      processed++;
      switch (outcome.status) {
        case ConsolidationJobStatus.completed:
          committed += outcome.candidateOps
              .where((op) => op.approved == true)
              .length;
        case ConsolidationJobStatus.awaitingApproval:
          awaiting += outcome.pendingOps.length;
        case ConsolidationJobStatus.failed:
        case ConsolidationJobStatus.cancelled:
        case ConsolidationJobStatus.rejected:
          failed++;
        default:
          break;
      }
    }

    final summaryMsg = awaiting > 0
        ? '整理完成，生成 $awaiting 条待审批记忆建议'
        : committed > 0
        ? '整理完成，已更新 $committed 条记忆'
        : failed > 0
        ? '部分整理任务未完成，可在整理记录中查看原因'
        : '本次增量对话无需新增或调整记忆';
    return ConsolidationRunSummary(
      processedJobs: processed,
      committedOps: committed,
      awaitingApprovalOps: awaiting,
      skippedOrFailedJobs: failed,
      message: summaryMsg,
    );
  }

  /// 执行单条持久化整理任务（含原子领取、全链路权限复核、跨服务商检查、费用保护、候选校验与事务提交）。
  Future<MemoryConsolidationJob?> runJob(String jobId) async {
    final startedAt = DateTime.now();
    final claimed = await consolidation.claimQueuedJob(
      jobId,
      startedAt: startedAt,
    );
    if (claimed == null) {
      return null;
    }
    var job = claimed;
    final claimToken = claimed.claimToken ?? '';

    Future<MemoryConsolidationJob?> finishIfOwned(
      MemoryConsolidationJob next,
    ) async {
      final owned = await consolidation.updateRunningJobIfOwned(
        next,
        claimToken: claimToken,
      );
      if (owned) return next;
      return consolidation.getJob(job.id);
    }

    final GlobalPersonalizationSettings global;
    final EffectiveContextPolicy policy;
    final ConversationThread thread;
    final List<ChatMessage> validMessages;
    final String effectiveVersionHash;
    final ProviderProfile targetProfile;
    final String targetModelId;
    var existingMemories = const <MemoryEntry>[];
    var readableWritableScope = MemoryAccessScope.none;
    try {
      final liveCheck = await _checkLiveAuthorization(job);
      if (liveCheck.cancelReason != null) {
        final cancelled = job.copyWith(
          status: ConsolidationJobStatus.cancelled,
          errorMessage: liveCheck.cancelReason,
          finishedAt: DateTime.now(),
        );
        return await finishIfOwned(cancelled);
      }

      global = liveCheck.global!;
      policy = liveCheck.policy!;
      thread = liveCheck.thread!;

      // 对照最新检查点裁掉已在前一批处理过的重叠消息，避免重复发送、重复计费与重复累加数量。
      final latestCheckpoint = await consolidation.getCheckpoint(
        job.conversationId,
      );
      validMessages = _resolveUnprocessedJobMessages(
        thread.branch,
        job.messageIds,
        checkpoint: latestCheckpoint,
      );
      if (validMessages.isEmpty) {
        final done = job.copyWith(
          status: ConsolidationJobStatus.completed,
          finishedAt: DateTime.now(),
        );
        return await finishIfOwned(done);
      }
      effectiveVersionHash = _messagesVersionHash(validMessages);

      // 每日费用/Token 上限检查。
      final stats = await consolidation.loadStats();
      if (global.dreaming.dailyCostLimitUsd > 0 &&
          stats.todayEstimatedCostUsd >= global.dreaming.dailyCostLimitUsd) {
        final blocked = job.copyWith(
          status: ConsolidationJobStatus.failed,
          errorMessage:
              '已达到今日自动整理费用上限（\$${global.dreaming.dailyCostLimitUsd.toStringAsFixed(2)}）',
          finishedAt: DateTime.now(),
        );
        return await finishIfOwned(blocked);
      }
      if (global.dreaming.dailyTokenLimit > 0 &&
          stats.todayTotalTokens >= global.dreaming.dailyTokenLimit) {
        final blocked = job.copyWith(
          status: ConsolidationJobStatus.failed,
          errorMessage:
              '已达到今日自动整理 Token 上限（${global.dreaming.dailyTokenLimit}）',
          finishedAt: DateTime.now(),
        );
        return await finishIfOwned(blocked);
      }

      // 解析整理模型并对本批消息的全部来源服务商执行跨服务商授权校验。
      final resolvedModel = await _resolveConsolidationModel(
        global: global,
        thread: thread,
        assistantId: job.assistantId,
        messages: validMessages,
      );
      if (resolvedModel.error != null) {
        final failedJob = job.copyWith(
          status: ConsolidationJobStatus.failed,
          errorMessage: resolvedModel.error,
          finishedAt: DateTime.now(),
        );
        return await finishIfOwned(failedJob);
      }

      targetProfile = resolvedModel.profile!;
      targetModelId = resolvedModel.modelId!;

      job = job.copyWith(
        status: ConsolidationJobStatus.running,
        modelProfileId: targetProfile.id,
        modelId: targetModelId,
        startedAt: startedAt,
        clearErrorMessage: true,
      );
      final stillOwned = await consolidation.updateRunningJobIfOwned(
        job,
        claimToken: claimToken,
      );
      if (!stillOwned) {
        return await consolidation.getJob(job.id);
      }

      // 仅向整理模型发送同时获准读取与写入的已有长期记忆，防止只写不读策略泄漏原记忆正文。
      readableWritableScope = MemoryAccessScope.restrict(
        policy.memoryReadScope,
        policy.memoryWriteScope,
      );
      existingMemories = await memories.listAuthorized(
        scope: readableWritableScope,
        assistantId: job.assistantId,
        projectId: job.projectId,
      );
    } catch (error) {
      AppLogger.warning('准备自动记忆整理任务失败 (${error.runtimeType})');
      final failedJob = job.copyWith(
        status: ConsolidationJobStatus.failed,
        errorMessage: _formatConsolidationError(error, fallback: '自动整理准备失败'),
        finishedAt: DateTime.now(),
      );
      try {
        return await finishIfOwned(failedJob);
      } catch (_) {}
      return failedJob;
    }

    AiProvider? provider;
    ProviderRuntimeCredentials? creds;
    String? requestId;
    TokenUsage? usage;
    String? responseModel;
    final stopwatch = Stopwatch()..start();
    try {
      final resolver = credentials ?? ProviderCredentialResolver(keys);
      creds = await resolver.resolve(targetProfile);
      provider = buildAiProviderWithCredentials(
        buildProvider,
        targetProfile,
        creds,
      );

      // 发送前再次复核任务状态、领取标识、实时会话/跨服务商授权、活跃分支与读取范围，避免凭据解析期间权限撤销仍发包。
      final latestRow = await consolidation.getJob(job.id);
      if (latestRow == null ||
          latestRow.status != ConsolidationJobStatus.running ||
          latestRow.claimToken != claimToken) {
        return latestRow;
      }
      final preSendCheck = await _checkLiveAuthorization(job);
      if (preSendCheck.cancelReason != null) {
        final cancelled = job.copyWith(
          status: ConsolidationJobStatus.cancelled,
          errorMessage: '发送前授权已收紧：${preSendCheck.cancelReason}',
          finishedAt: DateTime.now(),
        );
        return await finishIfOwned(cancelled);
      }
      final preSendGlobal = preSendCheck.global!;
      final preSendPolicy = preSendCheck.policy!;
      final preSendThread = preSendCheck.thread!;
      final preSendCheckpoint = await consolidation.getCheckpoint(
        job.conversationId,
      );
      final preSendValid = _resolveUnprocessedJobMessages(
        preSendThread.branch,
        [for (final m in validMessages) m.id],
        checkpoint: preSendCheckpoint,
      );
      if (preSendValid.isEmpty) {
        final done = job.copyWith(
          status: ConsolidationJobStatus.completed,
          finishedAt: DateTime.now(),
        );
        return await finishIfOwned(done);
      }
      if (!_sameMessageBatch(preSendValid, validMessages)) {
        final cancelled = job.copyWith(
          status: ConsolidationJobStatus.cancelled,
          errorMessage: '发送前对话分支或消息已变化，已取消旧批次并重新排队',
          finishedAt: DateTime.now(),
        );
        final settled = await finishIfOwned(cancelled);
        await enqueueConversationIfEligible(
          job.conversationId,
          ignoreThreshold: true,
        );
        return settled;
      }
      final crossProviderError = await _verifyTargetProfileAuthorization(
        global: preSendGlobal,
        thread: preSendThread,
        assistantId: job.assistantId,
        messages: preSendValid,
        targetProfileId: targetProfile.id,
      );
      if (crossProviderError != null) {
        final blocked = job.copyWith(
          status: ConsolidationJobStatus.cancelled,
          errorMessage: '发送前授权已收紧：$crossProviderError',
          finishedAt: DateTime.now(),
        );
        return await finishIfOwned(blocked);
      }
      final liveReadableWritableScope = MemoryAccessScope.restrict(
        preSendPolicy.memoryReadScope,
        preSendPolicy.memoryWriteScope,
      );
      if (liveReadableWritableScope != readableWritableScope) {
        readableWritableScope = liveReadableWritableScope;
        existingMemories = await memories.listAuthorized(
          scope: liveReadableWritableScope,
          assistantId: job.assistantId,
          projectId: job.projectId,
        );
      }

      final promptPayload = _buildConsolidationUserPrompt(
        messages: preSendValid,
        existingMemories: existingMemories,
        policy: preSendPolicy,
        assistantId: job.assistantId,
        projectId: job.projectId,
      );
      final targetModelConfig = targetProfile.models
          .where((m) => m.id == targetModelId)
          .firstOrNull;
      final effectiveMaxOutput = (targetModelConfig?.maxOutputTokens ?? 2048)
          .clamp(256, 4096);
      final chatRequest = ChatRequest(
        modelId: targetModelId,
        systemPrompt: _systemPrompt,
        messages: [
          ResolvedMessage(
            role: ChatRole.user,
            parts: [ResolvedText(promptPayload)],
          ),
        ],
        reasoningEffort: ReasoningEffort.off,
        maxOutputTokens: effectiveMaxOutput,
        extraBody: targetModelConfig?.extraBody,
      );

      requestId = generateId();
      await requests.prepare(
        ModelRequestRecord(
          id: requestId,
          conversationId: job.conversationId,
          purpose: ModelRequestPurpose.memoryConsolidation,
          status: ModelRequestStatus.prepared,
          profileId: targetProfile.id,
          protocol: targetProfile.protocol.name,
          requestedModelId: targetModelId,
          summaryJobId: job.id,
          contextSnapshot: {
            'jobId': job.id,
            'messageCount': preSendValid.length,
            'existingMemoryCount': existingMemories.length,
          },
          createdAt: DateTime.now(),
        ),
      );
      await requests.start(requestId);

      final texts = <String, String>{};
      var streamCompleted = false;
      var unexpectedToolCall = false;
      await for (final chunk in provider.streamChat(chatRequest)) {
        switch (chunk) {
          case PartStart(
            :final partId,
            kind: PartKind.text,
            :final initialContent,
          ):
            texts.putIfAbsent(partId, () => initialContent ?? '');
          case TextDelta(:final partId, :final text):
            texts[partId] = '${texts[partId] ?? ''}$text';
          case PartEnd(:final partId, part: TextPart(:final text)):
            texts[partId] = text;
          case UsageChunk(usage: final chunkUsage):
            usage = chunkUsage;
          case ResponseModel(:final modelId):
            responseModel = modelId;
          case ResponseEnd(:final complete):
            streamCompleted = complete;
          case ResponseError(:final error):
            throw error;
          case ToolCallDelta():
          case PartStart(kind: PartKind.toolCall):
          case PartEnd(part: ToolCallPart()):
            unexpectedToolCall = true;
          default:
            break;
        }
      }
      stopwatch.stop();

      final latencyMs = stopwatch.elapsedMilliseconds;
      final estimatedCost = estimateConsolidationCostUsd(usage);
      if (!streamCompleted || unexpectedToolCall) {
        await requests.settle(
          requestId,
          status: ModelRequestStatus.failed,
          usage: usage,
          revision: 1,
          usageComplete: false,
          responseModelId: responseModel ?? targetModelId,
          errorCode: 'consolidationIncomplete',
        );
        final incompleteJob = job.copyWith(
          status: ConsolidationJobStatus.failed,
          usage: usage,
          latencyMs: latencyMs,
          estimatedCostUsd: estimatedCost,
          errorMessage: unexpectedToolCall
              ? '整理模型返回了非预期的工具调用，未能生成记忆建议'
              : '整理模型输出未正常结束，稍后将重试',
          finishedAt: DateTime.now(),
        );
        return await finishIfOwned(incompleteJob);
      }

      await requests.settle(
        requestId,
        status: ModelRequestStatus.completed,
        usage: usage,
        revision: 1,
        usageComplete: usage != null,
        responseModelId: responseModel ?? targetModelId,
      );

      // 迟到提交拦截：先确认持久化任务仍处于 running 且归本次领取标识所有，防止取消后重开导致旧响应复活。
      final postRow = await consolidation.getJob(job.id);
      if (postRow == null ||
          postRow.status != ConsolidationJobStatus.running ||
          postRow.claimToken != claimToken) {
        return postRow;
      }

      // 模型响应返回后再复核一次实时授权（关闭自动整理或切换临时会话立即拒绝提交）。
      final postCheck = await _checkLiveAuthorization(job);
      if (postCheck.cancelReason != null) {
        final rejectedLate = job.copyWith(
          status: ConsolidationJobStatus.cancelled,
          usage: usage,
          latencyMs: latencyMs,
          estimatedCostUsd: estimatedCost,
          errorMessage: '迟到提交已拒绝：${postCheck.cancelReason}',
          finishedAt: DateTime.now(),
        );
        return await finishIfOwned(rejectedLate);
      }

      // 核验本批来源消息仍完整位于当前活跃分支且正文未变化，避免用旧分支内容写入记忆或推进检查点。
      final postCheckpoint = await consolidation.getCheckpoint(
        job.conversationId,
      );
      final postValidMessages = _resolveUnprocessedJobMessages(
        postCheck.thread!.branch,
        [for (final m in preSendValid) m.id],
        checkpoint: postCheckpoint,
      );
      if (!_sameMessageBatch(postValidMessages, preSendValid) ||
          _messagesVersionHash(postValidMessages) != effectiveVersionHash) {
        final staleBranchJob = job.copyWith(
          status: ConsolidationJobStatus.cancelled,
          usage: usage,
          latencyMs: latencyMs,
          estimatedCostUsd: estimatedCost,
          errorMessage: '整理期间对话分支或消息内容已变化，已取消提交并重新排队',
          finishedAt: DateTime.now(),
        );
        final settled = await finishIfOwned(staleBranchJob);
        await enqueueConversationIfEligible(
          job.conversationId,
          ignoreThreshold: true,
        );
        return settled;
      }

      final liveGlobal = postCheck.global!;
      final livePolicy = postCheck.policy!;
      final processedMessageIds = [for (final m in postValidMessages) m.id];
      final responseText = texts.values.join('\n');
      final parsed = parseConsolidationResponse(
        responseText,
        defaultAssistantId: job.assistantId,
        defaultProjectId: job.projectId,
        fallbackMessageIds: processedMessageIds,
      );
      if (!parsed.valid) {
        final invalidJob = job.copyWith(
          status: ConsolidationJobStatus.failed,
          usage: usage,
          latencyMs: latencyMs,
          estimatedCostUsd: estimatedCost,
          errorMessage: parsed.error ?? '整理模型返回内容格式无效或被截断，稍后将重试',
          finishedAt: DateTime.now(),
        );
        return await finishIfOwned(invalidJob);
      }

      final validatedOps = await _validateCandidateOps(
        parsed.ops,
        job: job,
        policy: livePolicy,
        validMessageIds: processedMessageIds.toSet(),
      );

      final canAutoCommit =
          liveGlobal.dreaming.writePolicy != DreamingWritePolicy.reviewOnly &&
          livePolicy.memoryWriteApproval == ToolPolicy.allow;

      try {
        return await memories.db.transaction(() async {
          final ownedBeforeCommit = await consolidation.isRunningJobOwned(
            job.id,
            claimToken: claimToken,
          );
          if (!ownedBeforeCommit) {
            throw const _ConsolidationOwnershipLost();
          }

          if (validatedOps.isEmpty) {
            final completed = job.copyWith(
              messageIds: processedMessageIds,
              sourceVersionHash: effectiveVersionHash,
              status: ConsolidationJobStatus.completed,
              candidateOps: const [],
              usage: usage,
              latencyMs: latencyMs,
              estimatedCostUsd: estimatedCost,
              finishedAt: DateTime.now(),
            );
            final updated = await consolidation.updateRunningJobIfOwned(
              completed,
              claimToken: claimToken,
            );
            if (!updated) throw const _ConsolidationOwnershipLost();
            await _advanceCheckpoint(
              conversationId: job.conversationId,
              messages: postValidMessages,
              versionHash: effectiveVersionHash,
            );
            return completed;
          }

          if (!canAutoCommit) {
            final awaitingJob = job.copyWith(
              messageIds: processedMessageIds,
              sourceVersionHash: effectiveVersionHash,
              status: ConsolidationJobStatus.awaitingApproval,
              candidateOps: validatedOps,
              usage: usage,
              latencyMs: latencyMs,
              estimatedCostUsd: estimatedCost,
            );
            final updated = await consolidation.updateRunningJobIfOwned(
              awaitingJob,
              claimToken: claimToken,
            );
            if (!updated) throw const _ConsolidationOwnershipLost();
            await _advanceCheckpoint(
              conversationId: job.conversationId,
              messages: postValidMessages,
              versionHash: effectiveVersionHash,
            );
            return awaitingJob;
          }

          // 自动提交模式（仍不越权覆盖或移除用户已确认条目：此类高冲突操作转待审批）。
          final nextOps = <ConsolidationCandidateOp>[];
          var hasPendingReview = false;
          for (final op in validatedOps) {
            final requiresManualReview = await _conflictsWithUserConfirmed(op);
            if (requiresManualReview) {
              hasPendingReview = true;
              nextOps.add(op);
              continue;
            }
            final ok = await _commitValidatedOp(
              op,
              job: job,
              policy: livePolicy,
              modelId: targetModelId,
            );
            nextOps.add(op.copyWith(approved: ok));
          }

          final finalJob = job.copyWith(
            messageIds: processedMessageIds,
            sourceVersionHash: effectiveVersionHash,
            status: hasPendingReview
                ? ConsolidationJobStatus.awaitingApproval
                : ConsolidationJobStatus.completed,
            candidateOps: nextOps,
            usage: usage,
            latencyMs: latencyMs,
            estimatedCostUsd: estimatedCost,
            finishedAt: hasPendingReview ? null : DateTime.now(),
          );
          final updated = await consolidation.updateRunningJobIfOwned(
            finalJob,
            claimToken: claimToken,
          );
          if (!updated) throw const _ConsolidationOwnershipLost();
          await _advanceCheckpoint(
            conversationId: job.conversationId,
            messages: postValidMessages,
            versionHash: effectiveVersionHash,
          );
          return finalJob;
        });
      } on _ConsolidationOwnershipLost {
        return await consolidation.getJob(job.id);
      }
    } catch (error) {
      stopwatch.stop();
      AppLogger.warning('自动记忆整理任务失败 (${error.runtimeType})');
      if (requestId != null) {
        await requests.settle(
          requestId,
          status: ModelRequestStatus.failed,
          usage: usage,
          revision: 1,
          usageComplete: false,
          responseModelId: responseModel ?? targetModelId,
          errorCode: error is ProviderError
              ? error.category.name
              : 'consolidationFailed',
        );
      }
      final failedJob = job.copyWith(
        status: ConsolidationJobStatus.failed,
        usage: usage,
        latencyMs: stopwatch.elapsedMilliseconds,
        estimatedCostUsd: usage == null
            ? null
            : estimateConsolidationCostUsd(usage),
        errorMessage: _formatConsolidationError(
          error,
          creds: creds,
          fallback: '自动整理请求失败',
        ),
        finishedAt: DateTime.now(),
      );
      return finishIfOwned(failedJob);
    } finally {
      closeAiProvider(provider);
    }
  }

  /// 用户批准单条待审批整理候选并事务提交（同一任务内串行执行，且实时复核作用域与归属）。
  Future<bool> approveCandidateOp(String jobId, String opId) =>
      consolidation.runSerializedForJob(jobId, () async {
        final job = await consolidation.getJob(jobId);
        if (job == null) return false;
        final idx = job.candidateOps.indexWhere((o) => o.id == opId);
        if (idx < 0 || job.candidateOps[idx].approved != null) return false;

        final check = await _checkLiveAuthorization(
          job,
          allowWhenDreamingOff: true,
        );
        if (check.cancelReason != null) {
          throw OperationFailure(check.cancelReason!);
        }
        if (check.policy == null || !check.policy!.canWriteMemory) {
          throw const OperationFailure('当前记忆写入策略已停用，无法提交该候选');
        }

        final op = job.candidateOps[idx];
        if (!_isCandidateScopeAllowed(op, policy: check.policy!, job: job)) {
          throw const OperationFailure('目标记忆作用域已超出当前允许写入范围，无法提交该候选');
        }

        // 审批提交前复核来源消息仍完整位于当前活跃分支且正文未变化，拒绝基于旧分支或已改写消息的候选。
        final currentBranch = check.thread!.branch;
        final resolvedJobMessages = _resolveJobMessages(
          currentBranch,
          job.messageIds,
        );
        final batchIntact =
            job.messageIds.isNotEmpty &&
            resolvedJobMessages.length == job.messageIds.length &&
            _messagesVersionHash(resolvedJobMessages) == job.sourceVersionHash;
        final activeIds = {for (final m in resolvedJobMessages) m.id};
        final opSourcesIntact =
            op.kind == ConsolidationCandidateOpKind.rebuildSummary ||
            (op.sourceMessageIds.isNotEmpty &&
                op.sourceMessageIds.every(activeIds.contains));
        if (!batchIntact || !opSourcesIntact) {
          await consolidation.recordCandidateOpDecision(
            jobId: jobId,
            opId: opId,
            approved: false,
            allowRejectedStatus: true,
          );
          return false;
        }

        return memories.db.transaction(() async {
          final committed = await _commitValidatedOp(
            op,
            job: job,
            policy: check.policy!,
            modelId: job.modelId,
            excludeConsolidationJobId: jobId,
            excludeConsolidationOpId: opId,
          );
          final recorded = await consolidation.recordCandidateOpDecision(
            jobId: jobId,
            opId: opId,
            approved: committed,
          );
          if (!recorded) {
            throw const OperationFailure('候选审批状态已变更，请刷新后重试');
          }
          return committed;
        });
      });

  /// 用户拒绝单条待审批候选，并可选写入最小化遗忘抑制记录。
  Future<void> rejectCandidateOp(
    String jobId,
    String opId, {
    bool addSuppression = false,
  }) => consolidation.runSerializedForJob(jobId, () async {
    final job = await consolidation.getJob(jobId);
    if (job == null) return;
    final idx = job.candidateOps.indexWhere((o) => o.id == opId);
    if (idx < 0 || job.candidateOps[idx].approved != null) return;
    final op = job.candidateOps[idx];
    if (addSuppression && op.content.trim().isNotEmpty) {
      await memories.addSuppression(
        scopeType: op.scopeType,
        ownerId: op.ownerId,
        content: op.content,
        sourceMessageIds: op.sourceMessageIds,
      );
    }
    await consolidation.recordCandidateOpDecision(
      jobId: jobId,
      opId: opId,
      approved: false,
      allowRejectedStatus: true,
    );
  });

  Future<
    ({
      String? cancelReason,
      GlobalPersonalizationSettings? global,
      EffectiveContextPolicy? policy,
      ConversationThread? thread,
    })
  >
  _checkLiveAuthorization(
    MemoryConsolidationJob job, {
    bool allowWhenDreamingOff = false,
  }) async {
    final global = await personalization.load();
    if (!global.personalizationEnabled || !global.memoryEnabled) {
      return (
        cancelReason: '全局个性化或长期记忆已关闭',
        global: global,
        policy: null,
        thread: null,
      );
    }
    if (!allowWhenDreamingOff && !global.dreaming.enabled) {
      return (
        cancelReason: '自动记忆整理已关闭',
        global: global,
        policy: null,
        thread: null,
      );
    }
    final thread = await conversations.getThread(job.conversationId);
    if (thread == null) {
      return (
        cancelReason: '原会话已删除',
        global: global,
        policy: null,
        thread: null,
      );
    }
    if (thread.conversation.isTemporary) {
      return (
        cancelReason: '临时会话不参与记忆整理',
        global: global,
        policy: null,
        thread: thread,
      );
    }
    if (thread.conversation.assistantId != job.assistantId ||
        thread.conversation.projectId != job.projectId) {
      return (
        cancelReason: '原会话的助手或项目归属已变更，已停止旧整理任务',
        global: global,
        policy: null,
        thread: thread,
      );
    }
    Assistant? assistant;
    if (job.assistantId != null) {
      assistant = await assistants.getById(job.assistantId!);
      if (assistant == null) {
        return (
          cancelReason: '原助手已删除，已停止整理任务',
          global: global,
          policy: null,
          thread: thread,
        );
      }
    }
    final live = resolveEffectiveContextPolicy(
      global: global,
      assistantPolicy: assistant?.contextPolicy,
      legacyAssistantMemoryScope: assistant?.memoryScope,
      isTemporarySession: thread.conversation.isTemporary,
      sessionPolicy: thread.conversation.sessionContextPolicy,
      hasProject: job.projectId != null,
    );
    final frozen = job.scopeSnapshot.isNotEmpty
        ? EffectiveContextPolicy.fromJson(job.scopeSnapshot)
        : null;
    final effective = frozen == null ? live : frozen.intersect(live);
    if (!effective.canWriteMemory ||
        (!allowWhenDreamingOff && !effective.autoConsolidationEnabled)) {
      return (
        cancelReason: '助手或会话策略已收紧，禁止自动整理写入',
        global: global,
        policy: effective,
        thread: thread,
      );
    }
    return (
      cancelReason: null,
      global: global,
      policy: effective,
      thread: thread,
    );
  }

  /// 核验本批消息实际涉及的全部来源服务商（包含通过 `AgentRun.inputMessageId` 关联的用户消息）。
  Future<({Set<String> profileIds, bool hasUnattributedMessage})>
  _inspectBatchSourceProviders({
    required ConversationThread thread,
    required String? assistantId,
    required List<ChatMessage> messages,
  }) async {
    final sourceProfileIds = <String>{};
    final convRequests = (await requests.list(thread.conversation.id))
        .where((r) => r.purpose == ModelRequestPurpose.chat)
        .toList();
    final convRuns = await _runRepo.listByConversation(thread.conversation.id);

    final byAssistantMsg = <String, String>{};
    final byRunId = <String, Set<String>>{};
    for (final req in convRequests) {
      if (req.assistantMessageId != null) {
        byAssistantMsg[req.assistantMessageId!] = req.profileId;
      }
      if (req.runId != null) {
        (byRunId[req.runId!] ??= <String>{}).add(req.profileId);
      }
    }

    final byInputMsgId = <String, Set<String>>{};
    for (final run in convRuns) {
      final runProfile = run.configuration.connection.profileId;
      if (runProfile.isNotEmpty) {
        (byRunId[run.id] ??= <String>{}).add(runProfile);
        (byInputMsgId[run.inputMessageId] ??= <String>{}).add(runProfile);
      }
      final reqProfiles = byRunId[run.id];
      if (reqProfiles != null && reqProfiles.isNotEmpty) {
        (byInputMsgId[run.inputMessageId] ??= <String>{}).addAll(reqProfiles);
      }
    }

    final childrenByParent = <String, List<ChatMessage>>{};
    for (final m in thread.branch) {
      if (m.parentId != null) {
        (childrenByParent[m.parentId!] ??= <ChatMessage>[]).add(m);
      }
    }

    var hasUnattributedMessage = false;
    for (final message in messages) {
      final msgProfiles = <String>{};
      final direct = byAssistantMsg[message.id];
      if (direct != null) msgProfiles.add(direct);
      if (message.runId != null && byRunId.containsKey(message.runId!)) {
        msgProfiles.addAll(byRunId[message.runId!]!);
      }
      if (byInputMsgId.containsKey(message.id)) {
        msgProfiles.addAll(byInputMsgId[message.id]!);
      }
      if (msgProfiles.isEmpty && message.role == ChatRole.user) {
        for (final child in childrenByParent[message.id] ?? const []) {
          final childDirect = byAssistantMsg[child.id];
          if (childDirect != null) msgProfiles.add(childDirect);
          if (child.runId != null && byRunId.containsKey(child.runId!)) {
            msgProfiles.addAll(byRunId[child.runId!]!);
          }
        }
      }
      if (msgProfiles.isEmpty) {
        hasUnattributedMessage = true;
      } else {
        sourceProfileIds.addAll(msgProfiles);
      }
    }

    if (sourceProfileIds.isEmpty) {
      final fallbackSource =
          thread.conversation.modelSelectionOverride?.profileId ??
          convRequests.firstOrNull?.profileId ??
          convRuns.firstOrNull?.configuration.connection.profileId ??
          (assistantId == null
              ? null
              : (await assistants.getById(assistantId))
                    ?.defaultModelSelection
                    ?.profileId);
      if (fallbackSource != null && fallbackSource.isNotEmpty) {
        sourceProfileIds.add(fallbackSource);
        hasUnattributedMessage = false;
      }
    } else if (hasUnattributedMessage) {
      final overrideProfile =
          thread.conversation.modelSelectionOverride?.profileId;
      if (overrideProfile != null && overrideProfile.isNotEmpty) {
        sourceProfileIds.add(overrideProfile);
      }
    }

    return (
      profileIds: sourceProfileIds,
      hasUnattributedMessage: hasUnattributedMessage,
    );
  }

  Future<String?> _verifyTargetProfileAuthorization({
    required GlobalPersonalizationSettings global,
    required ConversationThread thread,
    required String? assistantId,
    required List<ChatMessage> messages,
    required String targetProfileId,
  }) async {
    if (global.dreaming.allowCrossProvider) return null;
    final sourceInfo = await _inspectBatchSourceProviders(
      thread: thread,
      assistantId: assistantId,
      messages: messages,
    );
    if (sourceInfo.profileIds.length > 1) {
      return '本批对话涉及多个模型服务商，未开启跨服务商传输授权';
    }
    if (sourceInfo.hasUnattributedMessage || sourceInfo.profileIds.isEmpty) {
      return '批次中存在无法确认来源服务商的消息，未开启跨服务商传输授权';
    }
    if (sourceInfo.profileIds.single != targetProfileId) {
      return '整理模型与原会话属于不同服务商，未开启跨服务商传输授权';
    }
    return null;
  }

  Future<({ProviderProfile? profile, String? modelId, String? error})>
  _resolveConsolidationModel({
    required GlobalPersonalizationSettings global,
    required ConversationThread thread,
    required String? assistantId,
    required List<ChatMessage> messages,
  }) async {
    final allProfiles = await profiles.listProfiles();
    if (allProfiles.isEmpty) {
      return (profile: null, modelId: null, error: '尚未配置可用模型服务商');
    }
    final byId = {for (final p in allProfiles) p.id: p};

    final sourceInfo = await _inspectBatchSourceProviders(
      thread: thread,
      assistantId: assistantId,
      messages: messages,
    );
    final sourceProfileIds = sourceInfo.profileIds;

    if (!global.dreaming.allowCrossProvider) {
      if (sourceProfileIds.length > 1) {
        return (
          profile: null,
          modelId: null,
          error: '本批对话涉及多个模型服务商，未开启跨服务商传输授权',
        );
      }
      if (sourceInfo.hasUnattributedMessage || sourceProfileIds.isEmpty) {
        return (
          profile: null,
          modelId: null,
          error: '批次中存在无法确认来源服务商的消息，未开启跨服务商传输授权',
        );
      }
    }
    final requiredProfileId = sourceProfileIds.length == 1
        ? sourceProfileIds.single
        : null;

    final configured = global.dreaming.modelSelection;
    if (configured != null) {
      final target = byId[configured.profileId];
      if (target == null) {
        return (profile: null, modelId: null, error: '指定的整理模型服务商已不存在');
      }
      if (!global.dreaming.allowCrossProvider &&
          requiredProfileId != null &&
          target.id != requiredProfileId) {
        return (
          profile: null,
          modelId: null,
          error: '整理模型与原会话属于不同服务商，未开启跨服务商传输授权',
        );
      }
      return (profile: target, modelId: configured.modelId, error: null);
    }

    String? pickModelFor(ProviderProfile profile) {
      final override = thread.conversation.modelSelectionOverride;
      if (override != null &&
          override.profileId == profile.id &&
          override.modelId.isNotEmpty) {
        return override.modelId;
      }
      if (profile.defaultModel != null && profile.defaultModel!.isNotEmpty) {
        return profile.defaultModel;
      }
      return profile.models.where((m) => m.enabled).firstOrNull?.id;
    }

    // 未独立指定整理模型时，优先沿用同服务商的默认或会话模型；未开启跨服务商授权时禁止跨商回退。
    if (requiredProfileId != null) {
      final sameProfile = byId[requiredProfileId];
      if (sameProfile != null) {
        final modelId = pickModelFor(sameProfile);
        if (modelId != null && modelId.isNotEmpty) {
          return (profile: sameProfile, modelId: modelId, error: null);
        }
      }
      if (!global.dreaming.allowCrossProvider) {
        return (
          profile: null,
          modelId: null,
          error: '原会话服务商不可用，未开启跨服务商传输授权，无法回退到其他服务商',
        );
      }
    }

    if (!global.dreaming.allowCrossProvider) {
      return (profile: null, modelId: null, error: '无法确认原会话服务商，未开启跨服务商传输授权');
    }

    for (final candidate in allProfiles) {
      final modelId = pickModelFor(candidate);
      if (modelId != null && modelId.isNotEmpty) {
        return (profile: candidate, modelId: modelId, error: null);
      }
    }
    return (profile: null, modelId: null, error: '缺少可用的整理模型');
  }

  List<ChatMessage> _selectIncrementalMessages(
    List<ChatMessage> branch, {
    required MemoryConsolidationCheckpoint? checkpoint,
  }) {
    final eligible = [
      for (final m in branch)
        if ((m.role == ChatRole.user || m.role == ChatRole.assistant) &&
            m.status == MessageStatus.completed &&
            m.text.trim().isNotEmpty)
          m,
    ];
    if (eligible.isEmpty) return const [];
    if (checkpoint == null || checkpoint.lastMessageId == null) {
      return eligible;
    }
    final idx = eligible.indexWhere((m) => m.id == checkpoint.lastMessageId);
    if (idx < 0) {
      return checkpoint.lastMessageAt == null
          ? eligible
          : eligible
                .where((m) => m.createdAt.isAfter(checkpoint.lastMessageAt!))
                .toList();
    }
    return idx + 1 >= eligible.length ? const [] : eligible.sublist(idx + 1);
  }

  List<ChatMessage> _resolveJobMessages(
    List<ChatMessage> branch,
    List<String> messageIds,
  ) {
    final wanted = messageIds.toSet();
    return [
      for (final m in branch)
        if (wanted.contains(m.id) &&
            (m.role == ChatRole.user || m.role == ChatRole.assistant) &&
            m.status == MessageStatus.completed &&
            m.text.trim().isNotEmpty)
          m,
    ];
  }

  List<ChatMessage> _resolveUnprocessedJobMessages(
    List<ChatMessage> branch,
    List<String> messageIds, {
    required MemoryConsolidationCheckpoint? checkpoint,
  }) {
    final unprocessedIds = {
      for (final m in _selectIncrementalMessages(
        branch,
        checkpoint: checkpoint,
      ))
        m.id,
    };
    if (unprocessedIds.isEmpty) return const [];
    return _resolveJobMessages(
      branch,
      messageIds,
    ).where((m) => unprocessedIds.contains(m.id)).toList();
  }

  static String _messagesVersionHash(List<ChatMessage> batch) => sha256
      .convert(
        utf8.encode([for (final m in batch) '${m.id}:${m.text}'].join('|')),
      )
      .toString()
      .substring(0, 16);

  static bool _sameMessageBatch(List<ChatMessage> a, List<ChatMessage> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].id != b[i].id || a[i].text != b[i].text) return false;
    }
    return true;
  }

  Future<List<ConsolidationCandidateOp>> _validateCandidateOps(
    List<ConsolidationCandidateOp> rawOps, {
    required MemoryConsolidationJob job,
    required EffectiveContextPolicy policy,
    required Set<String> validMessageIds,
  }) async {
    final validated = <ConsolidationCandidateOp>[];
    for (final op in rawOps) {
      // 校验来源消息均归属本批次增量消息，禁止凭空伪造来源。
      final validSources = [
        for (final id in op.sourceMessageIds)
          if (validMessageIds.contains(id)) id,
      ];
      if (validSources.isEmpty &&
          op.kind != ConsolidationCandidateOpKind.rebuildSummary) {
        continue;
      }

      // 校验作用域不得越权扩大。
      final resolvedOwner = switch (op.scopeType) {
        MemoryScopeType.global => null,
        MemoryScopeType.assistant => job.assistantId,
        MemoryScopeType.project => job.projectId,
      };
      final scopeAllowed = switch (op.scopeType) {
        MemoryScopeType.global => policy.memoryWriteScope.allowsGlobal,
        MemoryScopeType.assistant =>
          policy.memoryWriteScope.allowsAssistant && resolvedOwner != null,
        MemoryScopeType.project =>
          policy.memoryWriteScope.allowsProject && resolvedOwner != null,
      };
      if (!scopeAllowed) continue;

      if (op.kind != ConsolidationCandidateOpKind.disable &&
          op.kind != ConsolidationCandidateOpKind.rebuildSummary) {
        final trimmed = op.content.trim();
        if (trimmed.isEmpty || trimmed.length > 2000) continue;
        // 遗忘抑制校验：命中任何抑制记录则拒绝自动重生。
        final suppressed = await memories.findMatchingSuppression(
          content: trimmed,
          scopeType: op.scopeType,
          ownerId: resolvedOwner,
          sourceMessageIds: validSources,
        );
        if (suppressed != null) continue;
      }

      if (op.kind == ConsolidationCandidateOpKind.create) {
        final conflicts = await memories.findConflicts(
          content: op.content,
          scopeType: op.scopeType,
          ownerId: resolvedOwner,
          threshold: 0.92,
        );
        if (conflicts.any((c) => c.isExactDuplicate)) continue;
      }

      int? frozenRevision = op.expectedRevision;
      var validatedTargetIds = const <String>[];
      final frozenMergeRevisions = <String, int>{};

      if (op.kind == ConsolidationCandidateOpKind.update ||
          op.kind == ConsolidationCandidateOpKind.replace ||
          op.kind == ConsolidationCandidateOpKind.disable ||
          op.kind == ConsolidationCandidateOpKind.merge) {
        if (op.targetId == null || op.targetId!.isEmpty) continue;
        final existing = await memories.getById(op.targetId!);
        if (existing == null) continue;
        if (existing.scopeType != op.scopeType ||
            existing.ownerId != resolvedOwner) {
          continue;
        }
        if (op.expectedRevision != null &&
            existing.revision != op.expectedRevision) {
          continue;
        }
        // 为所有将修改的目标冻结当前版本，避免审批期间用户编辑被旧候选覆盖。
        frozenRevision = existing.revision;

        if (op.kind == ConsolidationCandidateOpKind.merge) {
          final secondaryIds = <String>[];
          final seenSecondary = <String>{};
          for (final rawId in op.targetIds) {
            final trimmedId = rawId.trim();
            if (trimmedId.isEmpty || trimmedId == op.targetId) continue;
            if (seenSecondary.add(trimmedId)) secondaryIds.add(trimmedId);
          }
          var mergeTargetsValid = true;
          for (final otherId in secondaryIds) {
            final other = await memories.getById(otherId);
            if (other == null ||
                other.scopeType != op.scopeType ||
                other.ownerId != resolvedOwner) {
              mergeTargetsValid = false;
              break;
            }
            final expectedOtherRev = op.expectedRevisions[otherId];
            if (expectedOtherRev != null &&
                other.revision != expectedOtherRev) {
              mergeTargetsValid = false;
              break;
            }
            frozenMergeRevisions[otherId] = other.revision;
          }
          if (!mergeTargetsValid) continue;
          validatedTargetIds = secondaryIds;
        }
      }

      validated.add(
        ConsolidationCandidateOp(
          id: op.id.isEmpty ? generateId() : op.id,
          kind: op.kind,
          scopeType: op.scopeType,
          ownerId: resolvedOwner,
          targetId: op.targetId,
          targetIds: validatedTargetIds,
          expectedRevision: frozenRevision,
          expectedRevisions: frozenMergeRevisions,
          content: op.content.trim(),
          category: op.category,
          sourceMessageIds: validSources,
          reason: op.reason,
          confidence: op.confidence,
          pinned: false,
          expiresAt: op.expiresAt,
        ),
      );
    }
    return validated;
  }

  bool _isCandidateScopeAllowed(
    ConsolidationCandidateOp op, {
    required EffectiveContextPolicy policy,
    required MemoryConsolidationJob job,
  }) => switch (op.scopeType) {
    MemoryScopeType.global =>
      policy.memoryWriteScope.allowsGlobal && op.ownerId == null,
    MemoryScopeType.assistant =>
      policy.memoryWriteScope.allowsAssistant &&
          job.assistantId != null &&
          op.ownerId == job.assistantId,
    MemoryScopeType.project =>
      policy.memoryWriteScope.allowsProject &&
          job.projectId != null &&
          op.ownerId == job.projectId,
  };

  /// 用户已确认记忆上的任何更新、替换、停用或合并均强制转人工审批，不以模型自报置信度放行。
  Future<bool> _conflictsWithUserConfirmed(ConsolidationCandidateOp op) async {
    final affectedIds = <String>{
      if (op.targetId != null && op.targetId!.isNotEmpty) op.targetId!,
      for (final id in op.targetIds)
        if (id.isNotEmpty) id,
    };
    if (affectedIds.isEmpty) return false;
    for (final id in affectedIds) {
      final entry = await memories.getById(id);
      if (entry != null && entry.isUserConfirmed) {
        return true;
      }
    }
    return false;
  }

  Future<bool> _commitValidatedOp(
    ConsolidationCandidateOp op, {
    required MemoryConsolidationJob job,
    required EffectiveContextPolicy policy,
    String? modelId,
    String? excludeConsolidationJobId,
    String? excludeConsolidationOpId,
  }) async {
    if (!policy.canWriteMemory ||
        !_isCandidateScopeAllowed(op, policy: policy, job: job)) {
      return false;
    }
    final sources = [
      for (final msgId in op.sourceMessageIds)
        MemorySourceRef(
          conversationId: job.conversationId,
          messageId: msgId,
          recordedAt: DateTime.now(),
        ),
    ];
    try {
      switch (op.kind) {
        case ConsolidationCandidateOpKind.create:
          final suppressed = await memories.findMatchingSuppression(
            content: op.content,
            scopeType: op.scopeType,
            ownerId: op.ownerId,
            sourceMessageIds: op.sourceMessageIds,
          );
          if (suppressed != null) return false;
          await memories.add(
            content: op.content,
            scopeType: op.scopeType,
            ownerId: op.ownerId,
            assistantId: op.scopeType == MemoryScopeType.assistant
                ? op.ownerId
                : null,
            category: op.category,
            sourceType: MemorySourceType.consolidated,
            sourceConversationId: job.conversationId,
            sourceMessageId: op.sourceMessageIds.firstOrNull,
            sources: sources,
            expiresAt: op.expiresAt,
            actor: 'dreaming',
          );
        case ConsolidationCandidateOpKind.update:
          if (op.targetId == null || op.expectedRevision == null) return false;
          await memories.update(
            op.targetId!,
            content: op.content,
            category: op.category,
            appendSources: sources,
            expectedRevision: op.expectedRevision,
            expectedScopeType: op.scopeType,
            expectedOwnerId: op.ownerId,
            actor: 'dreaming',
          );
        case ConsolidationCandidateOpKind.replace:
          if (op.targetId == null || op.expectedRevision == null) return false;
          await memories.replace(
            op.targetId!,
            content: op.content,
            expectedRevision: op.expectedRevision!,
            category: op.category,
            appendSources: sources,
            sourceType: MemorySourceType.consolidated,
            expectedScopeType: op.scopeType,
            expectedOwnerId: op.ownerId,
            actor: 'dreaming',
          );
        case ConsolidationCandidateOpKind.merge:
          if (op.targetId == null || op.expectedRevision == null) return false;
          for (final secondaryId in op.targetIds) {
            if (secondaryId != op.targetId &&
                !op.expectedRevisions.containsKey(secondaryId)) {
              return false;
            }
          }
          await memories.merge(
            targetId: op.targetId!,
            mergeIds: op.targetIds,
            mergedContent: op.content,
            expectedTargetRevision: op.expectedRevision,
            expectedMergeRevisions: op.expectedRevisions,
            category: op.category,
            extraSources: sources,
            expectedScopeType: op.scopeType,
            expectedOwnerId: op.ownerId,
            excludeConsolidationJobId: excludeConsolidationJobId,
            excludeConsolidationOpId: excludeConsolidationOpId,
            actor: 'dreaming',
          );
        case ConsolidationCandidateOpKind.disable:
          if (op.targetId == null || op.expectedRevision == null) return false;
          await memories.update(
            op.targetId!,
            enabled: false,
            expectedRevision: op.expectedRevision,
            expectedScopeType: op.scopeType,
            expectedOwnerId: op.ownerId,
            actor: 'dreaming',
          );
        case ConsolidationCandidateOpKind.rebuildSummary:
          await memories.rebuildDeterministicSummary(
            scopeType: op.scopeType,
            ownerId: op.ownerId,
          );
      }
      if (op.kind != ConsolidationCandidateOpKind.rebuildSummary) {
        await memories.rebuildDeterministicSummary(
          scopeType: op.scopeType,
          ownerId: op.ownerId,
        );
      }
      return true;
    } on Failure {
      return false;
    }
  }

  Future<void> _advanceCheckpoint({
    required String conversationId,
    required List<ChatMessage> messages,
    required String versionHash,
  }) async {
    if (messages.isEmpty) return;
    final last = messages.last;
    final existing = await consolidation.getCheckpoint(conversationId);
    await consolidation.saveCheckpoint(
      MemoryConsolidationCheckpoint(
        conversationId: conversationId,
        lastMessageId: last.id,
        lastMessageAt: last.createdAt,
        messageCount: (existing?.messageCount ?? 0) + messages.length,
        versionHash: versionHash,
        updatedAt: DateTime.now(),
      ),
    );
  }

  String _buildConsolidationUserPrompt({
    required List<ChatMessage> messages,
    required List<MemoryEntry> existingMemories,
    required EffectiveContextPolicy policy,
    required String? assistantId,
    required String? projectId,
  }) {
    final allowedScopes = <String>[
      if (policy.memoryWriteScope.allowsAssistant && assistantId != null)
        'assistant',
      if (policy.memoryWriteScope.allowsProject && projectId != null) 'project',
      if (policy.memoryWriteScope.allowsGlobal) 'global',
    ];
    return jsonEncode({
      'allowedScopes': allowedScopes,
      'existingMemories': [
        for (final m in existingMemories.take(40))
          {
            'id': m.id,
            'revision': m.revision,
            'scopeType': m.scopeType.name,
            'category': m.category.name,
            'userConfirmed': m.isUserConfirmed,
            'content': m.content,
          },
      ],
      'incrementalMessages': [
        for (final m in messages)
          {
            'id': m.id,
            'role': m.role.name,
            'createdAt': m.createdAt.toIso8601String(),
            'text': m.text.length <= 1200
                ? m.text
                : '${m.text.substring(0, 1200)}…',
          },
      ],
    });
  }
}

/// 整理模型回执解析结果：显式区分合法空列表与被截断/无效输出。
({List<ConsolidationCandidateOp> ops, bool valid, String? error})
parseConsolidationResponse(
  String rawOutput, {
  String? defaultAssistantId,
  String? defaultProjectId,
  List<String> fallbackMessageIds = const [],
}) {
  final cleaned = _extractJsonObject(rawOutput);
  if (cleaned == null) {
    return (ops: const [], valid: false, error: '整理模型未返回有效的 JSON 对象');
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(cleaned);
  } on FormatException {
    return (ops: const [], valid: false, error: '整理模型返回的 JSON 格式无效或被截断');
  }
  final List<dynamic> rawList;
  if (decoded is Map<String, dynamic> && decoded['operations'] is List) {
    rawList = decoded['operations'] as List;
  } else if (decoded is List) {
    rawList = decoded;
  } else {
    return (ops: const [], valid: false, error: '整理模型回执缺少 operations 列表');
  }

  final ops = <ConsolidationCandidateOp>[];
  for (final item in rawList) {
    if (item is! Map) continue;
    final map = Map<String, dynamic>.from(item);
    final kind = ConsolidationCandidateOpKind.tryParse(map['kind'] as String?);
    if (kind == null) continue;
    final scopeType = MemoryScopeType.fromName(map['scopeType'] as String?);
    final ownerId = switch (scopeType) {
      MemoryScopeType.global => null,
      MemoryScopeType.assistant => defaultAssistantId,
      MemoryScopeType.project => defaultProjectId,
    };
    final msgIds = [
      for (final id in map['sourceMessageIds'] as List? ?? const [])
        if (id is String && id.isNotEmpty) id,
    ];
    final rawExpectedRevs =
        map['expectedRevisions'] as Map? ??
        map['expectedMergeRevisions'] as Map?;
    final expectedRevisions = <String, int>{
      if (rawExpectedRevs != null)
        for (final entry in rawExpectedRevs.entries)
          if (entry.key is String && entry.value is num)
            entry.key as String: (entry.value as num).toInt(),
    };
    ops.add(
      ConsolidationCandidateOp(
        id: generateId(),
        kind: kind,
        scopeType: scopeType,
        ownerId: ownerId,
        targetId: map['targetId'] as String?,
        targetIds: [
          for (final id in map['targetIds'] as List? ?? const [])
            if (id is String && id.isNotEmpty) id,
        ],
        expectedRevision: (map['expectedRevision'] as num?)?.toInt(),
        expectedRevisions: expectedRevisions,
        content: (map['content'] as String? ?? '').trim(),
        category: MemoryCategory.fromName(map['category'] as String?),
        sourceMessageIds: msgIds.isEmpty ? fallbackMessageIds : msgIds,
        reason: (map['reason'] as String? ?? '').trim(),
        confidence: ((map['confidence'] as num?)?.toDouble() ?? 0.75).clamp(
          0.0,
          1.0,
        ),
      ),
    );
  }
  return (ops: ops, valid: true, error: null);
}

/// 从整理模型输出文本中稳健提取结构化候选操作（支持裸 JSON 或 ```json 代码块）。
List<ConsolidationCandidateOp> parseConsolidationCandidateOps(
  String rawOutput, {
  String? defaultAssistantId,
  String? defaultProjectId,
  List<String> fallbackMessageIds = const [],
}) => parseConsolidationResponse(
  rawOutput,
  defaultAssistantId: defaultAssistantId,
  defaultProjectId: defaultProjectId,
  fallbackMessageIds: fallbackMessageIds,
).ops;

String? _extractJsonObject(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final fenced = RegExp(
    r'```(?:json)?\s*([\s\S]*?)```',
    caseSensitive: false,
  ).firstMatch(trimmed);
  final candidate = fenced != null ? fenced.group(1)!.trim() : trimmed;
  final start = candidate.indexOf('{');
  final end = candidate.lastIndexOf('}');
  if (start >= 0 && end > start) return candidate.substring(start, end + 1);
  final arrStart = candidate.indexOf('[');
  final arrEnd = candidate.lastIndexOf(']');
  if (arrStart >= 0 && arrEnd > arrStart) {
    return candidate.substring(arrStart, arrEnd + 1);
  }
  return null;
}

/// 估算单次整理请求的参考美元费用（采用保守轻量模型基准单价；用于每日费用护栏）。
double estimateConsolidationCostUsd(TokenUsage? usage) {
  if (usage == null) return 0.0;
  final prompt = usage.promptTokens ?? 0;
  final output = usage.outputTokens ?? 0;
  // 按参考均值输入 $0.50 / 1M、输出 $1.50 / 1M 估算，用于本地预算保护展示。
  return (prompt * 0.50 + output * 1.50) / 1000000.0;
}

class _ConsolidationOwnershipLost implements Exception {
  const _ConsolidationOwnershipLost();
}

/// 将整理阶段捕获的各类异常格式化为可读、已脱敏的失败原因，避免吞掉 [ProviderError] 上游错误正文。
String _formatConsolidationError(
  Object error, {
  ProviderRuntimeCredentials? creds,
  required String fallback,
}) {
  if (error is ProviderError) {
    final redacted = redactMemoryHistoryText(
      error.displayMessage(
        apiKey: creds?.apiKey ?? '',
        extraSecrets: creds?.redactionSecrets ?? const [],
      ),
    );
    if (redacted.isEmpty || redacted == error.userMessage) {
      return error.userMessage;
    }
    return '${error.userMessage}：$redacted';
  }
  if (error is Failure) {
    final clean = redactMemoryHistoryText(error.userMessage);
    return clean.isEmpty ? fallback : clean;
  }
  if (error is FormatException) {
    final detail = redactMemoryHistoryText(error.message);
    return detail.isEmpty ? '$fallback（响应格式无效）' : '响应格式解析失败：$detail';
  }
  var detail = error.toString().trim();
  if (creds != null) {
    for (final secret in creds.redactionSecrets) {
      if (secret.isNotEmpty) {
        detail = detail.replaceAll(secret, '[redacted]');
      }
    }
  }
  detail = redactMemoryHistoryText(detail);
  if (detail.length > 240) {
    detail = '${detail.substring(0, 240)}…';
  }
  return detail.isEmpty
      ? '$fallback（${error.runtimeType}）'
      : '$fallback（${error.runtimeType}）：$detail';
}
