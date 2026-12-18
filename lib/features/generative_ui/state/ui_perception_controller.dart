import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../engine/ui_state_perception.dart';
import '../models/ui_state_record.dart';

part 'ui_perception_controller.g.dart';

/// 单次草稿组合期间的界面状态感知手动覆盖态（发送后自动清零）。
class UiPerceptionDraftState {
  const UiPerceptionDraftState({
    this.draftText = '',
    this.manualOverrides = const {},
    this.excludedFieldKeys = const {},
    this.droppedAll = false,
    this.previousOverridesBeforeDropAll = const {},
    this.previousExcludedBeforeDropAll = const {},
  });

  final String draftText;

  /// `uiId -> true`（手动附上）或 `false`（手动移出）。
  final Map<String, bool> manualOverrides;

  /// `"$uiId.$fieldName"`，手动移除的单个字段。
  final Set<String> excludedFieldKeys;

  /// 用户点按输入栏芯片 `×` 或「全部不带」进入一次性的全不带状态。
  final bool droppedAll;

  final Map<String, bool> previousOverridesBeforeDropAll;
  final Set<String> previousExcludedBeforeDropAll;

  UiPerceptionDraftState copyWith({
    String? draftText,
    Map<String, bool>? manualOverrides,
    Set<String>? excludedFieldKeys,
    bool? droppedAll,
    Map<String, bool>? previousOverridesBeforeDropAll,
    Set<String>? previousExcludedBeforeDropAll,
  }) => UiPerceptionDraftState(
    draftText: draftText ?? this.draftText,
    manualOverrides: manualOverrides ?? this.manualOverrides,
    excludedFieldKeys: excludedFieldKeys ?? this.excludedFieldKeys,
    droppedAll: droppedAll ?? this.droppedAll,
    previousOverridesBeforeDropAll:
        previousOverridesBeforeDropAll ?? this.previousOverridesBeforeDropAll,
    previousExcludedBeforeDropAll:
        previousExcludedBeforeDropAll ?? this.previousExcludedBeforeDropAll,
  );
}

/// 会话级输入栏界面状态感知控制器（Riverpod 3 Notifier）。
///
/// 职责边界：
/// - 输入：输入框草稿文本、用户点按「引用此界面」/ 浮层勾选 / 删字段 / 全部不带 / 撤销
/// - 输出：[UiPerceptionDraftState]，配合 [UiStatePerceptionEngine] 实时计算芯片与浮层数据
/// - 副作用：无持久化副作用；仅在内存维持本次待发送草稿的手动覆盖，发送后重置
@Riverpod(keepAlive: true)
class UiPerceptionController extends _$UiPerceptionController {
  @override
  UiPerceptionDraftState build(String conversationId) =>
      const UiPerceptionDraftState();

  void setDraftText(String text) {
    if (state.draftText == text) return;
    state = state.copyWith(draftText: text);
  }

  /// 卡片更多菜单「引用此界面」或浮层中主动勾选。
  void setUiIncluded(String uiId, bool included) {
    final next = Map<String, bool>.of(state.manualOverrides);
    next[uiId] = included;
    state = state.copyWith(
      manualOverrides: next,
      droppedAll: included ? false : state.droppedAll,
    );
  }

  /// 浮层中逐项移除或恢复某个字段。
  void toggleFieldExcluded(String uiId, String fieldName) {
    final key = '$uiId.$fieldName';
    final next = Set<String>.of(state.excludedFieldKeys);
    if (!next.remove(key)) {
      next.add(key);
    }
    state = state.copyWith(excludedFieldKeys: next);
  }

  /// 点按芯片 `×` 或浮层「全部不带」；保留撤销前状态供 SnackBar「撤销」恢复。
  void dropAll() {
    state = state.copyWith(
      droppedAll: true,
      previousOverridesBeforeDropAll: Map<String, bool>.of(
        state.manualOverrides,
      ),
      previousExcludedBeforeDropAll: Set<String>.of(state.excludedFieldKeys),
    );
  }

  /// 点按 SnackBar「撤销」，恢复本次丢弃前的全部状态。
  void undoDropAll() {
    if (!state.droppedAll) return;
    state = state.copyWith(
      droppedAll: false,
      manualOverrides: Map<String, bool>.of(
        state.previousOverridesBeforeDropAll,
      ),
      excludedFieldKeys: Set<String>.of(state.previousExcludedBeforeDropAll),
    );
  }

  /// 用户点击发送并冻结快照后清空本次手动覆盖（保留默认感知能力给下一轮）。
  void resetAfterSend() {
    state = const UiPerceptionDraftState();
  }

  /// 基于当前候选集评估全部界面状态列表。
  List<UiPerceivedBlock> evaluate(
    List<UiPerceptionCandidate> candidates, {
    DateTime? now,
  }) {
    return UiStatePerceptionEngine().evaluate(
      candidates: candidates,
      draftText: state.draftText,
      manualOverrides: state.manualOverrides,
      excludedFieldKeys: state.excludedFieldKeys,
      droppedAll: state.droppedAll,
      now: now,
    );
  }

  /// 在发送瞬间冻结「自上次发送后有新更新」或「手动引用」的界面状态，并重置本次手动覆盖。
  UiFrozenSnapshot freezeUpdatesAndReset(
    List<UiPerceptionCandidate> candidates, {
    DateTime? updatedAfter,
    DateTime? now,
  }) {
    final engine = UiStatePerceptionEngine();
    final evaluated = engine.evaluateUpdatesForSend(
      candidates: candidates,
      updatedAfter: updatedAfter,
      manualOverrides: state.manualOverrides,
      excludedFieldKeys: state.excludedFieldKeys,
      now: now,
    );
    final frozen = engine.freeze(evaluated, now: now);
    resetAfterSend();
    return frozen;
  }

  /// 在发送瞬间冻结当前选中的界面状态，并重置草稿覆盖态。
  UiFrozenSnapshot freezeAndReset(
    List<UiPerceptionCandidate> candidates, {
    DateTime? now,
  }) {
    final engine = UiStatePerceptionEngine();
    final evaluated = engine.evaluate(
      candidates: candidates,
      draftText: state.draftText,
      manualOverrides: state.manualOverrides,
      excludedFieldKeys: state.excludedFieldKeys,
      droppedAll: state.droppedAll,
      now: now,
    );
    final frozen = engine.freeze(evaluated, now: now);
    resetAfterSend();
    return frozen;
  }
}
