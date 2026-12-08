import 'dart:async';
import 'dart:convert';

import '../../core/error/failure.dart';
import '../../data/models/command_channel.dart';
import '../../data/models/tool_call_record.dart';
import '../../data/models/tool_policy.dart';
import '../tools/tool.dart';
import '../tools/tool_output_limits.dart';
import 'command_api.g.dart';
import 'command_channel_driver.dart';

class AndroidShellTool extends Tool {
  const AndroidShellTool(
    this.binding,
    this.driver,
    this.isEnabled, {
    this.defaultCwd,
  });

  final CommandChannelSnapshot binding;
  final CommandChannelDriver Function() driver;
  final bool Function() isEnabled;

  /// 当会话手动选择了手机存储目录（`/storage/...`）作为 cwd 时同步为默认目录。
  final String? defaultCwd;

  @override
  String get name => 'android_shell';

  @override
  ExecutionChannel get channel => binding.channel;

  @override
  Set<String> get requiredCapabilities => const {'android_shell'};

  @override
  ToolPolicy get defaultPolicy => ToolPolicy.ask;

  @override
  String get description =>
      '在当前 Android 宿主机执行 shell 命令（/system/bin/sh -c），返回 stdout、stderr 与退出码。'
      '按设备配置自动使用 Root、Shizuku 或应用自身权限。';

  @override
  String get promptSnippet => '在 Android 宿主机执行 shell 命令';

  @override
  List<String> get promptGuidelines => const [
    '操作 Android 系统、应用管理或宿主机路径使用 android_shell；Ubuntu 工作区开发任务使用 shell。',
    '与内置 Ubuntu 交换文件使用 \$PHASE_SHARED 或已挂载手机共享存储目录（同路径直通）。',
  ];

  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'additionalProperties': false,
    'properties': {
      'description': toolDescriptionSchemaProperty,
      'command': {'type': 'string', 'description': '完整 Android shell 命令'},
      'cwd': {'type': 'string', 'description': '可选工作目录（绝对路径）'},
      'timeout': {
        'type': 'number',
        'exclusiveMinimum': 0,
        'maximum': 300,
        'description': '超时秒数，默认 60，最大 300',
      },
    },
    'required': ['command'],
  };

  String get _identity => switch (channel) {
    ExecutionChannel.root => 'Root · UID 0',
    ExecutionChannel.shizuku => 'Shizuku · UID ${binding.uid}',
    _ => 'Android · App',
  };

  @override
  String describeAction(Map<String, dynamic> arguments) {
    final cwd = arguments['cwd'] as String? ?? defaultCwd;
    return '$_identity'
        '${cwd == null || cwd.isEmpty ? '' : '\n目录：$cwd'}'
        '\n${arguments['command']}';
  }

  @override
  String? validateArguments(Map<String, dynamic> arguments) {
    final command = arguments['command'];
    if (command is! String ||
        command.trim().isEmpty ||
        command.contains('\u0000') ||
        utf8.encode(command).length > 64 * 1024) {
      return '请输入有效的 Android Shell 命令（不超过 64 KiB）';
    }
    final cwd = arguments['cwd'];
    if (cwd != null &&
        (cwd is! String || !cwd.startsWith('/') || cwd.contains('\u0000'))) {
      return 'cwd 必须是有效的绝对路径';
    }
    final timeout = arguments['timeout'];
    if (timeout != null &&
        (timeout is! num ||
            !timeout.isFinite ||
            timeout <= 0 ||
            timeout > 300)) {
      return 'timeout 必须是 0–300 之间的正数秒';
    }
    return null;
  }

  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) async {
    final error = validateArguments(arguments);
    if (error != null) {
      return ToolOutcome.failure(error, errorCode: 'invalidArguments');
    }
    await context.checkPermission?.call();
    cancellation.throwIfCancelled();
    if (!isEnabled()) {
      return const ToolOutcome.failure(
        'Android 命令通道已关闭',
        errorCode: 'channelDisabled',
      );
    }
    final id = context.toolCallId;
    final timeoutSec = (arguments['timeout'] as num?) ?? 60;
    final timeoutMs = (timeoutSec * 1000).ceil().clamp(1000, 300000);
    final channelDriver = driver();
    var active = true;
    final effectiveCwd = arguments['cwd'] as String? ?? defaultCwd;
    try {
      final execution = channelDriver.executeShell(
        ShellExecutionRequest(
          id: id,
          channel: channel.name,
          command: arguments['command'] as String,
          cwd: effectiveCwd,
          timeoutMs: timeoutMs,
          environment: {'PHASE_CWD': ?effectiveCwd},
        ),
      );
      unawaited(
        cancellation.whenCancelled.then((_) async {
          if (!active) return;
          try {
            await channelDriver.cancelShell(id);
          } on Object {
            // 取消命令通道异常不向上抛出未捕获异步错误。
          }
        }),
      );
      final result = await execution;
      final stdout = truncateToolText(result.stdout.trimRight());
      final stderr = truncateToolText(result.stderr.trimRight());
      final payload = jsonEncode({
        'channel': channel.name,
        'identity': _identity,
        'status': result.status,
        'exitCode': result.exitCode,
        'stdout': stdout.text,
        'stderr': stderr.text,
        'cancelled': result.status == 'cancelled',
        'timedOut': result.status == 'timedOut',
        if (result.truncated || stdout.truncated || stderr.truncated)
          'previewTruncated': true,
        if (result.errorMessage != null) 'error': result.errorMessage,
      });
      return switch (result.status) {
        'exited' when result.exitCode == 0 => ToolOutcome.success(payload),
        'exited' => ToolOutcome.failure(payload, errorCode: 'executionFailed'),
        'cancelled' => ToolOutcome.cancelled(payload),
        'timedOut' => ToolOutcome.failure(payload, errorCode: 'timeout'),
        _ => ToolOutcome.failure(
          result.errorMessage ?? 'Android 命令执行失败',
          errorCode: result.errorCode ?? 'androidShellFailed',
        ),
      };
    } on Failure catch (error) {
      return ToolOutcome.failure(
        error.userMessage,
        errorCode: 'androidShellFailed',
      );
    } finally {
      active = false;
    }
  }
}
