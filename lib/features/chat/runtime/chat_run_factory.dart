import '../../../core/error/failure.dart';
import '../../../core/utils/id.dart';
import '../../../data/models/agent_run.dart';
import '../../../data/models/api_protocol.dart';
import '../../../data/models/assistant.dart';
import '../../../data/models/chat_message.dart';
import '../../../data/models/command_channel.dart';
import '../../../data/models/conversation_mode.dart';
import '../../../data/models/memory_entry.dart';
import '../../../data/models/model_catalog.dart';
import '../../../data/models/model_selection.dart' as model;
import '../../../data/models/permission_mode.dart';
import '../../../data/models/personalization.dart';
import '../../../data/models/profile_model.dart';
import '../../../data/models/provider_profile.dart';
import '../../../data/models/reasoning_effort.dart';
import '../../../data/models/skill_installation.dart';
import '../../../data/models/workspace.dart';
import '../../../data/repositories/agent_run_repository.dart';
import '../../../data/repositories/conversation_repository.dart';
import '../../../data/repositories/personalization_repository.dart';
import '../../../data/repositories/workspace_repository.dart';
import '../../tools/tool_discovery_layers.dart';
import '../chat_model_selection.dart';
import '../chat_operation.dart';
import '../context/prompt_assembly.dart';
import 'chat_tool_runtime.dart';

final _memoryManagementCuePattern = RegExp(
  r'(记住|记一下|重新记|恢复记|再记(?:住|一下|下|录)|遗忘|忘掉|忘记|别再记|不要再记|不要记|不再记'
  r'|更新记忆|修改记忆|更正记忆|改一下记忆|删除记忆|删掉记忆|清除记忆|清理记忆'
  r'|(?:删除|删掉|清除|清理|忘掉|忘记|移除|取消|撤销)[^\n。！？?!]{0,20}记忆'
  r'|以后(?:请|都)?叫我|改叫我|改(?:一下|个|成)?称呼|换(?:个|一下)?称呼|称呼改(?:成|为)'
  r'|(?:更新|修改|更正|改一下)[^\n。！？?!]{0,20}(?:称呼|偏好|习惯|记忆|个人资料|时区|职业|所在地)'
  r'|\b(?:re-?remember|unforget|remember\s+(?:that|this|my|to\s+call\s+me)'
  r'|forget\s+(?:that|this|about|my)'
  r'|(?:update|edit|modify|change|delete|remove|clear)\s+(?:my\s+|the\s+|that\s+)?memor(?:y|ies)'
  r'|call\s+me)\b)',
  caseSensitive: false,
);

/// 本地确定性检测用户发言是否带有记忆管理意图，用于 hybrid 模式下晋升 `update_memory` / `delete_memory`。
bool detectMemoryManagementCue(String? userText) {
  if (userText == null) return false;
  final trimmed = userText.trim();
  if (trimmed.isEmpty) return false;
  return _memoryManagementCuePattern.hasMatch(trimmed);
}

/// 沿当前分支检查是否已有用户消息触发过记忆管理线索，使 T2 工具晋升在会话内单调粘性保持，
/// 避免后续普通轮次收缩 `request.tools` 击穿服务端 KV 前缀缓存。
bool _hasBranchMemoryManagementCue(
  ConversationThread thread, {
  String? inputMessageId,
}) {
  final branch = thread.branch;
  final endIndex = inputMessageId == null
      ? branch.length - 1
      : branch.indexWhere((m) => m.id == inputMessageId);
  final limit = endIndex >= 0 ? endIndex : branch.length - 1;
  for (var i = 0; i <= limit; i++) {
    final msg = branch[i];
    if (msg.role == ChatRole.user && detectMemoryManagementCue(msg.text)) {
      return true;
    }
  }
  return false;
}

/// 创建成功后租约交给调用者，覆盖整个驱动及其完整收尾。
class PreparedChatRun {
  const PreparedChatRun(this.run, this.workspaceLease);

  final AgentRun run;
  final WorkspaceLease? workspaceLease;

  Future<void> close(ChatOperation operation) async {
    await operation.cleanup(
      () => workspaceLease?.close(),
      failureMessage: '会话工作区租约未能释放',
    );
  }
}

class ChatRunPreview {
  const ChatRunPreview(this.configuration, this.catalog);

