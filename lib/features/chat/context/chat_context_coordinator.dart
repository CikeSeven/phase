import '../../../core/error/failure.dart';
import '../../../core/utils/logger.dart';
import '../../../data/datasources/local/secure_key_storage.dart';
import '../../../data/datasources/local/settings_storage.dart';
import '../../../data/models/agent_run.dart';
import '../../../data/models/attachment.dart';
import '../../../data/models/chat_message.dart';
import '../../../data/models/chat_request.dart';
import '../../../data/models/conversation_mode.dart';
import '../../../data/models/model_catalog.dart';
import '../../../data/models/model_routing.dart';
import '../../../data/models/personalization.dart';
import '../../../data/models/provider_gateway.dart';
import '../../../data/models/reasoning_effort.dart';
import '../../../data/models/provider_profile.dart';
import '../../../data/repositories/agent_context_repository.dart';
import '../../../data/repositories/agent_run_repository.dart';
import '../../../data/repositories/assistant_repository.dart';
import '../../../data/repositories/conversation_repository.dart';
import '../../../data/repositories/memory_repository.dart';
import '../../../data/repositories/model_request_repository.dart';
import '../../../data/repositories/personalization_repository.dart';
import '../../../data/repositories/project_repository.dart';
import '../../../data/repositories/provider_credential_resolver.dart';
import '../../../data/repositories/provider_profile_repository.dart';
import '../../../providers/ai_provider.dart';
import '../../../providers/provider_factory.dart';
import '../../../providers/request_plan.dart';
import '../../memory/memory_retrieval_service.dart';
import '../../tools/tool.dart';
import '../chat_model_selection.dart';
import '../runtime/chat_run_factory.dart';
import '../runtime/chat_run_update.dart';
import 'awareness/context_awareness_models.dart';
import 'awareness/context_orchestrator.dart';
import 'awareness/context_sources.dart';
import 'awareness/ui_perception_port.dart';
import 'builtin_behavior_templates.dart';
import 'compaction_coordinator.dart';
import 'context_budget_governance.dart';
import 'context_builder.dart';
import 'context_configuration.dart';
import 'context_meter.dart';
import 'history_resolver.dart';
import 'prompt_assembly.dart';
import 'run_dynamic_context_session.dart';
import 'tool_history_authorization.dart';

/// 真正只读的下一轮上下文预览结果（零模型调用、零记忆写入、零写 DB、零触发压缩）。
class NextTurnContextPreview {
  const NextTurnContextPreview({
    required this.conversationId,
    required this.assembledPrompt,
    required this.moduleOrder,
    required this.breakdown,
    required this.personalizationDiagnostics,
    this.measurement,
    this.contextBuild,
    this.budgetWarning,
  });

  final String conversationId;
  final AssembledSystemPrompt? assembledPrompt;
  final List<String> moduleOrder;
  final ContextTokenBreakdown breakdown;
  final ContextAssemblyDiagnostics? personalizationDiagnostics;
  final ContextMeasurement? measurement;
  final ContextBuild? contextBuild;
  final String? budgetWarning;
}

/// 上下文接线不持有页面状态，也不另建计量、摘要或历史事实来源。
class ChatContextCoordinator {
  const ChatContextCoordinator({
    required this.conversations,
    required this.runs,
    required this.summaries,
    required this.requests,
    required this.keys,
    required this.buildProvider,
    this.credentials,
    this.settings,
    this.profiles,
    this.modelCatalog,
    this.loadModelCatalog,
    this.personalization,
    this.assistants,
    this.memories,
    this.retrievalService,
    this.projects,
    this.loadProjects,
    this.uiPerception,
    this.onDiagnostics,
  });
  final ConversationRepository conversations;
  final AgentRunRepository runs;
  final AgentContextRepository summaries;
  final ModelRequestRepository requests;
  final SecureKeyStorage keys;
  final ProviderCredentialResolver? credentials;
  final SettingsStorage? settings;
  final ProviderProfileRepository? profiles;
  final ModelCatalog? modelCatalog;
  final Future<ModelCatalog> Function()? loadModelCatalog;
  final AiProvider Function(ProviderProfile, String) buildProvider;
  final PersonalizationRepository? personalization;
  final AssistantRepository? assistants;
  final MemoryRepository? memories;
  final MemoryRetrievalService? retrievalService;
  final ProjectRepository? projects;
  final Future<ProjectRepository> Function()? loadProjects;
  final UiPerceptionContextProvider? uiPerception;
  final void Function(String conversationId, ContextAssemblyDiagnostics)?
  onDiagnostics;

  static ResolvedNativeSearch? _requestNativeSearch(
    ProviderProfile profile, {
    required bool supportsTools,
  }) {
    final resolved = resolveNativeSearch(
      protocol: profile.protocol,
      presetId: profile.presetId,
      baseUrl: profile.baseUrl,
      config: profile.gatewayConfig.nativeSearch,
    );
    if (resolved == null) return null;
    if (resolved.usesProviderDirectApi) return null;
    if (resolved.usesClientPassthroughTool && !supportsTools) return null;
    return resolved;
  }

