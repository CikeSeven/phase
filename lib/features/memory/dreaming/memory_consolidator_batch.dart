part of 'memory_consolidator.dart';

/// 后台整理单次合批执行中已领取且通过前检的单会话上下文。
class _PreparedBatchMember {
  _PreparedBatchMember({
    required this.job,
    required this.claimToken,
    required this.global,
    required this.policy,
    required this.thread,
    required this.validMessages,
    required this.versionHash,
    required this.targetProfile,
    required this.targetModelId,
    required this.targetReasoningEffort,
    required this.priorContext,
    this.compactionReuse,
  });

  MemoryConsolidationJob job;
  final String claimToken;
  final GlobalPersonalizationSettings global;
  final EffectiveContextPolicy policy;
  final ConversationThread thread;
  final List<ChatMessage> validMessages;
  final String versionHash;
  final ProviderProfile targetProfile;
  final String targetModelId;
  final ReasoningEffort targetReasoningEffort;
  final List<PriorContextSnippet> priorContext;
  final CompactionSummaryReuse? compactionReuse;

  String get strictBatchKey =>
      '${job.assistantId ?? ''}|${job.projectId ?? ''}|'
      '${policy.authorizationFingerprint}|${targetProfile.id}|'
      '$targetModelId|${targetReasoningEffort.name}';
}

