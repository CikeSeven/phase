import 'dart:async';
import 'dart:io' show Platform;

import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/error/failure.dart';
import '../../../core/native/phase_core.dart';
import '../../../core/native/phase_net_client.dart';
import '../../../core/utils/logger.dart';
import '../../../data/models/tool_call_record.dart';
import '../../../data/models/execution_scope.dart';
import '../mcp/mcp_secret_request.dart';
import '../tools/ask_question_models.dart';
import '../tools/tool.dart';
import '../tools/tool_executor.dart';
import '../tools/tool_presentation.dart';
import 'channel_driver.dart';
import 'execution_api.g.dart';
import 'live_island_mapper.dart';
import 'message_notification_formatter.dart';
import 'task_activity.dart';

part 'execution_controller.g.dart';

class ExecutionState {
  const ExecutionState({
    this.runId,
    this.confirmation,
    this.secretInput,
    this.foreground = true,
    this.failure,
    this.activity = const TaskActivity(),
    this.activities = const {},
    this.activeRunIds = const {},
    this.userAction,
    this.userQuestions = const {},
  });
  final String? runId;
  final ToolConfirmationRequest? confirmation;
  final McpSecretInputRequest? secretInput;
  final bool foreground;
  final Failure? failure;
  final TaskActivity activity;
  final Map<String, TaskActivity> activities;
  final Set<String> activeRunIds;
  final UserActionRequest? userAction;
  final Map<String, AskQuestionRequest> userQuestions;

  AskQuestionRequest? questionForToolCall(String toolCallId) =>
      userQuestions[toolCallId];

  AskQuestionRequest? questionForRun(String targetRunId) {
    for (final request in userQuestions.values) {
      if (request.runId == targetRunId) return request;
    }
    return null;
  }

  AskQuestionRequest? get activeQuestion =>
      userQuestions.isEmpty ? null : userQuestions.values.first;

  ExecutionState copyWith({
    ToolConfirmationRequest? confirmation,
    bool clearConfirmation = false,
    McpSecretInputRequest? secretInput,
    bool clearSecretInput = false,
    bool? foreground,
    Failure? failure,
    TaskActivity? activity,
    Map<String, TaskActivity>? activities,
    Set<String>? activeRunIds,
    String? runId,
    bool clearRunId = false,
    UserActionRequest? userAction,
    bool clearUserAction = false,
    Map<String, AskQuestionRequest>? userQuestions,
  }) => ExecutionState(
    runId: clearRunId ? null : runId ?? this.runId,
    confirmation: clearConfirmation ? null : confirmation ?? this.confirmation,
    secretInput: clearSecretInput ? null : secretInput ?? this.secretInput,
    foreground: foreground ?? this.foreground,
    failure: failure ?? this.failure,
    activity: activity ?? this.activity,
    activities: activities ?? this.activities,
    activeRunIds: activeRunIds ?? this.activeRunIds,
    userAction: clearUserAction ? null : userAction ?? this.userAction,
    userQuestions: userQuestions ?? this.userQuestions,
  );
}

/// 根任务的用户控制，与页面/Activity 的挂接无关。决定由 ToolExecutor 落库。
@Riverpod(keepAlive: true)
class ExecutionController extends _$ExecutionController {
  TaskActivity get activity =>
      ref.mounted ? state.activity : const TaskActivity();

  final _stops = <String, void Function()>{};
  final _parentRuns = <String, String>{};
  final _childTaskTitles = <String, String>{};
  Timer? _expiry;
  final _nativeRuns = <String>{};
  final _deviceRuns = <String>{};
  final _scopes = <String, ExecutionScope>{};
  final _runConversations = <String, String>{};
  final _agentRuns = <String>{};
  final _runTitles = <String, String>{};
  final _thinkingHeadings = <String, String?>{};
  final _lastLiveIslandSnapshots = <String, LiveIslandRunSnapshot>{};
  final _lastNotificationPreview = <String, String?>{};
  final _pendingNotificationPreview = <String, String?>{};
  final _notificationTimers = <String, Timer>{};
  static const _notificationThrottle = Duration(milliseconds: 600);
  final _stoppedRuns = <String>{};
  final _nativeStopReasons = <String, (String title, String detail)>{};
  int? _pausedAtMs;
  bool get _deviceTask => state.runId != null;
  Future<void> _nativeUpdates = Future.value();
  StreamSubscription<NativeExecutionEvent>? _nativeSubscription;
  Completer<bool>? _continue;
  Timer? _panelTimer;
  bool _panelQueued = false;
  bool? _darkTheme;
  final _runMessageHandlers =
      <String, Future<void> Function(String, RunCancellation)>{};
  Future<void> Function(String, RunCancellation)? _panelMessageHandler;
  String? _panelRunId;
  NativePanelMessage? _pendingPanelMessage;
  final _confirmationQueue = <_QueuedConfirmation>[];
  _QueuedConfirmation? _activeConfirmation;
  Completer<McpSecretInputResult>? _secretCompleter;
  final _questionCompleters = <String, _PendingQuestion>{};
  final _resumeWake = StreamController<void>.broadcast();

  /// 前台恢复或网络重新可用时发出唤醒信号，便于正在退避的传输重试立即恢复。
  Stream<void> resumeWakeStream() => _resumeWake.stream;

  void _notifyResumeWake() {
    if (!_resumeWake.isClosed) _resumeWake.add(null);
  }

  TaskActivity activityFor(String runId) => ref.mounted
      ? state.activities[runId] ?? const TaskActivity()
      : const TaskActivity();

  bool isChildRun(String runId) => _parentRuns.containsKey(runId);

  String? parentRunIdOf(String runId) => _parentRuns[runId];

  String? childTaskTitleOf(String runId) => _childTaskTitles[runId];

  /// 沿父子链找到根运行并停止，确保在子任务确认底板点「停止任务」时父子一并收口。
  void stopRootRun(String runId) {
    var root = runId;
    final visited = <String>{};
    while (_parentRuns.containsKey(root) && visited.add(root)) {
      root = _parentRuns[root]!;
    }
    stopRun(root);
  }