  Future<
    ({
      String systemPrompt,
      AssembledSystemPrompt? assembledPrompt,
      List<ResolvedMessage> messages,
      ContextAssemblyDiagnostics? diagnostics,
      EffectiveContextPolicy? policy,
    })
  >
  _assembleDynamicContext({
    required String conversationId,
    required String? assistantId,
    required RunConfiguration configuration,
    required List<ResolvedMessage> messages,
    required List<ToolDefinition> tools,
    required ConversationThread? thread,
    ProviderProfile? profile,
    String? modelId,
    Set<String> protectedIds = const {},
    bool recordDiagnostics = true,
    RetrievalExecutionIntent executionIntent =
        RetrievalExecutionIntent.actualSend,
    RunDynamicContextSession? dynamicSession,
    bool forceRefreshSnapshot = false,
  }) async {
    final fallbackPrompt = contextSystemPrompt(configuration);
    final memoriesRepo = memories;
    final personalizationRepo = personalization;
    final historyDb = memoriesRepo?.db ?? summaries.db;
    if (memoriesRepo == null && personalizationRepo == null) {
      final frozenOnly = configuration.effectiveContextPolicy;
      final sanitized = frozenOnly == null
          ? messages
          : await filterRevokedToolHistory(
              messages,
              policy: frozenOnly,
              conversationId: conversationId,
              assistantId: assistantId,
              projectId:
                  thread?.conversation.projectId ?? configuration.projectId,
              db: historyDb,
            );
      return (
        systemPrompt: fallbackPrompt,
        assembledPrompt: null,
        messages: sanitized,
        diagnostics: null,
        policy: frozenOnly,
      );
    }

    final globalSettings = personalizationRepo != null
        ? await personalizationRepo.load()
        : const GlobalPersonalizationSettings();
    final assistant = assistantId != null && assistants != null
        ? await assistants!.getById(assistantId)
        : null;
    final conv = thread?.conversation;
    final projectId = conv?.projectId ?? configuration.projectId;
    final projectRepo = projectId != null
        ? (projects ?? (loadProjects != null ? await loadProjects!() : null))
        : null;
    final project = projectId != null && projectRepo != null
        ? await projectRepo.get(projectId)
        : null;

    final livePolicy = resolveEffectiveContextPolicy(
      global: globalSettings,
      assistantPolicy: assistant?.contextPolicy,
      legacyAssistantMemoryScope:
          assistant?.memoryScope ?? configuration.memoryScope,
      assistantConversationPrivacyEnabled:
          assistant?.conversationPrivacyEnabled ?? false,
      isTemporarySession: conv?.isTemporary ?? false,
      sessionPolicy: conv?.sessionContextPolicy,
      hasProject: projectId != null,
    );
    final frozen = configuration.effectiveContextPolicy;
    final effectivePolicy = frozen != null
        ? frozen.intersect(livePolicy)
        : livePolicy;

    // 权限在运行中途收紧、或旧快照仍夹带用户全局个性化段时才重建稳定前缀；
    // 临时会话或本来就不含用户段的冻结运行快照不再每轮从 DB 重读覆写，保证快照稳定与前缀缓存命中。
    final tightened =
        frozen != null && livePolicy.isTightenedComparedTo(frozen);
    final needsStripUserSections =
        !effectivePolicy.userInstructionsEnabled &&
        containsUserPersonalizationSections(configuration.systemPrompt);
    final sanitizedFallback = stripUserPersonalizationSections(
      configuration.systemPrompt,
    );
    // 当 assistant == null 时，configuration.systemPrompt 可能已包含 PromptAssembler 拼入的内置行为模板；
    // 重建前先剥离内置前缀，避免 fallbackSystemPrompt 被再次拼接导致行为模板重复出现。
    final effectiveFallback = assistant == null
        ? _stripBuiltinBehaviorPrefix(
            sanitizedFallback,
            configuration.conversationMode,
          )
        : sanitizedFallback;
    final assembledPrompt = PromptAssembler.assemble(
      conversationMode: configuration.conversationMode,
      assistant: assistant,
      globalSettings: globalSettings,
      policy: effectivePolicy,
      fallbackSystemPrompt: effectiveFallback,
    );
    final stablePrompt = (tightened || needsStripUserSections)
        ? assembledPrompt.text
        : fallbackPrompt;

    // 权限撤销或收紧时在请求投影前过滤旧的记忆与跨会话工具回执，保持 tool_call/tool_result 配对完整。
    final authorizedMessages = await filterRevokedToolHistory(
      messages,
      policy: effectivePolicy,
      conversationId: conversationId,
      assistantId: assistantId,
      projectId: projectId,
      db: historyDb,
    );

    // 先按已激活摘要确定实际发送历史窗口，再以协议计量口径（Token 而非 UTF-8 字节）计算剩余个性化预算。
    const builder = ContextBuilder();
    final existingSummaries = await summaries.list(conversationId);
    final branchGroups = builder.groups(authorizedMessages);
    final activeMatch = builder.activeWithCoverage(
      existingSummaries,
      authorizedMessages,
      precomputedGroups: branchGroups,
    );
    final effectiveProtectedIds = protectedIds.isNotEmpty
        ? protectedIds
        : {
            ?authorizedMessages
                .where((m) => m.role == ChatRole.user && !m.isDynamicContext)
                .lastOrNull
                ?.sourceMessageId,
          };
    final windowMessages = builder.select(
      messages: authorizedMessages,
      summary: activeMatch?.summary,
      summaries: existingSummaries,
      protectedIds: effectiveProtectedIds,
      canReadHistory: tools.any((tool) => tool.name == 'read_history'),
      precomputedCoverage: activeMatch?.covered,
      precomputedGroups: branchGroups,
    );

    final int effectiveInputWindow;
    final int baseEstimate;
    if (profile != null && modelId != null && modelId.isNotEmpty) {
      final basePlan = await planRequest(
        profile,
        ChatRequest(
          cacheScope: 'chat:$conversationId',
          modelId: modelId,
          messages: windowMessages,
          systemPrompt: stablePrompt,
          tools: tools,
          nativeSearch: _requestNativeSearch(
            profile,
            supportsTools: configuration.supportsTools,
          ),
          reasoningEffort: configuration.supportsReasoning
              ? configuration.modelSelection.reasoningEffort
              : ReasoningEffort.off,
          temperature: configuration.modelSelection.temperature,
          topP: configuration.modelSelection.topP,
          maxOutputTokens: configuration.modelSelection.maxOutputTokens,
          extraBody: configuration.modelSelection.extraBody,
        ),
      );
      final windowTokens =
          configuration.contextWindow ?? ModelCatalog.localDefaultWindow;
      final usableCatalogReserve = usableCatalogOutputReserve(
        windowTokens: windowTokens,
        catalogMaxOutputTokens: configuration.catalogMaxOutputTokens,
        marginTokens: configuration.contextPolicy.margin,
      );
      final budget = ContextBudget(
        contextWindow: configuration.contextWindow,
        maxOutputTokens:
            basePlan.effectiveOutputTokens ??
            configuration.modelSelection.maxOutputTokens ??
            usableCatalogReserve,
        margin: configuration.contextPolicy.margin,
      );
      effectiveInputWindow = budget.input;
      baseEstimate = basePlan.estimatedInputTokens;
    } else {
      final windowTokens =
          configuration.contextWindow ?? ModelCatalog.localDefaultWindow;
      final usableCatalogReserve = usableCatalogOutputReserve(
        windowTokens: windowTokens,
        catalogMaxOutputTokens: configuration.catalogMaxOutputTokens,
        marginTokens: configuration.contextPolicy.margin,
      );
      final budget = ContextBudget(
        contextWindow: configuration.contextWindow,
        maxOutputTokens:
            configuration.modelSelection.maxOutputTokens ??
            usableCatalogReserve,
        margin: configuration.contextPolicy.margin,
      );
      effectiveInputWindow = budget.input;
      baseEstimate =
          ContextBudget.estimateText(stablePrompt) +
          ContextBudget.estimateTools(tools) +
          windowMessages.fold<int>(
            0,
            (sum, m) => sum + ContextBudget.estimateMessage(m),
          );
    }
    final availableRemaining = effectiveInputWindow - baseEstimate;
    final activeSummaryId = activeMatch?.summary.id;
    final isTemporary = conv?.isTemporary ?? false;

    // 同轮多步工具循环内优先复用冻结的 personalization_snapshot，
    // 仅在授权变更、压缩重建或剩余预算不足时重新装配；记忆写操作则以尾部 memory_delta 增量声明。
    if (!forceRefreshSnapshot &&
        dynamicSession != null &&
        dynamicSession.canReuse(
          authorizationFingerprint: effectivePolicy.authorizationFingerprint,
          isTemporarySession: isTemporary,
          activeSummaryId: activeSummaryId,
          availableRemainingTokens: availableRemaining,
        )) {
      final delta = dynamicSession.buildMemoryDeltaMessage();
      final reusedDiagnostics = dynamicSession.buildReusedDiagnostics();
      if (recordDiagnostics && reusedDiagnostics != null) {
        onDiagnostics?.call(conversationId, reusedDiagnostics);
      }
      return (
        systemPrompt: dynamicSession.frozenStableSystemPrompt ?? stablePrompt,
        assembledPrompt:
            dynamicSession.frozenAssembledPrompt ?? assembledPrompt,
        messages: attachDynamicContextSnapshot(
          authorizedMessages,
          dynamicSession.frozenDynamicMessage,
          anchorUserMessageId: dynamicSession.anchorUserMessageId,
          trailingDeltaMessage: delta,
        ),
        diagnostics: reusedDiagnostics,
        policy: effectivePolicy,
      );
    }

    final currentInput = _latestUserInputText(
      authorizedMessages,
      thread?.branch,
    );
    final sources = <ContextSource>[
      if (memoriesRepo != null) UserProfileAndSummarySource(memoriesRepo),
      if (memoriesRepo != null)
        LongTermMemorySource(memoriesRepo, retrievalService: retrievalService),
      if (memoriesRepo != null)
        RecentConversationsSource(memoriesRepo.db, memories: memoriesRepo),
      if (projectRepo != null)
        ProjectContextSource(
          projects: projectRepo,
          conversations: conversations,
        ),
      HostEnvironmentSource(memories: memoriesRepo),
      if (uiPerception != null) GenerativeUiStateSource(uiPerception!),
    ];
    final orchestrator = ContextOrchestrator(sources: sources);
    final snapshot = await orchestrator.assemble(
      conversationId: conversationId,
      policy: effectivePolicy,
      globalSettings: globalSettings,
      currentInput: currentInput,
      effectiveInputWindow: effectiveInputWindow,
      availableRemainingTokens: availableRemaining,
      assistant: assistant,
      projectId: projectId,
      projectName: project?.name,
      workspace: configuration.workspace,
      recentMessages: thread?.branch ?? const [],
      conversationMode: configuration.conversationMode,
      executionIntent: executionIntent,
      precomputedStablePrompt: stablePrompt,
      fallbackSystemPrompt: stablePrompt,
    );

    final anchorUserMessageId = authorizedMessages
        .where((m) => m.role == ChatRole.user && !m.isDynamicContext)
        .lastOrNull
        ?.sourceMessageId;
    if (dynamicSession != null &&
        recordDiagnostics &&
        executionIntent == RetrievalExecutionIntent.actualSend) {
      dynamicSession.freeze(
        dynamicMessage: snapshot.dynamicMessage,
        diagnostics: snapshot.diagnostics,
        assembledPrompt: assembledPrompt,
        stableSystemPrompt: stablePrompt,
        authorizationFingerprint: effectivePolicy.authorizationFingerprint,
        isTemporarySession: isTemporary,
        activeSummaryId: activeSummaryId,
        anchorUserMessageId: anchorUserMessageId,
        snapshotTokens: snapshot.diagnostics.budget.usedTokens,
      );
    }

    if (recordDiagnostics) {
      onDiagnostics?.call(conversationId, snapshot.diagnostics);
    }
    return (
      systemPrompt: stablePrompt,
      assembledPrompt: assembledPrompt,
      messages: attachDynamicContextSnapshot(
        authorizedMessages,
        snapshot.dynamicMessage,
        anchorUserMessageId: anchorUserMessageId,
      ),
      diagnostics: snapshot.diagnostics,
      policy: effectivePolicy,
    );
  }

