import 'command_channel.dart';
import 'context_policy.dart';
import 'conversation_mode.dart';
import 'permission_mode.dart';
import 'personalization.dart';
import 'memory_entry.dart';
import 'model_catalog.dart';
import 'workspace.dart';
import 'skill_installation.dart';
import 'model_selection.dart';
import 'tool_discovery_strategy.dart';
import 'tool_policy.dart';
import 'tool_permission.dart';
import 'openai_compat.dart';
import 'execution_scope.dart';
import 'tool_source.dart';
import 'mcp_server_profile.dart';
import 'provider_gateway.dart';
import 'reasoning_effort.dart';
import 'web_search_settings.dart';

enum RunStatus {
  running,
  awaitingConfirmation,
  awaitingUser,
  completed,
  stopped,
  failed,
}

enum RunFinishReason {
  completed,
  cancelled,
  turnLimit,
  modelError,
  emptyResponse,
  storageError,
  executionError,
  contextLimit,
}

/// 运行使用的连接快照：编辑服务商不影响已开始的运行，密钥与加密头/代理密文不在此保存。
class RunConnection {
  const RunConnection({
    required this.profileId,
    required this.protocol,
    required this.baseUrl,
    required this.requiresKey,
    this.presetId = 'custom',
    this.gatewayConfig = const ProviderGatewayConfig(),
  });

  final String profileId;

  /// ApiProtocol.name 的持久化取值。
  final String protocol;
  final String baseUrl;
  final bool requiresKey;
  final String presetId;

  /// 非敏感网关配置快照（代理模式/主机端口、缓存策略、凭据槽位引用）；不含明文密钥。
  final ProviderGatewayConfig gatewayConfig;

  Map<String, dynamic> toJson() => {
    'profileId': profileId,
    'protocol': protocol,
    'baseUrl': baseUrl,
    'requiresKey': requiresKey,
    if (presetId != 'custom') 'presetId': presetId,
    if (!gatewayConfig.isDefault) 'gatewayConfig': gatewayConfig.toJson(),
  };

  factory RunConnection.fromJson(Map<String, dynamic> json) => RunConnection(
    profileId: json['profileId'] as String,
    protocol: json['protocol'] as String,
    baseUrl: json['baseUrl'] as String,
    requiresKey: json['requiresKey'] as bool? ?? true,
    presetId: json['presetId'] is String
        ? json['presetId'] as String
        : 'custom',
    gatewayConfig: json['gatewayConfig'] is Map<String, dynamic>
        ? ProviderGatewayConfig.fromJson(
            json['gatewayConfig'] as Map<String, dynamic>,
          )
        : const ProviderGatewayConfig(),
  );
}

/// 运行创建时固定的配置；后续编辑服务商、助手或模型只影响新运行。
class RunConfiguration {
  const RunConfiguration({
    required this.connection,
    required this.modelSelection,
    required this.systemPrompt,
    this.enabledTools = const {},
    this.toolSnapshots = const [],
    this.mcpServers = const [],
    this.skills = const [],
    this.workspace,
    this.commandChannels = const [],
    this.mode = PermissionMode.basic,
    this.conversationMode = ConversationMode.agent,
    this.contextWindow,
    this.contextWindowSource,
    this.catalogMaxOutputTokens,
    this.contextPolicy = const ContextPolicy(),
    this.memoryScope = MemoryScope.disabled,
    this.effectiveContextPolicy,
    this.projectId,
    this.toolPolicies = const {},
    this.permissionRules = const [],
    this.supportsReasoning = false,
    this.supportedReasoningEfforts,
    this.supportsImages = true,
    this.supportsAudio = false,
    this.supportsVideo = false,
    this.supportsTools = true,
    this.generativeUiEnabled = true,
    this.writingBlockEnabled = true,
    this.promptAssemblyMetadata,
    this.toolDiscoveryStrategy = ToolDiscoveryStrategy.auto,
    this.deferredTools = const {},
    this.activatedDeferredTools = const {},
    this.capabilityIndexPrompt,
    this.compatOverrides,
    this.executionScope = const ExecutionScope(),
    this.webSearch,
  });

  final PermissionMode mode;

