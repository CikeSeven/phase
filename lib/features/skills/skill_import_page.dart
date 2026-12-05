import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_bottom_bar.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/app_scaffold.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import 'skill_controller.dart';

class SkillImportPage extends ConsumerWidget {
  const SkillImportPage({super.key, this.replaceId});
  final String? replaceId;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final qy = context.qy;
    final provider = skillImportControllerProvider(replaceId);
    final state = ref.watch(provider);
    final controller = ref.read(provider.notifier);
    final package = state.package;
    final previous = replaceId == null
        ? null
        : ref
              .watch(skillControllerProvider(replaceId!))
              .asData
              ?.value
              ?.snapshot;
    return AppScaffold(
      title: replaceId == null ? '导入 Skill' : '更新 Skill',
      bottomBar: package == null
          ? null
          : AppBottomBar(
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  key: const ValueKey('install-skill'),
                  style: AppControlStyle.inkPrimary(context),
                  onPressed: state.busy
                      ? null
                      : () async {
                          final installed = await controller.install();
                          if (!context.mounted || installed == null) return;
                          final error = ref.read(provider).error;
                          ScaffoldMessenger.of(context).showSnackBar(
                            buildAppSnackBar(
                              content: Text(error ?? '已安装，可在助手中选择使用范围'),
                            ),
                          );
                          context.pop();
                        },
                  icon: state.busy
                      ? const AppLoadingIndicator.small()
                      : const Icon(LucideIcons.check, size: 18),
                  label: Text(replaceId == null ? '安装' : '更新版本'),
                ),
              ),
            ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              '选择包含 SKILL.md 的目录或 ZIP。导入后保留独立副本，安装不会执行脚本。',
              style: TextStyle(fontSize: 14, height: 22 / 14, color: qy.ink2),
            ),
          ),
          const SizedBox(height: 14),
          QiaoyueGroupedCard(
            children: [
              QiaoyueSettingsRow(
                key: const ValueKey('pick-skill-zip'),
                icon: LucideIcons.folderArchive,
                title: '选择 ZIP',
                subtitle: '导入打包好的 .zip 文件',
                onTap: state.busy ? null : () => controller.pick(true),
              ),
              QiaoyueSettingsRow(
                key: const ValueKey('pick-skill-directory'),
                icon: LucideIcons.folderOpen,
                title: '选择目录',
                subtitle: '导入包含 SKILL.md 的本地文件夹',
                onTap: state.busy ? null : () => controller.pick(false),
              ),
            ],
          ),
          if (state.busy) ...[
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: qy.surface,
                borderRadius: AppRadius.panelAll,
                border: Border.all(color: qy.line),
              ),
              child: Row(
                children: [
                  const AppLoadingIndicator.small(),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      state.phase.isEmpty ? '正在读取…' : state.phase,
                      style: TextStyle(fontSize: 13.5, color: qy.ink),
                    ),
                  ),
                  TextButton(
                    onPressed: controller.cancel,
                    child: const Text('取消'),
                  ),
                ],
              ),
            ),
          ] else if (state.phase.isNotEmpty && package == null) ...[
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                state.phase,
                style: TextStyle(fontSize: 13, color: qy.ink2),
              ),
            ),
          ],
          if (state.error != null) ...[
            const SizedBox(height: 14),
            QiaoyueStatusBanner(
              icon: LucideIcons.circleAlert,
              title: state.error!,
              tone: QiaoyuePillTone.warning,
            ),
          ],
          if (package != null) ...[
            const SizedBox(height: 20),
            const QiaoyueSectionHeader(title: '待安装预览'),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: qy.surface,
                borderRadius: AppRadius.cardAll,
                border: Border.all(color: qy.line),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    package.name,
                    style: QiaoyueTypography.serif(
                      fontSize: 18,
                      height: 26,
                      fontWeight: FontWeight.w600,
                      color: qy.ink,
                    ),
                  ),
                  if (package.description.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      package.description,
                      style: TextStyle(
                        fontSize: 14,
                        height: 21 / 14,
                        color: qy.ink2,
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  Text(
                    package.source,
                    style: QiaoyueTypography.mono(
                      fontSize: 12,
                      height: 18,
                      color: qy.ink2,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '版本 ${package.revision.substring(0, 12)} · '
                    '${package.resources.length} 个文件 · '
                    '${(package.resources.values.fold<int>(0, (n, r) => n + r.size) / 1024).toStringAsFixed(1)} KiB',
                    style: TextStyle(fontSize: 12.5, color: qy.ink2),
                  ),
                  if (package.ignoredFields.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      '未使用的元数据字段：${package.ignoredFields.join('、')}',
                      style: TextStyle(fontSize: 12, color: qy.ink2),
                    ),
                  ],
                  if (previous != null) ...[
                    const SizedBox(height: 10),
                    const QiaoyueDashedDivider(),
                    const SizedBox(height: 10),
                    Text(
                      '更新用于新任务，正在运行的任务继续使用原版本。',
                      style: TextStyle(fontSize: 12.5, color: qy.ink2),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '新增 ${package.resources.keys.where((k) => !previous.resources.containsKey(k)).length} · '
                      '修改 ${package.resources.entries.where((e) => previous.resources.containsKey(e.key) && previous.resources[e.key]!.digest != e.value.digest).length} · '
                      '删除 ${previous.resources.keys.where((k) => !package.resources.containsKey(k)).length} 个文件',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        color: qy.ink,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 14),
            QiaoyueGroupedCard(
              children: [
                Theme(
                  data: Theme.of(context)
                      .copyWith(dividerColor: Colors.transparent),
                  child: ExpansionTile(
                    tilePadding: const EdgeInsets.symmetric(horizontal: 14),
                    childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
                    title: Text(
                      '包内文件（${package.resources.length}）',
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w500,
                        color: qy.ink,
                      ),
                    ),
                    children: [
                      for (final path
                          in package.resources.keys.toList()..sort())
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              path,
                              style: QiaoyueTypography.mono(
                                fontSize: 12.5,
                                height: 18,
                                color: qy.ink3,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
