import 'dart:async';

import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../data/models/chat_message.dart';
import '../../data/models/message_part.dart';
import '../../data/models/writing_block.dart';
import '../../data/repositories/writing_block_repository.dart';
import 'writing_block_perception.dart';

part 'writing_block_session.g.dart';

/// 待润色请求追踪：用于迟到 AI 新版本回填与并发手改冲突检测。
class PendingWritingPolish {
  const PendingWritingPolish({
    required this.snapshot,
    required this.source,
    required this.createdAt,
  });

  final FrozenWritingDraftSnapshot snapshot;
  final WritingBlockVersionSource source;
  final DateTime createdAt;
}

/// 单个会话内的文案块交互态（绑定目标、排除集合、聚焦信号与进行中润色追踪）。
class WritingBlockComposerState {
  const WritingBlockComposerState({
    this.boundTarget,
    this.boundViaPolishButton = false,
    this.dismissedKeys = const {},
    this.focusRequestRevision = 0,
    this.pendingPolish,
  });

  final WritingBlockTargetRef? boundTarget;
  final bool boundViaPolishButton;
  final Set<String> dismissedKeys;
  final int focusRequestRevision;
  final PendingWritingPolish? pendingPolish;

  WritingBlockComposerState copyWith({
    WritingBlockTargetRef? boundTarget,
    bool clearBoundTarget = false,
    bool? boundViaPolishButton,
    Set<String>? dismissedKeys,
    int? focusRequestRevision,
    PendingWritingPolish? pendingPolish,
    bool clearPendingPolish = false,
  }) {
    return WritingBlockComposerState(
      boundTarget: clearBoundTarget ? null : (boundTarget ?? this.boundTarget),
      boundViaPolishButton: clearBoundTarget
          ? false
          : (boundViaPolishButton ?? this.boundViaPolishButton),
      dismissedKeys: dismissedKeys ?? this.dismissedKeys,
      focusRequestRevision: focusRequestRevision ?? this.focusRequestRevision,
      pendingPolish: clearPendingPolish
          ? null
          : (pendingPolish ?? this.pendingPolish),
    );
  }
}

/// 提交瞬间冻结草稿的判定结果。
sealed class WritingBlockFreezeResult {
  const WritingBlockFreezeResult();
}

/// 本次发送未关联任何文案草稿。
class WritingBlockFreezeNone extends WritingBlockFreezeResult {
  const WritingBlockFreezeNone();
}

/// 成功刷盘并冻结了不可变快照。
class WritingBlockFreezeSuccess extends WritingBlockFreezeResult {
  const WritingBlockFreezeSuccess(this.snapshot);
  final FrozenWritingDraftSnapshot snapshot;
}

/// 显式绑定的目标已失效（消息已删、切换了分支或草稿内容被清空），阻断误发并提示用户。
class WritingBlockFreezeInvalid extends WritingBlockFreezeResult {
  const WritingBlockFreezeInvalid(this.reason);
  final String reason;
}

class _PendingDraftWrite {
  _PendingDraftWrite({
    required this.conversationId,
    required this.branchId,
    required this.messageId,
    required this.blockId,
    required this.draftId,
    required this.originalContent,
    required this.localDraftText,
    this.baseVersionId,
  });

  final String conversationId;
  final String branchId;
  final String messageId;
  final String blockId;
  final String draftId;
  final String originalContent;
  String localDraftText;
  String? baseVersionId;
  Timer? timer;
}

/// 文案块会话态与防抖落盘控制器。
///
/// 职责边界：
/// - 维护 160ms 防抖本地草稿写入队列，并在提交/入队/Steer 前提供同步 [flushPendingDrafts]；
/// - 管理「继续润色」目标绑定（点击时不冻结，提交瞬间刷盘后再冻结不可变快照）；
/// - 跟踪并发润色与迟到 AI 新版本的冲突协调。
@Riverpod(keepAlive: true)
class WritingBlockSessionController extends _$WritingBlockSessionController {
  static const debounceDuration = Duration(milliseconds: 160);

  final Map<String, _PendingDraftWrite> _pendingWrites = {};
  final Set<Future<void>> _inFlightWrites = {};

  @override
  Map<String, WritingBlockComposerState> build() {
    ref.onDispose(() {
      for (final item in _pendingWrites.values) {
        item.timer?.cancel();
      }
      _pendingWrites.clear();
    });
    return const {};
  }

  WritingBlockComposerState forConversation(String conversationId) =>
      state[conversationId] ?? const WritingBlockComposerState();

