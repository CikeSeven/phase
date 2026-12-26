import '../../../data/models/agent_run.dart';
import '../../../data/models/chat_message.dart';
import '../../../data/models/chat_request.dart';
import '../../../data/models/conversation_mode.dart';
import '../../../data/models/message_part.dart';
import '../../../data/models/permission_mode.dart';
import '../../../data/models/provider_profile.dart';
import '../../../data/models/tool_call_record.dart';
import '../../../data/models/tool_policy.dart';
import '../../../data/models/tool_source.dart';
import '../../../data/models/workspace.dart';
import '../../execution/platform_tools.dart';
import '../../generative_ui/engine/ui_prompt_spec.dart';
import '../../skills/read_skill_tool.dart';
import '../../workspace/workspace_files.dart';
import 'builtin_behavior_templates.dart';
import 'prompt_assembly.dart';
import 'awareness/context_awareness_models.dart';

/// 原生可编辑文案块的精简触发说明（仅启用时按需注入）。
const String writingBlockCorePrompt =
    '起草可独立使用的成稿（如 Issue、邮件、文章、回复）或用户要求可编辑时，可用 `<phase-draft id="..." title="..." kind="issue|email|article|reply|doc" revision="1">` 包裹纯净 Markdown 成稿，正文不混入额外说明。';

/// 有可用工具时注入 `tools` 分区的跨工具交付物呈现规则（本地/默认工作区）。
const String mediaPresentationGuideline =
    '工具过程默认折叠。若产出需要展示给用户的图片、视频或交付文件，请在最终回复中用 Markdown 呈现：'
    '图片与视频用 `![说明](相对路径或 attachment:<ID>)`，其他需打开的文件用 `[文件名](相对路径或 attachment:<ID>)`；'
    '仅用于内部排查的截图或临时文件无需贴出。';

/// 有可用工具且绑定 SSH 远程工作区时的交付物呈现规则（远端主机路径不可直接本地内嵌）。
const String remoteMediaPresentationGuideline =
    '工具过程默认折叠。若工具以附件形式产出需要展示给用户的图片或视频，请在最终回复中用 `![说明](attachment:<ID>)` 呈现；'
    '远端主机上的文件路径不可直接内嵌渲染。';

String contextSystemPrompt(RunConfiguration config) {
  final custom = config.systemPrompt.trim();
  if (custom.isNotEmpty) return custom;
  return BuiltinBehaviorTemplates.defaultPromptFor(config.conversationMode);
}

RuntimeContextPart permissionRuntimeContextPart(PermissionMode mode) =>
    RuntimeContextPart(
      section: 'permissions',
      text:
          '<phase_runtime_context section="permissions">\n'
          '${switch (mode) {
            PermissionMode.basic => '当前为审批模式：写入、编辑、命令及外部操作默认需用户确认。',
            PermissionMode.fullAccess => '当前为放行模式：已开放工具默认直接执行，仍遵守工具规则。',
          }}\n'
          '</phase_runtime_context>',
    );

/// 提取当前分支历史上已发布过的运行态分区名，区分「从未激活」与「曾经宣称现已停用」。
Set<String> emittedRuntimeSections(Iterable<ChatMessage> history) {
  final sections = <String>{};
  for (final message in history) {
    if (message.role != ChatRole.system) continue;
    for (final part in message.parts) {
      if (part is RuntimeContextPart) {
        sections.add(part.section);
      }
    }
  }
  return sections;
}

