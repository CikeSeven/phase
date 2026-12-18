import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/generation_speed.dart';
import '../../data/repositories/provider_profile_repository.dart';
import 'model_selection.dart';

/// 输入栏生成速度芯片点按后弹出的巧月详情面板。
///
/// 输入：当前 [snapshot] 与打开完整用量明细底板的可选回调 [onOpenDetails]。
/// 输出：展示当前/上次速度、统计口径、首字延迟（TTFT）、解码或整请求耗时、输出量及多步运行加权平均。
class GenerationSpeedDetailsContent extends ConsumerWidget {
  const GenerationSpeedDetailsContent({
    required this.snapshot,
    this.onOpenDetails,
    super.key,
  });

  final GenerationSpeedSnapshot snapshot;
  final Future<void> Function(Map<String, String> presetMap)? onOpenDetails;

  String _basisLabel() {
    if (snapshot.isStreaming) {
      return snapshot.tokenSource == OutputTokenSource.reported
          ? '实时用量（服务端）'
          : '实时估算（本地分词）';
    }
    final source = snapshot.tokenSource == OutputTokenSource.reported
        ? '服务端用量'
        : '本地估算';
    final basis = snapshot.durationBasis == GenerationDurationBasis.decode
        ? '纯解码'
        : '整请求';
    return '$source · $basis';
  }

  String _outputLabel() {
    final reasoning = snapshot.reasoningTokens;
    if (reasoning != null && reasoning > 0) {
      return '${snapshot.outputTokens} token（含思考 $reasoning）';
    }
    return '${snapshot.outputTokens} token';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final qy = context.qy;
    final selection = ref.watch(modelSelectionProvider).value;
    final loadedProfiles =
        ref.watch(providerProfilesProvider).value ?? const [];
    final presetMap = <String, String>{
      for (final profile in loadedProfiles) profile.id: profile.presetId,
      if (selection != null) selection.profile.id: selection.profile.presetId,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '生成速度',
                style: QiaoyueTypography.serif(
                  fontSize: 15,
                  height: 22,
                  fontWeight: FontWeight.w600,
                  color: qy.ink,
                ),
              ),
            ),
            if (onOpenDetails != null)
              InkWell(
                key: const ValueKey('open-speed-usage-details'),
                borderRadius: AppRadius.tagAll,
                onTap: () => onOpenDetails!(presetMap),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 2,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '明细',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: qy.accent,
                        ),
                      ),
                      const SizedBox(width: 2),
                      QiaoyueIcon(
                        QiaoyueIcons.chevronRight,
                        size: 13,
                        color: qy.accent,
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 10),
        _SpeedMetricRow(
          label: snapshot.isStreaming ? '当前速度' : '本次速度',
          value: formatTokensPerSecond(snapshot.tokensPerSecond),
        ),
        _SpeedMetricRow(label: '统计口径', value: _basisLabel()),
        if (snapshot.firstTokenLatencyMs case final ttft?)
          _SpeedMetricRow(label: '首字延迟', value: formatSpeedDuration(ttft)),
        if (snapshot.effectiveDurationMs case final duration?)
          _SpeedMetricRow(
            label: snapshot.durationBasis == GenerationDurationBasis.decode
                ? '解码耗时'
                : '请求耗时',
            value: formatSpeedDuration(duration),
          ),
        _SpeedMetricRow(label: '输出量', value: _outputLabel()),
        if (snapshot.runRequestCount > 1 &&
            snapshot.runAverageTokensPerSecond != null) ...[
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 6),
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
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: SizedBox(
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
      ),
    );
  }
}
