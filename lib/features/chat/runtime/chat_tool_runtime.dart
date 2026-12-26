import 'dart:async';
import 'dart:convert';

import '../../../core/error/failure.dart';
import '../../../data/datasources/local/secure_key_storage.dart';
import '../../../data/datasources/local/settings_storage.dart';
import '../../../data/models/agent_run.dart';
import '../../../data/models/api_protocol.dart';
import '../../../data/models/chat_request.dart';
import '../../../data/models/command_channel.dart';
import '../../../data/models/command_task.dart';
import '../../../data/models/conversation_mode.dart';
import '../../../data/models/mcp_server_profile.dart';
import '../../../data/models/memory_entry.dart';
import '../../../data/models/model_catalog.dart';
import '../../../data/models/model_selection.dart';
import '../../../data/models/permission_mode.dart';
import '../../../data/models/personalization.dart';
import '../../../data/models/provider_gateway.dart';
import '../../../data/models/provider_profile.dart';
import '../../../data/models/skill_installation.dart';
import '../../../data/models/tool_call_record.dart';
import '../../../data/models/tool_discovery_strategy.dart';
import '../../../data/models/tool_permission.dart';
import '../../../data/models/tool_policy.dart';
import '../../../data/models/tool_source.dart';
import '../../../data/models/web_search_settings.dart';
import '../../../data/models/workspace.dart';
import '../../../data/repositories/agent_run_repository.dart';
import '../../../data/repositories/assistant_repository.dart';
import '../../../data/repositories/conversation_repository.dart';
import '../../../data/repositories/cross_conversation_queries.dart';
import '../../../data/repositories/image_generation_repository.dart';
import '../../../data/repositories/mcp_server_repository.dart';
import '../../../data/repositories/media_generation_repository.dart';
import '../../../data/repositories/memory_repository.dart';
import '../../../data/repositories/model_request_repository.dart';
import '../../../data/repositories/personalization_repository.dart';
import '../../../data/repositories/provider_credential_resolver.dart';
import '../../../data/repositories/provider_profile_repository.dart';
import '../../../data/repositories/skill_repository.dart';
import '../../../data/repositories/tool_call_repository.dart';
import '../../../data/repositories/video_generation_repository.dart';
import '../../../data/repositories/web_search_repository.dart';
import '../../../data/repositories/workspace_repository.dart';
import '../../../providers/ai_provider.dart';
import '../../browser/browser_tool.dart';
import '../../commands/android_shell_tool.dart';
import '../../commands/command_channel_driver.dart';
import '../../execution/channel_driver.dart';
import '../../execution/execution_api.g.dart';
import '../../execution/execution_controller.dart';
import '../../execution/platform_tools.dart';
import '../../generative_ui/engine/ui_prompt_spec.dart';
import '../../execution/shizuku_display_tool.dart';
import '../../execution/task_activity.dart';
import '../../execution/visual_tools.dart';
import '../../execution/wait_for_user_tool.dart';
import '../../image_generation/image_generation_tool.dart';
import '../../mcp/manage_mcp_tool.dart';
import '../../mcp/mcp_connections.dart';
import '../../mcp/mcp_management_service.dart';
import '../../mcp/mcp_proxy_tools.dart';
import '../../mcp/mcp_resource_prompt_tools.dart';
import '../../mcp/mcp_runtime.dart';
import '../../memory/memory_embedding_service.dart';
import '../../memory/memory_retrieval_service.dart';
import '../../memory/memory_tools.dart';
import '../../skills/manage_skill_tool.dart';
import '../../skills/read_skill_tool.dart';
import '../../subagent/delegate_task_tool.dart';
import '../../subagent/subagent_live_tracker.dart';
import '../../subagent/subagent_runner.dart';
import '../../tasks/command_task_controller.dart';
import '../../tasks/task_tools.dart';
import '../../tools/ask_question_tool.dart';
import '../../tools/file_tools.dart';
import '../../tools/search_tools.dart';
import '../../tools/tool.dart';
import '../../tools/tool_discovery_layers.dart';
import '../../tools/tool_executor.dart';
import '../../tools/tool_permission_policy.dart';
import '../../tools/tool_presentation.dart';
import '../../tools/tool_search_tool.dart';
import '../../tools/video_read_tools.dart';
import '../../video_generation/video_generation_tool.dart';
import '../../web_search/web_tools.dart';
import '../../workspace/install_tool.dart';
import '../../workspace/process_driver.dart';
import '../../workspace/shell_tool.dart';
import '../../workspace/workspace_files.dart';
import '../../workspace/workspace_search.dart';
import '../chat_model_selection.dart';
import '../chat_operation.dart';
import '../context/context_configuration.dart';
import '../context/cross_conversation_tools.dart';
import '../context/read_history_tool.dart';

const _environmentTools = {'shell', 'install_packages', 'grep', 'find'};
const _taskTools = {'task_list', 'task_output', 'task_stop'};
const _visualImageTools = {'capture_screen', 'perform_gestures'};

bool workspaceToolAvailable(String name, WorkspaceSnapshot? workspace) =>
    name == 'install_packages'
    ? workspace?.linuxAvailable == true
    : workspace?.executable == true;

bool shouldUseMcpProxy(
  McpToolExposureMode mode,
  List<McpServerEntry> activeEntries,
) {
  final totalTools = activeEntries.fold<int>(
    0,
    (sum, entry) => sum + entry.tools.length,
  );
  if (totalTools == 0) return false;
  return switch (mode) {
    McpToolExposureMode.proxy => true,
    McpToolExposureMode.direct => false,
    McpToolExposureMode.auto => totalTools > mcpAutoProxyThreshold,
  };
}

String toolActivity(Tool tool, Map<String, dynamic> arguments) {
  if (tool.source.kind != ToolSourceKind.mcp) {
    final description = readToolDescription(arguments);
    if (description != null) return panelExcerpt(description, limit: 300);
  }
  return tool.name == 'shell' || tool.name == 'android_shell'
      ? '\$ ${panelExcerpt(arguments['command'] as String? ?? '', limit: 300)}'
      : panelExcerpt(tool.describeAction(arguments), limit: 300);
}

/// 提取适合单行步骤展示的工具摘要（控件名、滑动方向、输入文本或应用名）。
String toolStepDetail(Tool tool, Map<String, dynamic> arguments) {
  if (tool.source.kind != ToolSourceKind.mcp) {
    final description = readToolDescription(arguments);
    if (description != null && description.trim().isNotEmpty) {
      return panelSingleLine(description, limit: 48);
    }
  }
  switch (tool.name) {
    case 'capture_screen':
      return '整屏';
    case 'scroll':
      return switch (arguments['direction']) {
        'forward' => '向下滚动',
        'backward' => '向上滚动',
        _ => '滚动',
      };
    case 'input_text':
      final text = (arguments['text'] as String?)?.trim() ?? '';
      return text.isEmpty ? '输入内容' : '「${panelSingleLine(text, limit: 40)}」';
    case 'open_app':
      return (arguments['packageName'] as String?) ?? '';
    case 'perform_gestures':
      final actions = arguments['actions'];
      if (actions is List && actions.isNotEmpty) {
        if (actions.length == 1 && actions.first is Map) {
          final type = (actions.first as Map)['type'];
          return switch (type) {
            'tap' => '点击坐标',
            'double_tap' => '双击坐标',
            'long_press' => '长按坐标',
            'swipe' => '滑动手势',
            'wait' => '等待界面',
            _ => '1 步手势',
          };
        }
        return '${actions.length} 步手势';
      }
      return '屏幕手势';
    case 'click_node':
      final described = tool.describeAction(arguments);
      final dot = described.indexOf(' · ');
      if (dot >= 0) {
        var rest = described.substring(dot + 3);
        final bracket = rest.lastIndexOf(' [');
        if (bracket > 0) rest = rest.substring(0, bracket);
        return '「${panelSingleLine(rest, limit: 40)}」';
      }
      return panelSingleLine(described, limit: 48);
    case 'browser':
      final action = arguments['action'] as String?;
      if (action == 'navigate') {
        final compact = compactBrowserUrlForDisplay(
          arguments['url'] as String?,
        );
        if (compact.isNotEmpty) return panelSingleLine(compact, limit: 48);
      }
      return panelSingleLine(tool.describeAction(arguments), limit: 48);
    default:
      return panelSingleLine(toolActivity(tool, arguments), limit: 48);
  }
}

