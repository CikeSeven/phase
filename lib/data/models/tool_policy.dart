/// 工具策略三档（design 第一部分 §5.2）。
///
/// allow 在已授权范围内直接执行，ask 需要用户确认，deny 禁止派发；定义可保持可见。
enum ToolPolicy { allow, ask, deny }

const commandExecutionPolicyKey = 'command_execution';

const applicationOperationsPolicyKey = 'app_operations';
const browserOperationsPolicyKey = 'browser_operations';
const virtualDisplayTools = {'shizuku_display', 'root_display'};
const applicationOperationTools = {
  'open_app',
  'inspect_ui',
  'click_node',
  'scroll',
  'input_text',
  'capture_screen',
  'perform_gestures',
  ...virtualDisplayTools,
};

const visualOperationTools = {
  'capture_screen',
  'perform_gestures',
  ...virtualDisplayTools,
};

ToolPolicy toolPolicyFromName(String? name) {
  for (final policy in ToolPolicy.values) {
    if (policy.name == name) return policy;
  }
  // 未明确配置的能力默认询问，而不是直接放行。
  return ToolPolicy.ask;
}
