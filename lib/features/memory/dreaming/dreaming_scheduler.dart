import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/utils/logger.dart';
import '../../../data/datasources/local/model_catalog_cache.dart';
import '../../../data/datasources/local/secure_key_storage.dart';
import '../../../data/datasources/local/settings_storage.dart';
import '../../../data/models/personalization.dart';
import '../../../data/repositories/agent_context_repository.dart';
import '../../../data/repositories/agent_run_repository.dart';
import '../../../data/repositories/assistant_repository.dart';
import '../../../data/repositories/conversation_repository.dart';
import '../../../data/repositories/memory_consolidation_repository.dart';
import '../../../data/repositories/memory_repository.dart';
import '../../../data/repositories/model_request_repository.dart';
import '../../../data/repositories/personalization_repository.dart';
import '../../../data/repositories/provider_credential_resolver.dart';
import '../../../data/repositories/provider_profile_repository.dart';
import '../../../providers/provider_factory.dart';
import '../memory_embedding_service.dart';
import 'memory_consolidator.dart';

part 'dreaming_scheduler.g.dart';

/// 异步记忆整理调度器（不依赖 Android 常驻后台服务，按对话增量、空闲计时与前后台恢复时机运行）。
///
/// 职责边界：
/// - 输入：应用启动恢复事件、生命周期变化、主对话完成通知、开关变更与手动整理请求；
/// - 输出：非阻塞调度 [MemoryConsolidator] 并返回手动整理摘要；
/// - 副作用：维护轻量进程内空闲计时器与并发锁，防止重叠整理与重复计费。
class DreamingScheduler {
  DreamingScheduler({
    required this.consolidator,
    required this.personalization,
    required this.consolidation,
    required this.conversations,
    this.onBeginRun,
    this.onEndRun,
    this.clock = DateTime.now,
    this.switchCheckDelay = defaultSwitchCheckDelay,
  });

  /// 新建或切换会话时对上一会话设置的默认延迟检查窗口（防连切多会话刷屏，短时间切回可重置）。
  static const Duration defaultSwitchCheckDelay = Duration(seconds: 90);

  final MemoryConsolidator consolidator;
  final PersonalizationRepository personalization;
  final MemoryConsolidationRepository consolidation;
  final ConversationRepository conversations;
  final void Function()? onBeginRun;
  final void Function()? onEndRun;
  final DateTime Function() clock;
  final Duration switchCheckDelay;

  final Map<String, Timer> _idleTimers = {};
  final Set<String> _recentActiveConversationIds = {};
  static const int _maxRecentActiveConversations = 20;

  Future<void> _executionLock = Future<void>.value();
  bool _startupRecovered = false;
  bool _drainScheduled = false;
  bool _drainRequested = false;
  int _manualPending = 0;
  bool _disposed = false;

  bool _isBackgroundConsolidationEnabled(
    GlobalPersonalizationSettings global,
  ) =>
      global.personalizationEnabled &&
      global.memoryEnabled &&
      !global.memoryWriteDisabled &&
      global.dreaming.updateMode != MemoryUpdateMode.explicitOnly;

  /// 串行互斥调度锁：自动队列消费与手动触发严格排队，杜绝并发双跑绕过配额。
  Future<T> _runExclusive<T>(Future<T> Function() action) {
    final previous = _executionLock;
    final completer = Completer<void>();
    _executionLock = previous.then((_) => completer.future);

    Future<T> run() async {
      await previous;
      try {
        return await action();
      } finally {
        if (!completer.isCompleted) completer.complete();
      }
    }

    return run();
  }

  /// 应用启动时将上次中断残留的 `running` 任务恢复为 `queued`，并补查持久化到期的待整理会话。
  ///
  /// 仅在进程冷启动首次调用时重置遗留 `running` 任务，避免前后台恢复误重置进程内正在执行的任务。
  Future<void> recoverOnStartup() async {
    try {
      if (!_startupRecovered) {
        _startupRecovered = true;
        await consolidation.recoverInterruptedJobs();
      }
      final global = await personalization.load();
      if (!_isBackgroundConsolidationEnabled(global)) {
        _cancelAllIdleTimers();
        await consolidation.cancelPendingJobs(reason: '自动记忆整理已关闭');
        return;
      }
      await checkDueConversations();
    } catch (error) {
      AppLogger.warning('启动恢复自动记忆整理队列失败 (${error.runtimeType})');
    }
  }