  Future<EffectiveContextPolicy?> _resolveLiveEffectivePolicy({
    required RunConfiguration configuration,
    required ConversationThread? thread,
    required String? assistantId,
  }) async {
    if (memories == null && personalization == null) {
      return configuration.effectiveContextPolicy;
    }
    final globalSettings = personalization != null
        ? await personalization!.load()
        : const GlobalPersonalizationSettings();
    final assistant = assistantId != null && assistants != null
        ? await assistants!.getById(assistantId)
        : null;
    final conv = thread?.conversation;
    final projectId = conv?.projectId ?? configuration.projectId;
    final livePolicy = resolveEffectiveContextPolicy(
      global: globalSettings,
      assistantPolicy: assistant?.contextPolicy,
      legacyAssistantMemoryScope:
          assistant?.memoryScope ?? configuration.memoryScope,
      assistantConversationPrivacyEnabled:
          assistant?.conversationPrivacyEnabled ?? false,
      isTemporarySession: conv?.isTemporary ?? false,
      sessionPolicy: conv?.sessionContextPolicy,
      hasProject: projectId != null,
    );
    final frozen = configuration.effectiveContextPolicy;
    return frozen != null ? frozen.intersect(livePolicy) : livePolicy;
  }

  static String _stripBuiltinBehaviorPrefix(
    String prompt,
    ConversationMode mode,
  ) {
    final trimmed = prompt.trim();
    if (trimmed.isEmpty) return '';

    final otherMode = mode == ConversationMode.chat
        ? ConversationMode.agent
        : ConversationMode.chat;
    for (final candidate in [
      BuiltinBehaviorTemplates.defaultPromptFor(mode),
      BuiltinBehaviorTemplates.defaultPromptFor(otherMode),
    ]) {
      if (trimmed == candidate) return '';
      if (trimmed.startsWith('$candidate\n\n')) {
        return trimmed.substring(candidate.length + 2).trim();
      }
    }

    var rest = trimmed;
    const shared = BuiltinBehaviorTemplates.sharedDialoguePrompt;
    if (rest == shared) return '';
    if (rest.startsWith('$shared\n\n')) {
      rest = rest.substring(shared.length + 2).trim();
      for (final modeText in const [
        BuiltinBehaviorTemplates.chatModePrompt,
        BuiltinBehaviorTemplates.agentModePrompt,
      ]) {
        if (rest == modeText) return '';
        if (rest.startsWith('$modeText\n\n')) {
          return rest.substring(modeText.length + 2).trim();
        }
      }
      return rest;
    }
    return trimmed;
  }