/// 目录只描述可见定义，不建立 MCP 会话或启动执行宿主。
class ChatToolCatalog {
  const ChatToolCatalog({
    required this.registry,
    required this.snapshots,
    required this.enabledTools,
    required this.policies,
    required this.mcpServers,
    this.webSearch,
    this.permissionRules = const [],
    this.effectiveStrategy = ToolDiscoveryStrategy.direct,
    this.deferredTools = const {},
    this.activatedDeferredTools = const {},
    this.capabilityIndexPrompt,
  });

  final ToolRegistry registry;
  final List<ToolSnapshot> snapshots;
  final Set<String> enabledTools;
  final Map<String, ToolPolicy> policies;
  final List<McpServerProfile> mcpServers;
  final WebSearchSettings? webSearch;
  final List<ToolPermissionRule> permissionRules;
  final ToolDiscoveryStrategy effectiveStrategy;
  final Set<String> deferredTools;
  final Set<String> activatedDeferredTools;
  final String? capabilityIndexPrompt;

  /// 当前轮应直接写入 `ChatRequest.tools` 的工具名称集合。
  Set<String> get exposedTools {
    if (deferredTools.isEmpty) return enabledTools;
    final stillDeferred = deferredTools.difference(activatedDeferredTools);
    return stillDeferred.isEmpty
        ? enabledTools
        : enabledTools.difference(stillDeferred);
  }

  List<ToolDefinition> get definitions {
    final exposed = exposedTools;
    final defs = [
      ...registry.definitionsFor(exposed, policies, includeDenied: true),
      for (final snapshot in snapshots)
        if (snapshot.source.kind == ToolSourceKind.mcp &&
            exposed.contains(snapshot.name))
          SnapshotToolDefinition(snapshot),
    ];
    if (activatedDeferredTools.isEmpty || deferredTools.isEmpty) {
      defs.sort((a, b) => a.name.compareTo(b.name));
      return defs;
    }
    final activationOrder = <String, int>{};
    var order = 0;
    for (final name in activatedDeferredTools) {
      if (deferredTools.contains(name)) {
        activationOrder[name] = order++;
      }
    }
    if (activationOrder.isEmpty) {
      defs.sort((a, b) => a.name.compareTo(b.name));
      return defs;
    }
    final baseline = <ToolDefinition>[];
    final activated = <ToolDefinition>[];
    for (final def in defs) {
      if (activationOrder.containsKey(def.name)) {
        activated.add(def);
      } else {
        baseline.add(def);
      }
    }
    baseline.sort((a, b) => a.name.compareTo(b.name));
    activated.sort(
      (a, b) => activationOrder[a.name]!.compareTo(activationOrder[b.name]!),
    );
    return [...baseline, ...activated];
  }
}

/// 配置与运行复用同一目录规则；执行资源仍按每次驱动独立创建。
class ChatToolRuntimeFactory {
  const ChatToolRuntimeFactory({
    required this.builtIns,
    required this.conversations,
    required this.runs,
    required this.calls,
    required this.assistants,
    required this.memories,
    required this.loadWorkspaces,
    required this.loadSkills,
    required this.loadMcpServers,
    required this.settings,
    required this.platform,
    required this.commands,
    required this.processes,
    required this.connections,
    required this.commandSnapshots,
    this.web,
    this.imageGeneration,
    this.videoGeneration,
    this.tasks,
    this.requests,
    this.profiles,
    this.keys,
    this.credentials,
    this.buildProvider,
    this.loadModelCatalog,
    this.subagentLiveTracker,
    this.personalization,
    this.retrievalService,
    this.embeddingService,
  });

  final ToolRegistry builtIns;
  final WebSearchRepository? web;
  final ImageGenerationRepository? imageGeneration;
  final VideoGenerationRepository? videoGeneration;
  final ConversationRepository conversations;
  final AgentRunRepository runs;
  final ToolCallRepository calls;
  final AssistantRepository assistants;
  final MemoryRepository memories;
  final PersonalizationRepository? personalization;
  final MemoryRetrievalService? retrievalService;
  final MemoryEmbeddingService? embeddingService;
  final Future<WorkspaceRepository> Function() loadWorkspaces;
  final Future<SkillRepository> Function() loadSkills;
  final Future<McpServerRepository> Function() loadMcpServers;
  final SettingsStorage settings;
  final ChannelDriver Function() platform;
  final CommandChannelDriver Function() commands;
  final ProcessDriver Function() processes;
  final CommandTaskController Function()? tasks;
  final McpConnections Function() connections;
  final Future<List<CommandChannelSnapshot>> Function() commandSnapshots;
  final ModelRequestRepository? requests;
  final ProviderProfileRepository? profiles;
  final SecureKeyStorage? keys;
  final ProviderCredentialResolver? credentials;
  final AiProvider Function(ProviderProfile, String)? buildProvider;
  final Future<ModelCatalog> Function()? loadModelCatalog;
  final SubAgentLiveTracker Function()? subagentLiveTracker;

  Future<McpManagementService> _loadMcpService() async => McpManagementService(
    repository: await loadMcpServers(),
    assistants: assistants,
    connections: connections(),
    loadWorkspaces: loadWorkspaces,
  );

  bool get _includeExtensionManagement =>
      builtIns.byName('system_info') != null;

