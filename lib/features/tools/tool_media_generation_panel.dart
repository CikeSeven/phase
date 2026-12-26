import 'dart:io';

import 'package:flutter/material.dart';

import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/attachment.dart';
import '../../data/models/tool_call_record.dart';
import 'media_generation_presentation.dart';
import 'tool_panel_scroll_box.dart';
import 'tool_presentation.dart';

export 'tool_media_showcase.dart';

/// 图像/视频生成工具专属巧月结构化展开面板（复用在展开态、待确认态、确认底板与失败态）。
///
/// 严格遵循反截断契约：面板通栏外框不置于任何垂直 `Scrollable` 之下，
/// 正文与诊断日志统一交由 [ToolPanelScrollBox] 承接滚动窗口限高。
class ToolMediaGenerationPanel extends StatelessWidget {
  const ToolMediaGenerationPanel({
    super.key,
    required this.record,
    this.attachments = const {},
    this.runningPlaceholder,
    this.onCopy,
    this.onOpenReferenceGallery,
  });

  final ToolCallRecord record;
  final Map<String, Attachment> attachments;
  final Widget? runningPlaceholder;
  final void Function(String text, String label)? onCopy;
  final void Function(List<Attachment> images, int initialIndex)?
  onOpenReferenceGallery;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final vm = parseMediaGenerationRecord(record, attachments: attachments);
    final previewableRefs = <Attachment>[];
    for (final ref in vm.inputRefs) {
      final att = ref.attachment;
      if (att != null && File(att.localPath).existsSync()) {
        previewableRefs.add(att);
      }
    }
    final failed = record.status == ToolCallStatus.failed;
    final awaiting = record.status == ToolCallStatus.awaitingConfirmation;
    final inFlight = ToolPresentation.isInFlight(record.status);

    if (inFlight && !awaiting && vm.prompt.isEmpty && vm.taskId == null) {
      return runningPlaceholder ?? const SizedBox.shrink();
    }

    final copyTarget = failed
        ? (vm.taskId ?? vm.errorMessage ?? vm.prompt)
        : (vm.prompt.isNotEmpty ? vm.prompt : (vm.taskId ?? ''));
    final copyLabel = failed && vm.taskId != null
        ? '复制任务编号'
        : (vm.isVideo ? '复制视频提示词' : '复制生图提示词');

    final headerSubtitle = [
      if (vm.modelId != null && vm.modelId!.isNotEmpty) vm.modelId!,
      if (vm.protocolLabel != null && vm.protocolLabel!.isNotEmpty)
        vm.protocolLabel!,
    ].join(' · ');

