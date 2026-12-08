import 'execution_api.g.dart';

/// 面板只携带最近消息片段；稳定 ID 让流式完成快照原位替换，而非重复追加。
class TaskMessage {
  const TaskMessage({
    required this.id,
    required this.kind,
    required this.label,
    required this.text,
  });

  final String id;
  final TaskPanelMessageKind kind;
  final String label;
  final String text;

  TaskMessage get bounded => TaskMessage(
    id: id,
    kind: kind,
    label: panelExcerpt(label, limit: 100),
    text: panelExcerpt(text, limit: 480),
  );

  TaskPanelMessage toBridge() =>
      TaskPanelMessage(id: id, kind: kind, label: label, text: text);
}

/// 线卡上的一条结构化步骤节点（思考、工具动作、等你操作或助手正文片段）。
///
/// 正文片段（[TaskPanelStepKind.text]）的 [detail] 保留换行并从头截取，
/// 悬浮窗据此区分过程旁白与最终回答；其余步骤的 [detail] 折叠为单行摘要。
class TaskStep {
  const TaskStep({
    required this.id,
    required this.kind,
    required this.label,
    this.toolName,
    this.detail,
    this.status = TaskPanelStepStatus.running,
    this.startedAtMs = 0,
    this.durationMs,
    this.hasScreenshot = false,
    this.screenshotPath,
  });

  final String id;
  final TaskPanelStepKind kind;
  final String label;
  final String? toolName;
  final String? detail;
  final TaskPanelStepStatus status;
  final int startedAtMs;
  final int? durationMs;
  final bool hasScreenshot;
  final String? screenshotPath;

  /// 悬浮窗正文阅读上限：覆盖绝大多数最终回答，同时限制 160ms 合批同步的桥接体积。
  static const maxTextLength = 4000;

  TaskStep get bounded => TaskStep(
    id: id,
    kind: kind,
    label: panelSingleLine(label, limit: 60),
    toolName: toolName,
    detail: detail == null
        ? null
        : kind == TaskPanelStepKind.text
        ? panelHead(detail!, limit: maxTextLength)
        : panelSingleLine(detail!, limit: 140),
    status: status,
    startedAtMs: startedAtMs,
    durationMs: durationMs,
    hasScreenshot: hasScreenshot,
    screenshotPath: screenshotPath,
  );

  TaskStep copyWith({
    TaskPanelStepKind? kind,
    String? label,
    String? toolName,
    String? detail,
    TaskPanelStepStatus? status,
    int? startedAtMs,
    int? durationMs,
    bool? hasScreenshot,
    String? screenshotPath,
  }) => TaskStep(
    id: id,
    kind: kind ?? this.kind,
    label: label ?? this.label,
    toolName: toolName ?? this.toolName,
    detail: detail ?? this.detail,
    status: status ?? this.status,
    startedAtMs: startedAtMs ?? this.startedAtMs,
    durationMs: durationMs ?? this.durationMs,
    hasScreenshot: hasScreenshot ?? this.hasScreenshot,
    screenshotPath: screenshotPath ?? this.screenshotPath,
  );

  TaskPanelStep toBridge() => TaskPanelStep(
    id: id,
    kind: kind,
    label: label,
    toolName: toolName,
    detail: detail,
    status: status,
    startedAtMs: startedAtMs,
    durationMs: durationMs,
    hasScreenshot: hasScreenshot,
    screenshotPath: screenshotPath,
  );
}

class TaskActivity {
  const TaskActivity({
    this.phase = TaskPanelPhase.waitingModel,
    this.status = '正在处理',
    this.messages = const [],
    this.lastToolStatus,
    this.taskTitle,
    this.targetPackageName,
    this.targetAppName,
    this.startedAtMs = 0,
    this.stepCount = 0,
    this.steps = const [],
    this.terminalState = TaskPanelTerminalState.running,
    this.failureTitle,
    this.failureDetail,
    this.observingCapture = false,
  });

  static const maxMessages = 6;

  /// 正文片段与思考、工具同列，单轮较长的手机操作仍能保留完整的分段与针脚。
  static const maxSteps = 80;

  final TaskPanelPhase phase;
  final String status;
  final List<TaskMessage> messages;
  final String? lastToolStatus;
  final String? taskTitle;
  final String? targetPackageName;
  final String? targetAppName;
  final int startedAtMs;
  final int stepCount;
  final List<TaskStep> steps;
  final TaskPanelTerminalState terminalState;
  final String? failureTitle;
  final String? failureDetail;
  final bool observingCapture;