  @override
  ExecutionState build() {
    ref.onDispose(() {
      _expiry?.cancel();
      _panelTimer?.cancel();
      for (final timer in _notificationTimers.values) {
        timer.cancel();
      }
      _notificationTimers.clear();
      _pendingNotificationPreview.clear();
      _lastNotificationPreview.clear();
      _runConversations.clear();
      _agentRuns.clear();
      _runTitles.clear();
      _thinkingHeadings.clear();
      _lastLiveIslandSnapshots.clear();
      _completeContinue(false);
      for (final stop in _stops.values) {
        stop();
      }
      _resolveActiveConfirmation(ToolDecision.expired);
      _resolveSecretInput(const McpSecretInputResult.cancelled());
      for (final entry in _questionCompleters.values) {
        if (!entry.result.isCompleted) {
          entry.result.complete(const AskQuestionResponse.cancelled());
        }
      }
      _questionCompleters.clear();
      _pendingPanelMessage?.cancellation.cancel();
      _pendingPanelMessage?.complete('任务已结束，请返回相月重试');
      unawaited(_nativeSubscription?.cancel());
      unawaited(_resumeWake.close());
    });
    return const ExecutionState();
  }

  void beginRun(
    String runId, {
    required void Function() stop,
    String? parentRunId,
    String? conversationId,
    bool isAgentMode = false,
    String? conversationTitle,
    ExecutionScope scope = const ExecutionScope(),
    bool? darkTheme,
    String? taskTitle,
    int? startedAtMs,
    Future<void> Function(String, RunCancellation)? onPanelMessage,
  }) {
    if (state.activeRunIds.contains(runId)) {
      throw const OperationFailure('此运行已注册');
    }
    _stops[runId] = stop;
    if (parentRunId != null) {
      _parentRuns[runId] = parentRunId;
      if (taskTitle != null && taskTitle.trim().isNotEmpty) {
        _childTaskTitles[runId] = panelSingleLine(taskTitle, limit: 80);
      }
    } else if (conversationId != null && conversationId.isNotEmpty) {
      _runConversations[runId] = conversationId;
      if (isAgentMode) {
        _agentRuns.add(runId);
      }
      if (conversationTitle != null && conversationTitle.trim().isNotEmpty) {
        _runTitles[runId] = conversationTitle.trim();
      }
    }
    _scopes[runId] = scope;
    if (onPanelMessage != null) _runMessageHandlers[runId] = onPanelMessage;
    _stoppedRuns.remove(runId);
    _nativeStopReasons.remove(runId);
    _darkTheme = darkTheme;
    final initialActivity = TaskActivity(
      taskTitle: taskTitle == null || taskTitle.trim().isEmpty
          ? null
          : panelSingleLine(taskTitle, limit: 120),
      startedAtMs: startedAtMs ?? DateTime.now().millisecondsSinceEpoch,
    );
    state = state.copyWith(
      activeRunIds: {...state.activeRunIds, runId},
      activities: {...state.activities, runId: initialActivity},
    );
  }

  /// Android 上为所有模型运行启用共享任务服务，保证切到后台时进程保持活跃。
  Future<void> ensureBackgroundHost(String runId) async {
    if (Platform.isAndroid) {
      await ensureDeviceHost(runId, deviceTask: false);
    }
  }

  Future<void> ensureDeviceHost(String runId, {bool deviceTask = true}) async {
    if (!state.activeRunIds.contains(runId) || _stoppedRuns.contains(runId)) {
      throw const ExecutionFailure(ExecutionFailureCode.cancelled);
    }
    if (deviceTask && state.runId != null && state.runId != runId) {
      final holder = state.runId!;
      if (_parentRuns[runId] == holder) {
        // 父运行在等待子代理期间让渡主屏设备队列，子运行结束后归还空闲槽位供父运行再申请。
        final driver = ref.read(channelDriverProvider);
        if (_nativeRuns.contains(holder)) {
          await driver.endRun(holder);
        }
        _nativeRuns.remove(holder);
        _deviceRuns.remove(holder);
        if (_panelRunId == holder) {
          _panelRunId = null;
          _panelMessageHandler = null;
        }
        if (ref.mounted) {
          state = state.copyWith(clearRunId: true);
        }
      } else {
        throw const OperationFailure('其他会话正在操作设备，请等待其完成后重试');
      }
    }
    if (_nativeRuns.contains(runId) &&
        (!deviceTask || _deviceRuns.contains(runId))) {
      return;
    }
    try {
      final driver = ref.read(channelDriverProvider);
      _nativeSubscription ??= driver.events.listen(_onNativeEvent);
      await driver.startRun(
        runId,
        scope: _scopes[runId] ?? const ExecutionScope(),
        deviceTask: deviceTask,
        conversationId: _runConversations[runId],
        isAgentMode: _agentRuns.contains(runId),
        conversationTitle: _runTitles[runId],
      );
      if (!ref.mounted ||
          !state.activeRunIds.contains(runId) ||
          _stoppedRuns.contains(runId)) {
        await driver.endRun(runId);
        throw const ExecutionFailure(ExecutionFailureCode.cancelled);
      }
      _nativeRuns.add(runId);
      _syncLiveIslandForRun(runId);
      final cachedPreview = _pendingNotificationPreview.remove(runId);
      if (cachedPreview != null && cachedPreview.isNotEmpty) {
        _dispatchNotificationPreview(runId, cachedPreview);
      }
      if (deviceTask) {
        _deviceRuns.add(runId);
        state = state.copyWith(runId: runId, activity: activityFor(runId));
        _panelRunId = runId;
        _panelMessageHandler = _runMessageHandlers[runId];
        _syncNative();
      }
      _syncPanel();
    } on Failure catch (failure) {
      // 准备失败尚未派发动作，交给工具结果回填；明确的 NativeStop 仍停止根任务。
      _nativeRuns.remove(runId);
      _deviceRuns.remove(runId);
      if (ref.mounted) {
        state = state.copyWith(failure: failure);
      }
      rethrow;
    }
  }

