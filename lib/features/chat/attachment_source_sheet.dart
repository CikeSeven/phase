import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_interactive_surface.dart';
import '../../../core/widgets/app_option_sheet.dart';

enum AttachmentSource { camera, gallery, file }

Future<AttachmentSource?> showAttachmentSourceSheet(BuildContext context) =>
    showAppOptionSheet<AttachmentSource>(
      context: context,
      showDragHandle: true,
      builder: (context) => const AttachmentSourceSheet(),
    );

/// 三个附件来源按内容展开；短窗口可滚动，大字号切成横向条目。
class AttachmentSourceSheet extends StatefulWidget {
  const AttachmentSourceSheet({super.key});

  @override
  State<AttachmentSourceSheet> createState() => _AttachmentSourceSheetState();
}

class _AttachmentSourceSheetState extends State<AttachmentSourceSheet> {
  bool _closing = false;

  void _select(AttachmentSource? source) {
    if (_closing) return;
    _closing = true;
    Navigator.of(context).pop(source);
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.75,
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.page,
            0,
            AppSpacing.page,
            AppSpacing.xl,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(
                        '添加附件',
                        style: QiaoyueTypography.serif(
                          fontSize: 18,
                          height: 26,
                          fontWeight: FontWeight.w600,
                          color: qy.ink,
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => _select(null),
                    icon: Icon(LucideIcons.x, size: 20, color: qy.ink2),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.m),
              LayoutBuilder(
                builder: (context, constraints) {
                  final vertical =
                      constraints.maxWidth <
                      3 * (64 + MediaQuery.textScalerOf(context).scale(14));
                  final choices = [
                    for (final (source, label, icon) in [
                      (AttachmentSource.camera, '拍照', LucideIcons.camera),
                      (AttachmentSource.gallery, '相册', LucideIcons.images),
                      (AttachmentSource.file, '文件', LucideIcons.folderOpen),
                    ])
                      AppInteractiveSurface(
                        key: ValueKey('attach-${source.name}'),
                        color: qy.user,
                        borderColor: qy.line,
                        radius: AppRadius.card,
                        onTap: () => _select(source),
                        child: Padding(
                          padding: const EdgeInsets.all(AppSpacing.l),
                          child: vertical
                              ? Row(
                                  children: [
                                    _SourceIcon(icon),
                                    const SizedBox(width: AppSpacing.m),
                                    Expanded(
                                      child: Text(
                                        label,
                                        style: TextStyle(
                                          fontSize: 15,
                                          height: 21 / 15,
                                          fontWeight: FontWeight.w500,
                                          color: qy.ink,
                                        ),
                                      ),
                                    ),
                                  ],
                                )
                              : Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    _SourceIcon(icon),
                                    const SizedBox(height: AppSpacing.s),
                                    Text(
                                      label,
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        fontSize: 14,
                                        height: 20 / 14,
                                        fontWeight: FontWeight.w500,
                                        color: qy.ink,
                                      ),
                                    ),
                                  ],
                                ),
                        ),
                      ),
                  ];
                  return vertical
                      ? Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          spacing: AppSpacing.s,
                          children: choices,
                        )
                      : Row(
                          spacing: AppSpacing.s,
                          children: [
                            for (final choice in choices)
                              Expanded(child: choice),
                          ],
                        );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SourceIcon extends StatelessWidget {
  const _SourceIcon(this.icon);

  final IconData icon;

  @override
  Widget build(BuildContext context) =>
      ExcludeSemantics(child: Icon(icon, size: 22, color: context.qy.ink));
}