  /// 扫描持久化的待整理水位与到期时间：已到期会话立即检查入队并排水，未到期会话恢复剩余时长计时器。
  Future<void> checkDueConversations({DateTime? now}) async {
    if (_disposed) return;
    final current = now ?? clock();
    try {
      final global = await personalization.load();
      if (!_isBackgroundConsolidationEnabled(global)) {
        _cancelAllIdleTimers();
        return;
      }
      final pending = await consolidation.listPendingCheckpoints();
      var anyEnqueued = false;
      for (final cp in pending) {
        final dueAt = cp.dueAt;
        if (dueAt == null) continue;
        if (cp.isInRetryCooldown(current)) {
          _scheduleIdleCheck(
            cp.conversationId,
            cp.nextRetryAt!.difference(current),
          );
          continue;
        }
        if (!dueAt.isAfter(current)) {
          final job = await consolidator.enqueueConversationIfEligible(
            cp.conversationId,
            ignoreThreshold: true,
            respectBackoff: true,
            now: current,
          );
          if (job != null) {
            _cancelIdleTimer(cp.conversationId);
            anyEnqueued = true;
          }
        } else {
          _scheduleIdleCheck(cp.conversationId, dueAt.difference(current));
        }
      }
      final queued = await consolidation.listQueuedJobs(limit: 1);
      if (anyEnqueued || queued.isNotEmpty) {
        unawaited(_drainSafe());
      }
    } catch (error) {
      AppLogger.warning('补查到期记忆整理任务失败 (${error.runtimeType})');
    }
  }

  /// 新建或切换会话时的纯本地调度事件（切换页面本身绝不直接触发模型调用）。
  ///
  /// - 离开 [fromConversationId] 时若存在未整理增量，缩短持久化到期时间为延迟窗口等待聚合检查；
  /// - 切回 [toConversationId] 时若仍有待整理增量，重置为空闲阈值避免打断继续对话。
  Future<void> notifyConversationSwitched({
    String? fromConversationId,
    String? toConversationId,
    DateTime? now,
  }) async {
    if (_disposed) return;
    if (fromConversationId == toConversationId) return;
    final current = now ?? clock();
    try {
      final global = await personalization.load();
      if (!_isBackgroundConsolidationEnabled(global)) return;

      if (fromConversationId != null && fromConversationId.isNotEmpty) {
        final pending = await consolidator.inspectPendingIncremental(
          fromConversationId,
        );
        if (pending.hasIncremental) {
          final idleDuration = Duration(minutes: global.dreaming.idleMinutes);
          final delay = switchCheckDelay < idleDuration
              ? switchCheckDelay
              : idleDuration;
          final targetDue = current.add(delay);
          await consolidation.rescheduleDueAt(
            fromConversationId,
            dueAt: targetDue,
            onlyIfEarlier: true,
            pendingLastMessageId: pending.latestMessageId,
            now: current,
          );
          _rememberActiveConversation(fromConversationId);
          _scheduleIdleCheck(fromConversationId, delay);
        }
      }

      if (toConversationId != null && toConversationId.isNotEmpty) {
        final existing = await consolidation.getScheduleState(toConversationId);
        if (existing != null &&
            existing.hasPendingWork &&
            !existing.isInRetryCooldown(current)) {
          final idleDelay = Duration(minutes: global.dreaming.idleMinutes);
          await consolidation.rescheduleDueAt(
            toConversationId,
            dueAt: current.add(idleDelay),
            onlyIfEarlier: false,
            now: current,
          );
          _scheduleIdleCheck(toConversationId, idleDelay);
        }
      }
    } catch (error) {
      AppLogger.warning('处理会话切换整理调度失败 (${error.runtimeType})');
    }
  }

  /// 主动压缩长对话完成后检查尚未处理的增量（复用刚落库的压缩摘要，避免重复付费）。
  Future<void> notifyCompactionCompleted(
    String conversationId, {
    DateTime? now,
  }) async {
    if (_disposed) return;
    final current = now ?? clock();
    try {
      final thread = await conversations.getThread(conversationId);
      if (thread == null || thread.conversation.isTemporary) return;
      final global = await personalization.load();
      if (!_isBackgroundConsolidationEnabled(global)) return;
      final job = await consolidator.enqueueConversationIfEligible(
        conversationId,
        ignoreThreshold: true,
        respectBackoff: true,
        now: current,
      );
      if (job != null) {
        _cancelIdleTimer(conversationId);
        unawaited(_drainSafe());
      }
    } catch (error) {
      AppLogger.warning('长对话压缩后触发记忆整理失败 (${error.runtimeType})');
    }
  }

