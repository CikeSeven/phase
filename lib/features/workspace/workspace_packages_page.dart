import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/app_linear_progress_indicator.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/app_scaffold.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/workspace.dart';
import 'dependency_controller.dart';
import 'dependency_profiles.dart';
import 'installation_progress.dart';
import 'workspace_controller.dart';

/// 巧月软件包管理页（严格对应 Set-Packages.dc.html）。
class WorkspacePackagesPage extends ConsumerStatefulWidget {
  const WorkspacePackagesPage({super.key});

  @override
  ConsumerState<WorkspacePackagesPage> createState() =>
      _WorkspacePackagesPageState();
}

class _WorkspacePackagesPageState extends ConsumerState<WorkspacePackagesPage> {
  static const _baseOperationTitles = {'基础环境', '开发依赖', '核心环境更新'};

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final environment = ref.watch(runtimeEnvironmentProvider);
    final dependencies = ref.watch(dependencyControllerProvider);
    final updates = ref.watch(runtimeUpdatesControllerProvider);
    final platform = ref.watch(linuxPlatformInfoProvider);

    return AppScaffold(
      title: '软件包',
      body: environment.when(
        loading: () => const Center(child: AppLoadingIndicator()),
        error: (error, _) => const AppEmptyState(
          icon: LucideIcons.circleAlert,
          title: '无法读取环境状态',
          message: '读取环境配置失败，返回后重试。',
        ),
        data: (env) {
          if (!env.ready) {
            return const AppEmptyState(
              icon: LucideIcons.box,
              title: 'Ubuntu 环境未就绪',
              message: '先在「环境设置」中安装并初始化 Ubuntu 运行环境。',
            );
          }

          final records = env.installedDependencies;
          final baseInstalled = DependencyProfile.base.every(
            (p) => records.containsKey(p.id),
          );
          final upgradable = updates.upgradableBaseProfiles(records);
          final isBaseOp = _baseOperationTitles.contains(dependencies.title);
          final isInstallingBase = dependencies.busy && isBaseOp;
          final failedBase = dependencies.failed && isBaseOp;
          final canOperate =
              !dependencies.busy && platform.value?.available == true;

          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
            children: [
              const QiaoyueSectionHeader(title: '核心环境'),
              const SizedBox(height: 8),
              QiaoyueGroupedCard(
                children: [
                  for (final profile in DependencyProfile.base)
                    _buildCoreProfileRow(profile, records, updates),
                ],
              ),
              if (isInstallingBase ||
                  (failedBase && dependencies.step != null)) ...[
                const SizedBox(height: 12),
                _buildBaseProgressCard(
                  context,
                  dependencies: dependencies,
                  isInstallingBase: isInstallingBase,
                  failedBase: failedBase,
                ),
              ],
              if (!isInstallingBase) ...[
                if (updates.error != null) ...[
                  const SizedBox(height: 10),
                  QiaoyueFieldError(updates.error!),
                ] else if (baseInstalled && updates.checkedAt != null) ...[
                  const SizedBox(height: 8),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      upgradable.isEmpty
                          ? '已是最新 · 已检查 Node.js LTS 与 uv'
                          : '发现新版本：'
                                '${upgradable.map((p) => '${p.label} ${updates.latestVersionFor(p.id) ?? '最新 LTS'}').join('、')}',
                      style: TextStyle(
                        fontSize: 12,
                        height: 18 / 12,
                        color: qy.ink2,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                _buildCoreActionsBar(
                  context,
                  baseInstalled: baseInstalled,
                  canOperate: canOperate,
                  updates: updates,
                  upgradable: upgradable,
                  records: records,
                ),
              ],
              const SizedBox(height: 20),
              const QiaoyueSectionHeader(title: '可选扩展包'),
              const SizedBox(height: 8),
              QiaoyueGroupedCard(
                children: [
                  for (final bundle in DependencyBundle.optionalBundles)
                    _BundleRow(
                      bundle: bundle,
                      records: records,
                      dependencies: dependencies,
                      onInstall: platform.value?.available == true
                          ? () => _confirmInstall(bundle)
                          : null,
                      onCancel: ref
                          .read(dependencyControllerProvider.notifier)
                          .cancel,
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Text(
                  '扩展包装在 Ubuntu 里，不安装桌面环境；卸载 Ubuntu 时一并删除。',
                  style: TextStyle(
                    fontSize: 12,
                    height: 18 / 12,
                    color: qy.ink2,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildCoreProfileRow(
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
      icon: LucideIcons.box,
      title: profile.label,
      subtitle: subtitle,
      showChevron: false,
      trailing: QiaoyueStatusPill(label: label, tone: tone),
    );
  }

  Widget _buildBaseProgressCard(
    BuildContext context, {
    required DependencyOperation dependencies,
    required bool isInstallingBase,
    required bool failedBase,
  }) {
    final qy = context.qy;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.panelAll,
        border: Border.all(color: qy.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InstallationProgress(
            title: dependencies.title,
            steps: [for (final step in DependencyStep.values) step.label],
            current: (dependencies.step ?? DependencyStep.repairing).index,
            description:
                (dependencies.step ?? DependencyStep.repairing).description,
            lines: dependencies.logTail,
            startedAt: dependencies.stepStartedAt,
            updatedAt: dependencies.lastOutputAt,
            running: isInstallingBase,
          ),
          if (failedBase && dependencies.error != null) ...[
            const SizedBox(height: 8),
            QiaoyueFieldError(dependencies.error!),
          ],
          if (isInstallingBase) ...[
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerRight,
              child: OutlinedButton(
                style: AppControlStyle.secondaryOutlined(
                  context,
                  compact: true,
                ),
                onPressed: ref
                    .read(dependencyControllerProvider.notifier)
                    .cancel,
                child: const Text('取消安装'),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildCoreActionsBar(
    BuildContext context, {
    required bool baseInstalled,
    required bool canOperate,
    required RuntimeUpdatesState updates,
    required List<DependencyProfile> upgradable,
    required Map<String, InstalledDependency> records,
  }) {
    if (!baseInstalled) {
      return Align(
        alignment: Alignment.centerRight,
        child: FilledButton.icon(
          style: AppControlStyle.inkPrimary(context, compact: true),
          onPressed: canOperate ? _repairBaseEnvironment : null,
          icon: const Icon(LucideIcons.wrench, size: 16),
          label: const Text('修复基础环境'),
        ),
      );
    }

    return Align(
      alignment: Alignment.centerRight,
      child: Wrap(
        alignment: WrapAlignment.end,
        spacing: 8,
        runSpacing: 8,
        children: [
          OutlinedButton.icon(
            style: AppControlStyle.secondaryOutlined(context, compact: true),
            onPressed: canOperate && !updates.checking
                ? () => ref
                      .read(runtimeUpdatesControllerProvider.notifier)
                      .checkForUpdates()
                : null,
            icon: const Icon(LucideIcons.refreshCw, size: 15),
            label: Text(updates.checking ? '检查中…' : '检查更新'),
          ),
          if (upgradable.isNotEmpty)
            FilledButton.icon(
              style: AppControlStyle.inkPrimary(context, compact: true),
              onPressed: canOperate
                  ? () => _confirmCoreUpdate(upgradable, records, updates)
                  : null,
              icon: const Icon(LucideIcons.circleArrowUp, size: 16),
              label: const Text('更新核心环境'),
            )
          else
            OutlinedButton.icon(
              style: AppControlStyle.secondaryOutlined(context, compact: true),
              onPressed: canOperate
                  ? () => _confirmCoreUpdate(const [], records, updates)
                  : null,
              icon: const Icon(LucideIcons.circleArrowUp, size: 15),
              label: const Text('更新软件包'),
            ),
        ],
      ),
    );
  }

  Future<void> _repairBaseEnvironment() async {
    if (ref.read(dependencyControllerProvider).busy) return;
    await ref
        .read(dependencyControllerProvider.notifier)
        .installSelected(profiles: DependencyProfile.base, title: '基础环境');
  }

  Future<void> _confirmCoreUpdate(
    List<DependencyProfile> upgradable,
    Map<String, InstalledDependency> records,
    RuntimeUpdatesState updates,
  ) async {
    if (ref.read(dependencyControllerProvider).busy) return;
    final hasTargeted = upgradable.isNotEmpty;
    final allowed = await showAppDialog<bool>(
      context: context,
      builder: (context) => AppDialog(
        title: hasTargeted ? '更新核心环境？' : '更新核心软件包？',
        icon: LucideIcons.circleArrowUp,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              hasTargeted ? '将升级以下运行时并刷新系统核心软件包与镜像配置：' : '将把 Node.js（最新 Active LTS）、uv / uvx 与系统核心 APT 软件包刷新至当前最新版本。',
            ),
            if (hasTargeted)
              for (final profile in upgradable) ...[
                const SizedBox(height: AppSpacing.s),
                Text(
                  '${profile.label}：${records[profile.id]?.version ?? '已安装'} → '
                  '${updates.latestVersionFor(profile.id) ?? '最新 LTS'}',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 18 / 12.5,
                    color: context.qy.ink2,
                  ),
                ),
              ],
            const SizedBox(height: AppSpacing.m),
            Text(
              '下载完成后校验 SHA-256 再原子切换；更新失败或取消会保留现有版本，不影响会话文件。',
              style: TextStyle(fontSize: 13, color: context.qy.ink2),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: AppControlStyle.inkPrimary(context, compact: true),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('更新'),
          ),
        ],
      ),
    );

    if (allowed == true && mounted) {
      await ref
          .read(dependencyControllerProvider.notifier)
          .installSelected(profiles: DependencyProfile.base, title: '核心环境更新');
    }
  }

  Future<void> _confirmInstall(DependencyBundle bundle) async {
    final operation = ref.read(dependencyControllerProvider);
    if (operation.busy) return;

    final records =
        ref.read(runtimeEnvironmentProvider).value?.installedDependencies ??
        const {};
    final installed = bundle.isInstalled(records);
    final partial = bundle.isPartiallyInstalled(records);
    final actionLabel = installed
        ? '重新安装'
        : partial
        ? '继续安装'
        : '安装';

    final allowed = await showAppDialog<bool>(
      context: context,
      builder: (context) => AppDialog(
        title: '$actionLabel${bundle.label}？',
        icon: bundle.icon,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('将安装以下 Ubuntu 命令行软件包：'),
            for (final profile in bundle.profiles) ...[
              const SizedBox(height: AppSpacing.s),
              Text(
                '${profile.label}\n${profile.packages.join('、')}',
                style: TextStyle(
                  fontSize: 12.5,
                  height: 18 / 12.5,
                  color: context.qy.ink2,
                ),
              ),
            ],
            const SizedBox(height: AppSpacing.m),
            Text(
              '此可选包不安装桌面环境。需要联网和额外存储空间；安装内容保留在 Ubuntu 中，卸载 Ubuntu 时一并删除。',
              style: TextStyle(fontSize: 13, color: context.qy.ink2),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: AppControlStyle.inkPrimary(context, compact: true),
            onPressed: () => Navigator.pop(context, true),
            child: Text(actionLabel),
          ),
        ],
      ),
    );

    if (allowed == true && mounted) {
      await ref
          .read(dependencyControllerProvider.notifier)
          .installSelected(profiles: bundle.profiles, title: bundle.label);
    }
  }
}

class _BundleRow extends StatelessWidget {
  const _BundleRow({
    required this.bundle,
    required this.records,
    required this.dependencies,
    required this.onInstall,
    required this.onCancel,
  });

  final DependencyBundle bundle;
  final Map<String, InstalledDependency> records;
  final DependencyOperation dependencies;
  final VoidCallback? onInstall;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final isInstalled = bundle.isInstalled(records);
    final isPartial = bundle.isPartiallyInstalled(records);
    final isInstallingThis =
        dependencies.busy && dependencies.title == bundle.label;
    final failedThis =
        dependencies.failed && dependencies.title == bundle.label;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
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
                  child: Icon(bundle.icon, size: 18, color: qy.ink),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          bundle.label,
                          style: TextStyle(
                            fontSize: 15,
                            height: 22 / 15,
                            fontWeight: FontWeight.w500,
                            color: qy.ink,
                          ),
                        ),
                        if (isInstalled && !isInstallingThis)
                          const QiaoyueStatusPill(
                            label: '已安装',
                            tone: QiaoyuePillTone.ready,
                          )
                        else if (isPartial && !isInstallingThis)
                          QiaoyueStatusPill(
                            label:
                                '${bundle.installedCount(records)}/${bundle.profiles.length} 组',
                            tone: QiaoyuePillTone.warning,
                          ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      bundle.description,
                      style: TextStyle(
                        fontSize: 13,
                        height: 18 / 13,
                        color: qy.ink2,
                      ),
                    ),
                    if (isInstallingThis) ...[
                      const SizedBox(height: 8),
                      AppLinearProgressIndicator(
                        color: qy.accent,
                        semanticsLabel: '正在安装 ${bundle.label}',
                      ),
                      const SizedBox(height: 4),
                      Text(
                        (dependencies.step ?? DependencyStep.repairing).label,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: qy.accent,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 10),
              if (isInstallingThis)
                OutlinedButton(
                  style: AppControlStyle.secondaryOutlined(
                    context,
                    compact: true,
                  ),
                  onPressed: onCancel,
                  child: const Text('取消'),
                )
              else if (isInstalled)
                OutlinedButton(
                  style: AppControlStyle.secondaryOutlined(
                    context,
                    compact: true,
                  ),
                  onPressed: dependencies.busy ? null : onInstall,
                  child: const Text('重装'),
                )
              else
                FilledButton(
                  style: AppControlStyle.inkPrimary(context, compact: true),
                  onPressed: dependencies.busy ? null : onInstall,
                  child: Text(isPartial ? '继续' : '安装'),
                ),
            ],
          ),
          if (failedThis && dependencies.error != null) ...[
            const SizedBox(height: 8),
            QiaoyueFieldError(dependencies.error!),
          ],
          if (isInstallingThis ||
              (failedThis && dependencies.step != null)) ...[
            const SizedBox(height: 12),
            InstallationProgress(
              title: bundle.label,
              steps: [for (final step in DependencyStep.values) step.label],
              current: (dependencies.step ?? DependencyStep.repairing).index,
              description:
                  (dependencies.step ?? DependencyStep.repairing).description,
              lines: dependencies.logTail,
              startedAt: dependencies.stepStartedAt,
              updatedAt: dependencies.lastOutputAt,
              running: isInstallingThis,
            ),
          ],
        ],
      ),
    );
  }
}