  Future<List<Tool>> _agentTools({
    required String? assistantId,
    required MemoryScope scope,
    required String inputMessageId,
    String? conversationId,
    String? projectId,
    EffectiveContextPolicy? effectivePolicy,
    bool generativeUiEnabled = true,
    RequestMcpSecrets? requestMcpSecrets,
    void Function()? onExtensionsMutated,
    void Function(MemoryMutationEvent event)? onMemoryMutated,
  }) async {
    final memoryAuth = MemoryToolAuth(
      assistants: assistants,
      personalization: personalization,
      conversations: conversations,
      conversationId: conversationId,
      assistantId: assistantId,
      projectId: projectId,
      scope: scope,
      effectivePolicy: effectivePolicy,
    );
    final canReadMemory = effectivePolicy != null
        ? (!effectivePolicy.isTemporarySession &&
              effectivePolicy.personalizationEnabled &&
              effectivePolicy.canReadMemory)
        : scope != MemoryScope.disabled;
    final canWriteMemory = effectivePolicy != null
        ? (!effectivePolicy.isTemporarySession &&
              effectivePolicy.personalizationEnabled &&
              effectivePolicy.canWriteMemoryByTool)
        : scope != MemoryScope.disabled;
    final canCrossSearch =
        effectivePolicy != null &&
        !effectivePolicy.isTemporarySession &&
        effectivePolicy.personalizationEnabled &&
        effectivePolicy.crossConversationSearchEnabled &&
        await hasOtherRecallableConversation(
          memories.db,
          excludeConversationId: conversationId,
          currentAssistantId: assistantId,
          currentProjectId: projectId,
          accessScope: effectivePolicy.memoryReadScope,
          allowCrossAssistant:
              effectivePolicy.memoryReadScope !=
              MemoryAccessScope.assistantOnly,
          currentConversationPrivacyEnabled:
              effectivePolicy.conversationPrivacyEnabled,
          lookbackDays: effectivePolicy.lookbackDays,
        );
    return [
      ReadHistoryTool(conversations, calls, auth: memoryAuth, db: memories.db),
      if (generativeUiEnabled) const ReadUiSpecTool(),
      if (canCrossSearch) ...[
        SearchHistoryTool(db: memories.db, auth: memoryAuth),
        ReadConversationTool(
          db: memories.db,
          conversations: conversations,
          auth: memoryAuth,
        ),
      ],
      if (_includeExtensionManagement) ...[
        ManageSkillTool(
          loadRepository: loadSkills,
          assistants: assistants,
          assistantId: assistantId,
          onMutated: onExtensionsMutated,
        ),
        ManageMcpTool(
          loadService: _loadMcpService,
          assistantId: assistantId,
          requestSecrets: requestMcpSecrets,
          onMutated: onExtensionsMutated,
        ),
      ],
      if (canReadMemory)
        MemoryTool(
          repository: memories,
          assistants: assistants,
          personalization: personalization,
          conversations: conversations,
          conversationId: conversationId,
          assistantId: assistantId,
          projectId: projectId,
          scope: scope,
          effectivePolicy: effectivePolicy,
          sourceMessageId: inputMessageId,
          write: false,
          retrievalService: retrievalService,
          embeddingService: embeddingService,
        ),
      if (canWriteMemory) ...[
        MemoryTool(
          repository: memories,
          assistants: assistants,
          personalization: personalization,
          conversations: conversations,
          conversationId: conversationId,
          assistantId: assistantId,
          projectId: projectId,
          scope: scope,
          effectivePolicy: effectivePolicy,
          sourceMessageId: inputMessageId,
          write: true,
          onMutated: onMemoryMutated,
          retrievalService: retrievalService,
          embeddingService: embeddingService,
        ),
        UpdateMemoryTool(
          repository: memories,
          auth: memoryAuth,
          sourceMessageId: inputMessageId,
          onMutated: onMemoryMutated,
          embeddingService: embeddingService,
        ),
        DeleteMemoryTool(
          repository: memories,
          auth: memoryAuth,
          onMutated: onMemoryMutated,
          embeddingService: embeddingService,
        ),
      ],
    ];
  }

  ReadSkillTool? _skillTool(
    List<SkillSnapshot> snapshots,
    String? assistantId,
    WorkspaceSnapshot? workspace,
  ) {
    if (snapshots.isEmpty) return null;
    return ReadSkillTool(
      loadRepository: loadSkills,
      assistants: assistants,
      assistantId: assistantId,
      linuxAvailable: workspace?.executable == true,
    );
  }

  List<Tool> _channelTools(
    List<CommandChannelSnapshot> channels, {
    WorkspaceSnapshot? workspace,
  }) {
    final hostCwd = workspace?.workingDirectory;
    final defaultAndroidCwd = hostCwd != null && hostCwd.startsWith('/storage/')
        ? hostCwd
        : null;
    return [
      for (final channel in channels)
        if (channel.channel == ExecutionChannel.app) ...[
          AndroidShellTool(
            channel,
            commands,
            () => true,
            defaultCwd: defaultAndroidCwd,
          ),
        ] else if (channel.channel == ExecutionChannel.shizuku) ...[
          AndroidShellTool(
            channel,
            commands,
            () => settings.readCommandChannels().enabled(channel.channel),
            defaultCwd: defaultAndroidCwd,
          ),
          ShizukuDisplayTool(channel, platform),
        ] else if (channel.channel == ExecutionChannel.root &&
            channel.uid == CommandChannelSnapshot.rootDevice.uid &&
            channel.revision == CommandChannelSnapshot.rootDevice.revision) ...[
          AndroidShellTool(
            channel,
            commands,
            () => settings.readCommandChannels().enabled(channel.channel),
            defaultCwd: defaultAndroidCwd,
          ),
          ShizukuDisplayTool(
            channel,
            platform,
            authorizeRoot: () => commands().authorizeRoot(),
          ),
        ],
    ];
  }

  Future<Tool?> _generationTool<R extends MediaGenerationRepository>(
    R? repository,
    Tool Function(R, MediaGenerationBinding) create,
  ) async {
    if (repository == null) return null;
    try {
      final binding = await repository.binding();
      return binding == null ? null : create(repository, binding);
    } on Failure {
      return null;
    }
  }

  Future<List<Tool>> _generationTools(Set<String> names) async => [
    if (names.contains(ImageGenerationTool.toolName))
      ?await _imageGenerationTool(),
    if (names.contains(VideoGenerationTool.toolName))
      ?await _generationTool(videoGeneration, VideoGenerationTool.new),
  ];

  Future<Tool?> _imageGenerationTool() async {
    final repo = imageGeneration;
    if (repo == null) return null;
    try {
      final catalog = await repo.catalogBinding();
      if (catalog == null) return null;
      return ImageGenerationTool(
        repo,
        catalog.defaultChoice.binding,
        catalog: catalog,
      );
    } on Failure {
      return null;
    }
  }

  List<ToolSnapshot> _dedupDirectMcpSnapshots(
    List<McpServerEntry> activeEntries,
  ) {
    final used = <String>{};
    final result = <ToolSnapshot>[];
    for (final entry in activeEntries) {
      for (final raw in entry.tools) {
        var snap = raw;
        if (!used.add(snap.name)) {
          final fallback = mcpToolName(
            entry.profile.id,
            snap.source.originalName,
          );
          used.add(fallback);
          snap = ToolSnapshot(
            name: fallback,
            description: snap.description,
            inputSchema: snap.inputSchema,
            source: snap.source,
          );
        }
        result.add(snap);
      }
    }
    return result;
  }

