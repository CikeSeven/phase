import '../../data/models/permission_mode.dart';
import '../../data/models/tool_policy.dart';
import '../tools/tool.dart';
import '../tools/tool_permission_policy.dart';

/// 内置子代理档案类型：按职责与工具边界划分，保证确定性顺序以利于提示词缓存。
enum SubAgentProfile {
  explore('explore', '只读调研', true),
  research('research', '网页调研', false),
  worker('worker', '通用执行', false);

  const SubAgentProfile(this.id, this.label, this.isReadOnly);

  final String id;
  final String label;
  final bool isReadOnly;

  static SubAgentProfile? tryParse(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final normalized = raw.trim().toLowerCase();
    for (final profile in values) {
      if (profile.id == normalized) return profile;
    }
    return null;
  }

  static SubAgentProfile fromId(String? raw) =>
      tryParse(raw) ?? SubAgentProfile.worker;
}

/// 子代理始终不可调用的工具集合（防递归委派、防越级挂起主会话、防篡改父运行工具发现/全局扩展状态）。
const subagentForbiddenTools = <String>{
  'delegate_task',
  'wait_for_user',
  'ask_question',
  'tool_search',
  'manage_mcp',
  'manage_skill',
};

/// `explore` 档案允许的严格只读工具白名单（不含 shell、文件写改与浏览器写操作）。
const subagentExploreAllowedTools = <String>{
  'read_file',
  'list_files',
  'grep',
  'find',
  'web_search',
  r'$web_search',
  'web_fetch',
  'read_skill',
  'read_memory',
  'read_history',
  'search_history',
  'read_conversation',
  'mcp_search',
  'system_info',
  'list_apps',
};

/// `research` 档案允许的网页与资料检索工具白名单（含内置浏览器、网络请求与工作区只读）。
const subagentResearchAllowedTools = <String>{
  ...subagentExploreAllowedTools,
  'http_request',
  'browser',
};

/// 需要视觉能力才开放的设备截图/虚拟屏与手势操控工具。
const _imageRequiredTools = <String>{
  'capture_screen',
  'perform_gestures',
  'shizuku_display',
  'root_display',
};

/// 计算子代理与父运行的单调收窄工具交集：子代理只能获得父任务已启用工具的子集。
///
/// 传入 [parentExposedTools] 时，`worker` 仅继承父运行当前实际暴露工具（避免 Hybrid 模式下倾倒未激活的重型 T3 工具）；
/// `explore` / `research` 仍基于 [parentEnabledTools] 与显式只读/调研白名单求交集。
Set<String> intersectSubagentTools({
  required SubAgentProfile profile,
  required Iterable<String> parentEnabledTools,
  Iterable<String>? parentExposedTools,
  required bool childSupportsTools,
  required bool childSupportsImages,
}) {
  if (!childSupportsTools) return const {};
  final sourceSet =
      (profile == SubAgentProfile.worker && parentExposedTools != null)
      ? parentExposedTools.toSet()
      : parentEnabledTools.toSet();
  final result = <String>{};
  for (final name in sourceSet) {
    if (subagentForbiddenTools.contains(name)) continue;
    if (!childSupportsImages && _imageRequiredTools.contains(name)) continue;
    final allowedByProfile = switch (profile) {
      SubAgentProfile.explore => subagentExploreAllowedTools.contains(name),
      SubAgentProfile.research => subagentResearchAllowedTools.contains(name),
      SubAgentProfile.worker => true,
    };
    if (allowedByProfile) {
      result.add(name);
    }
  }
  return result;
}

/// 合并两条工具策略，始终取更严格的一项（deny > ask > allow）。
ToolPolicy stricterToolPolicy(ToolPolicy a, ToolPolicy b) {
  if (a == ToolPolicy.deny || b == ToolPolicy.deny) return ToolPolicy.deny;
  if (a == ToolPolicy.ask || b == ToolPolicy.ask) return ToolPolicy.ask;
  return ToolPolicy.allow;
}

