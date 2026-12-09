import '../browser/browser_driver.dart';
import '../browser/browser_tool.dart';
import '../browser/workbench/workbench_models.dart';
import '../execution/wait_for_user_tool.dart';
import '../workspace/install_tool.dart';
import '../workspace/shell_tool.dart';
import '../tasks/task_tools.dart';
import 'ask_question_tool.dart';
import 'file_tools.dart';
import 'http_tool.dart';
import 'search_tools.dart';
import 'tool.dart';
import '../execution/channel_driver.dart';
import '../execution/execution_api.g.dart';
import '../execution/platform_tools.dart';
import '../execution/visual_tools.dart';

/// 固定内置工具集；可配置的 Web、MCP 与 Skill 由运行装配边界加入。
///
/// 私有文件在 Dart 处理，显式授权 URI 与 UI 工具经同一平台通道执行。
ToolRegistry buildBuiltInRegistry({
  required Future<HttpFetchResult> Function(HttpFetchRequest request) httpFetch,
  int maxHttpBytes = 512 * 1024,
  ChannelDriver Function()? platform,
  BrowserDriver Function()? browser,
  BrowserWorkbenchObserver Function()? browserObserver,
}) {
  return ToolRegistry([
    const SystemInfoTool(),
    const WaitForUserTool(),
    const AskQuestionTool(),
    const ShellTool(),
    for (final action in TaskToolAction.values) TaskTool(action),
    const InstallTool(),
    const WorkspaceSearchTool(findFiles: false),
    const WorkspaceSearchTool(findFiles: true),
    const ReadFileTool(),
    const WriteFileTool(),
    const EditFileTool(),
    const ListFilesTool(),
    if (platform != null)
      for (final action in const [
        ExecutionAction.listApps,
        ExecutionAction.openApp,
        ExecutionAction.inspectUi,
        ExecutionAction.clickNode,
        ExecutionAction.scroll,
        ExecutionAction.inputText,
      ])
        ApplicationTool(action, platform),
    if (platform != null) ...[
      VisualTool(ExecutionAction.captureScreen, platform),
      VisualTool(ExecutionAction.performGestures, platform),
    ],
    if (browser != null) BrowserTool(browser, observer: browserObserver),
    HttpRequestTool(fetch: httpFetch, maxBytes: maxHttpBytes),
  ]);
}
