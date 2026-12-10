import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_icon_badge.dart';
import '../../../core/widgets/app_menu_anchor.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../projects/project_path_display.dart';
import '../../core/widgets/icons/icons.dart';

/// 文件与目录项组件（巧月扁平宣纸卡片与操作菜单）。
class WorkspaceFileTile extends StatefulWidget {
  const WorkspaceFileTile({
    required this.name,
    required this.path,
    required this.size,
    required this.onTap,
    this.isDirectory = false,
    this.onExport,
    this.onPreview,
    this.isBusy = false,
    this.customSubtitle,
    this.customIcon,
    this.customTone,
    super.key,
  });

  final String name;
  final String path;
  final int size;
  final bool isDirectory;
  final VoidCallback? onTap;
  final VoidCallback? onExport;
  final VoidCallback? onPreview;
  final bool isBusy;
  final String? customSubtitle;
  final QiaoyueIconData? customIcon;
  final AppTone? customTone;

  @override
  State<WorkspaceFileTile> createState() => _WorkspaceFileTileState();
}

class _WorkspaceFileTileState extends State<WorkspaceFileTile> {
  final _menuController = MenuController();
  final _menuFocus = FocusNode();
  AnimationStatus _menuStatus = AnimationStatus.dismissed;

  @override
  void dispose() {
    _menuFocus.dispose();
    super.dispose();
  }

  Future<void> _copyPath() async {
    await Clipboard.setData(ClipboardData(text: widget.path));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(buildAppSnackBar(content: Text('已复制路径「${widget.path}」')));
  }

  Future<void> _copyName() async {
    await Clipboard.setData(ClipboardData(text: widget.name));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(buildAppSnackBar(content: Text('已复制名称「${widget.name}」')));
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final isDir = widget.isDirectory || widget.size < 0;
    final icon =
        widget.customIcon ??
        (isDir
            ? QiaoyueIcons.folder
            : projectFileIcon(widget.name, isDirectory: false));

    final subtitleText =
        widget.customSubtitle ??
        (isDir
            ? '文件夹'
            : '${projectFileTypeLabel(widget.name)} · ${formatFileSize(widget.size)}');

    const menuWidth = 180.0;

    return Material(
      color: qy.surface,
      shape: RoundedRectangleBorder(
        borderRadius: AppRadius.panelAll,
        side: BorderSide(color: qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: widget.isBusy ? null : widget.onTap,
        onLongPress: isDir || widget.isBusy ? null : _menuController.open,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                ExcludeSemantics(
                  child: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: qy.user,
                      borderRadius: AppRadius.innerAll,
                    ),
                    alignment: Alignment.center,
                    child: QiaoyueIcon(icon, size: 18, color: qy.ink),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        widget.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          height: 22 / 15,
                          fontWeight: isDir ? FontWeight.w600 : FontWeight.w500,
                          color: qy.ink,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        subtitleText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          height: 18 / 13,
                          color: qy.ink2,
                        ),
                      ),
                    ],
                  ),
                ),
                if (isDir) ...[
                  const SizedBox(width: 6),
                  QiaoyueIcon(
                    QiaoyueIcons.chevronRight,
                    size: 18,
                    color: qy.ink2,
                  ),
                ] else ...[
                  if (widget.onExport != null)
                    IconButton(
                      tooltip: '导出文件',
                      visualDensity: VisualDensity.compact,
                      onPressed: widget.isBusy ? null : widget.onExport,
                      icon: QiaoyueIcon(
                        QiaoyueIcons.fileExport,
                        size: 17,
                        color: qy.ink2,
                      ),
                    ),
                  AppMenuAnchor(
                    controller: _menuController,
                    childFocusNode: _menuFocus,
                    onAnimationStatusChanged: (status) => _menuStatus = status,
                    alignmentOffset: const Offset(-menuWidth, AppSpacing.xs),
                    style: MenuStyle(
                      backgroundColor: WidgetStatePropertyAll(qy.surface),
                      surfaceTintColor: const WidgetStatePropertyAll(
                        Colors.transparent,
                      ),
                      side: WidgetStatePropertyAll(BorderSide(color: qy.line)),
                      alignment: AlignmentDirectional.bottomEnd,
                      minimumSize: const WidgetStatePropertyAll(
                        Size(menuWidth, 0),
                      ),
                      maximumSize: const WidgetStatePropertyAll(
                        Size(menuWidth, double.infinity),
                      ),
                    ),
                    menuChildren: [
                      if (widget.onPreview != null)
                        AppMenuItemButton(
                          leadingIcon: QiaoyueIcon(
                            QiaoyueIcons.preview,
                            size: 17,
                            color: qy.ink,
                          ),
                          onPressed: widget.onPreview,
                          child: const Text('预览文件'),
                        ),
                      if (widget.onExport != null)
                        AppMenuItemButton(
                          leadingIcon: QiaoyueIcon(
                            QiaoyueIcons.fileExport,
                            size: 17,
                            color: qy.ink,
                          ),
                          onPressed: widget.onExport,
                          child: const Text('导出文件'),
                        ),
                      AppMenuItemButton(
                        leadingIcon: QiaoyueIcon(
                          QiaoyueIcons.copy,
                          size: 17,
                          color: qy.ink,
                        ),
                        onPressed: _copyPath,
                        child: const Text('复制相对路径'),
                      ),
                      AppMenuItemButton(
                        leadingIcon: QiaoyueIcon(
                          QiaoyueIcons.copy,
                          size: 17,
                          color: qy.ink,
                        ),
                        onPressed: _copyName,
                        child: const Text('复制文件名'),
                      ),
                    ],
                    builder: (context, controller, _) => IconButton(
                      tooltip: '更多操作',
                      visualDensity: VisualDensity.compact,
                      onPressed: widget.isBusy
                          ? null
                          : () {
                              if (controller.isOpen &&
                                  _menuStatus.isForwardOrCompleted) {
                                controller.close();
                              } else {
                                controller.open();
                              }
                            },
                      icon: QiaoyueIcon(
                        QiaoyueIcons.moreVertical,
                        size: 17,
                        color: qy.ink2,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
