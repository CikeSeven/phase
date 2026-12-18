import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../core/widgets/settings_list_motion.dart';
import '../../../core/widgets/app_elastic_switch.dart';
import '../../../core/widgets/app_icon_badge.dart';
import '../../../core/widgets/app_linear_progress_indicator.dart';
import '../../../core/widgets/app_scaffold.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/memory_entry.dart';
import '../../../data/models/personalization.dart';
import '../../../data/models/workspace.dart';
import '../../../data/repositories/memory_repository.dart';
import '../../../data/repositories/personalization_repository.dart';
import '../../../data/repositories/ssh_profile_repository.dart';
import '../commands/command_channels_controller.dart';
import '../commands/command_channels_section.dart';
import 'dependency_controller.dart';
import 'dependency_profiles.dart';
import 'installation_progress.dart';
import 'linux_installer.dart';
import 'ubuntu_icon.dart';
import 'workspace_controller.dart';
import '../../core/widgets/icons/icons.dart';

/// 巧月环境设置页（严格对应 Set-Workspace.dc.html 与 Set-Workspace-Install.dc.html）。
class WorkspacesPage extends ConsumerStatefulWidget {
  const WorkspacesPage({super.key});
  @override
  ConsumerState<WorkspacesPage> createState() => _WorkspacesPageState();
}

class _WorkspacesPageState extends ConsumerState<WorkspacesPage> {
  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final platform = ref.watch(linuxPlatformInfoProvider);
    final environment = ref.watch(runtimeEnvironmentProvider);
    final replacesEnvironment = environment.value?.rootPath != null;
    final operation = ref.watch(environmentControllerProvider);
    final dependencies = ref.watch(dependencyControllerProvider);
    final updates = ref.watch(runtimeUpdatesControllerProvider);
    final installingDependencies =
        operation.busy && operation.phase == EnvironmentPhase.ready;
    final dependencyRecords =
        environment.value?.installedDependencies ??
        const <String, InstalledDependency>{};
    final baseDependenciesInstalled = DependencyProfile.base.every(
      (profile) => dependencyRecords.containsKey(profile.id),
    );
    final upgradableBase = updates.upgradableBaseProfiles(dependencyRecords);
    final installedBundles = DependencyBundle.optionalBundles
        .where((b) => b.isInstalled(dependencyRecords))
        .length;
    final totalBundles = DependencyBundle.optionalBundles.length;
    final String packagesSubtitle;
    if (!baseDependenciesInstalled) {
      packagesSubtitle = '核心环境需要修复';
    } else if (upgradableBase.isNotEmpty) {
      packagesSubtitle = '有 ${upgradableBase.length} 项核心工具可更新';
    } else if (installedBundles == totalBundles) {
      packagesSubtitle = '已安装全部 $totalBundles 组可选扩展包';
    } else {
      packagesSubtitle = '已安装 $installedBundles / $totalBundles 组可选扩展包';
    }
    final needsRepair = !baseDependenciesInstalled;
    final envReady = environment.value?.ready == true;
    final VoidCallback? onInstallEnvironment =
        environment.hasValue &&
            !operation.busy &&
            !dependencies.busy &&
            platform.value?.available == true
        ? () => _confirmEnvironmentInstall(
            replacesEnvironment: replacesEnvironment,
          )
        : null;
    final isBusy = operation.busy || dependencies.busy;
    final progress =
        !dependencies.busy && operation.busy && (operation.total ?? 0) > 0
        ? (operation.bytes / operation.total!).clamp(0.0, 1.0)
        : null;

    final (pillLabel, pillTone) = operation.busy
        ? (operation.uninstalling ? '卸载中' : '安装中', QiaoyuePillTone.progress)
        : dependencies.busy
        ? ('配置中', QiaoyuePillTone.progress)
        : !replacesEnvironment
        ? ('未安装', QiaoyuePillTone.neutral)
        : !envReady
        ? ('未就绪', QiaoyuePillTone.warning)
        : needsRepair
        ? ('待修复', QiaoyuePillTone.warning)
        : ('已就绪', QiaoyuePillTone.ready);

    final isAndroid =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    final rootEnabled =
        ref.watch(commandChannelsControllerProvider).value?.settings.root ??
        false;
    final rootChrootEnabled = ref.watch(ubuntuRootChrootProvider);
    final usingRootChroot = isAndroid && rootEnabled && rootChrootEnabled;