  /// 运行创建时冻结的对话模式（chat / agent）；老快照缺失时默认回退 agent。
  final ConversationMode conversationMode;
  final int? contextWindow;

  /// 窗口来源（ContextWindowSource.name）：user/catalog/localDefault；
  /// 老数据为 null 时按 contextWindow 非空→user、空→localDefault 解读。
  final String? contextWindowSource;

  /// models.dev 目录输出上限快照；只用于本地输出预留，绝不下发请求。
  final int? catalogMaxOutputTokens;
  final ContextPolicy contextPolicy;

  /// 窗口来源枚举视图；兼容老快照的 null 来源字段。
  ContextWindowSource get resolvedWindowSource => windowSourceFromSnapshot(
    contextWindowSource,
    contextWindow: contextWindow,
  );
  final MemoryScope memoryScope;

  /// 请求开始时冻结的三级个性化与上下文授权快照；老运行记录可能为 null。
  final EffectiveContextPolicy? effectiveContextPolicy;

  /// 运行归属的项目 ID（仅当前项目会话设置）。
  final String? projectId;
  final RunConnection connection;
  final ModelSelection modelSelection;
  final String systemPrompt;
  final Set<String> enabledTools;
  final List<ToolSnapshot> toolSnapshots;
  final List<McpServerProfile> mcpServers;
  final List<SkillSnapshot> skills;
  final WorkspaceSnapshot? workspace;
  final List<CommandChannelSnapshot> commandChannels;

  /// 由会话模式解析的实际策略快照，不接受助手级覆盖。
  final Map<String, ToolPolicy> toolPolicies;
  final List<ToolPermissionRule> permissionRules;
  final bool supportsReasoning;

  /// 运行创建时冻结的模型推理等级范围快照；老快照缺失时为 null（按模型默认解析）。
  final List<ReasoningEffort>? supportedReasoningEfforts;
  final bool supportsImages;
  final bool supportsAudio;
  final bool supportsVideo;
  final bool supportsTools;
  final bool generativeUiEnabled;
  final bool writingBlockEnabled;

  /// 提示词装配模块来源、模板版本与覆盖状态快照，供调试与复现读取。
  final Map<String, Object?>? promptAssemblyMetadata;

  /// 本次运行解析后的工具发现策略（direct / mcpProxyOnly / hybrid / auto）。
  final ToolDiscoveryStrategy toolDiscoveryStrategy;

  /// 已授权但暂缓下发完整 Schema 的 T3 低频内置工具集合（不含未授权工具）。
  final Set<String> deferredTools;

  /// 本次运行中通过统一 `tool_search` 按需激活的低频内置工具名称集合。
  final Set<String> activatedDeferredTools;

  /// 精简能力索引文案（2–4 行，仅覆盖实际存在的延迟域与活跃 MCP 服务）。
  final String? capabilityIndexPrompt;

  /// 当前轮应直接暴露给模型 `ChatRequest.tools` 的工具名称集合（T1 + T2 + T4）。
  Set<String> get exposedTools {
    if (deferredTools.isEmpty) return enabledTools;
    final stillDeferred = deferredTools.difference(activatedDeferredTools);
    if (stillDeferred.isEmpty) return enabledTools;
    return enabledTools.difference(stillDeferred);
  }

  final OpenAiCompat? compatOverrides;
  final ExecutionScope executionScope;

  /// 非敏感的搜索连接和上限快照；密钥仅持安全存储版本引用。
  final WebSearchSettings? webSearch;