  Future<ChatToolCatalog> catalog({
    required String? assistantId,
    required String inputMessageId,
    required MemoryScope memoryScope,
    required PermissionMode mode,
    ConversationMode conversationMode = ConversationMode.agent,
    required bool supportsTools,
    required bool supportsImages,
    bool supportsAudio = false,
    bool supportsVideo = false,
    required Set<String> mcpServerIds,
    required List<SkillSnapshot> skillSnapshots,
    required WorkspaceSnapshot? workspace,
    required List<CommandChannelSnapshot> channels,
    String? conversationId,
    String? projectId,
    EffectiveContextPolicy? effectivePolicy,
    bool generativeUiEnabled = true,
    int? contextWindow,
    ToolDiscoveryStrategy? discoveryStrategyOverride,
    ToolPromotionContext promotion = const ToolPromotionContext(),
    Set<String> activatedDeferredTools = const {},
    bool allowTaskRecovery = true,
    ProviderProfile? providerProfile,
    String? modelId,
  }) async {
    final webSettings = supportsTools ? web?.read() : null;
    final nativeSearch = providerProfile == null
        ? null
        : resolveNativeSearch(
            protocol: providerProfile.protocol,
            presetId: providerProfile.presetId,
            baseUrl: providerProfile.baseUrl,
            config: providerProfile.gatewayConfig.nativeSearch,
          );
    final resolvedCredentials =
        credentials ??
        (keys != null ? ProviderCredentialResolver(keys!) : null);
    final generationTools = supportsTools
        ? await _generationTools(const {
            ImageGenerationTool.toolName,
            VideoGenerationTool.toolName,
          })
        : const <Tool>[];
    final skill = supportsTools
        ? _skillTool(skillSnapshots, assistantId, workspace)
        : null;
    final entries = supportsTools && mcpServerIds.isNotEmpty
        ? await (await loadMcpServers()).list()
        : const <McpServerEntry>[];
    bool hasDiscoveredCapabilities(McpServerEntry entry) =>
        entry.tools.isNotEmpty ||
        entry.resources.isNotEmpty ||
        entry.resourceTemplates.isNotEmpty ||
        entry.prompts.isNotEmpty ||
        entry.capabilities.resources ||
        entry.capabilities.prompts;

    final activeMcpEntries = [
      for (final entry in entries)
        if (mcpServerIds.contains(entry.profile.id) &&
            entry.profile.enabled &&
            !entry.profile.deleting &&
            hasDiscoveredCapabilities(entry))
          entry,
    ];
    final hasAnyMcpResources = activeMcpEntries.any(
      (entry) =>
          entry.capabilities.resources ||
          entry.resources.isNotEmpty ||
          entry.resourceTemplates.isNotEmpty,
    );
    final hasAnyMcpPrompts = activeMcpEntries.any(
      (entry) => entry.capabilities.prompts || entry.prompts.isNotEmpty,
    );
    final allDirectMcpSnapshots = _dedupDirectMcpSnapshots(activeMcpEntries);
    final activeMcpToolCount = activeMcpEntries.fold<int>(
      0,
      (sum, entry) => sum + entry.tools.length,
    );

    final baseCatalogTools = <Tool>[
      if (supportsTools)
        ...await _agentTools(
          assistantId: assistantId,
          scope: memoryScope,
          inputMessageId: inputMessageId,
          conversationId: conversationId,
          projectId: projectId,
          effectivePolicy: effectivePolicy,
          generativeUiEnabled: generativeUiEnabled,
        ),
      if (supportsTools) ..._channelTools(channels, workspace: workspace),
      ...generationTools,
      if (webSettings != null)
        ...buildWebTools(
          web!,
          webSettings,
          nativeSearch: nativeSearch,
          providerProfile: providerProfile,
          modelId: modelId,
          credentials: resolvedCredentials,
        )
      else if (supportsTools && nativeSearch?.usesClientPassthroughTool == true)
        const MoonshotBuiltinWebSearchTool(),
      if (supportsTools &&
          supportsVideo &&
          providerProfile?.protocol == ApiProtocol.openaiResponses) ...const [
        VideoMetadataTool(),
        VideoReadTool(),
      ],
      for (final tool in builtIns.tools)
        if (tool is ShellTool)
          ShellTool(workspace: workspace)
        else if (tool is WorkspaceSearchTool)
          WorkspaceSearchTool(findFiles: tool.findFiles, workspace: workspace)
        else if (tool is ReadFileTool)
          ReadFileTool(
            supportsAudio: supportsAudio,
            supportsVideo: supportsVideo,
            protocol: providerProfile?.protocol,
          )
        else
          tool,
      ?skill,
      if (hasAnyMcpResources) McpResourceTool(null),
      if (hasAnyMcpPrompts) McpPromptTool(null),
    ];
    var hasActiveConversationTasks = false;
    final taskController = tasks?.call();
    if (taskController != null && conversationId != null) {
      final List<CommandTask> knownTasks;
      if (allowTaskRecovery) {
        await taskController.initialize();
        knownTasks = taskController.tasks;
      } else {
        knownTasks = await taskController.peekTasksReadOnly();
      }
      hasActiveConversationTasks = knownTasks.any(
        (task) =>
            task.conversationId == conversationId &&
            (task.status.active ||
                task.completionDelivery == TaskCompletionDelivery.pending),
      );
    }
    bool shouldExcludeTool(String name) =>
        (_environmentTools.contains(name) &&
            !workspaceToolAvailable(name, workspace)) ||
        (_taskTools.contains(name) &&
            workspace?.executable != true &&
            !hasActiveConversationTasks) ||
        (!supportsImages &&
            (_visualImageTools.contains(name) ||
                virtualDisplayTools.contains(name)));

    final preEnabled = supportsTools
        ? {
            for (final tool in baseCatalogTools) tool.name,
            for (final snapshot in allDirectMcpSnapshots) snapshot.name,
          }
        : <String>{};
    preEnabled.removeWhere(shouldExcludeTool);
    final delegateTool =
        _includeExtensionManagement &&
            supportsTools &&
            requests != null &&
            profiles != null &&
            keys != null &&
            buildProvider != null
        ? DelegateTaskTool(runner: null, parentEnabledTools: preEnabled)
        : null;

    final candidateBuiltIns = <Tool>[
      for (final tool in [...baseCatalogTools, ?delegateTool])
        if (supportsTools && !shouldExcludeTool(tool.name)) tool,
    ];
    final totalFullSchemaBytes = supportsTools
        ? ToolDiscoveryLayers.estimateDefinitionsSchemaBytes([
            for (final tool in candidateBuiltIns) tool.snapshot,
            ...allDirectMcpSnapshots,
          ])
        : 0;
    final configuredStrategy =
        discoveryStrategyOverride ?? settings.readToolDiscoveryStrategy();
    final effectiveStrategy = supportsTools
        ? ToolDiscoveryLayers.resolveEffectiveStrategy(
            configured: configuredStrategy,
            contextWindowTokens: contextWindow,
            totalToolCount: candidateBuiltIns.length + activeMcpToolCount,
            totalSchemaBytes: totalFullSchemaBytes,
            activeMcpToolCount: activeMcpToolCount,
          )
        : ToolDiscoveryStrategy.direct;
    final useHybrid =
        supportsTools && effectiveStrategy == ToolDiscoveryStrategy.hybrid;
    final useMcpProxy =
        supportsTools &&
        activeMcpToolCount > 0 &&
        switch (configuredStrategy) {
          ToolDiscoveryStrategy.direct => false,
          ToolDiscoveryStrategy.mcpProxyOnly ||
          ToolDiscoveryStrategy.hybrid => true,
          ToolDiscoveryStrategy.auto =>
            activeMcpToolCount > mcpAutoProxyThreshold,
        };
    final effectivePromotion = ToolPromotionContext(
      hasActiveOrPendingTasks:
          promotion.hasActiveOrPendingTasks || hasActiveConversationTasks,
      hasActiveBrowserSession: promotion.hasActiveBrowserSession,
      hasActiveVirtualDisplay: promotion.hasActiveVirtualDisplay,
      memoryManagementCue: promotion.memoryManagementCue,
    );
    final partition = ToolDiscoveryLayers.partitionBuiltIns(
      authorizedBuiltInNames: {for (final tool in candidateBuiltIns) tool.name},
      conversationMode: conversationMode,
      effectiveStrategy: effectiveStrategy,
      promotion: effectivePromotion,
      activatedDeferredTools: activatedDeferredTools,
    );
    final inheritedActivated = Set<String>.unmodifiable([
      for (final name in activatedDeferredTools)
        if (partition.allDeferredEligibleNames.contains(name)) name,
    ]);
    final needsUnifiedSearch =
        useHybrid &&
        (partition.allDeferredEligibleNames.isNotEmpty || useMcpProxy);

    final proxyPreviewRuntime = useMcpProxy
        ? McpRunRuntime(
            run: AgentRun(
              id: 'preview',
              conversationId: 'preview',
              assistantId: assistantId,
              inputMessageId: inputMessageId,
              configuration: RunConfiguration(
                connection: const RunConnection(
                  profileId: 'preview',
                  protocol: 'openai',
                  baseUrl: '',
                  requiresKey: false,
                ),
                modelSelection: const ModelSelection(
                  profileId: 'preview',
                  modelId: 'preview',
                ),
                systemPrompt: '',
              ),
              createdAt: DateTime.now(),
            ),
            repository: await loadMcpServers(),
            assistants: assistants,
            connections: connections(),
            initialEntries: activeMcpEntries,
          )
        : null;
    final directMcpSnapshots = useMcpProxy
        ? const <ToolSnapshot>[]
        : allDirectMcpSnapshots;
    final discoveryTools = <Tool>[
      if (needsUnifiedSearch)
        ToolSearchTool(
          loadAuthorizedBuiltIns: () => [
            for (final tool in candidateBuiltIns)
              if (partition.allDeferredEligibleNames.contains(tool.name)) tool,
          ],
          loadExposedBuiltInNames: () => partition.exposedNames,
          loadMcpRuntime: () => proxyPreviewRuntime,
          isMcpProxied: () => useMcpProxy,
        ),
      if (proxyPreviewRuntime != null && !needsUnifiedSearch)
        McpSearchTool(proxyPreviewRuntime),
      if (proxyPreviewRuntime != null) McpCallTool(proxyPreviewRuntime),
    ];

    final registry = ToolRegistry([
      ...baseCatalogTools,
      ?delegateTool,
      ...discoveryTools,
    ]);
    final enabled = supportsTools
        ? {for (final tool in registry.tools) tool.name}
        : <String>{};
    enabled.removeWhere(shouldExcludeTool);
    final snapshots = <ToolSnapshot>[
      for (final tool in registry.tools)
        if (enabled.contains(tool.name)) tool.snapshot,
      ...directMcpSnapshots,
    ];
    final fixedEnabled = {for (final snapshot in snapshots) snapshot.name};
    final capabilityIndexPrompt = supportsTools
        ? ToolDiscoveryLayers.buildCompactCapabilityIndex(
            deferredBuiltInNames: partition.deferredNames,
            activeMcpEntries: activeMcpEntries,
            usesUnifiedToolSearch: needsUnifiedSearch,
            usesMcpProxy: useMcpProxy,
          )
        : null;
    return ChatToolCatalog(
      permissionRules: settings.readToolPermissionRules(),
      webSearch: webSettings,
      registry: registry,
      snapshots: snapshots,
      enabledTools: fixedEnabled,
      policies: supportsTools
          ? {
              ...policiesForMode(mode, registry.tools),
              for (final snapshot in directMcpSnapshots)
                snapshot.name: mode == PermissionMode.basic
                    ? ToolPolicy.ask
                    : ToolPolicy.allow,
            }
          : const {},
      mcpServers: [for (final entry in activeMcpEntries) entry.profile],
      effectiveStrategy: effectiveStrategy,
      deferredTools: partition.allDeferredEligibleNames,
      activatedDeferredTools: inheritedActivated,
      capabilityIndexPrompt: capabilityIndexPrompt,
    );
  }

