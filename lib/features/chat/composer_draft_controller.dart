import 'dart:async';

import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../core/utils/logger.dart';
import '../../data/repositories/composer_draft_repository.dart';
import 'active_conversation.dart';

part 'composer_draft_controller.g.dart';

/// 从当前会话状态推导草稿槽位键。
String composerDraftScopeKeyFromState(ActiveConversationState active) =>
    composerDraftScopeKeyFor(
      conversationId: active.conversationId,
      projectId: active.projectId,
      isTemporary: active.draftTemporary,
    );

/// 输入栏草稿控制器的轻量通知态：仅在冷启动从本地库恢复出草稿时递增，
/// 避免每次按键触发整棵输入栏重建。
class ComposerDraftState {
  const ComposerDraftState({this.hydrationRevision = 0});

  final int hydrationRevision;
}

/// 跨会话与重启持久化的聊天输入栏未发送文字草稿管理。
///
/// 职责边界：
/// - 输入：按槽位键的实时草稿更新、发送受理后的条件清空、切会话/退后台时的立即落库；
/// - 输出：同步可读的内存草稿快照 [draftFor] 与冷启动恢复版本信号；
/// - 副作用：防抖并按槽位串行写入加密 SQLite，销毁时取消全部未触发定时器。
@Riverpod(keepAlive: true)
class ComposerDraftController extends _$ComposerDraftController {
  static const _saveDebounce = Duration(milliseconds: 200);

  final Map<String, String> _drafts = <String, String>{};
  // 记录本次启动后已被用户编辑、清空或删除的槽位，防止异步冷启动读取覆盖最新操作。
  final Set<String> _touchedKeys = <String>{};
  final Map<String, Timer> _debounceTimers = <String, Timer>{};
  final Map<String, Future<void>> _persistChains = <String, Future<void>>{};
  Future<void>? _initFuture;

  @override
  ComposerDraftState build() {
    ref.onDispose(() {
      for (final timer in _debounceTimers.values) {
        timer.cancel();
      }
      _debounceTimers.clear();
    });
    return const ComposerDraftState();
  }

  /// 幂等冷启动恢复：仅回填当前尚未被用户触碰过的槽位，避免覆盖刚输入的内容。
  Future<void> initialize() {
    return _initFuture ??= _loadPersistedDrafts();
  }

  Future<void> _loadPersistedDrafts() async {
    try {
      final repository = await ref.read(composerDraftRepositoryProvider.future);
      final persisted = await repository.loadAll();
      if (!ref.mounted || persisted.isEmpty) return;
      var changed = false;
      for (final entry in persisted.entries) {
        if (_touchedKeys.contains(entry.key)) continue;
        if (_drafts[entry.key] != entry.value) {
          _drafts[entry.key] = entry.value;
          changed = true;
        }
      }
      if (changed && ref.mounted) {
        state = ComposerDraftState(
          hydrationRevision: state.hydrationRevision + 1,
        );
      }
    } on Object {
      AppLogger.warning('恢复聊天输入栏持久化草稿失败');
    }
  }

  /// 同步读取指定槽位当前的未发送草稿；不存在时返回空串。
  String draftFor(String scopeKey) => _drafts[scopeKey] ?? '';

  /// 记录实时编辑内容并防抖落库。
  void updateDraft(String scopeKey, String text) {
    final previous = _drafts[scopeKey] ?? '';
    if (previous == text) return;
    _touchedKeys.add(scopeKey);
    if (text.isEmpty) {
      _drafts.remove(scopeKey);
    } else {
      _drafts[scopeKey] = text;
    }
    _debounceTimers.remove(scopeKey)?.cancel();
    _debounceTimers[scopeKey] = Timer(_saveDebounce, () {
      _debounceTimers.remove(scopeKey);
      if (!ref.mounted) return;
      _enqueuePersist(scopeKey, _drafts[scopeKey] ?? '');
    });
  }

  /// 清空指定槽位草稿并立即删库；传入 [onlyIfMatches] 时仅在草稿仍为该内容时清空，
  /// 防止发送受理回执晚于用户再次编辑时误删新文字。
  Future<void> clearDraft(String scopeKey, {String? onlyIfMatches}) {
    final current = _drafts[scopeKey] ?? '';
    if (onlyIfMatches != null && current != onlyIfMatches) {
      return Future<void>.value();
    }
    _touchedKeys.add(scopeKey);
    _drafts.remove(scopeKey);
    _debounceTimers.remove(scopeKey)?.cancel();
    return _enqueuePersist(scopeKey, '');
  }

  /// 立即刷出指定槽位挂起的防抖写入；未改动的槽位不会误写空串覆盖尚未恢复的库数据。
  Future<void> flush(String scopeKey) {
    final pendingTimer = _debounceTimers.remove(scopeKey);
    if (pendingTimer != null) {
      pendingTimer.cancel();
      return _enqueuePersist(scopeKey, _drafts[scopeKey] ?? '');
    }
    return _persistChains[scopeKey] ?? Future<void>.value();
  }

  /// 立即刷出全部挂起草稿（应用退后台或销毁前调用）。
  Future<void> flushAll() {
    final keys = _debounceTimers.keys.toList(growable: false);
    for (final key in keys) {
      _debounceTimers.remove(key)?.cancel();
      _enqueuePersist(key, _drafts[key] ?? '');
    }
    if (_persistChains.isEmpty) return Future<void>.value();
    return Future.wait(_persistChains.values.toList(growable: false));
  }

  Future<void> _enqueuePersist(String scopeKey, String snapshot) {
    if (!ref.mounted) return Future<void>.value();
    final previous = _persistChains[scopeKey] ?? Future<void>.value();
    late final Future<void> next;
    next = previous
        .catchError((Object _) {})
        .then((_) async {
          if (!ref.mounted) return;
          final repository = await ref.read(
            composerDraftRepositoryProvider.future,
          );
          if (!ref.mounted) return;
          await repository.save(scopeKey, snapshot);
        })
        .catchError((Object _) {
          AppLogger.warning('持久化聊天输入栏草稿失败');
        })
        .whenComplete(() {
          if (identical(_persistChains[scopeKey], next)) {
            _persistChains.remove(scopeKey);
          }
        });
    _persistChains[scopeKey] = next;
    return next;
  }
}
