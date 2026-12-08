/// 聊天阅读区与各助手回合之间的滚动窗口编排协调作用域。
///
/// 输入：阅读区共享的飞行珠子控制器 [beadController]、解除钉住版本号 [releasePinsEpoch]、
/// 过程区高度锚点追踪器 [processAnchorTracker]、钉住锚点更新/清空回调与贴底跟随请求回调。
/// 输出：通过 [InheritedWidget] 向各助手回合下发协调接口，不参与滚动绘制或吸顶偏移。
/// 副作用：无。
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'turn_bead_flight.dart';

/// 零重建追踪最新助手回合在最终回答上方「过程区」的实时布局高度变化。
///
/// 供 [ChatTranscript] 在非贴底阅读最终回答期间，于同一 layout pass 内把过程区自动折叠、
/// 针脚展开摘要或换行引起的高度差反向补偿给滚动偏移，使屏幕内正在阅读的正文保持 0dp 零跳动。
class TurnProcessAnchorTracker {
  String? _turnId;
  double? _committedProcessHeight;
  double _pendingDelta = 0.0;
  double _belowProcessHeight = 0.0;
  bool _hasFinalAnswer = false;
  bool _suppressAutoAnchor = false;
  bool _attached = false;

  /// 当前正在追踪的回合 ID。
  String? get turnId => _turnId;

  /// 最终回答及结尾区域在气泡底部之上的总高度，用于判断最终回答是否处于视口可视区。
  double get belowProcessHeight => _belowProcessHeight;

  /// 是否存在尚未消费的自动过程区高度差。
  bool get hasPendingDelta =>
      _attached && _hasFinalAnswer && _pendingDelta.abs() > 0.01;

  /// 由助手气泡在 `performLayout` 阶段同步上报当前过程区高度与整条气泡高度。
  void reportLayout({
    required String turnId,
    required double processHeight,
    required double totalBubbleHeight,
    required bool hasFinalAnswer,
    required bool suppressAutoAnchor,
  }) {
    if (!processHeight.isFinite || !totalBubbleHeight.isFinite) return;
    final below = math.max(0.0, totalBubbleHeight - processHeight);
    final isNewTurn = _turnId != turnId;
    final wasHavingFinalAnswer = !isNewTurn && _hasFinalAnswer;
    final suppressChanged =
        !isNewTurn && _suppressAutoAnchor != suppressAutoAnchor;

    _turnId = turnId;
    _belowProcessHeight = below;
    _hasFinalAnswer = hasFinalAnswer;
    _suppressAutoAnchor = suppressAutoAnchor;
    _attached = true;

    if (isNewTurn ||
        suppressChanged ||
        suppressAutoAnchor ||
        _committedProcessHeight == null) {
      _committedProcessHeight = processHeight;
      _pendingDelta = 0.0;
      return;
    }

    final delta = processHeight - _committedProcessHeight!;
    _committedProcessHeight = processHeight;
    // 仅当上一帧与本帧均已展示最终回答且非手动展开/收起过程时累计自动补偿差值。
    if (wasHavingFinalAnswer && hasFinalAnswer && delta.abs() > 0.01) {
      _pendingDelta += delta;
    }
  }

  /// 回合渲染对象卸载或移出缓存时重置基线，避免重新挂载时产生虚假跳变补偿。
  void detachTurn(String turnId) {
    if (_turnId != turnId) return;
    _committedProcessHeight = null;
    _pendingDelta = 0.0;
    _attached = false;
  }

  /// 切换会话或开始新轮次时彻底清空追踪状态。
  void clear() {
    _turnId = null;
    _committedProcessHeight = null;
    _pendingDelta = 0.0;
    _belowProcessHeight = 0.0;
    _hasFinalAnswer = false;
    _suppressAutoAnchor = false;
    _attached = false;
  }

  /// 消费并返回本帧累计的过程区高度变化量（正数表示增高，负数表示收起收缩）。
  double consumePendingDelta() {
    final delta = _pendingDelta;
    _pendingDelta = 0.0;
    return delta;
  }

  /// 丢弃本帧未消费的差值（如用户正在手势拖动或处于贴底锁定态），防止跨帧积压。
  void discardPendingDelta() {
    _pendingDelta = 0.0;
  }
}

/// 聊天阅读区向各助手回合提供的滚动窗口编排协调接口。
class ChatTranscriptChoreographyScope extends InheritedWidget {
  const ChatTranscriptChoreographyScope({
    required this.beadController,
    required this.releasePinsEpoch,
    required this.processAnchorTracker,
    required this.onPinUpdated,
    required this.onPinCleared,
    required this.onRequestFollow,
    required super.child,
    super.key,
  });

  /// 阅读区共享的飞行珠子叠加层控制器。
  final TurnBeadFlightController beadController;

  /// 用户滑回底部（≤ 6dp）或点按「回到底部」时递增，通知活跃回合解除全部钉住并恢复跟随。
  final ValueListenable<int> releasePinsEpoch;

  /// 最新回合过程区高度变化追踪器（纯 layout 期读写，不触发 widget 重建）。
  final TurnProcessAnchorTracker processAnchorTracker;

  /// 通知阅读区当前活跃回合的钉住锚点与可选的 900ms 滚入可视区目标。
  final void Function({
    required String turnId,
    required int earliestPinIndex,
    required GlobalKey anchorRowKey,
    GlobalKey? revealRowKey,
  })
  onPinUpdated;

  /// 通知阅读区当前活跃回合已清空全部钉住行。
  final void Function(String turnId, {required bool resumeFollow}) onPinCleared;

  /// 窗口内容状态变更或折展期间请求阅读区保持贴底对齐。
  final VoidCallback onRequestFollow;

  static ChatTranscriptChoreographyScope? maybeOf(
    BuildContext context,
  ) => context
      .dependOnInheritedWidgetOfExactType<ChatTranscriptChoreographyScope>();

  @override
  bool updateShouldNotify(
    covariant ChatTranscriptChoreographyScope oldWidget,
  ) =>
      !identical(oldWidget.beadController, beadController) ||
      !identical(oldWidget.releasePinsEpoch, releasePinsEpoch) ||
      !identical(oldWidget.processAnchorTracker, processAnchorTracker);
}
