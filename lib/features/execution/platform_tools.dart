import 'dart:convert';

import '../../../core/error/failure.dart';
import '../../../data/models/execution_scope.dart';
import '../../../data/models/tool_call_record.dart';
import '../../../data/models/tool_policy.dart';
import '../tools/tool.dart';
import 'channel_driver.dart';
import 'execution_api.g.dart';

String executionScopePrompt(
  ExecutionScope scope, {
  bool applicationOperations = false,
  bool virtualDisplay = false,
  bool toolExecution = false,
}) {
  return '${!toolExecution ? '' : '\n依据工具返回结果或界面状态判断执行效果。'}'
      '${scope.fileUris.isEmpty ? '' : '\n授权文件句柄：${jsonEncode(scope.fileUris)}。'}'
      '${!applicationOperations ? '' : '\n应用操作：通过 list_apps 获取包名；主屏操作调用 open_app 及 inspect_ui/click_node/scroll/input_text/capture_screen/perform_gestures（自动按 Root > Shizuku > 无障碍通道执行）${virtualDisplay ? '，也可使用虚拟屏工具在独立虚拟屏操作' : ''}。'}';
}

ToolOutcome platformOutcome(ExecutionResult result) {
  final details = {...result.result};
  for (final field in ['reason', 'observationError']) {
    final reason = details[field];
    final message = _platformReason(reason);
    if (message != null) {
      details[field == 'reason' ? 'reasonCode' : 'observationErrorCode'] =
          reason;
      details[field] = message;
    }
  }
  final content = jsonEncode(details);
  return switch (result.status) {
    ExecutionStatus.succeeded => ToolOutcome.success(content),
    ExecutionStatus.cancelled => ToolOutcome.cancelled(content),
    ExecutionStatus.failed => ToolOutcome.failure(
      result.result.isEmpty
          ? ExecutionFailure(
              ExecutionFailureCode.values.byName(
                (result.error ?? ChannelError.executionFailed).name,
              ),
            ).userMessage
          : content,
      errorCode: result.error?.name ?? 'executionFailed',
    ),
  };
}

String? _platformReason(Object? reason) => switch (reason) {
  'manualIntervention' => '界面包含密码、验证码或支付操作，请手动处理',
  'locked' => '设备已锁定，请解锁后重新发起任务',
  'targetChanged' => '目标窗口或控件已改变，请重新观察',
  'unavailable' => '当前没有可操作的目标窗口',
  'uiAutomationOccupied' => '系统界面树服务已被其他自动化应用占用；可改用截图与手势、虚拟屏，或在「执行与权限」中开启无障碍服务',
  'uiAutomationUnavailable' => '无法连接系统界面观察服务，请检查是否有其他自动化工具占用',
  'deviceUnavailable' => '特权执行服务暂不可用，请检查 Root / Shizuku 服务与授权状态',
  'systemOperationDenied' => 'Android 系统拒绝了该操作',
  'permissionRequired' => '缺少所需执行权限，请在「执行与权限」中检查 Root、Shizuku 或无障碍状态',
  'timeout' => '操作超时，请重试',
  'launchDenied' => 'Android 系统拒绝启动目标应用',
  'screenshotStorage' => '无法创建或读取截图临时文件',
  _ => null,
};

class ApplicationTool extends Tool {
  const ApplicationTool(this.action, this.driver);
  final ExecutionAction action;
  final ChannelDriver Function() driver;

  String _targetLabel(Map<String, dynamic> arguments) {
    final snapshot = driver().latestSnapshot;
    if (snapshot == null ||
        snapshot['id'] != arguments['snapshotId'] ||
        snapshot['packageName'] != arguments['packageName']) {
      return '未定位节点 ${arguments['nodeId']}';
    }
    final nodes = (snapshot['nodes'] as List? ?? []).whereType<Map>();
    final node = nodes
        .where((node) => node['id'] == arguments['nodeId'])
        .firstOrNull;
    final description =
        node?['description'] ??
        node?['text'] ??
        node?['viewId'] ??
        node?['className'] ??
        '控件';
    final label = description.toString();
    return '${snapshot['packageName']} · ${label.length > 120 ? label.substring(0, 120) : label} [${arguments['nodeId']}]';
  }

