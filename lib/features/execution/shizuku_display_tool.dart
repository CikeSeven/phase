import '../../../core/error/failure.dart';
import '../../../data/models/command_channel.dart';
import '../../../data/models/tool_call_record.dart';
import '../../../data/models/tool_policy.dart';
import '../commands/command_api.g.dart';
import '../tools/tool.dart';
import 'channel_driver.dart';
import 'execution_api.g.dart';
import 'visual_tools.dart';

/// 两条执行通道共用同一套虚拟屏动作。
class ShizukuDisplayTool extends Tool {
  static const actions = [
    'launch',
    'capture',
    'tap',
    'swipe',
    'key',
    'text',
    'close',
  ];
  const ShizukuDisplayTool(this.binding, this.driver, {this.authorizeRoot});
  final CommandChannelSnapshot binding;
  final ChannelDriver Function() driver;
  final Future<void> Function()? authorizeRoot;

  bool get _root => binding.channel == ExecutionChannel.root;
  String get _label => _root ? 'Root 虚拟屏' : 'Shizuku 虚拟屏';

  @override
  String get name => _root ? 'root_display' : 'shizuku_display';
  @override
  ExecutionChannel get channel => binding.channel;
  @override
  String get policyKey => applicationOperationsPolicyKey;
  @override
  ToolPolicy get defaultPolicy => ToolPolicy.ask;
  @override
  Set<String> get requiredCapabilities => {
    'applications',
    _root ? 'root_device' : 'shizuku_device',
    'vision',
  };
  @override
  String get description =>
      '${_root ? '通过 Root 控制本次运行专属的 Android 虚拟屏。' : '控制本次运行专属的 Android 虚拟屏（不操作主屏）。'}'
      '先用 list_apps 查询包名，launch 启动应用；capture 获取截图。'
      'tap/swipe/key/text 引用最新 screenshotId 执行动作并返回操作后截图。'
      'key 接受标准按键名；text 需先点击输入框聚焦。运行结束或 close 释放屏幕。'
      '历史截图仅保留近期若干轮，较早截图会在后续轮次省略。';

  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'additionalProperties': false,
    'properties': {
      'action': {'type': 'string', 'enum': actions},
      'description': toolDescriptionSchemaProperty,
      'packageName': {
        'type': 'string',
        'description': '除 close 外必填；launch 指定要启动的应用，其余操作必须匹配虚拟屏实际前台应用',
      },
      'screenshotId': {
        'type': 'string',
        'description': '输入动作必填，本次运行最近取得的虚拟屏截图 ID',
      },
      'x': {'type': 'integer', 'minimum': 0, 'maximum': 719},
      'y': {'type': 'integer', 'minimum': 0, 'maximum': 1279},
      'endX': {'type': 'integer', 'minimum': 0, 'maximum': 719},
      'endY': {'type': 'integer', 'minimum': 0, 'maximum': 1279},
      'durationMs': {'type': 'integer', 'minimum': 50, 'maximum': 2000},
      'key': {
        'type': 'string',
        'enum': [
          'back',
          'enter',
          'tab',
          'delete',
          'escape',
          'up',
          'down',
          'left',
          'right',
        ],
      },
      'text': {'type': 'string', 'minLength': 1, 'maxLength': 500},
    },
    'required': ['action'],
  };

  @override
  String? validateArguments(Map<String, dynamic> arguments) {
    final action = arguments['action'];
    final fields = switch (action) {
      'launch' || 'capture' => {'action', 'packageName'},
      'tap' => {'action', 'packageName', 'screenshotId', 'x', 'y'},
      'swipe' => {
        'action',
        'packageName',
        'screenshotId',
        'x',
        'y',
        'endX',
        'endY',
        'durationMs',
      },
      'key' => {'action', 'packageName', 'screenshotId', 'key'},
      'text' => {'action', 'packageName', 'screenshotId', 'text'},
      'close' => {'action'},
      _ => <String>{},
    };
    if (fields.isEmpty ||
        arguments.keys.any(
          (key) => key != 'description' && !fields.contains(key),
        )) {
      return '请仅填写当前虚拟屏动作需要的参数';
    }
    final description = arguments['description'];
    if (description != null &&
        (description is! String || description.contains('\u0000'))) {
      return 'description 必须是有效字符串';
    }
    for (final key in fields.difference({'durationMs'})) {
      if (!arguments.containsKey(key)) return '虚拟屏动作缺少 $key';
    }
    for (final key in ['packageName', 'screenshotId', 'text']) {
      final value = arguments[key];
      if (fields.contains(key) &&
          (value is! String || value.isEmpty || value.contains('\u0000'))) {
        return '$key 不能为空或包含空字符';
      }
    }
    final package = arguments['packageName'];
    if (package is String &&
        !RegExp(r'^[a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z0-9_]+)+$')
            .hasMatch(package)) {
      return '请提供有效的 Android 应用包名';
    }
    for (final key in ['x', 'y', 'endX', 'endY']) {
      if (!fields.contains(key)) continue;
      final value = arguments[key];
      final maximum = key == 'x' || key == 'endX' ? 719 : 1279;
      if (value is! int || value < 0 || value > maximum) {
        return '$key 必须是 0–$maximum 的整数图片坐标';
      }
    }
    final duration = arguments['durationMs'];
    if (arguments.containsKey('durationMs') &&
        (duration is! int || duration < 50 || duration > 2000)) {
      return '滑动时长必须是 50–2000 毫秒的整数';
    }
    if (action == 'key' &&
        !const {
          'back',
          'enter',
          'tab',
          'delete',
          'escape',
          'up',
          'down',
          'left',
          'right',
        }.contains(arguments['key'])) {
      return '请使用工具声明的虚拟屏按键';
    }
    if (arguments['text'] case final String text when text.length > 500) {
      return '单次输入不能超过 500 字符';
    }
    if (arguments['screenshotId'] case final String id when id.length > 100) {
      return '请引用最近返回的虚拟屏截图 ID';
    }
    return null;
  }

  @override
  String describeAction(Map<String, dynamic> arguments) =>
      '$_label · UID ${binding.uid}\n'
      '${arguments['action']} ${arguments['packageName'] ?? ''}'
      '${arguments['text'] == null ? '' : '\n${arguments['text']}'}'
      '\n操作后截图会发送给所选模型';

  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) async {
    final validation = validateArguments(arguments);
    if (validation != null) {
      return ToolOutcome.failure(validation, errorCode: 'invalidArguments');
    }
    if (_root) {
      if (arguments['action'] != 'close') {
        if (authorizeRoot case final auth?) {
          await auth();
        } else if (!await CommandChannelHostApi().authorizeRoot()) {
          throw const OperationFailure('未确认 Root 授权，请检查 Root 管理器');
        }
      }
      cancellation.throwIfCancelled();
      await context.checkPermission?.call();
    }
    final result = await driver().execute(
      ExecutionRequest(
        runId: context.runId,
        toolCallId: context.toolCallId,
        action: ExecutionAction.controlDisplay,
        arguments: {
          ...stripToolDescription(arguments),
          if (_root) 'backend': 'root',
          'uid': binding.uid,
          'revision': binding.revision,
        },
        target: ExecutionTarget(
          packageName: arguments['packageName'] as String?,
        ),
        timeoutMs: 30000,
      ),
      cancellation,
      onProgress: (event) => onProgress?.call(event.payload),
    );
    return visualResultOutcome(
      result,
      context,
      cancellation,
      captureRequired: arguments['action'] == 'capture',
    );
  }
}
