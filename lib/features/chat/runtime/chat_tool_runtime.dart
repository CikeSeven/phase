import 'dart:async';
import 'dart:convert';

import '../../../core/error/failure.dart';
import '../../../data/datasources/local/settings_storage.dart';
import '../../../data/models/agent_run.dart';
import '../../../data/models/command_channel.dart';
import '../../../data/models/mcp_server_profile.dart';
import '../../../data/models/memory_entry.dart';
import '../../../data/models/permission_mode.dart';
import '../../../data/models/tool_permission.dart';
import '../../../data/models/skill_installation.dart';
import '../../../data/models/tool_call_record.dart';
import '../../../data/models/tool_policy.dart';
import '../../../data/models/tool_source.dart';
import '../../../data/models/workspace.dart';
import '../../../data/repositories/agent_run_repository.dart';
import '../../../data/repositories/assistant_repository.dart';
import '../../../data/repositories/conversation_repository.dart';
import '../../../data/repositories/mcp_server_repository.dart';
import '../../../data/repositories/memory_repository.dart';
import '../../../data/repositories/image_generation_repository.dart';
import '../../../data/repositories/media_generation_repository.dart';
import '../../../data/repositories/video_generation_repository.dart';
import '../../../data/repositories/skill_repository.dart';
import '../../../data/repositories/tool_call_repository.dart';
import '../../../data/repositories/workspace_repository.dart';
import '../../../data/repositories/web_search_repository.dart';
import '../../../data/models/web_search_settings.dart';
import '../../web_search/web_tools.dart';
import '../context/context_configuration.dart';
import '../context/read_history_tool.dart';
import '../chat_operation.dart';
import '../../commands/android_shell_tool.dart';
import '../../commands/command_channel_driver.dart';
import '../../execution/channel_driver.dart';
import '../../execution/execution_controller.dart';
import '../../execution/execution_api.g.dart';
import '../../execution/platform_tools.dart';
import '../../execution/shizuku_display_tool.dart';
import '../../execution/task_activity.dart';
import '../../execution/visual_tools.dart';
import '../../execution/wait_for_user_tool.dart';
import '../../image_generation/image_generation_tool.dart';
import '../../video_generation/video_generation_tool.dart';
import '../../mcp/mcp_connections.dart';
import '../../mcp/mcp_runtime.dart';
import '../../memory/memory_tools.dart';
import '../../skills/read_skill_tool.dart';
import '../../tools/tool.dart';
import '../../tools/tool_executor.dart';
import '../../tools/tool_permission_policy.dart';
import '../../tools/tool_presentation.dart';
import '../../tools/search_tools.dart';
import '../../workspace/install_tool.dart';
import '../../workspace/prepare_skill_tool.dart';
import '../../workspace/process_driver.dart';
import '../../workspace/shell_tool.dart';
import '../../workspace/workspace_files.dart';
import '../../workspace/workspace_search.dart';
import '../../tasks/command_task_controller.dart';
import '../../tasks/task_tools.dart';
import '../../../data/models/chat_request.dart';

const _environmentTools = {'shell', 'install_packages', 'grep', 'find'};

