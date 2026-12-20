import 'dart:convert';
import 'dart:io';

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

/// `video_read` 工具单行副标题（中文时间区间、帧率与读取内容，不暴露原始英文字段）。
String videoReadToolDetail(ToolCallRecord record) {
  final args = record.arguments;
  final start = (args['start_seconds'] as num?)?.toDouble();
  final end = (args['end_seconds'] as num?)?.toDouble();
  final rawModes = args['modalities'];
  final modes = rawModes is List
      ? rawModes.whereType<String>().toSet()
      : <String>{};
  final framesArg = args['frames'];
  final fps = framesArg is Map ? (framesArg['fps'] as num?)?.toDouble() : null;
  final parts = <String>[
    if (start != null && end != null)
      '${formatMediaDuration(start)}–${formatMediaDuration(end)}',
    if (fps != null && fps > 0)
      '${fps.toStringAsFixed(fps % 1 == 0 ? 0 : 1)} fps',
    if (modes.contains('frames') && modes.contains('audio'))
      '画面与音频'
    else if (modes.contains('frames'))
      '抽帧画面'
    else if (modes.contains('audio'))
      '音轨切片',
  ];
  return parts.isEmpty ? '读取视频片段' : parts.join(' · ');
}

/// `video_metadata` / `video_read` 折叠态右侧等宽摘要。
String? videoNativeToolRightSummary(ToolCallRecord record) {
  final raw = record.result;
  if (raw == null || raw.isEmpty) return null;
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) return null;
    if (record.toolName == 'video_metadata' &&
        decoded['type'] == 'video_metadata_result') {
      final dur = (decoded['duration_seconds'] as num?)?.toDouble();
      final w = (decoded['width'] as num?)?.toInt();
      final h = (decoded['height'] as num?)?.toInt();
      if (dur != null && dur > 0 && w != null && h != null) {
        return '${formatMediaDuration(dur)} · $w×$h';
      }
      if (dur != null && dur > 0) return formatMediaDuration(dur);
    }
    if (record.toolName == 'video_read' &&
        decoded['type'] == 'video_read_result') {
      final count = (decoded['frameCount'] as num?)?.toInt() ?? 0;
      final hasAudio = decoded['hasAudio'] == true;
      if (count > 0 && hasAudio) return '$count 帧 · 含音频';
      if (count > 0) return '$count 帧';
      if (hasAudio) return '音频切片';
    }
  } on FormatException {
    return null;
  }
  return null;
}

/// OpenAI Responses `video_metadata` / `video_read` 巧月结构化展开面板。
class ToolVideoReadPanel extends StatelessWidget {
  const ToolVideoReadPanel({
    super.key,
    required this.record,
    this.artifacts = const [],
    this.onOpenArtifact,
  });

  final ToolCallRecord record;
  final List<Attachment> artifacts;
  final ValueChanged<Attachment>? onOpenArtifact;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final isMeta = record.toolName == 'video_metadata';
    final failed = record.status == ToolCallStatus.failed;
    Map<String, dynamic>? decoded;
    final raw = record.result;
    if (raw != null && raw.trim().startsWith('{')) {
      try {
        final parsed = jsonDecode(raw);
        if (parsed is Map<String, dynamic>) decoded = parsed;
      } on FormatException {
        decoded = null;
      }
    }

    final title = (decoded?['name'] as String?)?.trim().isNotEmpty == true
        ? (decoded!['name'] as String).trim()
        : (isMeta ? '视频元数据' : videoReadToolDetail(record));
    final pillLabel = failed
        ? '读取失败'
        : isMeta
        ? '视频信息'
        : '视频采样';
    final pillTone = failed ? QiaoyuePillTone.warning : QiaoyuePillTone.ready;

    final imageArtifacts = [
      for (final att in artifacts)
        if (att.isImage) att,
    ];
    final audioArtifact = artifacts.where((att) => att.isAudio).firstOrNull;

