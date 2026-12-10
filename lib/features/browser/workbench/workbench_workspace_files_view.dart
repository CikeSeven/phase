import 'package:flutter/material.dart';

import '../../../core/theme/qiaoyue_colors.dart';
import '../../workspace/workspace_files_browser.dart';
import 'workbench_placeholder_tabs.dart';
import '../../../core/widgets/icons/icons.dart';

/// 右侧工作台「文件」标签页：承载当前会话 / 项目 / 自定义目录的工作区文件管理。
///
/// 职责边界：
/// - 输入：[workspaceId]、[workingDirectory] 与 [onCollapse] / [onCloseTab] / [onNestedBackChanged]；
/// - 输出：有工作区时复用 [WorkspaceFilesBrowser] 提供完整目录浏览、搜索、排序、导入、预览与导出；
///   无工作区（尚未发送首条消息的草稿会话且未指定自定义工作目录）时渲染巧月空态提示。
class WorkbenchWorkspaceFilesView extends StatelessWidget {
  const WorkbenchWorkspaceFilesView({
    required this.onCollapse,
    required this.onCloseTab,
    this.workspaceId,
    this.workingDirectory,
    this.onNestedBackChanged,
    super.key,
  });

  final String? workspaceId;
  final String? workingDirectory;
  final VoidCallback onCollapse;
  final VoidCallback onCloseTab;
  final ValueChanged<bool>? onNestedBackChanged;

  @override
  Widget build(BuildContext context) {
    final cleanDir = workingDirectory?.trim();
    final hasCustomDir = cleanDir != null && cleanDir.isNotEmpty;
    final cleanWorkspaceId = workspaceId?.trim();
    final hasWorkspace =
        hasCustomDir ||
        (cleanWorkspaceId != null && cleanWorkspaceId.isNotEmpty);

    if (!hasWorkspace) {
      return _NoWorkspaceFilesView(
        onCollapse: onCollapse,
        onCloseTab: onCloseTab,
      );
    }

    return WorkspaceFilesBrowser(
      id: hasCustomDir ? (cleanWorkspaceId ?? 'custom') : cleanWorkspaceId!,
      workingDirectory: hasCustomDir ? cleanDir : null,
      registerSubdirectoryBackHistory: true,
      onCanGoUpChanged: onNestedBackChanged,
      shellBuilder: (context, info, body) {
        final qy = context.qy;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 56),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                child: Row(
                  children: [
                    WorkbenchCollapseIconButton(onPressed: onCollapse),
                    if (info.canGoUp)
                      IconButton(
                        tooltip: '上一级',
                        onPressed: info.onGoUp,
                        icon: QiaoyueIcon(
                          QiaoyueIcons.back,
                          size: 19,
                          color: qy.ink,
                        ),
                      ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            info.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: QiaoyueTypography.serif(
                              fontSize: 18,
                              height: 24,
                              fontWeight: FontWeight.w600,
                              color: qy.ink,
                            ),
                          ),
                          Text(
                            info.subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: QiaoyueTypography.mono(
                              fontSize: 12,
                              height: 16,
                              color: qy.ink2,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: '刷新',
                      onPressed: info.onRefresh,
                      icon: QiaoyueIcon(
                        QiaoyueIcons.refresh,
                        size: 19,
                        color: qy.ink,
                      ),
                    ),
                    if (info.canImport)
                      IconButton(
                        tooltip: '导入文件',
                        onPressed: info.isBusy ? null : info.onImport,
                        icon: QiaoyueIcon(
                          QiaoyueIcons.fileImport,
                          size: 19,
                          color: info.isBusy ? qy.disFg : qy.ink,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: qy.line)),
                ),
                child: body,
              ),
            ),
          ],
        );
      },
    );
  }
}

class _NoWorkspaceFilesView extends StatelessWidget {
  const _NoWorkspaceFilesView({
    required this.onCollapse,
    required this.onCloseTab,
  });

  final VoidCallback onCollapse;
  final VoidCallback onCloseTab;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: Row(
              children: [
                WorkbenchCollapseIconButton(onPressed: onCollapse),
                const SizedBox(width: 4),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '文件',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: QiaoyueTypography.serif(
                          fontSize: 18,
                          height: 24,
                          fontWeight: FontWeight.w600,
                          color: qy.ink,
                        ),
                      ),
                      Text(
                        '尚无会话工作区',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          height: 16 / 12,
                          color: qy.ink2,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: qy.line)),
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(40, 96, 40, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  WorkbenchSilkThreadIllustration(
                    threadColor: qy.thread,
                    accentColor: qy.accent,
                    bgColor: qy.bg,
                    hollowNode: false,
                  ),
                  const SizedBox(height: 20),
                  Text(
                    '暂无会话工作区',
                    style: QiaoyueTypography.serif(
                      fontSize: 22,
                      height: 30,
                      fontWeight: FontWeight.w600,
                      color: qy.ink,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '发送首条消息或选择自定义工作目录后，即可在此浏览与管理当前会话的文件。',
                    style: TextStyle(
                      fontSize: 15,
                      height: 24 / 15,
                      color: qy.ink2,
                    ),
                  ),
                  const SizedBox(height: 24),
                  SizedBox(
                    height: 44,
                    child: OutlinedButton(
                      key: const ValueKey('workbench-files-close-tab'),
                      onPressed: onCloseTab,
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 18),
                        foregroundColor: qy.ink,
                        side: BorderSide(color: qy.outline),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        textStyle: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      child: const Text('关闭标签'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