  RunConfiguration copyWith({
    PermissionMode? mode,
    ConversationMode? conversationMode,
    Map<String, ToolPolicy>? toolPolicies,
    Set<String>? enabledTools,
    List<ToolSnapshot>? toolSnapshots,
    List<McpServerProfile>? mcpServers,
    List<SkillSnapshot>? skills,
    EffectiveContextPolicy? effectiveContextPolicy,
    bool? generativeUiEnabled,
    bool? writingBlockEnabled,
    Map<String, Object?>? promptAssemblyMetadata,
    ToolDiscoveryStrategy? toolDiscoveryStrategy,
    Set<String>? deferredTools,
    Set<String>? activatedDeferredTools,
    String? capabilityIndexPrompt,
    bool clearCapabilityIndexPrompt = false,
  }) => RunConfiguration(
    connection: connection,
    modelSelection: modelSelection,
    systemPrompt: systemPrompt,
    enabledTools: enabledTools ?? this.enabledTools,
    toolSnapshots: toolSnapshots ?? this.toolSnapshots,
    mcpServers: mcpServers ?? this.mcpServers,
    skills: skills ?? this.skills,
    workspace: workspace,
    commandChannels: commandChannels,
    mode: mode ?? this.mode,
    conversationMode: conversationMode ?? this.conversationMode,
    contextWindow: contextWindow,
    contextWindowSource: contextWindowSource,
    catalogMaxOutputTokens: catalogMaxOutputTokens,
    contextPolicy: contextPolicy,
    memoryScope: memoryScope,
    effectiveContextPolicy:
        effectiveContextPolicy ?? this.effectiveContextPolicy,
    projectId: projectId,
    toolPolicies: toolPolicies ?? this.toolPolicies,
    permissionRules: permissionRules,
    supportsReasoning: supportsReasoning,
    supportedReasoningEfforts: supportedReasoningEfforts,
    supportsImages: supportsImages,
    supportsAudio: supportsAudio,
    supportsVideo: supportsVideo,
    supportsTools: supportsTools,
    generativeUiEnabled: generativeUiEnabled ?? this.generativeUiEnabled,
    writingBlockEnabled: writingBlockEnabled ?? this.writingBlockEnabled,
    promptAssemblyMetadata:
        promptAssemblyMetadata ?? this.promptAssemblyMetadata,
    toolDiscoveryStrategy: toolDiscoveryStrategy ?? this.toolDiscoveryStrategy,
    deferredTools: deferredTools ?? this.deferredTools,
    activatedDeferredTools:
        activatedDeferredTools ?? this.activatedDeferredTools,
    capabilityIndexPrompt: clearCapabilityIndexPrompt
        ? null
        : (capabilityIndexPrompt ?? this.capabilityIndexPrompt),
    compatOverrides: compatOverrides,
    executionScope: executionScope,
    webSearch: webSearch,
  );

  Map<String, dynamic> toJson() => {
    'mode': mode.name,
    'conversationMode': conversationMode.name,
    'contextWindow': contextWindow,
    'contextWindowSource': contextWindowSource,
    'catalogMaxOutputTokens': catalogMaxOutputTokens,
    'contextPolicy': contextPolicy.toJson(),
    'memoryScope': memoryScope.name,
    if (effectiveContextPolicy != null)
      'effectiveContextPolicy': effectiveContextPolicy!.toJson(),
    if (projectId != null) 'projectId': projectId,
    'connection': connection.toJson(),
    'modelSelection': modelSelection.toJson(),
    'systemPrompt': systemPrompt,
    'enabledTools': enabledTools.toList(),
    'toolSnapshots': toolSnapshots.map((t) => t.toJson()).toList(),
    'mcpServers': mcpServers.map((s) => s.toJson()).toList(),
    'workspace': workspace?.toJson(),
    'commandChannels': commandChannels.map((c) => c.toJson()).toList(),
    'skills': skills.map((s) => s.toJson()).toList(),
    'toolPolicies': {
      for (final entry in toolPolicies.entries) entry.key: entry.value.name,
    },
    'permissionRules': permissionRules.map((rule) => rule.toJson()).toList(),
    'supportsReasoning': supportsReasoning,
    if (supportedReasoningEfforts != null &&
        supportedReasoningEfforts!.isNotEmpty)
      'supportedReasoningEfforts': encodeReasoningEffortsJson(
        supportedReasoningEfforts,
      ),
    'supportsImages': supportsImages,
    if (supportsAudio) 'supportsAudio': supportsAudio,
    if (supportsVideo) 'supportsVideo': supportsVideo,
    'supportsTools': supportsTools,
    'generativeUiEnabled': generativeUiEnabled,
    'writingBlockEnabled': writingBlockEnabled,
    if (promptAssemblyMetadata != null)
      'promptAssemblyMetadata': promptAssemblyMetadata,
    if (toolDiscoveryStrategy != ToolDiscoveryStrategy.auto)
      'toolDiscoveryStrategy': toolDiscoveryStrategy.name,
    if (deferredTools.isNotEmpty)
      'deferredTools': deferredTools.toList()..sort(),
    if (activatedDeferredTools.isNotEmpty)
      // 保持延迟工具激活先后顺序，使恢复运行后的 ChatRequest.tools 尾追序列与前缀缓存一致。
      'activatedDeferredTools': activatedDeferredTools.toList(),
    if (capabilityIndexPrompt != null && capabilityIndexPrompt!.isNotEmpty)
      'capabilityIndexPrompt': capabilityIndexPrompt,
    'compatOverrides': compatOverrides?.toJson(),
    'executionScope': executionScope.toJson(),
    if (webSearch != null) 'webSearch': webSearch!.toJson(),
  };