  Future<void> endRun(
    String runId, {
    TaskPanelTerminalState terminalState = TaskPanelTerminalState.completed,
    String? failureTitle,
    String? failureDetail,
  }) async {
    if (!ref.mounted || !state.activeRunIds.contains(runId)) return;
    _stoppedRuns.add(runId);
    final isDeviceRun = state.runId == runId;
    final nativeStop = _nativeStopReasons.remove(runId);
    final effectiveTerminal = nativeStop != null
        ? TaskPanelTerminalState.failed
        : terminalState;
    final effectiveFailureTitle = failureTitle ?? nativeStop?.$1;
    final effectiveFailureDetail = failureDetail ?? nativeStop?.$2;
    if (isDeviceRun) {
      _panelTimer?.cancel();
      _panelTimer = null;
      final current = state.activity;
      final finalizedSteps = [
        for (final step in current.steps)
          if (step.status == TaskPanelStepStatus.running ||
              step.status == TaskPanelStepStatus.awaitingConfirmation)
            step.copyWith(
              status: switch (effectiveTerminal) {
                TaskPanelTerminalState.stopped => TaskPanelStepStatus.cancelled,
                TaskPanelTerminalState.failed => TaskPanelStepStatus.failed,
                _ => TaskPanelStepStatus.succeeded,
              },
              durationMs:
                  step.durationMs ??
                  (step.startedAtMs > 0
                      ? (DateTime.now().millisecondsSinceEpoch -
                                step.startedAtMs)
                            .clamp(0, 3600000)
                      : null),
            )
          else
            step,
      ];
      final terminalActivity = current.copyWith(
        steps: finalizedSteps,
        terminalState: effectiveTerminal,
        failureTitle: effectiveFailureTitle,
        failureDetail: effectiveFailureDetail,
        observingCapture: false,
      );
      state = state.copyWith(
        activity: terminalActivity,
        activities: {...state.activities, runId: terminalActivity},
      );
      _syncPanel(force: true);
    }
    if (state.confirmation?.record.runId == runId) {
      _resolveActiveConfirmation(ToolDecision.expired);
    }
    for (final queued in _confirmationQueue.where(
      (entry) => entry.request.record.runId == runId,
    )) {
      if (!queued.result.isCompleted) {
        queued.result.complete(ToolDecision.expired);
      }
    }
    _confirmationQueue.removeWhere(
      (entry) => entry.request.record.runId == runId,
    );
    if (_continue?.isCompleted == false && state.userAction?.runId == runId) {
      _continue!.complete(false);
    }
    _cancelQuestionsForRun(runId);
    _stops.remove(runId);
    _parentRuns.remove(runId);
    _childTaskTitles.remove(runId);
    _runMessageHandlers.remove(runId);
    _scopes.remove(runId);
    _notificationTimers.remove(runId)?.cancel();
    _pendingNotificationPreview.remove(runId);
    _lastNotificationPreview.remove(runId);
    _runConversations.remove(runId);
    _agentRuns.remove(runId);
    _runTitles.remove(runId);
    _thinkingHeadings.remove(runId);
    _lastLiveIslandSnapshots.remove(runId);
    try {
      if (_nativeRuns.contains(runId)) {
        await _nativeUpdates;
        if (ref.mounted) {
          await ref.read(channelDriverProvider).endRun(runId);
        }
      }
    } finally {
      _nativeRuns.remove(runId);
      _deviceRuns.remove(runId);
      if (isDeviceRun) _pausedAtMs = null;
      if (_panelRunId == runId) {
        _panelRunId = null;
        _panelMessageHandler = null;
      }
      if (_pendingPanelMessage?.runId == runId) {
        _pendingPanelMessage?.cancellation.cancel();
      }
      if (ref.mounted) {
        final confirmations = state.confirmation?.record.runId == runId;
        final userAction = state.userAction?.runId == runId;
        final nextQuestions = {
          for (final entry in state.userQuestions.entries)
            if (entry.value.runId != runId) entry.key: entry.value,
        };
        state = state.copyWith(
          activeRunIds: {...state.activeRunIds}..remove(runId),
          activities: {...state.activities}..remove(runId),
          clearRunId: isDeviceRun,
          activity: isDeviceRun ? const TaskActivity() : null,
          clearConfirmation: confirmations,
          clearUserAction: userAction,
          userQuestions: nextQuestions,
        );
      }
      _stoppedRuns.remove(runId);
    }
  }

  static bool _isExpired(DateTime? expiresAt) =>
      expiresAt != null && !expiresAt.isAfter(DateTime.now());

  Future<ToolDecision> confirm(
    ToolConfirmationRequest request,
    RunCancellation cancellation,
  ) async {
    if (!state.activeRunIds.contains(request.record.runId) ||
        _stoppedRuns.contains(request.record.runId) ||
        cancellation.isCancelled ||
        _isExpired(request.expiresAt)) {
      return ToolDecision.expired;
    }
    final queued = _QueuedConfirmation(request, cancellation);
    _confirmationQueue.add(queued);
    _activateNextConfirmation();
    _syncLiveIslandForRun(request.record.runId);
    try {
      return await Future.any([
        queued.result.future,
        cancellation.whenCancelled.then((_) => ToolDecision.expired),
      ]);
    } finally {
      if (identical(_activeConfirmation, queued)) {
        _resolveActiveConfirmation(ToolDecision.expired);
      } else {
        _confirmationQueue.remove(queued);
        if (!queued.result.isCompleted) {
          queued.result.complete(ToolDecision.expired);
        }
      }
    }
  }

  /// 两端都只提交固定调用的决定；旧面板、重复提交与过期批准不会影响新调用。
  bool decide(String runId, String toolCallId, ToolDecision decision) {
    final request = state.confirmation;
    if (_stoppedRuns.contains(runId) ||
        !state.activeRunIds.contains(runId) ||
        request == null ||
        request.record.runId != runId ||
        request.record.id != toolCallId ||
        _activeConfirmation == null ||
        _activeConfirmation!.result.isCompleted) {
      return false;
    }
    if (_isExpired(request.expiresAt)) {
      _resolveActiveConfirmation(ToolDecision.expired);
      return false;
    }
    _resolveActiveConfirmation(decision);
    return true;
  }

  /// 运行中途切到放行后，自动放行该运行正在等待（含排队中）的确认项。
  bool approvePending(String runId, String toolCallId) {
    if (_stoppedRuns.contains(runId) || !state.activeRunIds.contains(runId)) {
      return false;
    }
    final active = state.confirmation;
    if (active != null &&
        active.record.runId == runId &&
        active.record.id == toolCallId) {
      return decide(runId, toolCallId, ToolDecision.approved);
    }
    final index = _confirmationQueue.indexWhere(
      (entry) =>
          entry.request.record.runId == runId &&
          entry.request.record.id == toolCallId,
    );
    if (index < 0) return false;
    final queued = _confirmationQueue.removeAt(index);
    if (queued.result.isCompleted) return false;
    if (_isExpired(queued.request.expiresAt)) {
      queued.result.complete(ToolDecision.expired);
      return false;
    }
    queued.result.complete(ToolDecision.approved);
    return true;
  }