  /// 计划一次 160ms 防抖草稿写入；若已有未落盘编辑，刷新内存值并重设计时器。
  void scheduleLocalDraftSave({
    required String conversationId,
    required String branchId,
    required String messageId,
    required String blockId,
    required String draftId,
    required String originalContent,
    required String localDraftText,
    String? baseVersionId,
  }) {
    final key = WritingBlockStateRecord.recordId(
      conversationId: conversationId,
      branchId: branchId,
      messageId: messageId,
      blockId: blockId,
    );
    final existing = _pendingWrites[key];
    existing?.timer?.cancel();
    final entry = _PendingDraftWrite(
      conversationId: conversationId,
      branchId: branchId,
      messageId: messageId,
      blockId: blockId,
      draftId: draftId,
      originalContent: originalContent,
      localDraftText: localDraftText,
      baseVersionId: baseVersionId,
    );
    entry.timer = Timer(debounceDuration, () {
      if (identical(_pendingWrites[key], entry)) {
        _pendingWrites.remove(key);
        unawaited(_commitDraftWrite(entry));
      }
    });
    _pendingWrites[key] = entry;
  }

  /// 读取某文案块尚未落盘的最新防抖文本（若存在）。
  String? peekPendingDraft({
    required String conversationId,
    required String branchId,
    required String messageId,
    required String blockId,
  }) {
    final key = WritingBlockStateRecord.recordId(
      conversationId: conversationId,
      branchId: branchId,
      messageId: messageId,
      blockId: blockId,
    );
    return _pendingWrites[key]?.localDraftText;
  }

  /// 提交请求或入队前同步刷盘全部未完成的 160ms 防抖编辑，保证冻结内容为最新手改稿。
  Future<void> flushPendingDrafts({String? conversationId}) async {
    final toFlush = <_PendingDraftWrite>[];
    final keysToRemove = <String>[];
    for (final entry in _pendingWrites.entries) {
      if (conversationId == null ||
          entry.value.conversationId == conversationId) {
        entry.value.timer?.cancel();
        toFlush.add(entry.value);
        keysToRemove.add(entry.key);
      }
    }
    for (final k in keysToRemove) {
      _pendingWrites.remove(k);
    }
    if (toFlush.isNotEmpty) {
      await Future.wait([for (final item in toFlush) _commitDraftWrite(item)]);
    }
    if (_inFlightWrites.isNotEmpty) {
      await Future.wait(List<Future<void>>.of(_inFlightWrites));
    }
  }

  Future<void> _commitDraftWrite(_PendingDraftWrite entry) async {
    final repo = await ref.read(writingBlockRepositoryProvider.future);
    final future = repo
        .saveLocalDraft(
          conversationId: entry.conversationId,
          branchId: entry.branchId,
          messageId: entry.messageId,
          blockId: entry.blockId,
          draftId: entry.draftId,
          originalContent: entry.originalContent,
          localDraftText: entry.localDraftText,
          baseVersionId: entry.baseVersionId,
        )
        .then((_) {});
    _inFlightWrites.add(future);
    try {
      await future;
    } finally {
      _inFlightWrites.remove(future);
    }
  }

  /// 点击「继续润色」或手动点选关联目标：只绑定目标身份，绝不在此时冻结正文。
  void bindTarget(
    WritingBlockTargetRef target, {
    bool requestFocus = true,
    bool viaPolishButton = true,
  }) {
    final current = forConversation(target.conversationId);
    final key = WritingBlockRepository.stateMapKey(
      messageId: target.messageId,
      blockId: target.blockId,
    );
    final nextDismissed = Set<String>.of(current.dismissedKeys)..remove(key);
    _update(
      target.conversationId,
      current.copyWith(
        boundTarget: target,
        boundViaPolishButton: viaPolishButton,
        dismissedKeys: nextDismissed,
        focusRequestRevision: requestFocus
            ? current.focusRequestRevision + 1
            : current.focusRequestRevision,
      ),
    );
  }

  /// 一键 `×` 取消本次草稿关联。
  void dismissTarget(String conversationId, {String? candidateKey}) {
    final current = forConversation(conversationId);
    final nextDismissed = Set<String>.of(current.dismissedKeys);
    if (candidateKey != null) {
      nextDismissed.add(candidateKey);
    } else if (current.boundTarget != null) {
      nextDismissed.add(
        WritingBlockRepository.stateMapKey(
          messageId: current.boundTarget!.messageId,
          blockId: current.boundTarget!.blockId,
        ),
      );
    }
    _update(
      conversationId,
      current.copyWith(clearBoundTarget: true, dismissedKeys: nextDismissed),
    );
  }