extension _MemoryConsolidatorBatchX on MemoryConsolidator {
  /// 将满足「助手、项目、权限、目标模型接收方」四一致的多段短会话打包为一次模型调用，
  /// 回来后按来源归属拆回各会话独立复核、独立提交并独立推进检查点。
  Future<List<MemoryConsolidationJob>> _runShortConversationBatch(
    List<MemoryConsolidationJob> queuedGroup,
  ) async {
    final outcomes = <MemoryConsolidationJob>[];
    final claimedList = <(MemoryConsolidationJob job, String claimToken)>[];
    final startedAt = clock();

    for (final q in queuedGroup) {
      final claimed = await consolidation.claimQueuedJob(
        q.id,
        startedAt: startedAt,
      );
      if (claimed != null) {
        claimedList.add((claimed, claimed.claimToken ?? ''));
      }
    }
    if (claimedList.isEmpty) return outcomes;

    Future<MemoryConsolidationJob?> finishMemberIfOwned(
      MemoryConsolidationJob next,
      String claimToken,
    ) async {
      final owned = await consolidation.updateRunningJobIfOwned(
        next,
        claimToken: claimToken,
      );
      if (owned) return next;
      return consolidation.getJob(next.id);
    }

    Future<void> recordMemberFailureCooldown(
      String conversationId,
      String batchHash,
      String? reason,
    ) async {
      final nowTime = clock();
      final existing = await consolidation.getScheduleState(conversationId);
      final nextAttempts =
          existing != null && existing.failedBatchHash == batchHash
          ? existing.consecutiveFailures + 1
          : 1;
      await consolidation.recordBatchFailure(
        conversationId: conversationId,
        batchHash: batchHash,
        now: nowTime,
        cooldown: MemoryConsolidator.failureBackoffForAttempts(nextAttempts),
        reason: reason,
      );
    }

    Future<void> deferMemberDueToQuota(String conversationId) async {
      final nowTime = clock();
      final nextDayStart = DateTime(
        nowTime.year,
        nowTime.month,
        nowTime.day + 1,
        0,
        5,
      );
      await consolidation.rescheduleDueAt(
        conversationId,
        dueAt: nextDayStart,
        now: nowTime,
      );
    }

    final suppressions = await this.memories.listSuppressions();
    final prepared = <_PreparedBatchMember>[];

    // 1. 逐会话执行发送前授权、检查点裁切、纯寒暄跳过、配额检查与模型解析。
    for (final (rawJob, claimToken) in claimedList) {
      var job = rawJob;
      try {
        final liveCheck = await _checkLiveAuthorization(job);
        if (liveCheck.cancelReason != null) {
          final cancelled = await finishMemberIfOwned(
            job.copyWith(
              status: ConsolidationJobStatus.cancelled,
              errorMessage: liveCheck.cancelReason,
              finishedAt: clock(),
            ),
            claimToken,
          );
          if (cancelled != null) outcomes.add(cancelled);
          continue;
        }
        final global = liveCheck.global!;
        final policy = liveCheck.policy!;
        final thread = liveCheck.thread!;
        if (thread.conversation.isTemporary) {
          final cancelled = await finishMemberIfOwned(
            job.copyWith(
              status: ConsolidationJobStatus.cancelled,
              errorMessage: '临时会话不参与记忆整理',
              finishedAt: clock(),
            ),
            claimToken,
          );
          if (cancelled != null) outcomes.add(cancelled);
          continue;
        }

        final latestCheckpoint = await consolidation.getCheckpoint(
          job.conversationId,
        );
        final validMessages = _resolveUnprocessedJobMessages(
          thread.branch,
          job.messageIds,
          checkpoint: latestCheckpoint,
        );
        if (validMessages.isEmpty) {
          await consolidation.clearPendingState(
            job.conversationId,
            now: clock(),
          );
          final done = await finishMemberIfOwned(
            job.copyWith(
              status: ConsolidationJobStatus.completed,
              finishedAt: clock(),
            ),
            claimToken,
          );
          if (done != null) outcomes.add(done);
          continue;
        }
        final versionHash = MemoryConsolidator._messagesVersionHash(
          validMessages,
        );

        if (ConsolidationHeuristics.isTrivialIncrementalBatch(validMessages)) {
          final allRemaining = _selectIncrementalMessages(
            thread.branch,
            checkpoint: latestCheckpoint,
          );
          final remainingCount = math.max(
            0,
            allRemaining.length - validMessages.length,
          );
          final done = await finishMemberIfOwned(
            job.copyWith(
              messageIds: [for (final m in validMessages) m.id],
              sourceVersionHash: versionHash,
              status: ConsolidationJobStatus.completed,
              candidateOps: const [],
              finishedAt: clock(),
            ),
            claimToken,
          );
          if (done?.status == ConsolidationJobStatus.completed) {
            await _advanceCheckpoint(
              conversationId: job.conversationId,
              messages: validMessages,
              versionHash: versionHash,
              hasMoreBacklog: remainingCount > 0,
              latestPendingMessageId: remainingCount > 0
                  ? allRemaining.last.id
                  : null,
              remainingPendingCount: remainingCount,
              now: clock(),
            );
          }
          if (done != null) outcomes.add(done);
          continue;
        }

        final stats = await consolidation.loadStats();
        if (global.dreaming.dailyCostLimitUsd > 0 &&
            stats.todayEstimatedCostUsd >= global.dreaming.dailyCostLimitUsd) {
          await deferMemberDueToQuota(job.conversationId);
          final blocked = await finishMemberIfOwned(
            job.copyWith(
              status: ConsolidationJobStatus.failed,
              errorMessage:
                  '已达到今日自动整理费用上限（\$${global.dreaming.dailyCostLimitUsd.toStringAsFixed(2)}），已顺延',
              finishedAt: clock(),
            ),
            claimToken,
          );
          if (blocked != null) outcomes.add(blocked);
          continue;
        }
        if (global.dreaming.dailyTokenLimit > 0 &&
            stats.todayTotalTokens >= global.dreaming.dailyTokenLimit) {
          await deferMemberDueToQuota(job.conversationId);
          final blocked = await finishMemberIfOwned(
            job.copyWith(
              status: ConsolidationJobStatus.failed,
              errorMessage:
                  '已达到今日自动整理 Token 上限（${global.dreaming.dailyTokenLimit}），已顺延',
              finishedAt: clock(),
            ),
            claimToken,
          );
          if (blocked != null) outcomes.add(blocked);
          continue;
        }

        final resolvedModel = await _resolveConsolidationModel(
          global: global,
          thread: thread,
          assistantId: job.assistantId,
          messages: validMessages,
        );
        if (resolvedModel.error != null) {
          await recordMemberFailureCooldown(
            job.conversationId,
            versionHash,
            resolvedModel.error,
          );
          final failedJob = await finishMemberIfOwned(
            job.copyWith(
              status: ConsolidationJobStatus.failed,
              errorMessage: resolvedModel.error,
              finishedAt: clock(),
            ),
            claimToken,
          );
          if (failedJob != null) outcomes.add(failedJob);
          continue;
        }

        final targetProfile = resolvedModel.profile!;
        final targetModelId = resolvedModel.modelId!;
        final targetReasoningEffort = resolvedModel.reasoningEffort;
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
          final latest = await consolidation.getJob(job.id);
          if (latest != null) outcomes.add(latest);
          continue;
        }

        final priorContext =
            ConsolidationContextSelector.selectPriorContextMessages(
              branch: thread.branch,
              incremental: validMessages,
              suppressions: suppressions,
              assistantId: job.assistantId,
              projectId: job.projectId,
            );
        final convSummaries = await _summaryRepo.list(job.conversationId);
        final compactionReuse =
            ConsolidationHeuristics.selectCompactionSummaryForIncremental(
              summaries: convSummaries,
              branch: thread.branch,
              incremental: validMessages,
              suppressions: suppressions,
              assistantId: job.assistantId,
              projectId: job.projectId,
            );

        prepared.add(
          _PreparedBatchMember(
            job: job,
            claimToken: claimToken,
            global: global,
            policy: policy,
            thread: thread,
            validMessages: validMessages,
            versionHash: versionHash,
            targetProfile: targetProfile,
            targetModelId: targetModelId,
            targetReasoningEffort: targetReasoningEffort,
            priorContext: priorContext,
            compactionReuse: compactionReuse,
          ),
        );
      } catch (error) {
        AppLogger.warning('合批准备单会话整理任务失败 (${error.runtimeType})');
        final failedJob = await finishMemberIfOwned(
          job.copyWith(
            status: ConsolidationJobStatus.failed,
            errorMessage: _formatConsolidationError(
              error,
              fallback: '自动整理准备失败',
            ),
            finishedAt: clock(),
          ),
          claimToken,
        );
        if (failedJob != null) outcomes.add(failedJob);
      }
    }

