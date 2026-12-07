import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_elastic_switch.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/repositories/skill_repository.dart';

/// 助手编辑页中的 Skills 范围选择卡片。
class AssistantSkillsSection extends ConsumerWidget {
  const AssistantSkillsSection({
    super.key,
    required this.ids,
    required this.onChanged,
  });
  final Set<String> ids;
  final ValueChanged<Set<String>>? onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final qy = context.qy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        QiaoyueSectionHeader(
          title: 'Skills',
          trailing: InkWell(
            onTap: onChanged == null
                ? null
                : () => context.push('/settings/extensions/skills'),
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
              child: Text(
                '管理',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: onChanged == null ? qy.ink2 : qy.accent,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        ref
            .watch(skillInstallationsProvider)
            .when(
              loading: () => const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Center(child: AppLoadingIndicator.small()),
              ),
              error: (_, _) => Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () => ref.invalidate(skillInstallationsProvider),
                  child: const Text('Skill 列表读取失败，点击重试'),
                ),
              ),
              data: (entries) {
                final active = entries.where((e) => !e.deleting).toList();
                if (active.isEmpty) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      '导入 Skill 后，可在这里为助手选择任务指导。',
                      style: TextStyle(fontSize: 13, color: qy.ink2),
                    ),
                  );
                }
                return QiaoyueGroupedCard(
                  children: [
                    for (final entry in active)
                      () {
                        final selected = ids.contains(entry.id);
                        void toggle(bool enabled) => onChanged!({
                          for (final id in ids)
                            if (enabled || id != entry.id) id,
                          if (enabled) entry.id,
                        });
                        return QiaoyueSettingsRow(
                          key: ValueKey('skill-enable-${entry.id}'),
                          icon: LucideIcons.bookOpen,
                          title: entry.snapshot.name,
                          subtitle: entry.enabled
                              ? entry.snapshot.description
                              : '已在扩展管理中停用',
                          showChevron: false,
                          onTap: onChanged == null
                              ? null
                              : () => toggle(!selected),
                          trailing: AppElasticSwitch(
                            value: selected,
                            onChanged: onChanged == null ? null : toggle,
                          ),
                        );
                      }(),
                  ],
                );
              },
            ),
      ],
    );
  }
}