  static String _latestUserInputText(
    List<ResolvedMessage> resolved,
    List<ChatMessage>? branch,
  ) {
    for (var i = resolved.length - 1; i >= 0; i--) {
      if (resolved[i].role == ChatRole.user && !resolved[i].isDynamicContext) {
        final text = resolved[i].parts
            .whereType<ResolvedText>()
            .map((p) => p.text.trim())
            .where((t) => t.isNotEmpty)
            .join(' ');
        if (text.isNotEmpty) return text;
      }
    }
    if (branch != null) {
      for (var i = branch.length - 1; i >= 0; i--) {
        if (branch[i].role == ChatRole.user &&
            branch[i].text.trim().isNotEmpty) {
          return branch[i].text.trim();
        }
      }
    }
    return '';
  }

  /// 解析「摘要与标题」分派模型；未配置时返回双 null（沿用主模型），失效时返回不可用说明。
  Future<
    ({
      SummaryModelTarget? target,
      String? unavailableNotice,
      void Function() dispose,
    })
  >
  _resolveSummaryTarget() async {
    void noop() {}
    final activeSettings = settings;
    final profileRepo = profiles;
    if (activeSettings == null || profileRepo == null) {
      return (target: null, unavailableNotice: null, dispose: noop);
    }
    final routing = activeSettings.readModelRouting();
    if (routing.summaryAndTitle == null) {
      return (target: null, unavailableNotice: null, dispose: noop);
    }
    final allProfiles = await profileRepo.listProfiles();
    final catalog =
        modelCatalog ??
        (loadModelCatalog != null
            ? await loadModelCatalog!()
            : ModelCatalog.empty);
    final resolved = resolveModelRole(
      role: ModelRoutingRole.summaryAndTitle,
      routing: routing,
      profiles: allProfiles,
      catalog: catalog,
    );
    if (resolved.isFollowingMain) {
      return (target: null, unavailableNotice: null, dispose: noop);
    }
    if (resolved.isUnavailable || resolved.selection == null) {
      return (
        target: null,
        unavailableNotice:
            '摘要指定模型不可用（${resolved.unavailableReason ?? '配置已失效'}），未执行摘要',
        dispose: noop,
      );
    }
    final routed = resolved.selection!;
    final modelConfig = routed.profile.models
        .where((m) => m.id == routed.model)
        .firstOrNull;
    final limits = resolveContextLimits(
      presetId: routed.profile.presetId,
      modelId: routed.model,
      userContextWindow: modelConfig?.contextWindow,
      userMaxOutputTokens: modelConfig?.maxOutputTokens,
      catalog: catalog,
    );
    final resolver = credentials ?? ProviderCredentialResolver(keys);
    AiProvider? cachedProvider;
    return (
      target: SummaryModelTarget(
        profile: routed.profile,
        modelId: routed.model,
        reasoningEffort: routed.supportsReasoning
            ? routed.effort
            : ReasoningEffort.off,
        contextWindow: limits.contextWindow,
        windowSource: limits.source,
        catalogMaxOutputTokens: limits.catalogMaxOutputTokens,
        maxOutputTokens: modelConfig?.maxOutputTokens,
        temperature: modelConfig?.temperature,
        topP: modelConfig?.topP,
        extraBody: modelConfig?.extraBody,
        createProvider: () async {
          if (cachedProvider != null) return cachedProvider!;
          final creds = await resolver.resolve(routed.profile);
          return cachedProvider = buildAiProviderWithCredentials(
            buildProvider,
            routed.profile,
            creds,
          );
        },
      ),
      unavailableNotice: null,
      dispose: () {
        closeAiProvider(cachedProvider);
        cachedProvider = null;
      },
    );
  }