    if (prepared.isEmpty) return outcomes;

    // 2. 二次按完整四一致键（含真实目标模型接收方）精确分桶，绝不跨助手/项目/权限/接收方混批。
    final strictBuckets = <String, List<_PreparedBatchMember>>{};
    for (final member in prepared) {
      strictBuckets.putIfAbsent(member.strictBatchKey, () => []).add(member);
    }

    for (final members in strictBuckets.values) {
      final bucketOutcomes = await _executeVerifiedShortBatch(
        members: members,
        finishMemberIfOwned: finishMemberIfOwned,
        recordMemberFailureCooldown: recordMemberFailureCooldown,
      );
      outcomes.addAll(bucketOutcomes);
    }

    return outcomes;
  }

  Future<List<MemoryConsolidationJob>> _executeVerifiedShortBatch({
    required List<_PreparedBatchMember> members,
    required Future<MemoryConsolidationJob?> Function(
      MemoryConsolidationJob next,
      String claimToken,
    )
    finishMemberIfOwned,
    required Future<void> Function(
      String conversationId,
      String batchHash,
      String? reason,
    )
    recordMemberFailureCooldown,
  }) async {
    final outcomes = <MemoryConsolidationJob>[];
    if (members.isEmpty) return outcomes;

    final leader = members.first;
    final targetProfile = leader.targetProfile;
    final targetModelId = leader.targetModelId;
    final targetReasoningEffort = leader.targetReasoningEffort;

    AiProvider? provider;
    ProviderRuntimeCredentials? creds;
    ModelCatalog? catalog;
    String? requestId;
    String? promptPayload;
    final texts = <String, String>{};
    TokenUsage? usage;
    String? responseModel;
    final stopwatch = Stopwatch()..start();

    final liveMembers = <_PreparedBatchMember>[];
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

      // 发送前对每个成员独立二次复核所有权、实时授权、分支未变更与跨服务商授权。
      for (final m in members) {
        final latestRow = await consolidation.getJob(m.job.id);
        if (latestRow == null ||
            latestRow.status != ConsolidationJobStatus.running ||
            latestRow.claimToken != m.claimToken) {
          if (latestRow != null) outcomes.add(latestRow);
          continue;
        }
        final preCheck = await _checkLiveAuthorization(m.job);
        if (preCheck.cancelReason != null) {
          final cancelled = await finishMemberIfOwned(
            m.job.copyWith(
              status: ConsolidationJobStatus.cancelled,
              errorMessage: '发送前授权已收紧：${preCheck.cancelReason}',
              finishedAt: clock(),
            ),
            m.claimToken,
          );
          if (cancelled != null) outcomes.add(cancelled);
          continue;
        }
        final prePolicy = preCheck.policy!;
        if (prePolicy.authorizationFingerprint !=
            leader.policy.authorizationFingerprint) {
          final cancelled = await finishMemberIfOwned(
            m.job.copyWith(
              status: ConsolidationJobStatus.cancelled,
              errorMessage: '发送前权限策略变化，已取消旧合批并重新排队',
              finishedAt: clock(),
            ),
            m.claimToken,
          );
          if (cancelled != null) outcomes.add(cancelled);
          await enqueueConversationIfEligible(
            m.job.conversationId,
            ignoreThreshold: true,
            now: clock(),
          );
          continue;
        }
        final preCp = await consolidation.getCheckpoint(m.job.conversationId);
        final preValid = _resolveUnprocessedJobMessages(
          preCheck.thread!.branch,
          [for (final msg in m.validMessages) msg.id],
          checkpoint: preCp,
        );
        if (preValid.isEmpty) {
          await consolidation.clearPendingState(
            m.job.conversationId,
            now: clock(),
          );
          final done = await finishMemberIfOwned(
            m.job.copyWith(
              status: ConsolidationJobStatus.completed,
              finishedAt: clock(),
            ),
            m.claimToken,
          );
          if (done != null) outcomes.add(done);
          continue;
        }
        if (!MemoryConsolidator._sameMessageBatch(preValid, m.validMessages)) {
          final cancelled = await finishMemberIfOwned(
            m.job.copyWith(
              status: ConsolidationJobStatus.cancelled,
              errorMessage: '发送前对话分支或消息已变化，已取消旧批次并重新排队',
              finishedAt: clock(),
            ),
            m.claimToken,
          );
          if (cancelled != null) outcomes.add(cancelled);
          await enqueueConversationIfEligible(
            m.job.conversationId,
            ignoreThreshold: true,
            now: clock(),
          );
          continue;
        }
        final crossError = await _verifyTargetProfileAuthorization(
          global: preCheck.global!,
          thread: preCheck.thread!,
          assistantId: m.job.assistantId,
          messages: preValid,
          targetProfileId: targetProfile.id,
        );
        if (crossError != null) {
          final blocked = await finishMemberIfOwned(
            m.job.copyWith(
              status: ConsolidationJobStatus.cancelled,
              errorMessage: '发送前授权已收紧：$crossError',
              finishedAt: clock(),
            ),
            m.claimToken,
          );
          if (blocked != null) outcomes.add(blocked);
          continue;
        }
        liveMembers.add(m);
      }

      if (liveMembers.isEmpty) return outcomes;

      final readableWritableScope = MemoryAccessScope.restrict(
        leader.policy.memoryReadScope,
        leader.policy.memoryWriteScope,
      );
      final allAuthorizedMemories = await this.memories.listAuthorized(
        scope: readableWritableScope,
        assistantId: leader.job.assistantId,
        projectId: leader.job.projectId,
      );
      final combinedIncremental = [
        for (final m in liveMembers) ...m.validMessages,
      ];
      final combinedCompactionText = [
        for (final m in liveMembers)
          if (m.compactionReuse != null) m.compactionReuse!.summaryText,
      ].join('\n');
      final selectedMemories =
          ConsolidationContextSelector.selectRelevantExistingMemories(
            existingMemories: allAuthorizedMemories,
            incrementalMessages: combinedIncremental,
            compactionSummaryText: combinedCompactionText.isEmpty
                ? null
                : combinedCompactionText,
          );
      final existingSummaries = await _loadReadableSummaries(
        scope: readableWritableScope,
        assistantId: leader.job.assistantId,
        projectId: leader.job.projectId,
      );

      promptPayload = _buildBatchedConsolidationUserPrompt(
        members: liveMembers,
        existingMemories: selectedMemories,
        existingSummaries: existingSummaries,
        policy: leader.policy,
        assistantId: leader.job.assistantId,
        projectId: leader.job.projectId,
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
        systemPrompt: MemoryConsolidator._systemPrompt,
        messages: [
          ResolvedMessage(
            role: ChatRole.user,
            parts: [ResolvedText(promptPayload)],
          ),
        ],
        reasoningEffort: targetReasoningEffort,
        maxOutputTokens: effectiveMaxOutput,
        extraBody: targetModelConfig?.extraBody,
        cacheScope: 'memory-batch:${leader.job.id}',
      );

      requestId = generateId();
      await requests.prepare(
        ModelRequestRecord(
          id: requestId,
          conversationId: liveMembers.first.job.conversationId,
          purpose: ModelRequestPurpose.memoryConsolidation,
          status: ModelRequestStatus.prepared,
          profileId: targetProfile.id,
          protocol: targetProfile.protocol.name,
          requestedModelId: targetModelId,
          summaryJobId: liveMembers.first.job.id,
          contextSnapshot: {
            'jobId': liveMembers.first.job.id,
            'batchedJobIds': [for (final m in liveMembers) m.job.id],
            'batchedConversationCount': liveMembers.length,
            'messageCount': combinedIncremental.length,
            'existingMemoryCount': selectedMemories.length,
            'totalExistingMemoryCount': allAuthorizedMemories.length,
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
      final fullInputText =
          '${MemoryConsolidator._systemPrompt}\n$promptPayload';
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
          errorCode: unexpectedToolCall
              ? 'unexpectedToolCall'
              : 'incompleteStream',
        );
        final msg = unexpectedToolCall
            ? '整理模型返回了非预期的工具调用，未能生成记忆建议'
            : '整理模型输出未正常结束，稍后将重试';
        for (final m in liveMembers) {
          await recordMemberFailureCooldown(
            m.job.conversationId,
            m.versionHash,
            msg,
          );
          final failed = await finishMemberIfOwned(
            m.job.copyWith(
              status: ConsolidationJobStatus.failed,
              latencyMs: latencyMs,
              errorMessage: msg,
              finishedAt: clock(),
            ),
            m.claimToken,
          );
          if (failed != null) outcomes.add(failed);
        }
        return outcomes;
      }

      await requests.settle(
        requestId,
        status: ModelRequestStatus.completed,
        usage: usage,
        revision: 1,
        usageComplete: usage != null,
        responseModelId: responseModel ?? targetModelId,
      );

      // 解析合批回执，并按消息来源 ID 严格路由回各自所属会话（绝不跨会话张冠李戴）。
      final convIdByMessageId = <String, String>{};
      final validConvIds = <String>{};
      for (final m in liveMembers) {
        validConvIds.add(m.job.conversationId);
        for (final msg in m.validMessages) {
          convIdByMessageId[msg.id] = m.job.conversationId;
        }
      }
      final parsedBatch = _parseBatchedConsolidationResponse(
        responseText,
        defaultAssistantId: leader.job.assistantId,
        defaultProjectId: leader.job.projectId,
        validConversationIds: validConvIds,
        conversationIdByMessageId: convIdByMessageId,
        fallbackConversationId: liveMembers.length == 1
            ? liveMembers.first.job.conversationId
            : null,
        fallbackMessageIdsByConvId: {
          for (final m in liveMembers)
            m.job.conversationId: [for (final msg in m.validMessages) msg.id],
        },
      );

      if (!parsedBatch.valid) {
        final errMsg = parsedBatch.error ?? '整理模型返回内容格式无效或被截断，稍后将重试';
        for (final m in liveMembers) {
          await recordMemberFailureCooldown(
            m.job.conversationId,
            m.versionHash,
            errMsg,
          );
          final failed = await finishMemberIfOwned(
            m.job.copyWith(
              status: ConsolidationJobStatus.failed,
              latencyMs: latencyMs,
              errorMessage: errMsg,
              finishedAt: clock(),
            ),
            m.claimToken,
          );
          if (failed != null) outcomes.add(failed);
        }
        return outcomes;
      }

      // 按各成员消息占比分摊展示用量与费用，总和与本次真实请求一致。
      final totalMsgs = math.max(1, combinedIncremental.length);
      final totalPrompt = effectiveQuotaUsage?.promptTokens ?? 0;
      final totalOutput = effectiveQuotaUsage?.outputTokens ?? 0;
      var remainingPrompt = totalPrompt;
      var remainingOutput = totalOutput;
      var remainingCost = estimatedCost;

      for (var idx = 0; idx < liveMembers.length; idx++) {
        final m = liveMembers[idx];
        final isLast = idx == liveMembers.length - 1;
        final share = m.validMessages.length / totalMsgs;
        final memberPrompt = isLast
            ? remainingPrompt
            : (totalPrompt * share).round().clamp(0, remainingPrompt);
        final memberOutput = isLast
            ? remainingOutput
            : (totalOutput * share).round().clamp(0, remainingOutput);
        final memberCost = isLast ? remainingCost : estimatedCost * share;
        remainingPrompt -= memberPrompt;
        remainingOutput -= memberOutput;
        remainingCost = math.max(0.0, remainingCost - memberCost);
        final memberUsage = effectiveQuotaUsage == null
            ? null
            : TokenUsage(
                promptTokens: memberPrompt,
                outputTokens: memberOutput,
              );

        final settled = await _settleBatchedMember(
          member: m,
          memberOps:
              parsedBatch.opsByConversationId[m.job.conversationId] ?? const [],
          summaryItemsByOpId: parsedBatch.summaryItemsByOpId,
          memberUsage: memberUsage,
          memberCost: memberCost,
          latencyMs: latencyMs,
          modelId: responseModel ?? targetModelId,
          finishMemberIfOwned: finishMemberIfOwned,
        );
        if (settled != null) outcomes.add(settled);
      }

      return outcomes;
    } catch (error) {
      stopwatch.stop();
      AppLogger.warning('合批自动记忆整理任务失败 (${error.runtimeType})');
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
      final errMsg = _formatConsolidationError(
        error,
        creds: creds,
        fallback: '自动整理请求失败',
      );
      final targets = liveMembers.isNotEmpty ? liveMembers : members;
      for (final m in targets) {
        await recordMemberFailureCooldown(
          m.job.conversationId,
          m.versionHash,
          errMsg,
        );
        final failed = await finishMemberIfOwned(
          m.job.copyWith(
            status: ConsolidationJobStatus.failed,
            latencyMs: stopwatch.elapsedMilliseconds,
            errorMessage: errMsg,
            finishedAt: clock(),
          ),
          m.claimToken,
        );
        if (failed != null) outcomes.add(failed);
      }
      return outcomes;
    } finally {
      closeAiProvider(provider);
    }
  }

  /// 对合批中的单个会话执行发送后所有权/权限/分支复核、事务提交记忆与独立检查点推进。
  Future<MemoryConsolidationJob?> _settleBatchedMember({
    required _PreparedBatchMember member,
    required List<ConsolidationCandidateOp> memberOps,
    required Map<String, List<MemorySummaryItem>> summaryItemsByOpId,
    required TokenUsage? memberUsage,
    required double? memberCost,
    required int latencyMs,
    required String modelId,
    required Future<MemoryConsolidationJob?> Function(
      MemoryConsolidationJob next,
      String claimToken,
    )
    finishMemberIfOwned,
  }) async {
    final job = member.job;
    final claimToken = member.claimToken;
    final postRow = await consolidation.getJob(job.id);
    if (postRow == null ||
        postRow.status != ConsolidationJobStatus.running ||
        postRow.claimToken != claimToken) {
      return postRow;
    }
    final postCheck = await _checkLiveAuthorization(job);
    if (postCheck.cancelReason != null) {
      return finishMemberIfOwned(
        job.copyWith(
          status: ConsolidationJobStatus.cancelled,
          usage: memberUsage,
          latencyMs: latencyMs,
          estimatedCostUsd: memberCost,
          errorMessage: '迟到提交已拒绝：${postCheck.cancelReason}',
          finishedAt: clock(),
        ),
        claimToken,
      );
    }

    final postCheckpoint = await consolidation.getCheckpoint(
      job.conversationId,
    );
    final postValidMessages = _resolveUnprocessedJobMessages(
      postCheck.thread!.branch,
      [for (final m in member.validMessages) m.id],
      checkpoint: postCheckpoint,
    );
    if (!MemoryConsolidator._sameMessageBatch(
          postValidMessages,
          member.validMessages,
        ) ||
        MemoryConsolidator._messagesVersionHash(postValidMessages) !=
            member.versionHash) {
      final settled = await finishMemberIfOwned(
        job.copyWith(
          status: ConsolidationJobStatus.cancelled,
          usage: memberUsage,
          latencyMs: latencyMs,
          estimatedCostUsd: memberCost,
          errorMessage: '整理期间对话分支或消息内容已变化，已取消提交并重新排队',
          finishedAt: clock(),
        ),
        claimToken,
      );
      await enqueueConversationIfEligible(
        job.conversationId,
        ignoreThreshold: true,
        now: clock(),
      );
      return settled;
    }

    final livePolicy = postCheck.policy!;
    final processedMessageIds = [for (final m in postValidMessages) m.id];
    final validatedOps = await _validateCandidateOps(
      memberOps,
      job: job,
      policy: livePolicy,
      validMessageIds: processedMessageIds.toSet(),
    );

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

    final canAutoCommit = livePolicy.canAutoCommitBackground;
    try {
      final entriesToEmbed = <MemoryEntry>[];
      final idsToCancel = <String>[];
      final committedJob = await this.memories.db.transaction(() async {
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
            sourceVersionHash: member.versionHash,
            status: ConsolidationJobStatus.completed,
            candidateOps: const [],
            usage: memberUsage,
            latencyMs: latencyMs,
            estimatedCostUsd: memberCost,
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
            versionHash: member.versionHash,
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
            sourceVersionHash: member.versionHash,
            status: ConsolidationJobStatus.awaitingApproval,
            candidateOps: validatedOps,
            usage: memberUsage,
            latencyMs: latencyMs,
            estimatedCostUsd: memberCost,
          );
          final updated = await consolidation.updateRunningJobIfOwned(
            awaitingJob,
            claimToken: claimToken,
          );
          if (!updated) throw const _ConsolidationOwnershipLost();
          await _advanceCheckpoint(
            conversationId: job.conversationId,
            messages: postValidMessages,
            versionHash: member.versionHash,
            hasMoreBacklog: hasMoreBacklog,
            latestPendingMessageId: latestPendingId,
            remainingPendingCount: remainingPendingCount,
            now: clock(),
          );
          return awaitingJob;
        }

        final resolvedByIndex = List<ConsolidationCandidateOp?>.filled(
          validatedOps.length,
          null,
        );
        final mutatedScopes = <(MemoryScopeType, String?)>{};
        final refreshedScopes = <(MemoryScopeType, String?)>{};
        var hasPendingReview = false;

        for (var i = 0; i < validatedOps.length; i++) {
          final op = validatedOps[i];
          if (op.kind == ConsolidationCandidateOpKind.rebuildSummary) continue;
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
            modelId: modelId,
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
          if (op.kind != ConsolidationCandidateOpKind.rebuildSummary) continue;
          final outcome = await _commitValidatedOp(
            op,
            job: job,
            policy: livePolicy,
            modelId: modelId,
            isManualApproval: false,
            proposedSummaryItems: summaryItemsByOpId[op.id],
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
          sourceVersionHash: member.versionHash,
          status: hasPendingReview
              ? ConsolidationJobStatus.awaitingApproval
              : ConsolidationJobStatus.completed,
          candidateOps: nextOps,
          usage: memberUsage,
          latencyMs: latencyMs,
          estimatedCostUsd: memberCost,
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
          versionHash: member.versionHash,
          hasMoreBacklog: hasMoreBacklog,
          latestPendingMessageId: latestPendingId,
          remainingPendingCount: remainingPendingCount,
          now: nowTime,
        );
        return finalJob;
      });
      _dispatchPostCommitEmbeddings(entriesToEmbed, idsToCancel);
      if (hasMoreBacklog &&
          committedJob.status == ConsolidationJobStatus.completed) {
        await enqueueConversationIfEligible(
          job.conversationId,
          ignoreThreshold: true,
          now: clock(),
        );
      }
      return committedJob;
    } on _ConsolidationOwnershipLost {
      return consolidation.getJob(job.id);
    }
  }

  String _buildBatchedConsolidationUserPrompt({
    required List<_PreparedBatchMember> members,
    required List<MemoryEntry> existingMemories,
    required Map<String, List<Map<String, dynamic>>> existingSummaries,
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
      'batchedMode': true,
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
      'conversations': [
        for (final m in members)
          {
            'conversationId': m.job.conversationId,
            if (m.priorContext.isNotEmpty)
              'priorContext': [for (final p in m.priorContext) p.toJson()],
            if (m.compactionReuse != null)
              'compactionSummary': {
                'summaryId': m.compactionReuse!.summaryId,
                'version': m.compactionReuse!.summaryVersion,
                'coveredMessageIds': m.compactionReuse!.coveredMessageIds,
                'text': m.compactionReuse!.summaryText,
              },
            'incrementalMessages': [
              for (final msg
                  in m.compactionReuse != null
                      ? m.compactionReuse!.uncoveredMessages
                      : m.validMessages)
                {
                  'id': msg.id,
                  'role': msg.role.name,
                  'createdAt': msg.createdAt.toIso8601String(),
                  'text': msg.text.length <= 1200
                      ? msg.text
                      : '${msg.text.substring(0, 1200)}…',
                },
            ],
          },
      ],
    });
  }
}

