import 'dart:async';
import 'dart:convert';

import '../../core/error/failure.dart';
import '../../core/utils/id.dart';
import '../../data/datasources/local/secure_key_storage.dart';
import '../../data/datasources/local/settings_storage.dart';
import '../../data/models/agent_run.dart';
import '../../data/models/api_protocol.dart';
import '../../data/models/model_catalog.dart';
import '../../data/models/model_routing.dart';
import '../../data/models/model_selection.dart' as model;
import '../../data/models/permission_mode.dart';
import '../../data/models/provider_gateway.dart';
import '../../data/models/provider_profile.dart';
import '../../data/models/tool_call_record.dart';
import '../../data/models/tool_policy.dart';
import '../../data/repositories/agent_run_repository.dart';
import '../../data/repositories/model_request_repository.dart';
import '../../data/repositories/provider_credential_resolver.dart';
import '../../data/repositories/provider_profile_repository.dart';
import '../../data/repositories/tool_call_repository.dart';
import '../../providers/ai_provider.dart';
import '../browser/browser_tool.dart';
import '../chat/chat_model_selection.dart';
import '../execution/execution_controller.dart';
import '../tools/agent_loop.dart';
import '../tools/file_tools.dart';
import '../tools/search_tools.dart';
import '../tools/tool.dart';
import '../tools/tool_executor.dart';
import '../tools/video_read_tools.dart';
import '../web_search/native_web_search_tools.dart';
import '../workspace/process_driver.dart';
import '../workspace/shell_tool.dart';
import 'subagent_definition.dart';
import 'subagent_live_tracker.dart';
import 'subagent_loop_host.dart';

/// 单次子代理委派入参。
class SubAgentTaskRequest {
  const SubAgentTaskRequest({
    required this.description,
    required this.task,
    required this.profile,
    this.context,
    this.requestedMaxTurns,
  });

  final String description;
  final String task;
  final SubAgentProfile profile;
  final String? context;
  final int? requestedMaxTurns;
}

/// 单次子代理委派的结构化结果（同时序列化为回执 JSON 供父模型与巧月面板消费）。
class SubAgentTaskResult {
  const SubAgentTaskResult({
    required this.status,
    required this.profile,
    required this.description,
    required this.childRunId,
    required this.modelProfileId,
    required this.modelProfileName,
    required this.modelId,
    required this.turns,
    required this.maxTurns,
    required this.toolCount,
    required this.failedToolCount,
    required this.durationMs,
    required this.summary,
    required this.steps,
    required this.artifacts,
    this.usage,
    this.error,
    this.reason,
    this.summaryArtifactId,
  });

  /// `completed` | `partial` | `cancelled` | `failed`
  final String status;
  final SubAgentProfile profile;
  final String description;
  final String childRunId;
  final String modelProfileId;
  final String modelProfileName;
  final String modelId;
  final int turns;
  final int maxTurns;
  final int toolCount;
  final int failedToolCount;
  final int durationMs;
  final String summary;
  final List<SubAgentStepDigest> steps;
  final List<String> artifacts;
  final Map<String, dynamic>? usage;
  final String? error;
  final String? reason;
  final String? summaryArtifactId;

  bool get isFailure => status == 'failed';

  Map<String, dynamic> toReceiptJson() => {
    'status': status,
    'profile': profile.id,
    'description': description,
    'childRunId': childRunId,
    'model': {
      'profileId': modelProfileId,
      'profileName': modelProfileName,
      'modelId': modelId,
    },
    'turns': turns,
    'maxTurns': maxTurns,
    'toolCount': toolCount,
    'failedToolCount': failedToolCount,
    'durationMs': durationMs,
    'summary': summary,
    'steps': [for (final s in steps) s.toJson()],
    if (artifacts.isNotEmpty) 'artifacts': artifacts,
    if (summaryArtifactId != null) 'summaryArtifactId': summaryArtifactId,
    if (usage != null) 'usage': usage,
    if (error != null && error!.isNotEmpty) 'error': error,
    if (reason != null && reason!.isNotEmpty) 'reason': reason,
  };
}