/// 动态状态分区独立发布；字面文本随消息落库，重开会话不重写旧提示词。
///
/// 遵循 D6 激进精简与状态撤权一致性：
/// - 从未激活的能力（无工具、空 Skills、未开虚拟屏、停用 UI/文案块、Chat 下空白默认工作区）直接省略，绝不落库空壳；
/// - 历史分支曾声明某分区可用、现已停用或切换模式撤权时，通过 [previouslyEmittedSections] 发出最小失效声明。
List<RuntimeContextPart> contextRuntimeParts(
  RunConfiguration config, {
  Set<String> previouslyEmittedSections = const {},
  String? capabilityIndexPrompt,
}) {
  final skills = [...config.skills]..sort((a, b) => a.id.compareTo(b.id));
  final hasTools = config.supportsTools && config.exposedTools.isNotEmpty;
  final effectiveCapabilityIndex =
      capabilityIndexPrompt ?? config.capabilityIndexPrompt;
  final parts = <RuntimeContextPart>[];

  RuntimeContextPart section(String name, String text) => RuntimeContextPart(
    section: name,
    text:
        '<phase_runtime_context section="$name">\n$text\n</phase_runtime_context>',
  );

  // 1. tools 分区
  if (hasTools) {
    final toolText = toolUsagePrompt(
      config,
      capabilityIndexPrompt: effectiveCapabilityIndex,
    );
    if (toolText.isNotEmpty) {
      parts.add(section('tools', toolText));
    } else if (previouslyEmittedSections.contains('tools')) {
      parts.add(section('tools', '已按当前对话模式精简工具说明，已授权工具按参数定义直接调用。'));
    }
  } else if (previouslyEmittedSections.contains('tools')) {
    parts.add(section('tools', '当前无可调用工具。'));
  }

  // 2. permissions 分区（仅当有工具可用，或此前声明过权限时发布）
  if (hasTools) {
    parts.add(permissionRuntimeContextPart(config.mode));
  } else if (previouslyEmittedSections.contains('permissions')) {
    parts.add(section('permissions', '当前无可调用工具。'));
  }

  // 3. environment 分区（省略空白/未激活噪音，仅发布实际生效的环境说明）
  final envText = _environmentRuntimePrompt(
    config,
    hasTools: hasTools,
    hadEnvironmentSection: previouslyEmittedSections.contains('environment'),
  );
  if (envText != null && envText.isNotEmpty) {
    parts.add(section('environment', envText));
  }

  // 4. skills 分区（空 Skills 从未发过直接省略；曾发过则补发停用声明）
  if (skills.isNotEmpty && hasTools) {
    parts.add(
      section(
        'skills',
        skillDiscoveryPrompt(
          skills,
          linuxAvailable: config.workspace?.executable == true,
        ),
      ),
    );
  } else if (previouslyEmittedSections.contains('skills')) {
    parts.add(section('skills', '当前已停用所有 Skill。'));
  }

  // 5. generative_ui 分区（常驻精简基础规范作为稳定前缀复用；仅当 read_ui_spec 已暴露时附带按需读取提示）
  if (config.generativeUiEnabled) {
    final hasSpecTool =
        hasTools && config.exposedTools.contains(ReadUiSpecTool.toolName);
    parts.add(
      section(
        'generative_ui',
        UiPromptSpec.corePromptFor(includeSpecToolHint: hasSpecTool),
      ),
    );
  } else if (previouslyEmittedSections.contains('generative_ui')) {
    parts.add(section('generative_ui', '当前已停用生成式 UI，仅以纯文本回答。'));
  }

  // 6. writing_block 分区（仅启用时常驻 1 句触发说明）
  if (config.writingBlockEnabled) {
    parts.add(section('writing_block', writingBlockCorePrompt));
  } else if (previouslyEmittedSections.contains('writing_block')) {
    parts.add(section('writing_block', '当前已停用可编辑文案块，直接以普通 Markdown 回答。'));
  }

  return parts;
}

