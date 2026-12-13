import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../../core/error/failure.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/app_menu_anchor.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/workspace.dart';
import '../chat/tool_artifact_viewer.dart';
import '../projects/project_path_display.dart';
import 'workspace_actions.dart';
import 'workspace_breadcrumbs.dart';
import 'workspace_file_tile.dart';
import '../../core/widgets/icons/icons.dart';

/// 文件排序模式枚举。
enum FileSortMode {
  nameAsc('按名称升序 (A → Z)', QiaoyueIcons.sortNameDesc),
  nameDesc('按名称降序 (Z → A)', QiaoyueIcons.sortNameAsc),
  sizeDesc('按大小降序 (大 → 小)', QiaoyueIcons.sort),
  sizeAsc('按大小升序 (小 → 大)', QiaoyueIcons.sortSizeAsc),
  type('按文件类型', QiaoyueIcons.sort);

  const FileSortMode(this.label, this.icon);
  final String label;
  final QiaoyueIconData icon;
}

/// 暴露给外层壳（独立页面 [WorkspaceFilesPage] 或右侧工作台文件标签页）的目录头信息与动作。
class WorkspaceFilesHeaderInfo {
  const WorkspaceFilesHeaderInfo({
    required this.title,
    required this.subtitle,
    required this.currentPath,
    required this.canGoUp,
    required this.canImport,
    required this.isBusy,
    required this.onGoUp,
    required this.onRefresh,
    required this.onImport,
  });

  final String title;
  final String subtitle;
  final String currentPath;
  final bool canGoUp;
  final bool canImport;
  final bool isBusy;
  final VoidCallback onGoUp;
  final VoidCallback onRefresh;
  final VoidCallback onImport;
}

/// 跨独立路由与右侧工作台复用的工作区文件浏览组件。
///
/// 职责边界：
/// - 输入：工作区 [id]、可选 [workingDirectory] 与 [initialPath]；
/// - 输出：通过 [shellBuilder] 把当前目录元数据与正文交由不同宿主壳承载（AppScaffold 或工作台顶栏）；
/// - 副作用：读取/刷新工作区目录项，执行文件导入、预览与导出；在 [registerSubdirectoryBackHistory]
///   为 true 且位于子目录时向当前路由登记 [LocalHistoryEntry]，使系统返回优先退回上一级目录。
class WorkspaceFilesBrowser extends ConsumerStatefulWidget {
  const WorkspaceFilesBrowser({
    required this.id,
    required this.shellBuilder,
    this.initialPath = '.',
    this.workingDirectory,
    this.registerSubdirectoryBackHistory = false,
    this.onCanGoUpChanged,
    super.key,
  });

  final String id;
  final String initialPath;
  final String? workingDirectory;
  final bool registerSubdirectoryBackHistory;
  final ValueChanged<bool>? onCanGoUpChanged;
  final Widget Function(
    BuildContext context,
    WorkspaceFilesHeaderInfo info,
    Widget body,
  )
  shellBuilder;

  @override
  ConsumerState<WorkspaceFilesBrowser> createState() =>
      _WorkspaceFilesBrowserState();
}

class _WorkspaceFilesBrowserState extends ConsumerState<WorkspaceFilesBrowser> {
  final _searchController = TextEditingController();
  final _sortMenuController = MenuController();
  AnimationStatus _sortMenuStatus = AnimationStatus.dismissed;
  late String _currentPath;
  FileSortMode _sortMode = FileSortMode.nameAsc;
  String _searchQuery = '';
  LocalHistoryEntry? _subDirHistory;
  bool _reportedCanGoUp = false;