  /// 主对话回合结束后通知调度器：先过滤临时会话，再按消息阈值即刻入队或持久化并刷新空闲计时器。
  Future<void> notifyTurnCompleted(
    String conversationId, {
    DateTime? now,
  }) async {
    if (_disposed) return;
    final current = now ?? clock();
    try {
      final thread = await conversations.getThread(conversationId);
      if (thread == null || thread.conversation.isTemporary) {
        _cancelIdleTimer(conversationId);
        _recentActiveConversationIds.remove(conversationId);
        return;
      }
      final global = await personalization.load();
      if (!_isBackgroundConsolidationEnabled(global)) {
        _cancelAllIdleTimers();
        return;
      }
      _rememberActiveConversation(conversationId);
      final job = await consolidator.enqueueConversationIfEligible(
        conversationId,
        ignoreThreshold: false,
        respectBackoff: true,
        now: current,
      );
      if (job != null) {
        _cancelIdleTimer(conversationId);
        unawaited(_drainSafe());
        return;
      }
      final pending = await consolidator.inspectPendingIncremental(
        conversationId,
      );
      if (!pending.hasIncremental) {
        _cancelIdleTimer(conversationId);
        return;
      }
      final idleDelay = Duration(minutes: global.dreaming.idleMinutes);
      await consolidation.rescheduleDueAt(
        conversationId,
        dueAt: current.add(idleDelay),
        onlyIfEarlier: false,
        pendingLastMessageId: pending.latestMessageId,
        now: current,
      );
      _scheduleIdleCheck(conversationId, idleDelay);
    } catch (error) {
      AppLogger.warning('评估自动记忆整理触发失败 (${error.runtimeType})');
    }
  }

  /// 响应应用前后台生命周期切换（Android 优先在重新打开或进入空闲时补查，不启常驻服务）。
  Future<void> onAppLifecycleChanged(AppLifecycleState state) async {
    if (_disposed) return;
    if (state == AppLifecycleState.resumed) {
      if (!_startupRecovered) {
        await recoverOnStartup();
        return;
      }
      final global = await personalization.load();
      if (!_isBackgroundConsolidationEnabled(global)) {
        _cancelAllIdleTimers();
        await consolidation.cancelPendingJobs(reason: '自动记忆整理已关闭');
        return;
      }
      await checkDueConversations();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      final candidates = _recentActiveConversationIds.toList(growable: false);
      if (candidates.isEmpty) return;
      final global = await personalization.load();
      if (!_isBackgroundConsolidationEnabled(global)) return;
      var anyEnqueued = false;
      final current = clock();
      for (final convId in candidates) {
        final job = await consolidator.enqueueConversationIfEligible(
          convId,
          ignoreThreshold: false,
          respectBackoff: true,
          now: current,
        );
        if (job != null) {
          _cancelIdleTimer(convId);
          anyEnqueued = true;
        }
      }
      if (anyEnqueued) unawaited(_drainSafe());
    }
  }

  /// 用户关闭自动整理时立即取消所有会话空闲计时器与尚未完成的排队任务。
  Future<void> onDreamingDisabled() async {
    _cancelAllIdleTimers();
    _recentActiveConversationIds.clear();
    await consolidation.cancelPendingJobs(reason: '已关闭自动记忆整理');
  }

