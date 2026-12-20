import 'dart:convert';

import '../../../core/error/failure.dart';
import '../../../core/utils/id.dart';
import '../../../data/models/chat_message.dart';
import '../../../data/models/chat_request.dart';
import '../../../data/models/context_policy.dart';
import '../../../data/models/context_summary.dart';
import '../../../data/models/model_catalog.dart';
import '../../../data/models/model_request_record.dart';
import '../../../data/models/provider_profile.dart';
import '../../../data/models/reasoning_effort.dart';
import '../../../data/models/token_usage.dart';
import '../../../data/repositories/agent_context_repository.dart';
import '../../../data/repositories/model_request_repository.dart';
import '../../../providers/ai_provider.dart';
import '../../../providers/request_plan.dart';
import '../../tools/tool.dart';
import 'context_budget_governance.dart';
import 'context_builder.dart';
import 'context_meter.dart';
import 'prompt_assembly.dart';
import 'summary_request.dart';

/// 独立分派的摘要模型目标；为 null 时复用主对话模型与连接。
class SummaryModelTarget {
  const SummaryModelTarget({
    required this.profile,
    required this.modelId,
    required this.reasoningEffort,
    required this.contextWindow,
    required this.windowSource,
    required this.createProvider,
    this.catalogMaxOutputTokens,
    this.maxOutputTokens,
    this.temperature,
    this.topP,
    this.extraBody,
  });

  final ProviderProfile profile;
  final String modelId;
  final ReasoningEffort reasoningEffort;
  final int contextWindow;
  final ContextWindowSource windowSource;
  final int? catalogMaxOutputTokens;
  final int? maxOutputTokens;
  final double? temperature;
  final double? topP;
  final Map<String, dynamic>? extraBody;
  final Future<AiProvider> Function() createProvider;
}

class CompactionCoordinator {
  const CompactionCoordinator({
    required this.summaries,
    required this.requests,
  });
  final AgentContextRepository summaries;
  final ModelRequestRepository requests;
  static const summarySystem =
      '将历史对话材料整理为结构化累计摘要，供后续继续任务。'
      '按需保留非空段落（空段省略，不扩写原文）：当前目标、当前对象与版本、已确认约束与最近修正、已完成与待办、已取消事项、状态不明的外部操作、阻塞与关键决策、下一步。'
      '要求：摘要篇幅必须显著短于输入材料；'
      '若目标从旧目标替换为新目标，仅保留新目标为生效目标，旧目标归入已取消事项；'
      '保留关键文件路径、草稿/文案块标识与版本引用；'
      '已取消事项明确标注不因“继续”自动重启；'
      '对中断、超时或结果未确认的外部操作归入“状态不明的外部操作”，标注继续前先查证，防重复提交；'
      '合并已有摘要与新增材料，保持内容精炼准确。';