    final heroSubtitle = operation.busy
        ? (operation.uninstalling
              ? 'ARM64 · 正在卸载 Ubuntu 环境'
              : 'ARM64 · 第 ${_installPhases.indexOf(operation.phase).clamp(0, _installPhases.length - 1) + 1} 步，共 ${_installPhases.length} 步')
        : dependencies.busy
        ? 'ARM64 · 正在配置开发依赖'
        : envReady
        ? (usingRootChroot
              ? 'ARM64 · Root 原生 chroot（su）'
              : 'ARM64 · PRoot（应用身份运行）')
        : 'ARM64 · Ubuntu ${UbuntuImage.revision} 命令行工作区';

    void onCancel() {
      if (operation.busy) {
        ref.read(environmentControllerProvider.notifier).cancel();
      } else {
        ref.read(dependencyControllerProvider.notifier).cancel();
      }
    }

    return AppScaffold(
      title: '环境设置',
      body: settingsListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: qy.surface,
              borderRadius: AppRadius.cardAll,
              border: Border.all(color: qy.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: qy.code,
                        borderRadius: AppRadius.innerAll,
                      ),
                      alignment: Alignment.center,
                      child: const UbuntuIcon(),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Ubuntu 24.04',
                            style: QiaoyueTypography.serif(
                              fontSize: 17,
                              height: 24,
                              fontWeight: FontWeight.w600,
                              color: qy.ink,
                            ),
                          ),
                          Text(
                            heroSubtitle,
                            style: TextStyle(
                              fontSize: 13,
                              height: 18 / 13,
                              color: qy.ink2,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    QiaoyueStatusPill(
                      label: pillLabel,
                      tone: pillTone,
                      showDot: pillTone != QiaoyuePillTone.neutral,
                    ),
                  ],
                ),
                if (isBusy) ...[
                  const SizedBox(height: 12),
                  AppLinearProgressIndicator(
                    value: progress,
                    height: 6,
                    color: qy.accent,
                    semanticsLabel: '环境操作进度',
                  ),
                  if (progress != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      '已写入 ${(operation.bytes / 1048576).toStringAsFixed(1)} / '
                      '${(operation.total! / 1048576).toStringAsFixed(1)} MiB',
                      style: TextStyle(
                        fontSize: 12,
                        color: qy.ink2,
                        fontFeatures: QiaoyueTypography.tabularFeatures,
                      ),
                    ),
                  ] else if (operation.bytes > 0) ...[
                    const SizedBox(height: 6),
                    Text(
                      '已写入 ${(operation.bytes / 1048576).toStringAsFixed(1)} MiB',
                      style: TextStyle(
                        fontSize: 12,
                        color: qy.ink2,
                        fontFeatures: QiaoyueTypography.tabularFeatures,
                      ),
                    ),
                  ],
                ],
                if (platform.value?.available == false) ...[
                  const SizedBox(height: 12),
                  const QiaoyueStatusBanner(
                    icon: QiaoyueIcons.error,
                    title: '此设备不支持 Ubuntu 环境',
                    message: '目前仅支持 ARM64 架构设备。',
                    tone: QiaoyuePillTone.warning,
                  ),
                ],
                if (!isBusy)
                  environment.when(
                    data: (value) {
                      final status = [
                        if (replacesEnvironment &&
                            value.phase != EnvironmentPhase.ready)
                          _phase(value.phase),
                        ?value.error,
                      ].join('\n');
                      if (status.isEmpty) return const SizedBox.shrink();
                      return Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: QiaoyueFieldError(status),
                      );
                    },
                    loading: () => Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(
                        '正在读取环境状态…',
                        style: TextStyle(fontSize: 13, color: qy.ink2),
                      ),
                    ),
                    error: (error, _) => Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: QiaoyueFieldError(
                        error is Failure ? error.userMessage : '环境状态读取失败',
                      ),
                    ),
                  ),
                if (dependencies.error != null) ...[
                  const SizedBox(height: 10),
                  QiaoyueFieldError(dependencies.error!),
                ],
                if (operation.error != null) ...[
                  const SizedBox(height: 10),
                  QiaoyueFieldError(operation.error!),
                ],
                if (!isBusy && !replacesEnvironment) ...[
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      style: AppControlStyle.inkPrimary(context),
                      onPressed: onInstallEnvironment,
                      icon: const QiaoyueIcon(QiaoyueIcons.install, size: 18),
                      label: const Text('安装'),
                    ),
                  ),
                ] else if (!isBusy && replacesEnvironment && !envReady) ...[
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      style: AppControlStyle.inkPrimary(context),
                      onPressed: onInstallEnvironment,
                      icon: const QiaoyueIcon(QiaoyueIcons.retry, size: 17),
                      label: const Text('重试安装 Ubuntu'),
                    ),
                  ),
                ] else if (!isBusy && envReady) ...[
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      key: const ValueKey('workspaces-open-terminal'),
                      style: AppControlStyle.secondaryOutlined(context),
                      onPressed: () =>
                          context.push('/settings/workspaces/terminal'),
                      icon: const QiaoyueIcon(QiaoyueIcons.terminal, size: 17),
                      label: const Text('打开终端'),
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (dependencies.busy || installingDependencies) ...[
            const SizedBox(height: 20),
            const QiaoyueSectionHeader(title: '安装步骤'),
            const SizedBox(height: 10),
            InstallationProgress(
              title: dependencies.title,
              steps: [for (final step in DependencyStep.values) step.label],
              current: (dependencies.step ?? DependencyStep.repairing).index,
              description:
                  (dependencies.step ?? DependencyStep.repairing).description,
              lines: dependencies.logTail,
              startedAt: dependencies.stepStartedAt,
              updatedAt: dependencies.lastOutputAt,
              running: dependencies.busy,
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                style: AppControlStyle.secondaryOutlined(context),
                onPressed: onCancel,
                child: const Text('取消安装'),
              ),
            ),
          ] else if (operation.busy) ...[
            const SizedBox(height: 20),
            const QiaoyueSectionHeader(title: '安装步骤'),
            const SizedBox(height: 10),
            if (operation.uninstalling)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Text(
                  '正在卸载环境…',
                  style: TextStyle(fontSize: 14, color: qy.ink2),
                ),
              )
            else ...[
              InstallationProgress(
                title: '基础环境',
                steps: [for (final phase in _installPhases) _phase(phase)],
                current: _installPhases
                    .indexOf(operation.phase)
                    .clamp(0, _installPhases.length - 1),
                description: switch (operation.phase) {
                  null => '检查设备支持与可用空间',
                  EnvironmentPhase.downloading => '从 Ubuntu 下载固定版本镜像',
                  EnvironmentPhase.verifying => '校验 SHA-256，确认镜像完整性',
                  EnvironmentPhase.extracting => '展开归档、写入文件并设置权限',
                  EnvironmentPhase.configuring => '选择软件源并配置 DNS 与 Ubuntu 软件包来源',
                  _ => '启动 Ubuntu shell，检查文件读写与进程退出码',
                },
                detail: progress != null
                    ? '${(progress * 100).floor()}% · ${(operation.bytes / 1048576).toStringAsFixed(1)} / ${(operation.total! / 1048576).toStringAsFixed(1)} MiB'
                    : operation.bytes > 0
                    ? '已写入 ${(operation.bytes / 1048576).toStringAsFixed(1)} MiB'
                    : null,
                startedAt: operation.phaseStartedAt,
                updatedAt: operation.lastProgressAt,
              ),
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Text(
                  '安装期间保持网络连接；取消后已下载的镜像会删除，下次重新下载。',
                  style: TextStyle(
                    fontSize: 12,
                    height: 18 / 12,
                    color: qy.ink2,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton(
                  style: AppControlStyle.secondaryOutlined(context),
                  onPressed: onCancel,
                  child: const Text('取消安装'),
                ),
              ),
            ],
          ] else if (dependencies.failed && dependencies.step != null) ...[
            const SizedBox(height: 20),
            const QiaoyueSectionHeader(title: '最近一次依赖安装'),
            const SizedBox(height: 10),
            InstallationProgress(
              title: dependencies.title,
              steps: [for (final step in DependencyStep.values) step.label],
              current: dependencies.step!.index,
              description: dependencies.step!.description,
              lines: dependencies.logTail,
              startedAt: dependencies.stepStartedAt,
              updatedAt: dependencies.lastOutputAt,
              running: false,
            ),
          ],
          if (envReady && !isBusy) ...[
            if (isAndroid) ...[
              const SizedBox(height: 20),
              const QiaoyueSectionHeader(title: '运行引擎'),
              const SizedBox(height: 8),
              QiaoyueGroupedCard(
                children: [
                  QiaoyueSettingsRow(
                    icon: QiaoyueIcons.cpu,
                    title: '使用 Root 原生模式（su + chroot）',
                    subtitle: !rootEnabled
                        ? '需先开启 Root 模式'
                        : rootChrootEnabled
                        ? '当前：su + chroot'
                        : '当前：PRoot',
                    showChevron: !rootEnabled,
                    trailing: rootEnabled
                        ? AppElasticSwitch(
                            value: rootChrootEnabled,
                            onChanged: (next) async {
                              try {
                                await ref
                                    .read(ubuntuRootChrootProvider.notifier)
                                    .setEnabled(next);
                              } catch (error) {
                                if (!context.mounted) return;
                                ScaffoldMessenger.of(context).showSnackBar(
                                  buildAppSnackBar(
                                    content: Text(
                                      error is Failure
                                          ? error.userMessage
                                          : '切换 Ubuntu 运行引擎失败',
                                    ),
                                  ),
                                );
                              }
                            },
                          )
                        : null,
                    onTap: rootEnabled
                        ? null
                        : () => context.push('/settings/execution'),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 20),
            const QiaoyueSectionHeader(title: '核心工具'),
            const SizedBox(height: 8),
            QiaoyueGroupedCard(
              children: [
                for (final profile in DependencyProfile.base)
                  _coreToolRow(profile, dependencyRecords, updates),
              ],
            ),
            const SizedBox(height: 20),
            const QiaoyueSectionHeader(title: '扩展包'),
            const SizedBox(height: 8),
            QiaoyueGroupedCard(
              children: [
                QiaoyueSettingsRow(
                  icon: QiaoyueIcons.package,
                  title: '软件包管理',
                  subtitle: packagesSubtitle,
                  onTap: () => context.push('/settings/workspaces/packages'),
                ),
              ],
            ),
            const SizedBox(height: 20),
            const QiaoyueSectionHeader(title: '维护'),
            const SizedBox(height: 8),
            QiaoyueGroupedCard(
              children: [
                if (needsRepair)
                  QiaoyueSettingsRow(
                    icon: QiaoyueIcons.repair,
                    title: '修复环境',
                    subtitle: '重新配置上次没装完的软件包',
                    onTap: platform.value?.available == true
                        ? _repairEnvironment
                        : null,
                  ),
                QiaoyueSettingsRow(
                  icon: QiaoyueIcons.delete,
                  title: '卸载 Ubuntu',
                  subtitle: '保留会话和服务文件',
                  danger: true,
                  showChevron: false,
                  onTap: _confirmEnvironmentUninstall,
                ),
              ],
            ),
          ],
          const SizedBox(height: 20),
          const QiaoyueSectionHeader(title: '远程与文件互通'),
          const SizedBox(height: 8),
          _RemoteAndSafCard(isAndroid: isAndroid),
          const SizedBox(height: 20),
          const QiaoyueSectionHeader(title: '环境感知'),
          const SizedBox(height: 8),
          const _EnvironmentPerceptionCard(),
          const SizedBox(height: 20),
          const CommandChannelsSection(),
        ],
      ),
    );
  }

  Future<void> _confirmEnvironmentInstall({
    required bool replacesEnvironment,
  }) async {
    final allowed = await showAppDialog<bool>(
      context: context,
      builder: (context) => AppDialog(
        title: replacesEnvironment ? '重试安装 Ubuntu？' : '安装 Ubuntu？',
        icon: replacesEnvironment ? QiaoyueIcons.warning : null,
        tone: replacesEnvironment ? AppTone.error : AppTone.primary,
        content: Text(
          '安装 Ubuntu ${UbuntuImage.revision}，并自动安装 Python、uv / uvx、Node.js（最新 LTS）、Git 与 ripgrep，并按地区配置软件源镜像。'
          '基础环境需至少 605 MiB 可用空间，依赖安装另需空间。'
          '保留会话和服务文件；程序以相月应用身份运行。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: replacesEnvironment
                ? AppControlStyle.dangerPrimary(context, compact: true)
                : AppControlStyle.inkPrimary(context, compact: true),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('安装'),
          ),
        ],
      ),
    );
    if (allowed == true && mounted) {
      await ref.read(environmentControllerProvider.notifier).install();
    }
  }

  Future<void> _confirmEnvironmentUninstall() async {
    final allowed = await showAppDialog<bool>(
      context: context,
      builder: (context) => AppDialog(
        title: '卸载 Ubuntu 环境？',
        icon: QiaoyueIcons.delete,
        tone: AppTone.error,
        content: const Text(
          '保留会话和 MCP 服务文件；删除已安装软件及 /root 等其他 Ubuntu 内容。正在使用时不能卸载。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: AppControlStyle.dangerPrimary(context, compact: true),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('卸载'),
          ),
        ],
      ),
    );
    if (allowed == true && mounted) {
      await ref.read(environmentControllerProvider.notifier).uninstall();
    }
  }

  Future<void> _repairEnvironment() async {
    final environment = ref.read(runtimeEnvironmentProvider).value;
    if (ref.read(environmentControllerProvider).busy ||
        ref.read(dependencyControllerProvider).busy ||
        environment == null ||
        !environment.ready ||
        DependencyProfile.base.every(
          (profile) =>
              environment.installedDependencies.containsKey(profile.id),
        )) {
      return;
    }
    await ref.read(dependencyControllerProvider.notifier).install();
  }

  Widget _coreToolRow(
    DependencyProfile profile,
    Map<String, InstalledDependency> records,
    RuntimeUpdatesState updates,
  ) {
    final installed = records.containsKey(profile.id);
    final installedVersion = records[profile.id]?.version;
    final upgradable = updates.isProfileUpgradable(profile, records);
    final latest = updates.latestVersionFor(profile.id);
    final subtitle = !installed
        ? '未安装'
        : upgradable
        ? (latest != null
              ? '${installedVersion ?? '已安装'} → 可更新至 $latest'
              : '${installedVersion ?? '已安装'} · 建议升级至最新 LTS')
        : (installedVersion ?? '已安装');
    final (label, tone) = !installed
        ? ('未安装', QiaoyuePillTone.warning)
        : upgradable
        ? ('可更新', QiaoyuePillTone.warning)
        : ('已安装', QiaoyuePillTone.ready);
    return QiaoyueSettingsRow(
      icon: QiaoyueIcons.package,
      title: profile.label,
      subtitle: subtitle,
      showChevron: false,
      trailing: QiaoyueStatusPill(label: label, tone: tone),
    );
  }
}