  Future<ChatToolRuntime> create({
    required AgentRun run,
    required ExecutionController execution,
    required RunCancellation cancellation,
    required Future<ToolDecision> Function(ToolConfirmationRequest) confirm,
    required Future<void> Function(ToolContext, String, RunCancellation)
    waitForUser,
    AskUserQuestion? askQuestion,
    ChatModelSelection? selection,
    RequestMcpSecrets? requestMcpSecrets,
    void Function(String runId, String toolCallId)? onConfirmationRelaxed,
    FutureOr<PermissionMode> Function()? currentPermissionMode,
    void Function(Tool tool, Map<String, dynamic> arguments, String toolCallId)?
    onToolExecuting,
    void Function(MemoryMutationEvent event)? onMemoryMutated,
    bool manageRunLifecycle = true,
  }) async {
    final config = run.configuration;
    final generationRevisions = {
      for (final snapshot in config.toolSnapshots)
        if (const {
          ImageGenerationTool.toolName,
          VideoGenerationTool.toolName,
        }.contains(snapshot.name))
          snapshot.name: snapshot.source.definitionRevision,
    };
    final generationTools = await _generationTools(
      generationRevisions.keys.toSet(),
    );

    final usesUnifiedSearchInitially = config.enabledTools.contains(
      ToolSearchTool.toolName,
    );
    final useProxyInitially =
        config.enabledTools.contains(McpSearchTool.toolName) ||
        config.enabledTools.contains(McpCallTool.toolName);
    McpRunRuntime? mcp;
    if (config.mcpServers.isNotEmpty) {
      final mcpRepo = await loadMcpServers();
      final serverIds = {for (final s in config.mcpServers) s.id};
      final byServerSnapshot = <String, List<ToolSnapshot>>{};
      for (final snapshot in config.toolSnapshots) {
        if (snapshot.source.kind == ToolSourceKind.mcp) {
          (byServerSnapshot[snapshot.source.id] ??= []).add(snapshot);
        }
      }
      final stored = {
        for (final entry in await mcpRepo.list()) entry.profile.id: entry,
      };
      final initialEntries = <McpServerEntry>[
        for (final server in config.mcpServers)
          if (serverIds.contains(server.id))
            if (stored[server.id] case final existing?
                when existing.profile.enabled && !existing.profile.deleting)
              McpServerEntry(
                profile: server,
                tools: useProxyInitially
                    ? existing.tools
                    : (byServerSnapshot[server.id] ?? existing.tools),
                protocolVersion: existing.protocolVersion,
                capabilities: existing.capabilities,
                resources: existing.resources,
                resourceTemplates: existing.resourceTemplates,
                prompts: existing.prompts,
              )
            else
              McpServerEntry(
                profile: server,
                tools: byServerSnapshot[server.id] ?? const [],
              ),
      ];
      mcp = McpRunRuntime(
        run: run,
        repository: mcpRepo,
        assistants: assistants,
        connections: connections(),
        initialEntries: initialEntries,
      );
    }

    final binding = config.workspace;
    final workspaces = binding == null ? null : await loadWorkspaces();
    final files = workspaces == null ? null : WorkspaceFiles(workspaces);
    final skill = _skillTool(config.skills, run.assistantId, binding);
    final commandDriver = config.commandChannels.isEmpty ? null : commands();
    if (commandDriver != null) {
      await commandDriver.setEnabled(settings.readCommandChannels().channels);
    }
    final processDriver = binding?.linuxAvailable != true ? null : processes();
    final sshManager = workspaces?.sshManager;

    late final ChatToolRuntime runtime;
    void markDirty() => runtime.markExtensionsDirty();

    Future<ToolPolicy> resolveMemoryPolicy(
      Future<ToolPolicy> Function() load,
    ) async {
      final live = await load();
      if (live == ToolPolicy.deny) return ToolPolicy.deny;
      final mode = currentPermissionMode == null
          ? runtime.executor.permissionMode
          : await currentPermissionMode();
      // 放行模式下自动放行「写入前确认」，仅保留「禁止模型写入」与显式工具规则边界。
      if (live == ToolPolicy.ask && mode == PermissionMode.fullAccess) {
        return ToolPolicy.allow;
      }
      return live;
    }

    Future<ToolPolicy> resolveCurrentPolicy(
      Tool tool,
      Map<String, dynamic> arguments,
    ) async {
      if (tool is WebSearchTool &&
              tool is! ProviderDirectWebSearchTool &&
              !tool.repository.allowed(tool.settings, fetch: false) ||
          tool is WebFetchTool &&
              !tool.repository.allowed(tool.settings, fetch: true)) {
        return ToolPolicy.deny;
      }
      if ((tool is ShizukuDisplayTool || tool is AndroidShellTool) &&
          !settings.readCommandChannels().enabled(tool.channel)) {
        return ToolPolicy.deny;
      }
      if (tool is MemoryTool) {
        return resolveMemoryPolicy(tool.currentPolicy);
      }
      if (tool is UpdateMemoryTool) {
        return resolveMemoryPolicy(tool.currentPolicy);
      }
      if (tool is DeleteMemoryTool) {
        return resolveMemoryPolicy(tool.currentPolicy);
      }
      if (tool is SearchHistoryTool &&
          await tool.currentPolicy() == ToolPolicy.deny) {
        return ToolPolicy.deny;
      }
      if (tool is ReadConversationTool &&
          await tool.currentPolicy() == ToolPolicy.deny) {
        return ToolPolicy.deny;
      }
      if (tool is McpCallTool) {
        final activeMcp = runtime.mcp;
        if (activeMcp == null) return ToolPolicy.deny;
        final resolved = tool.resolveTarget(arguments);
        if (resolved == null) return ToolPolicy.allow;
        final (_, snapshot) = resolved;
        await activeMcp.checkAvailable(snapshot);
        return activeMcp.currentPolicy(snapshot);
      }
      if (tool.source.kind != ToolSourceKind.mcp) {
        return ToolPolicy.allow;
      }
      final activeMcp = runtime.mcp;
      if (activeMcp == null) return ToolPolicy.deny;
      await activeMcp.checkAvailable(tool.snapshot);
      return activeMcp.currentPolicy(tool.snapshot);
    }

    final subagentRunner =
        _includeExtensionManagement &&
            config.supportsTools &&
            !run.isChildRun &&
            requests != null &&
            profiles != null &&
            keys != null &&
            buildProvider != null &&
            selection != null
        ? SubAgentRunner(
            parentRun: run,
            parentSelection: selection,
            parentTools: () => runtime.registry.tools.toList(),
            parentCurrentPolicy: resolveCurrentPolicy,
            execution: execution,
            runs: runs,
            calls: calls,
            requests: requests!,
            settings: settings,
            profiles: profiles!,
            keys: keys!,
            credentials: credentials,
            buildProvider: buildProvider!,
            loadModelCatalog: loadModelCatalog,
            processDriver: processDriver,
            liveTracker: subagentLiveTracker?.call(),
            onConfirmationRelaxed: onConfirmationRelaxed,
          )
        : null;

    final runProfile =
        selection?.profile ??
        ProviderProfile(
          id: config.connection.profileId,
          name: '',
          protocol:
              ApiProtocol.values
                  .where((p) => p.name == config.connection.protocol)
                  .firstOrNull ??
              ApiProtocol.openaiCompletions,
          baseUrl: config.connection.baseUrl,
          requiresKey: config.connection.requiresKey,
          presetId: config.connection.presetId,
          compatOverrides: config.compatOverrides,
          gatewayConfig: config.connection.gatewayConfig,
          createdAt: run.createdAt,
        );
    final runNativeSearch = resolveNativeSearch(
      protocol: runProfile.protocol,
      presetId: runProfile.presetId,
      baseUrl: runProfile.baseUrl,
      config: runProfile.gatewayConfig.nativeSearch,
    );
    final resolvedCredentials =
        credentials ??
        (keys != null ? ProviderCredentialResolver(keys!) : null);

    final baseTools = <Tool>[
      if (config.supportsTools)
        ...await _agentTools(
          assistantId: run.assistantId,
          scope: config.memoryScope,
          inputMessageId: run.inputMessageId,
          conversationId: run.conversationId,
          projectId: config.projectId,
          effectivePolicy: config.effectiveContextPolicy,
          generativeUiEnabled: config.generativeUiEnabled,
          requestMcpSecrets: requestMcpSecrets,
          onExtensionsMutated: markDirty,
          onMemoryMutated: onMemoryMutated,
        ),
      if (subagentRunner != null)
        DelegateTaskTool(
          runner: subagentRunner,
          parentEnabledTools: config.enabledTools,
        ),
      ..._channelTools(config.commandChannels, workspace: binding),
      for (final tool in generationTools)
        if (tool.source.definitionRevision == generationRevisions[tool.name])
          tool,
      if (web != null && config.webSearch != null)
        ...buildWebTools(
          web!,
          config.webSearch!,
          nativeSearch: runNativeSearch,
          providerProfile: runProfile,
          modelId: config.modelSelection.modelId,
          credentials: resolvedCredentials,
        )
      else if (config.supportsTools &&
          runNativeSearch?.usesClientPassthroughTool == true)
        const MoonshotBuiltinWebSearchTool(),
      if (config.supportsTools &&
          config.supportsVideo &&
          apiProtocolFromName(config.connection.protocol) ==
              ApiProtocol.openaiResponses) ...const [
        VideoMetadataTool(),
        VideoReadTool(),
      ],
      for (final tool in builtIns.tools)
        if (!_environmentTools.contains(tool.name))
          if (tool is WaitForUserTool)
            WaitForUserTool(waitForUser)
          else if (tool is AskQuestionTool)
            AskQuestionTool(askQuestion)
          else if (tool is TaskTool)
            TaskTool(tool.action, controller: tasks?.call())
          else if (tool is BrowserTool)
            BrowserTool(
              tool.driver,
              supportsImages: config.supportsImages,
              observer: tool.observer,
            )
          else if (tool is ReadFileTool)
            ReadFileTool(
              supportsAudio: config.supportsAudio,
              supportsVideo: config.supportsVideo,
              protocol: apiProtocolFromName(config.connection.protocol),
            )
          else
            tool,
      if (binding?.executable == true)
        ShellTool(
          workspace: binding,
          driver: processDriver,
          files: files,
          tasks: tasks?.call(),
          ssh: sshManager,
        ),
      if (binding?.executable == true)
        for (final findFiles in [false, true])
          WorkspaceSearchTool(
            findFiles: findFiles,
            workspace: binding,
            search: WorkspaceSearch(binding!, processDriver, ssh: sshManager),
          ),
      if (binding?.linuxAvailable == true)
        InstallTool(
          workspace: binding,
          repository: workspaces,
          driver: processDriver,
        ),
    ];

    final toolSearchTool = usesUnifiedSearchInitially
        ? ToolSearchTool(
            loadAuthorizedBuiltIns: () {
              final current = runtime.run.configuration;
              return [
                for (final tool in runtime.baseTools)
                  if (current.enabledTools.contains(tool.name) &&
                      current.deferredTools.contains(tool.name))
                    tool,
              ];
            },
            loadExposedBuiltInNames: () =>
                runtime.run.configuration.exposedTools,
            loadMcpRuntime: () => runtime.mcp,
            isMcpProxied: () => runtime.run.configuration.enabledTools.contains(
              McpCallTool.toolName,
            ),
            onActivateBuiltIns: (names) =>
                runtime.activateDeferredBuiltIns(names),
          )
        : null;

    final registry = ToolRegistry([
      ...baseTools,
      ?toolSearchTool,
      if (mcp != null && useProxyInitially) ...[
        if (!usesUnifiedSearchInitially) McpSearchTool(mcp),
        McpCallTool(mcp),
      ] else if (mcp != null)
        ...mcp.tools(),
      if (mcp != null && mcp.hasAnyResources) McpResourceTool(mcp),
      if (mcp != null && mcp.hasAnyPrompts) McpPromptTool(mcp),
      ?skill,
    ]);

    final executor = ToolExecutor(
      permissionMode: config.mode,
      currentMode: currentPermissionMode,
      permissionRules: config.permissionRules,
      currentRules: settings.readToolPermissionRules,
      registry: registry,
      toolCalls: calls,
      runs: manageRunLifecycle ? runs : null,
      onConfirmationRequired: confirm,
      onConfirmationRelaxed: onConfirmationRelaxed,
      onExecuting: (tool, arguments, callId) {
        if (cancellation.isCancelled) return;
        onToolExecuting?.call(tool, arguments, callId);
        final toolTitle = ToolPresentation.toolLabel(tool.name);
        final label = tool.name == 'task_output'
            ? ((arguments['waitMs'] as num? ?? 0) > 0 ? '正在等待后台任务' : '后台任务完成')
            : tool.name == AskQuestionTool.toolName
            ? '等待你回答'
            : (tool.name == 'shell' && (arguments['yieldMs'] as num? ?? 0) > 0
                  ? '正在等待后台任务'
                  : '正在$toolTitle');
        final detail = toolStepDetail(tool, arguments);
        final packageName = arguments['packageName'] as String?;
        execution.updateActivity(
          run.id,
          execution
              .activityFor(run.id)
              .copyWith(
                phase: TaskPanelPhase.executingTool,
                status: label,
                targetPackageName: packageName,
                observingCapture: false,
              )
              .upsert(
                TaskMessage(
                  id: 'tool/$callId',
                  kind: TaskPanelMessageKind.tool,
                  label: label,
                  text: toolActivity(tool, arguments),
                ),
              )
              .upsertStep(
                TaskStep(
                  id: 'tool/$callId',
                  kind: TaskPanelStepKind.tool,
                  label: toolTitle,
                  toolName: tool.name,
                  detail: detail,
                  status: TaskPanelStepStatus.running,
                  startedAtMs: DateTime.now().millisecondsSinceEpoch,
                ),
                countAsStep: true,
              ),
        );
      },
      currentPolicy: resolveCurrentPolicy,
      prepareChannel: (tool, arguments) async {
        execution.updateActivity(
          run.id,
          execution
              .activityFor(run.id)
              .copyWith(
                phase: TaskPanelPhase.preparingTool,
                status: '准备${ToolPresentation.toolLabel(tool.name)}',
              ),
        );
        if (processDriver != null &&
            binding?.isRemote != true &&
            ((tool is ShellTool &&
                    arguments['background'] != true &&
                    arguments['yieldMs'] == null) ||
                tool is WorkspaceSearchTool)) {
          await processDriver.beginTask(
            run.id,
            tool is ShellTool ? '工作区命令' : '文件搜索',
          );
        }
        if (tool.usesPlatform(arguments)) {
          await execution.ensureDeviceHost(
            run.id,
            deviceTask: tool.channel == ExecutionChannel.accessibility,
          );
        }
      },
    );

    runtime = ChatToolRuntime(
      run: run,
      registry: registry,
      executor: executor,
      baseTools: baseTools,
      toolSearchTool: toolSearchTool,
      factory: this,
      mcp: mcp,
      processDriver: processDriver,
      workspaces: workspaces,
      tasks: tasks?.call(),
      subagentRunner: subagentRunner,
    );
    return runtime;
  }
}