    final infoLines = <String>[];
    if (failed) {
      infoLines.add(
        (raw != null && raw.trim().isNotEmpty) ? raw.trim() : '未能读取该视频片段',
      );
    } else if (isMeta && decoded?['type'] == 'video_metadata_result') {
      final dur = (decoded!['duration_seconds'] as num?)?.toDouble();
      final w = (decoded['width'] as num?)?.toInt();
      final h = (decoded['height'] as num?)?.toInt();
      final fps = (decoded['source_fps'] as num?)?.toDouble();
      final hasAudio = decoded['has_audio'] == true;
      infoLines.add(
        [
          if (dur != null && dur > 0) '时长 ${formatMediaDuration(dur)}',
          if (w != null && h != null && w > 0 && h > 0) '分辨率 $w×$h',
          if (fps != null && fps > 0)
            '${fps.toStringAsFixed(fps % 1 == 0 ? 0 : 1)} fps',
          hasAudio ? '含音轨' : '无音轨',
        ].join(' · '),
      );
    } else if (!isMeta && decoded?['type'] == 'video_read_result') {
      final start = (decoded!['start_seconds'] as num?)?.toDouble();
      final end = (decoded['end_seconds'] as num?)?.toDouble();
      final count = (decoded['frameCount'] as num?)?.toInt() ?? 0;
      final hasAudio = decoded['hasAudio'] == true;
      infoLines.add(
        [
          if (start != null && end != null)
            '区间 ${formatMediaDuration(start)}–${formatMediaDuration(end)}',
          if (count > 0) '已抽取 $count 帧画面',
          if (hasAudio) '含 24 kHz 音频',
        ].join(' · '),
      );
    } else {
      infoLines.add(isMeta ? '正在探测本地视频信息…' : videoReadToolDetail(record));
    }

    return Container(
      key: ValueKey('tool-video-read-${record.id}'),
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
                  isMeta ? QiaoyueIcons.fileVideo : QiaoyueIcons.preview,
                  size: 15,
                  color: qy.ink2,
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    title,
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
                QiaoyueStatusPill(label: pillLabel, tone: pillTone),
              ],
            ),
          ),
          const QiaoyueDashedDivider(),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  infoLines.join('\n'),
                  key: ValueKey('tool-result-${record.id}'),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: QiaoyueTypography.mono(
                    fontSize: 11.5,
                    height: 17,
                    color: failed ? qy.err : qy.ink2,
                  ),
                ),
                if (!failed && imageArtifacts.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  SizedBox(
                    height: 64,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: imageArtifacts.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 6),
                      itemBuilder: (context, index) {
                        final att = imageArtifacts[index];
                        final file = File(att.localPath);
                        final thumb = ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: Container(
                            width: 64,
                            height: 64,
                            color: qy.code,
                            child: file.existsSync()
                                ? Image.file(
                                    file,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, _, _) => Center(
                                      child: QiaoyueIcon(
                                        QiaoyueIcons.fileImage,
                                        size: 18,
                                        color: qy.ink3,
                                      ),
                                    ),
                                  )
                                : Center(
                                    child: QiaoyueIcon(
                                      QiaoyueIcons.fileImage,
                                      size: 18,
                                      color: qy.ink3,
                                    ),
                                  ),
                          ),
                        );
                        if (onOpenArtifact == null) return thumb;
                        return InkWell(
                          onTap: () => onOpenArtifact!(att),
                          borderRadius: BorderRadius.circular(6),
                          child: thumb,
                        );
                      },
                    ),
                  ),
                ],
                if (!failed && audioArtifact != null) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      QiaoyueIcon(
                        QiaoyueIcons.fileAudio,
                        size: 14,
                        color: qy.ink2,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '已附带音轨切片（${formatMediaBytes(audioArtifact.size)}）',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: QiaoyueTypography.mono(
                            fontSize: 11.5,
                            height: 17,
                            color: qy.ink2,
                          ),
                        ),
                      ),
                      if (onOpenArtifact != null)
                        SizedBox(
                          width: 36,
                          height: 36,
                          child: IconButton(
                            tooltip: '打开音频',
                            padding: EdgeInsets.zero,
                            onPressed: () => onOpenArtifact!(audioArtifact),
                            icon: QiaoyueIcon(
                              QiaoyueIcons.externalOpen,
                              size: 15,
                              color: qy.ink2,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
