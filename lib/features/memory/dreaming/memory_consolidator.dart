import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';

import '../../../core/error/failure.dart';
import '../../../core/error/provider_error.dart';
import '../../../core/utils/id.dart';
import '../../../core/utils/logger.dart';
import '../../../data/datasources/local/app_database.dart';
import '../../../data/datasources/local/memory_search_fts.dart';
import '../../../data/datasources/local/secure_key_storage.dart';
import '../../../data/datasources/local/settings_storage.dart';
import '../../../data/models/assistant.dart';
import '../../../data/models/chat_chunk.dart';
import '../../../data/models/chat_message.dart';
import '../../../data/models/chat_request.dart';
import '../../../data/models/memory_consolidation.dart';
import '../../../data/models/memory_entry.dart';
import '../../../data/models/message_part.dart';
import '../../../data/models/model_catalog.dart';
import '../../../data/models/model_cost.dart';
import '../../../data/models/model_request_record.dart';
import '../../../data/models/model_routing.dart';
import '../../../data/models/personalization.dart';
import '../../../data/models/provider_gateway.dart';
import '../../../data/models/provider_profile.dart';
import '../../../data/models/reasoning_effort.dart';
import '../../../data/models/token_usage.dart';
import '../../../data/repositories/agent_context_repository.dart';
import '../../../data/repositories/agent_run_repository.dart';
import '../../../data/repositories/assistant_repository.dart';
import '../../../data/repositories/conversation_repository.dart';
import '../../../data/repositories/memory_consolidation_repository.dart';
import '../../../data/repositories/memory_governance.dart';
import '../../../data/repositories/memory_repository.dart';
import '../../../data/repositories/memory_summary_resolver.dart';
import '../../../data/repositories/model_request_repository.dart';
import '../../../data/repositories/personalization_repository.dart';
import '../../../data/repositories/provider_credential_resolver.dart';
import '../../../data/repositories/provider_profile_repository.dart';
import '../../../providers/ai_provider.dart';
import '../../../providers/provider_factory.dart';
import '../../chat/chat_model_selection.dart';
import '../../tools/memory_history_redaction.dart';
import '../memory_embedding_service.dart';
import 'consolidation_context_selector.dart';
import 'consolidation_heuristics.dart';