/// 每次驱动独立持有连接、停止监听及执行器；支持同轮热刷新 Skill、MCP 扩展与按需激活低频内置工具。
class ChatToolRuntime {
  ChatToolRuntime({
    required this.run,
    required this.registry,
    required this.executor,
    List<Tool> baseTools = const [],
    this._toolSearchTool,
    this._factory,
    this.mcp,
    this.processDriver,
    this.workspaces,
    this.tasks,
    this.subagentRunner,
  }) : _baseTools = List.unmodifiable(baseTools),
       _activatedDeferredTools = Set<String>.of(
         run.configuration.activatedDeferredTools,
       );

  AgentRun run;
  ToolRegistry registry;
  final ToolExecutor executor;
  final List<Tool> _baseTools;
  final ToolSearchTool? _toolSearchTool;
  final ChatToolRuntimeFactory? _factory;
  McpRunRuntime? mcp;
  final ProcessDriver? processDriver;
  final WorkspaceRepository? workspaces;
  final CommandTaskController? tasks;
  final SubAgentRunner? subagentRunner;
  final Set<String> _activatedDeferredTools;
  StreamSubscription<String>? _processStops;
  bool _extensionsDirty = false;

  List<Tool> get baseTools => _baseTools;

  void markExtensionsDirty() {
    _extensionsDirty = true;
  }

