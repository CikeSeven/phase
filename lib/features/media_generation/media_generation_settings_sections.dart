import 'package:flutter/material.dart';

import '../../core/theme/app_spacing.dart';
import '../../core/widgets/app_dropdown.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/image_generation.dart';
import '../../data/models/video_generation.dart';

/// 图像生成默认画幅、分辨率档位、画质与格式设置区块。
class MediaImageDefaultsSection extends StatelessWidget {
  const MediaImageDefaultsSection({
    super.key,
    required this.protocol,
    required this.enabled,
    required this.aspectRatio,
    required this.size,
    required this.quality,
    required this.format,
    required this.onAspectRatioChanged,
    required this.onSizeChanged,
    required this.onQualityChanged,
    required this.onFormatChanged,
  });

  final ImageGenerationProtocol protocol;
  final bool enabled;
  final String aspectRatio;
  final String size;
  final String quality;
  final String format;
  final ValueChanged<String> onAspectRatioChanged;
  final ValueChanged<String> onSizeChanged;
  final ValueChanged<String> onQualityChanged;
  final ValueChanged<String> onFormatChanged;

  @override
  Widget build(BuildContext context) {
    final supportsTierSize = protocol.usesTierSize;
    final sizeOptions = supportsTierSize
        ? const {'': '跟随模型默认', '1K': '1K', '2K': '2K', '4K': '4K'}
        : const {
            '': '跟随模型默认',
            '1024x1024': '1024×1024',
            '1536x1024': '1536×1024',
            '1024x1536': '1024×1536',
          };
    final effectiveSizeValue = sizeOptions.containsKey(size) ? size : '';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: AppSpacing.s,
      children: [
        const QiaoyueFieldLabel('默认画幅与画质（模型未指定时生效）'),
        Row(
          children: [
            Expanded(
              child: AppDropdown<String>(
                label: '默认比例',
                value: aspectRatio,
                options: const {
                  '': '默认比例',
                  '1:1': '1:1',
                  '16:9': '16:9',
                  '9:16': '9:16',
                  '4:3': '4:3',
                  '3:4': '3:4',
                  '3:2': '3:2',
                  '2:3': '2:3',
                  '21:9': '21:9',
                },
                onChanged: enabled ? onAspectRatioChanged : null,
              ),
            ),
            const SizedBox(width: AppSpacing.s),
            Expanded(
              child: AppDropdown<String>(
                label: '默认规格',
                value: effectiveSizeValue,
                options: sizeOptions,
                onChanged: enabled ? onSizeChanged : null,
              ),
            ),
          ],
        ),
        if (protocol.supportsQuality || protocol.supportsOutputFormat)
          Row(
            children: [
              if (protocol.supportsQuality)
                Expanded(
                  child: AppDropdown<String>(
                    label: '默认画质',
                    value: quality,
                    options: const {
                      '': '默认画质',
                      'low': '快速',
                      'medium': '标准',
                      'high': '高画质',
                    },
                    onChanged: enabled ? onQualityChanged : null,
                  ),
                ),
              if (protocol.supportsQuality && protocol.supportsOutputFormat)
                const SizedBox(width: AppSpacing.s),
              if (protocol.supportsOutputFormat)
                Expanded(
                  child: AppDropdown<String>(
                    label: '默认格式',
                    value: format,
                    options: const {
                      '': '默认格式',
                      'png': 'PNG',
                      'jpeg': 'JPEG',
                      'webp': 'WebP',
                    },
                    onChanged: enabled ? onFormatChanged : null,
                  ),
                ),
            ],
          ),
      ],
    );
  }
}

/// 视频模型已启用预设参数标签展示区块。
class MediaVideoPresetSection extends StatelessWidget {
  const MediaVideoPresetSection({
    super.key,
    required this.selected,
    required this.protocol,
  });

  final VideoCatalogModel selected;
  final VideoGenerationProtocol protocol;

  @override
  Widget build(BuildContext context) {
    final fields = selected.preset ?? protocol.parameters;
    if (fields.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const QiaoyueFieldLabel('已启用参数字段'),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final key in fields.keys)
              QiaoyueStatusPill(label: key, tone: QiaoyuePillTone.neutral),
          ],
        ),
      ],
    );
  }
}
