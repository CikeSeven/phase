/// 巧月分段编排的局部状态、退场快照模型与分段正文行组件。
///
/// 输入：编译自 [compileTurnChoreography] 的 [TurnStage] 与大轮合拢前的阶段快照。
/// 输出：非首段独立的针脚行动画状态 [TurnStageLocalState]、大轮完全结束时的平滑退场描述
/// [TurnEvictingItem]，以及外露阶段正文行 [TurnStageTextRow]。
/// 副作用：[TurnStageLocalState] 持有用于指示针脚挤压的 [ValueNotifier]，卸载或清理时须调用 [dispose]。
library;

import 'package:flutter/material.dart';

import '../../core/theme/qiaoyue_colors.dart';
import 'chat_markdown.dart';
import 'chat_selection_area.dart';
import 'qiaoyue_thread_rail.dart';
import 'turn_choreography.dart';

/// 单个非首段（`stageIndex > 0`）在活跃多段模式下的独立针脚行状态。
class TurnStageLocalState {
  TurnStageLocalState(this.stageId);

  final String stageId;
  final GlobalKey stitchRowKey = GlobalKey(debugLabel: 'stage-stitch-row');
  final GlobalKey stripKey = GlobalKey(debugLabel: 'stage-stitch-strip');
  final GlobalKey cursorKey = GlobalKey(debugLabel: 'stage-stitch-cursor');
  final ValueNotifier<int> cursorNudge = ValueNotifier<int>(0);
  final Map<String, int> stitchLandDelaysMs = <String, int>{};
  final Map<String, GlobalKey> stitchKeys = <String, GlobalKey>{};
  final Set<String> landedStitchIds = <String>{};

  int prevFoldCount = 0;
  bool cursorFadingOut = false;
  int cursorFadeDelayMs = 0;
  int lastBatchMaxLandMs = 0;
  List<TurnStitch> lastFoldedStitches = const [];

  GlobalKey keyForStitch(String stitchId) => stitchKeys.putIfAbsent(
    stitchId,
    () => GlobalKey(debugLabel: '$stageId-$stitchId'),
  );

  void dispose() {
    cursorNudge.dispose();
  }
}

/// 大轮完全结束触发终局合拢时，留在 `processSection` 中播完 440ms 收起动画的退场项。
///
/// 通过复用活跃多段期的稳定 [QiaoyueCollapsible.rollingRow] Key，
/// 在切换为终态的同一帧让 `expanded` 由 `true` 变为 `false`，实现起手即动无缝收起。
sealed class TurnEvictingItem {
  const TurnEvictingItem({required this.evictKey, required this.collapseDelay});

  /// 与活跃态对应的 [QiaoyueCollapsible.rollingRow] 稳定标识，用于完成回调清理。
  final String evictKey;
  final Duration collapseDelay;
}

/// 退场中的历史分段正文块（保持 Markdown 渲染直到 440ms 收起淡出落地）。
class EvictingStageTextItem extends TurnEvictingItem {
  const EvictingStageTextItem({
    required super.evictKey,
    required this.stageId,
    required this.text,
    required this.topLine,
    required this.bottomLine,
  }) : super(collapseDelay: Duration.zero);

  final String stageId;
  final String text;
  final QiaoyueLineTone topLine;
  final QiaoyueLineTone bottomLine;
}

/// 退场中的下方分段独立针脚汇总行（针脚已交棒给飞行珠子，透明占位收起无残影）。
class EvictingStageStitchItem extends TurnEvictingItem {
  const EvictingStageStitchItem({required super.evictKey, required this.stage})
    : super(collapseDelay: Duration.zero);

  final TurnStage stage;
}

/// 退场中的窗口步骤（思考、查阅或工具卡片，支持标准两拍收起）。
class EvictingStepItem extends TurnEvictingItem {
  const EvictingStepItem({
    required super.evictKey,
    required this.step,
    required super.collapseDelay,
  });

  final ChoreographyRow step;
}

/// 活跃多段模式下挂载在左侧丝线轨道上的阶段正文行（完整 Markdown 渲染，不提前折起）。
class TurnStageTextRow extends StatelessWidget {
  const TurnStageTextRow({
    required this.stageId,
    required this.text,
    required this.topLine,
    required this.bottomLine,
    this.streaming = false,
    this.animateEntrance = false,
    super.key,
  });

  final String stageId;
  final String text;
  final QiaoyueLineTone topLine;
  final QiaoyueLineTone bottomLine;
  final bool streaming;
  final bool animateEntrance;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final body = ChatMarkdown(
      key: ValueKey('stage-markdown-$stageId'),
      text: text,
      textColor: qy.ink,
      streaming: streaming,
    );
    final hasSelectionAncestor = SelectionContainer.maybeOf(context) != null;
    final selectable = hasSelectionAncestor
        ? body
        : ChatSelectionArea(child: body);

    return QiaoyueThreadRow(
      key: ValueKey('stage-text-row-$stageId'),
      topLine: topLine,
      bottomLine: bottomLine,
      knot: QiaoyueKnotKind.none,
      animateEntrance: animateEntrance,
      growHeightOnEntrance: false,
      slideContentOnEntrance: false,
      child: Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 4),
        child: selectable,
      ),
    );
  }
}