/// 单父运行内的子代理编排器：
/// - 保证同一父运行最多同时活跃一个子运行（拒绝嵌套或并发重入）；
/// - 复用父工作区租约与工具实例（绝不二次抢占独占工作区锁）；
/// - 同步父运行时权限模式变更与取消信号，并在收尾时保证子资源全部释放。
class SubAgentRunner {
  SubAgentRunner({
    required this.parentRun,
    required this.parentSelection,
    required this.parentTools,
    required this.parentCurrentPolicy,
    required this.execution,
    required this.runs,
    required this.calls,
    required this.requests,
    required this.settings,
    required this.profiles,
    required this.keys,
    required this.buildProvider,
    this.modelCatalog,
    this.loadModelCatalog,
    this.credentials,
    this.processDriver,
    this.liveTracker,
    this.onConfirmationRelaxed,
  }) : _livePermissionMode = parentRun.configuration.mode,
       _liveParentPolicies = Map<String, ToolPolicy>.of(
         parentRun.configuration.toolPolicies,
       );

  static const _spillSummaryThresholdChars = 12000;
  static const _spillExcerptChars = 6000;

  AgentRun parentRun;
  final ChatModelSelection parentSelection;
  final List<Tool> Function() parentTools;
  final Future<ToolPolicy> Function(Tool tool, Map<String, dynamic> arguments)
  parentCurrentPolicy;
  final ExecutionController execution;
  final AgentRunRepository runs;
  final ToolCallRepository calls;
  final ModelRequestRepository requests;
  final SettingsStorage settings;
  final ProviderProfileRepository profiles;
  final SecureKeyStorage keys;
  final ProviderCredentialResolver? credentials;
  final AiProvider Function(ProviderProfile, String) buildProvider;
  final ModelCatalog? modelCatalog;
  final Future<ModelCatalog> Function()? loadModelCatalog;
  final ProcessDriver? processDriver;
  final SubAgentLiveTracker? liveTracker;
  final void Function(String runId, String toolCallId)? onConfirmationRelaxed;

  PermissionMode _livePermissionMode;
  Map<String, ToolPolicy> _liveParentPolicies;
  bool _running = false;
  String? _activeChildRunId;
  ToolExecutor? _activeChildExecutor;
  RunCancellation? _activeChildCancellation;

  /// 父运行状态推进或热刷新扩展后更新快照。
  void syncParentRun(AgentRun updated) {
    parentRun = updated;
    _livePermissionMode = updated.configuration.mode;
    _liveParentPolicies = Map<String, ToolPolicy>.of(
      updated.configuration.toolPolicies,
    );
  }

  /// 父运行中途切换「审批 ↔ 放行」时，同步传导至当前活跃子执行器与子运行记录。
  Future<void> onParentPermissionModeChanged(
    PermissionMode mode, {
    Map<String, ToolPolicy>? parentPolicies,
  }) async {
    _livePermissionMode = mode;
    if (parentPolicies != null) {
      _liveParentPolicies = Map<String, ToolPolicy>.of(parentPolicies);
    }
    final childExecutor = _activeChildExecutor;
    final childRunId = _activeChildRunId;
    if (childExecutor != null) {
      childExecutor.updatePermissionModeSync(mode);
      await childExecutor.setPermissionMode(mode);
    }
    if (childRunId != null) {
      await runs.updatePermissionMode(childRunId, mode);
    }
  }

  /// 父任务停止时级联取消当前活跃子运行。
  void cancelActiveChild() {
    final childId = _activeChildRunId;
    _activeChildCancellation?.cancel();
    if (childId != null) {
      execution.stopRun(childId);
    }
  }