  /// 清除本轮 composer 绑定与排除态（发送后自动复原）。
  void clearComposerBinding(String conversationId) {
    final current = forConversation(conversationId);
    _update(
      conversationId,
      current.copyWith(clearBoundTarget: true, dismissedKeys: const {}),
    );
  }

  /// 真正提交（发送 / Steer / 入队）瞬间：先刷防抖盘、校验目标有效、再冻结不可变草稿快照。
  ///
  /// 排队或运行中插话入队时应传 [registerPendingPolish] = `false`，避免尚未发出的队列条目
  /// 提前覆盖当前运行中的会话对账槽；实际发送后由持久化用户消息上的快照元数据按轮精确对账。
  Future<WritingBlockFreezeResult> freezeTargetForSubmission({
    required String conversationId,
    required String activeBranchId,
    required List<ChatMessage> branchMessages,
    required String composerText,
    bool registerPendingPolish = true,
  }) async {
    // 1. 先同步刷盘所有未落库的 160ms 防抖编辑
    await flushPendingDrafts(conversationId: conversationId);

    final repo = await ref.read(writingBlockRepositoryProvider.future);
    final persistedStates = await repo.listByConversation(
      conversationId,
      branchId: activeBranchId,
    );
    final candidates = WritingBlockPerceptionEngine.collectCandidates(
      conversationId: conversationId,
      branchId: activeBranchId,
      branchMessages: branchMessages,
      states: persistedStates,
    );

    final composerState = forConversation(conversationId);
    final manualTarget = composerState.boundTarget;

    // 2. 若用户显式绑定了目标，严格校验目标仍存在于当前分支且内容未被撤销清空
    if (manualTarget != null) {
      if (manualTarget.branchId != activeBranchId &&
          !candidates.any(
            (c) =>
                c.messageId == manualTarget.messageId &&
                c.blockId == manualTarget.blockId,
          )) {
        clearComposerBinding(conversationId);
        return const WritingBlockFreezeInvalid('所选草稿已不在当前分支，请重新选择后再发送');
      }
      WritingBlockCandidate? matched;
      for (final c in candidates) {
        if (c.messageId == manualTarget.messageId &&
            c.blockId == manualTarget.blockId) {
          matched = c;
          break;
        }
      }
      if (matched == null) {
        clearComposerBinding(conversationId);
        return const WritingBlockFreezeInvalid('关联的文案草稿已删除或内容为空，请重新选择');
      }
      final content = matched.effectiveContent.trim();
      if (content.isEmpty) {
        clearComposerBinding(conversationId);
        return const WritingBlockFreezeInvalid('关联的文案草稿内容已清空，无法继续润色');
      }
      final snapshot = FrozenWritingDraftSnapshot.freeze(
        target: matched.toTargetRef(),
        baseVersionId: matched.activeVersionId,
        content: matched.effectiveContent,
      );
      _update(
        conversationId,
        composerState.copyWith(
          clearBoundTarget: true,
          dismissedKeys: const {},
          pendingPolish: registerPendingPolish
              ? PendingWritingPolish(
                  snapshot: snapshot,
                  source: WritingBlockVersionSource.polish,
                  createdAt: DateTime.now(),
                )
              : null,
        ),
      );
      return WritingBlockFreezeSuccess(snapshot);
    }

    // 3. 否则按纯规则引擎检查自动关联候选
    final evaluated = WritingBlockPerceptionEngine.evaluate(
      candidates: candidates,
      composerText: composerText,
      dismissedKeys: composerState.dismissedKeys,
    );
    final selected = evaluated.selected;
    if (selected == null) {
      if (composerState.dismissedKeys.isNotEmpty) {
        clearComposerBinding(conversationId);
      }
      return const WritingBlockFreezeNone();
    }
    final snapshot = FrozenWritingDraftSnapshot.freeze(
      target: selected.toTargetRef(),
      baseVersionId: selected.activeVersionId,
      content: selected.effectiveContent,
    );
    _update(
      conversationId,
      composerState.copyWith(
        clearBoundTarget: true,
        dismissedKeys: const {},
        pendingPolish: registerPendingPolish
            ? PendingWritingPolish(
                snapshot: snapshot,
                source: WritingBlockVersionSource.polish,
                createdAt: DateTime.now(),
              )
            : null,
      ),
    );
    return WritingBlockFreezeSuccess(snapshot);
  }

