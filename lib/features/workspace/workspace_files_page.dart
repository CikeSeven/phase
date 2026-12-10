import 'package:flutter/material.dart';

import '../../../core/widgets/app_scaffold.dart';
import 'workspace_files_browser.dart';
import '../../core/widgets/icons/icons.dart';

export 'workspace_files_browser.dart' show FileSortMode;

/// 独立路由形态的工作区文件管理页（供设置页与项目页入口进入）。
class WorkspaceFilesPage extends StatelessWidget {
  const WorkspaceFilesPage({
    super.key,
    required this.id,
    this.path = '.',
    this.workingDirectory,
  });

  final String id;
  final String path;
  final String? workingDirectory;

  @override
  Widget build(BuildContext context) {
    return WorkspaceFilesBrowser(
      id: id,
      initialPath: path,
      workingDirectory: workingDirectory,
      shellBuilder: (context, info, body) => PopScope(
        canPop: !info.canGoUp,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && info.canGoUp) {
            info.onGoUp();
          }
        },
        child: AppScaffold(
          title: info.title,
          subtitle: info.subtitle,
          leading: IconButton(
            tooltip: info.canGoUp ? '上一级' : '返回',
            icon: const QiaoyueIcon(QiaoyueIcons.back),
            onPressed: () {
              if (info.canGoUp) {
                info.onGoUp();
              } else {
                Navigator.of(context).maybePop();
              }
            },
          ),
          actions: [
            IconButton(
              tooltip: '刷新',
              onPressed: info.onRefresh,
              icon: const QiaoyueIcon(QiaoyueIcons.refresh),
            ),
            if (info.canImport)
              IconButton(
                tooltip: '导入文件',
                onPressed: info.isBusy ? null : info.onImport,
                icon: const QiaoyueIcon(QiaoyueIcons.fileImport),
              ),
          ],
          body: body,
        ),
      ),
    );
  }
}
