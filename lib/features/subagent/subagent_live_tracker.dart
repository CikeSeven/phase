import 'dart:async';

import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../data/models/tool_call_record.dart';
import 'subagent_definition.dart';

part 'subagent_live_tracker.g.dart';

/// 子代理单步工具调用的精简展示快照。
class SubAgentLiveStep {
  const SubAgentLiveStep({
    required this.callId,
    required this.toolName,
    required this.label,
    required this.detail,
    required this.status,
    this.error,
  });

  final String callId;
  final String toolName;
  final String label;
  final String detail;
  final ToolCallStatus status;
  final String? error;

  SubAgentLiveStep copyWith({
    String? detail,
    ToolCallStatus? status,
    String? error,
  }) => SubAgentLiveStep(
    callId: callId,
    toolName: toolName,
    label: label,
    detail: detail ?? this.detail,
    status: status ?? this.status,
    error: error ?? this.error,
  );
}

/// 单个正在运行或刚完成的 `delegate_task` 实时状态快照，按 `parentToolCallId` 索引。
class SubAgentLiveSnapshot {
  const SubAgentLiveSnapshot({
    required this.parentToolCallId,
    required this.parentRunId,
    required this.childRunId,
    required this.profile,
    required this.description,
    required this.modelLabel,
    required this.profileName,
    required this.turn,
    required this.maxTurns,
    required this.stage,
    required this.steps,
    required this.liveTextTail,
    required this.startedAt,
    required this.active,
    this.finishedAt,
  });

  final String parentToolCallId;
  final String parentRunId;
  final String childRunId;
  final SubAgentProfile profile;
  final String description;
  final String modelLabel;
  final String profileName;
  final int turn;
  final int maxTurns;
  final String stage;
  final List<SubAgentLiveStep> steps;
  final String liveTextTail;
  final DateTime startedAt;
  final DateTime? finishedAt;
  final bool active;

  SubAgentLiveSnapshot copyWith({
    int? turn,
    int? maxTurns,
    String? stage,
    List<SubAgentLiveStep>? steps,
    String? liveTextTail,
    DateTime? finishedAt,
    bool? active,
  }) => SubAgentLiveSnapshot(
    parentToolCallId: parentToolCallId,
    parentRunId: parentRunId,
    childRunId: childRunId,
    profile: profile,
    description: description,
    modelLabel: modelLabel,
    profileName: profileName,
    turn: turn ?? this.turn,
    maxTurns: maxTurns ?? this.maxTurns,
    stage: stage ?? this.stage,
    steps: steps ?? this.steps,
    liveTextTail: liveTextTail ?? this.liveTextTail,
    startedAt: startedAt,
    finishedAt: finishedAt ?? this.finishedAt,
    active: active ?? this.active,
  );
}

/// 节流（80ms）缓存子代理运行期实时轨迹，供 `ToolSubagentPanel` 在执行态渲染进度，
/// 终态立即发布并按 LRU 上限回收，避免长会话内存增长。
@Riverpod(keepAlive: true)
class SubAgentLiveTracker extends _$SubAgentLiveTracker {
  static const _throttle = Duration(milliseconds: 80);
  static const _maxEntries = 30;
  static const _maxSteps = 40;
  static const _maxTailChars = 280;

  final Map<String, SubAgentLiveSnapshot> _buffer = {};
  Timer? _flushTimer;

  @override
  Map<String, SubAgentLiveSnapshot> build() {
    ref.onDispose(() {
      _flushTimer?.cancel();
      _flushTimer = null;
      _buffer.clear();
    });
    return const {};
  }

  void start({
    required String parentToolCallId,
    required String parentRunId,
    required String childRunId,
    required SubAgentProfile profile,
    required String description,
    required String modelLabel,
    required String profileName,
    required int maxTurns,
  }) {
    _buffer[parentToolCallId] = SubAgentLiveSnapshot(
      parentToolCallId: parentToolCallId,
      parentRunId: parentRunId,
      childRunId: childRunId,
      profile: profile,
      description: description,
      modelLabel: modelLabel,
      profileName: profileName,
      turn: 0,
      maxTurns: maxTurns,
      stage: '准备中',
      steps: const [],
      liveTextTail: '',
      startedAt: DateTime.now(),
      active: true,
    );
    _evictIfNeeded();
    _publishImmediately();
  }

  void updateStage(
    String parentToolCallId, {
    int? turn,
    String? stage,
    String? liveTextTail,
    bool immediate = false,
  }) {
    final current = _buffer[parentToolCallId];
    if (current == null || !current.active) return;
    final clippedTail = liveTextTail == null
        ? null
        : _tail(liveTextTail, _maxTailChars);
    _buffer[parentToolCallId] = current.copyWith(
      turn: turn,
      stage: stage,
      liveTextTail: clippedTail,
    );
    if (immediate) {
      _publishImmediately();
    } else {
      _schedulePublish();
    }
  }

  void upsertStep(String parentToolCallId, SubAgentLiveStep step) {
    final current = _buffer[parentToolCallId];
    if (current == null || !current.active) return;
    final next = List<SubAgentLiveStep>.of(current.steps);
    final idx = next.indexWhere((entry) => entry.callId == step.callId);
    if (idx >= 0) {
      next[idx] = step;
    } else {
      next.add(step);
      if (next.length > _maxSteps) {
        next.removeRange(0, next.length - _maxSteps);
      }
    }
    _buffer[parentToolCallId] = current.copyWith(
      steps: List.unmodifiable(next),
      stage: step.status == ToolCallStatus.executing
          ? '执行：${step.label}'
          : current.stage,
    );
    _publishImmediately();
  }

  void finish(String parentToolCallId, {required String stage}) {
    final current = _buffer[parentToolCallId];
    if (current == null) return;
    _buffer[parentToolCallId] = current.copyWith(
      stage: stage,
      active: false,
      finishedAt: DateTime.now(),
    );
    _publishImmediately();
  }

  void _schedulePublish() {
    if (_flushTimer != null) return;
    _flushTimer = Timer(_throttle, () {
      _flushTimer = null;
      _publishImmediately();
    });
  }

  void _publishImmediately() {
    _flushTimer?.cancel();
    _flushTimer = null;
    if (!ref.mounted) return;
    state = Map<String, SubAgentLiveSnapshot>.unmodifiable(_buffer);
  }

  void _evictIfNeeded() {
    if (_buffer.length <= _maxEntries) return;
    final inactiveKeys = [
      for (final entry in _buffer.entries)
        if (!entry.value.active) entry.key,
    ];
    for (final key in inactiveKeys) {
      if (_buffer.length <= _maxEntries) break;
      _buffer.remove(key);
    }
  }

  static String _tail(String raw, int limit) {
    final trimmed = raw.trim();
    if (trimmed.length <= limit) return trimmed;
    return '…${trimmed.substring(trimmed.length - limit)}';
  }
}