  String get waitingStatus => lastToolStatus ?? '正在处理';

  TaskActivity copyWith({
    TaskPanelPhase? phase,
    String? status,
    List<TaskMessage>? messages,
    String? lastToolStatus,
    String? taskTitle,
    String? targetPackageName,
    String? targetAppName,
    int? startedAtMs,
    int? stepCount,
    List<TaskStep>? steps,
    TaskPanelTerminalState? terminalState,
    String? failureTitle,
    String? failureDetail,
    bool clearFailure = false,
    bool? observingCapture,
  }) => TaskActivity(
    phase: phase ?? this.phase,
    status: status ?? this.status,
    messages: messages == null
        ? this.messages
        : List.unmodifiable(
            messages
                .skip((messages.length - maxMessages).clamp(0, messages.length))
                .map((message) => message.bounded),
          ),
    lastToolStatus: lastToolStatus ?? this.lastToolStatus,
    taskTitle: taskTitle == null
        ? this.taskTitle
        : panelSingleLine(taskTitle, limit: 120),
    targetPackageName: targetPackageName ?? this.targetPackageName,
    targetAppName: targetAppName ?? this.targetAppName,
    startedAtMs: startedAtMs ?? this.startedAtMs,
    stepCount: stepCount ?? this.stepCount,
    steps: steps == null
        ? this.steps
        : List.unmodifiable(
            steps
                .skip((steps.length - maxSteps).clamp(0, steps.length))
                .map((step) => step.bounded),
          ),
    terminalState: terminalState ?? this.terminalState,
    failureTitle: clearFailure ? null : failureTitle ?? this.failureTitle,
    failureDetail: clearFailure ? null : failureDetail ?? this.failureDetail,
    observingCapture: observingCapture ?? this.observingCapture,
  );

  TaskActivity upsert(TaskMessage value) {
    final index = messages.indexWhere((entry) => entry.id == value.id);
    final next = [...messages];
    if (index < 0) {
      next.add(value);
    } else {
      next[index] = value;
    }
    return copyWith(messages: next);
  }

  /// 按稳定 ID 原位更新或追加步骤，同时可自增总步数（不因列表截断而丢失总计数）。
  TaskActivity upsertStep(TaskStep value, {bool countAsStep = false}) {
    final index = steps.indexWhere((entry) => entry.id == value.id);
    final next = [...steps];
    var total = stepCount;
    if (index < 0) {
      next.add(value);
      if (countAsStep) total += 1;
    } else {
      next[index] = value;
    }
    return copyWith(steps: next, stepCount: total);
  }

  /// 同一次模型响应按 Part 顺序更新；保留前轮正文与已执行工具。
  TaskActivity replaceResponse(String messageId, List<TaskMessage> parts) =>
      copyWith(
        messages: [
          ...messages.where((entry) => !entry.id.startsWith('$messageId/')),
          ...parts,
        ],
      );

  TaskActivity waitForResponse() =>
      copyWith(phase: TaskPanelPhase.waitingModel, status: waitingStatus);
}

class UserActionRequest {
  const UserActionRequest({
    required this.runId,
    required this.toolCallId,
    required this.prompt,
    this.conversationId,
  });
  final String runId;
  final String toolCallId;
  final String prompt;
  final String? conversationId;
}

String panelExcerpt(String value, {int limit = 800}) {
  if (value.length <= limit) return value;
  var start = value.length - limit;
  // UTF-16 的低代理项不能独立跨越桥接边界。
  if (value.codeUnitAt(start) & 0xfc00 == 0xdc00) start++;
  return '…${value.substring(start)}';
}

/// 保留换行、从头截取，适合需要从开头阅读的正文；超出部分以省略号收尾。
String panelHead(String value, {int limit = 4000}) {
  if (value.length <= limit) return value;
  var end = limit;
  if (end > 0 && (value.codeUnitAt(end - 1) & 0xfc00) == 0xd800) end--;
  return '${value.substring(0, end).trimRight()}…';
}

/// 折叠空白并从头截断，适合标题与步骤摘要展示。
String panelSingleLine(String value, {int limit = 120}) {
  final normalized = value.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (normalized.length <= limit) return normalized;
  var end = limit;
  if (end > 0 && (normalized.codeUnitAt(end - 1) & 0xfc00) == 0xd800) {
    end--;
  }
  return '${normalized.substring(0, end)}…';
}