  /// 收到用户引导消息时，仅解除该运行正在等待的用户确认、提问、人工接管或凭据输入，
  /// 不把运行标记为停止，使循环得以跳过阻塞并立即响应新引导。
  bool interruptPendingUserInteraction(String runId) {
    if (!state.activeRunIds.contains(runId) || _stoppedRuns.contains(runId)) {
      return false;
    }
    var interrupted = false;
    if (state.userAction?.runId == runId) {
      _completeContinue(false);
      interrupted = true;
    }
    if (state.secretInput?.runId == runId) {
      _resolveSecretInput(const McpSecretInputResult.cancelled());
      interrupted = true;
    }
    if (_questionCompleters.values.any((item) => item.request.runId == runId)) {
      _cancelQuestionsForRun(runId);
      interrupted = true;
    }
    if (state.confirmation?.record.runId == runId) {
      _resolveActiveConfirmation(ToolDecision.rejected);
      interrupted = true;
    }
    final matchingQueued = _confirmationQueue
        .where((entry) => entry.request.record.runId == runId)
        .toList();
    if (matchingQueued.isNotEmpty) {
      for (final queued in matchingQueued) {
        if (!queued.result.isCompleted) {
          queued.result.complete(ToolDecision.rejected);
        }
      }
      _confirmationQueue.removeWhere(
        (entry) => entry.request.record.runId == runId,
      );
      interrupted = true;
    }
    return interrupted;
  }

  void stopRun(String runId) {
    if (!state.activeRunIds.contains(runId) || !_stoppedRuns.add(runId)) {
      return;
    }
    if (state.userAction?.runId == runId) _completeContinue(false);
    if (state.secretInput?.runId == runId) {
      _resolveSecretInput(const McpSecretInputResult.cancelled());
    }
    _cancelQuestionsForRun(runId);
    if (state.confirmation?.record.runId == runId) {
      _resolveActiveConfirmation(ToolDecision.expired);
    }
    for (final queued in _confirmationQueue.where(
      (entry) => entry.request.record.runId == runId,
    )) {
      if (!queued.result.isCompleted) {
        queued.result.complete(ToolDecision.expired);
      }
    }
    _confirmationQueue.removeWhere(
      (entry) => entry.request.record.runId == runId,
    );
    // 级联停止该父运行下的活跃子运行，确保子模型流、确认与原生动作同步取消。
    final childIds = [
      for (final entry in _parentRuns.entries)
        if (entry.value == runId) entry.key,
    ];
    for (final childId in childIds) {
      stopRun(childId);
    }
    _stops[runId]?.call();
  }

  void setForeground(bool foreground) {
    if (state.foreground == foreground) return;
    state = state.copyWith(foreground: foreground);
    if (foreground) _notifyResumeWake();
    _syncNative();
  }

  void _activateNextConfirmation() {
    if (_activeConfirmation != null) return;
    while (_confirmationQueue.isNotEmpty) {
      final next = _confirmationQueue.removeAt(0);
      final runId = next.request.record.runId;
      if (next.cancellation.isCancelled ||
          _stoppedRuns.contains(runId) ||
          !state.activeRunIds.contains(runId) ||
          _isExpired(next.request.expiresAt)) {
        if (!next.result.isCompleted) {
          next.result.complete(ToolDecision.expired);
        }
        continue;
      }
      _activeConfirmation = next;
      _expiry?.cancel();
      _expiry = null;
      if (next.request.expiresAt case final expiresAt?) {
        _expiry = Timer(
          expiresAt.difference(DateTime.now()),
          () => _resolveActiveConfirmation(ToolDecision.expired),
        );
      }
      var nextActivity = state.activity;
      var nextActivities = state.activities;
      if (runId == state.runId) {
        final rec = next.request.record;
        final targetMeta = _extractConfirmationTarget(
          rec,
          ref.read(channelDriverProvider).latestSnapshot,
        );
        nextActivity = nextActivity
            .copyWith(
              observingCapture: false,
              targetPackageName: targetMeta.packageName,
            )
            .upsertStep(
              TaskStep(
                id: 'tool/${rec.id}',
                kind: TaskPanelStepKind.tool,
                label: ToolPresentation.toolLabel(rec.toolName),
                toolName: rec.toolName,
                detail:
                    targetMeta.nodeLabel ?? rec.target ?? next.request.summary,
                status: TaskPanelStepStatus.awaitingConfirmation,
                startedAtMs: DateTime.now().millisecondsSinceEpoch,
              ),
              countAsStep: true,
            );
        nextActivities = {...nextActivities, runId: nextActivity};
      }
      state = state.copyWith(
        confirmation: next.request,
        activity: nextActivity,
        activities: nextActivities,
      );
      _syncNative();
      _syncLiveIslandForRun(runId);
      if (runId == state.runId) _syncPanel(force: true);
      return;
    }
  }

  void _resolveActiveConfirmation(ToolDecision decision) {
    final active = _activeConfirmation;
    if (active == null) return;
    _expiry?.cancel();
    _expiry = null;
    _activeConfirmation = null;
    if (!active.result.isCompleted) active.result.complete(decision);
    if (ref.mounted &&
        state.confirmation?.record.id == active.request.record.id) {
      state = state.copyWith(clearConfirmation: true);
      _syncNative();
    }
    _syncLiveIslandForRun(active.request.record.runId);
    _activateNextConfirmation();
  }

  /// 挂起当前工具调用，展示安全凭据输入底板；提交结果仅交付调用方，不落消息/日志。
  Future<McpSecretInputResult> requestSecretInput(
    McpSecretInputRequest request,
    RunCancellation cancellation,
  ) async {
    if (!state.activeRunIds.contains(request.runId) ||
        _stoppedRuns.contains(request.runId) ||
        cancellation.isCancelled) {
      return const McpSecretInputResult.cancelled();
    }
    _resolveSecretInput(const McpSecretInputResult.cancelled());
    final completer = Completer<McpSecretInputResult>();
    _secretCompleter = completer;
    state = state.copyWith(secretInput: request);
    try {
      return await Future.any([
        completer.future,
        cancellation.whenCancelled.then(
          (_) => const McpSecretInputResult.cancelled(),
        ),
      ]);
    } finally {
      if (identical(_secretCompleter, completer)) {
        _resolveSecretInput(const McpSecretInputResult.cancelled());
      }
    }
  }

  bool submitSecretInput(
    String runId,
    String toolCallId,
    McpSecretInputResult result,
  ) {
    final active = state.secretInput;
    if (active == null ||
        active.runId != runId ||
        active.toolCallId != toolCallId) {
      return false;
    }
    _resolveSecretInput(result);
    return true;
  }

  bool cancelSecretInput(String runId, String toolCallId) => submitSecretInput(
    runId,
    toolCallId,
    const McpSecretInputResult.cancelled(),
  );

