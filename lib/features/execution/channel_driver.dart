import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/error/failure.dart';
import '../../../core/utils/logger.dart';
import '../../../data/models/execution_scope.dart';
import '../tools/tool.dart';
import 'execution_api.g.dart';

part 'channel_driver.g.dart';

sealed class NativeExecutionEvent {}

final class NativeStop extends NativeExecutionEvent {
  NativeStop(this.runId, {this.reason});
  final String runId;
  final String? reason;
}

final class NativeDecision extends NativeExecutionEvent {
  NativeDecision(this.runId, this.toolCallId, this.decision);
  final String runId;
  final String toolCallId;
  final ConfirmationDecision decision;
}

final class NativeCapabilities extends NativeExecutionEvent {
  NativeCapabilities(this.value);
  final ExecutionCapabilities value;
}

final class NativeContinue extends NativeExecutionEvent {
  NativeContinue(this.runId, this.toolCallId);
  final String runId;
  final String toolCallId;
}

final class NativePanelMessage extends NativeExecutionEvent {
  NativePanelMessage(this.runId, this.text);
  final String runId;
  final String text;
  final cancellation = RunCancellation();
  final _reply = Completer<String?>();

  Future<String?> get reply => _reply.future;

  void complete(String? error) {
    if (!_reply.isCompleted) _reply.complete(error);
  }
}

final class NativeOpenConversation extends NativeExecutionEvent {
  NativeOpenConversation(this.conversationId);
  final String conversationId;
}

final class NativeRetryConversation extends NativeExecutionEvent {
  NativeRetryConversation(this.conversationId);
  final String conversationId;
}

final class NativeTakeover extends NativeExecutionEvent {
  NativeTakeover(this.runId);
  final String runId;
}

abstract interface class ChannelDriver {
  Stream<NativeExecutionEvent> get events;
  Map<String, Object?>? get latestSnapshot;
  void clearSnapshot();
  Future<void> startRun(
    String runId, {
    ExecutionScope scope = const ExecutionScope(),
    bool deviceTask = true,
    String? conversationId,
    bool isAgentMode = false,
    String? conversationTitle,
  });
  Future<void> endRun(String runId);
  Future<void> updateRunNotification(String runId, String? previewText);
  Future<void> setLiveIslandEnabled(bool enabled);
  Future<void> updateLiveIslandRun(LiveIslandRunSnapshot snapshot);
  Future<void> clearLiveIslandRun(String runId);
  Future<void> notifyMessageEvent(MessageNotificationPayload payload);
  Future<void> clearConversationNotification(String conversationId);
  Future<String?> takePendingOpenConversation();
  Future<String?> takePendingRetryConversation();
  Future<void> setConfirmation(ExecutionConfirmation? confirmation);
  Future<void> setTaskPanel(TaskPanelSnapshot snapshot);
  Future<ExecutionCapabilities> queryCapabilities();
  Future<ExecutionResult> execute(
    ExecutionRequest request,
    RunCancellation cancellation, {
    void Function(ExecutionProgress)? onProgress,
  });
  Future<void> dispose();
}

/// 平台 Future 只交付一次终态；进度不能完成任务。桥接失联返回失败，停止返回取消，不声称动作已撤销。
class PigeonChannelDriver implements ChannelDriver, ExecutionFlutterApi {
  PigeonChannelDriver({
    ExecutionHostApi? host,
    BinaryMessenger? messenger,
    this.cancelGrace = const Duration(seconds: 2),
  }) : _host = host ?? ExecutionHostApi(binaryMessenger: messenger),
       _messenger = messenger {
    ExecutionFlutterApi.setUp(this, binaryMessenger: messenger);
  }

  final ExecutionHostApi _host;
  final BinaryMessenger? _messenger;
  final Duration cancelGrace;
  final _events = StreamController<NativeExecutionEvent>.broadcast(sync: true);
  final _pending = <String, _PendingExecution>{};
  final _seen = <String, Set<String>>{};
  final _panelMessages = <NativePanelMessage>{};
  final _runIds = <String>{};
  Map<String, Object?>? _latestSnapshot;
  String? _snapshotRunId;
  bool _disposed = false;