  Future<Map<String, Attachment>> attachments(String conversationId) async => {
    for (final attachment in await conversations.availableAttachmentsFor(
      conversationId,
    ))
      attachment.id: attachment,
  };

  Future<List<ResolvedMessage>> resolve({
    required List<ChatMessage> messages,
    required Map<String, Attachment> attachments,
    required ChatModelSelection selection,
    required ToolRegistry registry,
  }) => HistoryResolver(
    repository: conversations,
    runs: runs,
    profile: selection.profile,
    registry: registry,
  ).resolve(messages, attachments, currentModelId: selection.model);

  Future<PreparedContext> prepare({
    required ConversationThread thread,
    required ChatModelSelection selection,
    required String? assistantId,
    required ChatRunPreview preview,
  }) async {
    final configuration = preview.configuration;
    final resolver = HistoryResolver(
      repository: conversations,
      runs: runs,
      profile: selection.profile,
      registry: preview.catalog.registry,
    );
    final resolved = await resolver.resolve(
      thread.branch,
      await attachments(thread.conversation.id),
      currentModelId: selection.model,
    );
    final baseMessages = previewRuntimeContext(
      resolved,
      thread.branch,
      configuration,
    );
    final protectedIds = {
      ?baseMessages
          .where((m) => m.role == ChatRole.user && !m.isDynamicContext)
          .lastOrNull
          ?.sourceMessageId,
    };
    final assembled = await _assembleDynamicContext(
      conversationId: thread.conversation.id,
      assistantId: assistantId,
      configuration: configuration,
      messages: baseMessages,
      tools: preview.catalog.definitions,
      thread: thread,
      profile: selection.profile,
      modelId: selection.model,
      protectedIds: protectedIds,
      recordDiagnostics: false,
      executionIntent: RetrievalExecutionIntent.preview,
    );
    ChatRequest buildRequest(String systemPrompt, List<ResolvedMessage> msgs) =>
        ChatRequest(
          cacheScope: 'chat:${thread.conversation.id}',
          modelId: selection.model,
          messages: msgs,
          systemPrompt: systemPrompt,
          tools: preview.catalog.definitions,
          nativeSearch: _requestNativeSearch(
            selection.profile,
            supportsTools: selection.supportsTools,
          ),
          reasoningEffort: selection.supportsReasoning
              ? selection.effort
              : ReasoningEffort.off,
          temperature: configuration.modelSelection.temperature,
          topP: configuration.modelSelection.topP,
          maxOutputTokens: configuration.modelSelection.maxOutputTokens,
          extraBody: configuration.modelSelection.extraBody,
        );
    return PreparedContext(
      assistantId: assistantId,
      conversationId: thread.conversation.id,
      branchHeadId: thread.currentMessageId!,
      profile: selection.profile,
      configuration: configuration,
      protectedIds: protectedIds,
      authorizationFingerprint: assembled.policy?.authorizationFingerprint,
      isTemporarySession: thread.conversation.isTemporary,
      assembledPrompt: assembled.assembledPrompt,
      personalizationDiagnostics: assembled.diagnostics,
      reloadMessages: () async {
        final latest = await conversations.getThread(thread.conversation.id);
        if (latest == null) return const [];
        final resolved = await resolver.resolve(
          latest.branch,
          await attachments(thread.conversation.id),
          currentModelId: selection.model,
        );
        final next = previewRuntimeContext(
          resolved,
          latest.branch,
          configuration,
        );
        return (await _assembleDynamicContext(
          conversationId: thread.conversation.id,
          assistantId: assistantId,
          configuration: configuration,
          messages: next,
          tools: preview.catalog.definitions,
          thread: latest,
          profile: selection.profile,
          modelId: selection.model,
          protectedIds: protectedIds,
          recordDiagnostics: false,
          executionIntent: RetrievalExecutionIntent.preview,
        )).messages;
      },
      reloadRequest: () async {
        final latest = await conversations.getThread(thread.conversation.id);
        if (latest == null || latest.currentMessageId == null) return null;
        final resolved = await resolver.resolve(
          latest.branch,
          await attachments(thread.conversation.id),
          currentModelId: selection.model,
        );
        final next = previewRuntimeContext(
          resolved,
          latest.branch,
          configuration,
        );
        final refreshed = await _assembleDynamicContext(
          conversationId: thread.conversation.id,
          assistantId: assistantId,
          configuration: configuration,
          messages: next,
          tools: preview.catalog.definitions,
          thread: latest,
          profile: selection.profile,
          modelId: selection.model,
          protectedIds: protectedIds,
          recordDiagnostics: false,
          executionIntent: RetrievalExecutionIntent.preview,
        );
        return (
          request: buildRequest(refreshed.systemPrompt, refreshed.messages),
          authorizationFingerprint: refreshed.policy?.authorizationFingerprint,
          branchHeadId: latest.currentMessageId!,
        );
      },
      request: buildRequest(assembled.systemPrompt, assembled.messages),
    );
  }