  /// 将 `tool_search` 命中的已授权低频内置工具加入本运行激活集；绝不激活未授权工具。
  void activateDeferredBuiltIns(Set<String> names) {
    final config = run.configuration;
    var changed = false;
    for (final name in names) {
      if (config.enabledTools.contains(name) &&
          config.deferredTools.contains(name) &&
          _activatedDeferredTools.add(name)) {
        changed = true;
      }
    }
    if (changed) {
      _extensionsDirty = true;
    }
  }

  /// 若本轮执行过 `manage_skill` / `manage_mcp`，或 MCP 服务端推送了 `list_changed`，
  /// 在下一步模型请求前热刷新工具集与 Skill 目录。
  Future<AgentRun?> refreshExtensionsIfNeeded(
    AgentRun currentRun,
    PermissionMode mode, {
    RunCancellation? cancellation,
  }) async {
    final factory = _factory;
    if (factory == null || !currentRun.configuration.supportsTools) {
      return null;
    }
    if (mcp?.hasCatalogChanged == true) {
      final refreshedCatalog = await mcp!.refreshStaleCatalogs(
        cancellation ?? RunCancellation(),
      );
      if (refreshedCatalog) {
        _extensionsDirty = true;
      }
    }
    if (!_extensionsDirty) {
      return null;
    }
    _extensionsDirty = false;
    final assistantId = currentRun.assistantId;
    final assistant = assistantId == null
        ? null
        : await factory.assistants.getById(assistantId);
    final boundSkillIds = assistant?.skillIds ?? const <String>{};
    final boundMcpIds = assistant?.mcpServerIds ?? const <String>{};

    final skillSnapshots = <SkillSnapshot>[];
    if (boundSkillIds.isNotEmpty) {
      final skillsRepo = await factory.loadSkills();
      final installed = await skillsRepo.syncFromDisk();
      for (final item in installed) {
        if (item.enabled && boundSkillIds.contains(item.id)) {
          skillSnapshots.add(item.snapshot);
        }
      }
    }

    final mcpRepo = await factory.loadMcpServers();
    final activeMcpEntries = [
      for (final entry in await mcpRepo.list())
        if (boundMcpIds.contains(entry.profile.id) &&
            entry.profile.enabled &&
            !entry.profile.deleting &&
            (entry.tools.isNotEmpty ||
                entry.resources.isNotEmpty ||
                entry.resourceTemplates.isNotEmpty ||
                entry.prompts.isNotEmpty ||
                entry.capabilities.resources ||
                entry.capabilities.prompts))
          entry,
    ];

    if (activeMcpEntries.isNotEmpty) {
      if (mcp == null) {
        mcp = McpRunRuntime(
          run: currentRun,
          repository: mcpRepo,
          assistants: factory.assistants,
          connections: factory.connections(),
          initialEntries: activeMcpEntries,
        );
      } else {
        await mcp!.reload(activeMcpEntries);
      }
    } else if (mcp != null) {
      await mcp!.reload(const []);
    }

    final usesHybrid =
        currentRun.configuration.toolDiscoveryStrategy ==
            ToolDiscoveryStrategy.hybrid ||
        _toolSearchTool != null;
    final activeMcpToolCount = activeMcpEntries.fold<int>(
      0,
      (sum, entry) => sum + entry.tools.length,
    );
    final configuredStrategy = factory.settings.readToolDiscoveryStrategy();
    final useProxy =
        activeMcpToolCount > 0 &&
        switch (configuredStrategy) {
          ToolDiscoveryStrategy.direct => false,
          ToolDiscoveryStrategy.mcpProxyOnly ||
          ToolDiscoveryStrategy.hybrid => true,
          ToolDiscoveryStrategy.auto =>
            activeMcpToolCount > mcpAutoProxyThreshold,
        };
    final skillTool = factory._skillTool(
      skillSnapshots,
      assistantId,
      currentRun.configuration.workspace,
    );
    final activeToolSearch = usesHybrid
        ? (_toolSearchTool ??
              ToolSearchTool(
                loadAuthorizedBuiltIns: () {
                  final current = run.configuration;
                  return [
                    for (final tool in _baseTools)
                      if (current.enabledTools.contains(tool.name) &&
                          current.deferredTools.contains(tool.name))
                        tool,
                  ];
                },
                loadExposedBuiltInNames: () => run.configuration.exposedTools,
                loadMcpRuntime: () => mcp,
                isMcpProxied: () => run.configuration.enabledTools.contains(
                  McpCallTool.toolName,
                ),
                onActivateBuiltIns: activateDeferredBuiltIns,
              ))
        : null;
    final dynamicMcpTools = <Tool>[
      if (activeMcpEntries.isNotEmpty && useProxy) ...[
        if (activeToolSearch == null) McpSearchTool(mcp!),
        McpCallTool(mcp!),
      ] else if (activeMcpEntries.isNotEmpty)
        ...mcp!.tools(),
      if (mcp != null && mcp!.hasAnyResources) McpResourceTool(mcp),
      if (mcp != null && mcp!.hasAnyPrompts) McpPromptTool(mcp),
    ];

    final baseEnabled = {
      for (final name in currentRun.configuration.enabledTools)
        if (_baseTools.any((tool) => tool.name == name)) name,
    };
    final nextEnabled = {
      ...baseEnabled,
      if (activeToolSearch != null) activeToolSearch.name,
      if (skillTool != null) skillTool.name,
      for (final tool in dynamicMcpTools) tool.name,
    };
    final effectiveBaseTools = [
      for (final tool in _baseTools)
        if (tool is DelegateTaskTool && subagentRunner != null)
          DelegateTaskTool(
            runner: subagentRunner,
            parentEnabledTools: nextEnabled,
          )
        else
          tool,
    ];
    final nextRegistry = ToolRegistry([
      ...effectiveBaseTools,
      ?activeToolSearch,
      ...dynamicMcpTools,
      ?skillTool,
    ]);
    final nextSnapshots = [
      for (final tool in nextRegistry.tools)
        if (nextEnabled.contains(tool.name)) tool.snapshot,
    ];
    final nextPolicies = {
      ...policiesForMode(mode, nextRegistry.tools),
      for (final tool in dynamicMcpTools)
        if (tool.source.kind == ToolSourceKind.mcp)
          tool.name: mode == PermissionMode.basic
              ? ToolPolicy.ask
              : ToolPolicy.allow,
    };
    final nextActivated = Set<String>.unmodifiable({
      ...currentRun.configuration.activatedDeferredTools,
      ..._activatedDeferredTools,
    });
    final remainingDeferred = currentRun.configuration.deferredTools.difference(
      nextActivated,
    );
    final nextCapabilityIndex = ToolDiscoveryLayers.buildCompactCapabilityIndex(
      deferredBuiltInNames: remainingDeferred,
      activeMcpEntries: activeMcpEntries,
      usesUnifiedToolSearch: activeToolSearch != null,
      usesMcpProxy: useProxy,
    );

    registry = nextRegistry;
    executor.updateRegistry(nextRegistry);
    final updated = currentRun.copyWith(
      configuration: currentRun.configuration.copyWith(
        skills: skillSnapshots,
        mcpServers: [for (final entry in activeMcpEntries) entry.profile],
        toolSnapshots: nextSnapshots,
        enabledTools: nextEnabled,
        activatedDeferredTools: nextActivated,
        capabilityIndexPrompt: nextCapabilityIndex,
        clearCapabilityIndexPrompt: nextCapabilityIndex == null,
        toolPolicies: nextPolicies,
      ),
    );
    run = updated;
    subagentRunner?.syncParentRun(updated);
    return updated;
  }