  @override
  Stream<NativeExecutionEvent> get events => _events.stream;
  @override
  Map<String, Object?>? get latestSnapshot => _latestSnapshot;

  @override
  void clearSnapshot() {
    _latestSnapshot = null;
    _snapshotRunId = null;
  }

  Future<T> _boundary<T>(Future<T> Function() call) async {
    if (_disposed) {
      throw const ExecutionFailure(ExecutionFailureCode.unavailable);
    }
    try {
      return await call().timeout(const Duration(seconds: 10));
    } on TimeoutException {
      throw const ExecutionFailure(ExecutionFailureCode.timeout);
    } on PlatformException {
      throw const ExecutionFailure(ExecutionFailureCode.unavailable);
    } on MissingPluginException {
      throw const ExecutionFailure(ExecutionFailureCode.unavailable);
    }
  }

  @override
  Future<void> startRun(
    String runId, {
    ExecutionScope scope = const ExecutionScope(),
    bool deviceTask = true,
    String? conversationId,
    bool isAgentMode = false,
    String? conversationTitle,
  }) async {
    if (runId.isEmpty) {
      throw const ExecutionFailure(ExecutionFailureCode.invalidArguments);
    }
    _runIds.add(runId);
    _seen.putIfAbsent(runId, () => <String>{});
    try {
      final reply = await _boundary(
        () => _host.startRun(
          ExecutionSession(
            runId: runId,
            deviceTask: deviceTask,
            fileUris: scope.fileUris,
            conversationId: conversationId,
            isAgentMode: isAgentMode,
            conversationTitle: conversationTitle,
          ),
        ),
      );
      if (reply.error case final error?) {
        throw ExecutionFailure(
          ExecutionFailureCode.values.byName(error.name),
          detail: reply.message,
        );
      }
    } catch (_) {
      // 启动回执丢失时服务可能已启动；发送带原 runId 的清理，不能影响下一任务。
      await _bestEffort(() => _host.endRun(runId));
      _runIds.remove(runId);
      _seen.remove(runId);
      rethrow;
    }
  }

  @override
  Future<void> endRun(String runId) async {
    if (!_runIds.contains(runId)) return;
    try {
      await _boundary(() => _host.endRun(runId));
    } finally {
      for (final pending in _pending.values.toList()) {
        if (pending.runId == runId) {
          pending.complete(
            _result(
              pending.id,
              ExecutionStatus.cancelled,
              ChannelError.cancelled,
            ),
          );
        }
      }
      _runIds.remove(runId);
      _seen.remove(runId);
      if (_snapshotRunId == runId) {
        _latestSnapshot = null;
        _snapshotRunId = null;
      }
    }
  }

  @override
  Future<void> updateRunNotification(String runId, String? previewText) =>
      _boundary(() => _host.updateRunNotification(runId, previewText));

  @override
  Future<void> setLiveIslandEnabled(bool enabled) =>
      _boundary(() => _host.setLiveIslandEnabled(enabled));

  @override
  Future<void> updateLiveIslandRun(LiveIslandRunSnapshot snapshot) =>
      _boundary(() => _host.updateLiveIslandRun(snapshot));

  @override
  Future<void> clearLiveIslandRun(String runId) =>
      _boundary(() => _host.clearLiveIslandRun(runId));

  @override
  Future<void> notifyMessageEvent(MessageNotificationPayload payload) =>
      _boundary(() => _host.notifyMessageEvent(payload));

  @override
  Future<void> clearConversationNotification(String conversationId) =>
      _boundary(() => _host.clearConversationNotification(conversationId));

  @override
  Future<String?> takePendingOpenConversation() =>
      _boundary(_host.takePendingOpenConversation);

  @override
  Future<String?> takePendingRetryConversation() =>
      _boundary(_host.takePendingRetryConversation);

  @override
  Future<ExecutionCapabilities> queryCapabilities() =>
      _boundary(_host.queryCapabilities);

  @override
  Future<void> setConfirmation(ExecutionConfirmation? confirmation) =>
      _boundary(() => _host.setConfirmation(confirmation));

