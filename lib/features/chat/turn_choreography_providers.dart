import 'dart:async';

import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../data/models/agent_run.dart';
import '../../data/models/tool_call_record.dart';
import '../../data/repositories/agent_run_repository.dart';
import '../../data/repositories/tool_call_repository.dart';

part 'turn_choreography_providers.g.dart';

/// 一轮助手运行的时间与状态快照，仅用于抬头计时与针脚行总用时展示。
class TurnRunTiming {
  const TurnRunTiming({
    required this.createdAt,
    required this.status,
    this.finishedAt,
  });

  final DateTime createdAt;
  final DateTime? finishedAt;
  final RunStatus status;

  bool get isStopped => status == RunStatus.stopped;

  Duration? get duration {
    final end = finishedAt;
    if (end == null) return null;
    final diff = end.difference(createdAt);
    return diff.isNegative ? Duration.zero : diff;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TurnRunTiming &&
          other.createdAt == createdAt &&
          other.finishedAt == finishedAt &&
          other.status == status;

  @override
  int get hashCode => Object.hash(createdAt, finishedAt, status);
}

/// 批量订阅单轮助手消息关联的全部工具记录（以逗号拼接的有序去重 ID 作为稳定键）。
@riverpod
Stream<Map<String, ToolCallRecord>> turnToolCalls(Ref ref, String idsKey) {
  if (idsKey.isEmpty) {
    return Stream.value(const <String, ToolCallRecord>{});
  }
  // 在同步函数体内完成 ref.watch，避免流微任务启动前 provider 已自动销毁触发 UnmountedRefException。
  var disposed = false;
  ref.onDispose(() => disposed = true);
  final repoFuture = ref.watch(toolCallRepositoryProvider.future);
  return _watchTurnToolCalls(repoFuture, idsKey, isDisposed: () => disposed);
}

Stream<Map<String, ToolCallRecord>> _watchTurnToolCalls(
  Future<ToolCallRepository> repoFuture,
  String idsKey, {
  required bool Function() isDisposed,
}) async* {
  final repository = await repoFuture;
  if (isDisposed()) return;
  final ids = idsKey.split(',');
  try {
    yield* repository.watchByIds(ids);
    return;
  } on UnimplementedError {
    // 替身仓储只实现了单条 watchById 时，退化为按 ID 合并订阅。
  }
  yield* _combineWatchById(repository, ids);
}

Stream<Map<String, ToolCallRecord>> _combineWatchById(
  ToolCallRepository repository,
  List<String> ids,
) {
  final controller = StreamController<Map<String, ToolCallRecord>>();
  final latest = <String, ToolCallRecord>{};
  final subs = <StreamSubscription<ToolCallRecord>>[];
  controller.onListen = () {
    for (final id in ids) {
      subs.add(
        repository
            .watchById(id)
            .listen(
              (record) {
                latest[id] = record;
                if (!controller.isClosed) {
                  controller.add(Map.unmodifiable(latest));
                }
              },
              onError: (Object error, StackTrace stack) {
                if (!controller.isClosed) controller.addError(error, stack);
              },
            ),
      );
    }
  };
  controller.onCancel = () async {
    for (final sub in subs) {
      await sub.cancel();
    }
    subs.clear();
  };
  return controller.stream;
}

/// 订阅单次运行的起止时间戳与终态，屏蔽无关字段刷新。
@riverpod
Stream<TurnRunTiming?> turnRunTiming(Ref ref, String runId) {
  var disposed = false;
  ref.onDispose(() => disposed = true);
  final repoFuture = ref.watch(agentRunRepositoryProvider.future);
  return _watchTurnRunTiming(repoFuture, runId, isDisposed: () => disposed);
}

Stream<TurnRunTiming?> _watchTurnRunTiming(
  Future<AgentRunRepository> repoFuture,
  String runId, {
  required bool Function() isDisposed,
}) async* {
  final repository = await repoFuture;
  if (isDisposed()) return;
  yield* repository
      .watchById(runId)
      .map(
        (run) => run == null
            ? null
            : TurnRunTiming(
                createdAt: run.createdAt,
                finishedAt: run.finishedAt,
                status: run.status,
              ),
      )
      .distinct();
}