bool workspaceToolAvailable(String name, WorkspaceSnapshot? workspace) =>
    workspace?.linuxAvailable == true;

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
  });
  final ToolRegistry registry;
  final List<ToolSnapshot> snapshots;
  final Set<String> enabledTools;
  final Map<String, ToolPolicy> policies;
  final List<McpServerProfile> mcpServers;
  final WebSearchSettings? webSearch;
  final List<ToolPermissionRule> permissionRules;

  List<ToolDefinition> get definitions => [
    ...registry.definitionsFor(enabledTools, policies, includeDenied: true),
    for (final snapshot in snapshots)
      if (snapshot.source.kind == ToolSourceKind.mcp)
        SnapshotToolDefinition(snapshot),
  ]..sort((a, b) => a.name.compareTo(b.name));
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

  List<Tool> _agentTools({
    required String? assistantId,
    required MemoryScope scope,
    required String inputMessageId,
  }) => [
    ReadHistoryTool(conversations, calls),
    if (scope != MemoryScope.disabled)
      for (final write in [false, true])
        MemoryTool(
          repository: memories,
          assistants: assistants,
          assistantId: assistantId,
          scope: scope,
          sourceMessageId: inputMessageId,
          write: write,
        ),
  ];

  Future<ReadSkillTool?> _skillTool(
    List<SkillSnapshot> snapshots,
    String? assistantId,
    WorkspaceSnapshot? workspace,
  ) async {
    if (snapshots.isEmpty) return null;
    return ReadSkillTool(
      skills: snapshots,
      repository: await loadSkills(),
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
      ?await _generationTool(imageGeneration, ImageGenerationTool.new),
    if (names.contains(VideoGenerationTool.toolName))
      ?await _generationTool(videoGeneration, VideoGenerationTool.new),
  ];

  Future<ChatToolCatalog> catalog({
    required String? assistantId,
    required String inputMessageId,
    required MemoryScope memoryScope,
    required PermissionMode mode,
    required bool supportsTools,
    required bool supportsImages,
    required Set<String> mcpServerIds,
    required List<SkillSnapshot> skillSnapshots,
    required WorkspaceSnapshot? workspace,
    required List<CommandChannelSnapshot> channels,
  }) async {
    final webSettings = supportsTools ? web?.read() : null;
    final generationTools = supportsTools
        ? await _generationTools(const {
            ImageGenerationTool.toolName,
            VideoGenerationTool.toolName,
          })
        : const <Tool>[];
    final workspaces = workspace == null ? null : await loadWorkspaces();
    final skill = supportsTools
        ? await _skillTool(skillSnapshots, assistantId, workspace)
        : null;
    final registry = ToolRegistry([
      if (supportsTools)
        ..._agentTools(
          assistantId: assistantId,
          scope: memoryScope,
          inputMessageId: inputMessageId,
        ),
      if (supportsTools) ..._channelTools(channels, workspace: workspace),
      ...generationTools,
      if (webSettings != null) ...buildWebTools(web!, webSettings),
      for (final tool in builtIns.tools)
        if (tool is ShellTool)
          ShellTool(workspace: workspace)
        else if (tool is WorkspaceSearchTool)
          WorkspaceSearchTool(findFiles: tool.findFiles, workspace: workspace)
        else
          tool,
      ?skill,
      if (skill != null && workspace?.executable == true)
        PrepareSkillTool(skill, workspace!, WorkspaceFiles(workspaces!)),
    ]);
    final enabled = supportsTools
        ? {for (final tool in registry.tools) tool.name}
        : <String>{};
    enabled.removeWhere(
      (name) =>
          (_environmentTools.contains(name) &&
              !workspaceToolAvailable(name, workspace)) ||
          (!supportsImages &&
              (name == 'capture_screen' || virtualDisplayTools.contains(name))),
    );
    final entries = supportsTools && mcpServerIds.isNotEmpty
        ? await (await loadMcpServers()).list()
        : const <McpServerEntry>[];
    final snapshots = <ToolSnapshot>[
      for (final tool in registry.tools)
        if (enabled.contains(tool.name)) tool.snapshot,
      for (final entry in entries)
        if (mcpServerIds.contains(entry.profile.id) &&
            entry.profile.enabled &&
            !entry.profile.deleting)
          ...entry.tools,
    ];
    final fixedEnabled = {for (final snapshot in snapshots) snapshot.name};
    return ChatToolCatalog(
      permissionRules: settings.readToolPermissionRules(),
      webSearch: webSettings,
      registry: registry,
      snapshots: snapshots,
      enabledTools: fixedEnabled,
      policies: supportsTools
          ? {
              ...policiesForMode(mode, registry.tools),
              for (final snapshot in snapshots)
                if (snapshot.source.kind == ToolSourceKind.mcp)
                  snapshot.name: mode == PermissionMode.basic
                      ? ToolPolicy.ask
                      : ToolPolicy.allow,
            }
          : const {},
      mcpServers: [
        for (final entry in entries)
          if (snapshots.any(
            (tool) =>
                tool.source.kind == ToolSourceKind.mcp &&
                tool.source.id == entry.profile.id,
          ))
            entry.profile,
      ],
    );
  }

  Future<ChatToolRuntime> create({
    required AgentRun run,
    required ExecutionController execution,
    required RunCancellation cancellation,
    required Future<ToolDecision> Function(ToolConfirmationRequest) confirm,
    required Future<void> Function(ToolContext, String, RunCancellation)
    waitForUser,
    void Function(String runId, String toolCallId)? onConfirmationRelaxed,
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
    final mcp = config.mcpServers.isEmpty
        ? null
        : McpRunRuntime(
            run: run,
            repository: await loadMcpServers(),
            assistants: assistants,
            connections: connections(),
          );
    final binding = config.workspace;
    final workspaces = binding == null ? null : await loadWorkspaces();
    final files = workspaces == null ? null : WorkspaceFiles(workspaces);
    final skill = await _skillTool(config.skills, run.assistantId, binding);
    final commandDriver = config.commandChannels.isEmpty ? null : commands();
    if (commandDriver != null) {
      await commandDriver.setEnabled(settings.readCommandChannels().channels);
    }
    final processDriver = binding?.executable != true ? null : processes();
    final registry = ToolRegistry([
      if (config.supportsTools)
        ..._agentTools(
          assistantId: run.assistantId,
          scope: config.memoryScope,
          inputMessageId: run.inputMessageId,
        ),
      ..._channelTools(config.commandChannels, workspace: binding),
      for (final tool in generationTools)
        if (tool.source.definitionRevision == generationRevisions[tool.name])
          tool,
      if (web != null && config.webSearch != null)
        ...buildWebTools(web!, config.webSearch!),
      for (final tool in builtIns.tools)
        if (!_environmentTools.contains(tool.name))
          if (tool is WaitForUserTool)
            WaitForUserTool(waitForUser)
          else if (tool is TaskTool)
            TaskTool(tool.action, controller: tasks?.call())
          else
            tool,
      if (binding?.executable == true)
        ShellTool(
          workspace: binding,
          driver: processDriver,
          files: files,
          tasks: tasks?.call(),
        ),
      if (binding?.executable == true)
        for (final findFiles in [false, true])
          WorkspaceSearchTool(
            findFiles: findFiles,
            workspace: binding,
            search: WorkspaceSearch(binding!, processDriver),
          ),
      if (binding?.linuxAvailable == true)
        InstallTool(
          workspace: binding,
          repository: workspaces,
          driver: processDriver,
        ),
      if (binding?.executable == true && skill != null)
        PrepareSkillTool(skill, binding!, files!),
      ...?mcp?.tools(),
      ?skill,
    ]);
    final executor = ToolExecutor(
      permissionMode: config.mode,
      permissionRules: config.permissionRules,
      currentRules: settings.readToolPermissionRules,
      registry: registry,
      toolCalls: calls,
      runs: runs,
      onConfirmationRequired: confirm,
      onConfirmationRelaxed: onConfirmationRelaxed,
      onExecuting: (tool, arguments, callId) {
        if (cancellation.isCancelled) return;
        final toolTitle = ToolPresentation.toolLabel(tool.name);
        final label = tool.name == 'task_output'
            ? ((arguments['waitMs'] as num? ?? 0) > 0 ? '正在等待后台任务' : '后台任务完成')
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
      currentPolicy: (tool) async {
        if (tool is WebSearchTool &&
                !tool.repository.allowed(tool.settings, fetch: false) ||
            tool is WebFetchTool &&
                !tool.repository.allowed(tool.settings, fetch: true)) {
          return ToolPolicy.deny;
        }
        if ((tool is ShizukuDisplayTool || tool is AndroidShellTool) &&
            !settings.readCommandChannels().enabled(tool.channel)) {
          return ToolPolicy.deny;
        }
        if (tool is MemoryTool &&
            await tool.currentPolicy() == ToolPolicy.deny) {
          return ToolPolicy.deny;
        }
        if (tool is ReadSkillTool &&
            await tool.currentPolicy() == ToolPolicy.deny) {
          return ToolPolicy.deny;
        }
        if (tool is PrepareSkillTool &&
            await tool.currentPolicy() == ToolPolicy.deny) {
          return ToolPolicy.deny;
        }
        if (tool.source.kind != ToolSourceKind.mcp) {
          return ToolPolicy.allow;
        }
        await mcp!.checkAvailable(tool.snapshot);
        return mcp.currentPolicy(tool.snapshot);
      },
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
        if ((tool is ShellTool &&
                arguments['background'] != true &&
                arguments['yieldMs'] == null) ||
            tool is WorkspaceSearchTool) {
          await processDriver!.beginTask(
            run.id,
            tool is ShellTool ? '工作区命令' : '文件搜索',
          );
          await execution.showAvailablePanel(run.id);
        }
        if (tool.usesPlatform(arguments)) {
          await execution.ensureDeviceHost(
            run.id,
            deviceTask: tool.channel == ExecutionChannel.accessibility,
          );
        }
      },
    );
    return ChatToolRuntime(
      run,
      registry,
      executor,
      mcp,
      processDriver,
      workspaces,
      tasks?.call(),
    );
  }
}

/// 每次驱动独立持有连接、停止监听及执行器；批准不会跨驱动继承。
class ChatToolRuntime {
  ChatToolRuntime(
    this.run,
    this.registry,
    this.executor,
    this.mcp,
    this.processDriver,
    this.workspaces, [
    this.tasks,
  ]);
  final AgentRun run;
  final ToolRegistry registry;
  final ToolExecutor executor;
  final McpRunRuntime? mcp;
  final ProcessDriver? processDriver;
  final WorkspaceRepository? workspaces;
  final CommandTaskController? tasks;
  StreamSubscription<String>? _processStops;

  Future<String?> taskContext() async {
    final controller = tasks;
    if (controller == null ||
        !run.configuration.enabledTools.contains('task_list')) {
      return null;
    }
    await controller.initialize();
    final owned = controller.tasks
        .where((task) => task.conversationId == run.conversationId)
        .toList();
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

  List<ToolDefinition> get definitions => run.configuration.supportsTools
      ? registry.definitionsFor(
          run.configuration.enabledTools,
          run.configuration.toolPolicies,
          includeDenied: true,
        )
      : const [];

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