  /// 用户在界面手动点击「立即整理」时与后台调度串行排队执行一次增量整理。
  Future<ConsolidationRunSummary> triggerManual({
    String? conversationId,
  }) async {
    if (_disposed) {
      return const ConsolidationRunSummary(
        processedJobs: 0,
        committedOps: 0,
        awaitingApprovalOps: 0,
        skippedOrFailedJobs: 0,
        message: '记忆整理调度器已停止',
      );
    }
    _manualPending++;
    try {
      return await _runExclusive(() async {
        if (_disposed) {
          return const ConsolidationRunSummary(
            processedJobs: 0,
            committedOps: 0,
            awaitingApprovalOps: 0,
            skippedOrFailedJobs: 0,
            message: '记忆整理调度器已停止',
          );
        }
        onBeginRun?.call();
        try {
          final global = await personalization.load();
          if (!global.personalizationEnabled || !global.memoryEnabled) {
            return const ConsolidationRunSummary(
              processedJobs: 0,
              committedOps: 0,
              awaitingApprovalOps: 0,
              skippedOrFailedJobs: 0,
              message: '先开启个性化与长期记忆开关',
            );
          }
          if (global.memoryWriteDisabled) {
            return const ConsolidationRunSummary(
              processedJobs: 0,
              committedOps: 0,
              awaitingApprovalOps: 0,
              skippedOrFailedJobs: 0,
              message: '当前已禁止记忆写入',
            );
          }
          if (global.dreaming.updateMode == MemoryUpdateMode.explicitOnly) {
            return const ConsolidationRunSummary(
              processedJobs: 0,
              committedOps: 0,
              awaitingApprovalOps: 0,
              skippedOrFailedJobs: 0,
              message: '先开启自动记忆整理开关',
            );
          }

          final current = clock();
          if (conversationId != null) {
            final job = await consolidator.enqueueConversationIfEligible(
              conversationId,
              ignoreThreshold: true,
              respectBackoff: false,
              clearFailureCooldown: true,
              now: current,
            );
            if (job != null) _cancelIdleTimer(conversationId);
          } else {
            final candidateIds = <String>{};
            final failedIds = await consolidation
                .listFailedRetryableConversationIds(limit: 10);
            candidateIds.addAll(failedIds);
            final dueCheckpoints = await consolidation.listPendingCheckpoints(
              limit: 10,
            );
            for (final cp in dueCheckpoints) {
              candidateIds.add(cp.conversationId);
            }
            final recent = await conversations.watchConversations().first;
            for (final conv in recent.take(5)) {
              if (!conv.isTemporary) candidateIds.add(conv.id);
            }
            for (final convId in candidateIds) {
              final job = await consolidator.enqueueConversationIfEligible(
                convId,
                ignoreThreshold: true,
                respectBackoff: false,
                clearFailureCooldown: true,
                now: current,
              );
              if (job != null) _cancelIdleTimer(convId);
            }
          }
          return await consolidator.drainQueue(maxJobs: 8);
        } finally {
          onEndRun?.call();
        }
      });
    } finally {
      _manualPending--;
    }
  }

  /// 手动恢复指定失败/冷却中的会话并按序消化完其全部积压增量。
  Future<ConsolidationRunSummary> retryFailedConversation(
    String conversationId,
  ) async {
    if (_disposed) {
      return const ConsolidationRunSummary(
        processedJobs: 0,
        committedOps: 0,
        awaitingApprovalOps: 0,
        skippedOrFailedJobs: 0,
        message: '记忆整理调度器已停止',
      );
    }
    _manualPending++;
    try {
      return await _runExclusive(() async {
        if (_disposed) {
          return const ConsolidationRunSummary(
            processedJobs: 0,
            committedOps: 0,
            awaitingApprovalOps: 0,
            skippedOrFailedJobs: 0,
            message: '记忆整理调度器已停止',
          );
        }
        onBeginRun?.call();
        try {
          final global = await personalization.load();
          if (!global.personalizationEnabled || !global.memoryEnabled) {
            return const ConsolidationRunSummary(
              processedJobs: 0,
              committedOps: 0,
              awaitingApprovalOps: 0,
              skippedOrFailedJobs: 0,
              message: '先开启个性化与长期记忆开关',
            );
          }
          if (global.memoryWriteDisabled ||
              global.dreaming.updateMode == MemoryUpdateMode.explicitOnly) {
            return const ConsolidationRunSummary(
              processedJobs: 0,
              committedOps: 0,
              awaitingApprovalOps: 0,
              skippedOrFailedJobs: 0,
              message: '当前已关闭自动记忆整理',
            );
          }
          _cancelIdleTimer(conversationId);
          return await consolidator.retryFailedConversation(
            conversationId,
            now: clock(),
          );
        } finally {
          onEndRun?.call();
        }
      });
    } finally {
      _manualPending--;
    }
  }

  void _rememberActiveConversation(String conversationId) {
    _recentActiveConversationIds.remove(conversationId);
    _recentActiveConversationIds.add(conversationId);
    while (_recentActiveConversationIds.length >
        _maxRecentActiveConversations) {
      _recentActiveConversationIds.remove(_recentActiveConversationIds.first);
    }
  }

  void _cancelIdleTimer(String conversationId) {
    _idleTimers.remove(conversationId)?.cancel();
  }

  void _cancelAllIdleTimers() {
    for (final timer in _idleTimers.values) {
      timer.cancel();
    }
    _idleTimers.clear();
  }

  void _scheduleIdleCheck(String conversationId, Duration delay) {
    _idleTimers.remove(conversationId)?.cancel();
    _idleTimers[conversationId] = Timer(delay, () async {
      _idleTimers.remove(conversationId);
      if (_disposed) return;
      try {
        final thread = await conversations.getThread(conversationId);
        if (thread == null || thread.conversation.isTemporary) {
          _recentActiveConversationIds.remove(conversationId);
          return;
        }
        final global = await personalization.load();
        if (!_isBackgroundConsolidationEnabled(global)) {
          return;
        }
        final job = await consolidator.enqueueConversationIfEligible(
          conversationId,
          ignoreThreshold: true,
          respectBackoff: true,
          now: clock(),
        );
        if (job != null) {
          await _drainSafe();
        }
      } catch (error) {
        AppLogger.warning('空闲定时整理触发失败 (${error.runtimeType})');
      }
    });
  }

