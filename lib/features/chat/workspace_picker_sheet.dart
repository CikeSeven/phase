import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_option_sheet.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/storage_mount.dart';
import '../../../data/models/ubuntu_filesystem_layout.dart';
import '../execution/execution_api.g.dart';
import '../execution/execution_setup_controller.dart';
import '../projects/project_providers.dart';
import 'chat_controller.dart';

Future<void> showWorkspacePickerSheet(BuildContext context) =>
    showAppOptionSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (context) => const WorkspacePickerSheet(),
    );

/// 会话工作区（cwd）选择底板：默认托管目录、系统目录选择器、公共交换目录、
/// 手机共享存储快捷入口、项目目录及自定义绝对路径。
class WorkspacePickerSheet extends ConsumerStatefulWidget {
  const WorkspacePickerSheet({super.key});

  @override
  ConsumerState<WorkspacePickerSheet> createState() =>
      _WorkspacePickerSheetState();
}

class _WorkspacePickerSheetState extends ConsumerState<WorkspacePickerSheet>
    with WidgetsBindingObserver {
  final _customController = TextEditingController();
  bool _busy = false;
  String? _inlineError;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Future.microtask(() {
      if (mounted) {
        unawaited(ref.read(executionSetupControllerProvider.notifier).load());
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _customController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_busy) {
      unawaited(ref.read(executionSetupControllerProvider.notifier).load());
    }
  }

  Future<void> _apply(String? rawPath) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _inlineError = null;
    });
    try {
      await ref
          .read(chatControllerProvider.notifier)
          .setWorkingDirectory(rawPath);
      if (mounted) Navigator.of(context).pop();
    } catch (error) {
      if (mounted) {
        setState(() {
          _inlineError = error is Failure ? error.userMessage : '切换工作区失败';
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _browseDirectory() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _inlineError = null;
    });
    try {
      final selected = await FilePicker.getDirectoryPath(
        dialogTitle: '选择工作区目录',
      );
      if (selected == null || !mounted) return;
      await ref
          .read(chatControllerProvider.notifier)
          .setWorkingDirectory(selected);
      if (mounted) Navigator.of(context).pop();
    } catch (error) {
      if (mounted) {
        final message = error is Failure ? error.userMessage : '无法读取所选目录路径';
        setState(() => _inlineError = message);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _requestAllFilesPermission() async {
    try {
      await ref
          .read(executionSetupControllerProvider.notifier)
          .openPermission(PermissionScreen.allFilesAccess);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        buildAppSnackBar(
          content: Text(error is Failure ? error.userMessage : '无法打开权限设置'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final active = ref.watch(activeConversationProvider);
    final workingDirAsync = ref.watch(conversationWorkingDirectoryProvider);
    final currentCwd = workingDirAsync.value;
    final setup = ref.watch(executionSetupControllerProvider).value;
    final caps = setup?.capabilities.value;
    final projects = ref.watch(projectsProvider).value ?? const [];
    final isAndroid =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    final storageGranted = caps?.storageAccessGranted ?? false;
    final sharedRoot = caps?.sharedStorageRoot ?? defaultSharedStorageRoot;
    final exchangeDir = caps?.sharedExchangeDirectory;
    final defaultLabel = active.projectId != null ? '项目默认目录' : '会话默认目录';
    final defaultSubtitle = active.projectId != null
        ? '/projects/...（随项目共享）'
        : active.conversationId == null
        ? '/sessions/<新会话>（发送后创建）'
        : '/sessions/${active.conversationId}';

    final storageQuickPaths = <({String label, String path})>[
      if (isAndroid && storageGranted) ...[
        (label: '手机内部存储', path: sharedRoot),
        (label: '下载（Download）', path: '$sharedRoot/Download'),
        (label: '文档（Documents）', path: '$sharedRoot/Documents'),
      ],
      for (final mount in setup?.storageMounts ?? const <StorageMount>[])
        if (!const [
          '',
          '/Download',
          '/Documents',
        ].any((suffix) => mount.path == '$sharedRoot$suffix'))
          (label: mount.path.split('/').last, path: mount.path),
    ];

    Widget checkTrailing(bool selected) => selected
        ? Icon(LucideIcons.check, size: 18, color: qy.accent)
        : const SizedBox.shrink();

    return AppSheet(
      title: '选择工作区',
      subtitle: '不主动设置时保持当前默认 cwd；切换后文件工具、Ubuntu 与 Android Shell 同步生效',
      child: ListView(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.page,
          0,
          AppSpacing.page,
          AppSpacing.xl,
        ),
        children: [
          Container(
            padding: const EdgeInsets.all(AppSpacing.m),
            decoration: BoxDecoration(
              color: qy.code,
              borderRadius: AppRadius.cardAll,
              border: Border.all(color: qy.line),
            ),
            child: Row(
              children: [
                Icon(
                  LucideIcons.folderOpen,
                  size: 18,
                  color: currentCwd == null ? qy.ink2 : qy.accent,
                ),
                const SizedBox(width: AppSpacing.s),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        currentCwd == null ? '当前：$defaultLabel' : '当前自定义工作区',
                        style: TextStyle(
                          fontSize: 12,
                          height: 16 / 12,
                          fontWeight: FontWeight.w600,
                          color: qy.ink2,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        currentCwd ?? defaultSubtitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: QiaoyueTypography.mono(
                          fontSize: 12.5,
                          height: 18,
                          color: qy.ink,
                          tabular: false,
                        ),
                      ),
                    ],
                  ),
                ),
                if (currentCwd != null) ...[
                  const SizedBox(width: AppSpacing.s),
                  OutlinedButton(
                    style: AppControlStyle.secondaryOutlined(
                      context,
                      compact: true,
                    ),
                    onPressed: _busy ? null : () => _apply(null),
                    child: const Text('恢复默认'),
                  ),
                ],
              ],
            ),
          ),
          if (isAndroid && !storageGranted) ...[
            const SizedBox(height: AppSpacing.m),
            QiaoyueStatusBanner(
              icon: LucideIcons.hardDrive,
              title: '尚未授予所有文件访问权限',
              message: '授权后可直接将手机任意目录设为工作区，并与 Ubuntu 和 Android Shell 同路径读写。',
              tone: QiaoyuePillTone.warning,
              action: FilledButton(
                style: AppControlStyle.inkPrimary(context, compact: true),
                onPressed: _busy ? null : _requestAllFilesPermission,
                child: const Text('去授权'),
              ),
            ),
          ],
          const SizedBox(height: AppSpacing.l),
          const QiaoyueSectionHeader(title: '常用入口'),
          const SizedBox(height: AppSpacing.s),
          QiaoyueGroupedCard(
            children: [
              QiaoyueSettingsRow(
                key: const ValueKey('workspace-browse-folder'),
                icon: LucideIcons.folderSearch,
                title: '浏览手机文件夹',
                subtitle: '调用系统目录选择器指定工作区',
                onTap: _busy ? null : _browseDirectory,
              ),
              QiaoyueSettingsRow(
                key: const ValueKey('workspace-default'),
                icon: LucideIcons.folder,
                title: defaultLabel,
                subtitle: defaultSubtitle,
                showChevron: false,
                trailing: checkTrailing(currentCwd == null),
                onTap: _busy ? null : () => _apply(null),
              ),
              if (exchangeDir != null)
                QiaoyueSettingsRow(
                  key: const ValueKey('workspace-shared-exchange'),
                  icon: LucideIcons.arrowLeftRight,
                  title: '跨端公共交换目录',
                  subtitle: '$exchangeDir · 免权限四端互通',
                  showChevron: false,
                  trailing: checkTrailing(currentCwd == exchangeDir),
                  onTap: _busy ? null : () => _apply(exchangeDir),
                ),
            ],
          ),
          if (storageQuickPaths.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.l),
            const QiaoyueSectionHeader(title: '手机共享存储'),
            const SizedBox(height: AppSpacing.s),
            QiaoyueGroupedCard(
              children: [
                for (final item in storageQuickPaths)
                  QiaoyueSettingsRow(
                    icon: LucideIcons.hardDrive,
                    title: item.label,
                    subtitle: item.path,
                    showChevron: false,
                    trailing: checkTrailing(currentCwd == item.path),
                    onTap: _busy ? null : () => _apply(item.path),
                  ),
              ],
            ),
          ],
          if (projects.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.l),
            const QiaoyueSectionHeader(title: '已有项目目录'),
            const SizedBox(height: AppSpacing.s),
            QiaoyueGroupedCard(
              children: [
                for (final project in projects)
                  Builder(
                    builder: (context) {
                      final guestPath = UbuntuFilesystemLayout.projectGuestPath(
                        project.workspaceId,
                      );
                      return QiaoyueSettingsRow(
                        icon: LucideIcons.folderKanban,
                        title: project.name,
                        subtitle: guestPath,
                        showChevron: false,
                        trailing: checkTrailing(currentCwd == guestPath),
                        onTap: _busy ? null : () => _apply(guestPath),
                      );
                    },
                  ),
              ],
            ),
          ],
          const SizedBox(height: AppSpacing.l),
          const QiaoyueFieldLabel('自定义目录路径'),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('workspace-custom-input'),
                  controller: _customController,
                  autocorrect: false,
                  enableSuggestions: false,
                  style: QiaoyueTypography.mono(
                    fontSize: 13,
                    height: 18,
                    color: qy.ink,
                    tabular: false,
                  ),
                  decoration: InputDecoration(
                    hintText: '$sharedRoot/Projects 或 /root/work',
                  ),
                  onSubmitted: (value) {
                    if (value.trim().isNotEmpty) {
                      unawaited(_apply(value));
                    }
                  },
                ),
              ),
              const SizedBox(width: AppSpacing.s),
              FilledButton(
                key: const ValueKey('workspace-custom-apply'),
                style: AppControlStyle.inkPrimary(context),
                onPressed: _busy
                    ? null
                    : () {
                        if (_customController.text.trim().isNotEmpty) {
                          unawaited(_apply(_customController.text));
                        }
                      },
                child: const Text('应用'),
              ),
            ],
          ),
          if (_inlineError != null) ...[
            const SizedBox(height: AppSpacing.s),
            QiaoyueFieldError(_inlineError!),
          ],
        ],
      ),
    );
  }
}