  factory RunConfiguration.fromJson(
    Map<String, dynamic> json,
  ) => RunConfiguration(
    webSearch: json['webSearch'] == null
        ? null
        : WebSearchSettings.fromJson(json['webSearch'] as Map<String, dynamic>),
    mode: permissionModeFromName(json['mode'] as String?),
    conversationMode: conversationModeFromName(
      json['conversationMode'] as String?,
      fallback: ConversationMode.agent,
    ),
    contextWindow: json['contextWindow'] as int?,
    contextWindowSource: json['contextWindowSource'] as String?,
    catalogMaxOutputTokens: json['catalogMaxOutputTokens'] as int?,
    contextPolicy: json['contextPolicy'] == null
        ? const ContextPolicy()
        : ContextPolicy.fromJson(json['contextPolicy'] as Map<String, dynamic>),
    memoryScope: MemoryScope.values.byName(
      json['memoryScope'] as String? ?? 'disabled',
    ),
    effectiveContextPolicy:
        json['effectiveContextPolicy'] is Map<String, dynamic>
        ? EffectiveContextPolicy.fromJson(
            json['effectiveContextPolicy'] as Map<String, dynamic>,
          )
        : null,
    projectId: json['projectId'] as String?,
    commandChannels: [
      for (final value in json['commandChannels'] as List? ?? const [])
        if (const {
          'shizuku',
          'root',
        }.contains((value as Map<String, dynamic>)['channel']))
          CommandChannelSnapshot.fromJson(value),
    ],
    workspace: json['workspace'] == null
        ? null
        : WorkspaceSnapshot.fromJson(json['workspace'] as Map<String, dynamic>),
    executionScope: ExecutionScope.fromJson(
      (json['executionScope'] as Map<String, dynamic>?) ?? {},
    ),
    connection: RunConnection.fromJson(
      json['connection'] as Map<String, dynamic>,
    ),
    modelSelection: ModelSelection.fromJson(
      json['modelSelection'] as Map<String, dynamic>,
    ),
    systemPrompt: json['systemPrompt'] as String? ?? '',
    supportsReasoning: json['supportsReasoning'] as bool? ?? false,
    supportedReasoningEfforts: parseReasoningEffortsJson(
      json['supportedReasoningEfforts'],
    ),
    supportsImages: json['supportsImages'] as bool? ?? true,
    supportsAudio: json['supportsAudio'] as bool? ?? false,
    supportsVideo: json['supportsVideo'] as bool? ?? false,
    supportsTools: json['supportsTools'] as bool? ?? true,
    generativeUiEnabled: json['generativeUiEnabled'] as bool? ?? true,
    writingBlockEnabled: json['writingBlockEnabled'] as bool? ?? true,
    promptAssemblyMetadata: json['promptAssemblyMetadata'] is Map
        ? Map<String, Object?>.from(json['promptAssemblyMetadata'] as Map)
        : null,
    toolDiscoveryStrategy: json['toolDiscoveryStrategy'] is String
        ? toolDiscoveryStrategyFromName(json['toolDiscoveryStrategy'] as String)
        : ToolDiscoveryStrategy.direct,
    deferredTools: {
      for (final name in json['deferredTools'] as List? ?? const [])
        if (name is String) name,
    },
    activatedDeferredTools: {
      for (final name in json['activatedDeferredTools'] as List? ?? const [])
        if (name is String) name,
    },
    capabilityIndexPrompt: json['capabilityIndexPrompt'] as String?,
    compatOverrides: json['compatOverrides'] == null
        ? null
        : OpenAiCompat.fromJson(
            json['compatOverrides'] as Map<String, dynamic>,
          ),
    toolSnapshots: [
      for (final t in json['toolSnapshots'] as List? ?? [])
        ToolSnapshot.fromJson(t as Map<String, dynamic>),
    ],
    skills: [
      for (final s in json['skills'] as List? ?? [])
        SkillSnapshot.fromJson(s as Map<String, dynamic>),
    ],
    mcpServers: [
      for (final s in json['mcpServers'] as List? ?? [])
        McpServerProfile.fromJson(s as Map<String, dynamic>),
    ],
    enabledTools: {
      for (final tool in json['enabledTools'] as List? ?? const [])
        tool as String,
    },
    toolPolicies: {
      for (final entry
          in (json['toolPolicies'] as Map<String, dynamic>? ?? const {})
              .entries)
        entry.key: toolPolicyFromName(entry.value as String?),
    },
    permissionRules: List.unmodifiable([
      for (final rule in json['permissionRules'] as List? ?? const [])
        ToolPermissionRule.fromJson(rule as Map<String, dynamic>),
    ]),
  );
}

