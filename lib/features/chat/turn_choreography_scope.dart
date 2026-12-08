/// 聊天阅读区与各助手回合之间的滚动窗口编排协调作用域。
///
/// 输入：阅读区共享的飞行珠子控制器 [beadController]、解除钉住版本号 [releasePinsEpoch]、
/// 钉住锚点更新/清空回调与贴底跟随请求回调。
/// 输出：通过 [InheritedWidget] 向各助手回合下发协调接口，不参与滚动绘制或吸顶偏移。
/// 副作用：无。
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'turn_bead_flight.dart';

/// 聊天阅读区向各助手回合提供的滚动窗口编排协调接口。
class ChatTranscriptChoreographyScope extends InheritedWidget {
  const ChatTranscriptChoreographyScope({
    required this.beadController,
    required this.releasePinsEpoch,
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
      !identical(oldWidget.releasePinsEpoch, releasePinsEpoch);
}