  @override
  void initState() {
    super.initState();
    _currentPath = widget.initialPath;
    _searchController.addListener(_onSearchChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncSubdirectoryBackState();
    });
  }

  @override
  void didUpdateWidget(covariant WorkspaceFilesBrowser oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.id != oldWidget.id ||
        widget.workingDirectory != oldWidget.workingDirectory ||
        widget.initialPath != oldWidget.initialPath) {
      _currentPath = widget.initialPath;
      _searchController.clear();
      _searchQuery = '';
      _syncSubdirectoryBackState();
    } else if (widget.registerSubdirectoryBackHistory !=
        oldWidget.registerSubdirectoryBackHistory) {
      _syncSubdirectoryBackState();
    }
  }

  void _onSearchChanged() {
    final text = _searchController.text.trim();
    if (text != _searchQuery) {
      setState(() => _searchQuery = text);
    }
  }

  void _syncSubdirectoryBackState() {
    final canGoUp = _currentPath != '.';
    if (widget.registerSubdirectoryBackHistory) {
      if (canGoUp && _subDirHistory == null) {
        final route = ModalRoute.of(context);
        if (route != null) {
          late final LocalHistoryEntry entry;
          entry = LocalHistoryEntry(
            impliesAppBarDismissal: false,
            onRemove: () {
              if (_subDirHistory == entry) {
                _subDirHistory = null;
                if (mounted && _currentPath != '.') {
                  _goUp();
                }
              }
            },
          );
          _subDirHistory = entry;
          route.addLocalHistoryEntry(entry);
        }
      } else if (!canGoUp && _subDirHistory != null) {
        final entry = _subDirHistory;
        _subDirHistory = null;
        entry?.remove();
      }
    } else if (_subDirHistory != null) {
      final entry = _subDirHistory;
      _subDirHistory = null;
      entry?.remove();
    }

    if (_reportedCanGoUp != canGoUp) {
      _reportedCanGoUp = canGoUp;
      widget.onCanGoUpChanged?.call(canGoUp);
    }
  }

  @override
  void dispose() {
    final entry = _subDirHistory;
    _subDirHistory = null;
    entry?.remove();
    if (_reportedCanGoUp) {
      _reportedCanGoUp = false;
      widget.onCanGoUpChanged?.call(false);
    }
    _searchController.removeListener(_onSearchChanged);
    _searchController.dispose();
    super.dispose();
  }

  void _goUp() {
    if (_currentPath == '.') return;
    final parent = p.posix.dirname(_currentPath);
    final target = (parent == '.' || parent.isEmpty) ? '.' : parent;
    setState(() {
      _currentPath = target;
      _searchController.clear();
      _searchQuery = '';
    });
    _syncSubdirectoryBackState();
  }

  void _navigateTo(String targetPath) {
    if (targetPath == _currentPath) return;
    setState(() {
      _currentPath = targetPath;
      _searchController.clear();
      _searchQuery = '';
    });
    _syncSubdirectoryBackState();
  }

  void _refresh() {
    ref.invalidate(
      workspaceEntriesProvider(
        widget.id,
        _currentPath,
        workingDirectory: widget.workingDirectory,
      ),
    );
  }

  void _importFile() {
    ref.read(workspaceActionsProvider.notifier).importFile(widget.id);
  }

  @override
  Widget build(BuildContext context) {
    final action = ref.watch(workspaceActionsProvider);
    final entries = ref.watch(
      workspaceEntriesProvider(
        widget.id,
        _currentPath,
        workingDirectory: widget.workingDirectory,
      ),
    );
    final workspace = ref.watch(workspaceProvider(widget.id));

    ref.listen(workspaceActionsProvider, (_, next) {
      if (next.hasError) {
        ScaffoldMessenger.of(context).showSnackBar(
          buildAppSnackBar(
            content: Text(
              next.error is Failure
                  ? (next.error as Failure).userMessage
                  : '文件操作失败',
            ),
          ),
        );
      }
    });

    final customDir = widget.workingDirectory;
    final rootDisplayName = customDir != null
        ? (customDir == '/' ? '/' : customDir.split('/').last)
        : (workspace.value?.name ?? '工作区文件');
    final currentFolderName = _currentPath == '.'
        ? rootDisplayName
        : _currentPath.split('/').last;

    final subtitle = customDir != null
        ? (_currentPath == '.'
              ? customDir
              : p.posix.join(customDir, _currentPath))
        : _currentPath == '.'
        ? (workspace.value?.kind == WorkspaceKind.project ? '项目根目录' : '会话工作区')
        : formatProjectPath(_currentPath, projectId: widget.id);

    final headerInfo = WorkspaceFilesHeaderInfo(
      title: currentFolderName,
      subtitle: subtitle,
      currentPath: _currentPath,
      canGoUp: _currentPath != '.',
      canImport: widget.workingDirectory == null,
      isBusy: action.isLoading,
      onGoUp: _goUp,
      onRefresh: _refresh,
      onImport: _importFile,
    );

    final body = _buildDirectoryView(
      context,
      action,
      entries,
      customDir != null ? rootDisplayName : (workspace.value?.name ?? '根目录'),
    );

    return widget.shellBuilder(context, headerInfo, body);
  }

  Widget _buildDirectoryView(
    BuildContext context,
    AsyncValue<void> action,
    AsyncValue<List<(String, int)>> entries,
    String rootLabel,
  ) {
    final qy = context.qy;
    return entries.when(
      loading: () => const Center(child: AppLoadingIndicator()),
      error: (error, _) => AppEmptyState(
        icon: QiaoyueIcons.folderX,
        title: '无法读取工作区文件',
        message: error is Failure ? error.userMessage : '读取工作区文件失败。',
        action: FilledButton.icon(
          style: AppControlStyle.inkPrimary(context, compact: true),
          onPressed: _refresh,
          icon: const QiaoyueIcon(QiaoyueIcons.retry, size: 16),
          label: const Text('重试'),
        ),
      ),
      data: (values) {
        final allDirectories = <({String path, String name, String lower})>[];
        final allFiles =
            <({String path, String name, String lower, int size})>[];
        var totalBytes = 0;

        for (final entry in values) {
          final name = entry.$1.split('/').last;
          final lower = name.toLowerCase();
          if (entry.$2 < 0) {
            allDirectories.add((path: entry.$1, name: name, lower: lower));
          } else {
            allFiles.add((
              path: entry.$1,
              name: name,
              lower: lower,
              size: entry.$2,
            ));
            totalBytes += entry.$2;
          }
        }

        final query = _searchQuery.toLowerCase();
        final filteredDirs = query.isEmpty
            ? List.of(allDirectories)
            : allDirectories.where((d) => d.lower.contains(query)).toList();

        final filteredFiles = query.isEmpty
            ? List.of(allFiles)
            : allFiles.where((f) => f.lower.contains(query)).toList();

        if (_sortMode == FileSortMode.nameDesc) {
          filteredDirs.sort((a, b) => b.lower.compareTo(a.lower));
        } else {
          filteredDirs.sort((a, b) => a.lower.compareTo(b.lower));
        }

        switch (_sortMode) {
          case FileSortMode.nameAsc:
            filteredFiles.sort((a, b) => a.lower.compareTo(b.lower));
          case FileSortMode.nameDesc:
            filteredFiles.sort((a, b) => b.lower.compareTo(a.lower));
          case FileSortMode.sizeDesc:
            filteredFiles.sort((a, b) {
              final cmp = b.size.compareTo(a.size);
              return cmp != 0 ? cmp : a.lower.compareTo(b.lower);
            });
          case FileSortMode.sizeAsc:
            filteredFiles.sort((a, b) {
              final cmp = a.size.compareTo(b.size);
              return cmp != 0 ? cmp : a.lower.compareTo(b.lower);
            });
          case FileSortMode.type:
            filteredFiles.sort((a, b) {
              final extA = p.extension(a.lower);
              final extB = p.extension(b.lower);
              final cmp = extA.compareTo(extB);
              return cmp != 0 ? cmp : a.lower.compareTo(b.lower);
            });
        }

        final isEmptyDirectory = values.isEmpty;
        final hasNoSearchResults =
            !isEmptyDirectory && filteredDirs.isEmpty && filteredFiles.isEmpty;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: WorkspaceBreadcrumbs(
                currentPath: _currentPath,
                rootLabel: rootLabel,
                onNavigate: _navigateTo,
                onGoUp: _currentPath == '.' ? null : _goUp,
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: QiaoyueSearchBar(
                controller: _searchController,
                hintText: '搜索此目录下的文件与文件夹',
                onChanged: (_) => setState(() {}),
                onClear: () => setState(() => _searchQuery = ''),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 12, 4),
              child: Row(
                children: [
                  Expanded(
                    child: query.isNotEmpty
                        ? Text(
                            '找到 ${filteredDirs.length + filteredFiles.length} 项匹配',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: qy.accent,
                            ),
                          )
                        : Text(
                            allDirectories.isEmpty && allFiles.isEmpty
                                ? '空目录'
                                : '${allDirectories.isNotEmpty ? "${allDirectories.length} 个文件夹" : ""}'
                                      '${allDirectories.isNotEmpty && allFiles.isNotEmpty ? " · " : ""}'
                                      '${allFiles.isNotEmpty ? "${allFiles.length} 个文件 (${formatFileSize(totalBytes)})" : ""}',
                            style: TextStyle(fontSize: 12.5, color: qy.ink2),
                          ),
                  ),
                  AppMenuAnchor(
                    controller: _sortMenuController,
                    onAnimationStatusChanged: (status) =>
                        _sortMenuStatus = status,
                    style: MenuStyle(
                      backgroundColor: WidgetStatePropertyAll(qy.surface),
                      surfaceTintColor: const WidgetStatePropertyAll(
                        Colors.transparent,
                      ),
                      side: WidgetStatePropertyAll(BorderSide(color: qy.line)),
                      alignment: AlignmentDirectional.bottomEnd,
                      minimumSize: const WidgetStatePropertyAll(Size(200, 0)),
                      maximumSize: const WidgetStatePropertyAll(
                        Size(220, double.infinity),
                      ),
                    ),
                    menuChildren: [
                      for (final mode in FileSortMode.values)
                        AppMenuItemButton(
                          leadingIcon: QiaoyueIcon(
                            mode.icon,
                            size: 17,
                            color: qy.ink,
                          ),
                          trailingIcon: mode == _sortMode
                              ? QiaoyueIcon(
                                  QiaoyueIcons.confirm,
                                  size: 16,
                                  color: qy.accent,
                                )
                              : null,
                          onPressed: () => setState(() => _sortMode = mode),
                          child: Text(mode.label),
                        ),
                    ],
                    builder: (context, controller, _) => IconButton(
                      key: const ValueKey('workspace-sort-menu-button'),
                      tooltip: '排序方式：${_sortMode.label}',
                      onPressed: () {
                        if (controller.isOpen &&
                            _sortMenuStatus.isForwardOrCompleted) {
                          controller.close();
                        } else {
                          controller.open();
                        }
                      },
                      icon: QiaoyueIcon(
                        _sortMode.icon,
                        size: 18,
                        color: qy.ink2,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: isEmptyDirectory
                  ? AppEmptyState(
                      icon: QiaoyueIcons.workspace,
                      title: '目录为空',
                      message: '此目录中还没有任何文件或子目录。',
                      action:
                          _currentPath == '.' && widget.workingDirectory == null
                          ? FilledButton.icon(
                              style: AppControlStyle.inkPrimary(
                                context,
                                compact: true,
                              ),
                              onPressed: action.isLoading ? null : _importFile,
                              icon: const QiaoyueIcon(
                                QiaoyueIcons.fileImport,
                                size: 16,
                              ),
                              label: const Text('导入文件'),
                            )
                          : _currentPath != '.'
                          ? OutlinedButton.icon(
                              style: AppControlStyle.secondaryOutlined(
                                context,
                                compact: true,
                              ),
                              onPressed: _goUp,
                              icon: const QiaoyueIcon(
                                QiaoyueIcons.folderUp,
                                size: 16,
                              ),
                              label: const Text('返回上一级'),
                            )
                          : null,
                    )
                  : hasNoSearchResults
                  ? AppEmptyState(
                      icon: QiaoyueIcons.searchX,
                      title: '未找到匹配项',
                      message: '未找到名称包含「$_searchQuery」的文件或文件夹。',
                      action: TextButton(
                        onPressed: () {
                          _searchController.clear();
                          setState(() => _searchQuery = '');
                        },
                        child: const Text('清除搜索'),
                      ),
                    )
                  : CustomScrollView(
                      slivers: [
                        if (filteredDirs.isNotEmpty && filteredFiles.isNotEmpty)
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                            sliver: SliverToBoxAdapter(
                              child: QiaoyueSectionHeader(
                                title: '文件夹 · ${filteredDirs.length}',
                              ),
                            ),
                          ),
                        if (filteredDirs.isNotEmpty)
                          SliverPadding(
                            padding: EdgeInsets.fromLTRB(
                              16,
                              filteredFiles.isNotEmpty ? 0 : 4,
                              16,
                              filteredFiles.isNotEmpty
                                  ? 0
                                  : 24 + MediaQuery.paddingOf(context).bottom,
                            ),
                            sliver: SliverList.builder(
                              itemCount: filteredDirs.length,
                              itemBuilder: (context, index) {
                                final dir = filteredDirs[index];
                                return Padding(
                                  key: ValueKey('dir-${dir.path}'),
                                  padding: const EdgeInsets.only(bottom: 8),
                                  child: WorkspaceFileTile(
                                    name: dir.name,
                                    path: dir.path,
                                    size: -1,
                                    isDirectory: true,
                                    isBusy: action.isLoading,
                                    onTap: () => _navigateTo(dir.path),
                                  ),
                                );
                              },
                            ),
                          ),
                        if (filteredDirs.isNotEmpty && filteredFiles.isNotEmpty)
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                            sliver: SliverToBoxAdapter(
                              child: QiaoyueSectionHeader(
                                title: '文件 · ${filteredFiles.length}',
                              ),
                            ),
                          ),
                        if (filteredFiles.isNotEmpty)
                          SliverPadding(
                            padding: EdgeInsets.fromLTRB(
                              16,
                              filteredDirs.isNotEmpty ? 0 : 4,
                              16,
                              24 + MediaQuery.paddingOf(context).bottom,
                            ),
                            sliver: SliverList.builder(
                              itemCount: filteredFiles.length,
                              itemBuilder: (context, index) {
                                final file = filteredFiles[index];
                                Future<void> openPreview() async {
                                  final actions = ref.read(
                                    workspaceActionsProvider.notifier,
                                  );
                                  final target = await actions.perform(
                                    () => actions.previewTarget(
                                      widget.id,
                                      file.path,
                                      workingDirectory: widget.workingDirectory,
                                    ),
                                  );
                                  if (target != null && context.mounted) {
                                    await showToolArtifact(
                                      context,
                                      target.attachment,
                                      baseDirectory: target.baseDirectory,
                                    );
                                  }
                                }

                                return Padding(
                                  key: ValueKey('file-${file.path}'),
                                  padding: const EdgeInsets.only(bottom: 8),
                                  child: WorkspaceFileTile(
                                    name: file.name,
                                    path: file.path,
                                    size: file.size,
                                    isDirectory: false,
                                    isBusy: action.isLoading,
                                    onTap: openPreview,
                                    onPreview: openPreview,
                                    onExport: widget.workingDirectory != null
                                        ? null
                                        : () => ref
                                              .read(
                                                workspaceActionsProvider
                                                    .notifier,
                                              )
                                              .exportFile(widget.id, file.path),
                                  ),
                                );
                              },
                            ),
                          ),
                      ],
                    ),
            ),
          ],
        );
      },
    );
  }
}