/// 一次用户发送产生的运行；保存循环位置与计数，供中断后按已存状态恢复。
class AgentRun {
  const AgentRun({
    required this.id,
    required this.conversationId,
    required this.inputMessageId,
    required this.configuration,
    required this.createdAt,
    this.assistantId,
    this.parentRunId,
    this.agentId,
    this.parentToolCallId,
    this.currentMessageId,
    this.activeToolCallId,
    this.status = RunStatus.running,
    this.finishReason,
    this.turnCount = 0,
    this.modelAttemptCount = 0,
    this.maxTurns = defaultMaxTurns,
    this.finishedAt,
  });

  /// 默认不按轮数截断任务；0 表示没有轮次上限。
  static const defaultMaxTurns = 0;

  final String id;
  final String conversationId;
  final String? assistantId;

  /// 子代理运行归属的父运行 ID；顶层主运行为 null。
  final String? parentRunId;

  /// 子代理档案 ID（如 explore / research / worker）；主运行为 null。
  final String? agentId;

  /// 触发该子运行的父工具调用 ID（`delegate_task` 记录 ID）。
  final String? parentToolCallId;

  bool get isChildRun => parentRunId != null;

  /// 触发该运行的用户消息。
  final String inputMessageId;

  /// 当前分支末尾的消息。
  final String? currentMessageId;

  /// 正在等待确认或执行的工具调用。
  final String? activeToolCallId;

  final RunConfiguration configuration;
  final RunStatus status;
  final RunFinishReason? finishReason;
  final int turnCount;
  final int modelAttemptCount;

  /// 0 表示不限轮次；正数是本次运行明确指定的总轮次预算。
  final int maxTurns;

  final DateTime createdAt;
  final DateTime? finishedAt;

  AgentRun copyWith({
    String? currentMessageId,
    String? activeToolCallId,
    RunConfiguration? configuration,
    RunStatus? status,
    RunFinishReason? finishReason,
    int? turnCount,
    int? modelAttemptCount,
    DateTime? finishedAt,
    bool clearActiveToolCall = false,
  }) {
    return AgentRun(
      id: id,
      conversationId: conversationId,
      assistantId: assistantId,
      parentRunId: parentRunId,
      agentId: agentId,
      parentToolCallId: parentToolCallId,
      inputMessageId: inputMessageId,
      currentMessageId: currentMessageId ?? this.currentMessageId,
      activeToolCallId: clearActiveToolCall
          ? null
          : activeToolCallId ?? this.activeToolCallId,
      configuration: configuration ?? this.configuration,
      status: status ?? this.status,
      finishReason: finishReason ?? this.finishReason,
      turnCount: turnCount ?? this.turnCount,
      modelAttemptCount: modelAttemptCount ?? this.modelAttemptCount,
      maxTurns: maxTurns,
      createdAt: createdAt,
      finishedAt: finishedAt ?? this.finishedAt,
    );
  }
}