  void _resolveSecretInput(McpSecretInputResult result) {
    final completer = _secretCompleter;
    _secretCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete(result);
    }
    if (ref.mounted && state.secretInput != null) {
      state = state.copyWith(clearSecretInput: true);
    }
  }

  /// 挂起当前工具调用，在消息列表卡片内等待用户回答结构化问题。
  Future<AskQuestionResponse> askQuestion(
    AskQuestionRequest request,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    if (!state.activeRunIds.contains(request.runId) ||
        _stoppedRuns.contains(request.runId)) {
      throw const ToolCancelled();
    }
    final previous = _questionCompleters.remove(request.toolCallId);
    if (previous != null && !previous.result.isCompleted) {
      previous.result.complete(const AskQuestionResponse.cancelled());
    }
    final pending = _PendingQuestion(request);
    _questionCompleters[request.toolCallId] = pending;
    final isDeviceRun = state.runId == request.runId;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final currentActivity = activityFor(request.runId);
    final updatedActivity = currentActivity.upsertStep(
      TaskStep(
        id: 'ask/${request.toolCallId}',
        kind: TaskPanelStepKind.waitingUser,
        label: '等你回答',
        status: TaskPanelStepStatus.running,
        startedAtMs: nowMs,
      ),
      countAsStep: true,
    );
    state = state.copyWith(
      userQuestions: {...state.userQuestions, request.toolCallId: request},
      activities: {...state.activities, request.runId: updatedActivity},
      activity: isDeviceRun ? updatedActivity : null,
    );
    if (isDeviceRun) _syncPanel(force: true);
    try {
      final response = await Future.any([
        pending.result.future,
        cancellation.whenCancelled.then(
          (_) => const AskQuestionResponse.cancelled(),
        ),
      ]);
      cancellation.throwIfCancelled();
      return response;
    } finally {
      final isStillOwner = identical(
        _questionCompleters[request.toolCallId],
        pending,
      );
      if (isStillOwner) {
        _questionCompleters.remove(request.toolCallId);
      }
      if (ref.mounted) {
        final shouldRemoveQuestion =
            isStillOwner && state.userQuestions.containsKey(request.toolCallId);
        final nextQuestions = shouldRemoveQuestion
            ? ({...state.userQuestions}..remove(request.toolCallId))
            : null;
        final activeRun = state.activeRunIds.contains(request.runId);
        final durationMs = (DateTime.now().millisecondsSinceEpoch - nowMs)
            .clamp(0, 3600000);
        final resumedActivity = activeRun
            ? activityFor(request.runId).upsertStep(
                TaskStep(
                  id: 'ask/${request.toolCallId}',
                  kind: TaskPanelStepKind.waitingUser,
                  label: '等你回答',
                  status: TaskPanelStepStatus.succeeded,
                  startedAtMs: nowMs,
                  durationMs: durationMs,
                ),
              )
            : null;
        if (nextQuestions != null || resumedActivity != null) {
          state = state.copyWith(
            userQuestions: nextQuestions,
            activities: resumedActivity == null
                ? null
                : {...state.activities, request.runId: resumedActivity},
            activity: state.runId == request.runId ? resumedActivity : null,
          );
          if (state.runId == request.runId) _syncPanel(force: true);
        }
      }
    }
  }

  /// 提交指定运行与调用 ID 的问答结果；过期、重复或归属不匹配的提交直接忽略。
  bool submitQuestionAnswer(
    String runId,
    String toolCallId,
    AskQuestionResponse response,
  ) {
    final pending = _questionCompleters[toolCallId];
    if (_stoppedRuns.contains(runId) ||
        !state.activeRunIds.contains(runId) ||
        pending == null ||
        pending.request.runId != runId ||
        pending.result.isCompleted) {
      return false;
    }
    _questionCompleters.remove(toolCallId);
    pending.result.complete(response);
    if (ref.mounted && state.userQuestions.containsKey(toolCallId)) {
      final nextQuestions = {...state.userQuestions}..remove(toolCallId);
      state = state.copyWith(userQuestions: nextQuestions);
    }
    return true;
  }

  void _cancelQuestionsForRun(String runId) {
    final ids = [
      for (final entry in _questionCompleters.entries)
        if (entry.value.request.runId == runId) entry.key,
    ];
    if (ids.isEmpty) return;
    for (final id in ids) {
      final entry = _questionCompleters.remove(id);
      if (entry != null && !entry.result.isCompleted) {
        entry.result.complete(const AskQuestionResponse.cancelled());
      }
    }
    if (ref.mounted &&
        state.userQuestions.values.any((request) => request.runId == runId)) {
      final nextQuestions = {
        for (final entry in state.userQuestions.entries)
          if (entry.value.runId != runId) entry.key: entry.value,
      };
      state = state.copyWith(userQuestions: nextQuestions);
    }
  }

  void _onNativeEvent(NativeExecutionEvent event) {
    switch (event) {
      case NativeStop(:final runId, :final reason):
        final pendingMessage = _pendingPanelMessage;
        if (reason != 'panelMessage' &&
            (pendingMessage?.runId == runId || state.runId == runId)) {
          pendingMessage?.cancellation.cancel();
        }
        final message = switch (reason) {
          'locked' => '设备已锁定，自动操作已停止',
          'permissionRequired' => '无障碍授权已关闭，自动操作已停止',
          'shizukuPermissionRequired' => 'Shizuku 授权或执行身份已改变，自动操作已停止',
          'rootDisplayStopped' => 'Root 执行通道已关闭或连接已断开',
          'channelDisabled' => 'Shizuku 已关闭，自动操作已停止',
          'channelDisconnected' => 'Shizuku 服务已断开，自动操作已停止',
          'serviceStopped' => '任务服务已停止',
          'applicationUnavailable' => '目标应用已不可用，自动操作已停止',
          _ => null,
        };
        if (message != null && state.activeRunIds.contains(runId)) {
          final title = switch (reason) {
            'locked' => '设备已锁屏',
            'permissionRequired' => '无障碍授权已关闭',
            'applicationUnavailable' => '目标应用已不可用',
            'serviceStopped' => '任务服务已停止',
            _ => '任务已中断',
          };
          _nativeStopReasons[runId] = (title, '$message。回到相月可重试。');
          state = state.copyWith(failure: OperationFailure(message));
        }
        stopRun(runId);
      case NativeDecision(:final runId, :final toolCallId, :final decision):
        // 原生面板只在相月不在前台时拥有输入权；交接后的迟到决定丢弃。
        if (state.foreground) return;
        if (decision == ConfirmationDecision.stop) {
          final pending = state.confirmation;
          if (pending?.record.id == toolCallId &&
              pending?.record.runId == runId) {
            stopRun(runId);
          }
        } else {
          final mapped = switch (decision) {
            ConfirmationDecision.approve => ToolDecision.approved,
            ConfirmationDecision.approveForRun =>
              state.confirmation?.applicationOperationsForRun == true
                  ? ToolDecision.approvedForRun
                  : ToolDecision.approved,
            ConfirmationDecision.reject => ToolDecision.rejected,
            ConfirmationDecision.stop => ToolDecision.rejected,
          };
          decide(runId, toolCallId, mapped);
        }
      case NativeContinue(:final runId, :final toolCallId):
        // 原生已在点击时检查前后台；Activity 紧接着切回不能丢掉这个决定。
        continueRun(runId, toolCallId);
      case NativePanelMessage():
        unawaited(_receivePanelMessage(event));
      case NativeOpenConversation():
      case NativeRetryConversation():
        // 会话跳转与重试由应用根组件统一订阅并执行路由导航。
        break;
      case NativeTakeover(:final runId):
        if (state.activeRunIds.contains(runId)) {
          _nativeStopReasons[runId] = (
            '已由你接管',
            '已暂停屏幕自动操作并交还手机，已完成的步骤保留。回到相月可重试。',
          );
          stopRun(runId);
        }
        break;
      case NativeCapabilities():
        // 能力变更（含切回前台或网络恢复）不授予工具权限，也不自动继续已停止的任务；
        // 但立即驱逐底层连接池失效句柄并唤醒正处于网络/超时退避中的模型重试。
        if (PhaseCore.isInitialized) PhaseNetClient.onNetworkChanged();
        _notifyResumeWake();
        break;
    }
  }

  Future<void> _receivePanelMessage(NativePanelMessage request) async {
    final handler = _panelMessageHandler;
    if (request.runId != _panelRunId || handler == null) {
      request.complete('任务面板已失效，请返回相月重试');
      return;
    }
    if (_pendingPanelMessage != null) {
      request.complete('消息正在发送，请稍后重试');
      return;
    }
    _pendingPanelMessage = request;
    try {
      await handler(request.text, request.cancellation);
      request.complete(null);
    } on Failure catch (failure) {
      request.complete(failure.userMessage);
    } catch (_) {
      AppLogger.warning('悬浮面板消息发送失败');
      request.complete('发送失败，请稍后重试');
    } finally {
      if (identical(_pendingPanelMessage, request)) _pendingPanelMessage = null;
    }
  }

  void reportPanelFailure(Failure failure) {
    if (ref.mounted) state = state.copyWith(failure: failure);
  }

  /// 更新进行中常驻通知的单行正文预览（首段立即刷新，后续按节流合并）。
  void updateNotificationPreview(String runId, String? rawText) {
    if (!ref.mounted ||
        !state.activeRunIds.contains(runId) ||
        _stoppedRuns.contains(runId) ||
        isChildRun(runId)) {
      return;
    }
    final preview = rawText == null
        ? null
        : MessageNotificationFormatter.ongoingSingleLine(rawText);
    if (preview == null) return;
    if (preview == _lastNotificationPreview[runId]) {
      _pendingNotificationPreview.remove(runId);
      return;
    }
    if (!_nativeRuns.contains(runId)) {
      _pendingNotificationPreview[runId] = preview;
      return;
    }
    if (!_notificationTimers.containsKey(runId)) {
      _dispatchNotificationPreview(runId, preview);
      _startNotificationThrottle(runId);
    } else {
      _pendingNotificationPreview[runId] = preview;
    }
  }

  void _startNotificationThrottle(String runId) {
    _notificationTimers[runId] = Timer(_notificationThrottle, () {
      _notificationTimers.remove(runId);
      if (!ref.mounted ||
          !state.activeRunIds.contains(runId) ||
          _stoppedRuns.contains(runId) ||
          !_nativeRuns.contains(runId)) {
        _pendingNotificationPreview.remove(runId);
        return;
      }
      final pending = _pendingNotificationPreview.remove(runId);
      if (pending != null && pending != _lastNotificationPreview[runId]) {
        _dispatchNotificationPreview(runId, pending);
        _startNotificationThrottle(runId);
      }
    });
  }

  void _dispatchNotificationPreview(String runId, String preview) {
    _lastNotificationPreview[runId] = preview;
    _nativeUpdates = _nativeUpdates.then((_) async {
      if (!ref.mounted || !_nativeRuns.contains(runId)) return;
      try {
        await ref
            .read(channelDriverProvider)
            .updateRunNotification(runId, preview);
      } on Object catch (error) {
        AppLogger.warning('同步进行中通知预览异常 (${error.runtimeType})');
      }
    });
  }

  /// 通知原生在应用处于后台时按会话弹出回复完成 / 失败提醒。
  Future<void> notifyMessageEvent({
    required String runId,
    required String conversationId,
    required String title,
    required String body,
    required MessageNotificationKind kind,
  }) {
    if (!ref.mounted || isChildRun(runId) || !_nativeRuns.contains(runId)) {
      return Future.value();
    }
    final payload = MessageNotificationPayload(
      runId: runId,
      conversationId: conversationId,
      title: title,
      body: body,
      kind: kind,
    );
    final task = _nativeUpdates.then((_) async {
      if (!ref.mounted) return;
      try {
        await ref.read(channelDriverProvider).notifyMessageEvent(payload);
      } on Object catch (error) {
        AppLogger.warning('同步后台消息通知异常 (${error.runtimeType})');
      }
    });
    _nativeUpdates = task;
    return task;
  }

  /// 清除指定会话在系统通知栏中残留的回复完成 / 失败通知。
  void clearConversationNotification(String conversationId) {
    if (!ref.mounted || conversationId.isEmpty) return;
    final driver = ref.read(channelDriverProvider);
    if (!Platform.isAndroid && driver is PigeonChannelDriver) return;
    unawaited(
      driver
          .clearConversationNotification(conversationId)
          .catchError((Object _) {}),
    );
  }

  /// 更新思考阶段的小节标题（绝不写入推理原文），供灵动岛思考态展示。
  void updateThinkingHeading(String runId, String? heading) {
    if (!ref.mounted ||
        !_runConversations.containsKey(runId) ||
        !state.activeRunIds.contains(runId) ||
        _stoppedRuns.contains(runId) ||
        isChildRun(runId)) {
      return;
    }
    final normalized = heading?.trim();
    final next = (normalized != null && normalized.isNotEmpty)
        ? normalized
        : null;
    if (_thinkingHeadings[runId] == next) return;
    _thinkingHeadings[runId] = next;
    _syncLiveIslandForRun(runId);
  }

  /// 同步会话运行的已完成态（4 秒留岛展示用时、针脚全满与回答摘要）。
  Future<void> completeLiveIslandRun(
    String runId, {
    required String title,
    required String summaryBody,
  }) {
    if (!ref.mounted || isChildRun(runId) || !_nativeRuns.contains(runId)) {
      return Future.value();
    }
    final conversationId = _runConversations[runId];
    if (conversationId == null || conversationId.isEmpty) {
      return Future.value();
    }
    final snapshot = LiveIslandMapper.buildCompletedSnapshot(
      runId: runId,
      conversationId: conversationId,
      conversationTitle: title,
      activity: activityFor(runId),
      summaryBody: summaryBody,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
    _lastLiveIslandSnapshots[runId] = snapshot;
    final task = _nativeUpdates.then((_) async {
      if (!ref.mounted || !_nativeRuns.contains(runId)) return;
      try {
        await ref.read(channelDriverProvider).updateLiveIslandRun(snapshot);
      } on Object catch (error) {
        AppLogger.warning('同步灵动岛完成态异常 (${error.runtimeType})');
      }
    });
    _nativeUpdates = task;
    return task;
  }

  void _syncLiveIslandForRun(String runId) {
    if (!ref.mounted ||
        isChildRun(runId) ||
        !_nativeRuns.contains(runId) ||
        !state.activeRunIds.contains(runId) ||
        _stoppedRuns.contains(runId)) {
      return;
    }
    final conversationId = _runConversations[runId];
    if (conversationId == null || conversationId.isEmpty) return;
    final confirmation = _confirmationForRun(runId);
    final snapshot = LiveIslandMapper.buildActiveSnapshot(
      runId: runId,
      conversationId: conversationId,
      conversationTitle: _runTitles[runId] ?? '',
      activity: activityFor(runId),
      isDeviceRun: _deviceRuns.contains(runId),
      thinkingHeading: _thinkingHeadings[runId],
      confirmation: confirmation,
    );
    if (LiveIslandMapper.snapshotEquals(
      _lastLiveIslandSnapshots[runId],
      snapshot,
    )) {
      return;
    }
    _lastLiveIslandSnapshots[runId] = snapshot;
    _nativeUpdates = _nativeUpdates.then((_) async {
      if (!ref.mounted || !_nativeRuns.contains(runId)) return;
      try {
        await ref.read(channelDriverProvider).updateLiveIslandRun(snapshot);
      } on Object catch (error) {
        AppLogger.warning('同步灵动岛状态异常 (${error.runtimeType})');
      }
    });
  }

  ToolConfirmationRequest? _confirmationForRun(String runId) {
    final active = state.confirmation;
    if (active != null && active.record.runId == runId) return active;
    for (final queued in _confirmationQueue) {
      if (queued.request.record.runId == runId) return queued.request;
    }
    return null;
  }

  void updateActivity(String runId, TaskActivity activity) {
    if (!ref.mounted ||
        !state.activeRunIds.contains(runId) ||
        _stoppedRuns.contains(runId)) {
      return;
    }
    state = state.copyWith(
      activities: {...state.activities, runId: activity},
      activity: state.runId == runId ? activity : null,
    );
    _syncLiveIslandForRun(runId);
    // 合并高频流式更新，不为每个 token 排队跨平台调用。
    if (state.runId == runId) {
      _panelTimer ??= Timer(const Duration(milliseconds: 160), () {
        _panelTimer = null;
        _syncPanel();
      });
    }
  }

  Future<void> waitForUser(
    UserActionRequest request,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    if (_stoppedRuns.contains(request.runId) || state.runId != request.runId) {
      throw const ToolCancelled();
    }
    if (!_deviceRuns.contains(request.runId)) {
      throw const ExecutionFailure(ExecutionFailureCode.unavailable);
    }
    if (_continue != null) throw const OperationFailure('已有待完成的用户操作');
    final pending = Completer<bool>();
    _continue = pending;
    ref.read(channelDriverProvider).clearSnapshot();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    _pausedAtMs = nowMs;
    final updatedActivity = state.activity
        .copyWith(observingCapture: false)
        .upsertStep(
          TaskStep(
            id: 'wait/${request.toolCallId}',
            kind: TaskPanelStepKind.waitingUser,
            label: '等你操作',
            status: TaskPanelStepStatus.running,
            startedAtMs: nowMs,
          ),
          countAsStep: true,
        );
    state = state.copyWith(
      userAction: request,
      activity: updatedActivity,
      activities: {...state.activities, request.runId: updatedActivity},
    );
    _syncPanel(force: true);
    try {
      final resumed = await Future.any([
        pending.future,
        cancellation.whenCancelled.then((_) => false),
      ]);
      cancellation.throwIfCancelled();
      if (!resumed) throw const ToolCancelled();
    } finally {
      if (identical(_continue, pending)) _continue = null;
      if (ref.mounted && state.runId == request.runId) {
        final durationMs = _pausedAtMs == null
            ? null
            : (DateTime.now().millisecondsSinceEpoch - _pausedAtMs!).clamp(
                0,
                3600000,
              );
        _pausedAtMs = null;
        final resumedActivity = state.activity.upsertStep(
          TaskStep(
            id: 'wait/${request.toolCallId}',
            kind: TaskPanelStepKind.waitingUser,
            label: '等你操作',
            status: TaskPanelStepStatus.succeeded,
            startedAtMs: nowMs,
            durationMs: durationMs,
          ),
        );
        state = state.copyWith(
          clearUserAction: true,
          activity: resumedActivity,
          activities: {...state.activities, request.runId: resumedActivity},
        );
        _syncPanel(force: true);
      }
    }
  }

  bool continueRun(String runId, String toolCallId) {
    final pending = state.userAction;
    if (_stoppedRuns.contains(runId) ||
        pending?.runId != runId ||
        pending?.toolCallId != toolCallId ||
        _continue == null ||
        _continue!.isCompleted) {
      return false;
    }
    _completeContinue(true);
    return true;
  }

  void _completeContinue(bool value) {
    if (_continue != null && !_continue!.isCompleted) {
      _continue!.complete(value);
    }
  }

  void _syncPanel({bool force = false}) {
    if (!_deviceTask) return;
    if (!force && _panelQueued) return;
    final runId = state.runId;
    if (runId == null) return;
    if (!force) _panelQueued = true;
    final activitySnapshot = state.activity;
    final userActionSnapshot = state.userAction;
    final pausedAtSnapshot = _pausedAtMs;
    _nativeUpdates = _nativeUpdates.then((_) async {
      if (!force) _panelQueued = false;
      if (!ref.mounted || state.runId != runId) return;
      final activity = force ? activitySnapshot : state.activity;
      final userAction = force ? userActionSnapshot : state.userAction;
      final pausedAtMs = force ? pausedAtSnapshot : _pausedAtMs;
      try {
        await ref
            .read(channelDriverProvider)
            .setTaskPanel(
              TaskPanelSnapshot(
                runId: runId,
                phase: userAction == null
                    ? activity.phase
                    : TaskPanelPhase.waitingUser,
                status: userAction == null ? activity.status : '等待你操作',
                messages: activity.messages
                    .map((entry) => entry.toBridge())
                    .toList(),
                waitingToolCallId: userAction?.toolCallId,
                userPrompt: userAction?.prompt,
                darkTheme: _darkTheme,
                taskTitle: activity.taskTitle,
                targetPackageName: activity.targetPackageName,
                targetAppName: activity.targetAppName,
                stepCount: activity.stepCount,
                startedAtMs: activity.startedAtMs,
                pausedAtMs: userAction == null ? null : pausedAtMs,
                steps: activity.steps.map((step) => step.toBridge()).toList(),
                terminalState: activity.terminalState,
                failureTitle: activity.failureTitle,
                failureDetail: activity.failureDetail,
                observingCapture: activity.observingCapture,
              ),
            );
      } on Failure catch (failure) {
        if (ref.mounted && state.runId == runId) {
          stopRun(runId);
          state = state.copyWith(failure: failure);
        }
      } on Object catch (error) {
        AppLogger.warning('同步原生任务面板异常 (${error.runtimeType})');
      }
    });
  }

  void _syncNative() {
    if (!_deviceTask) return;
    final active = state.confirmation;
    final request = !state.foreground && active?.record.runId == state.runId
        ? active
        : null;
    final driver = ref.read(channelDriverProvider);
    final targetMeta = request == null
        ? null
        : _extractConfirmationTarget(request.record, driver.latestSnapshot);
    final confirmation = request == null
        ? null
        : ExecutionConfirmation(
            runId: request.record.runId,
            toolCallId: request.record.id,
            toolName: request.record.toolName,
            summary: request.permission == null
                ? request.summary
                : '${request.summary}\n${request.permission!.reason}',
            arguments: request.record.arguments,
            targetLabel: request.record.target,
            expiresAtMs: request.expiresAt?.millisecondsSinceEpoch ?? 0,
            applicationOperationsForRun: request.applicationOperationsForRun,
            targetPackageName: targetMeta?.packageName,
            targetNodeLabel: targetMeta?.nodeLabel,
            targetBounds: targetMeta?.bounds,
            targetPoint: targetMeta?.point,
          );
    final runId = state.runId;
    _nativeUpdates = _nativeUpdates.then((_) async {
      if (!ref.mounted || state.runId != runId) return;
      try {
        await driver.setConfirmation(confirmation);
      } on Failure catch (failure) {
        AppLogger.warning('原生任务控制界面不可用，停止任务');
        if (ref.mounted && state.runId == runId && runId != null) {
          stopRun(runId);
          state = state.copyWith(failure: failure);
        }
      } on Object catch (error) {
        AppLogger.warning('同步原生确认状态异常 (${error.runtimeType})');
      }
    });
  }

  static _ConfirmationTargetMeta _extractConfirmationTarget(
    ToolCallRecord record,
    Map<String, Object?>? snapshot,
  ) {
    final args = record.arguments;
    final packageName =
        (args['packageName'] as String?) ??
        (snapshot?['packageName'] as String?);
    String? nodeLabel;
    List<int>? bounds;
    List<int>? point;

    final nodeId = args['nodeId'] as String?;
    final snapshotId = args['snapshotId'] as String?;
    if (nodeId != null &&
        snapshot != null &&
        (snapshotId == null || snapshot['id'] == snapshotId)) {
      final nodes = snapshot['nodes'];
      if (nodes is List) {
        for (final entry in nodes) {
          if (entry is Map && entry['id'] == nodeId) {
            final text = (entry['text'] as String?)?.trim();
            final desc = (entry['description'] as String?)?.trim();
            final cls = (entry['className'] as String?) ?? '';
            final rawLabel = (text != null && text.isNotEmpty)
                ? text
                : (desc != null && desc.isNotEmpty)
                ? desc
                : (entry['viewId'] as String?);
            if (rawLabel != null && rawLabel.isNotEmpty) {
              final prefix = cls.contains('Button')
                  ? '按钮'
                  : cls.contains('EditText')
                  ? '输入框'
                  : '';
              nodeLabel = prefix.isEmpty
                  ? '「${panelSingleLine(rawLabel, limit: 48)}」'
                  : '$prefix「${panelSingleLine(rawLabel, limit: 48)}」';
            }
            final rawBounds = entry['bounds'];
            if (rawBounds is List && rawBounds.length == 4) {
              final parsed = [
                for (final value in rawBounds)
                  if (value is num) value.round(),
              ];
              if (parsed.length == 4 &&
                  parsed[2] > parsed[0] &&
                  parsed[3] > parsed[1]) {
                bounds = parsed;
                point = [
                  ((parsed[0] + parsed[2]) / 2).round(),
                  ((parsed[1] + parsed[3]) / 2).round(),
                ];
              }
            }
            break;
          }
        }
      }
    }

    if (point == null && record.toolName == 'perform_gestures') {
      final actions = args['actions'];
      final space = args['coordinateSpace'] as String? ?? 'screen_pixels';
      if (actions is List && space == 'screen_pixels') {
        for (final step in actions) {
          if (step is Map && step['x'] is num && step['y'] is num) {
            point = [(step['x'] as num).round(), (step['y'] as num).round()];
            break;
          }
        }
      }
    }

    return _ConfirmationTargetMeta(
      packageName: packageName,
      nodeLabel: nodeLabel,
      bounds: bounds,
      point: point,
    );
  }
}

class _ConfirmationTargetMeta {
  const _ConfirmationTargetMeta({
    this.packageName,
    this.nodeLabel,
    this.bounds,
    this.point,
  });

  final String? packageName;
  final String? nodeLabel;
  final List<int>? bounds;
  final List<int>? point;
}

class _QueuedConfirmation {
  _QueuedConfirmation(this.request, this.cancellation);

  final ToolConfirmationRequest request;
  final RunCancellation cancellation;
  final result = Completer<ToolDecision>();
}

class _PendingQuestion {
  _PendingQuestion(this.request);

  final AskQuestionRequest request;
  final result = Completer<AskQuestionResponse>();
}
