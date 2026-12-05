import 'package:flutter/material.dart';

import '../../../data/models/message_part.dart';

/// 巧月连续活动组：将同轮思考与工具调用直接串联在同一条垂直丝线上，
/// 不再套外层底色盒子，相邻收起行保持 0 间距。
class ActivityCardGroup extends StatelessWidget {
  const ActivityCardGroup({
    required this.reasoningParts,
    required this.toolCallCount,
    required this.children,
    this.activeReasoningPart,
    this.fallbackThinkingDurationMs,
    super.key,
  });

  final List<ReasoningPart> reasoningParts;
  final ReasoningPart? activeReasoningPart;
  final int? fallbackThinkingDurationMs;
  final int toolCallCount;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Column(
      key: const ValueKey('activity-details'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }
}
