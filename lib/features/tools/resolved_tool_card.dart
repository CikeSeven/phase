import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/models/attachment.dart';
import '../../../data/models/tool_call_record.dart';
import '../execution/application_names.dart';
import 'application_tool_display.dart';
import 'media_generation_presentation.dart';
import 'tool_card.dart';

/// 仅在应用工具需要名称时查询系统；纯展示组件不直接调用平台 API。
class ResolvedToolCard extends ConsumerWidget {
  const ResolvedToolCard({
    required this.record,
    this.artifacts = const [],
    this.conversationAttachments = const {},
    this.onOpenArtifact,
    this.onOpenImage,
    this.onOpenGallery,
    this.grouped = false,
    this.compactWhileRunning = false,
    this.displayMode = ToolCardDisplayMode.standalone,
    this.bodyOnly = false,
    this.maxPanelHeight,
    this.onTogglePinned,
    super.key,
  });

  final ToolCallRecord record;
  final bool grouped;
  final bool compactWhileRunning;
  final ToolCardDisplayMode displayMode;
  final bool bodyOnly;
  final double? maxPanelHeight;
  final VoidCallback? onTogglePinned;
  final List<Attachment> artifacts;
  final Map<String, Attachment> conversationAttachments;
  final void Function(Attachment)? onOpenArtifact;
  final void Function(Attachment, Object)? onOpenImage;
  final void Function(List<Attachment>, int, MediaGenerationViewModel?)?
  onOpenGallery;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    String? appName;
    if (ApplicationToolDisplay.supports(record)) {
      final package = ApplicationToolDisplay(record).packageName;
      if (package != null) {
        final names = ref.watch(applicationNamesProvider);
        appName =
            names.value?[package] ?? (names.isLoading ? '正在读取应用名称' : '应用名称不可用');
      }
    }
    return ToolCard(
      record: record,
      grouped: grouped,
      compactWhileRunning: compactWhileRunning,
      displayMode: displayMode,
      bodyOnly: bodyOnly,
      maxPanelHeight: maxPanelHeight,
      onTogglePinned: onTogglePinned,
      appName: appName,
      artifacts: artifacts,
      conversationAttachments: conversationAttachments,
      onOpenArtifact: onOpenArtifact,
      onOpenImage: onOpenImage,
      onOpenGallery: onOpenGallery,
    );
  }
}