String? _environmentRuntimePrompt(
  RunConfiguration config, {
  required bool hasTools,
  required bool hadEnvironmentSection,
}) {
  final isChat = config.conversationMode == ConversationMode.chat;
  final workspace = config.workspace;
  final hasExplicitWorkspace =
      workspace != null &&
      (config.projectId != null ||
          workspace.kind == WorkspaceKind.project ||
          workspace.sshProfileId != null ||
          workspace.workingDirectory != null ||
          workspace.storageMounts.isNotEmpty);

  final chunks = <String>[];
  final exposedTools = config.exposedTools;
  if (hasTools) {
    // Chat 模式下，未绑定项目/自定义目录/SSH/挂载的默认空白工作区省略长段环境说明，降低闲聊噪音。
    if (workspace != null && (!isChat || hasExplicitWorkspace)) {
      chunks.add(workspacePrompt(workspace));
    }
    final androidShell = _androidShellContext(config, exposedTools);
    if (androidShell.isNotEmpty) {
      chunks.add(androidShell);
    }
    if (exposedTools.contains('root_display')) {
      chunks.add('已启用 Root 虚拟屏控制（root_display，可在独立虚拟屏操作，与主屏应用操作共存）。');
    } else if (exposedTools.contains('shizuku_display')) {
      chunks.add('已启用 Shizuku 虚拟屏控制（shizuku_display，可在独立虚拟屏操作，与主屏应用操作共存）。');
    }
    final hasAppOps = exposedTools.any(applicationOperationTools.contains);
    final hasVirtualDisplay = exposedTools.any(virtualDisplayTools.contains);
    if (!isChat || hasAppOps || hasVirtualDisplay) {
      final scopeNote = executionScopePrompt(
        config.executionScope,
        toolExecution: hasTools && !isChat,
        applicationOperations: hasAppOps,
        virtualDisplay: hasVirtualDisplay,
      ).trim();
      if (scopeNote.isNotEmpty) {
        chunks.add(scopeNote);
      }
    }
  }
  if (chunks.isNotEmpty) return chunks.join('\n');
  if (hadEnvironmentSection) {
    return '当前无额外工作区或设备执行环境说明。';
  }
  return null;
}

String _androidShellContext(RunConfiguration config, Set<String> exposedTools) {
  if (!exposedTools.contains('android_shell')) return '';
  final channel = config.commandChannels.firstOrNull;
  final identity = switch (channel?.channel) {
    ExecutionChannel.root => 'Root（UID 0）',
    ExecutionChannel.shizuku => 'Shizuku（UID ${channel!.uid}）',
    _ => '普通应用权限',
  };
  final hostCwd = config.workspace?.workingDirectory;
  final cwdNote = hostCwd != null && hostCwd.startsWith('/storage/')
      ? '默认工作目录：$hostCwd。'
      : '';
  return 'Android 宿主机命令（android_shell）当前通道：$identity。$cwdNote';
}

/// 生成 `tools` 运行态说明：
/// - Chat 模式（D6）：不重复抄写几十条已在 `ChatRequest.tools` 存在的 `promptSnippet`，
///   只保留必要跨工具规则与统一发现能力索引；
/// - Agent 模式：保留已启用工具的精简摘要与必要使用规则。
String toolUsagePrompt(
  RunConfiguration config, {
  String? capabilityIndexPrompt,
}) {
  final exposed = config.exposedTools;
  if (exposed.isEmpty) return '';
  final tools = [
    for (final tool in config.toolSnapshots)
      if (exposed.contains(tool.name)) tool,
  ]..sort((a, b) => a.name.compareTo(b.name));
  final guidelines = {for (final tool in tools) ...tool.promptGuidelines};
  final indexLine =
      (capabilityIndexPrompt ?? config.capabilityIndexPrompt)?.trim() ?? '';
  final mediaGuideline = config.workspace?.isRemote == true
      ? remoteMediaPresentationGuideline
      : mediaPresentationGuideline;

  if (config.conversationMode == ConversationMode.chat) {
    final chatGuidelines = <String>[
      mediaGuideline,
      for (final g in guidelines)
        if (_isEssentialChatGuideline(g)) g,
    ];
    final lines = <String>[
      if (indexLine.isNotEmpty) indexLine,
      '使用规则：',
      for (final guideline in chatGuidelines) '- $guideline',
    ];
    return lines.join('\n');
  }

  final snippets = [
    for (final tool in tools)
      if (tool.promptSnippet case final snippet?) '- ${tool.name}: $snippet',
  ];
  final allGuidelines = <String>[mediaGuideline, ...guidelines];
  final lines = <String>[
    if (snippets.isNotEmpty) '可用工具：',
    ...snippets,
    if (indexLine.isNotEmpty) snippets.isNotEmpty ? '\n$indexLine' : indexLine,
    if (snippets.isNotEmpty || indexLine.isNotEmpty) '\n使用规则：' else '使用规则：',
    for (final guideline in allGuidelines) '- $guideline',
  ];
  return lines.join('\n');
}

