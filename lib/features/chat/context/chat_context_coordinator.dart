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
import '../../../data/models/reasoning_effort.dart';
import '../../../data/models/provider_profile.dart';
import '../../../data/repositories/agent_context_repository.dart';
import '../../../data/repositories/agent_run_repository.dart';
import '../../../data/repositories/conversation_repository.dart';
import '../../../data/repositories/model_request_repository.dart';
import '../../../data/repositories/provider_credential_resolver.dart';
import '../../../data/repositories/provider_profile_repository.dart';
import '../../../providers/ai_provider.dart';
import '../../../providers/provider_factory.dart';
import '../../tools/tool.dart';
import '../chat_model_selection.dart';
import '../runtime/chat_run_factory.dart';
import '../runtime/chat_run_update.dart';
import 'compaction_coordinator.dart';
import 'context_builder.dart';
import 'context_configuration.dart';
import 'history_resolver.dart';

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
    final messages = previewRuntimeContext(
      resolved,
      thread.branch,
      configuration,
    );
    return PreparedContext(
      assistantId: assistantId,
      conversationId: thread.conversation.id,
      branchHeadId: thread.currentMessageId!,
      profile: selection.profile,
      configuration: configuration,
      protectedIds: {
        ?messages
            .where((m) => m.role == ChatRole.user)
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
        return previewRuntimeContext(resolved, latest.branch, configuration);
      },
      request: ChatRequest(
        cacheScope: 'chat:${thread.conversation.id}',
        modelId: selection.model,
        messages: messages,
        systemPrompt: contextSystemPrompt(configuration),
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
    final summary = measureOnly
        ? (target: null, unavailableNotice: null, dispose: () {})
        : await _resolveSummaryTarget();
    try {
      return await CompactionCoordinator(
        summaries: summaries,
        requests: requests,
      ).build(
        conversationId: run.conversationId,
        runId: run.id,
        branchHeadId: (await conversations.getThread(run.conversationId))!
            .currentMessageId!,
        profile: selection.profile,
        provider: provider,
        request: ChatRequest(
          cacheScope: 'chat:${run.conversationId}',
          modelId: selection.model,
          messages: messages,
          systemPrompt: contextSystemPrompt(config),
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
          ?messages
              .where((m) => m.role == ChatRole.user)
              .lastOrNull
              ?.sourceMessageId,
        },
        canReadHistory: tools.any((tool) => tool.name == 'read_history'),
        canReadHistoryNow: () async =>
            tools.any((tool) => tool.name == 'read_history'),
        reloadMessages: () async {
          final thread = await conversations.getThread(run.conversationId);
          return thread == null
              ? const []
              : resolve(
                  messages: thread.branch,
                  attachments: attachments,
                  selection: selection,
                  registry: registry,
                );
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
