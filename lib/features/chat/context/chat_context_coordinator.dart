import '../../../core/error/failure.dart';
import '../../../core/utils/logger.dart';
import '../../../data/datasources/local/secure_key_storage.dart';
import '../../../data/datasources/local/settings_storage.dart';
import '../../../data/models/agent_run.dart';
import '../../../data/models/attachment.dart';
import '../../../data/models/chat_message.dart';
import '../../../data/models/chat_request.dart';
import '../../../data/models/model_catalog.dart';
import '../../../data/models/model_routing.dart';
import '../../../data/models/personalization.dart';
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
import '../../tools/tool.dart';
import '../chat_model_selection.dart';
import '../runtime/chat_run_factory.dart';
import '../runtime/chat_run_update.dart';
import 'awareness/context_awareness_models.dart';
import 'awareness/context_orchestrator.dart';
import 'awareness/context_sources.dart';
import 'awareness/ui_perception_port.dart';
import 'compaction_coordinator.dart';
import 'context_builder.dart';
import 'context_configuration.dart';
import 'history_resolver.dart';
import 'tool_history_authorization.dart';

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
  final ProjectRepository? projects;
  final Future<ProjectRepository> Function()? loadProjects;
  final UiPerceptionContextProvider? uiPerception;
  final void Function(String conversationId, ContextAssemblyDiagnostics)?
  onDiagnostics;

  Future<
    ({
      String systemPrompt,
      List<ResolvedMessage> messages,
      ContextAssemblyDiagnostics? diagnostics,
    })
  >
  _assembleDynamicContext({
    required String conversationId,
    required String? assistantId,
    required RunConfiguration configuration,
    required List<ResolvedMessage> messages,
    required List<ToolDefinition> tools,
    required ConversationThread? thread,
    bool recordDiagnostics = true,
  }) async {
    final fallbackPrompt = contextSystemPrompt(configuration);
    final memoriesRepo = memories;
    final personalizationRepo = personalization;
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
            );
      return (
        systemPrompt: fallbackPrompt,
        messages: sanitized,
        diagnostics: null,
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
      isTemporarySession: conv?.isTemporary ?? false,
      sessionPolicy: conv?.sessionContextPolicy,
      hasProject: projectId != null,
    );
    final frozen = configuration.effectiveContextPolicy;
    final effectivePolicy = frozen != null
        ? frozen.intersect(livePolicy)
        : livePolicy;

    // 权限在运行中途收紧时立即重建稳定前缀，剥离不再授权的指令与偏好；未收紧则保持原稳定前缀利于缓存命中。
    final tightened =
        frozen != null && livePolicy.isTightenedComparedTo(frozen);
    final stablePrompt = tightened
        ? buildStablePersonalizationPrefix(
            assistant: assistant,
            globalSettings: globalSettings,
            policy: effectivePolicy,
            fallbackSystemPrompt: configuration.systemPrompt,
          )
        : fallbackPrompt;

    // 权限撤销或收紧时在请求投影前过滤旧的记忆与跨会话工具回执，保持 tool_call/tool_result 配对完整。
    final authorizedMessages = await filterRevokedToolHistory(
      messages,
      policy: effectivePolicy,
      conversationId: conversationId,
      assistantId: assistantId,
      projectId: projectId,
      db: memoriesRepo?.db,
    );

    final budget = ContextBudget(
      contextWindow: configuration.contextWindow,
      maxOutputTokens:
          configuration.modelSelection.maxOutputTokens ??
          configuration.catalogMaxOutputTokens,
    );
    final baseEstimate =
        ContextBudget.estimateText(stablePrompt) +
        ContextBudget.estimateTools(tools) +
        authorizedMessages.fold<int>(
          0,
          (sum, m) => sum + ContextBudget.estimateMessage(m),
        );
    final effectiveInputWindow = budget.input;
    final availableRemaining = effectiveInputWindow - baseEstimate;

    final currentInput = _latestUserInputText(
      authorizedMessages,
      thread?.branch,
    );
    final sources = <ContextSource>[
      if (memoriesRepo != null) UserProfileAndSummarySource(memoriesRepo),
      if (memoriesRepo != null) LongTermMemorySource(memoriesRepo),
      if (memoriesRepo != null) RecentConversationsSource(memoriesRepo.db),
      if (projectRepo != null)
        ProjectContextSource(
          projects: projectRepo,
          conversations: conversations,
        ),
      const HostEnvironmentSource(),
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
      fallbackSystemPrompt: stablePrompt,
    );

    if (recordDiagnostics) {
      onDiagnostics?.call(conversationId, snapshot.diagnostics);
    }
    return (
      systemPrompt: stablePrompt,
      messages: attachDynamicContextSnapshot(
        authorizedMessages,
        snapshot.dynamicMessage,
      ),
      diagnostics: snapshot.diagnostics,
    );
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
    final resolved = resolveModelRole(
      role: ModelRoutingRole.summaryAndTitle,
      routing: routing,
      profiles: allProfiles,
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
    final catalog =
        modelCatalog ??
        (loadModelCatalog != null
            ? await loadModelCatalog!()
            : ModelCatalog.empty);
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
    final assembled = await _assembleDynamicContext(
      conversationId: thread.conversation.id,
      assistantId: assistantId,
      configuration: configuration,
      messages: baseMessages,
      tools: preview.catalog.definitions,
      thread: thread,
      recordDiagnostics: false,
    );
    return PreparedContext(
      assistantId: assistantId,
      conversationId: thread.conversation.id,
      branchHeadId: thread.currentMessageId!,
      profile: selection.profile,
      configuration: configuration,
      protectedIds: {
        ?assembled.messages
            .where((m) => m.role == ChatRole.user && !m.isDynamicContext)
            .lastOrNull
            ?.sourceMessageId,
      },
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
          recordDiagnostics: false,
        )).messages;
      },
      request: ChatRequest(
        cacheScope: 'chat:${thread.conversation.id}',
        modelId: selection.model,
        messages: assembled.messages,
        systemPrompt: assembled.systemPrompt,
        tools: preview.catalog.definitions,
        reasoningEffort: selection.supportsReasoning
            ? selection.effort
            : ReasoningEffort.off,
        temperature: configuration.modelSelection.temperature,
        topP: configuration.modelSelection.topP,
        maxOutputTokens: configuration.modelSelection.maxOutputTokens,
        extraBody: configuration.modelSelection.extraBody,
      ),
    );
  }

  Future<ContextBuild> _preparedBuild(
    PreparedContext prepared,
    RunCancellation cancellation,
    AiProvider provider, {
    required bool measureOnly,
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
      return await _preparedBuild(
        prepared,
        cancellation,
        provider,
        measureOnly: false,
        summaryTarget: summary.target,
        summaryUnavailableNotice: summary.unavailableNotice,
      );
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
    void Function(bool)? onSummarizing,
  }) async {
    final config = run.configuration;
    final thread = await conversations.getThread(run.conversationId);
    final assembled = await _assembleDynamicContext(
      conversationId: run.conversationId,
      assistantId: run.assistantId,
      configuration: config,
      messages: messages,
      tools: tools,
      thread: thread,
      recordDiagnostics: !measureOnly,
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
            request: ChatRequest(
              cacheScope: 'chat:${run.conversationId}',
              modelId: selection.model,
              messages: assembled.messages,
              systemPrompt: assembled.systemPrompt,
              tools: tools,
              reasoningEffort: config.supportsReasoning
                  ? config.modelSelection.reasoningEffort
                  : ReasoningEffort.off,
              temperature: config.modelSelection.temperature,
              topP: config.modelSelection.topP,
              maxOutputTokens: config.modelSelection.maxOutputTokens,
              extraBody: config.modelSelection.extraBody,
            ),
            cancellation: cancellation,
            protectedIds: {
              run.inputMessageId,
              ?assembled.messages
                  .where((m) => m.role == ChatRole.user && !m.isDynamicContext)
                  .lastOrNull
                  ?.sourceMessageId,
            },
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
                recordDiagnostics: false,
              )).messages;
            },
            contextWindow: config.contextWindow,
            windowSource: config.resolvedWindowSource,
            catalogMaxOutputTokens: config.catalogMaxOutputTokens,
            policy: config.contextPolicy,
            force: force,
            measureOnly: measureOnly,
            summaryTarget: summary.target,
            summaryUnavailableNotice: summary.unavailableNotice,
            onSummarizing: onSummarizing,
          );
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
