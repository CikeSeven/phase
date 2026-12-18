import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/error/failure.dart';
import '../../core/widgets/app_elastic_switch.dart';
import '../../core/widgets/app_scaffold.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../core/widgets/settings_list_motion.dart';
import '../../data/repositories/image_generation_repository.dart';
import '../../data/repositories/personalization_repository.dart';
import '../../data/repositories/video_generation_repository.dart';
import '../media_generation/media_settings_card.dart';

/// 扩展与媒体生成设置页（含 MCP 服务、Skills 与独立于「暂停个性化」的界面状态感知开关）。
class ExtensionsPage extends ConsumerStatefulWidget {
  const ExtensionsPage({super.key});

  @override
  ConsumerState<ExtensionsPage> createState() => _ExtensionsPageState();
}

class _ExtensionsPageState extends ConsumerState<ExtensionsPage> {
  bool _savingUiPerception = false;

  Future<void> _toggleUiPerception(bool next) async {
    if (_savingUiPerception) return;
    setState(() => _savingUiPerception = true);
    try {
      final repo = await ref.read(personalizationRepositoryProvider.future);
      await repo.update(
        (current) => current.copyWith(uiPerceptionEnabled: next),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(
              error is Failure ? error.userMessage : '界面状态感知设置保存失败',
            ),
          ),
        );
    } finally {
      if (mounted) setState(() => _savingUiPerception = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final personalization = ref.watch(personalizationSettingsProvider).value;
    final uiPerceptionEnabled = personalization?.uiPerceptionEnabled ?? true;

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
              QiaoyueSettingsRow(
                key: const ValueKey('extensions-ui-perception'),
                icon: QiaoyueIcons.widget,
                title: '界面状态感知',
                subtitle: uiPerceptionEnabled ? '已开启 · 生成式界面交互状态' : '已关闭',
                showChevron: false,
                trailing: AppElasticSwitch(
                  key: const ValueKey('extensions-ui-perception-switch'),
                  value: uiPerceptionEnabled,
                  onChanged: _savingUiPerception
                      ? null
                      : (next) => unawaited(_toggleUiPerception(next)),
                ),
                onTap: _savingUiPerception
                    ? null
                    : () =>
                          unawaited(_toggleUiPerception(!uiPerceptionEnabled)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