const _installPhases = [
  null,
  EnvironmentPhase.downloading,
  EnvironmentPhase.verifying,
  EnvironmentPhase.extracting,
  EnvironmentPhase.configuring,
  EnvironmentPhase.checking,
];

String _phase(EnvironmentPhase? phase) => switch (phase) {
  null => '准备安装',
  EnvironmentPhase.notInstalled => '未安装',
  EnvironmentPhase.downloading => '下载镜像',
  EnvironmentPhase.verifying => '校验镜像',
  EnvironmentPhase.extracting => '展开归档并写入文件',
  EnvironmentPhase.configuring => '配置软件源',
  EnvironmentPhase.checking => '检查 shell 和文件读写',
  EnvironmentPhase.ready => '安装完成',
  EnvironmentPhase.failed => '安装失败',
  EnvironmentPhase.cancelled => '已取消',
};

class _RemoteAndSafCard extends ConsumerWidget {
  const _RemoteAndSafCard({required this.isAndroid});

  final bool isAndroid;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sshProfiles = ref.watch(sshProfilesStreamProvider);
    final sshCount = sshProfiles.value?.length ?? 0;

    return QiaoyueGroupedCard(
      children: [
        QiaoyueSettingsRow(
          icon: QiaoyueIcons.server,
          title: 'SSH 远程主机',
          subtitle: sshCount > 0 ? '已配置 $sshCount 台主机' : '未配置',
          onTap: () => context.push('/settings/workspaces/ssh'),
        ),
        if (isAndroid)
          const QiaoyueSettingsRow(
            icon: QiaoyueIcons.folderSync,
            title: 'Android 文件互通（SAF）',
            showChevron: false,
            trailing: QiaoyueStatusPill(
              label: '已启用',
              tone: QiaoyuePillTone.ready,
            ),
          ),
      ],
    );
  }
}