  Future<ContextBuild> _preparedBuild(
    PreparedContext prepared,
    RunCancellation cancellation,
    AiProvider provider, {
    required bool measureOnly,
    bool allowInvalidBudget = false,
    SummaryModelTarget? summaryTarget,
    String? summaryUnavailableNotice,
  }) => CompactionCoordinator(summaries: summaries, requests: requests).build(
    conversationId: prepared.conversationId,
    runId: null,
    branchHeadId: prepared.branchHeadId,
    profile: prepared.profile,
    provider: provider,
    request: prepared.request,
    cancellation: cancellation,
    protectedIds: prepared.protectedIds,
    canReadHistory: prepared.canReadHistory,
    canReadHistoryNow: () async => prepared.canReadHistory,
    reloadMessages: prepared.reloadMessages,
    contextWindow: prepared.configuration.contextWindow,
    windowSource: prepared.configuration.resolvedWindowSource,
    catalogMaxOutputTokens: prepared.configuration.catalogMaxOutputTokens,
    policy: prepared.configuration.contextPolicy,
    force: !measureOnly,
    measureOnly: measureOnly,
    allowInvalidBudget: allowInvalidBudget,
    isTemporarySession: prepared.isTemporarySession,
    assembledPrompt: prepared.assembledPrompt,
    summaryTarget: summaryTarget,
    summaryUnavailableNotice: summaryUnavailableNotice,
  );

  Future<ContextBuild> measure(
    PreparedContext prepared,
    RunCancellation cancellation,
  ) async {
    final provider = buildProvider(prepared.profile, '');
    try {
      return await _preparedBuild(
        prepared,
        cancellation,
        provider,
        measureOnly: true,
      );
    } finally {
      closeAiProvider(provider);
    }
  }

  /// 显式只读的下一轮预览接口：与真实 `buildForRun` 共享 100% 装配逻辑，但保证
  /// 零模型调用、零记忆写入、零写 DB、零写 `ContextDiagnosticsStore`、零触发压缩，
  /// 并在 `inputBudget <= 0` 时返回非致命 `budgetWarning` 而不抛异常。
  Future<NextTurnContextPreview> previewNextTurn(
    PreparedContext prepared,
    RunCancellation cancellation,
  ) async {
    final provider = buildProvider(prepared.profile, '');
    try {
      final built = await _preparedBuild(
        prepared,
        cancellation,
        provider,
        measureOnly: true,
        allowInvalidBudget: true,
      );
      final measurement = built.measurement;
      String? budgetWarning;
      if (measurement != null) {
        if (measurement.inputBudget <= 0 ||
            measurement.outputReserveTokens <= 0) {
          budgetWarning =
              '当前模型窗口配置异常：窗口 ${measurement.windowTokens}，输出预留 '
              '${measurement.outputReserveTokens}，协议余量 ${measurement.marginTokens}。';
        } else if (measurement.estimatedInputTokens > measurement.inputBudget) {
          budgetWarning =
              '预计输入（${measurement.estimatedInputTokens}）已超过可用输入预算'
              '（${measurement.inputBudget}），发送时将自动触发降级或压缩。';
        }
      }
      final breakdown =
          measurement?.breakdown ??
          ContextBudgetGovernance.analyze(
            request: prepared.request,
            assembledPrompt: prepared.assembledPrompt,
            outputReserveTokens:
                measurement?.outputReserveTokens ??
                prepared.configuration.modelSelection.maxOutputTokens ??
                usableCatalogOutputReserve(
                  windowTokens:
                      prepared.configuration.contextWindow ??
                      ModelCatalog.localDefaultWindow,
                  catalogMaxOutputTokens:
                      prepared.configuration.catalogMaxOutputTokens,
                  marginTokens: prepared.configuration.contextPolicy.margin,
                ) ??
                ModelCatalog.localDefaultOutputReserve,
            marginTokens: prepared.configuration.contextPolicy.margin,
          );
      final moduleOrder = <String>[
        if (prepared.assembledPrompt != null)
          for (final t in prepared.assembledPrompt!.traces)
            if (t.status == PromptModuleStatus.active) t.label,
        if (prepared.request.tools.isNotEmpty)
          'tools (${prepared.request.tools.length})',
        if (prepared.request.messages.any((m) => m.isRuntimeContext))
          'runtime_context',
        if (prepared.request.messages.any((m) => m.isDynamicContext))
          'personalization_snapshot',
        'history (${prepared.request.messages.where((m) => !m.isRuntimeContext && !m.isDynamicContext).length})',
      ];
      return NextTurnContextPreview(
        conversationId: prepared.conversationId,
        assembledPrompt: prepared.assembledPrompt,
        moduleOrder: List.unmodifiable(moduleOrder),
        breakdown: breakdown,
        personalizationDiagnostics: prepared.personalizationDiagnostics,
        measurement: measurement,
        contextBuild: built.withPersonalizationDiagnostics(
          prepared.personalizationDiagnostics,
        ),
        budgetWarning: budgetWarning,
      );
    } finally {
      closeAiProvider(provider);
    }
  }

