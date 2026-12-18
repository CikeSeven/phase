import '../chat/turn_choreography.dart';
import '../tools/tool_executor.dart';
import '../tools/tool_presentation.dart';
import 'execution_api.g.dart';
import 'message_notification_formatter.dart';
import 'task_activity.dart';

/// 将运行状态、步骤与工具确认映射为灵动岛通知快照的纯函数工具。
///
/// 职责边界：
/// - 输入：会话标识、标题、[TaskActivity]、思考小节标题、待确认项与终态摘要。
/// - 输出：已脱敏、字段长度受控的 [LiveIslandRunSnapshot] 及相等性比较（避免无变化重复 notify）。
/// - 副作用：无。
abstract final class LiveIslandMapper {
  static const int _maxSegments = 24;
  static const int _maxPrimaryChars = 88;
  static const int _maxConfirmationChars = 96;

  static final RegExp _bearerSecretPattern = RegExp(
    r'(Bearer\s+)[A-Za-z0-9._\-+/=]{8,}',
    caseSensitive: false,
  );
  static final RegExp _keyValueSecretPattern = RegExp(
    r'((?:api[_-]?key|token|secret|password|passwd|auth|cookie)\s*[=:]\s*)([^\s&;,"'
    "'"
    ']+)',
    caseSensitive: false,
  );
  static final RegExp _skTokenPattern = RegExp(
    r'\b(?:sk|pk|ghp|gho|glpat|xoxb|xoxp)-[A-Za-z0-9_\-]{12,}\b',
  );

  /// 构造进行中或待确认状态的灵动岛快照。
  static LiveIslandRunSnapshot buildActiveSnapshot({
    required String runId,
    required String conversationId,
    required String conversationTitle,
    required TaskActivity activity,
    required bool isDeviceRun,
    String? thinkingHeading,
    ToolConfirmationRequest? confirmation,
  }) {
    final title = MessageNotificationFormatter.conversationTitle(
      conversationTitle,
    );
    final segments = buildSegments(activity.steps);
    final stepCount = _effectiveStepCount(activity);
    final summary = buildRoundSummary(activity.steps);

    if (confirmation != null && confirmation.record.runId == runId) {
      final toolLabel = ToolPresentation.toolLabel(
        confirmation.record.toolName,
      );
      final confirmSummary = _buildConfirmationSummary(confirmation);
      return LiveIslandRunSnapshot(
        runId: runId,
        conversationId: conversationId,
        title: title,
        phase: LiveIslandPhase.awaitingConfirmation,
        stepCount: stepCount,
        primaryText: confirmSummary,
        secondaryText: summary,
        segments: segments,
        startedAtMs: activity.startedAtMs,
        confirmation: LiveIslandConfirmation(
          runId: runId,
          toolCallId: confirmation.record.id,
          toolLabel: toolLabel,
          summary: confirmSummary,
          expiresAtMs: confirmation.expiresAt?.millisecondsSinceEpoch ?? 0,
        ),
      );
    }

    final latestToolStep = _latestToolStep(activity.steps);
    final isOperatingDevice =
        isDeviceRun &&
        (activity.phase == TaskPanelPhase.executingTool ||
            activity.phase == TaskPanelPhase.preparingTool) &&
        _isDeviceTool(latestToolStep?.toolName);

    final LiveIslandPhase phase;
    final String primaryText;
    if (isOperatingDevice) {
      phase = LiveIslandPhase.operatingDevice;
      primaryText = _formatToolStepPrimary(
        latestToolStep,
        fallback: activity.status,
      );
    } else if (activity.phase == TaskPanelPhase.executingTool ||
        activity.phase == TaskPanelPhase.preparingTool) {
      phase = LiveIslandPhase.executingTool;
      primaryText = _formatToolStepPrimary(
        latestToolStep,
        fallback: activity.status,
      );
    } else {
      phase = LiveIslandPhase.thinking;
      // 思考态正文仅使用小节标题，绝不外泄推理原文。
      final heading = thinkingHeading?.trim();
      primaryText = (heading != null && heading.isNotEmpty)
          ? _clamp(redactSensitive(heading), _maxPrimaryChars)
          : (activity.phase == TaskPanelPhase.responding ? '正在整理回复' : '正在思考');
    }

    return LiveIslandRunSnapshot(
      runId: runId,
      conversationId: conversationId,
      title: title,
      phase: phase,
      stepCount: stepCount,
      primaryText: primaryText,
      secondaryText: summary,
      segments: segments,
      startedAtMs: activity.startedAtMs,
    );
  }

