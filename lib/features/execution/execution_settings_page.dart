import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_motion.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../core/widgets/settings_list_motion.dart';
import '../../../core/widgets/app_elastic_switch.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/app_option_sheet.dart';
import '../../../core/widgets/app_scaffold.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/storage_mount.dart';
import '../../data/models/tool_call_record.dart';
import '../commands/command_channel_card.dart';
import '../commands/command_channel_driver.dart';
import '../commands/command_channels_controller.dart';
import '../commands/root_command_dialog.dart';
import '../tools/tool_permission_rules_controller.dart';
import 'execution_api.g.dart';
import 'execution_setup_controller.dart';
import '../../core/widgets/icons/icons.dart';

/// 巧月执行与权限页：状态横幅、Android 执行通道分组、确认与通知、手动命令与授权引导。
class ExecutionSettingsPage extends ConsumerStatefulWidget {
  const ExecutionSettingsPage({super.key});
  @override
  ConsumerState<ExecutionSettingsPage> createState() =>
      _ExecutionSettingsPageState();
}

class _ExecutionSettingsPageState extends ConsumerState<ExecutionSettingsPage>
    with WidgetsBindingObserver {
  bool _busy = false;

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
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_busy) {
      unawaited(ref.read(executionSetupControllerProvider.notifier).load());
      unawaited(ref.read(commandChannelsControllerProvider.notifier).refresh());
    }
  }

  Future<void> _action(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '执行设置操作失败。'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _showAccessibilityGuide() async {
    final open = await showAppOptionSheet<bool>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => const _AccessibilityGuideSheet(),
    );
    if (open == true && mounted) {
      await _action(
        () => ref
            .read(executionSetupControllerProvider.notifier)
            .openPermission(PermissionScreen.accessibility),
      );
    }
  }

  Future<void> _showAddStorageMountSheet(ExecutionSetupState setupState) async {
    final sharedRoot =
        setupState.capabilities.value?.sharedStorageRoot ??
        defaultSharedStorageRoot;
    final mountedPaths = {for (final m in setupState.storageMounts) m.path};
    final presets = [
      (label: '全部内部存储', path: sharedRoot),
      (label: '下载（Download）', path: '$sharedRoot/Download'),
      (label: '文档（Documents）', path: '$sharedRoot/Documents'),
      (label: '图片（Pictures）', path: '$sharedRoot/Pictures'),
    ];
    final customController = TextEditingController();
    String? inlineError;

    try {
      await showAppOptionSheet<void>(
        context: context,
        backgroundColor: Colors.transparent,
        builder: (sheetContext) => StatefulBuilder(
          builder: (sheetContext, setSheetState) {
            Future<void> addPath(String raw) async {
              try {
                await ref
                    .read(executionSetupControllerProvider.notifier)
                    .addStorageMount(raw);
                if (sheetContext.mounted) Navigator.of(sheetContext).pop();
              } catch (error) {
                if (!sheetContext.mounted) return;
                setSheetState(() {
                  inlineError = error is Failure ? error.userMessage : '添加目录失败';
                });
              }
            }

            return AppSheet(
              title: '添加手机挂载目录',
              subtitle: '文件工具与 Ubuntu shell 将使用与手机相同的真实路径',
              scrollableChild: false,
              fitContent: true,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  QiaoyueGroupedCard(
                    children: [
                      for (final preset in presets)
                        QiaoyueSettingsRow(
                          icon: QiaoyueIcons.folder,
                          title: preset.label,
                          subtitle: preset.path,
                          showChevron: !mountedPaths.contains(preset.path),
                          trailing: mountedPaths.contains(preset.path)
                              ? const QiaoyueStatusPill(
                                  label: '已挂载',
                                  tone: QiaoyuePillTone.ready,
                                )
                              : null,
                          onTap: mountedPaths.contains(preset.path)
                              ? null
                              : () => unawaited(addPath(preset.path)),
                        ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  const QiaoyueFieldLabel('自定义目录路径'),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: TextField(
                          controller: customController,
                          autocorrect: false,
                          style: QiaoyueTypography.mono(
                            fontSize: 13,
                            height: 18,
                            color: sheetContext.qy.ink,
                          ),
                          decoration: InputDecoration(
                            hintText: '$sharedRoot/MyFolder',
                          ),
                          onSubmitted: (value) {
                            if (value.trim().isNotEmpty) {
                              unawaited(addPath(value));
                            }
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        style: AppControlStyle.inkPrimary(sheetContext),
                        onPressed: () {
                          if (customController.text.trim().isNotEmpty) {
                            unawaited(addPath(customController.text));
                          }
                        },
                        child: const Text('添加'),
                      ),
                    ],
                  ),
                  if (inlineError != null) ...[
                    const SizedBox(height: 8),
                    QiaoyueFieldError(inlineError!),
                  ],
                ],
              ),
            );
          },
        ),
      );
    } finally {
      customController.dispose();
    }
  }

  Future<void> _showManageStorageMountSheet(StorageMount mount) async {
    await showAppOptionSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        var writable = mount.writable;
        return StatefulBuilder(
          builder: (sheetContext, setSheetState) => AppSheet(
            title: '管理挂载目录',
            subtitle: mount.path,
            scrollableChild: false,
            fitContent: true,
            child: QiaoyueGroupedCard(
              children: [
                QiaoyueSettingsRow(
                  icon: QiaoyueIcons.fileWrite,
                  title: '允许文件工具写入',
                  subtitle: writable
                      ? '可读取和写入（审批模式下写入仍会弹窗确认）'
                      : '只读保护，禁止文件工具写入或编辑',
                  showChevron: false,
                  trailing: AppElasticSwitch(
                    value: writable,
                    onChanged: (next) {
                      setSheetState(() => writable = next);
                      unawaited(
                        _action(
                          () => ref
                              .read(executionSetupControllerProvider.notifier)
                              .setStorageMountWritable(mount.path, next),
                        ),
                      );
                    },
                  ),
                ),
                QiaoyueSettingsRow(
                  icon: QiaoyueIcons.remove,
                  title: '移除挂载',
                  subtitle: '仅解除挂载映射，不会删除手机中的任何文件',
                  danger: true,
                  showChevron: false,
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    unawaited(
                      _action(
                        () => ref
                            .read(executionSetupControllerProvider.notifier)
                            .removeStorageMount(mount.path),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _showShizukuSheet(CommandChannelsState state) async {
    final status = state.statuses
        .where((s) => s.channel == 'shizuku')
        .firstOrNull;
    final actions = commandChannelActions(status?.state);
    final controller = ref.read(commandChannelsControllerProvider.notifier);

    await showAppOptionSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => AppSheet(
        title: 'Shizuku 执行通道',
        subtitle: status?.message ?? '管理 Shizuku 连接与授权状态',
        scrollableChild: false,
        fitContent: true,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            QiaoyueGroupedCard(
              children: [
                QiaoyueSettingsRow(
                  icon: QiaoyueIcons.phone,
                  title: '启用 Shizuku 通道',
                  subtitle: state.settings.root
                      ? '已开启 Root 模式，当前优先使用 Root'
                      : '用于主屏操作、独立虚拟屏与 Android 命令',
                  showChevron: false,
                  trailing: AppElasticSwitch(
                    value: state.settings.enabled(ExecutionChannel.shizuku),
                    onChanged: state.busy || state.settings.root
                        ? null
                        : (enabled) {
                            Navigator.of(sheetContext).pop();
                            unawaited(
                              _action(
                                () => controller.setShizukuEnabled(enabled),
                              ),
                            );
                          },
                  ),
                ),
                for (final act in actions)
                  QiaoyueSettingsRow(
                    icon: switch (act) {
                      CommandChannelAction.open =>
                        status?.state == 'notInstalled'
                            ? QiaoyueIcons.download
                            : QiaoyueIcons.externalOpen,
                      CommandChannelAction.authorize => QiaoyueIcons.key,
                      CommandChannelAction.initialize => QiaoyueIcons.link,
                      CommandChannelAction.retry => QiaoyueIcons.retry,
                    },
                    title: switch (act) {
                      CommandChannelAction.open =>
                        status?.state == 'notInstalled'
                            ? '下载 Shizuku'
                            : '打开 Shizuku 应用',
                      CommandChannelAction.authorize => '请求 Shizuku 授权',
                      CommandChannelAction.initialize => '连接 Shizuku 服务',
                      CommandChannelAction.retry => '重新检查状态',
                    },
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      unawaited(
                        _action(() async {
                          switch (act) {
                            case CommandChannelAction.open:
                              await controller.open('shizuku');
                            case CommandChannelAction.authorize:
                              await controller.authorize('shizuku');
                            case CommandChannelAction.initialize:
                              await controller.initialize('shizuku');
                            case CommandChannelAction.retry:
                              await controller.refresh();
                          }
                        }),
                      );
                    },
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final data = ref.watch(executionSetupControllerProvider);
    final controller = ref.read(executionSetupControllerProvider.notifier);
    final cmdAsync = ref.watch(commandChannelsControllerProvider);
    final rules =
        ref.watch(toolPermissionRulesControllerProvider).value ?? const [];
    final isAndroid =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

    return PopScope(
      canPop: !_busy,
      child: AppScaffold(
        title: '执行与权限',
        body: data.when(
          loading: () => const Center(child: AppLoadingIndicator()),
          error: (error, _) => Center(
            child: _LoadError(
              error: error,
              fallback: '读取执行设置失败',
              onRetry: controller.load,
            ),
          ),
          data: (value) {
            final capabilities = value.capabilities.value;
            final accessibilityGranted = capabilities?.accessibilityConnected;

            final cmdState = cmdAsync.value;
            final shizukuStatus = cmdState?.statuses
                .where((s) => s.channel == 'shizuku')
                .firstOrNull;
            final shizukuReady =
                (cmdState?.settings.shizuku ?? false) &&
                shizukuStatus?.state == 'ready';
            final rootEnabled = cmdState?.settings.root ?? false;
            final hasRoot =
                rootEnabled || (capabilities?.rootAvailable ?? false);
            final hasShizuku =
                shizukuReady || (capabilities?.shizukuAvailable ?? false);
            final hasPrivileged = hasRoot || hasShizuku;

            final (
              shizukuLabel,
              shizukuTone,
            ) = cmdAsync.isLoading && cmdState == null
                ? ('读取中…', QiaoyuePillTone.neutral)
                : rootEnabled && shizukuStatus?.state == 'ready'
                ? ('由 Root 接管', QiaoyuePillTone.neutral)
                : shizukuReady
                ? ('已启用', QiaoyuePillTone.ready)
                : shizukuStatus?.state == 'ready'
                ? ('未启用', QiaoyuePillTone.warning)
                : shizukuStatus?.state == 'permissionRequired'
                ? ('未授权', QiaoyuePillTone.warning)
                : ('未连接', QiaoyuePillTone.neutral);

            final shizukuSubtitle =
                rootEnabled && shizukuStatus?.state == 'ready'
                ? '已授权，当前优先 Root'
                : shizukuReady
                ? null
                : shizukuStatus?.state == 'ready'
                ? '已授权，点击开启'
                : shizukuStatus?.message;

            final (a11yLabel, a11yTone) = value.capabilities.when(
              loading: () => ('读取中…', QiaoyuePillTone.neutral),
              error: (_, _) => ('读取失败', QiaoyuePillTone.warning),
              data: (caps) => caps.accessibilityConnected
                  ? ('已授权', QiaoyuePillTone.ready)
                  : hasPrivileged
                  ? ('可选', QiaoyuePillTone.neutral)
                  : ('未授权', QiaoyuePillTone.warning),
            );

            final overlayAllowed = capabilities?.overlayAllowed;
            final (overlayLabel, overlayTone) = value.capabilities.when(
              loading: () => ('读取中…', QiaoyuePillTone.neutral),
              error: (_, _) => ('读取失败', QiaoyuePillTone.warning),
              data: (caps) => caps.accessibilityConnected
                  ? ('已就绪', QiaoyuePillTone.ready)
                  : caps.overlayAllowed
                  ? ('已授权', QiaoyuePillTone.ready)
                  : hasPrivileged
                  ? ('未授权', QiaoyuePillTone.warning)
                  : ('可选', QiaoyuePillTone.neutral),
            );

            final overlaySubtitle = accessibilityGranted == true
                ? '通过无障碍免权限展示'
                : overlayAllowed == true
                ? null
                : hasPrivileged
                ? '点此开启「显示在其他应用的上层」'
                : '主屏任务悬浮窗权限';

            final storageGranted = capabilities?.storageAccessGranted;
            final (storageLabel, storageTone) = value.capabilities.when(
              loading: () => ('读取中…', QiaoyuePillTone.neutral),
              error: (_, _) => ('读取失败', QiaoyuePillTone.warning),
              data: (caps) => caps.storageAccessGranted
                  ? ('已授权', QiaoyuePillTone.ready)
                  : ('未授权', QiaoyuePillTone.warning),
            );

            final batteryIgnored = capabilities?.ignoringBatteryOptimizations;
            final (batteryLabel, batteryTone) = value.capabilities.when(
              loading: () => ('读取中…', QiaoyuePillTone.neutral),
              error: (_, _) => ('读取失败', QiaoyuePillTone.warning),
              data: (caps) => caps.ignoringBatteryOptimizations
                  ? ('已放行', QiaoyuePillTone.ready)
                  : ('未放行', QiaoyuePillTone.warning),
            );

            final activeChannel =
                cmdState?.activeShellChannel ?? ExecutionChannel.app;
            final activeChannelText = switch (activeChannel) {
              ExecutionChannel.root => 'Root · UID 0',
              ExecutionChannel.shizuku =>
                cmdState?.shizukuUid == null
                    ? 'Shizuku'
                    : 'Shizuku · UID ${cmdState!.shizukuUid}',
              _ => 'Android · 应用权限（默认兜底）',
            };

            return settingsListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              children: [
                if (accessibilityGranted == false && !hasPrivileged) ...[
                  QiaoyueStatusBanner(
                    icon: QiaoyueIcons.error,
                    title: '尚未开启应用操作权限',
                    message: '启用 Root、Shizuku 或无障碍服务中任意一项即可自动操作应用。',
                    tone: QiaoyuePillTone.warning,
                    action: FilledButton(
                      style: AppControlStyle.inkPrimary(context, compact: true),
                      onPressed: _busy ? null : _showAccessibilityGuide,
                      child: const Text('授权无障碍'),
                    ),
                  ),
                  const SizedBox(height: 20),
                ],
                if (isAndroid && batteryIgnored == false) ...[
                  QiaoyueStatusBanner(
                    key: const ValueKey('battery-optimization-banner'),
                    icon: QiaoyueIcons.battery,
                    title: '建议开启后台无限制运行',
                    message: '未加入电池优化白名单时，切到后台操作其他应用可能被系统冻结网络并导致 AI 请求超时。',
                    tone: QiaoyuePillTone.warning,
                    action: FilledButton(
                      style: AppControlStyle.inkPrimary(context, compact: true),
                      onPressed: _busy
                          ? null
                          : () => _action(
                              () => controller.openPermission(
                                PermissionScreen.batteryOptimization,
                              ),
                            ),
                      child: const Text('去设置'),
                    ),
                  ),
                  const SizedBox(height: 20),
                ],
                if (value.capabilities.error case final error?) ...[
                  QiaoyueStatusBanner(
                    key: const ValueKey('capabilities-error'),
                    icon: QiaoyueIcons.error,
                    title: '读取权限状态失败',
                    message: error is Failure
                        ? error.userMessage
                        : '暂无法读取系统权限状态',
                    tone: QiaoyuePillTone.warning,
                    action: TextButton(
                      onPressed: _busy ? null : controller.loadCapabilities,
                      style: TextButton.styleFrom(foregroundColor: qy.err),
                      child: const Text('重试'),
                    ),
                  ),
                  const SizedBox(height: 20),
                ],
                const QiaoyueSectionHeader(title: 'Android 执行通道'),
                const SizedBox(height: 8),
                QiaoyueGroupedCard(
                  children: [
                    QiaoyueSettingsRow(
                      icon: QiaoyueIcons.phone,
                      title: 'Shizuku',
                      subtitle: shizukuSubtitle,
                      showChevron: false,
                      trailing: QiaoyueStatusPill(
                        label: shizukuLabel,
                        tone: shizukuTone,
                        showDot: shizukuTone != QiaoyuePillTone.neutral,
                      ),
                      onTap: _busy || cmdState == null
                          ? null
                          : () => _showShizukuSheet(cmdState),
                    ),
                    QiaoyueSettingsRow(
                      icon: QiaoyueIcons.accessibility,
                      title: '无障碍服务',
                      subtitle: hasPrivileged && accessibilityGranted != true
                          ? '当前由 ${hasRoot ? 'Root' : 'Shizuku'} 接管'
                          : accessibilityGranted == true
                          ? null
                          : '主屏控件识别与操作',
                      showChevron: false,
                      trailing: Semantics(
                        key: const ValueKey('accessibility-permission-status'),
                        liveRegion: true,
                        child: QiaoyueStatusPill(
                          label: a11yLabel,
                          tone: a11yTone,
                          showDot: a11yTone != QiaoyuePillTone.neutral,
                        ),
                      ),
                      onTap: _busy
                          ? null
                          : () {
                              if (accessibilityGranted == true) {
                                unawaited(
                                  _action(
                                    () => controller.openPermission(
                                      PermissionScreen.accessibility,
                                    ),
                                  ),
                                );
                              } else {
                                unawaited(_showAccessibilityGuide());
                              }
                            },
                    ),
                    if (isAndroid)
                      QiaoyueSettingsRow(
                        icon: QiaoyueIcons.floatingCard,
                        title: '悬浮任务窗',
                        subtitle: overlaySubtitle,
                        showChevron: false,
                        trailing: Semantics(
                          key: const ValueKey('overlay-permission-status'),
                          liveRegion: true,
                          child: QiaoyueStatusPill(
                            label: overlayLabel,
                            tone: overlayTone,
                            showDot: overlayTone != QiaoyuePillTone.neutral,
                          ),
                        ),
                        onTap: _busy
                            ? null
                            : () => _action(
                                () => controller.openPermission(
                                  PermissionScreen.overlay,
                                ),
                              ),
                      ),
                    QiaoyueSettingsRow(
                      icon: QiaoyueIcons.root,
                      title: 'Root 模式',
                      subtitle: isAndroid
                          ? (rootEnabled
                                ? 'UID 0 接管操作、命令与 chroot'
                                : '优先于 Shizuku 与无障碍')
                          : '仅 Android Root 设备可用',
                      showChevron: false,
                      trailing: isAndroid
                          ? AppElasticSwitch(
                              value: rootEnabled,
                              onChanged:
                                  _busy || cmdState == null || cmdState.busy
                                  ? null
                                  : (enabled) => _action(
                                      () => ref
                                          .read(
                                            commandChannelsControllerProvider
                                                .notifier,
                                          )
                                          .setRootEnabled(enabled),
                                    ),
                            )
                          : const QiaoyueStatusPill(
                              label: '不可用',
                              tone: QiaoyuePillTone.neutral,
                              showDot: false,
                            ),
                    ),
                  ],
                ),
                if (cmdState?.error case final cmdError?) ...[
                  const SizedBox(height: 8),
                  Semantics(
                    liveRegion: true,
                    child: QiaoyueFieldError(cmdError),
                  ),
                ],
                if (isAndroid) ...[
                  const SizedBox(height: 20),
                  const QiaoyueSectionHeader(title: '手机文件访问'),
                  const SizedBox(height: 8),
                  QiaoyueGroupedCard(
                    children: [
                      QiaoyueSettingsRow(
                        icon: QiaoyueIcons.storage,
                        title: '所有文件访问权限',
                        subtitle: storageGranted == true
                            ? '${capabilities?.sharedStorageRoot ?? defaultSharedStorageRoot}（/sdcard）'
                            : '挂载手机共享存储',
                        showChevron: false,
                        trailing: QiaoyueStatusPill(
                          label: storageLabel,
                          tone: storageTone,
                          showDot: storageTone != QiaoyuePillTone.neutral,
                        ),
                        onTap: _busy
                            ? null
                            : () => _action(
                                () => controller.openPermission(
                                  PermissionScreen.allFilesAccess,
                                ),
                              ),
                      ),
                      if (capabilities?.sharedExchangeDirectory
                          case final exchangeDir?)
                        QiaoyueSettingsRow(
                          icon: QiaoyueIcons.folderSync,
                          title: '跨端公共交换目录（\$PHASE_SHARED）',
                          subtitle: exchangeDir,
                          showChevron: false,
                          trailing: const QiaoyueStatusPill(
                            label: '自动挂载',
                            tone: QiaoyuePillTone.ready,
                            showDot: false,
                          ),
                        ),
                      for (final mount in value.storageMounts)
                        QiaoyueSettingsRow(
                          icon: QiaoyueIcons.folder,
                          title: mount.path,
                          trailing: QiaoyueStatusPill(
                            label: mount.writable ? '可读写' : '只读',
                            tone: mount.writable
                                ? QiaoyuePillTone.ready
                                : QiaoyuePillTone.neutral,
                            showDot: false,
                          ),
                          onTap: _busy
                              ? null
                              : () => _showManageStorageMountSheet(mount),
                        ),
                      QiaoyueSettingsRow(
                        icon: QiaoyueIcons.folderPlus,
                        title: '添加手机目录',
                        subtitle: value.storageMounts.isEmpty
                            ? null
                            : '已挂载 ${value.storageMounts.length} 个目录',
                        onTap: _busy
                            ? null
                            : () => _showAddStorageMountSheet(value),
                      ),
                    ],
                  ),
                ],
                if (isAndroid) ...[
                  const SizedBox(height: 20),
                  const QiaoyueSectionHeader(title: '后台保活'),
                  const SizedBox(height: 8),
                  QiaoyueGroupedCard(
                    children: [
                      QiaoyueSettingsRow(
                        icon: QiaoyueIcons.battery,
                        title: '电池优化白名单（无限制）',
                        subtitle: batteryIgnored == true
                            ? null
                            : '选择「无限制」避免后台断网',
                        showChevron: false,
                        trailing: Semantics(
                          key: const ValueKey('battery-optimization-status'),
                          liveRegion: true,
                          child: QiaoyueStatusPill(
                            label: batteryLabel,
                            tone: batteryTone,
                            showDot: batteryTone != QiaoyuePillTone.neutral,
                          ),
                        ),
                        onTap: _busy
                            ? null
                            : () => _action(
                                () => controller.openPermission(
                                  PermissionScreen.batteryOptimization,
                                ),
                              ),
                      ),
                      QiaoyueSettingsRow(
                        icon: QiaoyueIcons.autostart,
                        title: '后台自启动与保活设置',
                        subtitle: '开启自启动并锁定后台',
                        onTap: _busy
                            ? null
                            : () => _action(
                                () => controller.openPermission(
                                  PermissionScreen.autoStart,
                                ),
                              ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 20),
                const QiaoyueSectionHeader(title: '确认与通知'),
                const SizedBox(height: 8),
                QiaoyueGroupedCard(
                  children: [
                    QiaoyueSettingsRow(
                      icon: QiaoyueIcons.toolRules,
                      title: '工具规则',
                      trailingText: rules.isEmpty
                          ? '默认'
                          : '${rules.length} 条自定义',
                      onTap: _busy
                          ? null
                          : () =>
                                context.push('/settings/execution/tool-rules'),
                    ),
                    QiaoyueSettingsRow(
                      icon: QiaoyueIcons.bell,
                      iconMotion: QiaoyueMotions.bell,
                      iconTrigger:
                          value.capabilities.value?.notificationsAllowed == true
                          ? true
                          : null,
                      title: '任务通知',
                      subtitle: '后台回复完成或失败时提醒',
                      showChevron: false,
                      trailing: value.capabilities.when(
                        loading: () => Semantics(
                          key: const ValueKey(
                            'notifications-permission-status',
                          ),
                          liveRegion: true,
                          child: const QiaoyueStatusPill(
                            label: '读取中…',
                            tone: QiaoyuePillTone.neutral,
                            showDot: false,
                          ),
                        ),
                        error: (_, _) => Semantics(
                          key: const ValueKey(
                            'notifications-permission-status',
                          ),
                          liveRegion: true,
                          child: const QiaoyueStatusPill(
                            label: '读取失败',
                            tone: QiaoyuePillTone.warning,
                          ),
                        ),
                        data: (caps) => Semantics(
                          key: const ValueKey(
                            'notifications-permission-status',
                          ),
                          liveRegion: true,
                          label: caps.notificationsAllowed ? '已授权' : '未授权',
                          child: AppElasticSwitch(
                            value: caps.notificationsAllowed,
                            onChanged: _busy
                                ? null
                                : (_) => _action(
                                    () => controller.openPermission(
                                      PermissionScreen.notifications,
                                    ),
                                  ),
                          ),
                        ),
                      ),
                      onTap: _busy
                          ? null
                          : () => _action(
                              () => controller.openPermission(
                                PermissionScreen.notifications,
                              ),
                            ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                const QiaoyueSectionHeader(title: '排查'),
                const SizedBox(height: 8),
                QiaoyueGroupedCard(
                  children: [
                    QiaoyueSettingsRow(
                      icon: QiaoyueIcons.commandBox,
                      title: '手动执行命令',
                      subtitle: '当前通道：$activeChannelText',
                      onTap: _busy
                          ? null
                          : () => showAppDialog<void>(
                              context: context,
                              barrierDismissible: false,
                              builder: (context) => RootCommandDialog(
                                driver: ref.read(commandChannelDriverProvider),
                                channel: activeChannel,
                                uid: cmdState?.shizukuUid,
                              ),
                            ),
                    ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// 巧月无障碍授权三步引导半屏卡（严格对应 Set-Permission-Flow.dc.html）。
class _AccessibilityGuideSheet extends StatelessWidget {
  const _AccessibilityGuideSheet();

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    const steps = [
      (title: '打开系统设置', desc: '跳转到 设置 › 无障碍 › 已下载的应用', active: true),
      (title: '找到「相月」，打开开关', desc: '系统会再确认一次，选择「允许」', active: false),
      (title: '回到相月', desc: '这里会自动重新检查，不需要手动刷新', active: false),
    ];

    return AppSheet(
      title: '授权无障碍服务',
      showClose: false,
      scrollableChild: false,
      fitContent: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '相月只在执行工具时读取当前屏幕上的控件，用来点击和输入，不会记录或上传屏幕内容。',
            style: TextStyle(fontSize: 14, height: 22 / 14, color: qy.ink2),
          ),
          const SizedBox(height: 16),
          for (var i = 0; i < steps.length; i++)
            _GuideStepRow(
              title: steps[i].title,
              desc: steps[i].desc,
              active: steps[i].active,
              isFirst: i == 0,
              isLast: i == steps.length - 1,
            ),
          const SizedBox(height: 18),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton(
                style: AppControlStyle.secondaryOutlined(context),
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('稍后'),
              ),
              FilledButton(
                style: AppControlStyle.inkPrimary(context),
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('打开系统设置'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _GuideStepRow extends StatefulWidget {
  const _GuideStepRow({
    required this.title,
    required this.desc,
    required this.active,
    required this.isFirst,
    required this.isLast,
  });

  final String title;
  final String desc;
  final bool active;
  final bool isFirst;
  final bool isLast;

  @override
  State<_GuideStepRow> createState() => _GuideStepRowState();
}

class _GuideStepRowState extends State<_GuideStepRow>
    with SingleTickerProviderStateMixin {
  AnimationController? _breathe;

  void _syncBreathe() {
    final animate =
        widget.active &&
        !AppMotion.reduce(context) &&
        TickerMode.valuesOf(context).enabled;
    if (animate) {
      _breathe ??= AnimationController(
        vsync: this,
        duration: AppMotion.haloBreathe,
      );
      if (!_breathe!.isAnimating) _breathe!.repeat(reverse: true);
    } else {
      _breathe?.stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncBreathe();
  }

  @override
  void didUpdateWidget(covariant _GuideStepRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) _syncBreathe();
  }

  @override
  void dispose() {
    _breathe?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return CustomPaint(
      painter: _GuideStepPainter(
        lineColor: qy.line,
        line2Color: qy.outline,
        surfaceColor: qy.surface,
        accentColor: qy.accent,
        haloColor: qy.halo,
        active: widget.active,
        connectTop: !widget.isFirst,
        connectBottom: !widget.isLast,
        breathe: _breathe,
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(30, 7, 0, 9),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.title,
              style: TextStyle(
                fontSize: 14,
                height: 22 / 14,
                fontWeight: widget.active ? FontWeight.w600 : FontWeight.w500,
                color: widget.active ? qy.ink : qy.ink2,
              ),
            ),
            Text(
              widget.desc,
              style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink2),
            ),
          ],
        ),
      ),
    );
  }
}

class _GuideStepPainter extends CustomPainter {
  const _GuideStepPainter({
    required this.lineColor,
    required this.line2Color,
    required this.surfaceColor,
    required this.accentColor,
    required this.haloColor,
    required this.active,
    required this.connectTop,
    required this.connectBottom,
    required this.breathe,
  }) : super(repaint: breathe);

  final Color lineColor;
  final Color line2Color;
  final Color surfaceColor;
  final Color accentColor;
  final Color haloColor;
  final bool active;
  final bool connectTop;
  final bool connectBottom;
  final Animation<double>? breathe;

  @override
  void paint(Canvas canvas, Size size) {
    const cx = 10.0;
    const cy = 18.0;
    final linePaint = Paint()
      ..color = lineColor
      ..strokeWidth = 2;

    if (connectTop) {
      canvas.drawLine(const Offset(cx, 0), const Offset(cx, cy), linePaint);
    }
    if (connectBottom) {
      canvas.drawLine(const Offset(cx, cy), Offset(cx, size.height), linePaint);
    }

    if (active) {
      final pulse = breathe == null
          ? 0.5
          : Curves.easeInOut.transform(breathe!.value);
      final haloHalf = 9.0 + pulse * 2.5;
      canvas.save();
      canvas.translate(cx, cy);
      canvas.rotate(0.78539816339); // 45 deg
      final haloRect = RRect.fromRectAndRadius(
        Rect.fromLTWH(-haloHalf, -haloHalf, haloHalf * 2, haloHalf * 2),
        const Radius.circular(5),
      );
      canvas.drawRRect(
        haloRect,
        Paint()..color = haloColor.withValues(alpha: 0.72 + pulse * 0.28),
      );
      final innerRect = RRect.fromRectAndRadius(
        const Rect.fromLTWH(-6, -6, 12, 12),
        const Radius.circular(3),
      );
      canvas.drawRRect(innerRect, Paint()..color = accentColor);
      canvas.restore();
    } else {
      canvas.drawCircle(const Offset(cx, cy), 5, Paint()..color = surfaceColor);
      canvas.drawCircle(
        const Offset(cx, cy),
        5,
        Paint()
          ..color = line2Color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
    }
  }

  @override
  bool shouldRepaint(_GuideStepPainter oldDelegate) =>
      active != oldDelegate.active ||
      connectTop != oldDelegate.connectTop ||
      connectBottom != oldDelegate.connectBottom ||
      accentColor != oldDelegate.accentColor ||
      haloColor != oldDelegate.haloColor ||
      breathe != oldDelegate.breathe;
}

class _LoadError extends StatelessWidget {
  const _LoadError({
    required this.error,
    required this.fallback,
    required this.onRetry,
  });

  final Object error;
  final String fallback;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(error is Failure ? (error as Failure).userMessage : fallback),
        const SizedBox(height: 8),
        TextButton(onPressed: onRetry, child: const Text('重试')),
      ],
    ),
  );
}
