import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/widgets/app_scaffold.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../core/widgets/settings_list_motion.dart';
import '../../data/repositories/image_generation_repository.dart';
import '../../data/repositories/video_generation_repository.dart';
import '../media_generation/media_settings_card.dart';

/// 扩展与媒体生成设置页（兼容旧入口并保持巧月分组卡片外观）。
class ExtensionsPage extends ConsumerWidget {
  const ExtensionsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return AppScaffold(
      title: '扩展',
      body: settingsListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          const QiaoyueSectionHeader(title: '图像与视频'),
          const SizedBox(height: 8),
          MediaSettingsCard(
            repositories: [
              ref.watch(imageGenerationRepositoryProvider),
              ref.watch(videoGenerationRepositoryProvider),
            ],
          ),
          const SizedBox(height: 20),
          const QiaoyueSectionHeader(title: '能力扩展'),
          const SizedBox(height: 8),
          QiaoyueGroupedCard(
            children: [
              QiaoyueSettingsRow(
                icon: QiaoyueIcons.mcp,
                title: 'MCP 服务',
                onTap: () => context.push('/settings/extensions/mcp'),
              ),
              QiaoyueSettingsRow(
                icon: QiaoyueIcons.skill,
                title: 'Skills',
                onTap: () => context.push('/settings/extensions/skills'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