/// 计算子运行单调收窄后的工具策略表，确保子代理无法突破父运行权限边界。
Map<String, ToolPolicy> intersectSubagentPolicies({
  required SubAgentProfile profile,
  required Iterable<Tool> childTools,
  required Map<String, ToolPolicy> parentPolicies,
  required PermissionMode mode,
}) {
  final result = <String, ToolPolicy>{};
  for (final tool in childTools) {
    final parentPolicy = parentPolicies[tool.policyKey] ?? ToolPolicy.allow;
    final modePolicy = policyForMode(mode, tool);
    var combined = stricterToolPolicy(parentPolicy, modePolicy);
    if (profile == SubAgentProfile.explore &&
        !subagentExploreAllowedTools.contains(tool.name)) {
      combined = ToolPolicy.deny;
    }
    final existing = result[tool.policyKey];
    result[tool.policyKey] = existing == null
        ? combined
        : stricterToolPolicy(existing, combined);
  }
  return result;
}

/// 构造客观极简的子代理系统提示词，明确调用方关系、工具边界、轮次预算与交付结构。
String buildSubagentSystemPrompt({
  required SubAgentProfile profile,
  required String? workspacePath,
  required bool hasTools,
  required int maxTurns,
}) {
  final roleSummary = switch (profile) {
    SubAgentProfile.explore => '你作为只读调研子代理执行委派任务，仅负责检索、阅读与分析，不修改文件或系统状态。',
    SubAgentProfile.research => '你作为网页与信息检索子代理执行委派任务，可结合搜索、抓取与内置浏览器采集信息并整理结论。',
    SubAgentProfile.worker => '你作为通用执行子代理完成委派任务，在当前已授权的工具范围内实施并验证结果。',
  };
  final lines = <String>[
    roleSummary,
    '所有 user 消息均来自父代理；父代理只能看到你的最终文本回复，无法看到你的中间对话。',
    '不要向终端用户发问；如遇信息缺失、权限拒绝或阻塞，在最终回复中写清阻塞点与可选方案。',
    '最终回复按需涵盖：核心结论、关键依据或工作区相对路径、已执行的改动/操作与验证结果、遗留阻塞项。',
    if (workspacePath != null && workspacePath.isNotEmpty)
      '当前工作区根目录：$workspacePath（优先使用工作区相对路径引用文件）。',
    if (!hasTools) '当前模型未启用工具调用，请直接基于给定任务与上下文给出结论。',
    if (maxTurns > 0)
      '本次子任务最多 $maxTurns 轮工具交互，请高效收敛并在结束前输出完整总结。'
    else
      '请高效收敛并在完成后直接输出完整总结。',
  ];
  return lines.join('\n');
}

/// 构造 `delegate_task` 的动态工具说明，按确定性顺序展示当前运行下各档案的有效工具交集。
String buildDelegateTaskDescription(Iterable<String> parentEnabledTools) {
  final sortedParent = parentEnabledTools.toList()..sort();
  final buffer = StringBuffer()
    ..writeln('在独立上下文窗口中委派一个子代理执行聚焦子任务，完成后返回结构化结论、步骤摘要与产物引用，不占用主对话上下文。')
    ..writeln('适用场景：多步文件/代码检索、跨网页浏览调研、独立实现与验证等会产生大量中间过程的工作；单步直接读写无需委派。')
    ..writeln('子代理无历史会话上下文，需在 task 与 context 中写清目标、范围和期望输出；同一时间仅运行一个子任务。')
    ..writeln('可选档案（profile）：');

  for (final profile in SubAgentProfile.values) {
    final effective = intersectSubagentTools(
      profile: profile,
      parentEnabledTools: sortedParent,
      childSupportsTools: true,
      childSupportsImages: true,
    ).toList()..sort();
    final scopeSummary = switch (profile) {
      SubAgentProfile.explore => '严格只读调研与检索',
      SubAgentProfile.research => '网页搜索、抓取、内置浏览器与只读工作区调研',
      SubAgentProfile.worker => '通用执行（继承父任务有效工具交集，不含递归委派）',
    };
    final toolText = effective.isEmpty
        ? '无可用工具'
        : effective.length <= 10
        ? effective.join(', ')
        : '${effective.take(10).join(', ')} 等 ${effective.length} 项';
    buffer.writeln(
      '- ${profile.id}（${profile.label}）：$scopeSummary；可用工具：$toolText',
    );
  }
  return buffer.toString().trimRight();
}