  final RunConfiguration configuration;
  final ChatToolCatalog catalog;
}

/// 新运行和空闲预览共用配置规则；预览不取得租约、不创建运行或建立扩展连接。
class ChatRunFactory {
  const ChatRunFactory({
    required this.conversations,
    required this.runs,
    required this.modelCatalog,
    required this.tools,
    this.personalization,
  });

  final ConversationRepository conversations;
  final AgentRunRepository runs;
  final ModelCatalog modelCatalog;
  final ChatToolRuntimeFactory tools;
  final PersonalizationRepository? personalization;

  Future<ChatRunPreview> _configure({
    required String inputMessageId,
    required ChatModelSelection selection,
    required Assistant? assistant,
    required PermissionMode mode,
    required ConversationMode conversationMode,
    required WorkspaceSnapshot? workspace,
    required List<SkillSnapshot> skillSnapshots,
    String? conversationId,
    String? projectId,
    bool isTemporarySession = false,
    SessionContextPolicy? sessionContextPolicy,
    bool hasMemoryManagementCue = false,
    Set<String> priorActivatedDeferredTools = const {},
    bool allowTaskRecovery = true,
  }) async {
    final config = selection.profile.models
        .where((m) => m.id == selection.model)
        .firstOrNull;
    final supportedReasoningEfforts = !selection.supportsReasoning
        ? const <ReasoningEffort>[]
        : config?.reasoningEfforts != null
        ? normalizeReasoningEfforts(config!.reasoningEfforts!)
        : modelCatalog.lookupReasoningEfforts(
                selection.profile.presetId,
                selection.model,
              ) ??
              selection.supportedReasoningEfforts;
    final effectiveEffort = selection.supportsReasoning
        ? clampReasoningEffort(selection.effort, supportedReasoningEfforts)
        : ReasoningEffort.off;
    final limits = resolveContextLimits(
      presetId: selection.profile.presetId,
      modelId: selection.model,
      userContextWindow: config?.contextWindow,
      userMaxOutputTokens: config?.maxOutputTokens,
      catalog: modelCatalog,
    );
    final globalSettings = personalization != null
        ? await personalization!.load()
        : const GlobalPersonalizationSettings();
    final effectivePolicy = resolveEffectiveContextPolicy(
      global: globalSettings,
      assistantPolicy: assistant?.contextPolicy,
      legacyAssistantMemoryScope: assistant?.memoryScope,
      assistantConversationPrivacyEnabled:
          assistant?.conversationPrivacyEnabled ?? false,
      isTemporarySession: isTemporarySession,
      sessionPolicy: sessionContextPolicy,
      hasProject: projectId != null,
    );
    final assembledPrompt = PromptAssembler.assemble(
      conversationMode: conversationMode,
      assistant: assistant,
      globalSettings: globalSettings,
      policy: effectivePolicy,
    );
    final stableSystemPrompt = assembledPrompt.text;
    final channels = selection.supportsTools
        ? await tools.commandSnapshots()
        : const <CommandChannelSnapshot>[];
    final generativeUiEnabled = assistant?.generativeUiEnabled ?? true;
    final writingBlockEnabled = assistant?.writingBlockEnabled ?? true;
    final catalog = await tools.catalog(
      assistantId: assistant?.id,
      inputMessageId: inputMessageId,
      memoryScope: assistant?.memoryScope ?? MemoryScope.disabled,
      mode: mode,
      conversationMode: conversationMode,
      supportsTools: selection.supportsTools,
      supportsImages: selection.supportsImages,
      supportsAudio: selection.supportsAudio,
      supportsVideo: selection.supportsVideo,
      mcpServerIds: assistant?.mcpServerIds ?? const {},
      skillSnapshots: skillSnapshots,
      workspace: workspace,
      channels: channels,
      conversationId: conversationId,
      projectId: projectId,
      effectivePolicy: effectivePolicy,
      generativeUiEnabled: generativeUiEnabled,
      contextWindow: limits.contextWindow,
      promotion: ToolPromotionContext(
        memoryManagementCue: hasMemoryManagementCue,
      ),
      activatedDeferredTools: priorActivatedDeferredTools,
      allowTaskRecovery: allowTaskRecovery,
      providerProfile: selection.profile,
      modelId: selection.model,
    );
    return ChatRunPreview(
      RunConfiguration(
        mode: mode,
        conversationMode: conversationMode,
        contextWindow: limits.contextWindow,
        contextWindowSource: limits.source.name,
        catalogMaxOutputTokens: limits.catalogMaxOutputTokens,
        memoryScope: assistant?.memoryScope ?? MemoryScope.disabled,
        effectiveContextPolicy: effectivePolicy,
        projectId: projectId,
        connection: RunConnection(
          profileId: selection.profile.id,
          protocol: selection.profile.protocol.name,
          baseUrl: selection.profile.baseUrl,
          requiresKey: selection.profile.requiresKey,
          presetId: selection.profile.presetId,
          gatewayConfig: selection.profile.gatewayConfig,
        ),
        modelSelection: model.ModelSelection(
          profileId: selection.profile.id,
          modelId: selection.model,
          reasoningEffort: effectiveEffort,
          temperature: config?.temperature,
          topP: config?.topP,
          maxOutputTokens: config?.maxOutputTokens,
          extraBody: config?.extraBody,
        ),
        systemPrompt: stableSystemPrompt,
        toolSnapshots: catalog.snapshots,
        skills: skillSnapshots,
        workspace: workspace,
        commandChannels: channels,
        mcpServers: catalog.mcpServers,
        executionScope: tools.settings.readExecutionScope(),
        webSearch: catalog.webSearch,
        enabledTools: catalog.enabledTools,
        toolPolicies: catalog.policies,
        permissionRules: catalog.permissionRules,
        supportsReasoning: selection.supportsReasoning,
        supportedReasoningEfforts: supportedReasoningEfforts,
        supportsImages: selection.supportsImages,
        supportsAudio: selection.supportsAudio,
        supportsVideo: selection.supportsVideo,
        supportsTools: selection.supportsTools,
        generativeUiEnabled: generativeUiEnabled,
        writingBlockEnabled: writingBlockEnabled,
        promptAssemblyMetadata: assembledPrompt.toMetadataJson(),
        toolDiscoveryStrategy: catalog.effectiveStrategy,
        deferredTools: catalog.deferredTools,
        activatedDeferredTools: catalog.activatedDeferredTools,
        capabilityIndexPrompt: catalog.capabilityIndexPrompt,
        compatOverrides: selection.profile.compatOverrides,
      ),
      catalog,
    );
  }

