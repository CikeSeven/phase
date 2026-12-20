import '../../../data/models/permission_mode.dart';
import '../../../data/models/tool_policy.dart';
import '../../../data/models/tool_permission.dart';
import '../../../data/models/tool_source.dart';
import '../browser/browser_tool.dart';
import '../chat/context/cross_conversation_tools.dart';
import '../chat/context/read_history_tool.dart';
import '../generative_ui/engine/ui_prompt_spec.dart';
import '../commands/android_shell_tool.dart';
import '../execution/platform_tools.dart';
import '../execution/shizuku_display_tool.dart';
import '../execution/visual_tools.dart';
import '../execution/wait_for_user_tool.dart';
import '../image_generation/image_generation_tool.dart';
import '../mcp/manage_mcp_tool.dart';
import '../mcp/mcp_proxy_tools.dart';
import '../memory/memory_tools.dart';
import '../skills/manage_skill_tool.dart';
import '../skills/read_skill_tool.dart';
import '../subagent/delegate_task_tool.dart';
import '../tasks/task_tools.dart';
import '../video_generation/video_generation_tool.dart';
import '../web_search/web_tools.dart';
import '../workspace/install_tool.dart';
import '../workspace/shell_tool.dart';
import 'ask_question_tool.dart';
import 'file_tools.dart';
import 'http_tool.dart';
import 'search_tools.dart';
import 'tool.dart';
import 'tool_search_tool.dart';
import 'video_read_tools.dart';

/// 目录和运行快照的默认值；调用参数、显式规则和撤权仍在派发时判定。
ToolPolicy policyForMode(PermissionMode mode, Tool tool) => switch (mode) {
  PermissionMode.basic => tool.defaultPolicy,
  PermissionMode.fullAccess => ToolPolicy.allow,
};

Map<String, ToolPolicy> policiesForMode(
  PermissionMode mode,
  Iterable<Tool> tools,
) => {for (final tool in tools) tool.policyKey: policyForMode(mode, tool)};

ToolPermissionRequest permissionRequestFor(
  Tool tool,
  Map<String, dynamic> arguments,
) {
  if (tool.source.kind == ToolSourceKind.mcp) {
    return ToolPermissionRequest(
      action: tool.source.originalName,
      effects: const {ToolEffect.unknown},
    );
  }
  if (tool is McpCallTool) {
    final resolved = tool.resolveTarget(arguments);
    return ToolPermissionRequest(
      action:
          resolved?.$2.source.originalName ??
          (arguments['tool'] as String? ?? 'unknown'),
      effects: const {ToolEffect.unknown},
    );
  }
  final action = tool is HttpRequestTool
      ? switch (arguments['method']) {
          String method => method.toUpperCase(),
          null => 'GET',
          _ => 'unknown',
        }
      : tool is ShizukuDisplayTool ||
            tool is ManageSkillTool ||
            tool is ManageMcpTool ||
            tool is BrowserTool
      ? switch (arguments['action']) {
          String action => action,
          _ => 'unknown',
        }
      : tool.name;
  final effect = switch (tool) {
    ReadFileTool() ||
    VideoMetadataTool() ||
    VideoReadTool() ||
    ListFilesTool() ||
    WorkspaceSearchTool() ||
    ReadSkillTool() => ToolEffect.fileRead,
    WriteFileTool() || EditFileTool() => ToolEffect.fileWrite,
    ShellTool() ||
    AndroidShellTool() ||
    InstallTool() => ToolEffect.codeExecution,
    TaskTool(:final action) =>
      action == TaskToolAction.stop
          ? ToolEffect.stateWrite
          : ToolEffect.informationRead,
    ManageSkillTool() =>
      ManageSkillTool.isReadOrDisableOnly(arguments)
          ? ToolEffect.informationRead
          : ToolEffect.stateWrite,
    ManageMcpTool() =>
      ManageMcpTool.isLowRiskAction(arguments)
          ? ToolEffect.informationRead
          : ToolEffect.stateWrite,
    McpSearchTool() || ToolSearchTool() => ToolEffect.informationRead,
    BrowserTool() =>
      BrowserTool.isReadOnlyAction(arguments)
          ? ToolEffect.informationRead
          : ToolEffect.networkRequest,
    HttpRequestTool() ||
    ImageGenerationTool() ||
    VideoGenerationTool() ||
    WebSearchTool() ||
    MoonshotBuiltinWebSearchTool() ||
    WebFetchTool() => ToolEffect.networkRequest,
    SystemInfoTool() ||
    ReadHistoryTool() ||
    SearchHistoryTool() ||
    ReadConversationTool() ||
    ReadUiSpecTool() ||
    DelegateTaskTool() => ToolEffect.informationRead,
    MemoryTool(:final write) =>
      write ? ToolEffect.stateWrite : ToolEffect.informationRead,
    UpdateMemoryTool() || DeleteMemoryTool() => ToolEffect.stateWrite,
    WaitForUserTool() || AskQuestionTool() => ToolEffect.userHandoff,
    ApplicationTool() =>
      tool.name == 'list_apps'
          ? ToolEffect.informationRead
          : tool.name == 'inspect_ui'
          ? ToolEffect.deviceObservation
          : ToolEffect.deviceInteraction,
    VisualTool() =>
      tool.name == 'capture_screen'
          ? ToolEffect.deviceObservation
          : ToolEffect.deviceInteraction,
    ShizukuDisplayTool() =>
      action == 'capture'
          ? ToolEffect.deviceObservation
          : ToolEffect.deviceInteraction,
    _ => ToolEffect.unknown,
  };
  return ToolPermissionRequest(
    action: action,
    effects: {effect},
    approvalCategory:
        tool.policyKey == applicationOperationsPolicyKey &&
            (tool is ApplicationTool ||
                tool is VisualTool ||
                tool is ShizukuDisplayTool)
        ? applicationOperationsPolicyKey
        : tool is BrowserTool && !BrowserTool.isSingleApprovalAction(arguments)
        ? browserOperationsPolicyKey
        : null,
  );
}

