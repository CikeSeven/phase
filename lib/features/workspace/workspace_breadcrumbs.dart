import 'package:flutter/material.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../projects/project_path_display.dart';
import '../../core/widgets/icons/icons.dart';

/// 工作区路径面包屑导航条；巧月扁平宣纸底与描边。
class WorkspaceBreadcrumbs extends StatefulWidget {
  const WorkspaceBreadcrumbs({
    required this.currentPath,
    required this.rootLabel,
    required this.onNavigate,
    this.onGoUp,
    super.key,
  });

  final String currentPath;
  final String rootLabel;
  final ValueChanged<String> onNavigate;
  final VoidCallback? onGoUp;

  @override
  State<WorkspaceBreadcrumbs> createState() => _WorkspaceBreadcrumbsState();
}

class _WorkspaceBreadcrumbsState extends State<WorkspaceBreadcrumbs> {
  final _scroll = ScrollController();

  @override
  void didUpdateWidget(WorkspaceBreadcrumbs oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.currentPath != oldWidget.currentPath) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) {
          _scroll.animateTo(
            _scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOut,
          );
        }
      });
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final segments = splitProjectPath(widget.currentPath);
    final isRoot = segments.isEmpty;

    return Container(
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.controlAll,
        border: Border.all(color: qy.line),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: Row(
        children: [
          if (!isRoot && widget.onGoUp != null) ...[
            IconButton(
              tooltip: '返回上一级',
              visualDensity: VisualDensity.compact,
              onPressed: widget.onGoUp,
              icon: QiaoyueIcon(QiaoyueIcons.folderUp, size: 17, color: qy.ink),
            ),
            const SizedBox(width: 2),
          ],
          Expanded(
            child: SingleChildScrollView(
              controller: _scroll,
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _crumbItem(
                    label: widget.rootLabel,
                    icon: QiaoyueIcons.folderRoot,
                    isActive: isRoot,
                    onTap: isRoot ? null : () => widget.onNavigate('.'),
                  ),
                  for (var i = 0; i < segments.length; i++) ...[
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: QiaoyueIcon(
                        QiaoyueIcons.chevronRight,
                        size: 14,
                        color: qy.ink2.withValues(alpha: 0.6),
                      ),
                    ),
                    _crumbItem(
                      label: segments[i],
                      isActive: i == segments.length - 1,
                      onTap: i == segments.length - 1
                          ? null
                          : () => widget.onNavigate(
                              segments.sublist(0, i + 1).join('/'),
                            ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _crumbItem({
    required String label,
    required bool isActive,
    QiaoyueIconData? icon,
    VoidCallback? onTap,
  }) {
    final qy = context.qy;
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            QiaoyueIcon(icon, size: 15, color: isActive ? qy.accent : qy.ink2),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: isActive ? FontWeight.w600 : FontWeight.w400,
              color: isActive ? qy.ink : qy.ink2,
            ),
          ),
        ],
      ),
    );

    if (onTap == null) return content;
    return InkWell(
      borderRadius: AppRadius.tagAll,
      onTap: onTap,
      child: content,
    );
  }
}