  Future<PreparedChatRun> create({
    required String conversationId,
    required String inputMessageId,
    required ChatModelSelection selection,
    required Assistant? assistant,
    required PermissionMode mode,
    ConversationMode? conversationMode,
    required ChatOperation operation,
    void Function()? checkCurrent,
  }) async {
    WorkspaceLease? workspaceLease;
    try {
      final skillSnapshots = <SkillSnapshot>[];
      if (selection.supportsTools &&
          (assistant?.skillIds.isNotEmpty ?? false)) {
        final skillRepo = await tools.loadSkills();
        final installed = await skillRepo.syncFromDisk();
        for (final item in installed) {
          if (item.enabled && assistant!.skillIds.contains(item.id)) {
            skillSnapshots.add(item.snapshot);
          }
        }
      }
      final thread = await conversations.getThread(conversationId);
      if (thread == null) throw const OperationFailure('会话已不存在');
      final workspaceId = thread.conversation.workspaceId;
      if (workspaceId != null) {
        workspaceLease = await (await tools.loadWorkspaces()).acquire(
          workspaceId,
          workingDirectory: thread.conversation.workingDirectory,
        );
      }
      final prepared = await _configure(
        inputMessageId: inputMessageId,
        selection: selection,
        assistant: assistant,
        mode: mode,
        conversationMode:
            conversationMode ?? thread.conversation.conversationMode,
        workspace: workspaceLease?.snapshot,
        skillSnapshots: skillSnapshots,
        conversationId: conversationId,
        projectId: thread.conversation.projectId,
        isTemporarySession: thread.conversation.isTemporary,
        sessionContextPolicy: thread.conversation.sessionContextPolicy,
        hasMemoryManagementCue: _hasBranchMemoryManagementCue(
          thread,
          inputMessageId: inputMessageId,
        ),
        priorActivatedDeferredTools: await _loadPriorActivatedDeferredTools(
          thread,
        ),
      );
      checkCurrent?.call();
      final candidate = AgentRun(
        id: generateId(),
        conversationId: conversationId,
        assistantId: assistant?.id,
        inputMessageId: inputMessageId,
        configuration: prepared.configuration,
        createdAt: DateTime.now(),
      );
      final run = await runs.create(candidate);
      return PreparedChatRun(run, workspaceLease);
    } catch (_) {
      await operation.cleanup(
        () => workspaceLease?.close(),
        failureMessage: '会话工作区租约未能释放',
      );
      rethrow;
    }
  }

