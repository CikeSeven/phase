import 'dart:convert';

import '../../core/error/failure.dart';
import '../../data/models/tool_policy.dart';
import '../tools/tool.dart';
import 'subagent_definition.dart';
import 'subagent_runner.dart';

/// 单活跃子代理委派工具（`delegate_task`）。
///
/// 子代理内部调用的每一项工具仍独立受 [ToolExecutor] 与父子交集策略约束；
/// 用户亦可在「设置 › 工具规则」中为 `delegate_task` 单独设置询问或禁止。
class DelegateTaskTool extends Tool {
  DelegateTaskTool({
    required this.runner,
    required Iterable<String> parentEnabledTools,
  }) : _description = buildDelegateTaskDescription(parentEnabledTools);

  static const toolName = 'delegate_task';

  final SubAgentRunner? runner;
  final String _description;

  @override
  String get name => toolName;

  @override
  String get description => _description;

  @override
  Map<String, dynamic> get inputSchema => {
    'type': 'object',
    'properties': {
      'description': {
        'type': 'string',
        'description': '简短中文任务标题（4–16 字，用于工具卡片展示）',
      },
      'task': {'type': 'string', 'description': '委派给子代理的完整任务目标、范围与期望输出'},
      'profile': {
        'type': 'string',
        'enum': [for (final p in SubAgentProfile.values) p.id],
        'description': '子代理档案：explore（只读调研）、research（网页与浏览器调研）、worker（通用执行，默认）',
      },
      'context': {
        'type': 'string',
        'description': '可选的补充背景、关键路径或约束；子代理不会继承完整父会话历史',
      },
      'maxTurns': {
        'type': 'integer',
        'minimum': 2,
        'maximum': 200,
        'description': '可选轮次上限（默认不限，受用户安全阀与父任务剩余预算约束）',
      },
    },
    'required': ['description', 'task'],
  };

  @override
  Set<String> get requiredCapabilities => const {};

  @override
  ToolPolicy get defaultPolicy => ToolPolicy.allow;

  @override
  bool usesPlatform(Map<String, dynamic> arguments) => false;

  @override
  String describeAction(Map<String, dynamic> arguments) {
    final desc = readToolDescription(arguments);
    final profile = SubAgentProfile.fromId(arguments['profile'] as String?);
    if (desc != null && desc.isNotEmpty) {
      return '${profile.label}：$desc';
    }
    final task = (arguments['task'] as String? ?? '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (task.isNotEmpty) {
      final short = task.length <= 28 ? task : '${task.substring(0, 28)}…';
      return '${profile.label}：$short';
    }
    return '委派${profile.label}子任务';
  }

  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) async {
    final activeRunner = runner;
    if (activeRunner == null) {
      return const ToolOutcome.failure(
        '当前运行未挂载子代理执行器。',
        errorCode: 'subagent_unavailable',
      );
    }

    final rawTask = arguments['task'];
    if (rawTask is! String || rawTask.trim().isEmpty) {
      return const ToolOutcome.failure(
        '请提供非空的 task 任务目标。',
        errorCode: 'invalid_arguments',
      );
    }
    final task = rawTask.trim();

    final rawProfile = arguments['profile'];
    final SubAgentProfile profile;
    if (rawProfile == null ||
        (rawProfile is String && rawProfile.trim().isEmpty)) {
      profile = SubAgentProfile.worker;
    } else if (rawProfile is String) {
      final parsed = SubAgentProfile.tryParse(rawProfile);
      if (parsed == null) {
        return ToolOutcome.failure(
          '不支持的子代理档案「$rawProfile」，可选：explore、research、worker。',
          errorCode: 'invalid_arguments',
        );
      }
      profile = parsed;
    } else {
      return const ToolOutcome.failure(
        'profile 须为字符串（explore / research / worker）。',
        errorCode: 'invalid_arguments',
      );
    }

    int? requestedMaxTurns;
    final rawMaxTurns = arguments['maxTurns'];
    if (rawMaxTurns != null) {
      if (rawMaxTurns is! int || rawMaxTurns < 2 || rawMaxTurns > 200) {
        return const ToolOutcome.failure(
          'maxTurns 须为 2–200 之间的整数。',
          errorCode: 'invalid_arguments',
        );
      }
      requestedMaxTurns = rawMaxTurns;
    }

    final rawContext = arguments['context'];
    final extraContext = rawContext is String && rawContext.trim().isNotEmpty
        ? rawContext.trim()
        : null;

    final description =
        readToolDescription(arguments) ?? _fallbackDescription(task);

    try {
      final result = await activeRunner.run(
        request: SubAgentTaskRequest(
          description: description,
          task: task,
          profile: profile,
          context: extraContext,
          requestedMaxTurns: requestedMaxTurns,
        ),
        parentContext: context,
        parentCancellation: cancellation,
        onProgress: onProgress,
      );
      final encoded = jsonEncode(result.toReceiptJson());
      if (result.isFailure) {
        return ToolOutcome(
          ok: false,
          content: encoded,
          errorCode: result.reason ?? 'subagent_failed',
          artifacts: result.artifacts,
        );
      }
      return ToolOutcome.success(encoded, artifacts: result.artifacts);
    } on Failure catch (error) {
      return ToolOutcome.failure(
        jsonEncode({
          'status': 'failed',
          'profile': profile.id,
          'description': description,
          'error': error.userMessage,
          'reason': 'precheck_failed',
          'summary': error.userMessage,
          'steps': const <Map<String, dynamic>>[],
        }),
        errorCode: 'subagent_failed',
      );
    }
  }

  static String _fallbackDescription(String task) {
    final singleLine = task.replaceAll(RegExp(r'\s+'), ' ').trim();
    return singleLine.length <= 20
        ? singleLine
        : '${singleLine.substring(0, 20)}…';
  }
}
