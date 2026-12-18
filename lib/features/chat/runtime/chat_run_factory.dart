import '../../../core/error/failure.dart';
import '../../../core/utils/id.dart';
import '../../../data/models/agent_run.dart';
import '../../../data/models/api_protocol.dart';
import '../../../data/models/assistant.dart';
import '../../../data/models/chat_message.dart';
import '../../../data/models/command_channel.dart';
import '../../../data/models/conversation_mode.dart';
import '../../../data/models/memory_entry.dart';
import '../../../data/models/message_part.dart';
import '../../../data/models/model_catalog.dart';
import '../../../data/models/model_selection.dart' as model;
import '../../../data/models/permission_mode.dart';
import '../../../data/models/personalization.dart';
import '../../../data/models/profile_model.dart';
import '../../../data/models/provider_profile.dart';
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
    bool allowTaskRecovery = true,
    ToolPromotionContext promotion = const ToolPromotionContext(),
  }) async {
    final config = selection.profile.models
        .where((m) => m.id == selection.model)
        .firstOrNull;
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
      mcpServerIds: assistant?.mcpServerIds ?? const {},
      skillSnapshots: skillSnapshots,
      workspace: workspace,
      channels: channels,
      conversationId: conversationId,
      projectId: projectId,
      effectivePolicy: effectivePolicy,
      generativeUiEnabled: generativeUiEnabled,
      contextWindow: limits.contextWindow,
      allowTaskRecovery: allowTaskRecovery,
      promotion: promotion,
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
          reasoningEffort: selection.effort,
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
        supportsImages: selection.supportsImages,
        supportsTools: selection.supportsTools,
        generativeUiEnabled: generativeUiEnabled,
        writingBlockEnabled: writingBlockEnabled,
        promptAssemblyMetadata: assembledPrompt.toMetadataJson(),
        toolDiscoveryStrategy: catalog.effectiveStrategy,
        deferredTools: catalog.deferredTools,
        capabilityIndexPrompt: catalog.capabilityIndexPrompt,
        compatOverrides: selection.profile.compatOverrides,
      ),
      catalog,
    );
  }

  static final _memoryCuePattern = RegExp(
    r'(记忆|记住|忘掉|遗忘|删除.*偏好|更新.*偏好|修改.*偏好|memory|forget)',
    caseSensitive: false,
  );

  /// 基于当前活跃分支的近期工具记录与最新用户输入推导确定性 T2 场景晋升信号（真实运行与只读预览共用）。
  Future<ToolPromotionContext> _derivePromotionContext(
    ConversationThread thread,
  ) async {
    final branch = thread.branch;
    final tailStart = branch.length > 12 ? branch.length - 12 : 0;
    final recentIds = <String>{};
    for (var i = tailStart; i < branch.length; i++) {
      for (final part in branch[i].parts) {
        if (part is ToolCallPart) recentIds.add(part.toolCallId);
      }
    }
    var hasActiveBrowserSession = false;
    var hasActiveVirtualDisplay = false;
    if (recentIds.isNotEmpty) {
      final records = await conversations.toolCallsByIds(recentIds);
      String? lastBrowserAction;
      String? lastVirtualDisplayAction;
      for (var i = tailStart; i < branch.length; i++) {
        for (final part in branch[i].parts) {
          if (part is! ToolCallPart) continue;
          final rec = records[part.toolCallId];
          if (rec == null) continue;
          if (rec.toolName == 'browser') {
            final action = (rec.arguments['action'] as String? ?? '')
                .trim()
                .toLowerCase();
            lastBrowserAction = action;
          } else if (rec.toolName == 'shizuku_display' ||
              rec.toolName == 'root_display') {
            final action = (rec.arguments['action'] as String? ?? '')
                .trim()
                .toLowerCase();
            lastVirtualDisplayAction = action;
          }
        }
      }
      hasActiveBrowserSession =
          lastBrowserAction != null && lastBrowserAction != 'close';
      hasActiveVirtualDisplay =
          lastVirtualDisplayAction != null &&
          lastVirtualDisplayAction != 'close';
    }
    String latestUserText = '';
    for (var i = branch.length - 1; i >= 0; i--) {
      if (branch[i].role == ChatRole.user) {
        latestUserText = branch[i].text;
        break;
      }
    }
    final memoryCue =
        latestUserText.isNotEmpty && _memoryCuePattern.hasMatch(latestUserText);
    return ToolPromotionContext(
      hasActiveBrowserSession: hasActiveBrowserSession,
      hasActiveVirtualDisplay: hasActiveVirtualDisplay,
      memoryManagementCue: memoryCue,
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
      final promotion = await _derivePromotionContext(thread);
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
        promotion: promotion,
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
    final promotion = await _derivePromotionContext(thread);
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
      allowTaskRecovery: false,
      promotion: promotion,
    );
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
  return ChatModelSelection(
    profile: ProviderProfile(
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
          supportsImages: config.supportsImages,
          supportsTools: config.supportsTools,
          temperature: model.temperature,
          topP: model.topP,
          maxOutputTokens: model.maxOutputTokens,
          extraBody: model.extraBody,
          contextWindow: config.contextWindow,
        ),
      ],
    ),
    model: model.modelId,
    supportsReasoning: config.supportsReasoning,
    supportsImages: config.supportsImages,
    supportsTools: config.supportsTools,
    effort: model.reasoningEffort,
  );
}
