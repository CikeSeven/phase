import 'tool_policy.dart';
import 'tool_source.dart';
import 'tool_permission.dart';

/// 一次工具调用的执行状态（design 第二部分 §5）。
enum ToolCallStatus {
  prepared,
  awaitingConfirmation,
  executing,
  succeeded,
  failed,
  rejected,
  cancelled,
}

/// 用户对一次确认的决定。
enum ToolDecision { approved, approvedForRun, rejected, expired }

extension ToolDecisionApproval on ToolDecision {
  bool get isApproved =>
      this == ToolDecision.approved || this == ToolDecision.approvedForRun;
}

/// 工具执行通道；无法识别的历史通道保留为 unknown。
enum ExecutionChannel { app, accessibility, shizuku, unknown, root }

/// 工具执行结果确定性：用于显式区分已确认终态与外部动作已发出但结果不明的悬空状态。
enum ToolExecutionCertainty { confirmed, uncertain }

/// 工具调用记录：参数、用户决定与结果的唯一业务事实来源。
///
/// 参数在记录创建时确定，执行期间不再修改；新的尝试使用新记录。
class ToolCallRecord {
  const ToolCallRecord({
    required this.id,
    required this.runId,
    required this.assistantMessageId,
    required this.toolName,
    required this.arguments,
    this.originalArgumentsJson,
    required this.channel,
    required this.defaultPolicy,
    required this.createdAt,
    this.resultMessageId,
    this.providerCallId,
    this.providerData,
    this.target,
    this.source,
    this.permission,
    this.status = ToolCallStatus.prepared,
    this.decision,
    this.confirmationRequestedAt,
    this.confirmationExpiresAt,
    this.decidedAt,
    this.result,
    this.artifacts = const [],
    this.errorCode,
    this.startedAt,
    this.finishedAt,
  });

  /// 应用生成的 id，同时用于 Dart、Kotlin 与通道内的同一次调用。
  final String id;
  final String runId;

  /// 提出该调用的助手消息。
  final String assistantMessageId;

  /// 结果消息；执行收口时与结果一起提交。
  final String? resultMessageId;

  /// 模型协议自己的调用 id，仅用于把结果回填给对应协议。
  final String? providerCallId;

  final String toolName;
  final ToolSource? source;
  final ToolPermissionDecision? permission;
  final Map<String, dynamic> arguments;
  final String? originalArgumentsJson;

  /// 该调用需要回传给模型的协议状态（如 Anthropic 的 tool_use 块结构）。
  final Map<String, dynamic>? providerData;

  /// 动作目标（文件 URI、目标包名等）的展示文案。
  final String? target;
  final ExecutionChannel channel;

  /// 工具的审批模式策略；实际授权见所属运行的模式与策略快照。
  final ToolPolicy defaultPolicy;

  final ToolCallStatus status;
  final ToolDecision? decision;
  final DateTime? confirmationRequestedAt;
  final DateTime? confirmationExpiresAt;
  final DateTime? decidedAt;

  /// 结果正文或结果引用；未知结果时为 null。
  final String? result;
  final List<String> artifacts;
  final String? errorCode;

  final DateTime createdAt;
  final DateTime? startedAt;
  final DateTime? finishedAt;

  /// 当前记录的结果确定性：取消或中断发生在不可逆外部动作发出后时返回 [ToolExecutionCertainty.uncertain]。
  ToolExecutionCertainty get executionCertainty =>
      errorCode == 'cancelled_uncertain' || errorCode == 'interrupted_uncertain'
      ? ToolExecutionCertainty.uncertain
      : ToolExecutionCertainty.confirmed;

  bool get hasUncertainOutcome =>
      executionCertainty == ToolExecutionCertainty.uncertain;

  /// 判定一次已派发工具调用是否属于不可安全假设回滚的外部操作（非 GET HTTP、MCP 写调用、远程 SSH 命令、设备操控等）。
  static bool isIrreversibleExternalTool(
    String toolName,
    Map<String, dynamic> arguments, {
    ToolSource? source,
    bool isRemoteSshWorkspace = false,
  }) {
    if (toolName == 'http_request') {
      final method = (arguments['method'] as String? ?? 'GET')
          .trim()
          .toUpperCase();
      return method != 'GET' && method != 'HEAD' && method != 'OPTIONS';
    }
    if (source?.kind == ToolSourceKind.mcp || toolName == 'mcp_call') {
      return true;
    }
    if (toolName == 'shell' && isRemoteSshWorkspace) {
      return true;
    }
    if (toolName == 'shizuku_display' || toolName == 'root_display') {
      final action = (arguments['action'] as String? ?? '')
          .trim()
          .toLowerCase();
      return action != 'capture';
    }
    return const {
      'android_shell',
      'install_packages',
      'open_app',
      'click_node',
      'scroll',
      'input_text',
      'perform_gestures',
    }.contains(toolName);
  }

  /// 状态流转的局部更新；未提供的字段保持不变（含可空字段）。
  ToolCallRecord copyWith({
    ToolPermissionDecision? permission,
    String? resultMessageId,
    ToolCallStatus? status,
    ToolDecision? decision,
    DateTime? confirmationRequestedAt,
    DateTime? confirmationExpiresAt,
    DateTime? decidedAt,
    String? result,
    List<String>? artifacts,
    String? errorCode,
    DateTime? startedAt,
    DateTime? finishedAt,
  }) {
    return ToolCallRecord(
      id: id,
      runId: runId,
      assistantMessageId: assistantMessageId,
      resultMessageId: resultMessageId ?? this.resultMessageId,
      providerCallId: providerCallId,
      toolName: toolName,
      source: source,
      permission: permission ?? this.permission,
      arguments: arguments,
      originalArgumentsJson: originalArgumentsJson,
      providerData: providerData,
      target: target,
      channel: channel,
      defaultPolicy: defaultPolicy,
      status: status ?? this.status,
      decision: decision ?? this.decision,
      confirmationRequestedAt:
          confirmationRequestedAt ?? this.confirmationRequestedAt,
      confirmationExpiresAt:
          confirmationExpiresAt ?? this.confirmationExpiresAt,
      decidedAt: decidedAt ?? this.decidedAt,
      result: result ?? this.result,
      artifacts: artifacts ?? this.artifacts,
      errorCode: errorCode ?? this.errorCode,
      createdAt: createdAt,
      startedAt: startedAt ?? this.startedAt,
      finishedAt: finishedAt ?? this.finishedAt,
    );
  }
}