  @override
  Future<void> setTaskPanel(TaskPanelSnapshot snapshot) =>
      _boundary(() => _host.setTaskPanel(snapshot));

  @override
  Future<ExecutionResult> execute(
    ExecutionRequest request,
    RunCancellation cancellation, {
    void Function(ExecutionProgress)? onProgress,
  }) async {
    if (cancellation.isCancelled) {
      return _result(
        request.toolCallId,
        ExecutionStatus.cancelled,
        ChannelError.cancelled,
      );
    }
    if (_disposed || !_runIds.contains(request.runId)) {
      return _result(
        request.toolCallId,
        ExecutionStatus.failed,
        ChannelError.unavailable,
      );
    }
    if (request.toolCallId.isEmpty ||
        request.timeoutMs < 1 ||
        request.timeoutMs > 300000 ||
        !_seen[request.runId]!.add(request.toolCallId)) {
      return _result(
        request.toolCallId,
        ExecutionStatus.failed,
        ChannelError.invalidArguments,
      );
    }
    // JSON-compatible parameters only; snapshot before crossing an async boundary.
    final ExecutionRequest frozen;
    try {
      final encoded = jsonEncode(request.arguments);
      if (utf8.encode(encoded).length > 256 * 1024) {
        return _result(
          request.toolCallId,
          ExecutionStatus.failed,
          ChannelError.invalidArguments,
        );
      }
      frozen = ExecutionRequest(
        runId: request.runId,
        toolCallId: request.toolCallId,
        action: request.action,
        arguments: (jsonDecode(encoded) as Map).cast<String, Object?>(),
        target: ExecutionTarget(
          packageName: request.target.packageName,
          windowId: request.target.windowId,
          snapshotId: request.target.snapshotId,
          nodeId: request.target.nodeId,
          uri: request.target.uri,
        ),
        timeoutMs: request.timeoutMs,
      );
    } on Object {
      return _result(
        request.toolCallId,
        ExecutionStatus.failed,
        ChannelError.invalidArguments,
      );
    }
    final pending = _PendingExecution(
      frozen.runId,
      frozen.toolCallId,
      onProgress,
    );
    _pending[pending.id] = pending;
    final deadline = Timer(
      Duration(milliseconds: frozen.timeoutMs) + cancelGrace,
      () {
        unawaited(_bestEffort(() => _host.cancel(pending.id)));
        pending.complete(
          _result(pending.id, ExecutionStatus.failed, ChannelError.timeout),
        );
      },
    );
    unawaited(
      cancellation.whenCancelled.then((_) async {
        if (!_pending.containsKey(pending.id) || pending.done.isCompleted) {
          return;
        }
        pending.cancelling = true;
        pending.cancelTimer = Timer(
          cancelGrace,
          () => pending.complete(
            _result(
              pending.id,
              ExecutionStatus.cancelled,
              ChannelError.cancelled,
            ),
          ),
        );
        await _bestEffort(() => _host.cancel(pending.id));
      }),
    );
    unawaited(_execute(frozen, pending));
    try {
      return await pending.done.future;
    } finally {
      deadline.cancel();
      pending.cancelTimer?.cancel();
      _pending.remove(pending.id);
    }
  }

  Future<void> _execute(
    ExecutionRequest request,
    _PendingExecution pending,
  ) async {
    try {
      final result = await _host.execute(request);
      if (result.toolCallId == pending.id &&
          !pending.done.isCompleted &&
          !pending.cancelling) {
        final snapshot = result.result['snapshot'];
        if (snapshot is Map) {
          _latestSnapshot = Map<String, Object?>.from(snapshot);
          _snapshotRunId = request.runId;
        } else if (const {
          ExecutionAction.openApp,
          ExecutionAction.inspectUi,
          ExecutionAction.clickNode,
          ExecutionAction.scroll,
          ExecutionAction.inputText,
          ExecutionAction.captureScreen,
          ExecutionAction.performGestures,
        }.contains(request.action)) {
          if (_snapshotRunId == request.runId) {
            _latestSnapshot = null;
            _snapshotRunId = null;
          }
        }
      }
      pending.complete(
        result.toolCallId == pending.id ? result : _failed(pending.id),
      );
    } on Object catch (error) {
      AppLogger.warning(
        'Android 执行桥接异常（action=${request.action.name}, type=${error.runtimeType}）',
      );
      pending.complete(_failed(pending.id));
    }
  }