  Future<void> _drainSafe() async {
    if (_disposed) return;
    if (_drainScheduled) {
      _drainRequested = true;
      return;
    }
    _drainScheduled = true;
    try {
      await _runExclusive(() async {
        if (_disposed) return;
        onBeginRun?.call();
        try {
          var passes = 0;
          const maxPasses = 10;
          while (!_disposed && passes < maxPasses) {
            _drainRequested = false;
            passes++;
            final summary = await consolidator.drainQueue(maxJobs: 6);
            if (_disposed) break;
            if (_manualPending > 0) {
              // 让等待中的手动触发尽快获得锁，剩余任务在之后继续消费。
              _drainRequested = true;
              break;
            }
            if (_drainRequested) continue;
            if (summary.processedJobs > 0) {
              final remaining = await consolidation.listQueuedJobs(limit: 1);
              if (remaining.isNotEmpty) continue;
            }
            break;
          }
        } catch (error) {
          AppLogger.warning('执行自动记忆整理队列失败 (${error.runtimeType})');
        } finally {
          onEndRun?.call();
        }
      });
    } finally {
      _drainScheduled = false;
    }
    if (_drainRequested && !_disposed) {
      _drainRequested = false;
      unawaited(_drainSafe());
    }
  }

  void dispose() {
    _disposed = true;
    _cancelAllIdleTimers();
    _recentActiveConversationIds.clear();
  }
}

@Riverpod(
  keepAlive: true,
  dependencies: [settingsStorage, modelCatalog, memoryEmbeddingService],
)
Future<MemoryConsolidator> memoryConsolidator(
  Ref ref,
) async => MemoryConsolidator(
  conversations: await ref.watch(conversationRepositoryProvider.future),
  assistants: await ref.watch(assistantRepositoryProvider.future),
  memories: await ref.watch(memoryRepositoryProvider.future),
  personalization: await ref.watch(personalizationRepositoryProvider.future),
  consolidation: await ref.watch(memoryConsolidationRepositoryProvider.future),
  requests: await ref.watch(modelRequestRepositoryProvider.future),
  runs: await ref.watch(agentRunRepositoryProvider.future),
  contextSummaries: await ref.watch(agentContextRepositoryProvider.future),
  profiles: await ref.watch(providerProfileRepositoryProvider.future),
  keys: ref.watch(secureKeyStorageProvider),
  credentials: ref.watch(providerCredentialResolverProvider),
  settings: ref.watch(settingsStorageProvider),
  loadModelCatalog: () => ref.read(modelCatalogProvider.future),
  buildProvider: ref.watch(aiProviderFactoryProvider),
  embeddingService: await ref.watch(memoryEmbeddingServiceProvider.future),
);

/// 进程内记忆整理运行态计数（与数据库 `runningJobs` 共同驱动全局「正在整理」展示，脱离单页生命周期）。
@Riverpod(keepAlive: true)
class DreamingRunActivity extends _$DreamingRunActivity {
  @override
  int build() => 0;

  void begin() => state = state + 1;

  void end() => state = state > 0 ? state - 1 : 0;
}

/// 当前是否存在进行中的记忆整理（进程内手动/自动运行或数据库 `running` 任务）。
@riverpod
bool isDreamingRunning(Ref ref) {
  final inProcess = ref.watch(dreamingRunActivityProvider) > 0;
  final stats = ref.watch(memoryConsolidationStatsProvider).value;
  return inProcess || (stats?.runningJobs ?? 0) > 0;
}

@Riverpod(keepAlive: true, dependencies: [memoryConsolidator])
Future<DreamingScheduler> dreamingScheduler(Ref ref) async {
  final scheduler = DreamingScheduler(
    consolidator: await ref.watch(memoryConsolidatorProvider.future),
    personalization: await ref.watch(personalizationRepositoryProvider.future),
    consolidation: await ref.watch(
      memoryConsolidationRepositoryProvider.future,
    ),
    conversations: await ref.watch(conversationRepositoryProvider.future),
    onBeginRun: () {
      if (ref.mounted) {
        ref.read(dreamingRunActivityProvider.notifier).begin();
      }
    },
    onEndRun: () {
      if (ref.mounted) {
        ref.read(dreamingRunActivityProvider.notifier).end();
      }
    },
  );
  ref.onDispose(scheduler.dispose);
  return scheduler;
}