  Future<SubAgentTaskResult> run({
    required SubAgentTaskRequest request,
    required ToolContext parentContext,
    required RunCancellation parentCancellation,
    ToolProgress? onProgress,
  }) async {
    final startedAt = DateTime.now();
    if (_running || _activeChildRunId != null) {
      throw const OperationFailure('当前已有正在执行的子任务，单次运行最多同时运行一个子代理。');
    }
    _running = true;
    String? childRunId;
    var childRunCreated = false;
    var executionStarted = false;
    var liveTrackerStarted = false;
    var terminalStage = '已完成';
    try {
      // 1. 预算校验：0 表示不限；同时受用户安全阀、调用方指定上限与父任务剩余总轮次共同约束。
      final routing = settings.readModelRouting();
      var effectiveMaxTurns = routing.subagentDefaultMaxTurns;
      if (request.requestedMaxTurns != null) {
        final requested = request.requestedMaxTurns!.clamp(
          2,
          ModelRoutingConfig.maxSubagentMaxTurns,
        );
        effectiveMaxTurns = effectiveMaxTurns == 0
            ? requested
            : (requested < effectiveMaxTurns ? requested : effectiveMaxTurns);
      }
      if (parentRun.maxTurns > 0) {
        final remaining = parentRun.maxTurns - parentRun.turnCount;
        if (remaining <= 0) {
          throw const OperationFailure('父任务轮次预算已耗尽，无法继续委派子任务。');
        }
        if (effectiveMaxTurns == 0 || effectiveMaxTurns > remaining) {
          effectiveMaxTurns = remaining;
        }
      }

      // 2. 子代理模型解析：严格按配置解析并重算能力，失效时明确失败，不隐式降级。
      final allProfiles = await profiles.listProfiles();
      final catalog =
          modelCatalog ??
          (loadModelCatalog != null
              ? await loadModelCatalog!()
              : ModelCatalog.empty);
      final resolvedRole = resolveModelRole(
        role: ModelRoutingRole.subagent,
        routing: routing,
        profiles: allProfiles,
        mainSelection: parentSelection,
        catalog: catalog,
      );
      if (resolvedRole.isUnavailable || resolvedRole.selection == null) {
        throw OperationFailure(
          '子代理指定模型不可用（${resolvedRole.unavailableReason ?? '配置已失效'}），'
          '请在「设置 › 模型路由」重新选择或恢复跟随主模型。',
        );
      }
      final childSelection = resolvedRole.selection!;
      final childModelConfig = childSelection.profile.models
          .where((m) => m.id == childSelection.model)
          .firstOrNull;
      final childLimits = resolveContextLimits(
        presetId: childSelection.profile.presetId,
        modelId: childSelection.model,
        userContextWindow: childModelConfig?.contextWindow,
        userMaxOutputTokens: childModelConfig?.maxOutputTokens,
        catalog: catalog,
      );

      // 3. 工具与权限单调交集：基于父运行时工具池过滤，禁止嵌套委派与越权。
      final parentConfig = parentRun.configuration;
      final childNativeSearch = resolveNativeSearch(
        protocol: childSelection.profile.protocol,
        presetId: childSelection.profile.presetId,
        baseUrl: childSelection.profile.baseUrl,
        config: childSelection.profile.gatewayConfig.nativeSearch,
      );
      final childUsesInTurnNativeSearch =
          childNativeSearch?.isInTurnServerSearch == true;
      final childUsesMoonshotSearch =
          childNativeSearch?.usesClientPassthroughTool == true &&
          childSelection.supportsTools;
      final intersectedNames = intersectSubagentTools(
        profile: request.profile,
        parentEnabledTools: parentConfig.enabledTools,
        parentExposedTools: parentConfig.exposedTools,
        childSupportsTools: childSelection.supportsTools,
        childSupportsImages: childSelection.supportsImages,
      );
      final childToolList = <Tool>[];
      for (final tool in parentTools()) {
        if (!intersectedNames.contains(tool.name)) continue;
        if ((childUsesInTurnNativeSearch || childUsesMoonshotSearch) &&
            tool.name == 'web_search') {
          continue;
        }
        if (tool is ShellTool) {
          // 子代理命令禁止脱离父运行转入后台自动续答任务队列。
          childToolList.add(
            ShellTool(
              workspace: tool.workspace,
              driver: tool.driver,
              files: tool.files,
              tasks: null,
              ssh: tool.ssh,
            ),
          );
        } else if (tool is BrowserTool) {
          childToolList.add(
            BrowserTool(
              tool.driver,
              supportsImages: childSelection.supportsImages,
              observer: tool.observer,
            ),
          );
        } else if (tool is ReadFileTool) {
          childToolList.add(
            ReadFileTool(
              supportsAudio: childSelection.supportsAudio,
              supportsVideo: childSelection.supportsVideo,
              protocol: childSelection.profile.protocol,
            ),
          );
        } else {
          childToolList.add(tool);
        }
      }
      if (childUsesMoonshotSearch &&
          !childToolList.any(
            (t) => t.name == MoonshotBuiltinWebSearchTool.toolName,
          )) {
        childToolList.add(const MoonshotBuiltinWebSearchTool());
      }
      if (childSelection.supportsTools &&
          childSelection.supportsVideo &&
          childSelection.profile.protocol == ApiProtocol.openaiResponses) {
        if (!childToolList.any((t) => t is VideoMetadataTool)) {
          childToolList.add(const VideoMetadataTool());
        }
        if (!childToolList.any((t) => t is VideoReadTool)) {
          childToolList.add(const VideoReadTool());
        }
      }
      final hostNativeSearch =
          (childUsesInTurnNativeSearch || childUsesMoonshotSearch)
          ? childNativeSearch
          : null;
      final childRegistry = ToolRegistry(childToolList);
      final childEnabledTools = {for (final tool in childToolList) tool.name};
      final childPolicies = intersectSubagentPolicies(
        profile: request.profile,
        childTools: childToolList,
        parentPolicies: _liveParentPolicies,
        mode: _livePermissionMode,
      );

      // 4. 创建并持久化子 AgentRun，登记 ExecutionController 与父取消联动。
      final runId = generateId();
      childRunId = runId;
      final childCancellation = RunCancellation();
      _activeChildRunId = runId;
      _activeChildCancellation = childCancellation;

      final systemPrompt = buildSubagentSystemPrompt(
        profile: request.profile,
        workspacePath: parentContext.workspaceDirectory,
        hasTools: childEnabledTools.isNotEmpty,
        maxTurns: effectiveMaxTurns,
      );
      final initialPrompt = _composeInitialUserPrompt(request);

      final childConfig = RunConfiguration(
        mode: _livePermissionMode,
        contextWindow: childLimits.contextWindow,
        contextWindowSource: childLimits.source.name,
        catalogMaxOutputTokens: childLimits.catalogMaxOutputTokens,
        memoryScope: parentConfig.memoryScope,
        connection: RunConnection(
          profileId: childSelection.profile.id,
          protocol: childSelection.profile.protocol.name,
          baseUrl: childSelection.profile.baseUrl,
          requiresKey: childSelection.profile.requiresKey,
          presetId: childSelection.profile.presetId,
          gatewayConfig: childSelection.profile.gatewayConfig,
        ),
        modelSelection: model.ModelSelection(
          profileId: childSelection.profile.id,
          modelId: childSelection.model,
          reasoningEffort: childSelection.effort,
          temperature: childModelConfig?.temperature,
          topP: childModelConfig?.topP,
          maxOutputTokens: childModelConfig?.maxOutputTokens,
          extraBody: childModelConfig?.extraBody,
        ),
        systemPrompt: systemPrompt,
        toolSnapshots: [for (final tool in childToolList) tool.snapshot],
        skills: parentConfig.skills,
        workspace: parentConfig.workspace,
        commandChannels: parentConfig.commandChannels,
        mcpServers: parentConfig.mcpServers,
        executionScope: parentConfig.executionScope,
        webSearch: parentConfig.webSearch,
        enabledTools: childEnabledTools,
        toolPolicies: childPolicies,
        permissionRules: parentConfig.permissionRules,
        supportsReasoning: childSelection.supportsReasoning,
        supportedReasoningEfforts: childSelection.supportedReasoningEfforts,
        supportsImages: childSelection.supportsImages,
        supportsAudio: childSelection.supportsAudio,
        supportsVideo: childSelection.supportsVideo,
        supportsTools: childSelection.supportsTools,
        compatOverrides: childSelection.profile.compatOverrides,
      );

      final childRun = await runs.create(
        AgentRun(
          id: runId,
          conversationId: parentRun.conversationId,
          assistantId: parentRun.assistantId,
          parentRunId: parentRun.id,
          agentId: request.profile.id,
          parentToolCallId: parentContext.toolCallId,
          inputMessageId: 'subagent/$runId/input',
          configuration: childConfig,
          maxTurns: effectiveMaxTurns,
          createdAt: startedAt,
        ),
      );
      childRunCreated = true;

      final childExecutor = ToolExecutor(
        permissionMode: _livePermissionMode,
        permissionRules: parentConfig.permissionRules,
        currentRules: settings.readToolPermissionRules,
        registry: childRegistry,
        toolCalls: calls,
        runs: runs,
        onConfirmationRequired: (confirmRequest) =>
            execution.confirm(confirmRequest, childCancellation),
        onConfirmationRelaxed: onConfirmationRelaxed,
        currentPolicy: (tool, arguments) async {
          final liveParent = await parentCurrentPolicy(tool, arguments);
          if (liveParent == ToolPolicy.deny) return ToolPolicy.deny;
          final liveParentSnap =
              _liveParentPolicies[tool.policyKey] ?? ToolPolicy.allow;
          if (liveParentSnap == ToolPolicy.deny) return ToolPolicy.deny;
          return stricterToolPolicy(liveParent, liveParentSnap);
        },
        prepareChannel: (tool, arguments) async {
          if (parentConfig.workspace?.isRemote != true &&
              ((tool is ShellTool &&
                      arguments['background'] != true &&
                      arguments['yieldMs'] == null) ||
                  tool is WorkspaceSearchTool)) {
            await processDriver?.beginTask(
              runId,
              tool is ShellTool ? '子任务命令' : '子任务搜索',
            );
          }
          if (tool.usesPlatform(arguments)) {
            await execution.ensureDeviceHost(
              runId,
              deviceTask: tool.channel == ExecutionChannel.accessibility,
            );
          }
        },
      );
      _activeChildExecutor = childExecutor;

      execution.beginRun(
        runId,
        parentRunId: parentRun.id,
        stop: childCancellation.cancel,
        scope: parentConfig.executionScope,
        taskTitle: request.description,
      );
      executionStarted = true;
      if (parentCancellation.isCancelled) {
        childCancellation.cancel();
      }
      unawaited(
        parentCancellation.whenCancelled.then((_) {
          childCancellation.cancel();
          execution.stopRun(runId);
        }),
      );

      liveTracker?.start(
        parentToolCallId: parentContext.toolCallId,
        parentRunId: parentRun.id,
        childRunId: runId,
        profile: request.profile,
        description: request.description,
        modelLabel: childModelConfig?.label ?? childSelection.model,
        profileName: childSelection.profile.name,
        maxTurns: effectiveMaxTurns,
      );
      liveTrackerStarted = true;

      final host = SubAgentLoopHost(
        parentToolCallId: parentContext.toolCallId,
        childRun: childRun,
        profile: request.profile,
        selection: childSelection,
        systemPrompt: systemPrompt,
        initialUserPrompt: initialPrompt,
        registry: childRegistry,
        executor: childExecutor,
        enabledTools: childEnabledTools,
        toolPolicies: childPolicies,
        parentContext: parentContext,
        cancellation: childCancellation,
        runs: runs,
        requests: requests,
        credentials: credentials ?? ProviderCredentialResolver(keys),
        buildProvider: buildProvider,
        maxTurns: effectiveMaxTurns,
        temperature: childModelConfig?.temperature,
        topP: childModelConfig?.topP,
        maxOutputTokens: childModelConfig?.maxOutputTokens,
        extraBody: childModelConfig?.extraBody,
        nativeSearch: hostNativeSearch,
        liveTracker: liveTracker,
        onProgress: onProgress,
      );

      await AgentLoop(
        host,
        maxTurns: effectiveMaxTurns == 0 ? null : effectiveMaxTurns,
      ).run();
      await host.runForcedWrapUpIfNeeded();

      final elapsedMs = DateTime.now().difference(startedAt).inMilliseconds;
      var summaryText = host.lastAssistantText.trim();
      String? summaryArtifactId;
      if (summaryText.length > _spillSummaryThresholdChars) {
        try {
          final saved = await parentContext.storage.registerBytes(
            conversationId: childRun.conversationId,
            name: 'subagent_${request.profile.id}_report.md',
            mimeType: 'text/markdown',
            bytes: utf8.encode(summaryText),
          );
          summaryArtifactId = saved.id;
          if (!host.collectedArtifacts.contains(saved.id)) {
            host.collectedArtifacts.add(saved.id);
          }
          summaryText =
              '${summaryText.substring(0, _spillExcerptChars)}\n\n'
              '…（完整汇报已保存为产物 ${saved.name}，可使用 read_file 查看）';
        } on Object {
          summaryText = '${summaryText.substring(0, _spillExcerptChars)}…';
        }
      }

      final String status;
      final RunStatus runStatus;
      final RunFinishReason finishReason;
      if (childCancellation.isCancelled ||
          host.loopFinishReason == AgentFinishReason.cancelled) {
        status = 'cancelled';
        terminalStage = '已取消';
        runStatus = RunStatus.stopped;
        finishReason = RunFinishReason.cancelled;
        if (summaryText.isEmpty) {
          summaryText = host.toolCount > 0
              ? '子任务在执行 ${host.toolCount} 步工具后被取消。'
              : '子任务已取消，未产出结论。';
        }
      } else if (host.terminalError != null) {
        status = host.toolCount > 0 || summaryText.isNotEmpty
            ? 'partial'
            : 'failed';
        terminalStage = '已失败';
        runStatus = RunStatus.failed;
        finishReason = RunFinishReason.modelError;
        if (summaryText.isEmpty) {
          summaryText = '子任务执行中断：${host.terminalError}';
        }
      } else if (host.loopFinishReason == AgentFinishReason.turnLimit) {
        status = 'partial';
        terminalStage = '达到轮次上限';
        runStatus = RunStatus.completed;
        finishReason = RunFinishReason.turnLimit;
        if (summaryText.isEmpty) {
          summaryText = '子任务已达 $effectiveMaxTurns 轮上限，以上步骤记录保留可供参考。';
        }
      } else {
        status = 'completed';
        terminalStage = '已完成';
        runStatus = RunStatus.completed;
        finishReason = RunFinishReason.completed;
        if (summaryText.isEmpty) {
          summaryText = host.toolCount > 0
              ? '子任务已完成 ${host.toolCount} 步操作，未附带额外文字说明。'
              : '子任务已完成。';
        }
      }

      await runs.finish(runId, status: runStatus, finishReason: finishReason);

      return SubAgentTaskResult(
        status: status,
        profile: request.profile,
        description: request.description,
        childRunId: runId,
        modelProfileId: childSelection.profile.id,
        modelProfileName: childSelection.profile.name,
        modelId: childSelection.model,
        turns: host.turns,
        maxTurns: effectiveMaxTurns,
        toolCount: host.toolCount,
        failedToolCount: host.failedToolCount,
        durationMs: elapsedMs,
        summary: summaryText,
        steps: List<SubAgentStepDigest>.unmodifiable(host.steps),
        artifacts: List<String>.unmodifiable(host.collectedArtifacts),
        usage: host.usageSummary,
        error: host.terminalError,
        reason: host.terminalReason,
        summaryArtifactId: summaryArtifactId,
      );
    } on Object {
      terminalStage = '已失败';
      if (childRunCreated && childRunId != null) {
        try {
          await runs.finish(
            childRunId,
            status: RunStatus.failed,
            finishReason: RunFinishReason.executionError,
          );
        } on Object {
          // 清理阶段不覆盖原始异常。
        }
      }
      rethrow;
    } finally {
      if (childRunId != null) {
        try {
          await processDriver?.endTask(childRunId);
        } on Object {
          // 独立清理。
        }
        if (executionStarted) {
          try {
            await execution.endRun(childRunId);
          } on Object {
            // 独立清理。
          }
        }
      }
      if (liveTrackerStarted) {
        liveTracker?.finish(parentContext.toolCallId, stage: terminalStage);
      }
      if (childRunId == null || _activeChildRunId == childRunId) {
        _activeChildRunId = null;
        _activeChildExecutor = null;
        _activeChildCancellation = null;
      }
      _running = false;
    }
  }

  static String _composeInitialUserPrompt(SubAgentTaskRequest request) {
    final buffer = StringBuffer()
      ..writeln('## 任务目标')
      ..writeln(request.task.trim());
    final context = request.context?.trim();
    if (context != null && context.isNotEmpty) {
      buffer
        ..writeln()
        ..writeln('## 补充背景与约束')
        ..writeln(context);
    }
    return buffer.toString().trimRight();
  }
}