  /// 构造已完成态（4 秒留岛展示）快照。
  static LiveIslandRunSnapshot buildCompletedSnapshot({
    required String runId,
    required String conversationId,
    required String conversationTitle,
    required TaskActivity activity,
    required String summaryBody,
    required int nowMs,
  }) {
    final title = MessageNotificationFormatter.conversationTitle(
      conversationTitle,
    );
    final durationMs = activity.startedAtMs > 0
        ? (nowMs - activity.startedAtMs).clamp(0, 24 * 3600 * 1000)
        : 0;
    final cleanSummary =
        MessageNotificationFormatter.ongoingSingleLine(summaryBody) ??
        MessageNotificationFormatter.completedFallback;
    return LiveIslandRunSnapshot(
      runId: runId,
      conversationId: conversationId,
      title: title,
      phase: LiveIslandPhase.completed,
      stepCount: _effectiveStepCount(activity),
      primaryText: _clamp(redactSensitive(cleanSummary), _maxPrimaryChars),
      secondaryText: buildRoundSummary(activity.steps),
      segments: buildSegments(activity.steps),
      startedAtMs: activity.startedAtMs,
      durationMs: durationMs,
    );
  }

  /// 按设计稿针脚语义将步骤映射为 ProgressStyle 分段列表。
  static List<LiveIslandSegmentKind> buildSegments(List<TaskStep> steps) {
    final result = <LiveIslandSegmentKind>[];
    for (final step in steps) {
      switch (step.kind) {
        case TaskPanelStepKind.thinking:
          result.add(LiveIslandSegmentKind.think);
        case TaskPanelStepKind.tool:
          if (step.status == TaskPanelStepStatus.failed) {
            result.add(LiveIslandSegmentKind.fail);
          } else {
            final stitch = stitchKindForTool(step.toolName ?? '');
            result.add(switch (stitch) {
              StitchKind.think => LiveIslandSegmentKind.think,
              StitchKind.read => LiveIslandSegmentKind.read,
              StitchKind.edit => LiveIslandSegmentKind.edit,
              StitchKind.fail => LiveIslandSegmentKind.fail,
              StitchKind.act ||
              StitchKind.mute ||
              StitchKind.gap ||
              StitchKind.cur => LiveIslandSegmentKind.act,
            });
          }
        case TaskPanelStepKind.text:
        case TaskPanelStepKind.waitingUser:
          break;
      }
    }
    if (result.length > _maxSegments) {
      return result.sublist(result.length - _maxSegments);
    }
    return result;
  }