/// 解析多段短会话合批响应：严格按来源消息 ID 与会话归属切分每条候选操作，禁止跨会话混写来源。
({
  Map<String, List<ConsolidationCandidateOp>> opsByConversationId,
  Map<String, List<MemorySummaryItem>> summaryItemsByOpId,
  bool valid,
  String? error,
})
_parseBatchedConsolidationResponse(
  String rawOutput, {
  required String? defaultAssistantId,
  required String? defaultProjectId,
  required Set<String> validConversationIds,
  required Map<String, String> conversationIdByMessageId,
  required Map<String, List<String>> fallbackMessageIdsByConvId,
  String? fallbackConversationId,
}) {
  final cleaned = _extractJsonObject(rawOutput);
  if (cleaned == null) {
    return (
      opsByConversationId: const {},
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
      opsByConversationId: const {},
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
      opsByConversationId: const {},
      summaryItemsByOpId: const {},
      valid: false,
      error: '整理模型回执缺少 operations 列表',
    );
  }

  final opsByConv = <String, List<ConsolidationCandidateOp>>{};
  final summaryItemsByOpId = <String, List<MemorySummaryItem>>{};

  for (final item in rawList) {
    if (item is! Map) continue;
    final map = Map<String, dynamic>.from(item);
    final kind = ConsolidationCandidateOpKind.tryParse(map['kind'] as String?);
    if (kind == null) continue;

    final rawMsgIds = [
      for (final id in map['sourceMessageIds'] as List? ?? const [])
        if (id is String && id.isNotEmpty) id,
    ];
    final declaredConvId = (map['conversationId'] as String?)?.trim();

    // 优先通过来源消息 ID 精确反查所属会话；跨会话混用 sourceMessageIds 一律丢弃。
    String? resolvedConvId;
    var crossSessionMismatch = false;
    for (final msgId in rawMsgIds) {
      final ownerConv = conversationIdByMessageId[msgId];
      if (ownerConv == null) continue;
      if (resolvedConvId == null) {
        resolvedConvId = ownerConv;
      } else if (resolvedConvId != ownerConv) {
        crossSessionMismatch = true;
        break;
      }
    }
    if (crossSessionMismatch) continue;

    if (declaredConvId != null && declaredConvId.isNotEmpty) {
      if (!validConversationIds.contains(declaredConvId)) continue;
      if (resolvedConvId != null && resolvedConvId != declaredConvId) continue;
      resolvedConvId ??= declaredConvId;
    }
    resolvedConvId ??= fallbackConversationId;
    if (resolvedConvId == null ||
        !validConversationIds.contains(resolvedConvId)) {
      continue;
    }

    final scopedMsgIds = [
      for (final msgId in rawMsgIds)
        if (conversationIdByMessageId[msgId] == resolvedConvId) msgId,
    ];
    final fallbackIds = fallbackMessageIdsByConvId[resolvedConvId] ?? const [];

    final scopeType = MemoryScopeType.fromName(map['scopeType'] as String?);
    final ownerId = switch (scopeType) {
      MemoryScopeType.global => null,
      MemoryScopeType.assistant => defaultAssistantId,
      MemoryScopeType.project => defaultProjectId,
    };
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

    final op = ConsolidationCandidateOp(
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
      sourceMessageIds: scopedMsgIds.isEmpty ? fallbackIds : scopedMsgIds,
      reason: (map['reason'] as String? ?? '').trim(),
      confidence: ((map['confidence'] as num?)?.toDouble() ?? 0.75).clamp(
        0.0,
        1.0,
      ),
    );
    opsByConv.putIfAbsent(resolvedConvId, () => []).add(op);
  }

  return (
    opsByConversationId: opsByConv,
    summaryItemsByOpId: summaryItemsByOpId,
    valid: true,
    error: null,
  );
}