/// 设备环境感知开关与只读时区状态卡。
///
/// - 「设备环境感知」独立于「暂停个性化」，控制按需注入日期、设备时区与工作区信息；
/// - 个人常用时区覆盖另受个人资料授权与受控时区记忆约束，暂停个性化或遗忘后自动恢复「跟随设备时区」。
class _EnvironmentPerceptionCard extends ConsumerStatefulWidget {
  const _EnvironmentPerceptionCard();

  @override
  ConsumerState<_EnvironmentPerceptionCard> createState() =>
      _EnvironmentPerceptionCardState();
}

class _EnvironmentPerceptionCardState
    extends ConsumerState<_EnvironmentPerceptionCard> {
  static final _timezonePrefixPattern = RegExp(
    r'^(?:用户)?(?:常用)?时区\s*[:：是为]\s*',
  );

  bool _saving = false;

  Future<void> _toggleEnvironmentContext(bool next) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final repo = await ref.read(personalizationRepositoryProvider.future);
      await repo.update(
        (current) => current.copyWith(environmentContextEnabled: next),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(
              error is Failure ? error.userMessage : '设备环境感知设置保存失败',
            ),
          ),
        );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String? _resolvePersonalTimezoneOverride(
    GlobalPersonalizationSettings? settings,
    List<MemoryEntry> memories,
  ) {
    final effective = settings ?? const GlobalPersonalizationSettings();
    if (!effective.personalizationEnabled) return null;

    final now = DateTime.now();
    final candidates = <MemoryEntry>[];
    if (effective.memoryEnabled && effective.memoryReadScope.allowsGlobal) {
      for (final entry in memories) {
        if (!entry.enabled || entry.isExpiredAt(now)) continue;
        if (entry.scopeType != MemoryScopeType.global) continue;
        final topic = entry.topic.trim().toLowerCase();
        if (entry.legacyProfileField == 'timezone' ||
            topic == 'timezone' ||
            topic == '时区' ||
            topic == '常用时区') {
          candidates.add(entry);
        }
      }
    } else {
      final compatId = effective.profileCompatEntryIds['timezone'];
      if (compatId != null && compatId.isNotEmpty) {
        for (final entry in memories) {
          if (entry.id == compatId &&
              entry.enabled &&
              !entry.isExpiredAt(now) &&
              entry.scopeType == MemoryScopeType.global &&
              entry.legacyProfileField == 'timezone') {
            candidates.add(entry);
            break;
          }
        }
      }
    }

    if (candidates.isNotEmpty) {
      candidates.sort((a, b) {
        if (a.locked != b.locked) return a.locked ? -1 : 1;
        if (a.isUserConfirmed != b.isUserConfirmed) {
          return a.isUserConfirmed ? -1 : 1;
        }
        return b.updatedAt.compareTo(a.updatedAt);
      });
      final value = candidates.first.content
          .trim()
          .replaceFirst(_timezonePrefixPattern, '')
          .trim();
      if (value.isNotEmpty) return value;
    }

    // 迁移至长期记忆事实源后，记忆清除/遗忘时不再回读旧 profile。
    if (effective.profileMigratedToMemory) return null;
    final legacy = effective.profile.timezone.trim();
    return legacy.isEmpty ? null : legacy;
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final settings = ref.watch(personalizationSettingsProvider).value;
    final memories = ref.watch(memoriesProvider).value ?? const <MemoryEntry>[];
    final envEnabled = settings?.environmentContextEnabled ?? true;
    final personalTimezone = _resolvePersonalTimezoneOverride(
      settings,
      memories,
    );

    return QiaoyueGroupedCard(
      children: [
        QiaoyueSettingsRow(
          key: const ValueKey('workspace-environment-context'),
          icon: QiaoyueIcons.localTime,
          title: '设备环境感知',
          subtitle: envEnabled ? '已开启 · 日期、时区与工作区摘要' : '已关闭',
          showChevron: false,
          trailing: AppElasticSwitch(
            key: const ValueKey('workspace-environment-context-switch'),
            value: envEnabled,
            onChanged: _saving
                ? null
                : (next) => unawaited(_toggleEnvironmentContext(next)),
          ),
          onTap: _saving
              ? null
              : () => unawaited(_toggleEnvironmentContext(!envEnabled)),
        ),
        Padding(
          key: const ValueKey('workspace-timezone-status'),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              ExcludeSemantics(
                child: QiaoyueIcon(
                  QiaoyueIcons.localTime,
                  size: 14,
                  color: qy.ink2,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  personalTimezone != null
                      ? '个人常用时区覆盖：$personalTimezone'
                      : '跟随设备时区',
                  style: TextStyle(
                    fontSize: 13,
                    height: 18 / 13,
                    color: envEnabled ? qy.ink3 : qy.ink2,
                  ),
                ),
              ),
              if (personalTimezone != null) ...[
                const SizedBox(width: 8),
                const QiaoyueStatusPill(
                  label: '档案覆盖',
                  tone: QiaoyuePillTone.neutral,
                  showDot: false,
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