part 'memory_consolidator_batch.dart';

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
    this.contextSummaries,
    this.credentials,
    this.settings,
    this.loadModelCatalog,
    this.embeddingService,
    this.clock = DateTime.now,
  });

  final ConversationRepository conversations;
  final AssistantRepository assistants;
  final MemoryRepository memories;
  final PersonalizationRepository personalization;
  final MemoryConsolidationRepository consolidation;
  final ModelRequestRepository requests;
  final AgentRunRepository? runs;
  final AgentContextRepository? contextSummaries;
  final ProviderProfileRepository profiles;
  final SecureKeyStorage keys;
  final ProviderCredentialResolver? credentials;
  final SettingsStorage? settings;
  final Future<ModelCatalog> Function()? loadModelCatalog;
  final MemoryEmbeddingService? embeddingService;
  final AiProvider Function(ProviderProfile, String) buildProvider;
  final DateTime Function() clock;

  AgentRunRepository get _runRepo =>
      runs ?? AgentRunRepository(consolidation.db);

  AgentContextRepository get _summaryRepo =>
      contextSummaries ?? AgentContextRepository(consolidation.db);

  static const int maxInitialScanMessages = 40;
  static const int maxBatchMessages = 40;
  static const int maxConsecutiveFailures = 3;
  static const Duration initialFailureBackoff = Duration(minutes: 2);

  /// 计算同一检查点批次连续失败后的冷却窗口（1 次 2 分钟，2 次 8 分钟，3 次 30 分钟，≥4 次 60 分钟；永不永久拉黑）。
  static Duration failureBackoffForAttempts(int consecutiveFailures) {
    if (consecutiveFailures <= 0) return Duration.zero;
    return switch (consecutiveFailures) {
      1 => initialFailureBackoff,
      2 => const Duration(minutes: 8),
      3 => const Duration(minutes: 30),
      _ => const Duration(minutes: 60),
    };
  }

  static const _systemPrompt =
      '你是长期记忆整理器。根据新增对话片段与已有长期记忆，提取稳定、可复用的用户事实、偏好或项目知识，'
      '去重、合并冲突、淘汰失效条目，并按主题增量维护个人摘要。仅返回严格 JSON 对象，结构为：'
      '{"operations":[{"kind":"create|update|replace|merge|disable|rebuildSummary",'
      '"scopeType":"global|assistant|project","targetId":"可选","targetIds":["可选"],'
      '"expectedRevision":1,"topic":"主题标签（如称呼/职业/偏好/项目）","content":"简洁客观的记忆正文",'
      '"category":"fact|preference|project|experience|assistantKnowledge|other",'
      '"sourceMessageIds":["消息ID"],"reason":"变更原因","confidence":0.85,'
      '"conversationId":"合批模式必填所属会话ID",'
      '"items":[{"topic":"主题","text":"要点","condition":"可选适用条件",'
      '"sourceEntryIds":["条目ID"],"sourceRevisions":{"条目ID":1}}]}]}。'
      '约束：仅提取用户明确陈述或反复体现的稳定信息，不写入临时寒暄或一次性问答；'
      '不得修改、合并、停用或通过新建同义条目绕过 locked=true 的已锁定记忆，摘要中须保留锁定条目原文与适用条件；'
      '不得尝试修改助手人格、全局指令、行为模板或权限开关；'
      '合批模式（batchedMode=true）下各会话独立提取，每条操作只引用所属会话的 sourceMessageIds。'
      '如无需要保存或更新的内容，返回 {"operations":[]}。';

  /// 检查指定会话是否有足够的新增有效消息并按幂等键入队；不扫描临时会话、临时消息或未授权会话。
  ///
  /// 重试冷却与批次幂等去重分离：满批（40 条）连续失败 3 次后仍允许冷却到期后自动重试或手动恢复，
  /// 避免第 41 条消息无法改变首批哈希导致的永久停摆。
  Future<MemoryConsolidationJob?> enqueueConversationIfEligible(
    String conversationId, {
    bool ignoreThreshold = false,
    bool? respectBackoff,
    bool clearFailureCooldown = false,
    DateTime? now,
  }) async {
    final current = now ?? clock();
    final global = await personalization.load();
    if (!global.personalizationEnabled ||
        !global.memoryEnabled ||
        global.memoryWriteDisabled ||
        global.dreaming.updateMode == MemoryUpdateMode.explicitOnly) {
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
      assistantConversationPrivacyEnabled:
          assistant?.conversationPrivacyEnabled ?? false,
      isTemporarySession: conv.isTemporary,
      sessionPolicy: conv.sessionContextPolicy,
      hasProject: conv.projectId != null,
    );
    if (!policy.canRunBackgroundConsolidation) {
      return null;
    }

    var scheduleState = await consolidation.getScheduleState(conversationId);
    if (clearFailureCooldown && scheduleState != null) {
      await consolidation.clearBatchFailure(conversationId, now: current);
      scheduleState = await consolidation.getScheduleState(conversationId);
    }
    final checkpoint = await consolidation.getCheckpoint(conversationId);

    final incremental = _selectIncrementalMessages(
      thread.branch,
      checkpoint: checkpoint,
    );
    if (incremental.isEmpty) {
      if (scheduleState != null && scheduleState.hasPendingWork) {
        await consolidation.clearPendingState(conversationId, now: current);
      }
      return null;
    }
    if (!ignoreThreshold &&
        incremental.length < global.dreaming.messageThreshold) {
      return null;
    }

    // 从检查点之后按时间正序分批处理，避免积压超过批次上限时永久跳过较早的增量消息。
    final batch = incremental.length <= maxBatchMessages
        ? incremental
        : incremental.sublist(0, maxBatchMessages);
    final versionHash = _messagesVersionHash(batch);

    // 跳过明显无新增信息的纯寒暄/确认词批次：直接推进检查点，零模型调用。
    if (ConsolidationHeuristics.isTrivialIncrementalBatch(batch)) {
      final remainingAfterBatch = incremental.length - batch.length;
      await _advanceCheckpoint(
        conversationId: conversationId,
        messages: batch,
        versionHash: versionHash,
        hasMoreBacklog: remainingAfterBatch > 0,
        latestPendingMessageId: remainingAfterBatch > 0
            ? incremental.last.id
            : null,
        remainingPendingCount: remainingAfterBatch,
        now: current,
      );
      if (remainingAfterBatch > 0) {
        return enqueueConversationIfEligible(
          conversationId,
          ignoreThreshold: ignoreThreshold,
          respectBackoff: respectBackoff,
          now: current,
        );
      }
      return null;
    }

    // 重试时机仅受检查点冷却时间控制（与批次幂等去重解耦）；冷却到期后或手动恢复均可再次入队。
    final enforceBackoff = respectBackoff ?? !ignoreThreshold;
    if (enforceBackoff &&
        scheduleState != null &&
        scheduleState.isInRetryCooldown(current)) {
      return null;
    }

    final messageIds = [for (final m in batch) m.id];
    final idempotencyKey = sha256
        .convert(
          utf8.encode(
            '$conversationId|$versionHash|${policy.authorizationFingerprint}',
          ),
        )
        .toString()
        .substring(0, 24);

    final modelHint =
        settings?.readModelRouting().memoryConsolidation ??
        global.dreaming.modelSelection ??
        conv.modelSelectionOverride ??
        assistant?.defaultModelSelection;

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
      modelProfileId: modelHint?.profileId,
      modelId: modelHint?.modelId,
      createdAt: current,
    );
    final result = await consolidation.enqueueIfAbsent(job);
    return result.job;
  }

  /// 判断指定会话是否存在检查点之后的待整理增量消息（纯只读）。
  Future<({bool hasIncremental, int count, String? latestMessageId})>
  inspectPendingIncremental(String conversationId) async {
    final thread = await conversations.getThread(conversationId);
    if (thread == null || thread.conversation.isTemporary) {
      return (hasIncremental: false, count: 0, latestMessageId: null);
    }
    final checkpoint = await consolidation.getCheckpoint(conversationId);
    final incremental = _selectIncrementalMessages(
      thread.branch,
      checkpoint: checkpoint,
    );
    return (
      hasIncremental: incremental.isNotEmpty,
      count: incremental.length,
      latestMessageId: incremental.isEmpty ? null : incremental.last.id,
    );
  }

  /// 手动恢复因故障冷却或积压暂停的会话：清除冷却锁并按序逐批消化完积压。
  Future<ConsolidationRunSummary> retryFailedConversation(
    String conversationId, {
    int maxBatches = 8,
    DateTime? now,
  }) async {
    final current = now ?? clock();
    await consolidation.clearBatchFailure(conversationId, now: current);

    var processed = 0;
    var committed = 0;
    var awaiting = 0;
    var failed = 0;
    for (var i = 0; i < maxBatches; i++) {
      final job = await enqueueConversationIfEligible(
        conversationId,
        ignoreThreshold: true,
        respectBackoff: false,
        now: current,
      );
      if (job == null) break;
      final outcome = await runJob(job.id);
      if (outcome == null) break;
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
          // 失败不越过检查点，停止继续推进后续积压，等待下次冷却到期或再次手动恢复。
          return ConsolidationRunSummary(
            processedJobs: processed,
            committedOps: committed,
            awaitingApprovalOps: awaiting,
            skippedOrFailedJobs: failed,
            message: outcome.errorMessage ?? '整理仍未成功，已保留检查点等待重试',
          );
        default:
          break;
      }
    }
    final msg = awaiting > 0
        ? '已恢复整理，生成 $awaiting 条待审批记忆建议'
        : committed > 0
        ? '已恢复整理，写入 $committed 条记忆'
        : processed > 0
        ? '已按序处理完积压增量'
        : '当前会话暂无待处理积压';
    return ConsolidationRunSummary(
      processedJobs: processed,
      committedOps: committed,
      awaitingApprovalOps: awaiting,
      skippedOrFailedJobs: failed,
      message: msg,
    );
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

    final groups = ConsolidationContextSelector.groupQueuedJobsForExecution(
      queued,
    );
    for (final group in groups) {
      final List<MemoryConsolidationJob> groupOutcomes;
      if (group.length >= 2) {
        groupOutcomes = await _runShortConversationBatch(group);
      } else {
        final single = await runJob(group.single.id);
        groupOutcomes = single == null ? const [] : [single];
      }
      for (final outcome in groupOutcomes) {
        processed++;
        switch (outcome.status) {
          case ConsolidationJobStatus.completed:
            committed += outcome.candidateOps
                .where((op) => op.approved == true)
                .length;
            // 检查点推进后若仍有剩余积压，立即排入下一批以按序消化完 40/41/80 条积压。
            final cp = await consolidation.getCheckpoint(
              outcome.conversationId,
            );
            if (cp != null &&
                cp.pendingLastMessageId != null &&
                cp.dueAt != null &&
                !cp.dueAt!.isAfter(clock())) {
              await enqueueConversationIfEligible(
                outcome.conversationId,
                ignoreThreshold: true,
                respectBackoff: true,
                now: clock(),
              );
            }
          case ConsolidationJobStatus.awaitingApproval:
            awaiting += outcome.pendingOps.length;
            final cp = await consolidation.getCheckpoint(
              outcome.conversationId,
            );
            if (cp != null &&
                cp.pendingLastMessageId != null &&
                cp.dueAt != null &&
                !cp.dueAt!.isAfter(clock())) {
              await enqueueConversationIfEligible(
                outcome.conversationId,
                ignoreThreshold: true,
                respectBackoff: true,
                now: clock(),
              );
            }
          case ConsolidationJobStatus.failed:
          case ConsolidationJobStatus.cancelled:
          case ConsolidationJobStatus.rejected:
            failed++;
          default:
            break;
        }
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
    final startedAt = clock();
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

    Future<void> recordFailureCooldown({
      required String batchHash,
      required String? reason,
    }) async {
      final nowTime = clock();
      final existing = await consolidation.getScheduleState(job.conversationId);
      final nextAttempts =
          existing != null && existing.failedBatchHash == batchHash
          ? existing.consecutiveFailures + 1
          : 1;
      await consolidation.recordBatchFailure(
        conversationId: job.conversationId,
        batchHash: batchHash,
        now: nowTime,
        cooldown: failureBackoffForAttempts(nextAttempts),
        reason: reason,
      );
    }

    Future<void> deferDueToQuotaLimit() async {
      final nowTime = clock();
      final nextDayStart = DateTime(
        nowTime.year,
        nowTime.month,
        nowTime.day + 1,
        0,
        5,
      );
      await consolidation.rescheduleDueAt(
        job.conversationId,
        dueAt: nextDayStart,
        now: nowTime,
      );
    }

    final GlobalPersonalizationSettings global;
    final EffectiveContextPolicy policy;
    final ConversationThread thread;
    final List<ChatMessage> validMessages;
    final String effectiveVersionHash;
    final ProviderProfile targetProfile;
    final String targetModelId;
    final ReasoningEffort targetReasoningEffort;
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
          finishedAt: clock(),
        );
        await consolidation.clearPendingState(job.conversationId, now: clock());
        return await finishIfOwned(done);
      }
      effectiveVersionHash = _messagesVersionHash(validMessages);

      // 纯寒暄/确认词批次跳过模型调用并推进检查点。
      if (ConsolidationHeuristics.isTrivialIncrementalBatch(validMessages)) {
        final allRemaining = _selectIncrementalMessages(
          thread.branch,
          checkpoint: latestCheckpoint,
        );
        final remainingCount = math.max(
          0,
          allRemaining.length - validMessages.length,
        );
        final done = job.copyWith(
          messageIds: [for (final m in validMessages) m.id],
          sourceVersionHash: effectiveVersionHash,
          status: ConsolidationJobStatus.completed,
          candidateOps: const [],
          finishedAt: clock(),
        );
        final settled = await finishIfOwned(done);
        if (settled?.status == ConsolidationJobStatus.completed) {
          await _advanceCheckpoint(
            conversationId: job.conversationId,
            messages: validMessages,
            versionHash: effectiveVersionHash,
            hasMoreBacklog: remainingCount > 0,
            latestPendingMessageId: remainingCount > 0
                ? allRemaining.last.id
                : null,
            remainingPendingCount: remainingCount,
            now: clock(),
          );
        }
        return settled;
      }

      // 每日费用/Token 上限检查：超限延期而非永久卡死。
      final stats = await consolidation.loadStats();
      if (global.dreaming.dailyCostLimitUsd > 0 &&
          stats.todayEstimatedCostUsd >= global.dreaming.dailyCostLimitUsd) {
        final blocked = job.copyWith(
          status: ConsolidationJobStatus.failed,
          errorMessage:
              '已达到今日自动整理费用上限（\$${global.dreaming.dailyCostLimitUsd.toStringAsFixed(2)}），已顺延',
          finishedAt: clock(),
        );
        await deferDueToQuotaLimit();
        return await finishIfOwned(blocked);
      }
      if (global.dreaming.dailyTokenLimit > 0 &&
          stats.todayTotalTokens >= global.dreaming.dailyTokenLimit) {
        final blocked = job.copyWith(
          status: ConsolidationJobStatus.failed,
          errorMessage:
              '已达到今日自动整理 Token 上限（${global.dreaming.dailyTokenLimit}），已顺延',
          finishedAt: clock(),
        );
        await deferDueToQuotaLimit();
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
          finishedAt: clock(),
        );
        await recordFailureCooldown(
          batchHash: effectiveVersionHash,
          reason: resolvedModel.error,
        );
        return await finishIfOwned(failedJob);
      }

      targetProfile = resolvedModel.profile!;
      targetModelId = resolvedModel.modelId!;
      targetReasoningEffort = resolvedModel.reasoningEffort;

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
    ModelCatalog? catalog;
    String? requestId;
    String? promptPayload;
    final texts = <String, String>{};
    TokenUsage? usage;
    String? responseModel;
    final stopwatch = Stopwatch()..start();
    try {
      if (loadModelCatalog != null) {
        try {
          catalog = await loadModelCatalog!();
        } on Object {
          catalog = null;
        }
      }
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
      final existingSummaries = await _loadReadableSummaries(
        scope: readableWritableScope,
        assistantId: job.assistantId,
        projectId: job.projectId,
      );
      final convContextSummaries = await _summaryRepo.list(job.conversationId);
      final suppressions = await memories.listSuppressions();
      final compactionReuse =
          ConsolidationHeuristics.selectCompactionSummaryForIncremental(
            summaries: convContextSummaries,
            branch: preSendThread.branch,
            incremental: preSendValid,
            suppressions: suppressions,
            assistantId: job.assistantId,
            projectId: job.projectId,
          );
      final priorContext =
          ConsolidationContextSelector.selectPriorContextMessages(
            branch: preSendThread.branch,
            incremental: preSendValid,
            suppressions: suppressions,
            assistantId: job.assistantId,
            projectId: job.projectId,
          );
      final selectedMemories =
          ConsolidationContextSelector.selectRelevantExistingMemories(
            existingMemories: existingMemories,
            incrementalMessages: preSendValid,
            compactionSummaryText: compactionReuse?.summaryText,
          );

      promptPayload = _buildConsolidationUserPrompt(
        messages: preSendValid,
        existingMemories: selectedMemories,
        existingSummaries: existingSummaries,
        policy: preSendPolicy,
        assistantId: job.assistantId,
        projectId: job.projectId,
        priorContext: priorContext,
        compactionReuse: compactionReuse,
      );
      final targetModelConfig = targetProfile.models
          .where((m) => m.id == targetModelId)
          .firstOrNull;
      final effectiveMaxOutput = _consolidationMaxOutputTokens(
        targetModelConfig?.maxOutputTokens,
        targetReasoningEffort,
      );
      final chatRequest = ChatRequest(
        modelId: targetModelId,
        systemPrompt: _systemPrompt,
        messages: [
          ResolvedMessage(
            role: ChatRole.user,
            parts: [ResolvedText(promptPayload)],
          ),
        ],
        reasoningEffort: targetReasoningEffort,
        maxOutputTokens: effectiveMaxOutput,
        extraBody: targetModelConfig?.extraBody,
        cacheScope: 'memory:${job.id}',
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
            'priorContextCount': priorContext.length,
            'existingMemoryCount': selectedMemories.length,
            'totalExistingMemoryCount': existingMemories.length,
            'usedCompactionSummary': compactionReuse != null,
            'batchedConversationCount': 1,
          },
          createdAt: clock(),
        ),
      );
      await requests.start(requestId);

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
      final responseText = texts.values.join('\n');
      final fullInputText = '$_systemPrompt\n$promptPayload';
      final effectiveQuotaUsage = _resolveQuotaUsage(
        usage,
        inputText: fullInputText,
        outputText: responseText,
      );
      final estimatedCost = estimateConsolidationCostUsd(
        usage,
        catalog: catalog,
        presetId: targetProfile.presetId,
        requestedModelId: targetModelId,
        responseModelId: responseModel,
        protocol: targetProfile.protocol.name,
        inputText: fullInputText,
        outputText: responseText,
      );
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
          usage: effectiveQuotaUsage,
          latencyMs: latencyMs,
          estimatedCostUsd: estimatedCost,
          errorMessage: unexpectedToolCall
              ? '整理模型返回了非预期的工具调用，未能生成记忆建议'
              : '整理模型输出未正常结束，稍后将重试',
          finishedAt: clock(),
        );
        await recordFailureCooldown(
          batchHash: effectiveVersionHash,
          reason: incompleteJob.errorMessage,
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
          usage: effectiveQuotaUsage,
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
          usage: effectiveQuotaUsage,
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

      final livePolicy = postCheck.policy!;
      final processedMessageIds = [for (final m in postValidMessages) m.id];
      final parsed = parseConsolidationResponse(
        responseText,
        defaultAssistantId: job.assistantId,
        defaultProjectId: job.projectId,
        fallbackMessageIds: processedMessageIds,
      );
      if (!parsed.valid) {
        final invalidJob = job.copyWith(
          status: ConsolidationJobStatus.failed,
          usage: effectiveQuotaUsage,
          latencyMs: latencyMs,
          estimatedCostUsd: estimatedCost,
          errorMessage: parsed.error ?? '整理模型返回内容格式无效或被截断，稍后将重试',
          finishedAt: clock(),
        );
        await recordFailureCooldown(
          batchHash: effectiveVersionHash,
          reason: invalidJob.errorMessage,
        );
        return await finishIfOwned(invalidJob);
      }

      final validatedOps = await _validateCandidateOps(
        parsed.ops,
        job: job,
        policy: livePolicy,
        validMessageIds: processedMessageIds.toSet(),
      );

      // 后台自动提交严格遵循独立的 backgroundUpdateMode（与主会话 memoryWriteApproval 解耦）。
      final canAutoCommit = livePolicy.canAutoCommitBackground;

      // 计算本批成功推进检查点后，当前活跃分支上是否仍有未处理积压消息。
      final postBranchIncremental = _selectIncrementalMessages(
        postCheck.thread!.branch,
        checkpoint: postCheckpoint,
      );
      final processedIdSet = processedMessageIds.toSet();
      final remainingAfterCommit = [
        for (final m in postBranchIncremental)
          if (!processedIdSet.contains(m.id)) m,
      ];
      final hasMoreBacklog = remainingAfterCommit.isNotEmpty;
      final latestPendingId = hasMoreBacklog
          ? remainingAfterCommit.last.id
          : null;
      final remainingPendingCount = remainingAfterCommit.length;

      try {
        final entriesToEmbed = <MemoryEntry>[];
        final idsToCancel = <String>[];
        final committedJob = await memories.db.transaction(() async {
          entriesToEmbed.clear();
          idsToCancel.clear();
          final ownedBeforeCommit = await consolidation.isRunningJobOwned(
            job.id,
            claimToken: claimToken,
          );
          if (!ownedBeforeCommit) {
            throw const _ConsolidationOwnershipLost();
          }

          if (validatedOps.isEmpty) {
            final nowTime = clock();
            final completed = job.copyWith(
              messageIds: processedMessageIds,
              sourceVersionHash: effectiveVersionHash,
              status: ConsolidationJobStatus.completed,
              candidateOps: const [],
              usage: effectiveQuotaUsage,
              latencyMs: latencyMs,
              estimatedCostUsd: estimatedCost,
              finishedAt: nowTime,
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
              hasMoreBacklog: hasMoreBacklog,
              latestPendingMessageId: latestPendingId,
              remainingPendingCount: remainingPendingCount,
              now: nowTime,
            );
            return completed;
          }

          if (!canAutoCommit) {
            final awaitingJob = job.copyWith(
              messageIds: processedMessageIds,
              sourceVersionHash: effectiveVersionHash,
              status: ConsolidationJobStatus.awaitingApproval,
              candidateOps: validatedOps,
              usage: effectiveQuotaUsage,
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
              hasMoreBacklog: hasMoreBacklog,
              latestPendingMessageId: latestPendingId,
              remainingPendingCount: remainingPendingCount,
              now: clock(),
            );
            return awaitingJob;
          }

          // 自动更新模式：常规新增、纠正推断、去重合并与摘要直接提交；
          // 仅涉及 locked 或与已确认/旧不明确认条目存在不可安全消歧冲突的操作转待处理。
          final resolvedByIndex = List<ConsolidationCandidateOp?>.filled(
            validatedOps.length,
            null,
          );
          final mutatedScopes = <(MemoryScopeType, String?)>{};
          final refreshedScopes = <(MemoryScopeType, String?)>{};
          var hasPendingReview = false;

          for (var i = 0; i < validatedOps.length; i++) {
            final op = validatedOps[i];
            if (op.kind == ConsolidationCandidateOpKind.rebuildSummary) {
              continue;
            }
            final reviewCheck = await _requiresManualReviewInAutoMode(op);
            if (reviewCheck.requiresReview) {
              hasPendingReview = true;
              resolvedByIndex[i] = op;
              continue;
            }
            final outcome = await _commitValidatedOp(
              op,
              job: job,
              policy: livePolicy,
              modelId: responseModel ?? targetModelId,
              isManualApproval: false,
              deferSummaryRefresh: true,
            );
            if (outcome.committed) {
              mutatedScopes.add((op.scopeType, op.ownerId));
              if (outcome.mutatedEntry != null) {
                entriesToEmbed.add(outcome.mutatedEntry!);
              }
              if (outcome.cancelledIds.isNotEmpty) {
                idsToCancel.addAll(outcome.cancelledIds);
              }
            }
            resolvedByIndex[i] = op.copyWith(
              approved: outcome.committed,
              resolutionStatus: outcome.status,
              resolutionDetail: outcome.detail,
            );
          }

          for (var i = 0; i < validatedOps.length; i++) {
            final op = validatedOps[i];
            if (op.kind != ConsolidationCandidateOpKind.rebuildSummary) {
              continue;
            }
            final outcome = await _commitValidatedOp(
              op,
              job: job,
              policy: livePolicy,
              modelId: responseModel ?? targetModelId,
              isManualApproval: false,
              proposedSummaryItems: parsed.summaryItemsByOpId[op.id],
            );
            if (outcome.committed) {
              refreshedScopes.add((op.scopeType, op.ownerId));
            }
            resolvedByIndex[i] = op.copyWith(
              approved: outcome.committed,
              resolutionStatus: outcome.status,
              resolutionDetail: outcome.detail,
            );
          }

          for (final scope in mutatedScopes) {
            if (refreshedScopes.contains(scope)) continue;
            await _refreshStructuredSummaryTx(
              scopeType: scope.$1,
              ownerId: scope.$2,
              sourceModel: 'local-deterministic',
            );
          }

          final nextOps = [
            for (var i = 0; i < validatedOps.length; i++)
              resolvedByIndex[i] ?? validatedOps[i],
          ];

          final nowTime = clock();
          final finalJob = job.copyWith(
            messageIds: processedMessageIds,
            sourceVersionHash: effectiveVersionHash,
            status: hasPendingReview
                ? ConsolidationJobStatus.awaitingApproval
                : ConsolidationJobStatus.completed,
            candidateOps: nextOps,
            usage: effectiveQuotaUsage,
            latencyMs: latencyMs,
            estimatedCostUsd: estimatedCost,
            finishedAt: hasPendingReview ? null : nowTime,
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
            hasMoreBacklog: hasMoreBacklog,
            latestPendingMessageId: latestPendingId,
            remainingPendingCount: remainingPendingCount,
            now: nowTime,
          );
          return finalJob;
        });
        _dispatchPostCommitEmbeddings(entriesToEmbed, idsToCancel);
        return committedJob;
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
      final partialOutput = texts.values.join('\n');
      final hasUsageOrPartial = usage != null || partialOutput.isNotEmpty;
      final fullInputText = promptPayload == null
          ? null
          : '$_systemPrompt\n$promptPayload';
      final failedJob = job.copyWith(
        status: ConsolidationJobStatus.failed,
        usage: hasUsageOrPartial
            ? _resolveQuotaUsage(
                usage,
                inputText: fullInputText,
                outputText: partialOutput,
              )
            : null,
        latencyMs: stopwatch.elapsedMilliseconds,
        estimatedCostUsd: hasUsageOrPartial
            ? estimateConsolidationCostUsd(
                usage,
                catalog: catalog,
                presetId: targetProfile.presetId,
                requestedModelId: targetModelId,
                responseModelId: responseModel,
                protocol: targetProfile.protocol.name,
                inputText: fullInputText,
                outputText: partialOutput,
              )
            : null,
        errorMessage: _formatConsolidationError(
          error,
          creds: creds,
          fallback: '自动整理请求失败',
        ),
        finishedAt: clock(),
      );
      await recordFailureCooldown(
        batchHash: effectiveVersionHash,
        reason: failedJob.errorMessage,
      );
      return finishIfOwned(failedJob);
    } finally {
      closeAiProvider(provider);
    }
  }

  /// 用户批准单条待审批整理候选并事务提交（同一任务内串行执行，且实时复核授权、来源非临时、抑制、锁定与目标版本）。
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
        if (check.policy == null ||
            !check.policy!.canApproveBackgroundCandidates) {
          throw const OperationFailure('当前记忆写入策略已停用，无法提交该候选');
        }

        final op = job.candidateOps[idx];
        if (!_isCandidateScopeAllowed(op, policy: check.policy!, job: job)) {
          throw const OperationFailure('目标记忆作用域已超出当前允许写入范围，无法提交该候选');
        }

        // 审批提交前复核来源消息仍完整位于当前活跃分支、非临时消息且正文未变化。
        final currentBranch = check.thread!.branch;
        final wantedIds = job.messageIds.toSet();
        final hasTemporarySource = currentBranch.any(
          (m) => wantedIds.contains(m.id) && m.wasTemporary,
        );
        if (hasTemporarySource) {
          await consolidation.recordCandidateOpDecision(
            jobId: jobId,
            opId: opId,
            approved: false,
            resolutionStatus: CandidateOpResolutionStatus.invalidated,
            resolutionDetail: '来源消息属于临时会话内容，不可写入长期记忆',
          );
          return false;
        }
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
            resolutionStatus: CandidateOpResolutionStatus.expired,
            resolutionDetail: '来源对话分支或消息内容已变化，该建议已过期',
          );
          return false;
        }

        MemoryEntry? entryToEmbed;
        var idsToCancel = const <String>[];
        final committed = await memories.db.transaction(() async {
          entryToEmbed = null;
          idsToCancel = const [];
          final outcome = await _commitValidatedOp(
            op,
            job: job,
            policy: check.policy!,
            modelId: job.modelId,
            isManualApproval: true,
            excludeConsolidationJobId: jobId,
            excludeConsolidationOpId: opId,
          );
          final recorded = await consolidation.recordCandidateOpDecision(
            jobId: jobId,
            opId: opId,
            approved: outcome.committed,
            resolutionStatus: outcome.status,
            resolutionDetail: outcome.detail,
          );
          if (!recorded) {
            throw const OperationFailure('候选审批状态已变更，请刷新后重试');
          }
          if (outcome.committed) {
            entryToEmbed = outcome.mutatedEntry;
            idsToCancel = outcome.cancelledIds;
          }
          return outcome.committed;
        });
        if (committed) {
          _dispatchPostCommitEmbeddings(
            entryToEmbed == null ? const [] : [entryToEmbed!],
            idsToCancel,
          );
        }
        return committed;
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
      resolutionStatus: CandidateOpResolutionStatus.rejected,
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
    if (global.memoryWriteDisabled) {
      return (
        cancelReason: '全局已禁止记忆写入',
        global: global,
        policy: null,
        thread: null,
      );
    }
    if (!allowWhenDreamingOff &&
        global.dreaming.updateMode == MemoryUpdateMode.explicitOnly) {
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
      assistantConversationPrivacyEnabled:
          assistant?.conversationPrivacyEnabled ?? false,
      isTemporarySession: thread.conversation.isTemporary,
      sessionPolicy: thread.conversation.sessionContextPolicy,
      hasProject: job.projectId != null,
    );
    final frozen = job.scopeSnapshot.isNotEmpty
        ? EffectiveContextPolicy.fromJson(job.scopeSnapshot)
        : null;
    final effective = frozen == null ? live : frozen.intersect(live);
    final authorized = allowWhenDreamingOff
        ? effective.canApproveBackgroundCandidates
        : effective.canRunBackgroundConsolidation;
    if (!authorized) {
      return (
        cancelReason: allowWhenDreamingOff
            ? '当前记忆写入已被禁止或范围已关闭，无法提交该候选'
            : '助手或会话策略已收紧，禁止自动整理写入',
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

  Future<
    ({
      ProviderProfile? profile,
      String? modelId,
      ReasoningEffort reasoningEffort,
      String? error,
    })
  >
  _resolveConsolidationModel({
    required GlobalPersonalizationSettings global,
    required ConversationThread thread,
    required String? assistantId,
    required List<ChatMessage> messages,
  }) async {
    final allProfiles = await profiles.listProfiles();
    if (allProfiles.isEmpty) {
      return (
        profile: null,
        modelId: null,
        reasoningEffort: ReasoningEffort.off,
        error: '尚未配置可用模型服务商',
      );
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
          reasoningEffort: ReasoningEffort.off,
          error: '本批对话涉及多个模型服务商，未开启跨服务商传输授权',
        );
      }
      if (sourceInfo.hasUnattributedMessage || sourceProfileIds.isEmpty) {
        return (
          profile: null,
          modelId: null,
          reasoningEffort: ReasoningEffort.off,
          error: '批次中存在无法确认来源服务商的消息，未开启跨服务商传输授权',
        );
      }
    }
    final requiredProfileId = sourceProfileIds.length == 1
        ? sourceProfileIds.single
        : null;

    // 优先读取按用途模型路由 memoryConsolidation；仅在尚未迁移且未绑定时一次性回退旧 dreaming.modelSelection。
    var routing = settings?.readModelRouting() ?? const ModelRoutingConfig();
    if (!routing.memoryConsolidationMigrated &&
        routing.memoryConsolidation == null &&
        global.dreaming.modelSelection != null) {
      final migrated = routing.withBinding(
        ModelRoutingRole.memoryConsolidation,
        global.dreaming.modelSelection,
      );
      if (settings != null) {
        try {
          await settings!.writeModelRouting(migrated);
        } on Object {
          // 路由持久化失败时本次仍沿用已解析的回退值，不阻断整理。
        }
      }
      routing = migrated;
    }

    ModelCatalog? catalog;
    if (loadModelCatalog != null) {
      try {
        catalog = await loadModelCatalog!();
      } on Object {
        catalog = null;
      }
    }
    final resolvedRole = resolveModelRole(
      role: ModelRoutingRole.memoryConsolidation,
      routing: routing,
      profiles: allProfiles,
      catalog: catalog,
    );
    if (resolvedRole.isUnavailable) {
      return (
        profile: null,
        modelId: null,
        reasoningEffort: ReasoningEffort.off,
        error: resolvedRole.unavailableReason ?? '指定的整理模型不可用',
      );
    }
    if (resolvedRole.isResolved && resolvedRole.selection != null) {
      final target = resolvedRole.selection!.profile;
      final modelId = resolvedRole.selection!.model;
      if (!global.dreaming.allowCrossProvider &&
          requiredProfileId != null &&
          target.id != requiredProfileId) {
        return (
          profile: null,
          modelId: null,
          reasoningEffort: ReasoningEffort.off,
          error: '整理模型与原会话属于不同服务商，未开启跨服务商传输授权',
        );
      }
      return (
        profile: target,
        modelId: modelId,
        reasoningEffort: resolvedRole.selection!.effort,
        error: null,
      );
    }

    bool isModelUsable(ProviderProfile profile, String modelId) {
      if (modelId.trim().isEmpty) return false;
      final matched = profile.models.where((m) => m.id == modelId).firstOrNull;
      if (matched != null && !matched.enabled) return false;
      return true;
    }

    String? pickModelFor(ProviderProfile profile) {
      final override = thread.conversation.modelSelectionOverride;
      if (override != null &&
          override.profileId == profile.id &&
          isModelUsable(profile, override.modelId)) {
        return override.modelId;
      }
      if (profile.defaultModel != null &&
          isModelUsable(profile, profile.defaultModel!)) {
        return profile.defaultModel;
      }
      return profile.models.where((m) => m.enabled).firstOrNull?.id;
    }

    // 跟随模式下优先关闭思考以节省开销；若目标模型目录声明不支持关闭，自动收敛至其最低支持档位。
    ReasoningEffort fallbackEffortFor(ProviderProfile profile, String modelId) {
      final described = describeChatModelSelection(
        profile: profile,
        model: modelId,
        effort: ReasoningEffort.off,
        catalog: catalog,
      );
      return described.supportsReasoning
          ? described.effort
          : ReasoningEffort.off;
    }

    // 未独立指定整理模型时，优先沿用同服务商的默认或会话模型；未开启跨服务商授权时禁止跨商回退。
    if (requiredProfileId != null) {
      final sameProfile = byId[requiredProfileId];
      if (sameProfile != null) {
        final modelId = pickModelFor(sameProfile);
        if (modelId != null && modelId.isNotEmpty) {
          return (
            profile: sameProfile,
            modelId: modelId,
            reasoningEffort: fallbackEffortFor(sameProfile, modelId),
            error: null,
          );
        }
      }
      if (!global.dreaming.allowCrossProvider) {
        return (
          profile: null,
          modelId: null,
          reasoningEffort: ReasoningEffort.off,
          error: '原会话服务商不可用，未开启跨服务商传输授权，无法回退到其他服务商',
        );
      }
    }

    if (!global.dreaming.allowCrossProvider) {
      return (
        profile: null,
        modelId: null,
        reasoningEffort: ReasoningEffort.off,
        error: '无法确认原会话服务商，未开启跨服务商传输授权',
      );
    }

    for (final candidate in allProfiles) {
      final modelId = pickModelFor(candidate);
      if (modelId != null && modelId.isNotEmpty) {
        return (
          profile: candidate,
          modelId: modelId,
          reasoningEffort: fallbackEffortFor(candidate, modelId),
          error: null,
        );
      }
    }
    return (
      profile: null,
      modelId: null,
      reasoningEffort: ReasoningEffort.off,
      error: '缺少可用的整理模型',
    );
  }

  /// 记忆整理的输出 token 预算：关闭思考时默认 4096（足以容纳多会话批处理 JSON）；
  /// 开启思考时为内部推理预留更充裕的预算（low/medium 默认 8192），防止长噪声对话下 JSON 输出被思考截断。
  int _consolidationMaxOutputTokens(
    int? configuredMaxOutput,
    ReasoningEffort effort,
  ) {
    if (effort == ReasoningEffort.off) {
      return (configuredMaxOutput ?? 4096).clamp(256, 4096);
    }
    final defaultBudget = switch (effort) {
      ReasoningEffort.off => 4096,
      ReasoningEffort.low || ReasoningEffort.medium => 8192,
      ReasoningEffort.high ||
      ReasoningEffort.xhigh ||
      ReasoningEffort.max => 16384,
    };
    return (configuredMaxOutput ?? defaultBudget).clamp(256, 16384);
  }

  /// 仅筛选当前分支中已完成、非临时（`wasTemporary == false`）且位于检查点之后的有效对话消息。
  List<ChatMessage> _selectIncrementalMessages(
    List<ChatMessage> branch, {
    required MemoryConsolidationCheckpoint? checkpoint,
  }) {
    bool isEligible(ChatMessage m) =>
        !m.wasTemporary &&
        (m.role == ChatRole.user || m.role == ChatRole.assistant) &&
        m.status == MessageStatus.completed &&
        m.text.trim().isNotEmpty;

    if (checkpoint == null || checkpoint.lastMessageId == null) {
      return [
        for (final m in branch)
          if (isEligible(m)) m,
      ];
    }
    // 先在完整分支中定位锚点消息（允许锚点本身是恢复普通模式前留下的临时消息），仅截取其后的非临时消息。
    final anchorIndex = branch.indexWhere(
      (m) => m.id == checkpoint.lastMessageId,
    );
    if (anchorIndex >= 0) {
      if (anchorIndex + 1 >= branch.length) return const [];
      return [
        for (final m in branch.sublist(anchorIndex + 1))
          if (isEligible(m)) m,
      ];
    }
    final eligible = [
      for (final m in branch)
        if (isEligible(m)) m,
    ];
    if (eligible.isEmpty || checkpoint.lastMessageAt == null) {
      return eligible;
    }
    return eligible
        .where((m) => m.createdAt.isAfter(checkpoint.lastMessageAt!))
        .toList();
  }

  List<ChatMessage> _resolveJobMessages(
    List<ChatMessage> branch,
    List<String> messageIds,
  ) {
    final wanted = messageIds.toSet();
    return [
      for (final m in branch)
        if (wanted.contains(m.id) &&
            !m.wasTemporary &&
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
          topic: op.topic.trim(),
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

  /// 评估 `autoUpdate` 模式下该候选是否触及保护边界并必须转待处理：
  /// - 任何目标（主条目或合并次级条目）命中 `locked`、`isUserConfirmed` 或 `legacyConfirmationUnknown`；
  /// - 新增或改写正文/主题时与同作用域已锁定或已确认条目构成同主题单值冲突或高相似同义绕过。
  Future<({bool requiresReview, String? reason})>
  _requiresManualReviewInAutoMode(ConsolidationCandidateOp op) async {
    if (op.kind == ConsolidationCandidateOpKind.rebuildSummary) {
      return (requiresReview: false, reason: null);
    }
    final affectedIds = <String>{
      if (op.targetId != null && op.targetId!.isNotEmpty) op.targetId!,
      for (final id in op.targetIds)
        if (id.isNotEmpty) id,
    };
    for (final id in affectedIds) {
      final entry = await memories.getById(id);
      if (entry == null) continue;
      if (entry.locked) {
        return (requiresReview: true, reason: '涉及已锁定记忆，后台无权自动改写');
      }
      if (entry.isProtectedFromBackgroundOverwrite) {
        return (requiresReview: true, reason: '涉及已确认记忆，需确认后更改');
      }
    }

    // 防止通过新建或修改非确认条目来同义/同主题绕过锁定或已确认事实。
    if (op.kind != ConsolidationCandidateOpKind.disable &&
        op.content.trim().isNotEmpty) {
      final scopeEntries = await _loadActiveScopeEntries(
        scopeType: op.scopeType,
        ownerId: op.ownerId,
      );
      final normalizedOpTopic = _normalizeTopicKey(op.topic);
      for (final existing in scopeEntries) {
        if (affectedIds.contains(existing.id)) continue;
        if (!existing.isProtectedFromBackgroundOverwrite) continue;

        final existingTopic = _normalizeTopicKey(_resolveEntryTopic(existing));
        final sameTopic =
            normalizedOpTopic.isNotEmpty &&
            existingTopic.isNotEmpty &&
            normalizedOpTopic == existingTopic;
        final similarity = lexicalSemanticSimilarity(
          op.content,
          existing.content,
        );

        if (existing.locked) {
          if (sameTopic || similarity >= 0.45) {
            return (requiresReview: true, reason: '与已锁定记忆同主题或内容冲突，禁止后台绕过写入');
          }
          continue;
        }
        // 已确认或 v26 来源不明条目：仅单值身份维度同主题冲突或高相似同义冲突时留待处理，常规新事实零审批。
        if ((sameTopic && _isSingleValuedIdentityTopic(normalizedOpTopic)) ||
            similarity >= 0.55) {
          return (requiresReview: true, reason: '与已确认记忆存在潜在冲突，留待处理');
        }
      }
    }
    return (requiresReview: false, reason: null);
  }

  Future<_CommitOpOutcome> _commitValidatedOp(
    ConsolidationCandidateOp op, {
    required MemoryConsolidationJob job,
    required EffectiveContextPolicy policy,
    required bool isManualApproval,
    String? modelId,
    String? excludeConsolidationJobId,
    String? excludeConsolidationOpId,
    bool deferSummaryRefresh = false,
    List<MemorySummaryItem>? proposedSummaryItems,
  }) async {
    final authorized = isManualApproval
        ? policy.canApproveBackgroundCandidates
        : policy.canAutoCommitBackground;
    if (!authorized ||
        !_isCandidateScopeAllowed(op, policy: policy, job: job)) {
      return const _CommitOpOutcome(
        committed: false,
        status: CandidateOpResolutionStatus.invalidated,
        detail: '当前记忆写入策略或作用域不允许提交该建议',
      );
    }

    final now = DateTime.now();
    final approvedAt = isManualApproval ? now : null;
    final sources = [
      for (final msgId in op.sourceMessageIds)
        MemorySourceRef(
          conversationId: job.conversationId,
          messageId: msgId,
          recordedAt: now,
        ),
    ];

    try {
      // 对所有写入正文的候选统一复查遗忘抑制，防止审批或更新阶段复活已遗忘主题。
      if (op.kind == ConsolidationCandidateOpKind.create ||
          op.kind == ConsolidationCandidateOpKind.update ||
          op.kind == ConsolidationCandidateOpKind.replace ||
          op.kind == ConsolidationCandidateOpKind.merge) {
        final suppressed = await memories.findMatchingSuppression(
          content: op.content,
          scopeType: op.scopeType,
          ownerId: op.ownerId,
          sourceMessageIds: op.sourceMessageIds,
        );
        if (suppressed != null) {
          return _CommitOpOutcome(
            committed: false,
            status: CandidateOpResolutionStatus.invalidated,
            detail: '命中遗忘抑制记录（${suppressed.topicLabel}），已阻止写入',
          );
        }
      }

      // 针对已有条目的修改在写入前统一校验目标存在、作用域、锁定状态与乐观锁版本（含合并次级项）。
      if (op.kind == ConsolidationCandidateOpKind.update ||
          op.kind == ConsolidationCandidateOpKind.replace ||
          op.kind == ConsolidationCandidateOpKind.disable ||
          op.kind == ConsolidationCandidateOpKind.merge) {
        if (op.targetId == null ||
            op.targetId!.isEmpty ||
            op.expectedRevision == null) {
          return const _CommitOpOutcome(
            committed: false,
            status: CandidateOpResolutionStatus.expired,
            detail: '候选缺少目标记忆标识或版本快照，已过期',
          );
        }
        final target = await memories.getById(op.targetId!);
        if (target == null) {
          return const _CommitOpOutcome(
            committed: false,
            status: CandidateOpResolutionStatus.expired,
            detail: '目标记忆已删除，该建议已过期',
          );
        }
        if (target.scopeType != op.scopeType || target.ownerId != op.ownerId) {
          return const _CommitOpOutcome(
            committed: false,
            status: CandidateOpResolutionStatus.invalidated,
            detail: '目标记忆作用域已不匹配',
          );
        }
        if (target.locked) {
          return const _CommitOpOutcome(
            committed: false,
            status: CandidateOpResolutionStatus.invalidated,
            detail: '目标记忆已锁定，后台候选不可覆盖',
          );
        }
        if (target.revision != op.expectedRevision) {
          return _CommitOpOutcome(
            committed: false,
            status: CandidateOpResolutionStatus.expired,
            detail: '目标记忆已更新（当前 v${target.revision}），该建议已过期',
          );
        }
        if (op.kind == ConsolidationCandidateOpKind.merge) {
          for (final secondaryId in op.targetIds) {
            if (secondaryId == op.targetId) continue;
            final expectedOtherRev = op.expectedRevisions[secondaryId];
            if (expectedOtherRev == null) {
              return const _CommitOpOutcome(
                committed: false,
                status: CandidateOpResolutionStatus.expired,
                detail: '待合并条目的版本快照缺失，该建议已过期',
              );
            }
            final secondary = await memories.getById(secondaryId);
            if (secondary == null) {
              return const _CommitOpOutcome(
                committed: false,
                status: CandidateOpResolutionStatus.expired,
                detail: '待合并记忆已删除，该建议已过期',
              );
            }
            if (secondary.scopeType != op.scopeType ||
                secondary.ownerId != op.ownerId) {
              return const _CommitOpOutcome(
                committed: false,
                status: CandidateOpResolutionStatus.invalidated,
                detail: '待合并记忆作用域已不匹配',
              );
            }
            if (secondary.locked) {
              return const _CommitOpOutcome(
                committed: false,
                status: CandidateOpResolutionStatus.invalidated,
                detail: '待合并记忆已锁定，后台候选不可合并覆盖',
              );
            }
            if (secondary.revision != expectedOtherRev) {
              return _CommitOpOutcome(
                committed: false,
                status: CandidateOpResolutionStatus.expired,
                detail: '待合并记忆已更新（当前 v${secondary.revision}），该建议已过期',
              );
            }
          }
        }
      }

      MemoryEntry? mutatedEntry;
      var cancelledIds = const <String>[];
      switch (op.kind) {
        case ConsolidationCandidateOpKind.create:
          final conflicts = await memories.findConflicts(
            content: op.content,
            scopeType: op.scopeType,
            ownerId: op.ownerId,
            threshold: 0.92,
          );
          if (conflicts.any((c) => c.isExactDuplicate)) {
            return const _CommitOpOutcome(
              committed: false,
              status: CandidateOpResolutionStatus.invalidated,
              detail: '已存在相同内容的长期记忆，无需重复写入',
            );
          }
          // 后台按来源消息 ID 去重：主会话已保存或重试已落库的同来源事实不再重复新建。
          if (op.sourceMessageIds.isNotEmpty) {
            final opSourceSet = op.sourceMessageIds.toSet();
            final scopeEntries = await _loadActiveScopeEntries(
              scopeType: op.scopeType,
              ownerId: op.ownerId,
              now: clock(),
            );
            final normalizedOpTopic = _normalizeTopicKey(op.topic);
            final sameSourceExists = scopeEntries.any((entry) {
              final entryMsgIds = <String>{
                if (entry.sourceMessageId != null) entry.sourceMessageId!,
                for (final s in entry.effectiveSources)
                  if (s.messageId != null) s.messageId!,
              };
              if (!entryMsgIds.any(opSourceSet.contains)) return false;
              if (normalizedOpTopic.isNotEmpty &&
                  _normalizeTopicKey(entry.topic) == normalizedOpTopic) {
                return true;
              }
              return entry.category == op.category &&
                  lexicalSemanticSimilarity(entry.content, op.content) >= 0.45;
            });
            if (sameSourceExists) {
              return const _CommitOpOutcome(
                committed: false,
                status: CandidateOpResolutionStatus.invalidated,
                detail: '同来源消息对应记忆已保存，按来源去重跳过',
              );
            }
          }
          mutatedEntry = await memories.add(
            content: op.content,
            scopeType: op.scopeType,
            ownerId: op.ownerId,
            assistantId: op.scopeType == MemoryScopeType.assistant
                ? op.ownerId
                : null,
            category: op.category,
            topic: op.topic,
            sourceType: MemorySourceType.consolidated,
            sourceConversationId: job.conversationId,
            sourceMessageId: op.sourceMessageIds.firstOrNull,
            sources: sources,
            expiresAt: op.expiresAt,
            confirmedAt: approvedAt,
            checkSuppression: true,
            batchId: job.id,
            actor: 'dreaming',
          );
        case ConsolidationCandidateOpKind.update:
          mutatedEntry = await memories.update(
            op.targetId!,
            content: op.content,
            category: op.category,
            topic: op.topic.isNotEmpty ? op.topic : null,
            appendSources: sources,
            confirmedAt: approvedAt,
            expectedRevision: op.expectedRevision,
            expectedScopeType: op.scopeType,
            expectedOwnerId: op.ownerId,
            respectLock: true,
            checkSuppression: true,
            excludeConsolidationJobId: excludeConsolidationJobId,
            excludeConsolidationOpId: excludeConsolidationOpId,
            batchId: job.id,
            actor: 'dreaming',
          );
        case ConsolidationCandidateOpKind.replace:
          mutatedEntry = await memories.replace(
            op.targetId!,
            content: op.content,
            expectedRevision: op.expectedRevision!,
            category: op.category,
            topic: op.topic.isNotEmpty ? op.topic : null,
            appendSources: sources,
            sourceType: MemorySourceType.consolidated,
            confirmedAt: approvedAt,
            expectedScopeType: op.scopeType,
            expectedOwnerId: op.ownerId,
            respectLock: true,
            checkSuppression: true,
            excludeConsolidationJobId: excludeConsolidationJobId,
            excludeConsolidationOpId: excludeConsolidationOpId,
            batchId: job.id,
            actor: 'dreaming',
          );
        case ConsolidationCandidateOpKind.merge:
          mutatedEntry = await memories.merge(
            targetId: op.targetId!,
            mergeIds: op.targetIds,
            mergedContent: op.content,
            expectedTargetRevision: op.expectedRevision,
            expectedMergeRevisions: op.expectedRevisions,
            category: op.category,
            topic: op.topic.isNotEmpty ? op.topic : null,
            extraSources: sources,
            sourceType: MemorySourceType.consolidated,
            confirmedAt: approvedAt,
            expectedScopeType: op.scopeType,
            expectedOwnerId: op.ownerId,
            respectLock: true,
            checkSuppression: true,
            excludeConsolidationJobId: excludeConsolidationJobId,
            excludeConsolidationOpId: excludeConsolidationOpId,
            batchId: job.id,
            actor: 'dreaming',
          );
          cancelledIds = op.targetIds;
        case ConsolidationCandidateOpKind.disable:
          await memories.update(
            op.targetId!,
            enabled: false,
            confirmedAt: approvedAt,
            expectedRevision: op.expectedRevision,
            expectedScopeType: op.scopeType,
            expectedOwnerId: op.ownerId,
            respectLock: true,
            excludeConsolidationJobId: excludeConsolidationJobId,
            excludeConsolidationOpId: excludeConsolidationOpId,
            batchId: job.id,
            actor: 'dreaming',
          );
          cancelledIds = [op.targetId!];
        case ConsolidationCandidateOpKind.rebuildSummary:
          await _refreshStructuredSummaryTx(
            scopeType: op.scopeType,
            ownerId: op.ownerId,
            proposedItems: proposedSummaryItems,
            sourceModel: modelId ?? 'local-deterministic',
          );
      }

      if (op.kind != ConsolidationCandidateOpKind.rebuildSummary &&
          !deferSummaryRefresh) {
        await _refreshStructuredSummaryTx(
          scopeType: op.scopeType,
          ownerId: op.ownerId,
          sourceModel: 'local-deterministic',
        );
      }
      return _CommitOpOutcome(
        committed: true,
        status: CandidateOpResolutionStatus.approved,
        mutatedEntry: mutatedEntry,
        cancelledIds: cancelledIds,
      );
    } on Failure catch (error) {
      return _CommitOpOutcome(
        committed: false,
        status: CandidateOpResolutionStatus.failed,
        detail: _formatConsolidationError(error, fallback: '提交记忆候选失败'),
      );
    }
  }

  /// 查询单个作用域内已提交、已启用且未过期的有效记忆条目（严格隔离全局/助手/项目）。
  Future<List<MemoryEntry>> _loadActiveScopeEntries({
    required MemoryScopeType scopeType,
    String? ownerId,
    DateTime? now,
  }) async {
    final normalizedOwner = scopeType == MemoryScopeType.global
        ? null
        : ownerId;
    if (scopeType != MemoryScopeType.global &&
        (normalizedOwner == null || normalizedOwner.trim().isEmpty)) {
      return const [];
    }
    final rows =
        await (memories.db.select(memories.db.memoryEntries)
              ..where(
                (t) =>
                    t.scopeType.equals(scopeType.name) &
                    (normalizedOwner == null
                        ? t.ownerId.isNull()
                        : t.ownerId.equals(normalizedOwner)) &
                    t.enabled.equals(true),
              )
              ..orderBy([
                (t) => OrderingTerm.desc(t.locked),
                (t) => OrderingTerm.desc(t.pinned),
                (t) => OrderingTerm.desc(t.updatedAt),
              ]))
            .get();
    final current = now ?? DateTime.now();
    return [
      for (final row in rows)
        if (!memoryEntryFromRow(row).isExpiredAt(current))
          memoryEntryFromRow(row),
    ];
  }

  /// 仅按读写交集作用域加载现有结构化摘要要点，供整理模型增量更新且绝不泄漏无权读取的作用域。
  Future<Map<String, List<Map<String, dynamic>>>> _loadReadableSummaries({
    required MemoryAccessScope scope,
    required String? assistantId,
    required String? projectId,
  }) async {
    if (scope == MemoryAccessScope.none) return const {};
    final targets = <(MemoryScopeType, String?)>[
      if (scope.allowsGlobal) (MemoryScopeType.global, null),
      if (scope.allowsAssistant && assistantId != null)
        (MemoryScopeType.assistant, assistantId),
      if (scope.allowsProject && projectId != null)
        (MemoryScopeType.project, projectId),
    ];
    final result = <String, List<Map<String, dynamic>>>{};
    for (final (scopeType, ownerId) in targets) {
      final existing = await _loadSummaryRow(
        scopeType: scopeType,
        ownerId: ownerId,
      );
      if (existing == null) continue;
      final active = await _loadActiveScopeEntries(
        scopeType: scopeType,
        ownerId: ownerId,
      );
      if (active.isEmpty) continue;
      final byId = {for (final e in active) e.id: e};
      final items = _decodeSummaryItems(existing.structuredItemsJson)
          .where((item) => _isSummaryItemValid(item, byId))
          .toList();
      if (items.isEmpty) continue;
      result[scopeType.name] = [for (final item in items) item.toJson()];
    }
    return result;
  }

  Future<MemorySummaryRow?> _loadSummaryRow({
    required MemoryScopeType scopeType,
    String? ownerId,
  }) async {
    final normalizedOwner = scopeType == MemoryScopeType.global
        ? null
        : ownerId?.trim();
    if (scopeType != MemoryScopeType.global &&
        (normalizedOwner == null || normalizedOwner.isEmpty)) {
      return null;
    }
    final key = memorySummaryScopeKey(scopeType, normalizedOwner);
    final byKey = await (memories.db.select(
      memories.db.memorySummaries,
    )..where((t) => t.scopeKey.equals(key))).getSingleOrNull();
    if (byKey != null) return byKey;
    return (memories.db.select(memories.db.memorySummaries)
          ..where(
            (t) =>
                t.scopeType.equals(scopeType.name) &
                (normalizedOwner == null
                    ? t.ownerId.isNull()
                    : t.ownerId.equals(normalizedOwner)),
          )
          ..limit(1))
        .getSingleOrNull();
  }

  /// 按主题增量刷新单作用域结构化个人摘要：
  /// 1. 仅使用本作用域已提交、启用且未过期的条目；
  /// 2. 复核整理模型产出的要点来源、版本及锁定条目原文；
  /// 3. 模型缺席或校验失败时保留仍有效的旧要点，对其余变更条目走本地确定性主题生成；
  /// 4. 主题预算严格优先锁定条目与稳定偏好（称呼、偏好、核心事实），防止无关新条目挤出稳定偏好。
  Future<MemorySummary?> _refreshStructuredSummaryTx({
    required MemoryScopeType scopeType,
    String? ownerId,
    List<MemorySummaryItem>? proposedItems,
    String? sourceModel,
    int maxItems = MemorySummaryResolver.defaultMaxItems,
    int maxCharacters = MemorySummaryResolver.defaultMaxCharacters,
    DateTime? now,
  }) async {
    final normalizedOwner = scopeType == MemoryScopeType.global
        ? null
        : ownerId?.trim();
    if (scopeType != MemoryScopeType.global &&
        (normalizedOwner == null || normalizedOwner.isEmpty)) {
      return null;
    }

    final activeEntries = await _loadActiveScopeEntries(
      scopeType: scopeType,
      ownerId: normalizedOwner,
      now: now,
    );
    if (activeEntries.isEmpty) {
      await memories.invalidateSummariesTx(scopeType, normalizedOwner);
      return null;
    }
    final entryById = {for (final e in activeEntries) e.id: e};

    final existingRow = await _loadSummaryRow(
      scopeType: scopeType,
      ownerId: normalizedOwner,
    );
    final validExistingItems = <MemorySummaryItem>[
      for (final item in _decodeSummaryItems(existingRow?.structuredItemsJson))
        if (_isSummaryItemValid(item, entryById)) item,
    ];

    final validatedProposed = <MemorySummaryItem>[
      if (proposedItems != null)
        for (final item in proposedItems)
          if (_isSummaryItemValid(item, entryById)) item,
    ];
    final usedModelProposal = validatedProposed.isNotEmpty;

    final candidateItems = <MemorySummaryItem>[];
    final coveredEntryIds = <String>{};

    void addItem(MemorySummaryItem item) {
      if (item.sourceEntryIds.every(coveredEntryIds.contains)) return;
      candidateItems.add(item);
      coveredEntryIds.addAll(item.sourceEntryIds);
    }

    // 第一优先级：确保所有已锁定条目始终按原文完整纳入，绝不被摘要改写或丢弃。
    for (final entry in activeEntries) {
      if (!entry.locked) continue;
      final matchedProposed = validatedProposed
          .where(
            (item) =>
                item.sourceEntryIds.length == 1 &&
                item.sourceEntryIds.first == entry.id,
          )
          .firstOrNull;
      if (matchedProposed != null) {
        addItem(matchedProposed);
      } else {
        addItem(_buildDeterministicSummaryItem(entry));
      }
    }

    // 第二优先级：纳入通过来源与版本校验的模型结构化要点。
    for (final item in validatedProposed) {
      addItem(item);
    }

    // 第三优先级：保留来源未变的既有有效要点（增量保留未受影响的主题）。
    for (final item in validExistingItems) {
      if (item.sourceEntryIds.any(coveredEntryIds.contains)) continue;
      addItem(item);
    }

    // 第四优先级：对新增或已变更但尚未覆盖的条目生成本地确定性结构化要点。
    final uncoveredEntries =
        activeEntries
            .where((entry) => !coveredEntryIds.contains(entry.id))
            .toList()
          ..sort(_compareSummaryEntryPriority);
    for (final entry in uncoveredEntries) {
      addItem(_buildDeterministicSummaryItem(entry));
    }

    // 按主题优先级排序：锁定原文 → 称呼/档案/置顶/偏好 → 已确认核心事实 → 其他确认 → 未确认推断 → 经历/其他。
    candidateItems.sort((a, b) {
      final rankDiff = _summaryItemPriorityRank(
        a,
        entryById,
      ).compareTo(_summaryItemPriorityRank(b, entryById));
      if (rankDiff != 0) return rankDiff;
      final aPinned = a.sourceEntryIds.any((id) => entryById[id]!.pinned);
      final bPinned = b.sourceEntryIds.any((id) => entryById[id]!.pinned);
      if (aPinned != bPinned) return aPinned ? -1 : 1;
      final aUpdated = _latestSourceUpdatedAt(a, entryById);
      final bUpdated = _latestSourceUpdatedAt(b, entryById);
      return bUpdated.compareTo(aUpdated);
    });

    final selectedItems = <MemorySummaryItem>[];
    final buffer = StringBuffer();
    for (final item in candidateItems) {
      if (selectedItems.length >= maxItems) break;
      final line = _formatSummaryItemLine(item);
      if (buffer.length + line.length + 1 > maxCharacters &&
          selectedItems.isNotEmpty) {
        continue;
      }
      if (buffer.isNotEmpty) buffer.writeln();
      buffer.write(line);
      selectedItems.add(item);
    }
    if (selectedItems.isEmpty) {
      await memories.invalidateSummariesTx(scopeType, normalizedOwner);
      return null;
    }

    final selectedEntries = <MemoryEntry>[];
    final seenIds = <String>{};
    for (final item in selectedItems) {
      for (final id in item.sourceEntryIds) {
        if (!seenIds.add(id)) continue;
        final entry = entryById[id];
        if (entry != null) selectedEntries.add(entry);
      }
    }

    final renderedContent = buffer.toString().trim();
    // 若当前已保存摘要仍有效且结构化要点与正文完全无变化，跳过重写避免无变更递增版本。
    if (existingRow != null &&
        existingRow.valid &&
        existingRow.content.trim() == renderedContent &&
        jsonEncode([for (final i in validExistingItems) i.toJson()]) ==
            jsonEncode([for (final i in selectedItems) i.toJson()])) {
      return memories.getValidSummary(
        scopeType: scopeType,
        ownerId: normalizedOwner,
        now: now ?? clock(),
      );
    }
    final effectiveSourceModel = usedModelProposal
        ? (sourceModel ?? 'model-structured')
        : 'local-deterministic';
    return memories.saveSummary(
      scopeType: scopeType,
      ownerId: normalizedOwner,
      content: renderedContent,
      sourceEntries: selectedEntries,
      structuredItems: selectedItems,
      sourceModel: effectiveSourceModel,
    );
  }

  Future<void> _advanceCheckpoint({
    required String conversationId,
    required List<ChatMessage> messages,
    required String versionHash,
    bool hasMoreBacklog = false,
    String? latestPendingMessageId,
    int remainingPendingCount = 0,
    DateTime? now,
  }) async {
    if (messages.isEmpty) return;
    final last = messages.last;
    final current = now ?? clock();
    final existing = await consolidation.getCheckpoint(conversationId);
    await consolidation.saveCheckpoint(
      MemoryConsolidationCheckpoint(
        conversationId: conversationId,
        lastMessageId: last.id,
        lastMessageAt: last.createdAt,
        messageCount: (existing?.messageCount ?? 0) + messages.length,
        versionHash: versionHash,
        pendingLastMessageId: hasMoreBacklog ? latestPendingMessageId : null,
        pendingMessageCount: hasMoreBacklog ? remainingPendingCount : 0,
        dueAt: hasMoreBacklog ? current : null,
        lastActivityAt: existing?.lastActivityAt ?? last.createdAt,
        failedBatchHash: null,
        consecutiveFailures: 0,
        nextRetryAt: null,
        lastFailureReason: null,
        updatedAt: current,
      ),
    );
  }

  String _buildConsolidationUserPrompt({
    required List<ChatMessage> messages,
    required List<MemoryEntry> existingMemories,
    required Map<String, List<Map<String, dynamic>>> existingSummaries,
    required EffectiveContextPolicy policy,
    required String? assistantId,
    required String? projectId,
    List<PriorContextSnippet> priorContext = const [],
    CompactionSummaryReuse? compactionReuse,
  }) {
    final allowedScopes = <String>[
      if (policy.memoryWriteScope.allowsAssistant && assistantId != null)
        'assistant',
      if (policy.memoryWriteScope.allowsProject && projectId != null) 'project',
      if (policy.memoryWriteScope.allowsGlobal) 'global',
    ];
    final promptMessages = compactionReuse != null
        ? compactionReuse.uncoveredMessages
        : messages;
    return jsonEncode({
      'allowedScopes': allowedScopes,
      'existingMemories': [
        for (final m in existingMemories)
          {
            'id': m.id,
            'revision': m.revision,
            'scopeType': m.scopeType.name,
            'category': m.category.name,
            if (m.topic.isNotEmpty) 'topic': m.topic,
            if (m.locked) 'locked': true,
            'userConfirmed': m.isUserConfirmed,
            if (m.legacyConfirmationUnknown) 'legacyConfirmationUnknown': true,
            'content': m.content,
          },
      ],
      if (existingSummaries.isNotEmpty) 'existingSummaries': existingSummaries,
      if (priorContext.isNotEmpty)
        'priorContext': [for (final p in priorContext) p.toJson()],
      if (compactionReuse != null)
        'compactionSummary': {
          'summaryId': compactionReuse.summaryId,
          'version': compactionReuse.summaryVersion,
          'coveredMessageIds': compactionReuse.coveredMessageIds,
          'text': compactionReuse.summaryText,
        },
      'incrementalMessages': [
        for (final m in promptMessages)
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

  /// 事务成功提交后非阻塞触发新增/更新/合并记忆的异步向量化，并取消停用或被合并条目的待编码任务。
  void _dispatchPostCommitEmbeddings(
    List<MemoryEntry> entriesToEmbed,
    List<String> idsToCancel,
  ) {
    final service = embeddingService;
    if (service == null) return;
    try {
      for (final id in idsToCancel) {
        service.cancelEntry(id);
      }
      final enabledEntries = [
        for (final entry in entriesToEmbed)
          if (entry.enabled) entry,
      ];
      if (enabledEntries.isNotEmpty) {
        service.enqueueEntriesForEmbedding(
          enabledEntries,
          isHistoricalBackfill: false,
        );
      }
    } on Object catch (error) {
      AppLogger.warning('记忆整理提交后触发异步向量化失败 (${error.runtimeType})');
    }
  }
}

class _CommitOpOutcome {
  const _CommitOpOutcome({
    required this.committed,
    required this.status,
    this.detail,
    this.mutatedEntry,
    this.cancelledIds = const [],
  });

  final bool committed;
  final CandidateOpResolutionStatus status;
  final String? detail;
  final MemoryEntry? mutatedEntry;
  final List<String> cancelledIds;
}

const _singleValuedIdentityTopics = <String>{
  '称呼',
  '昵称',
  '姓名',
  '名字',
  '职业',
  '身份',
  '所在地',
  '城市',
  '地区',
  '常用时区',
  '时区',
  'nickname',
  'name',
  'occupation',
  'location',
  'timezone',
};

const _stablePreferenceTopics = <String>{
  ..._singleValuedIdentityTopics,
  '关于你',
  '关于我',
  '偏好',
  '偏好习惯',
  '回复偏好',
  '交流风格',
  '语言偏好',
  '核心事实',
  'aboutuser',
  'preference',
};

String _normalizeTopicKey(String raw) =>
    raw.trim().toLowerCase().replaceAll(RegExp(r'\s+'), '');

bool _isSingleValuedIdentityTopic(String normalizedTopic) =>
    _singleValuedIdentityTopics.contains(normalizedTopic);

String _resolveEntryTopic(MemoryEntry entry) {
  final trimmed = entry.topic.trim();
  if (trimmed.isNotEmpty) return trimmed;
  return switch (entry.legacyProfileField) {
    'nickname' => '称呼',
    'occupation' => '职业',
    'location' => '所在地',
    'timezone' => '常用时区',
    'aboutUser' => '关于你',
    'notes' => '补充资料',
    _ => switch (entry.category) {
      MemoryCategory.preference => '偏好习惯',
      MemoryCategory.fact => '核心事实',
      MemoryCategory.project => '项目知识',
      MemoryCategory.experience => '共同经历',
      MemoryCategory.assistantKnowledge => '助手专属',
      MemoryCategory.other => '其他',
    },
  };
}

int _entryPriorityRank(MemoryEntry entry) {
  if (entry.locked) return 0;
  final normalizedTopic = _normalizeTopicKey(_resolveEntryTopic(entry));
  if (entry.legacyProfileField != null ||
      entry.pinned ||
      entry.category == MemoryCategory.preference ||
      _stablePreferenceTopics.contains(normalizedTopic)) {
    return entry.isUserConfirmed || entry.pinned ? 1 : 2;
  }
  if (entry.isUserConfirmed && entry.category == MemoryCategory.fact) return 2;
  if (entry.isUserConfirmed) return 3;
  if (entry.category == MemoryCategory.fact ||
      entry.category == MemoryCategory.project ||
      entry.category == MemoryCategory.assistantKnowledge) {
    return 4;
  }
  return 5;
}

int _compareSummaryEntryPriority(MemoryEntry a, MemoryEntry b) {
  final rankDiff = _entryPriorityRank(a).compareTo(_entryPriorityRank(b));
  if (rankDiff != 0) return rankDiff;
  if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
  if (a.isUserConfirmed != b.isUserConfirmed) {
    return a.isUserConfirmed ? -1 : 1;
  }
  return b.updatedAt.compareTo(a.updatedAt);
}

int _summaryItemPriorityRank(
  MemorySummaryItem item,
  Map<String, MemoryEntry> entryById,
) {
  var best = 5;
  for (final id in item.sourceEntryIds) {
    final entry = entryById[id];
    if (entry == null) continue;
    final rank = _entryPriorityRank(entry);
    if (rank < best) best = rank;
  }
  return best;
}

DateTime _latestSourceUpdatedAt(
  MemorySummaryItem item,
  Map<String, MemoryEntry> entryById,
) {
  DateTime? latest;
  for (final id in item.sourceEntryIds) {
    final entry = entryById[id];
    if (entry == null) continue;
    if (latest == null || entry.updatedAt.isAfter(latest)) {
      latest = entry.updatedAt;
    }
  }
  return latest ?? DateTime.fromMillisecondsSinceEpoch(0);
}

bool _isSummaryItemValid(
  MemorySummaryItem item,
  Map<String, MemoryEntry> activeById,
) {
  final text = item.text.trim();
  if (text.isEmpty || item.sourceEntryIds.isEmpty) return false;
  for (final id in item.sourceEntryIds) {
    final entry = activeById[id];
    if (entry == null) return false;
    final expectedRev = item.sourceRevisions[id];
    if (expectedRev == null || expectedRev != entry.revision) return false;
    // 锁定条目必须保留原文与适用条件，不得被改写或与其他条目混写。
    if (entry.locked) {
      if (item.sourceEntryIds.length != 1) return false;
      final verbatim = entry.content.trim();
      final combined =
          (item.condition != null && item.condition!.trim().isNotEmpty)
          ? '${item.condition!.trim()} $text'
          : text;
      if (text != verbatim &&
          !text.contains(verbatim) &&
          !combined.contains(verbatim)) {
        return false;
      }
    }
  }
  return true;
}

MemorySummaryItem _buildDeterministicSummaryItem(MemoryEntry entry) {
  final text = entry.locked
      ? entry.content.trim()
      : entry.content.replaceAll(RegExp(r'\s+'), ' ').trim();
  return MemorySummaryItem(
    id: generateId(),
    topic: _resolveEntryTopic(entry),
    text: text,
    sourceEntryIds: [entry.id],
    sourceRevisions: {entry.id: entry.revision},
  );
}

String _formatSummaryItemLine(MemorySummaryItem item) {
  final topic = item.topic.trim().isEmpty ? '其他' : item.topic.trim();
  final text = item.text.replaceAll(RegExp(r'\s+'), ' ').trim();
  final condition = item.condition?.trim();
  if (condition != null && condition.isNotEmpty && !text.contains(condition)) {
    return '- [$topic] $text（条件：$condition）';
  }
  return '- [$topic] $text';
}

List<MemorySummaryItem> _decodeSummaryItems(String? raw) {
  if (raw == null || raw.trim().isEmpty) return const [];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return const [];
    return [
      for (final item in decoded)
        if (item is Map)
          MemorySummaryItem.fromJson(Map<String, dynamic>.from(item)),
    ];
  } on FormatException {
    return const [];
  }
}

List<MemorySummaryItem> _parseSummaryItemsFromRaw(Object? raw) {
  if (raw is! List) return const [];
  final parsed = <MemorySummaryItem>[];
  for (final entry in raw) {
    if (entry is! Map) continue;
    final map = Map<String, dynamic>.from(entry);
    final text = (map['text'] as String? ?? '').trim();
    if (text.isEmpty) continue;
    final sourceIds = [
      for (final id in map['sourceEntryIds'] as List? ?? const [])
        if (id is String && id.trim().isNotEmpty) id.trim(),
    ];
    if (sourceIds.isEmpty) continue;
    final sourceRevs = <String, int>{
      for (final rev in (map['sourceRevisions'] as Map? ?? const {}).entries)
        if (rev.key is String && rev.value is num)
          (rev.key as String).trim(): (rev.value as num).toInt(),
    };
    final topic = (map['topic'] as String? ?? '').trim();
    final condition = (map['condition'] as String?)?.trim();
    parsed.add(
      MemorySummaryItem(
        id: (map['id'] as String?)?.trim().isNotEmpty == true
            ? (map['id'] as String).trim()
            : generateId(),
        topic: topic.isEmpty ? '其他' : topic,
        text: text,
        condition: (condition == null || condition.isEmpty) ? null : condition,
        sourceEntryIds: sourceIds,
        sourceRevisions: sourceRevs,
      ),
    );
  }
  return parsed;
}

/// 整理模型回执解析结果：显式区分合法空列表与被截断/无效输出，并提取 `rebuildSummary` 结构化要点。
({
  List<ConsolidationCandidateOp> ops,
  Map<String, List<MemorySummaryItem>> summaryItemsByOpId,
  bool valid,
  String? error,
})
parseConsolidationResponse(
  String rawOutput, {
  String? defaultAssistantId,
  String? defaultProjectId,
  List<String> fallbackMessageIds = const [],
}) {
  final cleaned = _extractJsonObject(rawOutput);
  if (cleaned == null) {
    return (
      ops: const [],
      summaryItemsByOpId: const {},
      valid: false,
      error: '整理模型未返回有效的 JSON 对象',
    );
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(cleaned);
  } on FormatException {
    return (
      ops: const [],
      summaryItemsByOpId: const {},
      valid: false,
      error: '整理模型返回的 JSON 格式无效或被截断',
    );
  }
  final List<dynamic> rawList;
  if (decoded is Map<String, dynamic> && decoded['operations'] is List) {
    rawList = decoded['operations'] as List;
  } else if (decoded is List) {
    rawList = decoded;
  } else {
    return (
      ops: const [],
      summaryItemsByOpId: const {},
      valid: false,
      error: '整理模型回执缺少 operations 列表',
    );
  }

  final ops = <ConsolidationCandidateOp>[];
  final summaryItemsByOpId = <String, List<MemorySummaryItem>>{};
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
    final opId = generateId();
    var content = (map['content'] as String? ?? '').trim();
    if (kind == ConsolidationCandidateOpKind.rebuildSummary) {
      final parsedItems = _parseSummaryItemsFromRaw(
        map['items'] ?? map['structuredItems'],
      );
      if (parsedItems.isNotEmpty) {
        summaryItemsByOpId[opId] = parsedItems;
        if (content.isEmpty) {
          content = [for (final s in parsedItems) _formatSummaryItemLine(s)]
              .join('\n');
        }
      }
    }
    ops.add(
      ConsolidationCandidateOp(
        id: opId,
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
        content: content,
        topic: (map['topic'] as String? ?? '').trim(),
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
  return (
    ops: ops,
    summaryItemsByOpId: summaryItemsByOpId,
    valid: true,
    error: null,
  );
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

/// 估算无服务端 usage 时的保守 Token 下界（按字符/CJK 比例计算，防止上游不回传 usage 绕过每日配额）。
int _estimateConservativeLowerBoundTokens(String? text) {
  if (text == null || text.isEmpty) return 0;
  var cjkCount = 0;
  var asciiCount = 0;
  var otherCount = 0;
  for (final rune in text.runes) {
    if (rune < 0x80) {
      asciiCount++;
    } else if ((rune >= 0x4E00 && rune <= 0x9FFF) ||
        (rune >= 0x3400 && rune <= 0x4DBF) ||
        (rune >= 0x3000 && rune <= 0x30FF) ||
        (rune >= 0xFF00 && rune <= 0xFFEF)) {
      cjkCount++;
    } else {
      otherCount++;
    }
  }
  final total =
      (asciiCount / 4.0).ceil() +
      (cjkCount * 0.85).ceil() +
      (otherCount * 0.75).ceil();
  return math.max(1, total);
}

TokenUsage? _resolveQuotaUsage(
  TokenUsage? usage, {
  String? inputText,
  String? outputText,
}) {
  final reportedPrompt =
      usage?.value(UsageField.promptTokens) ??
      usage?.value(UsageField.uncachedInputTokens);
  final reportedOutput = usage?.value(UsageField.outputTokens);
  if (usage != null && reportedPrompt != null && reportedOutput != null) {
    return usage;
  }
  final prompt =
      reportedPrompt ?? _estimateConservativeLowerBoundTokens(inputText);
  final output =
      reportedOutput ?? _estimateConservativeLowerBoundTokens(outputText);
  if (prompt == 0 && output == 0) return usage;
  return TokenUsage(
    promptTokens: prompt,
    outputTokens: output,
    totalTokens: prompt + output,
    sources: {
      UsageField.promptTokens: reportedPrompt != null
          ? UsageSource.reported
          : UsageSource.derived,
      UsageField.outputTokens: reportedOutput != null
          ? UsageSource.reported
          : UsageSource.derived,
      UsageField.totalTokens: UsageSource.derived,
    },
  );
}

/// 估算单次整理请求的参考美元费用：
/// - 优先通过 [ModelCatalog] / [ModelCostSpec] 与 `estimateRequestCost` 按模型真实单价（含缓存与阶梯档位）计算；
/// - 目录缺失该模型价格时回退保守轻量单价；
/// - 上游未返回 usage 时按输入/输出字符估算保守下界，防止配额绕过。
double estimateConsolidationCostUsd(
  TokenUsage? usage, {
  ModelCatalog? catalog,
  String presetId = '',
  String? requestedModelId,
  String? responseModelId,
  String? protocol,
  String? inputText,
  String? outputText,
}) {
  final effectiveUsage = _resolveQuotaUsage(
    usage,
    inputText: inputText,
    outputText: outputText,
  );
  if (effectiveUsage == null) return 0.0;
  final prompt =
      effectiveUsage.value(UsageField.promptTokens) ??
      effectiveUsage.value(UsageField.uncachedInputTokens) ??
      0;
  final output = effectiveUsage.value(UsageField.outputTokens) ?? 0;
  if (prompt <= 0 && output <= 0) return 0.0;

  if (catalog != null &&
      requestedModelId != null &&
      requestedModelId.trim().isNotEmpty) {
    final syntheticRecord = ModelRequestRecord(
      id: 'consolidation-cost',
      conversationId: '',
      purpose: ModelRequestPurpose.memoryConsolidation,
      status: ModelRequestStatus.completed,
      profileId: '',
      protocol: protocol ?? '',
      requestedModelId: requestedModelId,
      responseModelId: responseModelId,
      usage: effectiveUsage,
      createdAt: DateTime.fromMillisecondsSinceEpoch(0),
    );
    final estimate = estimateRequestCost(
      syntheticRecord,
      catalog: catalog,
      presetId: presetId,
    );
    if (estimate.isEstimated && estimate.totalUsd != null) {
      return estimate.totalUsd!;
    }
    final costMatch = catalog.lookupCostMatch(
      presetId: presetId,
      requestedModelId: requestedModelId,
      responseModelId: responseModelId,
    );
    if (costMatch != null) {
      final rates = costMatch.cost.ratesForInputTokens(prompt);
      return (prompt * rates.input + output * rates.output) / 1000000.0;
    }
  }

  // 目录未收录该模型价格时的保守回退单价（输入 $0.50 / 1M，输出 $1.50 / 1M）。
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
