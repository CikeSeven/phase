import 'dart:async';

import 'package:phase/core/error/failure.dart';
import 'package:phase/data/models/execution_scope.dart';
import 'package:phase/features/execution/channel_driver.dart';
import 'package:phase/features/execution/execution_api.g.dart';
import 'package:phase/features/tools/tool.dart';

class FakeChannelDriver implements ChannelDriver {
  @override
  Map<String, Object?>? latestSnapshot;
  final eventsController = StreamController<NativeExecutionEvent>.broadcast(
    sync: true,
  );
  final starts = <String>[];
  final ends = <String>[];
  final confirmations = <ExecutionConfirmation?>[];
  final panels = <TaskPanelSnapshot>[];
  final scopes = <ExecutionScope>[];
  final deviceTasks = <bool>[];
  final conversationIds = <String?>[];
  final agentModes = <bool>[];
  final conversationTitles = <String?>[];
  final notificationPreviews = <(String runId, String? preview)>[];
  final liveIslandEnabledCalls = <bool>[];
  final liveIslandRuns = <LiveIslandRunSnapshot>[];
  final clearedLiveIslandRuns = <String>[];
  final messageNotifications = <MessageNotificationPayload>[];
  final clearedConversations = <String>[];
  String? pendingOpenConversation;
  String? pendingRetryConversation;
  Future<ExecutionResult> Function(ExecutionRequest, RunCancellation)?
  executeHandler;
  Failure? startFailure;
  Failure? endFailure;
  Failure? confirmationFailure;
  Failure? panelFailure;
  bool accessibilityConnected = false;
  bool rootAvailable = false;
  bool shizukuAvailable = false;
  bool notificationsAllowed = true;
  bool ignoringBatteryOptimizations = true;
  bool overlayAllowed = false;
  bool liveUpdatesSupported = false;
  bool liveUpdatesAllowed = false;

  @override
  void clearSnapshot() => latestSnapshot = null;

  @override
  Stream<NativeExecutionEvent> get events => eventsController.stream;
  @override
  Future<void> startRun(
    String runId, {
    ExecutionScope scope = const ExecutionScope(),
    bool deviceTask = true,
    String? conversationId,
    bool isAgentMode = false,
    String? conversationTitle,
  }) async {
    starts.add(runId);
    scopes.add(scope);
    deviceTasks.add(deviceTask);
    conversationIds.add(conversationId);
    agentModes.add(isAgentMode);
    conversationTitles.add(conversationTitle);
    if (startFailure case final failure?) throw failure;
  }

  @override
  Future<void> endRun(String runId) async {
    ends.add(runId);
    if (endFailure case final failure?) throw failure;
  }

  @override
  Future<void> updateRunNotification(String runId, String? previewText) async {
    notificationPreviews.add((runId, previewText));
  }

  @override
  Future<void> setLiveIslandEnabled(bool enabled) async {
    liveIslandEnabledCalls.add(enabled);
  }

  @override
  Future<void> updateLiveIslandRun(LiveIslandRunSnapshot snapshot) async {
    liveIslandRuns.add(snapshot);
  }

  @override
  Future<void> clearLiveIslandRun(String runId) async {
    clearedLiveIslandRuns.add(runId);
  }

  @override
  Future<void> notifyMessageEvent(MessageNotificationPayload payload) async {
    messageNotifications.add(payload);
  }

  @override
  Future<void> clearConversationNotification(String conversationId) async {
    clearedConversations.add(conversationId);
  }

  @override
  Future<String?> takePendingOpenConversation() async {
    final pending = pendingOpenConversation;
    pendingOpenConversation = null;
    return pending;
  }

  @override
  Future<String?> takePendingRetryConversation() async {
    final pending = pendingRetryConversation;
    pendingRetryConversation = null;
    return pending;
  }

  @override
  Future<void> setConfirmation(ExecutionConfirmation? confirmation) async {
    if (confirmationFailure case final failure?) throw failure;
    confirmations.add(confirmation);
  }

  @override
  Future<void> setTaskPanel(TaskPanelSnapshot snapshot) async {
    if (panelFailure case final failure?) throw failure;
    panels.add(snapshot);
  }

  @override
  Future<ExecutionCapabilities> queryCapabilities() async =>
      ExecutionCapabilities(
        actions: [],
        notificationsAllowed: notificationsAllowed,
        activityResumed: true,
        accessibilityConnected: accessibilityConnected,
        rootAvailable: rootAvailable,
        shizukuAvailable: shizukuAvailable,
        ignoringBatteryOptimizations: ignoringBatteryOptimizations,
        overlayAllowed: overlayAllowed,
        liveUpdatesSupported: liveUpdatesSupported,
        liveUpdatesAllowed: liveUpdatesAllowed,
      );
  @override
  Future<ExecutionResult> execute(
    ExecutionRequest request,
    RunCancellation cancellation, {
    void Function(ExecutionProgress)? onProgress,
  }) async => executeHandler != null
      ? await executeHandler!(request, cancellation)
      : ExecutionResult(
          toolCallId: request.toolCallId,
          status: ExecutionStatus.failed,
          result: {},
          artifacts: [],
          error: ChannelError.unavailable,
        );
  @override
  Future<void> dispose() => eventsController.close();
}