  Future<String?> taskContext({bool includeEmpty = false}) async {
    final controller = tasks;
    if (controller == null ||
        !run.configuration.enabledTools.contains('task_list')) {
      return null;
    }
    await controller.initialize();
    final owned = controller.tasks
        .where((task) => task.conversationId == run.conversationId)
        .toList();
    if (owned.isEmpty && !includeEmpty) return null;
    final visible = [
      ...owned.where((task) => task.status.active),
      ...owned.where((task) => !task.status.active).take(10),
    ];
    return jsonEncode({
      'tasks': [
        for (final task in visible) task.summary(includeCommand: false),
      ],
      'total': owned.length,
    });
  }

  List<ToolDefinition> get definitions {
    final config = run.configuration;
    if (!config.supportsTools) return const [];
    final defs = registry.definitionsFor(
      config.exposedTools,
      config.toolPolicies,
      includeDenied: true,
    );
    if (config.activatedDeferredTools.isEmpty || config.deferredTools.isEmpty) {
      defs.sort((a, b) => a.name.compareTo(b.name));
      return defs;
    }
    // 保持初始暴露工具（T1+T2）的字典序前缀不动，新激活的 T4 延迟工具按激活顺序追加到尾部，
    // 避免在中段插入工具定义击穿服务端 KV 前缀缓存。
    final activationOrder = <String, int>{};
    var order = 0;
    for (final name in config.activatedDeferredTools) {
      if (config.deferredTools.contains(name)) {
        activationOrder[name] = order++;
      }
    }
    if (activationOrder.isEmpty) {
      defs.sort((a, b) => a.name.compareTo(b.name));
      return defs;
    }
    final baseline = <ToolDefinition>[];
    final activated = <ToolDefinition>[];
    for (final def in defs) {
      if (activationOrder.containsKey(def.name)) {
        activated.add(def);
      } else {
        baseline.add(def);
      }
    }
    baseline.sort((a, b) => a.name.compareTo(b.name));
    activated.sort(
      (a, b) => activationOrder[a.name]!.compareTo(activationOrder[b.name]!),
    );
    return [...baseline, ...activated];
  }

  void listenStops(void Function() stop) {
    _processStops = processDriver?.stops.listen((owner) {
      if (owner == run.id) stop();
    });
  }

  ExecutionChannel channelFor(String name, Map<String, dynamic> arguments) {
    final tool = registry.byName(name);
    if (tool == null) return ExecutionChannel.app;
    if ((tool is ApplicationTool && tool.name != 'list_apps') ||
        tool is VisualTool) {
      final channels = run.configuration.commandChannels;
      if (channels.any((c) => c.channel == ExecutionChannel.root)) {
        return ExecutionChannel.root;
      }
      if (channels.any((c) => c.channel == ExecutionChannel.shizuku)) {
        return ExecutionChannel.shizuku;
      }
    }
    return tool.channel;
  }

  Future<void> close(ChatOperation operation) async {
    subagentRunner?.cancelActiveChild();
    executor.revokeGrants();
    await operation.cleanup(
      () async => mcp?.close(),
      failureMessage: 'MCP 连接未能完整关闭',
    );
    await operation.cleanup(
      () async => processDriver?.endTask(run.id),
      failureMessage: 'Linux 任务服务未确认结束',
    );
    await operation.cleanup(
      () async => _processStops?.cancel(),
      failureMessage: 'Linux 停止监听未能释放',
    );
    _processStops = null;
  }
}
