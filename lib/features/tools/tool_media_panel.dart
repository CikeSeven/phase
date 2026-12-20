import 'dart:convert';

import 'package:flutter/material.dart';

import '../../../core/media/media_input_spec.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/icons/icons.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/attachment.dart';
import '../../../data/models/tool_call_record.dart';

/// `read_file` 读取音频或视频成功后的结构化展示数据。
class ReadFileMediaSummary {
  const ReadFileMediaSummary({
    required this.isAudio,
    required this.name,
    required this.mimeType,
    this.size,
    this.durationSeconds,
  });

  final bool isAudio;
  final String name;
  final String mimeType;
  final int? size;
  final double? durationSeconds;

  String get kindLabel => isAudio ? '音频' : '视频';

  String get compactRightSummary {
    if (durationSeconds != null && durationSeconds! > 0) {
      return '$kindLabel · ${formatMediaDuration(durationSeconds!)}';
    }
    if (size != null && size! > 0) {
      return '$kindLabel · ${formatMediaBytes(size!)}';
    }
    return kindLabel;
  }
}

/// 从 `read_file` 工具回执解析音频/视频结构化元数据；非音视频返回 null。
ReadFileMediaSummary? parseReadFileMediaResult(ToolCallRecord record) {
  if (record.toolName != 'read_file') return null;
  final raw = record.result;
  if (raw == null || raw.isEmpty) return null;
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) return null;
    final type = decoded['type'];
    if (type != 'audio' && type != 'video') return null;
    final name = (decoded['name'] as String?)?.trim().isNotEmpty == true
        ? (decoded['name'] as String).trim()
        : (record.arguments['path'] as String? ?? '');
    final mimeType = (decoded['mimeType'] as String?) ?? '';
    final size = (decoded['size'] as num?)?.toInt();
    final duration = (decoded['durationSeconds'] as num?)?.toDouble();
    return ReadFileMediaSummary(
      isAudio: type == 'audio',
      name: name.isEmpty ? (type == 'audio' ? '音频文件' : '视频文件') : name,
      mimeType: mimeType,
      size: size,
      durationSeconds: duration,
    );
  } on FormatException {
    return null;
  }
}

/// `ToolCard` 折叠态右侧摘要：音频 / 视频读取展示简洁等宽指标。
String? readFileMediaRightSummary(ToolCallRecord record) {
  final summary = parseReadFileMediaResult(record);
  return summary?.compactRightSummary;
}

/// `read_file` 音频 / 视频读取结果的巧月结构化展开面板（遵循 DESIGN.md §5 与 tool_cards.md）。
class ToolReadMediaPanel extends StatelessWidget {
  const ToolReadMediaPanel({
    super.key,
    required this.record,
    required this.summary,
    this.artifact,
    this.onOpenArtifact,
  });

  final ToolCallRecord record;
  final ReadFileMediaSummary summary;
  final Attachment? artifact;
  final ValueChanged<Attachment>? onOpenArtifact;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final canOpen = artifact != null && onOpenArtifact != null;
    final metaParts = <String>[
      if (summary.mimeType.isNotEmpty) summary.mimeType,
      if (summary.size != null && summary.size! > 0)
        formatMediaBytes(summary.size!),
      if (summary.durationSeconds != null && summary.durationSeconds! > 0)
        formatMediaDuration(summary.durationSeconds!),
    ];
    final body = Container(
      key: ValueKey('tool-read-media-${record.id}'),
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            color: qy.code,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            child: Row(
              children: [
                QiaoyueIcon(
                  summary.isAudio
                      ? QiaoyueIcons.fileAudio
                      : QiaoyueIcons.fileVideo,
                  size: 15,
                  color: qy.ink2,
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    summary.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: QiaoyueTypography.mono(
                      fontSize: 12,
                      height: 18,
                      fontWeight: FontWeight.w600,
                      color: qy.ink,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                QiaoyueStatusPill(
                  label: summary.kindLabel,
                  tone: QiaoyuePillTone.ready,
                ),
              ],
            ),
          ),
          const QiaoyueDashedDivider(),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    metaParts.isEmpty
                        ? '已作为原生${summary.kindLabel}载入上下文'
                        : metaParts.join(' · '),
                    key: ValueKey('tool-result-${record.id}'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: QiaoyueTypography.mono(
                      fontSize: 11.5,
                      height: 17,
                      color: qy.ink2,
                    ),
                  ),
                ),
                if (canOpen) ...[
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 36,
                    height: 36,
                    child: IconButton(
                      key: ValueKey('tool-artifact-${artifact!.id}'),
                      tooltip: summary.isAudio ? '打开音频' : '预览视频',
                      padding: EdgeInsets.zero,
                      onPressed: () => onOpenArtifact!(artifact!),
                      icon: QiaoyueIcon(
                        QiaoyueIcons.externalOpen,
                        size: 15,
                        color: qy.ink2,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
    if (!canOpen) return body;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: AppRadius.innerAll,
        onTap: () => onOpenArtifact!(artifact!),
        child: body,
      ),
    );
  }
}