  @override
  void progress(ExecutionProgress progress) {
    final pending = _pending[progress.toolCallId];
    if (pending == null ||
        pending.done.isCompleted ||
        pending.cancelling ||
        progress.sequence <= pending.sequence ||
        utf8.encode(progress.payload).length > 4096) {
      return;
    }
    pending.sequence = progress.sequence;
    pending.onProgress?.call(progress);
  }

  @override
  void capabilityChanged(ExecutionCapabilities capabilities) {
    if (!_disposed) _events.add(NativeCapabilities(capabilities));
  }

  @override
  void confirmationDecision(
    String runId,
    String toolCallId,
    ConfirmationDecision decision,
  ) {
    if (!_disposed) _events.add(NativeDecision(runId, toolCallId, decision));
  }

  @override
  void stopRequested(String runId, [String? reason]) {
    if (!_disposed) _events.add(NativeStop(runId, reason: reason));
  }

  @override
  void continueRequested(String runId, String toolCallId) {
    if (!_disposed) _events.add(NativeContinue(runId, toolCallId));
  }

  @override
  Future<String?> messageRequested(String runId, String text) async {
    if (_disposed || !_events.hasListener) return '任务通道暂不可用，请返回相月重试';
    if (runId.isEmpty || text.trim().isEmpty || text.length > 16000) {
      return '消息为空或过长';
    }
    final request = NativePanelMessage(runId, text);
    _panelMessages.add(request);
    _events.add(request);
    try {
      return await request.reply;
    } finally {
      _panelMessages.remove(request);
    }
  }

  @override
  void openConversationRequested(String conversationId) {
    if (!_disposed && conversationId.isNotEmpty) {
      _events.add(NativeOpenConversation(conversationId));
    }
  }

  @override
  void retryConversationRequested(String conversationId) {
    if (!_disposed && conversationId.isNotEmpty) {
      _events.add(NativeRetryConversation(conversationId));
    }
  }

  @override
  void takeoverRequested(String runId) {
    if (!_disposed && runId.isNotEmpty) {
      _events.add(NativeTakeover(runId));
    }
  }

  Future<void> _bestEffort(Future<void> Function() action) async {
    try {
      await action().timeout(cancelGrace);
    } on Object {
      AppLogger.warning('Android 执行通道未确认清理，将结束当前请求');
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    ExecutionFlutterApi.setUp(null, binaryMessenger: _messenger);
    for (final request in _panelMessages) {
      request.cancellation.cancel();
      request.complete('任务通道已关闭，请返回相月重试');
    }
    for (final pending in _pending.values.toList()) {
      pending.complete(
        _result(pending.id, ExecutionStatus.cancelled, ChannelError.cancelled),
      );
    }
    for (final runId in _runIds.toList()) {
      await _bestEffort(() => _host.endRun(runId));
    }
    await _events.close();
  }

  static ExecutionResult _failed(String id) =>
      _result(id, ExecutionStatus.failed, ChannelError.executionFailed);
  static ExecutionResult _result(
    String id,
    ExecutionStatus status,
    ChannelError error,
  ) => ExecutionResult(
    toolCallId: id,
    status: status,
    result: {},
    artifacts: [],
    error: error,
  );
}

class _PendingExecution {
  _PendingExecution(this.runId, this.id, this.onProgress);
  final String runId;
  final String id;
  final void Function(ExecutionProgress)? onProgress;
  final done = Completer<ExecutionResult>();
  int sequence = -1;
  bool cancelling = false;
  Timer? cancelTimer;
  void complete(ExecutionResult result) {
    if (!done.isCompleted) done.complete(result);
  }
}

@Riverpod(keepAlive: true)
ChannelDriver channelDriver(Ref ref) {
  final driver = PigeonChannelDriver();
  ref.onDispose(() => unawaited(driver.dispose()));
  return driver;
}