  /// 汇总本回合已读、已改、已执行命令计数，供展开卡第二行展示。
  static String? buildRoundSummary(List<TaskStep> steps) {
    var readCount = 0;
    var editCount = 0;
    var commandCount = 0;
    for (final step in steps) {
      if (step.kind != TaskPanelStepKind.tool) continue;
      final name = step.toolName ?? '';
      if (name == 'read_file' ||
          name == 'list_files' ||
          name == 'grep' ||
          name == 'find') {
        readCount++;
      } else if (name == 'edit_file' || name == 'write_file') {
        editCount++;
      } else if (name == 'shell' || name == 'android_shell') {
        commandCount++;
      }
    }
    final parts = <String>[
      if (readCount > 0) '读 $readCount 个文件',
      if (editCount > 0) '改 $editCount 个文件',
      if (commandCount > 0) '$commandCount 条命令',
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  /// 脱敏命令、参数与摘要中的密钥/令牌字段。
  static String redactSensitive(String input) {
    var output = input.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (output.isEmpty) return '';
    output = output.replaceAllMapped(
      _bearerSecretPattern,
      (m) => '${m.group(1)}[已脱敏]',
    );
    output = output.replaceAllMapped(
      _keyValueSecretPattern,
      (m) => '${m.group(1)}[已脱敏]',
    );
    output = output.replaceAll(_skTokenPattern, '[已脱敏]');
    return output;
  }

  /// 比较两份快照在通知可见字段上是否一致，避免无变化重复 notify。
  static bool snapshotEquals(
    LiveIslandRunSnapshot? a,
    LiveIslandRunSnapshot? b,
  ) {
    if (identical(a, b)) return true;
    if (a == null || b == null) return false;
    if (a.runId != b.runId ||
        a.conversationId != b.conversationId ||
        a.title != b.title ||
        a.phase != b.phase ||
        a.stepCount != b.stepCount ||
        a.primaryText != b.primaryText ||
        a.secondaryText != b.secondaryText ||
        a.durationMs != b.durationMs ||
        a.segments.length != b.segments.length) {
      return false;
    }
    for (var i = 0; i < a.segments.length; i++) {
      if (a.segments[i] != b.segments[i]) return false;
    }
    final ca = a.confirmation;
    final cb = b.confirmation;
    if (ca == null && cb == null) return true;
    if (ca == null || cb == null) return false;
    return ca.runId == cb.runId &&
        ca.toolCallId == cb.toolCallId &&
        ca.toolLabel == cb.toolLabel &&
        ca.summary == cb.summary &&
        ca.expiresAtMs == cb.expiresAtMs;
  }

  static int _effectiveStepCount(TaskActivity activity) {
    if (activity.stepCount > 0) return activity.stepCount;
    final toolSteps = activity.steps
        .where((s) => s.kind == TaskPanelStepKind.tool)
        .length;
    return toolSteps;
  }

  static TaskStep? _latestToolStep(List<TaskStep> steps) {
    for (var i = steps.length - 1; i >= 0; i--) {
      if (steps[i].kind == TaskPanelStepKind.tool) return steps[i];
    }
    return null;
  }

  static bool _isDeviceTool(String? toolName) => const {
    'open_app',
    'inspect_ui',
    'click_node',
    'scroll',
    'input_text',
    'capture_screen',
    'perform_gestures',
    'shizuku_display',
    'root_display',
    'root_device',
  }.contains(toolName);

  static String _formatToolStepPrimary(
    TaskStep? step, {
    required String fallback,
  }) {
    if (step == null) {
      return _clamp(redactSensitive(fallback), _maxPrimaryChars);
    }
    final label = step.label.trim();
    final detail = step.detail == null ? '' : redactSensitive(step.detail!);
    if (detail.isEmpty) {
      return _clamp(
        label.isEmpty ? redactSensitive(fallback) : label,
        _maxPrimaryChars,
      );
    }
    if (label.isEmpty || detail.startsWith(label)) {
      return _clamp(detail, _maxPrimaryChars);
    }
    return _clamp('$label · $detail', _maxPrimaryChars);
  }

  static String _buildConfirmationSummary(ToolConfirmationRequest request) {
    final record = request.record;
    if (record.toolName == 'shell' || record.toolName == 'android_shell') {
      final command = (record.arguments['command'] as String?)?.trim();
      if (command != null && command.isNotEmpty) {
        return _clamp('\$ ${redactSensitive(command)}', _maxConfirmationChars);
      }
    }
    final summary = redactSensitive(request.summary);
    if (summary.isNotEmpty) {
      return _clamp(summary, _maxConfirmationChars);
    }
    final target = record.target == null ? '' : redactSensitive(record.target!);
    if (target.isNotEmpty) {
      return _clamp(target, _maxConfirmationChars);
    }
    return ToolPresentation.toolLabel(record.toolName);
  }

  static String _clamp(String value, int maxRunes) {
    final runes = value.runes.toList(growable: false);
    if (runes.length <= maxRunes) return value;
    return '${String.fromCharCodes(runes.take(maxRunes)).trimRight()}…';
  }
}