bool _isEssentialChatGuideline(String guideline) =>
    guideline.contains('Markdown 链接') ||
    guideline.contains('attachment:') ||
    guideline.contains('read_ui_spec') ||
    guideline.contains('tool_search') ||
    guideline.contains('mcp_call');

/// 空闲预览只投影尚未发送的状态；真正请求前才在分支末尾持久化。
List<ResolvedMessage> previewRuntimeContext(
  List<ResolvedMessage> messages,
  List<ChatMessage> history,
  RunConfiguration configuration, {
  String? capabilityIndexPrompt,
}) {
  final emitted = emittedRuntimeSections(history);
  final changed = RuntimeContextPart.changes(
    history.where((m) => m.role == ChatRole.system).expand((m) => m.parts),
    contextRuntimeParts(
      configuration,
      previouslyEmittedSections: emitted,
      capabilityIndexPrompt: capabilityIndexPrompt,
    ),
  );
  return [
    ...messages,
    if (changed.isNotEmpty)
      ResolvedMessage(
        role: ChatRole.system,
        runtimeContextSections: {for (final part in changed) part.section},
        parts: [for (final part in changed) ResolvedText(part.text)],
      ),
  ];
}

/// 手动整理/空闲测量的独立配置，不伪造 AgentRun。
class PreparedContext {
  const PreparedContext({
    required this.conversationId,
    required this.branchHeadId,
    required this.profile,
    required this.configuration,
    required this.request,
    required this.protectedIds,
    required this.reloadMessages,
    this.reloadRequest,
    this.authorizationFingerprint,
    this.assistantId,
    this.isTemporarySession = false,
    this.assembledPrompt,
    this.personalizationDiagnostics,
  });
  final String conversationId;
  final String branchHeadId;
  final ProviderProfile profile;
  final RunConfiguration configuration;
  final ChatRequest request;
  final Set<String> protectedIds;
  final Future<List<ResolvedMessage>> Function() reloadMessages;
  final Future<
    ({
      ChatRequest request,
      String? authorizationFingerprint,
      String branchHeadId,
    })?
  >
  Function()?
  reloadRequest;
  final String? authorizationFingerprint;
  final String? assistantId;
  final bool isTemporarySession;

  /// 只读预览阶段装配的稳定系统提示词与模块追踪，供 `previewNextTurn` 复用。
  final AssembledSystemPrompt? assembledPrompt;
  final ContextAssemblyDiagnostics? personalizationDiagnostics;

  bool get canReadHistory => request.tools.any((t) => t.name == 'read_history');
}

/// 只用于规划负载，不能执行；运行仍由 ToolRegistry 注册真实工具。
class SnapshotToolDefinition implements ToolDefinition {
  const SnapshotToolDefinition(this.snapshot);
  final ToolSnapshot snapshot;
  @override
  String get name => snapshot.name;
  @override
  String get description => snapshot.description;
  @override
  Map<String, dynamic> get inputSchema => snapshot.inputSchema;
  @override
  Set<String> get requiredCapabilities => const {};
  @override
  ToolPolicy get defaultPolicy => snapshot.source.kind == ToolSourceKind.mcp
      ? ToolPolicy.ask
      : ToolPolicy.allow;
  @override
  String describeAction(Map<String, dynamic> arguments) => name;
}