ToolPermissionDecision evaluateToolPermission({
  required PermissionMode mode,
  required Tool tool,
  required Map<String, dynamic> arguments,
  required ToolPolicy snapshotPolicy,
  List<ToolPermissionRule> rules = const [],
}) {
  final request = permissionRequestFor(tool, arguments);
  final effectiveSource = tool is McpCallTool
      ? (tool.resolveTarget(arguments)?.$2.source ?? tool.source)
      : tool.source;
  ToolPermissionDecision decision(
    ToolPolicy policy,
    String reason, {
    String? ruleKey,
  }) => ToolPermissionDecision(
    policy: policy,
    request: request,
    reason: reason,
    ruleKey: ruleKey,
  );
  if (snapshotPolicy == ToolPolicy.deny ||
      tool.defaultPolicy == ToolPolicy.deny ||
      policyForMode(mode, tool) == ToolPolicy.deny) {
    return decision(ToolPolicy.deny, '当前运行范围或权限模式禁止此操作');
  }
  ToolPermissionRule? matched;
  for (final rule in rules) {
    if ((rule.matches(effectiveSource, request) ||
            rule.matches(tool.source, request)) &&
        (matched == null || rule.policy.index > matched.policy.index)) {
      matched = rule;
    }
  }
  if (matched != null) {
    return decision(matched.policy, switch (matched.policy) {
      ToolPolicy.allow => '工具规则允许此操作',
      ToolPolicy.ask => '工具规则要求每次确认此操作',
      ToolPolicy.deny => '工具规则禁止此操作',
    }, ruleKey: matched.key);
  }
  // 复合管理工具中的只读、停用与安全输入卡动作在审批模式下直接允许，避免多余弹窗。
  if (mode == PermissionMode.basic &&
      ((tool is ManageSkillTool &&
              ManageSkillTool.isReadOrDisableOnly(arguments)) ||
          (tool is ManageMcpTool && ManageMcpTool.isLowRiskAction(arguments)) ||
          (tool is BrowserTool && BrowserTool.isReadOnlyAction(arguments)))) {
    return decision(ToolPolicy.allow, '只读或低风险管理操作默认允许');
  }
  final policy =
      mode == PermissionMode.basic &&
          request.effects.contains(ToolEffect.unknown)
      ? ToolPolicy.ask
      : policyForMode(mode, tool);
  return decision(policy, switch (policy) {
    ToolPolicy.allow =>
      mode == PermissionMode.fullAccess ? '放行模式默认直接执行' : '宿主默认允许此操作',
    ToolPolicy.ask => switch (request.approvalCategory) {
      applicationOperationsPolicyKey => '应用操作需要批准本次或本轮范围',
      browserOperationsPolicyKey => '浏览器操作需要批准本次或本轮范围',
      _ => '此操作需要本次确认',
    },
    ToolPolicy.deny => '当前模式禁止此操作',
  });
}