  @override
  ExecutionChannel get channel => action == ExecutionAction.listApps
      ? ExecutionChannel.app
      : ExecutionChannel.accessibility;
  @override
  String get policyKey => action == ExecutionAction.listApps
      ? name
      : applicationOperationsPolicyKey;
  @override
  bool usesPlatform(Map<String, dynamic> arguments) => true;
  @override
  String get name => switch (action) {
    ExecutionAction.listApps => 'list_apps',
    ExecutionAction.openApp => 'open_app',
    ExecutionAction.inspectUi => 'inspect_ui',
    ExecutionAction.clickNode => 'click_node',
    ExecutionAction.scroll => 'scroll',
    ExecutionAction.inputText => 'input_text',
    _ => throw StateError('Not a UI action'),
  };
  @override
  String get description => switch (action) {
    ExecutionAction.listApps =>
      '查询已安装应用，包含第三方和系统应用，返回名称、包名、系统属性、版本、安装时间、安装包大小及可否打开；支持搜索、排序和分页。',
    ExecutionAction.openApp =>
      '打开 packageName 对应应用，返回文字控件树 snapshot，不含截图图片。'
          '需要查看画面或控件树信息不足时，调用可用的 capture_screen 读取当前前台截图。',
    ExecutionAction.inspectUi =>
      '读取指定 packageName 的可见文字控件树 snapshot，不含截图图片；目标须已在前台。'
          '需要查看画面或控件树信息不足时，调用可用的 capture_screen。',
    _ =>
      '对 packageName 执行 $name，使用该应用最新控件快照的 snapshotId 和 nodeId；'
          '返回动作回调和操作后的文字控件树，不含截图图片。需要查看画面时调用可用的 capture_screen。',
  };
  @override
  Set<String> get requiredCapabilities => action == ExecutionAction.listApps
      ? const {'applications'}
      : const {'applications', 'accessibility'};
  @override
  ToolPolicy get defaultPolicy =>
      action == ExecutionAction.listApps ? ToolPolicy.allow : ToolPolicy.ask;
  @override
  Map<String, dynamic> get inputSchema => {
    'type': 'object',
    'additionalProperties': false,
    'properties': {
      if (action != ExecutionAction.listApps)
        'packageName': {'type': 'string', 'description': '目标应用包名'},
      if (action == ExecutionAction.listApps) ...{
        'query': {'type': 'string', 'description': '按名称或包名搜索'},
        'sort': {
          'type': 'string',
          'enum': ['name', 'installedAt', 'size'],
        },
        'offset': {'type': 'integer', 'minimum': 0},
        'limit': {'type': 'integer', 'minimum': 1, 'maximum': 50},
      },
      if (_nodeAction) ...{
        'snapshotId': {'type': 'string'},
        'nodeId': {'type': 'string'},
        'description': toolDescriptionSchemaProperty,
      },
      if (action == ExecutionAction.scroll)
        'direction': {
          'type': 'string',
          'enum': ['forward', 'backward'],
        },
      if (action == ExecutionAction.inputText) 'text': {'type': 'string'},
    },
    'required': [
      if (action != ExecutionAction.listApps) 'packageName',
      if (_nodeAction) ...['snapshotId', 'nodeId'],
      if (action == ExecutionAction.scroll) 'direction',
      if (action == ExecutionAction.inputText) 'text',
    ],
  };
  bool get _nodeAction => const {
    ExecutionAction.clickNode,
    ExecutionAction.scroll,
    ExecutionAction.inputText,
  }.contains(action);
  @override
  String describeAction(Map<String, dynamic> arguments) => switch (action) {
    ExecutionAction.listApps => '获取已安装应用信息并发送给所选模型',
    ExecutionAction.openApp => '打开应用：${arguments['packageName']}',
    ExecutionAction.inspectUi => '读取 ${arguments['packageName']} 的可见界面并发送给所选模型',
    ExecutionAction.inputText =>
      '在 ${_targetLabel(arguments)} 输入：${arguments['text']}',
    ExecutionAction.scroll =>
      '滚动 ${_targetLabel(arguments)}：${arguments['direction']}',
    _ => '点击 ${_targetLabel(arguments)}',
  };
  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) async {
    return platformOutcome(
      await driver().execute(
        ExecutionRequest(
          runId: context.runId,
          toolCallId: context.toolCallId,
          action: action,
          arguments: stripToolDescription(arguments),
          target: ExecutionTarget(
            packageName: arguments['packageName'] as String?,
            snapshotId: arguments['snapshotId'] as String?,
            nodeId: arguments['nodeId'] as String?,
          ),
          timeoutMs: action == ExecutionAction.openApp ? 15000 : 10000,
        ),
        cancellation,
        onProgress: (event) => onProgress?.call(event.payload),
      ),
    );
  }
}