  /// 将不可变草稿快照编码为附带给模型的 [UiEventPart]（绝不自动注入未关联的本地手改稿）。
  ///
  /// 同时在内部 `meta` 字段持久化完整冻结快照，支持排队出队、连续多条润色与应用重启后按真实发包消息精确对账。
  static UiEventPart buildSnapshotEventPart(
    FrozenWritingDraftSnapshot snapshot,
  ) {
    final title = snapshot.target.title.isNotEmpty
        ? snapshot.target.title
        : snapshot.target.draftId;
    final observation =
        '<writing_block_context draft_id="${snapshot.target.draftId}" '
        'base_version="${snapshot.baseVersionId}" '
        'title="${title.replaceAll('"', '&quot;')}">\n'
        '${snapshot.frozenContent}\n'
        '</writing_block_context>';
    return UiEventPart(
      kind: UiEventKind.stateSnapshot,
      uiId: 'draft:${snapshot.target.draftId}',
      blockId: snapshot.target.blockId,
      title: '关联草稿 · $title',
      summary: '基于 ${snapshot.baseVersionId} 版本润色',
      observationText: observation,
      frozenAt: snapshot.frozenAt,
      meta: {'frozenDraftSnapshot': snapshot.toJson()},
    );
  }

  /// 从已落库的用户消息中提取附带的不可变冻结草稿快照（供当前运行结束时按轮精确对账）。
  static FrozenWritingDraftSnapshot? extractSnapshotFromMessage(
    ChatMessage userMessage,
  ) {
    for (final part in userMessage.parts) {
      if (part is! UiEventPart || !part.uiId.startsWith('draft:')) continue;
      final raw = part.meta?['frozenDraftSnapshot'];
      if (raw is Map) {
        final decoded = FrozenWritingDraftSnapshot.fromJson(
          Map<String, dynamic>.from(raw),
        );
        if (decoded.target.messageId.isNotEmpty &&
            decoded.target.blockId.isNotEmpty) {
          return decoded;
        }
      }
    }
    return null;
  }

  /// 当助手输出新版本 `<phase-draft>` 时，与触发本轮的冻结快照对账，保护并发手改不丢失。
  ///
  /// 优先使用由已消费持久化用户消息恢复的 [snapshotOverride]；仅在测试或未传入覆盖时回退内存 `pendingPolish`。
  /// 重新生成润色回复进入新兄弟分支时，调用方应传入实际回复所属的 [targetBranchIdOverride]，
  /// 通过 Copy-on-Write 仅写入新分支而不篡改原分支版本或手改稿。
  Future<void> reconcileIncomingDraft({
    required String conversationId,
    required WritingBlockPart incomingPart,
    FrozenWritingDraftSnapshot? snapshotOverride,
    String? targetBranchIdOverride,
    WritingBlockVersionSource source = WritingBlockVersionSource.polish,
  }) async {
    final pending = forConversation(conversationId).pendingPolish;
    final snapshot = snapshotOverride ?? pending?.snapshot;
    if (snapshot == null) return;
    final resolvedSource = snapshotOverride != null
        ? source
        : (pending?.source ?? source);
    final target = snapshot.target;
    if (target.conversationId != conversationId) {
      return;
    }
    if (incomingPart.draftId != target.draftId &&
        incomingPart.title.trim() != target.title.trim()) {
      return;
    }
    if (incomingPart.status != WritingBlockStatus.ready ||
        incomingPart.content.trim().isEmpty) {
      return;
    }
    final resolvedBranchId = targetBranchIdOverride ?? target.branchId;
    await flushPendingDrafts(conversationId: conversationId);
    final repo = await ref.read(writingBlockRepositoryProvider.future);
    await repo.recordAssistantRevision(
      conversationId: target.conversationId,
      branchId: resolvedBranchId,
      messageId: target.messageId,
      blockId: target.blockId,
      draftId: target.draftId,
      originalContent: snapshot.frozenContent,
      newContent: incomingPart.content,
      source: resolvedSource,
      frozenBaseContent: snapshot.frozenContent,
      parentVersionId: snapshot.baseVersionId,
    );
    final current = forConversation(conversationId);
    final pendingTarget = current.pendingPolish?.snapshot.target;
    if (pendingTarget != null &&
        (pendingTarget.branchId == target.branchId ||
            pendingTarget.branchId == resolvedBranchId) &&
        pendingTarget.messageId == target.messageId &&
        pendingTarget.blockId == target.blockId &&
        current.pendingPolish!.snapshot.contentDigest ==
            snapshot.contentDigest) {
      _update(conversationId, current.copyWith(clearPendingPolish: true));
    }
  }

  void _update(String conversationId, WritingBlockComposerState next) {
    state = {...state, conversationId: next};
  }
}