  Future<ChatRunPreview> preview({
    required ConversationThread thread,
    required ChatModelSelection selection,
    required Assistant? assistant,
  }) async {
    final workspaceId = thread.conversation.workspaceId;
    final workspace = workspaceId == null
        ? null
        : await (await tools.loadWorkspaces()).snapshot(
            workspaceId,
            workingDirectory: thread.conversation.workingDirectory,
          );
    final installed =
        selection.supportsTools && (assistant?.skillIds.isNotEmpty ?? false)
        ? await (await tools.loadSkills()).list()
        : const <SkillInstallation>[];
    return _configure(
      inputMessageId: thread.currentMessageId!,
      selection: selection,
      assistant: assistant,
      mode: thread.conversation.permissions.mode,
      conversationMode: thread.conversation.conversationMode,
      workspace: workspace,
      skillSnapshots: [
        for (final item in installed)
          if (item.enabled && assistant!.skillIds.contains(item.id))
            item.snapshot,
      ],
      conversationId: thread.conversation.id,
      projectId: thread.conversation.projectId,
      isTemporarySession: thread.conversation.isTemporary,
      sessionContextPolicy: thread.conversation.sessionContextPolicy,
      hasMemoryManagementCue: _hasBranchMemoryManagementCue(
        thread,
        inputMessageId: thread.currentMessageId,
      ),
      priorActivatedDeferredTools: await _loadPriorActivatedDeferredTools(
        thread,
      ),
      allowTaskRecovery: false,
    );
  }

  /// 继承同会话最近一次顶层运行已激活的 T4 延迟工具，保持跨用户轮次工具列表严格单调不收缩。
  Future<Set<String>> _loadPriorActivatedDeferredTools(
    ConversationThread thread,
  ) async {
    // 首轮尚无历史助手回复时跳过查库。
    if (!thread.branch.any((m) => m.role == ChatRole.assistant)) {
      return const {};
    }
    final priorRuns = await runs.listByConversation(thread.conversation.id);
    for (final prior in priorRuns) {
      if (prior.parentRunId != null) continue;
      return prior.configuration.activatedDeferredTools;
    }
    return const {};
  }
}

/// 恢复只读取持久化连接、能力和模型快照，不重选当前配置。
ChatModelSelection selectionForRun(AgentRun run) {
  final config = run.configuration;
  final model = config.modelSelection;
  final protocol = ApiProtocol.values
      .where((p) => p.name == config.connection.protocol)
      .firstOrNull;
  if (protocol == null) throw const OperationFailure('运行的协议配置无效');
  final profile = ProviderProfile(
    id: config.connection.profileId,
    name: '运行配置',
    protocol: protocol,
    baseUrl: config.connection.baseUrl,
    requiresKey: config.connection.requiresKey,
    presetId: config.connection.presetId,
    compatOverrides: config.compatOverrides,
    gatewayConfig: config.connection.gatewayConfig,
    createdAt: run.createdAt,
    models: [
      ProfileModel(
        id: model.modelId,
        supportsReasoning: config.supportsReasoning,
        reasoningEfforts: config.supportedReasoningEfforts,
        supportsImages: config.supportsImages,
        supportsAudio: config.supportsAudio,
        supportsVideo: config.supportsVideo,
        supportsTools: config.supportsTools,
        temperature: model.temperature,
        topP: model.topP,
        maxOutputTokens: model.maxOutputTokens,
        extraBody: model.extraBody,
        contextWindow: config.contextWindow,
      ),
    ],
  );
  return describeChatModelSelection(
    profile: profile,
    model: model.modelId,
    effort: model.reasoningEffort,
  );
}