  Future<ContextBuild> compact(
    PreparedContext prepared,
    RunCancellation cancellation,
  ) async {
    final summary = await _resolveSummaryTarget();
    final resolver = credentials ?? ProviderCredentialResolver(keys);
    final resolved = await resolver.resolve(prepared.profile);
    final provider = buildAiProviderWithCredentials(
      buildProvider,
      prepared.profile,
      resolved,
    );
    try {
      final built = await _preparedBuild(
        prepared,
        cancellation,
        provider,
        measureOnly: false,
        summaryTarget: summary.target,
        summaryUnavailableNotice: summary.unavailableNotice,
      );
      if (!cancellation.isCancelled && prepared.reloadRequest != null) {
        final latestThread = await conversations.getThread(
          prepared.conversationId,
        );
        final latestPolicy = await _resolveLiveEffectivePolicy(
          configuration: prepared.configuration,
          thread: latestThread,
          assistantId: prepared.assistantId,
        );
        if (latestPolicy?.authorizationFingerprint !=
            prepared.authorizationFingerprint) {
          final refreshed = await prepared.reloadRequest!();
          if (refreshed != null) {
            final rebuilt =
                await CompactionCoordinator(
                  summaries: summaries,
                  requests: requests,
                ).build(
                  conversationId: prepared.conversationId,
                  runId: null,
                  branchHeadId: refreshed.branchHeadId,
                  profile: prepared.profile,
                  provider: provider,
                  request: refreshed.request,
                  cancellation: cancellation,
                  protectedIds: prepared.protectedIds,
                  canReadHistory: prepared.canReadHistory,
                  canReadHistoryNow: () async => prepared.canReadHistory,
                  reloadMessages: prepared.reloadMessages,
                  contextWindow: prepared.configuration.contextWindow,
                  windowSource: prepared.configuration.resolvedWindowSource,
                  catalogMaxOutputTokens:
                      prepared.configuration.catalogMaxOutputTokens,
                  policy: prepared.configuration.contextPolicy,
                  force: false,
                  measureOnly: true,
                  isTemporarySession: prepared.isTemporarySession,
                );
            return rebuilt.withPersonalizationDiagnostics(
              rebuilt.personalizationDiagnostics,
              compactionNoticeOverride: built.compactionNotice,
            );
          }
        }
      }
      return built;
    } finally {
      summary.dispose();
      closeAiProvider(provider);
    }
  }