    return Container(
      key: ValueKey('tool-media-gen-${record.id}'),
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: failed ? qy.errBorder : qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            color: qy.code,
            padding: const EdgeInsets.fromLTRB(10, 4, 4, 4),
            constraints: const BoxConstraints(minHeight: 38),
            child: Row(
              children: [
                QiaoyueIcon(
                  ToolPresentation.icon(record.toolName),
                  size: 14,
                  color: failed ? qy.err : qy.ink2,
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        vm.modeLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: qy.ink,
                        ),
                      ),
                      if (headerSubtitle.isNotEmpty)
                        Text(
                          headerSubtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: QiaoyueTypography.mono(
                            fontSize: 10.5,
                            height: 15,
                            color: qy.ink2,
                          ),
                        ),
                    ],
                  ),
                ),
                if (failed)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: QiaoyueStatusPill(
                      label: vm.statusCode != null
                          ? 'HTTP ${vm.statusCode}'
                          : '生成失败',
                      tone: QiaoyuePillTone.warning,
                    ),
                  )
                else if (awaiting)
                  const Padding(
                    padding: EdgeInsets.only(right: 4),
                    child: QiaoyueStatusPill(
                      label: '待确认',
                      tone: QiaoyuePillTone.progress,
                    ),
                  ),
                if (copyTarget.isNotEmpty && onCopy != null)
                  IconButton(
                    tooltip: copyLabel,
                    constraints: const BoxConstraints(
                      minWidth: 44,
                      minHeight: 44,
                    ),
                    icon: QiaoyueIcon(
                      QiaoyueIcons.copy,
                      size: 15,
                      color: qy.ink2,
                    ),
                    onPressed: () => onCopy!(copyTarget, copyLabel),
                  ),
              ],
            ),
          ),
          if (vm.specPills.isNotEmpty || vm.inputRefs.isNotEmpty) ...[
            const QiaoyueDashedDivider(),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final tag in vm.specPills)
                    QiaoyueStatusPill(
                      label: tag,
                      tone: QiaoyuePillTone.neutral,
                    ),
                  for (var i = 0; i < vm.inputRefs.length; i++)
                    _ReferenceImageChip(
                      index: i,
                      badge: vm.inputRefs[i],
                      onTap: _openHandlerFor(vm.inputRefs[i], previewableRefs),
                    ),
                ],
              ),
            ),
          ],
          if (failed && vm.errorMessage != null) ...[
            const QiaoyueDashedDivider(),
            Container(
              color: qy.errBg,
              padding: const EdgeInsets.all(10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: QiaoyueIcon(
                          QiaoyueIcons.error,
                          size: 15,
                          color: qy.err,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          vm.errorMessage!,
                          key: ValueKey('tool-result-${record.id}'),
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 19 / 12.5,
                            color: qy.err,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (vm.taskId != null && vm.taskId!.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      vm.resumable
                          ? '任务编号：${vm.taskId}（可稍后用 resume_task_id 续查）'
                          : '任务编号：${vm.taskId}',
                      style: QiaoyueTypography.mono(
                        fontSize: 11.5,
                        height: 17,
                        color: qy.ink2,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
          if (vm.prompt.isNotEmpty ||
              vm.negativePrompt != null ||
              vm.revisedPrompt != null ||
              vm.modelText != null ||
              (!failed && vm.taskId != null)) ...[
            const QiaoyueDashedDivider(),
            ToolPanelScrollBox(
              defaultMaxHeight: 160,
              previewMaxHeight: failed ? 72 : 108,
              pinnedMaxHeight: 420,
              padding: const EdgeInsets.all(10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (vm.prompt.isNotEmpty)
                    Text(
                      vm.prompt,
                      key: ValueKey('tool-arguments-${record.id}'),
                      style: TextStyle(
                        fontSize: 13,
                        height: 20 / 13,
                        color: qy.ink,
                      ),
                    ),
                  if (vm.negativePrompt != null &&
                      vm.negativePrompt!.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      '排除元素：${vm.negativePrompt!}',
                      style: TextStyle(
                        fontSize: 12,
                        height: 18 / 12,
                        color: qy.ink2,
                      ),
                    ),
                  ],
                  if (vm.revisedPrompt != null &&
                      vm.revisedPrompt!.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      '模型优化提示词：${vm.revisedPrompt!}',
                      style: TextStyle(
                        fontSize: 12,
                        height: 18 / 12,
                        color: qy.ink2,
                      ),
                    ),
                  ],
                  if (vm.modelText != null && vm.modelText!.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      vm.modelText!,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 19 / 12.5,
                        color: qy.ink2,
                      ),
                    ),
                  ],
                  if (!failed &&
                      vm.taskId != null &&
                      vm.taskId!.isNotEmpty) ...[
                    if (vm.prompt.isNotEmpty) const SizedBox(height: 8),
                    Text(
                      '任务编号：${vm.taskId}',
                      style: QiaoyueTypography.mono(
                        fontSize: 11.5,
                        height: 17,
                        color: qy.ink2,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  VoidCallback? _openHandlerFor(
    MediaInputRefBadge badge,
    List<Attachment> previewableRefs,
  ) {
    final callback = onOpenReferenceGallery;
    final att = badge.attachment;
    if (callback == null || att == null) return null;
    final index = previewableRefs.indexWhere((a) => a.id == att.id);
    if (index < 0) return null;
    return () => callback(previewableRefs, index);
  }
}

class _ReferenceImageChip extends StatelessWidget {
  const _ReferenceImageChip({
    required this.index,
    required this.badge,
    this.onTap,
  });

  final int index;
  final MediaInputRefBadge badge;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final att = badge.attachment;
    final hasFile = att != null && File(att.localPath).existsSync();
    final clickable = onTap != null && hasFile;

    final inner = Container(
      padding: EdgeInsets.fromLTRB(hasFile ? 4 : 7, 3, 7, 3),
      decoration: BoxDecoration(
        color: qy.tag,
        borderRadius: AppRadius.tagAll,
        border: Border.all(color: qy.line),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (hasFile)
            Container(
              width: 20,
              height: 20,
              decoration: BoxDecoration(
                color: qy.code,
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: qy.line),
              ),
              clipBehavior: Clip.antiAlias,
              child: Image.file(
                File(att.localPath),
                fit: BoxFit.cover,
                cacheWidth: 96,
                excludeFromSemantics: true,
                errorBuilder: (_, _, _) => Center(
                  child: QiaoyueIcon(
                    QiaoyueIcons.fileImage,
                    size: 11,
                    color: qy.ink2,
                  ),
                ),
              ),
            )
          else
            QiaoyueIcon(QiaoyueIcons.fileImage, size: 12, color: qy.ink2),
          const SizedBox(width: 5),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 160),
            child: Text(
              '${badge.roleLabel} · ${badge.name}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                height: 16 / 11.5,
                color: qy.ink,
              ),
            ),
          ),
        ],
      ),
    );

    if (!clickable) return inner;
    return Semantics(
      label: '查看${badge.roleLabel}图片 ${badge.name}',
      button: true,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          key: ValueKey('tool-media-ref-$index'),
          borderRadius: AppRadius.tagAll,
          onTap: onTap,
          child: inner,
        ),
      ),
    );
  }
}
