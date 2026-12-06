import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/widgets/app_dialog.dart';
import '../../core/widgets/app_scaffold.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/media_generation.dart';
import '../../data/repositories/image_generation_repository.dart';
import '../../data/repositories/media_generation_repository.dart';
import '../../data/repositories/video_generation_repository.dart';
import '../media_generation/media_generation_settings_dialog.dart';

/// 扩展与媒体生成设置页（兼容旧入口并保持巧月分组卡片外观）。
class ExtensionsPage extends ConsumerStatefulWidget {
  const ExtensionsPage({super.key});

  @override
  ConsumerState<ExtensionsPage> createState() => _ExtensionsPageState();
}

class _ExtensionsPageState extends ConsumerState<ExtensionsPage> {
  Future<void> _openMedia(MediaGenerationRepository repository) async {
    await showAppDialog<void>(
      context: context,
      builder: (_) => MediaGenerationSettingsDialog(repository: repository),
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final imageRepo = ref.watch(imageGenerationRepositoryProvider);
    final videoRepo = ref.watch(videoGenerationRepositoryProvider);
    final imageModel = imageRepo.read()?.target.modelId;
    final videoModel = videoRepo.read()?.target.modelId;

    return AppScaffold(
      title: '扩展',
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          const QiaoyueSectionHeader(title: '图像与视频'),
          const SizedBox(height: 8),
          QiaoyueGroupedCard(
            children: [
              QiaoyueSettingsRow(
                icon: LucideIcons.image,
                title: MediaGenerationKind.image.label,
                subtitle: imageModel == null
                    ? '未设置，为聊天指定图像模型'
                    : '当前：$imageModel',
                onTap: () => _openMedia(imageRepo),
              ),
              QiaoyueSettingsRow(
                icon: LucideIcons.video,
                title: MediaGenerationKind.video.label,
                subtitle: videoModel == null
                    ? '未设置，配置视频模型和接口参数'
                    : '当前：$videoModel',
                onTap: () => _openMedia(videoRepo),
              ),
            ],
          ),
          const SizedBox(height: 20),
          const QiaoyueSectionHeader(title: '能力扩展'),
          const SizedBox(height: 8),
          QiaoyueGroupedCard(
            children: [
              QiaoyueSettingsRow(
                icon: LucideIcons.plug,
                title: 'MCP 服务',
                subtitle: '连接远程工具，为助手选择使用范围',
                onTap: () => context.push('/settings/extensions/mcp'),
              ),
              QiaoyueSettingsRow(
                icon: LucideIcons.bookOpen,
                title: 'Skills',
                subtitle: '导入任务指导与资源，按需读取',
                onTap: () => context.push('/settings/extensions/skills'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
