import 'package:flutter/material.dart';

import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/generation_speed.dart';

/// 输入栏生成速度芯片点按后弹出的巧月详情面板。
///
/// 输入：当前 [snapshot]。
/// 输出：展示当前/上次速度、首字延迟（TTFT）及多步运行加权平均。
class GenerationSpeedDetailsContent extends StatelessWidget {
  const GenerationSpeedDetailsContent({required this.snapshot, super.key});

  final GenerationSpeedSnapshot snapshot;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _SpeedMetricRow(
          label: snapshot.isStreaming ? '当前速度' : '本次速度',
          value: formatTokensPerSecond(snapshot.tokensPerSecond),
        ),
        if (snapshot.firstTokenLatencyMs case final ttft?) ...[
          const SizedBox(height: 6),
          _SpeedMetricRow(label: '首字延迟', value: formatSpeedDuration(ttft)),
        ],
        if (snapshot.runRequestCount > 1 &&
            snapshot.runAverageTokensPerSecond != null) ...[
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: QiaoyueDashedDivider(),
          ),
          _SpeedMetricRow(
            label: '本轮平均（${snapshot.runRequestCount} 步）',
            value: formatTokensPerSecond(snapshot.runAverageTokensPerSecond!),
          ),
        ],
      ],
    );
  }
}

class _SpeedMetricRow extends StatelessWidget {
  const _SpeedMetricRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return SizedBox(
      width: double.infinity,
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 2,
        children: [
          Text(label, style: TextStyle(fontSize: 12.5, color: qy.ink2)),
          Text(
            value,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: qy.ink,
              fontFeatures: QiaoyueTypography.tabularFeatures,
            ),
          ),
        ],
      ),
    );
  }
}