  Future<ContextBuild> buildForRun({
    required AgentRun run,
    required ChatModelSelection selection,
    required ToolRegistry registry,
    required List<ToolDefinition> tools,
    required AiProvider provider,
    required List<ResolvedMessage> messages,
    required Map<String, Attachment> attachments,
    required RunCancellation cancellation,
    bool force = false,
    bool measureOnly = false,
    RunDynamicContextSession? dynamicSession,
    void Function(bool)? onSummarizing,
  }) async {
    final config = run.configuration;
    final thread = await conversations.getThread(run.conversationId);
    final protectedIds = {
      run.inputMessageId,
      ?messages
          .where((m) => m.role == ChatRole.user && !m.isDynamicContext)
          .lastOrNull
          ?.sourceMessageId,
    };
    final runIntent = measureOnly
        ? RetrievalExecutionIntent.measureOnly
        : RetrievalExecutionIntent.actualSend;
    final assembled = await _assembleDynamicContext(
      conversationId: run.conversationId,
      assistantId: run.assistantId,
      configuration: config,
      messages: messages,
      tools: tools,
      thread: thread,
      profile: selection.profile,
      modelId: selection.model,
      protectedIds: protectedIds,
      recordDiagnostics: !measureOnly,
      executionIntent: runIntent,
      dynamicSession: dynamicSession,
    );
    ChatRequest buildRunRequest(
      String systemPrompt,
      List<ResolvedMessage> msgs,
    ) => ChatRequest(
      cacheScope: 'chat:${run.conversationId}',
      modelId: selection.model,
      messages: msgs,
      systemPrompt: systemPrompt,
      tools: tools,
      nativeSearch: _requestNativeSearch(
        selection.profile,
        supportsTools: config.supportsTools,
      ),
      reasoningEffort: config.supportsReasoning
          ? config.modelSelection.reasoningEffort
          : ReasoningEffort.off,
      temperature: config.modelSelection.temperature,
      topP: config.modelSelection.topP,
      maxOutputTokens: config.modelSelection.maxOutputTokens,
      extraBody: config.modelSelection.extraBody,
    );
    final summary = measureOnly
        ? (target: null, unavailableNotice: null, dispose: () {})
        : await _resolveSummaryTarget();
    try {
      final built =
          await CompactionCoordinator(
            summaries: summaries,
            requests: requests,
          ).build(
            conversationId: run.conversationId,
            runId: run.id,
            branchHeadId: thread!.currentMessageId!,
            profile: selection.profile,
            provider: provider,
            isTemporarySession: thread.conversation.isTemporary,
            request: buildRunRequest(
              assembled.systemPrompt,
              assembled.messages,
            ),
            cancellation: cancellation,
            protectedIds: protectedIds,
            canReadHistory: tools.any((tool) => tool.name == 'read_history'),
            canReadHistoryNow: () async =>
                tools.any((tool) => tool.name == 'read_history'),
            reloadMessages: () async {
              final latestThread = await conversations.getThread(
                run.conversationId,
              );
              if (latestThread == null) return const [];
              final resolved = await resolve(
                messages: latestThread.branch,
                attachments: attachments,
                selection: selection,
                registry: registry,
              );
              return (await _assembleDynamicContext(
                conversationId: run.conversationId,
                assistantId: run.assistantId,
                configuration: config,
                messages: resolved,
                tools: tools,
                thread: latestThread,
                profile: selection.profile,
                modelId: selection.model,
                protectedIds: protectedIds,
                recordDiagnostics: !measureOnly,
                executionIntent: runIntent,
                dynamicSession: dynamicSession,
                forceRefreshSnapshot: true,
              )).messages;
            },
            contextWindow: config.contextWindow,
            windowSource: config.resolvedWindowSource,
            catalogMaxOutputTokens: config.catalogMaxOutputTokens,
            policy: config.contextPolicy,
            force: force,
            measureOnly: measureOnly,
            assembledPrompt: assembled.assembledPrompt,
            summaryTarget: summary.target,
            summaryUnavailableNotice: summary.unavailableNotice,
            onSummarizing: onSummarizing,
          );
      // 压缩等待期间若实时个性化/记忆/临时会话授权发生变化，按最新授权重建并复测实际待发送请求。
      if (!measureOnly &&
          !cancellation.isCancelled &&
          (memories != null || personalization != null)) {
        final latestThread = await conversations.getThread(run.conversationId);
        final latestPolicy = await _resolveLiveEffectivePolicy(
          configuration: config,
          thread: latestThread ?? thread,
          assistantId: run.assistantId,
        );
        final authChanged =
            latestPolicy?.authorizationFingerprint !=
                assembled.policy?.authorizationFingerprint ||
            (latestThread?.conversation.isTemporary ?? false) !=
                thread.conversation.isTemporary;
        if (authChanged) {
          final latestResolved = latestThread == null
              ? messages
              : await resolve(
                  messages: latestThread.branch,
                  attachments: attachments,
                  selection: selection,
                  registry: registry,
                );
          final refreshed = await _assembleDynamicContext(
            conversationId: run.conversationId,
            assistantId: run.assistantId,
            configuration: config,
            messages: latestResolved,
            tools: tools,
            thread: latestThread ?? thread,
            profile: selection.profile,
            modelId: selection.model,
            protectedIds: protectedIds,
            recordDiagnostics: true,
            executionIntent: RetrievalExecutionIntent.actualSend,
            dynamicSession: dynamicSession,
            forceRefreshSnapshot: true,
          );
          final rebuilt =
              await CompactionCoordinator(
                summaries: summaries,
                requests: requests,
              ).build(
                conversationId: run.conversationId,
                runId: run.id,
                branchHeadId:
                    latestThread?.currentMessageId ?? thread.currentMessageId!,
                profile: selection.profile,
                provider: provider,
                request: buildRunRequest(
                  refreshed.systemPrompt,
                  refreshed.messages,
                ),
                cancellation: cancellation,
                protectedIds: protectedIds,
                canReadHistory: tools.any(
                  (tool) => tool.name == 'read_history',
                ),
                canReadHistoryNow: () async =>
                    tools.any((tool) => tool.name == 'read_history'),
                contextWindow: config.contextWindow,
                windowSource: config.resolvedWindowSource,
                catalogMaxOutputTokens: config.catalogMaxOutputTokens,
                policy: config.contextPolicy,
                force: false,
                measureOnly: true,
                isTemporarySession:
                    (latestThread ?? thread).conversation.isTemporary,
                assembledPrompt: refreshed.assembledPrompt,
              );
          final measurement = rebuilt.measurement;
          if (measurement != null &&
              (measurement.inputBudget <= 0 ||
                  measurement.outputReserveTokens <= 0 ||
                  measurement.estimatedInputTokens > measurement.inputBudget)) {
            throw const OperationFailure(
              '上下文超出本地预算，无法完整保留当前任务与工具结果。请减少输入或检查模型上下文窗口配置。',
            );
          }
          return rebuilt.withPersonalizationDiagnostics(
            refreshed.diagnostics,
            compactionNoticeOverride: built.compactionNotice,
          );
        }
      }
      return built.withPersonalizationDiagnostics(assembled.diagnostics);
    } finally {
      summary.dispose();
    }
  }

  /// 结果收口后仅刷新展示；不触发摘要、准入或新的 API 请求。
  Future<void> refreshForRun({
    required AgentRun run,
    required ChatModelSelection selection,
    required ToolRegistry registry,
    required List<ToolDefinition> tools,
    required Map<String, Attachment> attachments,
    required RunCancellation cancellation,
    required ChatRunObserver observe,
    RunDynamicContextSession? dynamicSession,
  }) async {
    if (cancellation.isCancelled) return;
    AiProvider? tempProvider;
    try {
      final thread = await conversations.getThread(run.conversationId);
      if (thread == null || cancellation.isCancelled) return;
      final messages = await resolve(
        messages: thread.branch,
        attachments: attachments,
        selection: selection,
        registry: registry,
      );
      if (cancellation.isCancelled) return;
      tempProvider = buildProvider(selection.profile, '');
      final context = await buildForRun(
        run: run,
        selection: selection,
        registry: registry,
        tools: tools,
        provider: tempProvider,
        messages: messages,
        attachments: attachments,
        cancellation: cancellation,
        measureOnly: true,
        dynamicSession: dynamicSession,
      );
      if (!cancellation.isCancelled) {
        observe(ChatContextMeasured(run.id, run.conversationId, context));
      }
    } on StorageFailure {
      rethrow;
    } catch (_) {
      AppLogger.warning('更新上下文占用失败，保留上次显示');
    } finally {
      closeAiProvider(tempProvider);
    }
  }
}