  Future<ContextBuild> build({
    required String conversationId,
    required String? runId,
    required String branchHeadId,
    required ProviderProfile profile,
    required AiProvider provider,
    required ChatRequest request,
    required RunCancellation cancellation,
    required Set<String> protectedIds,
    required bool canReadHistory,
    Future<bool> Function()? canReadHistoryNow,
    Future<List<ResolvedMessage>> Function()? reloadMessages,
    int? contextWindow,
    ContextWindowSource? windowSource,
    int? catalogMaxOutputTokens,
    ContextPolicy policy = const ContextPolicy(),
    bool force = false,
    bool measureOnly = false,
    bool allowInvalidBudget = false,
    bool isTemporarySession = false,
    AssembledSystemPrompt? assembledPrompt,
    SummaryModelTarget? summaryTarget,
    String? summaryUnavailableNotice,
    void Function(bool)? onSummarizing,
  }) async {
    const builder = ContextBuilder();
    const meter = ContextMeter();
    final previous = await summaries.list(conversationId);
    final records = await requests.list(conversationId);
    if (canReadHistoryNow != null) {
      canReadHistory = canReadHistory && await canReadHistoryNow();
    }
    final windowHadHistoryAccess = canReadHistory;
    final branchGroups = builder.groups(request.messages);
    final activeMatch = builder.activeWithCoverage(
      previous,
      request.messages,
      precomputedGroups: branchGroups,
    );
    final active = activeMatch?.summary;
    final sourceGeneration = active?.resultingGeneration ?? 'original';
    var selected = builder.select(
      messages: request.messages,
      summary: active,
      summaries: previous,
      protectedIds: protectedIds,
      canReadHistory: canReadHistory,
      precomputedCoverage: activeMatch?.covered,
      precomputedGroups: branchGroups,
    );
    var plan = await planRequest(profile, request.copyWith(messages: selected));
    var measurement = await meter.measure(
      conversationId: conversationId,
      plan: plan,
      generation: sourceGeneration,
      requests: records,
      contextWindow: contextWindow,
      windowSource: windowSource,
      catalogMaxOutputTokens: catalogMaxOutputTokens,
      policy: policy,
      assembledPrompt: assembledPrompt,
    );
    void checkBudget() {
      if (measurement.inputBudget <= 0 ||
          measurement.outputReserveTokens <= 0 ||
          measurement.estimatedInputTokens > measurement.inputBudget) {
        throw const OperationFailure(
          '上下文超出本地预算，无法完整保留当前任务与工具结果。请减少输入或检查模型上下文窗口配置。',
        );
      }
    }

    if (!allowInvalidBudget &&
        (measurement.inputBudget <= 0 ||
            measurement.outputReserveTokens <= 0)) {
      throw OperationFailure(
        '上下文预算配置不可用：窗口 ${measurement.windowTokens}，输出预留 '
        '${measurement.outputReserveTokens}，协议余量 ${measurement.marginTokens}。'
        '请在模型设置中检查上下文窗口与输出上限。',
      );
    }
    var applied = active;
    String? notice;
    var before = plan.estimatedInputTokens;
    // 确定性阶梯裁剪为纯内存变换（零模型调用、零持久化副作用），只读预览与真实发送共用以保持计量一致；
    // 裁剪后经协议重测若已回落到阈值以内，可避免无谓的摘要模型请求或无历史可摘要时的硬失败。
    if (!cancellation.isCancelled &&
        ((!force &&
                measurement.estimatedInputTokens >
                    measurement.inputBudget * policy.trigger) ||
            measurement.estimatedInputTokens > measurement.inputBudget)) {
      final fixedPrefixTokens =
          measurement.systemTokens + measurement.toolTokens;
      final trimTargetBudget = !force
          ? (measurement.inputBudget * policy.trigger).floor()
          : measurement.inputBudget;
      final trimResult = ContextBudgetGovernance.applyOverflowTrimming(
        messages: selected,
        fixedPrefixTokens: fixedPrefixTokens,
        inputBudget: trimTargetBudget,
        protectedMessageIds: protectedIds,
      );
      final didTrim = trimResult.appliedActions.any(
        (action) =>
            action != ContextTrimAction.requiresCompaction &&
            action != ContextTrimAction.rejected,
      );
      if (didTrim) {
        final trimmedPlan = await planRequest(
          profile,
          request.copyWith(messages: trimResult.messages),
        );
        if (trimmedPlan.estimatedInputTokens < before) {
          selected = trimResult.messages;
          plan = trimmedPlan;
          before = trimmedPlan.estimatedInputTokens;
          measurement = await meter.measure(
            conversationId: conversationId,
            plan: plan,
            generation: sourceGeneration,
            requests: const [],
            contextWindow: contextWindow,
            windowSource: windowSource,
            catalogMaxOutputTokens: catalogMaxOutputTokens,
            policy: policy,
            assembledPrompt: assembledPrompt,
          );
        }
      }
    }
    if (!measureOnly &&
        !cancellation.isCancelled &&
        (force ||
            measurement.estimatedInputTokens >
                measurement.inputBudget * policy.trigger)) {
      var parent = active;
      var covered = activeMatch == null
          ? <String>{}
          : Set<String>.of(activeMatch.covered);
      final jobId = generateId();
      final target = (measurement.inputBudget * policy.target).floor();
      var stageBefore = before;
      // 保留尾段预算须扣除固定系统提示与工具定义占用，避免窄窗口下 recent 大于全部可用消息预算而每次仅裁 1 条消息。
      final availableMessageBudget =
          (measurement.inputBudget -
                  measurement.systemTokens -
                  measurement.toolTokens)
              .clamp(0, measurement.inputBudget);
      var recent = (availableMessageBudget * policy.recent).floor().clamp(
        0,
        20000,
      );
      // 显式整理/服务端超窗时尝试更小窗口，但仍由分组器保护最新完整交互。
      if (force) recent = 0;
      for (var stage = 0; stage < 3 && !cancellation.isCancelled; stage++) {
        final source = builder.summarySource(
          request.messages,
          alreadyCovered: covered,
          protectedIds: protectedIds,
          recentTokens: recent,
          canReadHistory: canReadHistory,
          precomputedGroups: branchGroups,
        );
        if (source == null) {
          notice = '没有可安全整理的旧历史，当前任务与完整动作组保持不变';
          break;
        }
        if (summaryUnavailableNotice != null) {
          notice = summaryUnavailableNotice;
          break;
        }
        final summaryProfile = summaryTarget?.profile ?? profile;
        final summaryModelId = summaryTarget?.modelId ?? request.modelId;
        // 未指定独立摘要模型时默认关闭推理，避免继承主会话高思考等级耗尽摘要输出预算或大幅拖慢压缩。
        final summaryEffort =
            summaryTarget?.reasoningEffort ?? ReasoningEffort.off;
        final summaryWindow =
            summaryTarget?.contextWindow ?? measurement.windowTokens;
        final summaryWindowSource = summaryTarget?.windowSource ?? windowSource;
        final summaryCatalogOutput =
            summaryTarget?.catalogMaxOutputTokens ?? catalogMaxOutputTokens;
        final summaryMaxOutput =
            (summaryTarget != null
                    ? (summaryTarget.maxOutputTokens ??
                          ModelCatalog.localDefaultOutputReserve)
                    : (plan.effectiveOutputTokens ??
                          ModelCatalog.localDefaultOutputReserve))
                .clamp(1, 4096);
        final summaryTemperature = summaryTarget != null
            ? summaryTarget.temperature
            : request.temperature;
        final summaryTopP = summaryTarget != null
            ? summaryTarget.topP
            : request.topP;
        final summaryExtraBody = summaryTarget != null
            ? summaryTarget.extraBody
            : request.extraBody;
        // Upper-bound binary search O(log G) over monotonic prefix sizes instead of O(G^2) count--:
        // tests full count first (1-step fast path), then binary searches [1 .. n-1] for the
        // exact largest prefix fitting inside `available`.
        Future<({SummarySource batch, RequestPlan plan, bool fits})> tryCount(
          int k,
        ) async {
          final groups = source.groups.sublist(0, k);
          final prefix = [for (final g in groups) ...g.messages];
          final seenIds = <String>{};
          final coveredIds = <String>[
            for (final m in prefix)
              if (m.sourceMessageId != null && seenIds.add(m.sourceMessageId!))
                m.sourceMessageId!,
          ];
          final remaining = [
            for (final g in source.groups.sublist(k)) ...g.messages,
            ...source.tail,
          ];
          final candidateBatch = SummarySource(
            groups,
            remaining,
            coveredIds,
            builder.fingerprint(prefix),
          );
          final summaryRequest = ChatRequest(
            modelId: summaryModelId,
            systemPrompt: summarySystem,
            messages: [
              ResolvedMessage(
                role: ChatRole.user,
                parts: [
                  ResolvedText(
                    jsonEncode({
                      if (parent != null)
                        'previousSummary': {
                          'id': parent.id,
                          'text': parent.text,
                        },
                      'newHistory': _summaryEvidence(prefix),
                    }),
                  ),
                ],
              ),
            ],
            // 摘要沿用目标模型协议参数/本地上限策略，不把目录预留注入请求。
            maxOutputTokens: summaryMaxOutput,
            temperature: summaryTemperature,
            topP: summaryTopP,
            extraBody: summaryExtraBody,
            reasoningEffort: summaryEffort,
            cacheScope: 'compact:$conversationId',
          );
          final planned = await planRequest(summaryProfile, summaryRequest);
          final available =
              summaryWindow -
              (planned.effectiveOutputTokens ?? 4096) -
              policy.margin;
          return (
            batch: candidateBatch,
            plan: planned,
            fits: available > 0 && planned.estimatedInputTokens <= available,
          );
        }

        final totalGroups = source.groups.length;
        var count = 0;
        SummarySource? batch;
        RequestPlan? summaryPlan;
        if (totalGroups > 0) {
          final fullAttempt = await tryCount(totalGroups);
          if (fullAttempt.fits) {
            count = totalGroups;
            batch = fullAttempt.batch;
            summaryPlan = fullAttempt.plan;
          } else if (totalGroups > 1) {
            var lo = 1;
            var hi = totalGroups - 1;
            while (lo <= hi) {
              final mid = (lo + hi) >> 1;
              final probe = await tryCount(mid);
              if (probe.fits) {
                count = mid;
                batch = probe.batch;
                summaryPlan = probe.plan;
                lo = mid + 1;
              } else {
                hi = mid - 1;
              }
            }
          }
        }
        if (count == 0 || batch == null || summaryPlan == null) {
          notice = '摘要材料本身超过预算，原窗口保持不变';
          break;
        }
        // 暂态失败不自动重试；同一运行、同一父来源不再次收费。
        if (runId != null &&
            previous.any(
              (s) =>
                  s.runId == runId &&
                  s.fingerprint == batch!.fingerprint &&
                  s.parentSummaryId == parent?.id,
            )) {
          notice = '本次任务已整理过相同来源，不重复请求';
          break;
        }
        final candidate = ContextSummary(
          id: generateId(),
          conversationId: conversationId,
          runId: runId,
          branchEndId: branchHeadId,
          coveredMessageIds: batch.coveredIds,
          fingerprint: batch.fingerprint,
          sourceModel: '${summaryProfile.id}/$summaryModelId',
          createdAt: DateTime.now(),
          parentSummaryId: parent?.id,
          jobId: jobId,
          sourceGeneration: sourceGeneration,
          firstKeptMessageId: batch.tail.firstOrNull?.sourceMessageId,
          beforeTokens: before,
          targetTokens: target,
        );
        await summaries.save(candidate);
        final requestId = generateId();
        final summaryMeasurement = await meter.measure(
          conversationId: conversationId,
          plan: summaryPlan,
          generation: sourceGeneration,
          requests: const [],
          contextWindow: summaryWindow,
          windowSource: summaryWindowSource,
          catalogMaxOutputTokens: summaryCatalogOutput,
          policy: policy,
        );
        await requests.prepare(
          ModelRequestRecord(
            id: requestId,
            conversationId: conversationId,
            runId: runId,
            profileId: summaryProfile.id,
            protocol: summaryProfile.protocol.name,
            requestedModelId: summaryModelId,
            purpose:
                request.messages
                        .where(
                          (m) => m.role == ChatRole.user && !m.isDynamicContext,
                        )
                        .length <=
                    1
                ? ModelRequestPurpose.turnPrefixSummary
                : ModelRequestPurpose.contextSummary,
            summaryId: candidate.id,
            summaryJobId: jobId,
            contextSnapshot: isTemporarySession
                ? const {}
                : summaryMeasurement.toSnapshot(),
            createdAt: DateTime.now(),
          ),
        );
        onSummarizing?.call(true);
        TokenUsage? usage;
        var revision = 0;
        String? responseModel;
        SummaryResponse response;
        try {
          final activeSummaryProvider = summaryTarget != null
              ? await summaryTarget.createProvider()
              : provider;
          response = await requestSummary(
            activeSummaryProvider,
            summaryPlan.prepared,
            cancellation,
            onStart: () async {
              if (cancellation.isCancelled) return false;
              await requests.start(requestId);
              if (cancellation.isCancelled) {
                await requests.cancelBeforeStart(requestId);
                return false;
              }
              return true;
            },
            onProgress: (text, value, sample, model) async {
              usage = value;
              revision = sample;
              responseModel = model;
              await summaries.db.transaction(() async {
                await requests.sample(
                  requestId,
                  value,
                  sample,
                  responseModelId: model,
                );
                await summaries.save(
                  candidate.finish(SummaryStatus.running, text),
                );
              });
            },
          );
        } on StorageFailure {
          await requests.interruptPending(
            runId: runId,
            errorCode: 'storageError',
          );
          rethrow;
        } finally {
          onSummarizing?.call(false);
        }
        var finished = candidate.finish(
          response.cancelled
              ? SummaryStatus.cancelled
              : response.completed
              ? SummaryStatus.completed
              : SummaryStatus.failed,
          response.text,
        );
        await requests.settle(
          requestId,
          status: response.cancelled
              ? ModelRequestStatus.cancelled
              : response.completed
              ? ModelRequestStatus.completed
              : ModelRequestStatus.failed,
          usage: usage,
          revision: revision,
          usageComplete: response.completed && usage != null,
          responseModelId: responseModel,
          errorCode: response.completed
              ? null
              : response.cancelled
              ? 'cancelled'
              : 'summaryFailed',
          persistResult: () => summaries.save(finished),
        );
        previous.insert(0, finished);
        if (canReadHistory &&
            canReadHistoryNow != null &&
            !await canReadHistoryNow()) {
          canReadHistory = false;
          notice = '历史读取权限已收紧，摘要未采用';
          await summaries.save(
            finished.finish(
              finished.status,
              finished.text,
              adoption: SummaryAdoption.stale,
              reason: notice,
            ),
          );
          break;
        }
        if (!response.completed ||
            response.cancelled ||
            cancellation.isCancelled) {
          notice = response.cancelled ? '已停止整理，原窗口保持不变' : '摘要生成未完成，原窗口保持不变';
          break;
        }
        var proposed = builder.select(
          messages: request.messages,
          summary: finished,
          summaries: previous,
          protectedIds: protectedIds,
          canReadHistory: canReadHistory,
        );
        var nextPlan = await planRequest(
          profile,
          request.copyWith(messages: proposed),
        );
        final postSummaryLimit = force
            ? measurement.inputBudget
            : (measurement.inputBudget * policy.trigger).floor();
        // 当需要「摘要 + 确定性裁剪」组合才能装进窗口时，对摘要后保留的尾部应用相同的纯内存裁剪再评估收益与准入。
        if (!cancellation.isCancelled &&
            nextPlan.estimatedInputTokens > postSummaryLimit) {
          final postTrim = ContextBudgetGovernance.applyOverflowTrimming(
            messages: proposed,
            fixedPrefixTokens:
                measurement.systemTokens + measurement.toolTokens,
            inputBudget: postSummaryLimit,
            protectedMessageIds: protectedIds,
          );
          final didPostTrim = postTrim.appliedActions.any(
            (action) =>
                action != ContextTrimAction.requiresCompaction &&
                action != ContextTrimAction.rejected,
          );
          if (didPostTrim) {
            final trimmedNextPlan = await planRequest(
              profile,
              request.copyWith(messages: postTrim.messages),
            );
            if (trimmedNextPlan.estimatedInputTokens <
                nextPlan.estimatedInputTokens) {
              proposed = postTrim.messages;
              nextPlan = trimmedNextPlan;
            }
          }
        }
        final after = nextPlan.estimatedInputTokens;
        final gain = after < stageBefore;
        final withinLimit =
            after <= measurement.inputBudget &&
            (force || after <= measurement.inputBudget * policy.trigger);
        final hasNextStage =
            stage < 2 &&
            builder.summarySource(
                  request.messages,
                  alreadyCovered: {...covered, ...batch.coveredIds},
                  protectedIds: protectedIds,
                  recentTokens: (recent * .5).floor(),
                  canReadHistory: canReadHistory,
                  precomputedGroups: branchGroups,
                ) !=
                null;
        // 自动压缩若只落回 trigger 附近且尾部仍有可压缩历史，继续推进到 target，防止下轮立刻重触发压缩。
        final canAdvanceToTarget =
            !force && withinLimit && after > target && hasNextStage;
        // 若已无下一阶段可继续推进且本次产生净收益并落入硬预算 inputBudget，则激活该检查点，
        // 避免窄窗口下反复生成被判 tooLarge 丢弃的摘要而陷入死循环。
        final terminalBestEffortFit =
            !force && !hasNextStage && gain && after <= measurement.inputBudget;
        final fits =
            (withinLimit && !canAdvanceToTarget) || terminalBestEffortFit;
        finished = finished.finish(
          finished.status,
          finished.text,
          afterTokens: after,
          adoption: !gain
              ? SummaryAdoption.noGain
              : fits
              ? SummaryAdoption.pending
              : SummaryAdoption.tooLarge,
          reason: !gain
              ? '摘要未降低本地估算体积，保留原窗口'
              : !fits
              ? '仍高于压缩阈值，未激活'
              : null,
        );
        await summaries.save(finished);
        previous[0] = finished;
        notice = finished.reason;
        if (!gain) {
          // 首阶段仅覆盖极少旧消息时，摘要包装开销可能导致 noGain；
          // 若缩小 recent 可覆盖严格更多历史消息，则保持原 parent 重试更大批次。
          final nextRecent = (recent * .5).floor();
          if (!force && stage < 2 && nextRecent < recent) {
            final wider = builder.summarySource(
              request.messages,
              alreadyCovered: covered,
              protectedIds: protectedIds,
              recentTokens: nextRecent,
              canReadHistory: canReadHistory,
              precomputedGroups: branchGroups,
            );
            if (wider != null &&
                wider.coveredIds.length > batch.coveredIds.length) {
              recent = nextRecent;
              continue;
            }
          }
          break;
        }
        if (fits && !cancellation.isCancelled) {
          final activated = await summaries.activate(
            finished,
            expectedHead: branchHeadId,
            isCancelled: () => cancellation.isCancelled,
            validateSource: () async {
              if (canReadHistory &&
                  canReadHistoryNow != null &&
                  !await canReadHistoryNow()) {
                return false;
              }
              final latest = reloadMessages == null
                  ? request.messages
                  : await reloadMessages();
              return builder.coverage(finished, previous, latest) != null;
            },
          );
          if (!activated) {
            notice = '来源已变化，摘要未采用';
            break;
          }
          applied = finished;
          notice = '已采用摘要；原始历史和请求用量仍保留';
          selected = proposed;
          plan = nextPlan;
          // 激活后必须丢弃压缩前 usage 修正值。
          measurement = await meter.measure(
            conversationId: conversationId,
            plan: plan,
            generation: finished.id,
            requests: const [],
            contextWindow: contextWindow,
            windowSource: windowSource,
            catalogMaxOutputTokens: catalogMaxOutputTokens,
            policy: policy,
            assembledPrompt: assembledPrompt,
          );
          break;
        }
        // 中间候选不激活，但可参与下一阶段；每阶段推进覆盖并减少输入。
        parent = finished;
        covered = {...covered, ...batch.coveredIds};
        stageBefore = after;
        recent = (recent * .5).floor();
      }
    }
    // 整理期间收紧许可后，连旧检查点也按只保留助手叙述的规则重新投影。
    if (windowHadHistoryAccess &&
        canReadHistoryNow != null &&
        !await canReadHistoryNow()) {
      selected = builder.select(
        messages: request.messages,
        summary: applied,
        summaries: previous,
        protectedIds: protectedIds,
        canReadHistory: false,
      );
      plan = await planRequest(profile, request.copyWith(messages: selected));
      measurement = await meter.measure(
        conversationId: conversationId,
        plan: plan,
        generation: applied?.id ?? 'original',
        requests: const [],
        contextWindow: contextWindow,
        windowSource: windowSource,
        catalogMaxOutputTokens: catalogMaxOutputTokens,
        policy: policy,
        assembledPrompt: assembledPrompt,
      );
    }
    if (!measureOnly && !cancellation.isCancelled) checkBudget();
    return ContextBuild(
      selected,
      measurement.estimatedInputTokens,
      ContextBudget(
        contextWindow: measurement.windowTokens,
        maxOutputTokens: measurement.outputReserveTokens,
        margin: measurement.marginTokens,
      ),
      summaryId: applied?.id,
      measurement: measurement,
      preparedRequest: plan.prepared,
      compactionNotice: notice,
    );
  }

  List<Map<String, dynamic>> _summaryEvidence(List<ResolvedMessage> messages) =>
      [
        for (final message in messages)
          {
            ...messageEvidence(message, includeState: false),
            'parts': [
              for (final part in message.parts)
                if (part is ResolvedToolResult &&
                    utf8.encode(part.content).length > 4096)
                  {
                    'result': part.recordId ?? part.callId,
                    'status': part.status,
                    'terminalCategory': toolResultTerminalCategory(part),
                    'isError': part.isError,
                    'contentPreview': String.fromCharCodes(
                      part.content.runes.take(1024),
                    ),
                    'truncated': true,
                    'artifacts': part.artifactIds,
                  }
                else
                  (messageEvidence(
                            ResolvedMessage(role: message.role, parts: [part]),
                            includeState: false,
                          )['parts']
                          as List)
                      .single,
            ],
          },
      ];
}
